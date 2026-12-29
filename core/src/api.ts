/**
 * The REST surface. One route per `MailService` method; bodies are that method's input and output types.
 * docs/contract.md has the table of bodies, statuses, query parameters (`includeSilent=true`, `attentionOnly=true`)
 * and who may call what. `:category` is one of `CATEGORIES`, or several of them joined by commas (`invoice,receipt`)
 * for one merged list; `:stack` is one of `STACKS`; anything else is `invalid`.
 */
import type { ErrorCode } from "./service.ts";

export const API_VERSION = 1;

/** "none": no token. "person": a person's device. "any": a person's device or an agent. */
export type RouteAuth = "none" | "person" | "any";

export interface Route {
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE";
  /** `:name` marks a path parameter. */
  path: string;
  auth: RouteAuth;
  /** The `MailService` method it calls. */
  calls: string;
}

export const ROUTES = {
  health: { method: "GET", path: "/healthz", auth: "none", calls: "-" },
  info: { method: "GET", path: "/v1/info", auth: "none", calls: "info" },

  pair: { method: "POST", path: "/v1/pair", auth: "none", calls: "pair" },
  me: { method: "GET", path: "/v1/me", auth: "any", calls: "me" },
  listDevices: { method: "GET", path: "/v1/devices", auth: "person", calls: "listDevices" },
  createPairingCode: { method: "POST", path: "/v1/pairing-codes", auth: "person", calls: "createPairingCode" },
  revokeDevice: { method: "DELETE", path: "/v1/devices/:id", auth: "any", calls: "revokeDevice" },
  /** Person only: `{ levels }`, what an agent may do in each inbox, whole (docs/contract-agents.md). */
  updateDevice: { method: "PATCH", path: "/v1/devices/:id", auth: "person", calls: "updateDevice" },
  /** Person only: what an agent read and did, newest first: `?cursor=`, `?limit=`. */
  agentLog: { method: "GET", path: "/v1/devices/:id/log", auth: "person", calls: "agentLog" },

  /** No token: an unclaimed server's first visitor (or, with an owner email, Google's proof) becomes its owner. */
  claimOwner: { method: "POST", path: "/v1/owner/claim", auth: "none", calls: "claimOwner" },
  /** No token: Google's address, to prove the host's owner email before claiming. */
  startOwnerClaim: { method: "POST", path: "/v1/owner/claim/google", auth: "none", calls: "startOwnerClaim" },
  /** No token: the owner's password pairs the caller's device. */
  signInOwner: { method: "POST", path: "/v1/owner/sign-in", auth: "none", calls: "signInOwner" },
  owner: { method: "GET", path: "/v1/owner", auth: "person", calls: "owner" },
  setOwnerPassword: { method: "PUT", path: "/v1/owner/password", auth: "person", calls: "setOwnerPassword" },
  /** No token: a recovery code, made where the host keeps the owner's code, never in the answer. */
  requestRecoveryCode: { method: "POST", path: "/v1/owner/recovery-code", auth: "none", calls: "requestRecoveryCode" },

  listInboxes: { method: "GET", path: "/v1/inboxes", auth: "any", calls: "listInboxes" },
  connectInbox: { method: "POST", path: "/v1/inboxes", auth: "person", calls: "connectInbox" },
  updateInbox: { method: "PATCH", path: "/v1/inboxes/:id", auth: "any", calls: "updateInbox" },
  removeInbox: { method: "DELETE", path: "/v1/inboxes/:id", auth: "person", calls: "removeInbox" },
  syncInbox: { method: "POST", path: "/v1/inboxes/:id/sync", auth: "any", calls: "syncInbox" },

  startGoogleSignIn: { method: "POST", path: "/v1/google/sign-ins", auth: "person", calls: "startGoogleSignIn" },
  googleSignIn: { method: "GET", path: "/v1/google/sign-ins/:id", auth: "person", calls: "googleSignIn" },
  /** Where Google sends the person's browser back. Answers with a page, not JSON. */
  googleCallback: { method: "GET", path: "/v1/google/callback", auth: "none", calls: "-" },
  /**
   * Person only: setting up the host's Google client (`GoogleSetup`): the browser agent's prompt with the redirect
   * address filled in, the manual steps, what is missing, and whether a device may give the client.
   */
  googleSetup: { method: "GET", path: "/v1/google/setup", auth: "person", calls: "googleSetup" },
  /**
   * Person only: gives the server its Google client. The body is the JSON file Google Cloud's console downloads for a
   * Web application client, as it is (at most `GOOGLE_CLIENT_FILE_MAX_BYTES`); `?replace=true` replaces a client the
   * server has. Answers `GoogleClientSaved`, never the secret.
   */
  setGoogleClient: { method: "PUT", path: "/v1/google/client", auth: "person", calls: "setGoogleClient" },

  /** Connecting Outlook. The app catches Microsoft's answer itself and hands it over whole, so there is no callback. */
  startMicrosoftSignIn: { method: "POST", path: "/v1/microsoft/sign-ins", auth: "person", calls: "startMicrosoftSignIn" },
  finishMicrosoftSignIn: { method: "POST", path: "/v1/microsoft/sign-ins/:id/finish", auth: "person", calls: "finishMicrosoftSignIn" },

  home: { method: "GET", path: "/v1/home", auth: "any", calls: "home" },
  category: { method: "GET", path: "/v1/categories/:category", auth: "any", calls: "category" },
  stack: { method: "GET", path: "/v1/stacks/:stack", auth: "any", calls: "stack" },
  waiting: { method: "GET", path: "/v1/waiting", auth: "any", calls: "waiting" },
  screening: { method: "GET", path: "/v1/screening", auth: "any", calls: "screening" },
  /** Threads with a task, not screened, done or waiting (docs/contract.md, "Tasks"). */
  tasks: { method: "GET", path: "/v1/tasks", auth: "any", calls: "tasks" },
  /** One list of answers owed: `owedBy` is `you` or `them` (docs/contract-answers.md). */
  answers: { method: "GET", path: "/v1/answers", auth: "any", calls: "answers" },
  /** Person only: the corrections log, `since`, `until`, `inboxId`, `cursor`, `limit` in the query. */
  corrections: { method: "GET", path: "/v1/corrections", auth: "person", calls: "corrections" },
  /** Person only: every Gmail inbox's notifications label renamed back (`{ "use": "notifications" }`) or forward. */
  renameNotificationLabel: { method: "PUT", path: "/v1/labels/notifications", auth: "person", calls: "renameNotificationLabel" },
  counts: { method: "GET", path: "/v1/counts", auth: "any", calls: "counts" },
  handled: { method: "GET", path: "/v1/handled", auth: "any", calls: "handled" },
  thread: { method: "GET", path: "/v1/threads/:id", auth: "any", calls: "thread" },
  search: { method: "GET", path: "/v1/search", auth: "any", calls: "search" },
  /** Person only: the mailbox itself searched for older mail the server doesn't hold. Nothing is stored. */
  searchRemote: { method: "GET", path: "/v1/search/remote", auth: "person", calls: "searchRemote" },
  /** Person only: one remote result brought into the store, answered as a `ThreadDetail`. */
  openRemote: { method: "POST", path: "/v1/search/remote/:id/open", auth: "person", calls: "openRemote" },
  /**
   * Person only: a search asked in a sentence, turned into filters by the server's AI. It searches nothing and
   * answers no mail; the client then calls `search` with what it answers.
   */
  askSearch: { method: "POST", path: "/v1/search/ask", auth: "person", calls: "askSearch" },
  /**
   * Person only: a message in another language, written by the server's AI (`TranslateInput`, or no body for English;
   * docs/contract-translating.md). Nothing is saved.
   */
  translate: { method: "POST", path: "/v1/messages/:id/translate", auth: "person", calls: "translate" },
  attachment: {
    method: "GET",
    path: "/v1/messages/:id/attachments/:attachmentId",
    auth: "any",
    calls: "-",
  },
  /** A picture from the web the message's HTML shows (`picturePath`): its bytes, fetched once and then cached. */
  picture: {
    method: "GET",
    path: "/v1/messages/:id/pictures/:pictureId",
    auth: "person",
    calls: "-",
  },
  /**
   * A sender picture (`Avatar.picture`, `avatarPath`): a PNG, JPEG or WebP the server keeps, never fetched for the
   * asking. `not_found` once it is gone.
   */
  avatar: { method: "GET", path: "/v1/avatars/:id", auth: "person", calls: "-" },

  /** Person only: the blocked senders, `?state=blocked` with the lists' `inboxId`, `limit` and `cursor`. */
  senders: { method: "GET", path: "/v1/senders", auth: "person", calls: "senders" },
  /** Person only: lets a sender in by `{ inboxId, address }`, as `allow_sender` on one of their threads would. */
  allowSender: { method: "POST", path: "/v1/senders/allow", auth: "person", calls: "allowSender" },
  /**
   * Person only: asks the thread's sender to stop sending (docs/contract.md, "Unsubscribing"). No body; answers the
   * `Unsubscribe`, `working` at first. It blocks nobody: an app does `block_sender` too.
   */
  unsubscribe: { method: "POST", path: "/v1/threads/:id/unsubscribe", auth: "person", calls: "unsubscribe" },

  /** Person only: one sender's mail as a whole, `?inboxId=` and `?address=` (docs/contract-senders.md). */
  senderMail: { method: "GET", path: "/v1/senders/mail", auth: "person", calls: "senderMail" },
  /** Person only: that mail listed, with the lists' `limit` and `cursor`. */
  senderThreads: { method: "GET", path: "/v1/senders/threads", auth: "person", calls: "senderThreads" },
  /** Person only: `SenderActInput`; answers how many threads changed and the `batch` that undoes them. */
  actOnSender: { method: "POST", path: "/v1/senders/actions", auth: "person", calls: "actOnSender" },
  /** Person only: blocks a sender by `{ inboxId, address }`, as `block_sender` on one of their threads would. */
  blockSender: { method: "POST", path: "/v1/senders/block", auth: "person", calls: "blockSender" },

  /** Person only: an inbox's receipts and invoices of a month, `?inboxId=`, `?after=`, `?before=` (docs/contract-papers.md). */
  papers: { method: "GET", path: "/v1/papers", auth: "person", calls: "papers" },

  act: { method: "POST", path: "/v1/actions", auth: "any", calls: "act" },
  undo: { method: "POST", path: "/v1/actions/:id/undo", auth: "any", calls: "undo" },
  /** `{ "batch" }`: undoes what one call did to several threads (`ActionRecord.batch`). */
  undoBatch: { method: "POST", path: "/v1/actions/undo", auth: "any", calls: "undoBatch" },
  approve: { method: "POST", path: "/v1/actions/approve", auth: "person", calls: "approve" },
  reject: { method: "POST", path: "/v1/actions/reject", auth: "person", calls: "reject" },

  listRules: { method: "GET", path: "/v1/inboxes/:id/rules", auth: "any", calls: "listRules" },
  createRule: { method: "POST", path: "/v1/inboxes/:id/rules", auth: "any", calls: "createRule" },
  updateRule: { method: "PATCH", path: "/v1/rules/:id", auth: "any", calls: "updateRule" },
  deleteRule: { method: "DELETE", path: "/v1/rules/:id", auth: "any", calls: "deleteRule" },
  /** Person only: how much of the inbox's mail a match fits, its fields in the query (docs/contract-rules.md). */
  ruleMatches: { method: "GET", path: "/v1/inboxes/:id/rules/matches", auth: "person", calls: "ruleMatches" },
  /** Person only: `ApplyRuleInput`; answers how many threads changed and the `batch` that undoes them. */
  applyRule: { method: "POST", path: "/v1/rules/:id/apply", auth: "person", calls: "applyRule" },
  answerTeach: { method: "POST", path: "/v1/teach/:id", auth: "person", calls: "answerTeach" },

  triageQueue: { method: "GET", path: "/v1/triage", auth: "any", calls: "triageQueue" },
  decide: { method: "POST", path: "/v1/triage/decisions", auth: "any", calls: "decide" },

  listDrafts: { method: "GET", path: "/v1/drafts", auth: "any", calls: "listDrafts" },
  saveDraft: { method: "POST", path: "/v1/drafts", auth: "any", calls: "saveDraft" },
  /** Person only. One that was sent and is gone answers `conflict`, one that was deleted `not_found`. */
  draft: { method: "GET", path: "/v1/drafts/:id", auth: "person", calls: "draft" },
  deleteDraft: { method: "DELETE", path: "/v1/drafts/:id", auth: "any", calls: "deleteDraft" },
  /**
   * Person only: an answer written by the server's AI (`DraftAskInput`; docs/contract-drafting.md). Nothing is saved
   * or sent: the client shows the words, and saves them as a draft of the person's once they are kept.
   */
  askDraft: { method: "POST", path: "/v1/drafts/ask", auth: "person", calls: "askDraft" },
  /** Person only: `SendInput` (`at`, or `undoSeconds`), or no body to send at once. */
  sendDraft: { method: "POST", path: "/v1/drafts/:id/send", auth: "person", calls: "sendDraft" },
  /** Person only: takes a held send back. No body. */
  unsendDraft: { method: "POST", path: "/v1/drafts/:id/unsend", auth: "person", calls: "unsendDraft" },
  /** The body is the file itself, its type in Content-Type and its name in `?name=`; answers the `Draft`. */
  addDraftFile: { method: "POST", path: "/v1/drafts/:id/files", auth: "any", calls: "addDraftFile" },
  removeDraftFile: { method: "DELETE", path: "/v1/drafts/:id/files/:fileId", auth: "any", calls: "removeDraftFile" },
  draftFile: { method: "GET", path: "/v1/drafts/:id/files/:fileId", auth: "any", calls: "draftFile" },
  /** Person only: `?q=`, `?inboxId=`, `?limit=`: who a mail may be written to. */
  people: { method: "GET", path: "/v1/people", auth: "person", calls: "people" },

  aiSettings: { method: "GET", path: "/v1/ai", auth: "person", calls: "aiSettings" },
  updateAiSettings: { method: "PATCH", path: "/v1/ai", auth: "person", calls: "updateAiSettings" },
  aiStatus: { method: "GET", path: "/v1/ai/status", auth: "any", calls: "aiStatus" },
  /** `?gateway=vercel`, `?gateway=openrouter`, `?provider=openai` or `?provider=anthropic`: the words to show before saving a key for it. */
  aiDisclosure: { method: "GET", path: "/v1/ai/disclosure", auth: "person", calls: "aiDisclosure" },
  testAi: { method: "POST", path: "/v1/ai/test", auth: "person", calls: "testAi" },
  aiUsage: { method: "GET", path: "/v1/ai/usage", auth: "person", calls: "aiUsage" },

  firstSyncWindow: { method: "GET", path: "/v1/first-sync", auth: "person", calls: "firstSyncWindow" },
  updateFirstSyncWindow: { method: "PATCH", path: "/v1/first-sync", auth: "person", calls: "updateFirstSyncWindow" },

  /**
   * Person only: the newest one-time code whose mail arrived in the last five minutes, across every inbox, as
   * `RecentCodeAnswer` (docs/contract-ai.md, "The newest one-time code").
   */
  recentCode: { method: "GET", path: "/v1/codes/recent", auth: "person", calls: "recentCode" },

  /** Person only: `?since=`: the last hour's alerts that still tell of something (docs/contract-alerts.md). */
  alerts: { method: "GET", path: "/v1/alerts", auth: "person", calls: "alerts" },
  alertSenders: { method: "GET", path: "/v1/alerts/senders", auth: "person", calls: "alertSenders" },
  /** Answers the `AlertSender`, or null for `default`. */
  setAlertSender: { method: "PUT", path: "/v1/alerts/senders", auth: "person", calls: "setAlertSender" },
  registerPush: { method: "PUT", path: "/v1/devices/me/push", auth: "person", calls: "registerPush" },
  removePush: { method: "DELETE", path: "/v1/devices/me/push", auth: "person", calls: "removePush" },
  testPush: { method: "POST", path: "/v1/devices/me/push/test", auth: "person", calls: "testPush" },

  latestBrief: { method: "GET", path: "/v1/briefs/latest", auth: "any", calls: "latestBrief" },
  brief: { method: "GET", path: "/v1/briefs/:id", auth: "any", calls: "brief" },
  writeBrief: { method: "POST", path: "/v1/briefs", auth: "any", calls: "writeBrief" },

  events: { method: "GET", path: "/v1/events", auth: "any", calls: "subscribe" },
} as const satisfies Record<string, Route>;

