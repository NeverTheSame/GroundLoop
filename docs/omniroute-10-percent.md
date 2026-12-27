# Allocating 10% of a budget with OmniRoute

Based on source reading of OmniRoute `9ecddd15a1` and GroundLoop `9d1ae30`. Nothing was run against a live router or provider, and your installed router version was not checked. The checkout is version 3.8.52 with unrelated local changes (`fly.toml`, one untracked script), and calendar mode was added to it on 2026-10-08, so confirm your router has it. `omniroute/` paths below are in the sibling `../omniroute` checkout.

## Short answer

- **API accounts:** supported. Make one OmniRoute key per account and give it a USD limit equal to 10% of that account's budget. You do the 10% arithmetic. There is no percentage field on a key limit.
- **Subscriptions (Claude, Codex, GLM plans):** there is no supported way to give a key exactly 10% of a plan.
- **GroundLoop:** it only picks among keys that already have limits. It never sets a limit, and the accounts shown in the menu bar are not connected to OmniRoute.

## Four things that sound like "10%"

| Mechanism | What it really does | A 10% cap? |
| --- | --- | --- |
| Per-key USD limit (daily, weekly) | Rejects new requests once that key's recorded spend reaches the limit | **Yes, in dollars.** Use this |
| Per-key "budget" (daily, weekly or monthly) | A second dollar limit (`omniroute/src/domain/costRules.ts:505`, `src/shared/utils/apiKeyPolicy.ts:717`). Flat-rate plans can be exempt | A dollar cap, but GroundLoop cannot see it |
| Combo strategy `weighted` | Picks a target at random in proportion to its weight | No. It splits traffic, with no ceiling (`omniroute/open-sse/services/combo/runtimeUnits.ts:72`) |
| Quota Share `weight: 10` | A fair share that is only enforced once the pool is busy | No |
| GroundLoop `--reserve` | GroundLoop skips a key if the request would cut into the reserve | No. Client-side only. Other clients ignore it |

Why Quota Share weight is not a cap:

- Weight is enforced only when the saturation signal is at least 0.5 (`omniroute/src/lib/quota/fairShare.ts:124`, `enforce.ts:39`). Below that, a `hard` key may borrow idle capacity.
- On `percent` dimensions, per-key consumption is never counted (`enforce.ts:605`). From the code, a per-key share or cap in percent cannot trip. Only the whole-account signal can (`enforce.ts:251`).
- It fails open: an error in the check allows the request (`enforce.ts:9`, `omniroute/open-sse/handlers/chatCore.ts:2869`).
- `docs/routing/QUOTA_SHARE.md` describes percent plans without mentioning the counting gap.

Quota Share does have two hard stops in countable units (USD, tokens, requests): `capValue` with `capUnit` (`fairShare.ts:104`) and a schedule `budgetValue` (`enforce.ts:443`, `omniroute/src/shared/schemas/quota.ts:82`). Both fail open too, and GroundLoop cannot see either one.

## Supported setup for API accounts

Do this per account. These steps change OmniRoute settings, so do them yourself when ready.

1. **Connection.** Add the OpenAI or Anthropic **API key** connection.
2. **Router key.** Create one key, restricted to that one connection and to the model you will use.
3. **Allow the usage check.** Turn on `allowUsageCommand`. GroundLoop calls `GET /api/usage/om-usage` with the key (`Sources/groundloop-cli/OmniRoute.swift:70`).
4. **Set the limit.** Dashboard, Costs, API key usage limit card (`omniroute/src/app/(dashboard)/dashboard/costs/CostOverviewTab.tsx:607`). Enable it and set daily and weekly USD (`omniroute/src/shared/validation/schemas/keys.ts:61`).
5. **Set a calendar week.** Start OmniRoute with the two variables below. Without this, GroundLoop rejects an API key that has a weekly limit (see the next section).

   ```
   OMNIROUTE_API_KEY_WEEKLY_WINDOW=calendar
   OMNIROUTE_API_KEY_WEEKLY_WINDOW_TIMEZONE=UTC
   ```

   Both variables apply to the whole router, so they move the weekly window for **every** key with a weekly limit.

6. **Turn off surprises.** Disable fallback, retries, shadow calls and routing aliases for these keys. Leave `USAGE_LIMIT_IGNORE_UNPRICED` off so unpriced usage blocks.
7. **Set a provider-side limit** in the OpenAI or Anthropic billing console as the backstop.
8. **Give GroundLoop the router keys**, through a secret manager, as `GL_OMNI_OPENAI_A`, `GL_OMNI_OPENAI_B` or `GL_OMNI_ANTHROPIC_A` (`OmniRoute.swift:40`). Never use raw provider keys.

