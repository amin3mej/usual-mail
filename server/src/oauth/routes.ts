// What an assistant's app asks for outside `/v1` while it signs in (docs/contract-agents.md, "Connecting an assistant"):
// the two documents that say where, and the trading of codes and tokens. The page where a person decides is the
// dashboard's. Errors here have OAuth's own shape, not REST's.

import { AGENT_SIGN_IN_PATHS } from "@usualmail/core";
import type { Context, Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import type { Log } from "../host.ts";
import type { MailServer } from "../service/server.ts";
import { connectorAt } from "./sign-in.ts";
import { TokenRefused } from "./tokens.ts";

const FORM_MAX_BYTES = 16 * 1024;
const NOT_KEPT = { "cache-control": "no-store", pragma: "no-cache" };

/** RFC 9728: what the connector is, and that this server itself gives the tokens for it. */
export function resourceDocument(origin: string) {
  return {
    resource: connectorAt(origin),
    authorization_servers: [origin],
    bearer_methods_supported: ["header"],
    resource_name: "Usual Mail",
  };
}

/** RFC 8414: no registration, since an app says who it is with its own document, and no secrets. */
export function serverDocument(origin: string) {
  return {
    issuer: origin,
    authorization_endpoint: `${origin}${AGENT_SIGN_IN_PATHS.authorize}`,
    token_endpoint: `${origin}${AGENT_SIGN_IN_PATHS.token}`,
    revocation_endpoint: `${origin}${AGENT_SIGN_IN_PATHS.revoke}`,
    response_types_supported: ["code"],
    response_modes_supported: ["query"],
    grant_types_supported: ["authorization_code", "refresh_token"],
    token_endpoint_auth_methods_supported: ["none"],
    revocation_endpoint_auth_methods_supported: ["none"],
    code_challenge_methods_supported: ["S256"],
    client_id_metadata_document_supported: true,
    authorization_response_iss_parameter_supported: true,
  };
}

// eslint-disable-next-line @typescript-eslint/no-explicit-any
export function mountSignIn(app: Hono<any>, server: MailServer, log: Log): void {
  const missing = (c: Context, message: string) => c.json({ error: { code: "not_found", message } }, 404, NOT_KEPT);
  const document = (make: (origin: string) => object) => (c: Context) => {
    const origin = server.signInOrigin();
    return origin ? c.json(make(origin), 200, NOT_KEPT) : missing(c, "No assistant can sign in at this address");
  };
  const paths = AGENT_SIGN_IN_PATHS;
  // At the connector's own path first, as clients look; then at the root.
  app.get(`${paths.resource}${paths.connector}`, document(resourceDocument));
  app.get(paths.resource, document(resourceDocument));
  app.get(paths.server, document(serverDocument));
  // Clients look in other places too, and take the dashboard's sign-in page for a broken document.
  app.all("/.well-known/*", (c) => missing(c, "This server publishes nothing here"));

  const limit = bodyLimit({ maxSize: FORM_MAX_BYTES, onError: (c) => refused(c, new TokenRefused("invalid_request", "The request is too large")) });
  const answer = (work: (form: URLSearchParams) => Promise<object | void>) => async (c: Context) => {
    try {
      return c.json((await work(await formOf(c))) ?? {}, 200, NOT_KEPT);
    } catch (error) {
      if (error instanceof TokenRefused) return refused(c, error);
      log.error("An assistant's sign-in failed", error);
      return c.json({ error: "server_error", error_description: "Something went wrong on the server" }, 500, NOT_KEPT);
    }
  };
  app.post(paths.token, limit, answer((form) => server.tradeAgentToken(form)));
  app.post(paths.revoke, limit, answer((form) => server.revokeAgentToken(form)));
}

function refused(c: Context, error: TokenRefused): Response {
  return c.json({ error: error.code, error_description: error.message }, 400, NOT_KEPT);
}

/** The form an app sends, each parameter once (RFC 6749, 3.2). */
async function formOf(c: Context): Promise<URLSearchParams> {
  const type = c.req.header("content-type")?.split(";")[0]?.trim().toLowerCase();
  if (type !== "application/x-www-form-urlencoded") throw new TokenRefused("invalid_request", "Send the request as application/x-www-form-urlencoded");
  const form = new URLSearchParams(await c.req.text());
  if (new Set(form.keys()).size !== [...form.keys()].length) throw new TokenRefused("invalid_request", "Each parameter may be sent once");
  return form;
}
