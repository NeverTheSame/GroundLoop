# GroundLoop for friends on macOS

Product and engineering proposal · 26 December 2026 · No peer service is live.

**Start with a private group of two to eight developers.** Give each person an answer to “How much did I use this week compared with friends?” Then test “Who helped another member finish work?” Only the second question earns contribution points. Keep the solo app usable offline without a GroundLoop account.

## What can actually be shared?

| Situation | Product decision |
| --- | --- |
| Two friends with personal Claude or ChatGPT plans | Share optional usage summaries. Each runs work under their own identity. A reset in 48 hours can trigger a private reminder to volunteer for a task. Never forward a friend's requests through the volunteer's login. |
| Members of one eligible workspace | Link to the provider's own pooled credit controls. Do not attribute a pooled charge to a donor without an allocation record. |
| Organization running an approved API application | Pilot expiring internal budget allocations for authorized users of that application. The organization pays. A member releases spending authority, with no transfer of provider credits. |
| Future provider transfer feature | Require written permission, a documented delegation API, revocation and attributable receipts before enabling any personal-plan automation. No such mechanism was verified. |

[OpenAI terms](https://openai.com/policies/terms-of-use/) and [Anthropic consumer terms](https://www.anthropic.com/legal/consumer-terms) prohibit making accounts available to others. Keeping the password on the donor's Mac doesn't resolve that restriction. [OpenAI Business](https://help.openai.com/en/articles/12642688-chatgpt-rate-card-for-plus-pro-and-business) and [Claude Team and Enterprise](https://support.claude.com/en/articles/12005970-manage-usage-credits-for-team-and-seat-based-enterprise-plans) describe additional workspace credits. These can cost money even when a teammate has unused included allowance.

**Before public promotion**, review the existing [Claude OAuth client](../Sources/GroundLoop/API/ClaudeClient.swift#L6-L29) and [Codex backend endpoint](../Sources/GroundLoop/API/CodexClient.swift#L6-L23). [Anthropic's authentication rules](https://code.claude.com/docs/en/legal-and-compliance) explicitly restrict collecting or storing Claude.ai credentials and routing subscription requests. Disable unapproved paths in distributed builds, including discovery and refresh. Obtain confirmation for each integration or use permitted local exports and links to provider settings. Treat unknown access as unavailable. Never send existing credentials to a peer server.

[OpenAI's services agreement](https://openai.com/policies/services-agreement/) and [Anthropic's commercial terms](https://www.anthropic.com/legal/commercial-terms) describe customer applications. Verify the specific organization, intended users, client and use case before any paid pilot. Exclude resale, arbitrary API passthrough and third-party Claude Code intermediation. A router adds no permissions.

## Market and launch plan

This is desk research. The projects below demonstrate existing supply. Demand for a private board, willingness to install and willingness to pay remain untested.

| Alternative | What developers already get | Implication for GroundLoop |
| --- | --- | --- |
| [CodexBar](https://github.com/steipete/CodexBar) | Mac menu bar limits, reset times, many providers and a Homebrew cask | Match install convenience. Lead the demo with a pace warning and a private comparison. |
| [Tokscale](https://github.com/junhoyeo/tokscale) | Cross-agent token tracking and a global leaderboard with public profiles | Test whether friends who avoid public profiles will compare within an invite-only group. |
| [Provider workspace credits](https://support.claude.com/en/articles/12005970-manage-usage-credits-for-team-and-seat-based-enterprise-plans) | Native admin spending controls | Interview team owners about allocation and attribution before investing in routing. |
| [OmniRoute](https://github.com/cheaper-inference/OmniRoute) | Compatible endpoints, model routing, fallback and quota strategies | Reuse a tightly scoped routing adapter only if it improves on a direct API call. |

**First audience.** Mac developers who alternate between Claude Code and Codex, especially pairs working on the same side project. Recruit five pairs from existing developer circles. Ask each to recall their last unexpected limit, show their workaround and explain which numbers they would hide. Interview three workspace owners separately about unused allocations and who can approve spending. Avoid managerial productivity rankings.

**Launch copy for the peer beta.** “Will your coding quota last until reset? Check the pace in your Mac menu bar. Invite a friend to compare this week's totals. Pick what they see before you share.”

| Experiment | Execution | Decision after 14 days |
| --- | --- | --- |
| Installation | Publish a signed, notarized app with checksum and uninstall instructions on GitHub Releases. Test on a clean Mac, then offer a Homebrew tap. Record a 30-second demo using synthetic data. | At least 8 of 10 observed testers reach a first reading in under 3 minutes without help. Otherwise fix onboarding. |
| Private invitations | Show five pairs a preview of the exact outgoing data. Ask one member to invite the other. | At least 3 pairs both view the board in days 1–7 and again in days 8–14. Otherwise interview dropouts before expanding. |
| Wider reach | After the privacy review, try a Show HN demo and a rules-compliant r/macapps post one week apart. Compare a quota-warning headline with a private-board headline using separate landing links. | Compare activated pairs per 100 unique visits over equal windows. Below 100 visits per channel, report raw counts only. Channel differences confound headline effects. |

Use voluntary tester diaries or consented event counts for first reading, invite redemption and board view. Keep acquisition data separate from usage. Never put invite secrets in analytics. Keep solo and friend features free during validation. Test paid organization controls only if at least two owners offer a supervised pilot. No outreach or publishing is part of this document.

## What friends see

1. Open **Friends → Create group**. Choose an alias and preview visibility. Default to sharing nothing. Choose provider, account locally, weekly totals and optionally a coarse quota status. Each group has separate consent.
2. Copy a single-use link. The recipient signs in with their own GroundLoop identity, sees the group and inviter, then accepts and chooses what to disclose. Membership grants no spending rights.
3. Open a detachable board. Switch between **Usage** and **Contributions**, filter by provider, model and week, and click a row for the calculation. Pause sharing, remove a member, revoke an invite or leave from the same window.

```text
Weekend build · Usage · OpenAI · same model · Mon–Sun UTC
Rank  Member    Input    Output   Total    Status       Updated
  1   Jules      100k       20k    120k    On pace      3m ago
  2   You         70k       20k     90k    At risk      6m ago
  –   Sam          —         —       —     Private      —

You are 30k below Jules. Counts are self-reported.
```

Rank consenting members by input plus output within the selected scope, with ties sharing rank. Show sample size and coverage. Count cached input once, show cache detail separately and avoid double-counting reasoning already included in output. Separate all-model totals are descriptive only. Hide missing data, exclude stale uploads over 24 hours from live rank and mark incomplete weeks. Quota-only users can share status without a token rank. Never infer effort, productivity or dollar savings from volume.

## Build the data path

[HistorySnapshot](../Sources/groundloop-menubar/History/UsageHistoryStore.swift#L4-L39) keeps sampled percentages, labels and account IDs. [Claude](../Sources/GroundLoop/API/ClaudeClient.swift#L55-L103) and [Codex](../Sources/GroundLoop/API/CodexClient.swift#L45-L112) expose different windows. An hourly change from 40% to 55% cannot establish how many tokens were consumed. Never upload history.json or serialize account objects.

```mermaid
flowchart LR
    A[Approved local usage source] --> B[Swift normalizer]
    B --> C[Local totals and preview]
    C -->|Consent per group| D[Daily aggregate API]
    D --> E[Private board]
    F[Approved organization app] --> G[Budget check]
    G --> H[Optional OmniRoute adapter]
    H --> I[Organization API account]
    I -->|Usage receipt| J[Reconciliation ledger]
    J -->|Settled contributions| E
```

- **Mac.** Add UsageEvent and provider adapters under Sources/GroundLoop. Start with opt-in file selection for permitted Claude Code and Codex usage exports. Validate sample schemas before promising live support. Parse locally, discard content, deduplicate stable request IDs locally and handle cumulative counters by session deltas. Quarantine ambiguous resets, repeated exports without IDs and unknown models. Support one publishing Mac per member initially. Never sum overlapping local and gateway sources.
- **Sync.** Add a Friends view and separate sync actor under Sources/groundloop-menubar. Use Sign in with Apple for identity, short-lived sessions and Keychain storage separate from provider credentials. Queue only approved daily aggregates. Replace on higher revision, retry with backoff and discard pending writes on consent withdrawal. A server outage must leave local refresh working.
- **Service.** Start with a single HTTPS service and PostgreSQL. Store groups, memberships, invites, consents and daily_usage. Authorize every read and write against current membership. Owners manage access, members write only their own rows. Redeem random 256-bit invite secrets by digest in one transaction, expire after 24 hours, rate-limit attempts and redact URLs. Require explicit confirmation so link previews cannot redeem.
- **Contracts.** POST /groups, POST /groups/{id}/invites, POST /invites/redeem, PUT /groups/{id}/me/days/{date}, GET /groups/{id}/board?week=YYYY-MM-DD and DELETE /groups/{id}/me. Daily payload contains revision, consent version and buckets of provider, model, input, output, optional status and coverage. Reject unknown fields, negatives, future dates and stale consent versions. Derive member from session. Use server UTC Monday boundaries and deterministic ranking.
- **Privacy.** No prompts, repo paths, email addresses, provider IDs, credentials or raw logs in board data. Show a warning that even coarse activity can reveal work patterns. Purge daily summaries after 35 days. On leave or withdrawal hide immediately, purge affected rows within 24 hours and invalidate cached boards. Keep required organization billing records separately under an agreed retention policy, removing public attribution.

## Later pilot — release unused budget within 48 hours

An admin assigns an expiring internal API budget to a member. Both the admin and member must opt in, set a reserve and cap, and name eligible recipients and models. Default cap is zero. Recipients explicitly select the sponsored application and see who pays and where content goes. Never switch a private coding session silently.

```text
available = max(0, allocation - settled - pending - outstanding_offers - reserve)
new_offer = min(available, max(0, cycle_cap - already_offered_this_cycle))
```

Evaluate hourly and on budget changes only when 0 < time to expiry ≤ 48 hours. Use integer micro-USD, server time and a locked allocation row. Count each amount in exactly one state. A $20 allocation with $9 spent, $2 pending, $5 reserved and a $3 cap releases $3. If a peer uses $1.20, only $1.20 earns credit. Cancel unused offers at expiry or revocation. Do not interrupt already authorized calls, and keep their holds until reconciled.

1. Select earliest expiry first within the same organization, provider and allowed model. Exclude self-use. Enforce recipient, organization and offer limits atomically. Reserve a worst-case charge including input, bounded output and all billable extras. Reject unbounded costs.
2. Store an idempotent request ID and immutable offer attribution before dispatch. Use a pinned, isolated OmniRoute version with only the approved organization API connection. Disable prompt logging, caching, automatic retries, fallback and multi-call modes. Verify those controls in a sandbox. If isolation or receipt mapping fails, skip the adapter and keep routing off.
3. Match final provider request ID, model, usage and versioned price to the hold. Settle once and return unused funds to the offer if still valid. For streaming disconnects or missing receipts, freeze the hold for reconciliation. Never retry uncertain charges. Stop new spending on discrepancies, expired authorization or admin kill switch.
4. Reconcile to organization billing daily. Only scored requests with confirmed usage appear as shared tokens. Track unmatched spend separately. Keep personal subscription data completely outside this path.

## How contribution grades work

Rank within one organization per UTC week. Display **tokens supplied**, **tokens received**, distinct recipients and **points** separately. The organization funded the work. Credit the member who released the allocation. Give no points for offers, personal usage, failed calls, self-use or unverified uploads.

- Sum eligible net settled USD per donor and recipient per week. Cap each pair at $2 and the donor at $10 across pairs. Award one point per complete $0.10 after aggregation. Use the original request week for corrections. These are pilot thresholds, with no cash value.
- Bronze starts at 1 point, Silver at 20 and Gold at 50 with at least three recipients. Below Gold's recipient threshold keep Silver. Equal scores share rank. Show the scorer version and the capped amount. Lock rules for the week.
- Example: Jules supplies 80k input and 10k output tokens to Sam for $2.40 and 30k input and 5k output to Lee for $1.20. The board shows **125k supplied, 2 recipients, 32 points, Silver**. A $0.20 refund on Lee's charge reduces the score to 30. Pricing here is illustrative.
- Cost weighting favors expensive models. Restrict eligible models and prices in advance, flag reciprocal bursts and repeated tiny jobs for review, and provide a dispute action. Audit reversals as new ledger entries. Pause rankings if pilots report artificial workloads or pressure to spend.

## Delivery order and release checks

| Milestone | Work and exit test |
| --- | --- |
| 0 · Provider review | Record approved sources per provider. Test a clean install with disallowed integrations disabled. Compare counts to sanitized fixtures for both providers, including cached tokens, counter resets and reimports. |
| 1 · Local prototype | Build preview and mock board. With sharing off, verify zero requests to the peer service. Confirm missing counts stay unknown. |
| 2 · Friends beta | Ship invite, sync, ranking and deletion behind a flag. Race two invite redemptions and require one success. Test cross-group denial, offline replay, ties, week rollover and withdrawal during sync. Run the five-pair pilot. |
| 3 · Shadow ledger | Simulate budgets with no paid traffic. Test 48-hour boundary, reserve, competing requests for the last cent, duplicate receipts, refunds and the 32-point example. Require zero overspend and identical scores on replay. |
| 4 · Controlled API pilot | After contract and admin approval, test one provider at a time with a small hard cap. Prove request-to-invoice attribution and kill switch behavior before adding the second. Disable new offers and dispatch independently while preserving reconciliation. |

**Decision after beta:** if friends return for comparisons but no organization needs allocations, maintain the board and defer the router. Personal-plan routing remains off regardless of engagement.