### Why step 5 matters

By default the weekly window follows a provider's weekly quota reset. A plain API connection reports none, so the reset time is `null` (`omniroute/src/lib/usage/apiKeyUsageLimits.ts:390`). GroundLoop drops any key with a weekly limit and no reset time (`Sources/GroundLoop/OmniBudget.swift:39`). Calendar mode supplies one (`apiKeyUsageLimits.ts:437`). `docs/launch-and-routing.md` does not currently mention this.

## Worked example

Two OpenAI API accounts. You budget $50 a week for A and $30 a week for B. Worst-case request cost is $0.25.

| Key | 10% of weekly budget | Weekly limit to set (10% minus one request) | Daily limit |
| --- | --- | --- | --- |
| `A` | $5.00 | $4.75 | $1.00 |
| `B` | $3.00 | $2.75 | $0.80 |

The $0.25 margin is there because the router checks spend already recorded, not the cost of the next request (`apiKeyUsageLimits.ts:565`).

Preview only. This reads usage from the local router and sends no prompt:

```bash
swift build --product groundloop
.build/debug/groundloop omniroute openai --cost 0.25 --reserve 0.10
```

GroundLoop needs `cost + reserve` = $0.35 free in **every** window.

| Key | Spent today / this week | Free after reserve (daily, weekly) | Usable |
| --- | --- | --- | --- |
| A | $0.10 / $3.90 | $0.80, $0.75 | $0.75 |
| B | $0.00 / $0.50 | $0.70, $2.15 | $0.70 |

Both daily windows reset at the same time, so the larger usable amount wins: the command prints `GL_OMNI_OPENAI_A`. This selection was checked against `OmniBudget.choose` with synthetic data.

Things to keep in mind:

- The reserve comes **out of** the 10%. Here GroundLoop stops choosing A once its daily spend passes $0.65, and B once it passes $0.45. A larger reserve drops them sooner.
- Keep the daily limit. GroundLoop only picks a key whose earliest reset is within 48 hours (`OmniBudget.swift:46`). With only a weekly limit, a key is eligible just in the last two days of the week.
- Daily windows start at 03:00 UTC (`apiKeyUsageLimits.ts:160`), not your midnight.
- A daily limit too close to `cost + reserve` makes the key unusable after very little spend.

`--send-model` makes a real, billable request. Do not use it until the preview behaves as expected.

## Limits

**All accounts**

- The dollar figure is OmniRoute's estimate from its own price table and successful requests (`apiKeyUsageLimits.ts:459`). It is not the provider invoice.
- One large request or several parallel ones can overshoot. Nothing reserves money in advance.
- Spend that does not go through that router key is invisible.
- "10% of a budget" means 10% of the number you typed. OmniRoute does not read your provider balance for this.
- GroundLoop's command supports only `openai` and `anthropic` (`OmniRoute.swift:19`).

**Subscriptions**

| Option | What you actually get |
| --- | --- |
| Per-key USD limit on a subscription connection | A cap on token-price estimates. The limit code prices subscription traffic too, but dollars do not map to a percent of the plan |
| Schedule reserve of 90% left | OmniRoute stops when the **whole account** passes about 10% used, including your direct use. Not a 10% share for OmniRoute. Does nothing if no usage signal arrives |
| Schedule budget in requests or tokens | A cap on OmniRoute's own use, as a count you choose. Percent is deliberately not offered (`omniroute/src/lib/quota/schedules.ts:32`) |
| Quota Share weight or percent cap | Not enforced per key, as above |

Also check provider terms before putting a subscription login behind a router. Anthropic restricts third-party handling of Claude.ai session credentials ([rules](https://code.claude.com/docs/en/legal-and-compliance)). See `docs/launch-and-routing.md`.

## Next steps

1. Pick one API account and write down its weekly budget in dollars.
2. Set up one key with the steps above, on a test budget such as $1.
3. Run the preview command and confirm it prints that key.
4. With a provider-side limit in place, send small requests until the router rejects them. Compare the router's total with the provider's bill.
5. Only then add the second account.
6. Possible GroundLoop work: a `--percent` helper that computes the limits, a note about calendar mode in the launch guide, and a clearer error when a weekly reset is missing.
