"""GroundLoop pairing relay: passes two encrypted blobs between a link's owner and one joiner.

The relay never sees keys or plaintext. It writes no request logs.
"""
import base64
import binascii
import collections
import hashlib
import hmac
import ipaddress
import json
import os
import re
import signal
import socket
import sqlite3
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PENDING_SECONDS = 24 * 3600
CLAIMED_SECONDS = 7 * 24 * 3600
MAX_BODY = 8192
MAX_BLOB_CHARS = 2048
MIN_SEALED_BYTES = 12 + 16  # AES-GCM combined form: nonce + tag
MAX_CLIENTS = 10000
MAX_SNAPSHOT_CHARS = 4096
SNAPSHOT_SECONDS = 3600
CHANNEL_IDLE_SECONDS = 90 * 24 * 3600

UUID_RE = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
TOKEN_RE = re.compile(r"[0-9a-f]{64}")
REVISION_RE = re.compile(r"0|[1-9][0-9]{0,17}")


class Limits:
    def __init__(self, burst=60, rate=1.0, create_burst=20, create_rate=1 / 60,
                 global_burst=200, global_rate=50.0, max_entries=10000,
                 max_connections=64, request_deadline=10.0, client_ip_header=None, max_channels=10000):
        self.burst, self.rate = burst, rate
        self.create_burst, self.create_rate = create_burst, create_rate
        self.global_burst, self.global_rate = global_burst, global_rate
        self.max_entries = max_entries
        self.max_connections = max_connections
        self.request_deadline = request_deadline
        self.client_ip_header = client_ip_header
        self.max_channels = max_channels


class Buckets:
    """Token buckets for the most recently seen keys, so memory stays bounded."""

    def __init__(self, burst, rate, clock):
        self.burst, self.rate, self.clock = burst, rate, clock
        self.items = collections.OrderedDict()
        self.lock = threading.Lock()

    def take(self, key):
        with self.lock:
            now = self.clock()
            tokens, seen = self.items.pop(key, (self.burst, now))
            tokens = min(self.burst, tokens + max(0.0, now - seen) * self.rate)
            allowed = tokens >= 1
            self.items[key] = (tokens - 1 if allowed else tokens, now)
            if len(self.items) > MAX_CLIENTS:
                self.items.popitem(last=False)
            return allowed


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


