# GroundLoop

**Will your AI coding quota last until the next reset?** GroundLoop puts Claude, Codex and other coding accounts in one macOS menu. Check which limit is closest, compare work and personal accounts, and see when you might run out.

## Read the menu at a glance

```text
Claude · Work                             Example
Session    ██████████████░░░░░░   70% used   resets 14:00
           At current rate, limit hit at 12:34
Weekly     ████████░░░░░░░░░░░░   40% used   resets Fri

Codex · Personal
Session    ████░░░░░░░░░░░░░░░░   20% used   resets 15:00
```

Here the Claude session could run out before 14:00 even though the weekly allowance has plenty left. The warning is an estimate based on pace. It changes as you work. Each bar describes its own limit, so adding percentages across rows won't give you a token count.

Detach the panel to keep it visible while you code. Use the history chart to see how usage changed over time. The app refreshes periodically, and you can refresh manually.

## Get started on a Mac

### Install with a coding agent

Give a coding agent running on your Mac this prompt:

> Install GroundLoop from https://github.com/NeverTheSame/GroundLoop on this Mac. Read the repository’s AGENTS.md first, follow its installation steps, and verify the installed app. Leave account setup to me.

The [agent installation guide](AGENTS.md) defaults to `~/Applications` for a new install. It also covers updates and CLI-only builds.

### Install from Terminal

You'll need **macOS 14 or later**, **Swift 6 or later** and an existing login in a supported tool. Check your toolchain with `swift --version`.

```bash
git clone https://github.com/NeverTheSame/GroundLoop.git
cd GroundLoop
./Scripts/install-menubar.sh
```

On another Mac, use the same commands and sign in to your tools there. If you already have a checkout, quit GroundLoop and run `git pull --ff-only` and `./Scripts/install-menubar.sh` from that checkout instead.

The script builds and signs the app, replaces any installation in `/Applications` and launches it. It may create a local signing certificate and request your Mac password. Quit any running copy first.

1. Open GroundLoop in the menu bar. Choose **Discover Now** to import available credentials, or use **+** to add one account.
2. Review any Keychain prompts. Only grant access to credentials you intend to use.
3. Refresh and check for a usage bar. For automatic startup, right-click the menu bar icon and choose **Launch at Login**. This requires the installed app bundle.

Prefer the terminal? From the repository root, try one provider first.

```bash
swift run groundloop discover codex
swift run groundloop account
```

Omit `codex` to scan all supported sources. Discovery **saves** accounts. The second command fetches current usage for stored accounts.

## How it works

```mermaid
flowchart LR
    A[Local logins] -->|Discover| B[macOS Keychain]
    C[Manual entry] --> B
    B --> D[GroundLoop on your Mac]
    D <-->|Authenticated usage checks| E[Provider or local service]
    D --> F[Menu bar and CLI]
    D -->|Menu bar snapshots| G[Local history]
```

GroundLoop checks usage independently of your coding requests. The menu bar app doesn't route prompts or pool subscriptions. The optional [OmniRoute CLI](docs/launch-and-routing.md#personal-omniroute-mode) can choose among your own API budgets and send one prompt only when explicitly requested. The menu bar app stores history separately from credentials in `~/Library/Application Support/GroundLoop/history.json`. Treat this file as private.

| Service | Where discovery looks | Usage checks |
| --- | --- | --- |
| Claude | Keychain and Claude credentials file | Yes |
| OpenAI Codex | `auth.json` in `CODEX_HOME`, `~/.config/codex` or `~/.codex` | Yes |
| GitHub Copilot | GitHub CLI Keychain entry | Yes |
| Cursor | Local editor database; newer versions also need Keychain access to "Cursor Safe Storage" | Yes |
| Antigravity | Running language server | Yes |
| GLM | Claude settings for GLM | Yes |
| OpenRouter | Add an API key manually | Yes |
| Windsurf | Local editor database | Discovery only |