export type RouteName = keyof typeof ROUTES;

/**
 * The dashboard's pages that other interfaces may link to, under the server's root (the dashboard is mounted
 * there). Only these; every other dashboard path may change.
 */
export const DASHBOARD_PATHS = {
  /** One inbox's page: its state, connection, trust, agent access and guide. */
  inbox: "/inboxes/:id",
  /**
   * Setting up an unclaimed server. The server's Google callback sends the browser here with `?proof=<proof>` once
   * Google proved the host's owner email (docs/contract.md, "The owner's password").
   */
  claim: "/claim",
} as const;

/**
 * What an assistant signs in with (OAuth 2.1 for the chat connector; docs/contract-agents.md), under the server's root and
 * outside `/v1`, since the standards name some of them: the two documents, the page where the person decides (the
 * dashboard's), and where codes and refresh tokens are traded.
 */
export const AGENT_SIGN_IN_PATHS = {
  /** The chat connector itself, which the tokens are for. */
  connector: "/mcp",
  /** RFC 9728's document for the connector, with its path after it; the same is answered without. */
  resource: "/.well-known/oauth-protected-resource",
  /** RFC 8414's document. */
  server: "/.well-known/oauth-authorization-server",
  authorize: "/oauth/authorize",
  token: "/oauth/token",
  revoke: "/oauth/revoke",
} as const;

/** Every error response has this body. A `rate_limited` answer also has a `Retry-After` header in seconds. */
export interface ApiErrorBody {
  error: { code: ErrorCode; message: string };
}

/** The HTTP status for each error code. */
export const ERROR_STATUS: Record<ErrorCode, number> = {
  unauthorized: 401,
  forbidden: 403,
  not_found: 404,
  invalid: 400,
  conflict: 409,
  needs_person: 403,
  rate_limited: 429,
  provider_error: 502,
  internal: 500,
};
