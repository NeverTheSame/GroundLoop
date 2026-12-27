import base64
import concurrent.futures
import contextlib
import io
import json
import os
import shutil
import socket
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import uuid

import server

OWNER, OTHER_OWNER, CLAIM, OTHER_CLAIM = "a" * 64, "b" * 64, "c" * 64, "d" * 64
INVITE = base64.b64encode(b"i" * 60).decode()
REPLY = base64.b64encode(b"r" * 60).decode()
DAY = 86400


class Clock:
    def __init__(self):
        self.now = 1_000_000.0

    def __call__(self):
        return self.now


class RelayCase(unittest.TestCase):
    settings = {}

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.db = os.path.join(self.tmp, "relay.db")
        self.clock = Clock()
        self.start()

    def tearDown(self):
        self.stop()
        shutil.rmtree(self.tmp)

    def start(self):
        limits = server.Limits(**{"burst": 10000, "create_burst": 10000, "global_burst": 10000, **self.settings})
        self.httpd = server.make_server(self.db, "127.0.0.1", 0, clock=self.clock, limits=limits)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.url = "http://127.0.0.1:%d" % self.httpd.server_address[1]

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def request(self, path, body=None, headers=None, method=None, raw=None):
        data = raw if raw is not None else (None if body is None else json.dumps(body).encode())
        request = urllib.request.Request(self.url + path, data=data, method=method,
                                         headers={"Content-Type": "application/json", **(headers or {})})
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read())

    def create(self, id=None, owner=OWNER, invite=INVITE, **headers):
        id = id or str(uuid.uuid4())
        status, _ = self.request("/v2/create", {"id": id, "owner": owner, "invite": invite}, headers or None)
        return status, id

    def join(self, id, claim=CLAIM, reply=REPLY):
        return self.request("/v2/join", {"id": id, "reply": reply, "claim": claim})

    def check(self, id, owner=OWNER):
        return self.request("/v2/check", {"id": id, "owner": owner})

    def cancel(self, id, owner=OWNER):
        return self.request("/v2/cancel", {"id": id, "owner": owner})


class Flow(RelayCase):
    def test_create_join_check(self):
        status, id = self.create()
        self.assertEqual(status, 201)
        self.assertEqual(self.check(id), (200, {}))
        self.assertEqual(self.join(id), (200, {"invite": INVITE}))
        self.assertEqual(self.check(id), (200, {"reply": REPLY}))

    def test_join_retry_is_idempotent_and_others_conflict(self):
        _, id = self.create()
        self.join(id)
        self.assertEqual(self.join(id), (200, {"invite": INVITE}))
        self.assertEqual(self.join(id, claim=OTHER_CLAIM)[0], 409)
        self.assertEqual(self.join(id, reply=INVITE)[0], 409)
        self.assertEqual(self.check(id), (200, {"reply": REPLY}))

    def test_concurrent_claims_have_exactly_one_winner(self):
        _, id = self.create()
        claims = ["%064x" % n for n in range(32)]
        with concurrent.futures.ThreadPoolExecutor(32) as pool:
            results = list(pool.map(lambda claim: self.join(id, claim=claim)[0], claims))
        self.assertEqual(sorted(results), [200] + [409] * 31)

    def test_create_retry_is_idempotent_and_cannot_overwrite(self):
        _, id = self.create()
        self.assertEqual(self.create(id)[0], 201)
        self.assertEqual(self.create(id, owner=OTHER_OWNER)[0], 409)
        self.assertEqual(self.create(id, invite=REPLY)[0], 409)
        self.assertEqual(self.join(id)[1], {"invite": INVITE})

    def test_cancel_pending_then_gone(self):
        _, id = self.create()
        self.assertEqual(self.cancel(id), (200, {}))
        self.assertEqual(self.join(id)[0], 404)
        self.assertEqual(self.check(id)[0], 404)
        self.assertEqual(self.cancel(id)[0], 404)

    def test_cancel_claimed_conflicts(self):
        _, id = self.create()
        self.join(id)
        self.assertEqual(self.cancel(id)[0], 409)
        self.assertEqual(self.check(id), (200, {"reply": REPLY}))

    def test_wrong_owner_looks_unknown(self):
        _, id = self.create()
        self.assertEqual(self.check(id, owner=OTHER_OWNER)[0], 404)
        self.assertEqual(self.cancel(id, owner=OTHER_OWNER)[0], 404)
        self.join(id)
        self.assertEqual(self.check(id, owner=OTHER_OWNER)[0], 404)
        self.assertEqual(self.cancel(id, owner=OTHER_OWNER)[0], 404)

    def test_unknown_id(self):
        id = str(uuid.uuid4())
        self.assertEqual(self.join(id)[0], 404)
        self.assertEqual(self.check(id)[0], 404)
        self.assertEqual(self.cancel(id)[0], 404)

    def test_health(self):
        self.assertEqual(self.request("/health"), (200, {}))

    def test_survives_restart(self):
        _, id = self.create()
        self.join(id)
        self.stop()
        self.start()
        self.assertEqual(self.check(id), (200, {"reply": REPLY}))

    def test_tokens_are_not_stored_in_clear(self):
        _, id = self.create()
        self.join(id)
        self.stop()
        with open(self.db, "rb") as handle:
            stored = handle.read()
        self.start()
        self.assertNotIn(OWNER.encode(), stored)
        self.assertNotIn(CLAIM.encode(), stored)