Metrics vary by provider and plan. If discovery finds nothing, sign in to the original tool and retry. For Antigravity, keep the tool running. If a saved login expires, sign in again and rediscover it.

## Invite a friend

Both Macs need **GroundLoop 1.1.0 or newer** and internet access. Open the two-person icon in the footer and choose **Invite friends**. You can change the suggested nickname.

1. **You** click **Create invite**, then **Share** or **Copy link**. Send it privately to one person.
2. **Your friend** opens the link or pastes it into **Invite friends** and clicks **Join**. That's it. No return link.

Look for **Connected** under **Connections**. The sender checks every six seconds while the invite sheet is open and about every 45 seconds in the background. Use **Check now** for an immediate refresh. If the sender is offline, reopen GroundLoop within seven days after your friend joins. If a connection drops on the receiving Mac, **Retry join** resumes the same attempt.

**Upgrading from 1.0?** Create a fresh invite. Old two-step links cannot update the other Mac. Existing local contacts are preserved. Removing a contact affects this Mac only.

**Privacy.** Anyone with the link can claim it once within 24 hours. Cancel unused links. GroundLoop sends encrypted nicknames and random contact IDs to the [pairing relay](Relay/README.md) on Fly.io. The decryption key stays in the link. The relay sees network metadata and stores encrypted contact cards until expiry, up to seven days after a successful join. Nicknames are unverified. A connection grants no quota, account or prompt access.

The **Sample board** uses fictional data. Friends appear under **My friends**. Demo sharing switches are previews only. Token totals do not sync, and quota status syncs only with the experimental setting below.

[View the dashboard in dark mode](docs/images/friends-dark.png) · [Light mode](docs/images/friends-light.png)

### Friend status sharing (experimental, off by default)

Not available yet: it has no switch in the app until the checks below are done. Once on, pair with a new invite, or use **Upgrade sharing** once on an existing friend. Then **Choose what to share** for each friend: a level only (OK, Near limit, At limit) or a rounded percentage and reset. Dollar amounts, account names, IDs, tokens and history are never sent. Readings are encrypted between the two Macs; the relay keeps only the latest sealed snapshot for up to one hour. **Stop sharing** removes it. It does not transfer quota. It has not had a security review or a two-Mac release check, and the relay must be deployed with the `/v3` routes first.

## For developers

Run `./Scripts/dev-run.sh` for a signed development build, or add `--release`. A stable signing identity can reduce repeated Keychain prompts across builds. See the [certificate script](Scripts/create-signing-cert.sh) or set `CODESIGN_IDENTITY` to your existing identity. Run `swift test` for the test suite.

The [Swift package](Package.swift) also exposes the GroundLoop library. In an async throwing context, this example imports available accounts and reads their metrics.

```swift
import GroundLoop

let gl = GroundLoop()
try await gl.setup()

let imported = try await gl.discoverAndImport()
print("Found \(imported.count) accounts")

let results = await gl.fetchAllUsage()
for result in results {
    switch result {
    case .success(let usage):
        print("\(usage.account.service): \(usage.metrics.count) metrics")
    case .failure(let error):
        print("Error: \(error)")
    }
}
```

See the [roadmap](ROADMAP.md) and [limit projection design](docs/superpowers/specs/2026-11-19-limit-projection-design.md).

## Credits

GroundLoop grew out of [LLMUsage](https://github.com/phimage/LLMUsage) by Eric Marchand and is developed separately. [MIT license](LICENSE).

## Releasing

On a Mac with Xcode, run `./Scripts/release.sh --dry-run` to build an ad-hoc signed universal ZIP for Apple silicon and Intel. The script replaces the contents of `dist/`. This local build is not notarized.

For distribution, configure a Developer ID Application identity and a notarytool profile named `groundloop-notary`. Review the [release script](Scripts/release.sh) before running it without `--dry-run`, which submits the app to Apple for notarization. Verify the downloaded ZIP on a clean Mac before announcing it.
