// Interfaces the server mounts beside the REST routes: each gets the service and the server's own
// `authenticate`, and every request under its base path, unchanged. The REST routes always come first. The chat
// connector is where assistants sign in (src/oauth/): it alone takes their tokens, and with it come the routes they use.

import { AGENT_SIGN_IN_PATHS } from "@usualmail/core";
import type { Hono } from "hono";
import type { Log } from "../host.ts";
import { mountSignIn } from "../oauth/routes.ts";
import { checkInterfaces, type MountedInterface } from "../parts.ts";
import type { MailServer } from "../service/server.ts";

/** Paths that stay with REST even when an interface is mounted at the root, so they keep REST's errors. */
function isRest(path: string): boolean {
  return path === "/healthz" || path === "/v1" || path.startsWith("/v1/");
}

// Hono's generic environment differs per app; the mount needs none of it.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export function mountInterfaces(app: Hono<any>, server: MailServer, interfaces: readonly MountedInterface[], log: Log): void {
  checkInterfaces(interfaces);
  const { connector, resource } = AGENT_SIGN_IN_PATHS;
  if (interfaces.some((part) => part.basePath === connector)) mountSignIn(app, server, log);
  // Longer base paths first, so "/mcp" is tried before the root.
  const ordered = [...interfaces].sort((a, b) => b.basePath.length - a.basePath.length);
  for (const part of ordered) {
    const handler = part.create({
      service: server,
      authenticate: (token) => (part.basePath === connector ? server.authenticateConnector(token) : server.authenticate(token)),
      basePath: part.basePath,
      ...(part.basePath === connector && {
        signInDocument: () => {
          const origin = server.signInOrigin();
          return origin && `${origin}${resource}${connector}`;
        },
      }),
    });
    if (part.basePath === "") {
      app.all("*", async (c, next) => {
        if (isRest(c.req.path)) return next();
        return handler(c.req.raw);
      });
    } else {
      app.all(part.basePath, (c) => handler(c.req.raw));
      app.all(`${part.basePath}/*`, (c) => handler(c.req.raw));
    }
  }
}