class Expiry(RelayCase):
    def test_pending_expires_after_24h(self):
        _, id = self.create()
        self.clock.now += DAY - 1
        self.assertEqual(self.check(id)[0], 200)
        self.clock.now += 1
        self.assertEqual(self.check(id)[0], 404)
        self.assertEqual(self.join(id)[0], 404)

    def test_claimed_kept_7_days_from_claim(self):
        _, id = self.create()
        self.clock.now += DAY - 1
        self.join(id)
        self.clock.now += 7 * DAY - 1
        self.assertEqual(self.check(id)[0], 200)
        self.assertEqual(self.join(id)[0], 200)
        self.clock.now += 1
        self.assertEqual(self.check(id)[0], 404)


class Validation(RelayCase):
    def test_bad_fields_are_rejected(self):
        good = {"id": str(uuid.uuid4()), "owner": OWNER, "invite": INVITE}
        bad = [
            {"id": good["id"].upper()}, {"id": "nope"}, {"id": good["id"].replace("-", "")},
            {"owner": "A" * 64}, {"owner": "a" * 63}, {"owner": "a" * 64 + "\n"}, {"owner": 5},
            {"invite": ""}, {"invite": "not base64!"}, {"invite": INVITE + "\n"},
            {"invite": base64.b64encode(b"x" * 27).decode()},
            {"invite": base64.b64encode(b"x" * 1539).decode()},
            {"extra": "1"},
        ]
        for change in bad:
            with self.subTest(change=change):
                self.assertEqual(self.request("/v2/create", {**good, **change})[0], 400)
        for missing in good:
            body = {key: value for key, value in good.items() if key != missing}
            self.assertEqual(self.request("/v2/create", body)[0], 400)
        self.assertEqual(self.request("/v2/create", good)[0], 201)

    def test_largest_blob_is_accepted(self):
        blob = base64.b64encode(b"x" * 1536).decode()
        self.assertEqual(len(blob), 2048)
        _, id = self.create(invite=blob)
        self.assertEqual(self.join(id, reply=blob), (200, {"invite": blob}))

    def test_bad_bodies_routes_and_methods(self):
        self.assertEqual(self.request("/v2/create", raw=b"{")[0], 400)
        self.assertEqual(self.request("/v2/create", raw=b"[1]")[0], 400)
        self.assertEqual(self.request("/v2/create", raw=b"[" * 5000)[0], 400)
        self.assertEqual(self.request("/v2/create", raw=b" " * 9000)[0], 413)
        self.assertEqual(self.request("/v2/create", {}, {"Content-Type": "text/plain"})[0], 415)
        self.assertEqual(self.request("/v2/nope", {})[0], 404)
        self.assertEqual(self.request("/v2/check")[0], 404)
        self.assertEqual(self.request("/health", method="DELETE")[0], 405)

    def test_no_request_logs(self):
        captured = io.StringIO()
        with contextlib.redirect_stderr(captured), contextlib.redirect_stdout(captured):
            _, id = self.create()
            self.join(id)
            self.request("/v2/nope", {})
            self.request("/health", method="DELETE")
        self.assertEqual(captured.getvalue(), "")


class PerClientThrottle(RelayCase):
    settings = {"burst": 3, "rate": 1.0, "client_ip_header": "Fly-Client-IP"}

    def hit(self, ip):
        return self.request("/v2/check", {"id": str(uuid.uuid4()), "owner": OWNER}, {"Fly-Client-IP": ip})[0]

    def test_limit_refill_and_isolation(self):
        self.assertEqual([self.hit("203.0.113.1") for _ in range(4)], [404, 404, 404, 429])
        self.assertEqual(self.hit("203.0.113.2"), 404)
        self.clock.now += 1
        self.assertEqual(self.hit("203.0.113.1"), 404)
        self.assertEqual(self.request("/health")[0], 200)

    def test_ipv6_is_limited_per_64(self):
        statuses = [self.hit("2001:db8:1:2::%d" % n) for n in range(4)]
        self.assertEqual(statuses, [404, 404, 404, 429])


