# Usual Mail's relay

A small Cloudflare Worker that hands alerts from a person's own Usual Mail server to Apple's push service. iOS wakes a
closed app only for a message from Apple, and Apple takes one only from the app's maker, so a self-hosted server can't
send it itself.

**It can't read what it carries.** The server seals each alert with a key the phone made and gave only to its server; the
app's notification extension opens it. The relay adds the words "New mail", which is what a phone shows when it can't open
one. **It keeps nothing:** no list of phones, no accounts, no counts beyond Cloudflare's rate limits. The whole way, and
what the relay and Apple learn, is in [the contract](../docs/contract-alerts.md#reaching-an-iphone).

The Mac app needs no relay: it hears of new mail from the server directly.

## API

| Call | Who | Does |
|---|---|---|
| `POST /v1/tickets` `{token, environment}` | the app | Seals the phone's device token (and `development` or `production`, which of Apple's services knows it) with the relay's own key. Answers `{ticket, expiresAt}`: good for 180 days, at this relay only |
| `POST /v1/send` `{ticket, sealed, collapse?}` | a server | One alert to one phone. Answers `{result, detail?}`: `sent`; `gone` (Apple no longer knows the phone) or `refused` (not this relay's ticket, or an expired one), after which the server forgets the phone; `limited` or `failed`, which it tries again |
| `GET /healthz` | whoever runs it | `{ok: true}` once everything is set and both keys can be used, else what is missing |

`sealed` is at most 3,000 characters of base64. Two alerts with the same `collapse` replace each other on the phone; it is
a hash that says nothing about the mail. A request that makes no sense answers 400 with `{error}`.

Limits, per minute and counted in each of Cloudflare's places, so they stop a flood, not a burst: 10 tickets and 300 sends
per address (an IPv6 /64), 60 sends per phone. Servers on Cloudflare share one address, so theirs count by the phone
alone.

## Run your own

An app built under your own name needs your own relay: Apple's key reaches only its own team's apps.

1. At developer.apple.com, turn on Push Notifications for the iPhone app's App ID, and make a key under **Keys** with
   **Apple Push Notifications service (APNs)**, for Sandbox & Production.
2. In `wrangler.jsonc`, set the route, `APNS_KEY_ID`, `APNS_TEAM_ID` and `APNS_TOPIC` (the iPhone app's bundle id).
3. Deploy, with Wrangler signed in to your Cloudflare account (no account is named in the config: when your login sees
   several, set `CLOUDFLARE_ACCOUNT_ID` first):

   ```sh
   npx wrangler@4.158.0 deploy
   npx wrangler@4.158.0 secret put APNS_KEY < AuthKey_XXXXXXXXXX.p8
   openssl rand -base64 32 | npx wrangler@4.158.0 secret put TICKET_KEY
   curl https://<your relay>/healthz
   ```

4. Build the iPhone app with `USUAL_MAIL_RELAY` set to your relay's host in `apps/Config/Local.xcconfig`. Without it the
   app offers no alerts on the phone.

Keep `TICKET_KEY`: a new one refuses every ticket given before, and each phone then gets no alerts until its app opens
next.

`wrangler dev` can't reach Apple, as the local runtime has no HTTP/2 client. `npm install && npm run check` runs the tests
on a stand-in; the real way is checked on a deployed Worker with the app's "Send a test alert".