class Store:
    def __init__(self, path, clock, max_entries, max_channels=10000):
        self.clock, self.max_entries = clock, max_entries
        self.max_channels = max_channels
        self.lock = threading.Lock()
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.db.execute("PRAGMA secure_delete = ON")
        self.db.execute("CREATE TABLE IF NOT EXISTS invites (id TEXT PRIMARY KEY, owner TEXT NOT NULL,"
                        " invite TEXT NOT NULL, claim TEXT, reply TEXT, expires REAL NOT NULL)")
        self.db.execute("CREATE INDEX IF NOT EXISTS invites_expires ON invites (expires)")
        # Friend status. One row per direction; only the latest sealed snapshot is kept.
        self.db.execute("CREATE TABLE IF NOT EXISTS channels (channel TEXT PRIMARY KEY,"
                        " closed INTEGER NOT NULL DEFAULT 0, seen REAL NOT NULL)")
        self.db.execute("CREATE TABLE IF NOT EXISTS slots (channel TEXT NOT NULL, side TEXT NOT NULL,"
                        " cap TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT -1, sealed TEXT,"
                        " withdrawn INTEGER NOT NULL DEFAULT 0, expires REAL, PRIMARY KEY (channel, side))")
        self.purge()

    def _purge(self):
        now = self.clock()
        self.db.execute("DELETE FROM invites WHERE expires <= ?", (now,))
        self.db.execute("UPDATE slots SET sealed = NULL, expires = NULL WHERE expires <= ?", (now,))
        idle = (now - CHANNEL_IDLE_SECONDS,)
        self.db.execute("DELETE FROM slots WHERE channel IN (SELECT channel FROM channels WHERE seen <= ?)", idle)
        self.db.execute("DELETE FROM channels WHERE seen <= ?", idle)

    def purge(self):
        with self.lock:
            self._purge()

    def _row(self, id):
        self._purge()
        return self.db.execute("SELECT owner, invite, claim, reply FROM invites WHERE id = ?", (id,)).fetchone()

    def create(self, id, owner, invite):
        with self.lock:
            row = self._row(id)
            if row:
                same = hmac.compare_digest(row[0], digest(owner)) and row[1] == invite
                return (201, {}) if same else (409, {"error": "conflict"})
            if self.db.execute("SELECT COUNT(*) FROM invites").fetchone()[0] >= self.max_entries:
                return 503, {"error": "full"}
            self.db.execute("INSERT INTO invites (id, owner, invite, expires) VALUES (?, ?, ?, ?)",
                            (id, digest(owner), invite, self.clock() + PENDING_SECONDS))
            return 201, {}

    def join(self, id, reply, claim):
        with self.lock:
            row = self._row(id)
            if not row:
                return 404, {"error": "not found"}
            _, invite, claimed_by, stored_reply = row
            if claimed_by is None:
                self.db.execute("UPDATE invites SET claim = ?, reply = ?, expires = ? WHERE id = ?",
                                (digest(claim), reply, self.clock() + CLAIMED_SECONDS, id))
            elif not (hmac.compare_digest(claimed_by, digest(claim)) and stored_reply == reply):
                return 409, {"error": "conflict"}
            return 200, {"invite": invite}

    def check(self, id, owner):
        with self.lock:
            row = self._row(id)
            # A wrong owner gets the same answer as an unknown id.
            if not row or not hmac.compare_digest(row[0], digest(owner)):
                return 404, {"error": "not found"}
            return 200, {} if row[3] is None else {"reply": row[3]}

    def cancel(self, id, owner):
        with self.lock:
            row = self._row(id)
            if not row or not hmac.compare_digest(row[0], digest(owner)):
                return 404, {"error": "not found"}
            if row[2] is not None:
                return 409, {"error": "claimed"}
            self.db.execute("DELETE FROM invites WHERE id = ?", (id,))
            return 200, {}

    def _channel(self, channel):
        self._purge()
        return self.db.execute("SELECT closed FROM channels WHERE channel = ?", (channel,)).fetchone()

    def _enter(self, channel, side, cap):
        """Returns (error, row). A wrong capability looks like an unknown channel."""
        state = self._channel(channel)
        row = self.db.execute("SELECT cap, revision, sealed, withdrawn FROM slots WHERE channel = ? AND side = ?",
                              (channel, side)).fetchone()
        if not state or not row or not hmac.compare_digest(row[0], digest(cap)):
            return (404, {"error": "not found"}), None
        self.db.execute("UPDATE channels SET seen = ? WHERE channel = ?", (self.clock(), channel))
        if state[0]:
            return (410, {"error": "disconnected"}), None
        return None, row

    def has_channel(self, channel):
        with self.lock:
            return self._channel(channel) is not None

    def peek(self, id):
        """The sealed invite without claiming it, so a joiner can refuse it first."""
        with self.lock:
            self._purge()
            row = self.db.execute("SELECT invite FROM invites WHERE id = ?", (id,)).fetchone()
            if not row:
                return 404, {"error": "not found"}
            return 200, {"invite": row[0]}

    def open(self, channel, side, cap):
        with self.lock:
            state = self._channel(channel)
            if not state:
                if self.db.execute("SELECT COUNT(*) FROM channels").fetchone()[0] >= self.max_channels:
                    return 503, {"error": "full"}
                self.db.execute("INSERT INTO channels (channel, seen) VALUES (?, ?)", (channel, self.clock()))
            elif state[0]:
                return 410, {"error": "disconnected"}
            row = self.db.execute("SELECT cap FROM slots WHERE channel = ? AND side = ?", (channel, side)).fetchone()
            if row and not hmac.compare_digest(row[0], digest(cap)):
                return 409, {"error": "conflict"}
            if not row:
                self.db.execute("INSERT INTO slots (channel, side, cap) VALUES (?, ?, ?)", (channel, side, digest(cap)))
            self.db.execute("UPDATE channels SET seen = ? WHERE channel = ?", (self.clock(), channel))
            return 200, {}

    def publish(self, channel, side, cap, revision, sealed):
        with self.lock:
            error, row = self._enter(channel, side, cap)
            if error:
                return error
            number = int(revision)
            if number == row[1] and row[2] == sealed:
                return 200, {}
            if number <= row[1]:
                return 409, {"error": "old revision"}
            self.db.execute("UPDATE slots SET revision = ?, sealed = ?, withdrawn = 0, expires = ?"
                            " WHERE channel = ? AND side = ?",
                            (number, sealed, self.clock() + SNAPSHOT_SECONDS, channel, side))
            return 200, {}

    def withdraw(self, channel, side, cap, revision):
        with self.lock:
            error, row = self._enter(channel, side, cap)
            if error:
                return error
            number = int(revision)
            if number == row[1] and row[3]:
                return 200, {}
            if number <= row[1]:
                return 409, {"error": "old revision"}
            self.db.execute("UPDATE slots SET revision = ?, sealed = NULL, withdrawn = 1, expires = NULL"
                            " WHERE channel = ? AND side = ?", (number, channel, side))
            return 200, {}

    def read(self, channel, side, cap):
        with self.lock:
            error, _ = self._enter(channel, side, cap)
            if error:
                return error
            row = self.db.execute("SELECT revision, sealed, withdrawn FROM slots WHERE channel = ? AND side != ?",
                                  (channel, side)).fetchone()
            if not row:
                return 200, {}
            answer = {"joined": "1"}
            if row[2]:
                answer.update(revision=str(row[0]), withdrawn="1")
            elif row[1] is not None:
                answer.update(revision=str(row[0]), sealed=row[1])
            return 200, answer

    def disconnect(self, channel, side, cap):
        with self.lock:
            error, _ = self._enter(channel, side, cap)
            if error:
                return (200, {}) if error[0] == 410 else error
            self.db.execute("UPDATE channels SET closed = 1 WHERE channel = ?", (channel,))
            self.db.execute("UPDATE slots SET sealed = NULL, expires = NULL WHERE channel = ?", (channel,))
            return 200, {}