class CreateThrottle(RelayCase):
    settings = {"create_burst": 2, "create_rate": 0.01}

    def test_creates_have_their_own_limit(self):
        self.assertEqual([self.create()[0] for _ in range(3)], [201, 201, 429])
        self.assertEqual(self.check(str(uuid.uuid4()))[0], 404)


class UntrustedHeader(RelayCase):
    settings = {"burst": 1, "rate": 0.01}

    def test_header_ignored_unless_configured(self):
        self.assertEqual(self.create(**{"Fly-Client-IP": "203.0.113.1"})[0], 201)
        self.assertEqual(self.create(**{"Fly-Client-IP": "203.0.113.2"})[0], 429)


class GlobalThrottle(RelayCase):
    settings = {"global_burst": 2, "global_rate": 0.01}

    def test_global_limit(self):
        self.assertEqual([self.create()[0] for _ in range(3)], [201, 201, 429])


class Capacity(RelayCase):
    settings = {"max_entries": 2}

    def test_full_store_rejects_until_expiry(self):
        _, id = self.create()
        self.create()
        self.assertEqual(self.create()[0], 503)
        self.assertEqual(self.create(id)[0], 201)
        self.clock.now += DAY
        self.assertEqual(self.create()[0], 201)


class Connections(RelayCase):
    settings = {"max_connections": 1, "request_deadline": 0.5}

    def connect(self):
        return socket.create_connection(self.httpd.server_address, timeout=5)

    def test_excess_connections_are_dropped_and_slow_ones_cut_off(self):
        with self.connect() as slow:
            slow.sendall(b"POST /v2/create HTTP/1.1\r\n")
            time.sleep(0.1)
            with self.connect() as extra:
                self.assertEqual(extra.recv(1), b"")
            started = time.time()
            self.assertEqual(slow.recv(1), b"")
            self.assertLess(time.time() - started, 3)
        time.sleep(0.1)
        self.assertEqual(self.request("/health"), (200, {}))


CHANNEL = "e" * 64
CAP_A, CAP_B = "1" * 64, "2" * 64
SNAP = base64.b64encode(b"s" * 80).decode()
SNAP2 = base64.b64encode(b"t" * 80).decode()


class StatusCase(RelayCase):
    def call(self, action, side="a", cap=None, channel=CHANNEL, **extra):
        cap = cap or (CAP_A if side == "a" else CAP_B)
        return self.request("/v3/" + action, {"channel": channel, "side": side, "cap": cap, **extra})

    def open_both(self):
        self.assertEqual(self.call("open")[0], 200)
        self.assertEqual(self.call("open", "b")[0], 200)

    def publish(self, revision, sealed=SNAP, side="a"):
        return self.call("publish", side, revision=str(revision), sealed=sealed)[0]


