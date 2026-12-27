# GroundLoop launch and personal routing guide

## The first customer

Start with Mac developers who switch between two or more coding accounts during long coding sessions. The decision to demonstrate is simple. **Can I finish the next task before reset, and which account has room?**

> **See your next AI limit before you hit it.** Compare coding accounts in your Mac menu bar. Pin the one you're using, see when each window resets and spot a likely interruption before starting a long job.

Lead with a real workflow. Show a 75% session bar with two hours to reset, an earlier projected limit, then the weekly bar for a second account. Pin that account and show the remaining percentage in the menu bar. Pinning changes the display only. The developer still chooses the coding tool's login.

| Selling point | Evidence to show in a 30-second demo |
| --- | --- |
| One view across personal and work accounts | Two labeled accounts with distinct reset times and a pinned favorite |
| Plan the next task | Session and weekly pace markers, with the projected hit time explicitly labeled an estimate |
| Local control | Open history and hide a row. Explain Keychain access and provider requests before discovery |
| Optional developer workflow | Show the CLI choosing an eligible local router key in preview mode with synthetic budgets |

[CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/ui.md) already offers pace forecasts. [Tokscale](https://github.com/junhoyeo/tokscale) already offers token rankings. Neither feature alone establishes demand for switching. Test the combined workflow with people already managing multiple accounts. Ask which existing tool they would stop opening and observe what they actually use a week later.

Friends is a **local demo**. It includes three fictional peers, shows your live quota when available and previews disclosure settings. Friends can exchange [invitation and reply links](../README.md#invite-a-friend) to save local contacts. There are no usage uploads or real peer comparisons yet. Keep it out of the main launch promise. [Dark preview](images/friends-dark.png) · [Light preview](images/friends-light.png)

## Distribution and pricing

1. **Private beta first.** Recruit ten Mac developers, including five existing quota-tool users. Watch first launch without coaching. Aim for eight first readings within three minutes and five repeat users in week two. Ask for one example where the reading changed a decision. These are proposed tests, not observed results.
2. **Free MIT desktop app on GitHub Releases.** Offer a universal signed ZIP with SHA-256, versioned notes, minimum macOS, permissions, uninstall instructions and a short demo. Use [Apple Developer ID and notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and verify the downloaded artifact on clean Macs. Audit the [release script](../Scripts/release.sh) before building a public release. Never ask beta users to create their own signing identities.
3. **Homebrew as a second install path.** Publish a [maintainer tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) with a versioned cask and checksum pointing to that same release. Test clean install, upgrade and uninstall. Keep direct download available to non-Homebrew users. Defer the Mac App Store until account discovery can work with the intended sandbox permissions.
4. **Launch where the workflow is familiar.** Start with the GitHub README and a short screen recording. After the beta, post a runnable [Show HN](https://news.ycombinator.com/showhn.html) demo. Try r/macapps separately after checking community posting rules. Compare visits, downloads and voluntary week-two follow-ups by channel. Do not collect prompts or per-account usage for marketing.
5. **Monetization experiment.** Keep local monitoring and CLI free. Interview three team owners about paid managed groups, access controls, audit records and spend policies. Test a $5 per active member monthly offer with two willing teams before building hosted billing. This is a pricing hypothesis. Avoid charging by tokens consumed or claiming that unused allowances are transferable.

**Release gate.** Review the existing provider credential discovery and refresh paths before inviting external testers. [Anthropic's rules](https://code.claude.com/docs/en/legal-and-compliance) restrict third-party handling of Claude.ai session credentials. [OpenAI's terms](https://openai.com/policies/terms-of-use/) prohibit circumventing usage restrictions. Personal ownership does not settle those questions. Ship only approved integrations and document provider-specific access. See the [peer plan](peer-plan.md) for the separate organization pilot.

## Personal OmniRoute mode

This is a CLI feature. It chooses among your own **API spending budgets** for one provider and one request. It does not transfer subscription credits, reconfigure the Mac app, read its Keychain or rotate Claude/ChatGPT logins. An unused daily dollar cap resetting tomorrow is spending permission. Using it can create a new charge.

### Setup

See the [10% budget example](omniroute-10-percent.md) for weekly reset configuration and limitations.

Use a trusted local [OmniRoute](https://github.com/cheaper-inference/OmniRoute) instance on 127.0.0.1. The implementation targets the [usage command contract](https://github.com/cheaper-inference/OmniRoute/blob/9ecddd15a1/src/lib/usage/internalUsageCommand.ts) and [per-key limits](https://github.com/cheaper-inference/OmniRoute/blob/9ecddd15a1/src/lib/usage/apiKeyUsageLimits.ts) from the inspected checkout.

- Configure your OpenAI or Anthropic **API** connections in OmniRoute. For each budget create a separate local router key restricted to one connection and the same allowed model. Enable allowUsageCommand and at least one daily or weekly USD limit. Disable fallback, retries, shadow calls, routing aliases and content logs for this pilot.
- Use a secret manager to inject only those scoped **router keys** into the CLI process as GL_OMNI_OPENAI_A, GL_OMNI_OPENAI_B or GL_OMNI_ANTHROPIC_A and GL_OMNI_ANTHROPIC_B. Suffixes may contain uppercase ASCII letters, digits and underscores. Never use raw upstream keys here. The name selects a group. GroundLoop cannot verify ownership or upstream bindings from the summary endpoint.
- Build first, then inject secrets only for the installed or built executable. By default it checks port 20128. Override with --port only for a trusted local router.

~~~bash
swift build --product groundloop
.build/debug/groundloop omniroute openai --cost 0.25 --reserve 2
.build/debug/groundloop omniroute anthropic --cost 0.25 --reserve 2
~~~

These commands perform local usage GETs and print just the winning variable name. No prompt is sent. Every run checks all matching keys. An inaccessible key aborts the check. Disabled, unpriced, exceeded and expired budgets are ineligible. Every configured window must cover the estimated request plus reserve. The earliest upcoming reset must fall within 48 hours. Ties favor greater usable headroom, then alphabetical key name. Daily windows often reset together, so the weekly cap can be the deciding constraint.

Example with a $2 reserve and $0.25 estimate. A resets in four hours and has $3 daily and $2.10 weekly left. B resets in eight hours and has $5 daily and $4 weekly left. B wins because A cannot preserve the weekly reserve.

### Optional paid request

Only after verifying the router configuration, substitute a supported bare model ID and a conservative cost bound. This command reads one prompt from stdin and **can incur charges**.

~~~bash
printf '%s' 'Reply with one word.' | .build/debug/groundloop omniroute openai \
  --cost 0.25 --reserve 2 --send-model YOUR_MODEL_ID --max-tokens 32
~~~

The CLI sends one non-streaming chat request to /v1/chat/completions with the provider prefix added. It returns the raw JSON response. No application-level retries or redirects. Check the router ledger before retrying an uncertain result. The local router and upstream provider receive the prompt. This is separate from Friends.

**Limitations.** The cost is your estimate. A lookup cannot reserve funds or prevent concurrent spending. Enforce actual limits in the router and upstream billing controls. The usage response lacks reliable connection freshness and binding evidence. Avoid unattended parallel dispatch. Next steps are atomic reservations, cost reconciliation, verified connection scope and an opt-in dashboard. Keep peer access off.

### Reproduce the checks

~~~bash
swift test
swift build --product groundloop
python3 Scripts/test-omniroute.py
~~~

The script uses a temporary loopback mock and synthetic keys. It checks both providers, reserve boundaries, denied redirects and which key actually submits the prompt. It does not contact a live provider.