def is_uuid(value):
    return UUID_RE.fullmatch(value) is not None


def is_token(value):
    return TOKEN_RE.fullmatch(value) is not None


def is_sealed(value, limit=MAX_BLOB_CHARS):
    if len(value) > limit:
        return False
    try:
        return len(base64.b64decode(value.encode("ascii"), validate=True)) >= MIN_SEALED_BYTES
    except (UnicodeEncodeError, binascii.Error):
        return False


def is_snapshot(value):
    return is_sealed(value, MAX_SNAPSHOT_CHARS)


def is_side(value):
    return value in ("a", "b")


def is_revision(value):
    return REVISION_RE.fullmatch(value) is not None


MEMBER = {"channel": is_token, "side": is_side, "cap": is_token}

ROUTES = {
    "/v2/create": ("create", {"id": is_uuid, "owner": is_token, "invite": is_sealed}),
    "/v2/join": ("join", {"id": is_uuid, "reply": is_sealed, "claim": is_token}),
    "/v2/check": ("check", {"id": is_uuid, "owner": is_token}),
    "/v2/cancel": ("cancel", {"id": is_uuid, "owner": is_token}),
    "/v3/peek": ("peek", {"id": is_uuid}),
    "/v3/open": ("open", MEMBER),
    "/v3/publish": ("publish", {**MEMBER, "revision": is_revision, "sealed": is_snapshot}),
    "/v3/withdraw": ("withdraw", {**MEMBER, "revision": is_revision}),
    "/v3/read": ("read", MEMBER),
    "/v3/disconnect": ("disconnect", MEMBER),
}


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    server_version = "relay"
    sys_version = ""

    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def send_error(self, code, message=None, explain=None):
        # The default error page echoes the request; this one does not.
        self.reply(405 if code == 501 else code, {"error": "bad request"})

    def client(self):
        header = self.server.limits.client_ip_header
        value = (header and self.headers.get(header)) or self.client_address[0]
        try:
            address = ipaddress.ip_address(value.strip())
        except ValueError:
            return self.client_address[0]
        if address.version == 6:
            return str(ipaddress.ip_network((address, 64), strict=False))
        return str(address)

    def do_GET(self):
        if self.path == "/health":
            self.reply(200, {})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        server = self.server
        client = self.client()
        if not (server.clients.take(client) and server.everyone.take("all")):
            return self.reply(429, {"error": "slow down"})
        route = ROUTES.get(self.path)
        if not route:
            return self.reply(404, {"error": "not found"})
        action, fields = route
        if self.headers.get_content_type() != "application/json":
            return self.reply(415, {"error": "send application/json"})
        length = self.headers.get("Content-Length", "")
        if not re.fullmatch(r"[0-9]{1,9}", length):
            return self.reply(411, {"error": "length required"})
        if int(length) > MAX_BODY:
            # Drain a modest excess so the client can read the answer before the close.
            self.rfile.read(min(int(length), 8 * MAX_BODY))
            return self.reply(413, {"error": "too large"})
        try:
            body = json.loads(self.rfile.read(int(length)).decode("utf-8"))
        except (ValueError, RecursionError):
            return self.reply(400, {"error": "bad json"})
        if not (isinstance(body, dict) and body.keys() == fields.keys()
                and all(isinstance(body[name], str) and valid(body[name]) for name, valid in fields.items())):
            return self.reply(400, {"error": "bad fields"})
        if action == "create" and not server.creators.take(client):
            return self.reply(429, {"error": "slow down"})
        try:
            # New channels are held for months, so they are rationed like new invites.
            if (action == "open" and not server.store.has_channel(body["channel"])
                    and not server.openers.take(client)):
                return self.reply(429, {"error": "slow down"})
            status, answer = getattr(server.store, action)(**body)
        except sqlite3.Error as error:
            print("storage error: %s" % type(error).__name__, file=sys.stderr)
            return self.reply(500, {"error": "storage"})
        self.reply(status, answer)


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def __init__(self, address, store, limits, clock):
        self.store, self.limits = store, limits
        self.clients = Buckets(limits.burst, limits.rate, clock)
        self.creators = Buckets(limits.create_burst, limits.create_rate, clock)
        self.openers = Buckets(limits.create_burst, limits.create_rate, clock)
        self.everyone = Buckets(limits.global_burst, limits.global_rate, clock)
        self.slots = threading.BoundedSemaphore(limits.max_connections)
        self.purged = time.monotonic()
        super().__init__(address, Handler)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        # The socket timeout restarts on every byte, so also cap the whole request.
        deadline = threading.Timer(self.limits.request_deadline, self.cut, (request,))
        deadline.daemon = True
        deadline.start()
        try:
            super().process_request_thread(request, client_address)
        finally:
            deadline.cancel()
            self.slots.release()

    @staticmethod
    def cut(request):
        try:
            request.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def service_actions(self):
        if time.monotonic() - self.purged >= 60:
            self.purged = time.monotonic()
            self.store.purge()

    def handle_error(self, request, client_address):
        # The default prints the client address.
        error = sys.exc_info()[1]
        if not isinstance(error, OSError):
            print("request error: %s" % type(error).__name__, file=sys.stderr)


def make_server(db_path, host, port, clock=time.time, limits=None):
    limits = limits or Limits()
    store = Store(db_path, clock, limits.max_entries, limits.max_channels)
    return Server((host, port), store, limits, clock)


def main():
    path = os.environ.get("DB_PATH")
    if not path:
        sys.exit("DB_PATH is required")
    os.umask(0o077)
    limits = Limits(client_ip_header=os.environ.get("CLIENT_IP_HEADER"))
    server = make_server(path, "0.0.0.0", int(os.environ.get("PORT", "8080")), limits=limits)

    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