class Status(StatusCase):
    def test_each_side_publishes_own_slot_and_reads_the_other(self):
        self.open_both()
        self.assertEqual(self.call("read", "b"), (200, {"joined": "1"}))
        self.assertEqual(self.publish(5), 200)
        self.assertEqual(self.call("read", "b"), (200, {"joined": "1", "revision": "5", "sealed": SNAP}))
        self.assertEqual(self.call("read", "a"), (200, {"joined": "1"}))

    def test_read_reports_joined_only_after_the_other_side_opens(self):
        self.assertEqual(self.call("open")[0], 200)
        self.assertEqual(self.call("read"), (200, {}))
        self.assertEqual(self.call("open", "b")[0], 200)
        self.assertEqual(self.call("read"), (200, {"joined": "1"}))

    def test_peek_shows_the_invite_without_claiming_it(self):
        pid = "00000000-0000-4000-8000-000000000001"
        self.assertEqual(self.request("/v3/peek", {"id": pid})[0], 404)
        self.assertEqual(self.request("/v2/create", {"id": pid, "owner": CAP_A, "invite": SNAP})[0], 201)
        self.assertEqual(self.request("/v3/peek", {"id": pid}), (200, {"invite": SNAP}))
        self.assertEqual(self.request("/v2/check", {"id": pid, "owner": CAP_A}), (200, {}))

    def test_wrong_capability_and_unknown_channel_look_alike(self):
        self.open_both()
        for action, extra in (("read", {}), ("publish", {"revision": "1", "sealed": SNAP}),
                              ("withdraw", {"revision": "1"}), ("disconnect", {})):
            self.assertEqual(self.call(action, cap=CAP_B, **extra)[0], 404, action)
            self.assertEqual(self.call(action, channel="f" * 64, **extra)[0], 404, action)

    def test_open_is_idempotent_and_slot_cannot_be_taken(self):
        self.open_both()
        self.assertEqual(self.call("open")[0], 200)
        self.assertEqual(self.call("open", cap="9" * 64)[0], 409)

    def test_revisions_only_move_forward(self):
        self.open_both()
        self.assertEqual(self.publish(5), 200)
        self.assertEqual(self.publish(5), 200)
        self.assertEqual(self.publish(5, SNAP2), 409)
        self.assertEqual(self.publish(4, SNAP2), 409)
        self.assertEqual(self.publish(6, SNAP2), 200)
        self.assertEqual(self.call("read", "b")[1], {"joined": "1", "revision": "6", "sealed": SNAP2})

    def test_withdraw_leaves_marker_and_blocks_delayed_writes(self):
        self.open_both()
        self.publish(5)
        self.assertEqual(self.call("withdraw", revision="6")[0], 200)
        self.assertEqual(self.call("withdraw", revision="6")[0], 200)
        self.assertEqual(self.call("read", "b")[1], {"joined": "1", "revision": "6", "withdrawn": "1"})
        self.assertEqual(self.publish(5), 409)
        self.assertEqual(self.publish(6), 409)
        self.assertEqual(self.publish(7), 200)

    def test_snapshot_expires_after_one_hour_but_floor_stays(self):
        self.open_both()
        self.publish(5)
        self.clock.now += 3599
        self.assertIn("sealed", self.call("read", "b")[1])
        self.clock.now += 1
        self.assertEqual(self.call("read", "b"), (200, {"joined": "1"}))
        self.assertEqual(self.publish(4), 409)

    def test_disconnect_revokes_both_directions(self):
        self.open_both()
        self.publish(5)
        self.assertEqual(self.call("disconnect", "b")[0], 200)
        self.assertEqual(self.call("disconnect", "b")[0], 200)
        for side in ("a", "b"):
            self.assertEqual(self.call("read", side)[0], 410)
            self.assertEqual(self.publish(9, side=side), 410)
            self.assertEqual(self.call("open", side)[0], 410)

    def test_channels_survive_restart_and_invite_expiry_and_store_digests(self):
        self.open_both()
        self.publish(5)
        self.stop()
        with open(self.db, "rb") as handle:
            stored = handle.read()
        self.start()
        self.assertNotIn(CAP_A.encode(), stored)
        self.clock.now += 8 * DAY
        self.assertEqual(self.publish(6), 200)

    def test_bad_status_fields(self):
        self.open_both()
        big = base64.b64encode(b"x" * 3075).decode()
        for extra in ({"revision": "-1", "sealed": SNAP}, {"revision": "01", "sealed": SNAP},
                      {"revision": "1" * 19, "sealed": SNAP}, {"revision": "1", "sealed": "no"},
                      {"revision": "1", "sealed": big}):
            self.assertEqual(self.call("publish", **extra)[0], 400, extra)
        self.assertEqual(self.call("read", "c")[0], 400)

    def test_no_logs(self):
        captured = io.StringIO()
        with contextlib.redirect_stderr(captured), contextlib.redirect_stdout(captured):
            self.open_both()
            self.publish(1)
            self.call("read", "b")
        self.assertEqual(captured.getvalue(), "")


class StatusCapacity(StatusCase):
    settings = {"max_channels": 1}

    def test_channel_count_is_bounded_until_idle(self):
        self.assertEqual(self.call("open")[0], 200)
        self.assertEqual(self.call("open", channel="f" * 64)[0], 503)
        self.assertEqual(self.call("open", "b")[0], 200)
        self.clock.now += 91 * DAY
        self.assertEqual(self.call("open", channel="f" * 64)[0], 200)


class StatusOpenThrottle(StatusCase):
    settings = {"create_burst": 2, "create_rate": 0.0001}

    def test_new_channels_are_rationed_but_reopening_is_not(self):
        self.assertEqual(self.call("open")[0], 200)
        self.assertEqual(self.call("open", channel="d" * 64)[0], 200)
        self.assertEqual(self.call("open", channel="f" * 64)[0], 429)
        self.assertEqual(self.call("open", "b")[0], 200)


if __name__ == "__main__":
    unittest.main()
