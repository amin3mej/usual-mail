# Relay (`relay/`)

The Worker that hands sealed alerts to Apple's push service (since 0.4.0). What it does, its API and how to run one:
[relay/README.md](../../relay/README.md). The design and what each party learns:
[the contract](../contract-alerts.md#reaching-an-iphone). Its own package, `@usualmail/relay`, without dependencies: it
repeats core's few names (`RelaySend`, `RelaySent`, `SEALED_ALERT_MAX`) rather than import them, so it deploys alone.

| File | Holds |
|---|---|
| `src/index.ts` | the three routes; `createRelay({fetch, now})` for tests, the Worker as the default export |
| `src/ticket.ts` | tickets: AES-256-GCM of the phone's token, service and expiry with `TICKET_KEY`; a version byte first |
| `src/apple.ts` | the push itself, Apple's provider token (ES256, one for every 40 minutes of the clock, so all copies of the Worker say the same time) and what Apple's answers mean |
| `src/requests.ts` | the body's 8 KiB limit, and what a request counts under (an address, an IPv6 /64) |

- **Servers on Cloudflare aren't counted by address** (2026-12-25): requests from one site's Worker to another's all
  arrive from `2a06:98c0:3600::103` (Cloudflare's documentation), so 300 a minute would have been shared by every such
  server, and anyone with a Worker could have used them up. Their sends count by the phone alone. Their `CF-Worker`
  header names the server's domain, which the contract's table of who learns what says.

- **Stateless on purpose** (2026-12-23). The sibling relay of Usual Bot keeps a table of phones; here the ticket carries
  the token instead, so there is nothing to leak, back up or migrate, and removing a phone is its server forgetting the
  ticket. The price: the relay can't revoke one ticket, only all of them (a new `TICKET_KEY`), and a ticket ends after
  180 days (the app takes a new one every 30).
- **Logs** hold its own errors only: Apple's status and reason, never a token, a ticket or an address. Invocation logs
  are off.
- **Checks:** `npm run check` in `relay/` (types, 14 tests on a stand-in for Apple); `server/test/alerts-relay.test.ts`
  runs it behind the real server up to what the phone opens. On 2026-12-23 it also ran once in workerd through Miniflare
  with its rate limits, and `wrangler deploy --dry-run` took its config.
- **Not deployed yet.** `APNS_KEY_ID` and `APNS_TEAM_ID` are empty in `wrangler.jsonc` until the maintainer sets them with
  the APNs key. Before the first app that uses it goes out, the website's privacy policy must name it (what to say:
  [site.md](site.md), "The privacy policy for 0.4.0").
