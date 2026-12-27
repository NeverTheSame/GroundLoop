# GroundLoop pairing relay

Passes two encrypted blobs between the person who made an invite link and the one person who opens it.
Python 3 standard library and SQLite. Run **exactly one instance**: the database and rate limits are local.

```bash
cd Relay && python3 -m unittest test_server
DB_PATH=/tmp/relay.db python3 server.py   # listens on :8080
```

On Fly: mount a volume at `/data`, keep one machine, serve over HTTPS only.

## API

All `/v2/*` calls are `POST` with `Content-Type: application/json` and exactly the listed fields.
`id` is a lowercase UUID. `owner` and `claim` are independent random 64-character lowercase hex tokens.
`invite` and `reply` are standard base64 of AES-GCM combined data, at most 2048 characters.

| Call | Fields | Result |
|---|---|---|
| `/v2/create` | `id owner invite` | 201 `{}`. An identical retry is 201; different data for the same id is 409 |
| `/v2/join` | `id reply claim` | 200 `{"invite"}`. Same claim and reply may retry; anything else is 409 |
| `/v2/check` | `id owner` | 200 `{}` while pending, 200 `{"reply"}` once claimed |
| `/v2/cancel` | `id owner` | 200 `{}` if pending, 409 if claimed |
| `GET /health` | | 200 `{}` |

404 means unknown, expired, cancelled or wrong owner. Pending invites last 24 hours; claimed ones 7 days from the claim.
Other statuses: 400, 411, 413, 415 (bad request), 429 (throttled), 500 (storage), 503 (store full, create only).

## Limits

- Per client (IPv4 address or IPv6 /64): burst 60, then 1 request per second. Creates: burst 20, then 1 per minute.
- All clients together: burst 200, then 50 per second.
- 10,000 stored invites, 64 open connections, 8 KiB bodies, 10 seconds per request.

No request logs. Only hashes of `owner` and `claim` are stored.
`CLIENT_IP_HEADER` names the proxy header holding the client address; the Dockerfile sets Fly's.
Unset it anywhere a client could send that header itself.
