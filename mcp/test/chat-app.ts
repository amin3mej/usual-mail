/**
 * A chat app's side of signing in (docs/contract-agents.md, "Connecting an assistant"), with the SDK's own client: it
 * finds the server's documents from a refused request, sends the person to the page, trades the code and refreshes by
 * itself. Used by the server's tests, which play the person.
 */
import {
  Client, StreamableHTTPClientTransport, type OAuthClientMetadata, type OAuthClientProvider, type OAuthDiscoveryState, type StoredOAuthClientInformation,
  type StoredOAuthTokens,
} from "@modelcontextprotocol/client";

export class ChatApp implements OAuthClientProvider {
  readonly clientMetadataUrl: string;
  readonly redirectUrl: string;
  /** Where it sent the person, each time. */
  readonly asked: URL[] = [];
  /** Every answer with tokens it got, in order. */
  readonly got: StoredOAuthTokens[] = [];
  #client: StoredOAuthClientInformation | undefined;
  #tokens: StoredOAuthTokens | undefined;
  #verifier = "";
  #discovered: OAuthDiscoveryState | undefined;

  constructor(document: string, returnsTo: string) {
    this.clientMetadataUrl = document;
    this.redirectUrl = returnsTo;
  }
  get clientMetadata(): OAuthClientMetadata {
    return { client_name: "Chat app", redirect_uris: [this.redirectUrl], token_endpoint_auth_method: "none", grant_types: ["authorization_code", "refresh_token"] };
  }
  state = () => `state-${this.asked.length + 1}`;
  clientInformation = () => this.#client;
  saveClientInformation = (client: StoredOAuthClientInformation) => void (this.#client = client);
  tokens = () => this.#tokens;
  saveTokens = (tokens: StoredOAuthTokens) => void (this.got.push(tokens), (this.#tokens = tokens));
  redirectToAuthorization = (url: URL) => void this.asked.push(url);
  saveCodeVerifier = (verifier: string) => void (this.#verifier = verifier);
  codeVerifier = () => this.#verifier;
  discoveryState = () => this.#discovered;
  saveDiscoveryState = (state: OAuthDiscoveryState) => void (this.#discovered = state);
  invalidateCredentials = (scope: "all" | "client" | "tokens" | "verifier" | "discovery") => {
    if (scope === "all" || scope === "tokens") this.#tokens = undefined;
  };
}

type Fetch = (input: string | URL, init?: RequestInit) => Promise<Response>;

/** Connects to the connector at `endpoint`; `person` opens the page at the address it is given and answers where the browser goes next. */
export async function connectBySigningIn(app: ChatApp, endpoint: string, fetch: Fetch, person: (page: URL) => Promise<string>): Promise<Client> {
  const transport = () => new StreamableHTTPClientTransport(new URL(endpoint), { authProvider: app, fetch });
  const client = () => new Client({ name: "chat-app", version: "1.0.0" }, { versionNegotiation: { mode: { pin: "2026-07-28" } } });
  const first = transport();
  const refused = await client().connect(first).then(() => null, (error: unknown) => error);
  const page = app.asked.at(-1);
  if (!page) throw refused ?? new Error("The server let the app in without asking a person");
  await first.finishAuth(new URL(await person(page)).searchParams);
  const connected = client();
  await connected.connect(transport());
  return connected;
}
