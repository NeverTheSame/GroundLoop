# Friends that show useful quota status

Implementation proposal against f993d48. No deployment or sharing is enabled by this document.

**Goal:** A friend who chooses to share a Claude monthly spend reading can see exactly what will be sent. The other Mac displays the percentage, scope and age within one minute of a successful upload. Neither side has to share in return. No credentials, money or inference capacity change hands.

## What the user should see

Open **Friends → My friends** by default. Separate connection state from what the other person has published. Show all shared providers together so a Codex selection cannot hide a friend's Claude reading. Keep the fictional leaderboard behind an explicit **Demo** action.

Illustrative state after one friend has enabled exact sharing:

~~~text
My friends                                      Invite friends

You          Codex    Session        81% used   Resets in 1h 12m    Just now
             Codex    Weekly         43% used   Resets in 2d 4h     Just now

Alex         Connected                         Updated 3 min ago
             Claude   Monthly spend  34% used   Reset unknown

Sharing with Alex: Off                         Choose what to share
~~~

Use one row per window. Never rank unrelated limits. A monthly spending limit measures money, while a session percentage measures use of that session's allowance. No promised time remaining when the reset is unknown. Hide rank, model, week picker, token columns and token switches on real contacts until real token counts exist.

| Observation | Display and action |
| --- | --- |
| Local contact without pairing | Local only · Invite |
| Paired by the current v2 app, no channel keys | Connected · Upgrade sharing |
| Channel ready, no incoming publication | Connected · No status received |
| Only one direction enabled | Show their incoming status separately from your outgoing setting |
| Explicitly withdrawn by sender | Sharing stopped · remove previous readings |
| Provider refresh failed | Last good reading with its original age, then stale or expired |
| Relay offline | Last sync failed · Retry. Preserve contact and indicate any pending deletion |

Never infer “Private” from an absence of data. “No status received” could mean offline, unsupported version, missing provider or no consent.

## Why the current app cannot do this

- [PeersDashboardViewModel.swift](../Sources/groundloop-menubar/PeersDashboardViewModel.swift#L198-L230) sets every real peer to sharesTotals=false and passes no events. The local status takes the highest percentage across the selected provider's accounts and windows. It cannot identify the limiting window.
- [PeersDashboardView.swift](../Sources/groundloop-menubar/Views/PeersDashboardView.swift#L143-L170) renders the resulting Private state and a local disclosure preview. [The relay](../Relay/server.py#L154-L157) has four pairing operations and no status service.
- [RemotePairing.swift](../Sources/GroundLoop/Peers/RemotePairing.swift#L78-L115) exchanges contact cards. [Join](../Sources/groundloop-menubar/PeersDashboardViewModel.swift#L60-L64) clears retry state and [confirmation](../Sources/groundloop-menubar/PeersDashboardViewModel.swift#L112-L118) forgets the invitation. A paired contact alone cannot authenticate a future update.
- [ClaudeClient.swift](../Sources/GroundLoop/API/ClaudeClient.swift#L103-L116) already calculates monthly spend percentage and supplies no reset. [CodexClient.swift](../Sources/GroundLoop/API/CodexClient.swift#L55-L103) exposes separate limits. [History](../Sources/groundloop-menubar/History/UsageHistoryStore.swift#L8-L12) stores percentages. None of these is a request token ledger.

## Implementation order

### 1. Fix the screen before adding a network dependency

- [ ] Add a typed window identifier to UsageMetric with a backward-compatible default. Set it in ClaudeClient and CodexClient. Start with session, weekly and Claude monthly spend. Exclude credits, dollars, per-model extras and unknown types by default.
- [ ] Build a separate QuotaStatus projection in Sources/GroundLoop/Peers. Use the provider fetch timestamp, never the UI refresh time. Read only successful, current snapshots. Do not combine accounts. Show local account labels only on the owner's Mac.
- [ ] Split PeersDashboardView into the real status list and sample leaderboard. Show the local readings even with no peers. Display connection state independently. Remove demo consent controls from the real list.
- [ ] Test monthly-only Claude, simultaneous Codex windows, missing reset, missing data, multiple accounts, over-limit spending and expired windows. A nil value must never appear as zero.

**Exit:** a previously paired friend appears as connected with a clear next action. No empty token table, fake rank or inferred privacy decision. No new status network calls.

### 2. Establish a durable, private channel

- [ ] Keep v2 pairing functional. Add a versioned v3 exchange for new pairs using an established authenticated key agreement implementation with fresh device keys per pair. Bind both identities, roles and protocol version to the handshake. Store durable private keys and relay capabilities in the macOS Keychain. Persist only opaque references in FriendBook. Never derive access from a public contact ID or reuse the invite URL as a permanent secret.
- [ ] For existing pairs, preserve names and display **Upgrade sharing**. One person sends a single upgrade link privately. The other opens it and joins. Bind the upgrade to the expected stored contact on each side. Reject mismatches, including same-name strangers. Update the existing row atomically, with no duplicate, no reply link and no implicit consent. If identity was lost, require fresh pairing. Explain this one-time step before sending.
- [ ] Authenticate relay access separately per direction. Each participant can publish only their own status and read only the other participant's. Use random scoped capabilities, store server-side digests, enforce TLS, reject redirects and fail closed on invalid credentials. Use reviewed library primitives for authenticated encryption, unique nonces and context binding. Include replay and tampering tests. Require a security review before enabling real sharing.
- [ ] Handle a locked Keychain, denied access or [changed signing identity](../Scripts/bundle-menubar.sh#L5-L13) as **Sync paused**. Never discard keys, silently re-pair or prompt on each poll. Let the user unlock and resume from the foreground. Test denial, retry and upgrade on both Macs.
- [ ] Stage the new service separately and preserve deployed pairing data. The current relay has a single SQLite volume. Verify upgrade, restart and rollback against a disposable copy before production changes.

**Exit:** two synthetic clients retain access across restarts and invite expiry. A third client, old invite or guessed contact ID grants no status access. Losing a device key offers recovery instead of silently changing identity.

### 3. Let the sender choose exactly what leaves the Mac

- [ ] Give each contact an independent **Choose what to share** sheet. Default off, including after upgrades. Select one local account per provider, then individual windows. Offer **Status only** or **Percentage and reset**. No global switch that silently includes future accounts.
- [ ] Preview the exact fields and recipient in plain language. For status only send OK, Near limit (80% or more) or At limit (100%). Omit percentage and reset. For exact mode send rounded percentage and known reset, never dollar values. Preserve unavailable resets. Confirm with **Start sharing**.
- [ ] Use a strict payload allowlist. Inside encryption include schema version, revision, observation time and a list of provider, window, mode and permitted values. No aliases, plan names, prompts, account IDs, raw API data, machine paths, balances, credentials or history. Never serialize UsageData or the account object for transport.
- [ ] On local account removal, provider mismatch or reauthorization with a changed identity, suspend the affected disclosure and require selection again. A change to more restrictive settings must clear omitted windows at the receiver.

**Exit:** captured synthetic payloads decrypt to exactly what the preview promised. Existing preview switches start off. A friend can receive without publishing. When neither side enables status, no quota data is uploaded.

### 4. Deliver updates and make failures visible

- [ ] Add dedicated status routes in Relay/server.py, with tests in Relay/test_server.py. Use HTTPS POST requests for publish, read, withdraw and disconnect. Keep secrets out of paths, query strings and logs. Limit body size, rate, channel count and retention. Store only the latest sealed snapshot per direction, revision, expiry and minimal routing metadata. Never keep a status history.
- [ ] Make writes atomic. Reject lower revisions, accept identical retries and reject conflicting duplicates. Replace the whole previous snapshot. Retain a revision floor after deletion to block delayed writes. Disconnect invalidates both directions. Keep v2 invite records and their expiry independent.
- [ ] Add a sync actor in Sources/GroundLoop/Peers, wired to successful MenuBarViewModel refreshes and application startup. Upload immediately on consent or a new successful reading. Coalesce changes and keep only the newest pending update. Never poll the provider just because Friends is open. Read on open, every 30 seconds while visible and every 5 minutes in the background when a channel is enabled. Back off with jitter on failure. Recheck on wake. Separate last provider observation, last upload and last remote read.
- [ ] Respect the [configured refresh interval](../Sources/groundloop-menubar/Views/PreferencesView.swift#L43-L49). For intervals of 15 minutes or longer, explain before opt-in that readings may go stale or expire between refreshes. Offer an explicit five-minute refresh for the selected account while sharing, keeping the original interval for all others. Restore the original schedule when sharing stops. Honor provider rate limits and cooldowns. Test both choices at 15, 30 and 60 minutes.
- [ ] Mark readings stale after 15 minutes. Hide at the earlier of reset or one hour after observation. Enforce a one-hour maximum server TTL as well. Never refresh stale observations by retransmitting them. Discard invalid, future or replayed values.
- [ ] On **Stop sharing**, stop publishing immediately, cancel queued updates, delete remote status and send a withdrawal marker. If offline, persist the deletion request and display **Removal pending** until confirmed. Purge the recipient cache on the next read or expiry. Do not promise erasure of previously viewed data. **Disconnect** revokes channel access and clears local secrets after revocation or a safe retry handoff.
- [ ] Add a small **Activity** panel with timestamps for paired, published, received, paused, expired and failed. Record only event class, time and safe error category. Keep a bounded local log. No links, payloads, nicknames, keys or readings in diagnostics.

**Exit:** one healthy client sees the other's new publication within 60 seconds while Friends is open. Offline senders, delayed deletes, restart, provider errors and relay outages show accurate state. A paired row never silently turns into a guessed status.

### 5. Release only after a real two-Mac check

- [ ] Run Swift tests, relay tests and two independent synthetic clients through staging. Assert no plaintext statuses in the database or logs. Verify an unauthorized device cannot read, overwrite or withdraw another person's status.
- [ ] Upgrade an existing v2 pair on two Macs on different networks. Confirm both retain their original friend entry. With sharing off, neither sees a reading. Enable only one direction. Confirm a synthetic Claude monthly-only reading of 34% appears on the other Mac with age and no invented reset.
- [ ] Switch to coarse mode and confirm the exact figure disappears. Enable Codex separately and compare session and weekly against the source. Stop sharing offline, reconnect and confirm deletion. Repeat after relaunch. Test an older app against the new relay.
- [ ] Ship behind an off-by-default status feature flag. Roll back by disabling publication, retaining withdrawal support and preserving invitations. Update README, privacy copy, version and installation guide. Release matching builds for both Macs.

## Later — actual tokens

Only after status works, add optional local token sources with explicit permission and stable request IDs. Deduplicate imports, separate cached input and output, reconcile totals against known fixtures and show incomplete coverage. Never turn quota percentages into token counts. Ask for separate weekly-total consent. Show rankings only for compatible periods and model scopes. Keep quota routing, spending authority and contribution points outside this feature.
