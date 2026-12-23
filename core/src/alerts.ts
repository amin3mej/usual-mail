/**
 * Alerts for mail that matters (docs/contract-alerts.md): which new mail tells the person at once, in what words, and
 * how one reaches a phone without the services in between being able to read it.
 */
import type { Id, IsoTime } from "./domain.ts";

/**
 * How old mail may be, by its own time, and still raise an alert: mail a server catches up on after it was off, or a
 * mailbox that couldn't be reached, stays quiet. Also how far back `GET /v1/alerts` answers.
 */
export const ALERT_MAX_AGE_MS = 60 * 60_000;
/** How long an alert waits for the server's AI to sort and sum up its mail; then the plain rules decide. */
export const ALERT_WAITS_MS = 45_000;
/** The most senders one inbox may have a choice of its own for. */
export const ALERT_SENDERS_MAX = 500;
/** The most alerts `GET /v1/alerts` answers with, the newest. */
export const ALERTS_LISTED_MAX = 50;

/** The longest `title`, `subtitle` and `body` of an alert, in characters: a longer one ends in "…". */
export const ALERT_TITLE_MAX = 60;
export const ALERT_SUBTITLE_MAX = 120;
export const ALERT_BODY_MAX = 300;

/**
 * What an alert is about:
 * - `person`: mail a person wrote, from a sender who was let in.
 * - `code`: a one-time code, or a sign-in link.
 * - `sender`: mail from a sender the person chose "always" for, whatever it is.
 * - `new_sender`: the first mail of someone who isn't let in yet, in Screening.
 * - `come_back`: a thread came back at the time the person chose.
 * - `send_failed`: a mail the person sent didn't go out.
 */
export const ALERT_KINDS = ["person", "code", "sender", "new_sender", "come_back", "send_failed"] as const;
export type AlertKind = (typeof ALERT_KINDS)[number];

/** When an inbox may raise alerts for people and new senders: on these days, between these times. */
export interface AlertHours {
  /** Days of the week, 1 Monday to 7 Sunday; at least one, in order, none twice. */
  days: number[];
  /** "HH:MM", 24 hours. */
  from: string;
  /** "HH:MM". At or before `from` it is on the next day: 22:00 to 06:00, or 00:00 to 00:00 for whole days. */
  to: string;
  /** The IANA time zone the times are in: the person's own as they chose them, since a server often runs in UTC. */
  timeZone: string;
}

/** What an inbox raises alerts for (`Inbox.alerts`). */
export interface InboxAlerts {
  /** `person`. */
  people: boolean;
  /** `code`. Whatever the hours: whoever asked for a code is waiting for it. */
  codes: boolean;
  /** `new_sender`. */
  newSenders: boolean;
  /** Null: at any time. */
  hours: AlertHours | null;
}

/** An inbox nobody changed: people and codes, at any time. */
export const DEFAULT_INBOX_ALERTS: Readonly<InboxAlerts> = Object.freeze({ people: true, codes: true, newSenders: false, hours: null });

/** What changes; what is left out stays. `hours: null` means at any time again. */
export type InboxAlertsPatch = Partial<InboxAlerts>;

/** One alert, in the words a device shows. Composed when it is asked for or sent: the server keeps none of its words. */
export interface MailAlert {
  id: Id;
  kind: AlertKind;
  inboxId: Id;
  /** The thread it opens. Absent only when a new mail, which has none, didn't go out. */
  threadId?: Id;
  /** The message it is about; a message raises one alert at most. Absent for `come_back` and `send_failed`. */
  messageId?: Id;
  /** `send_failed` only: the draft. */
  draftId?: Id;
  /** Who, or for a code the code: "Anna Berg", "Code: 482 913". With several inboxes the inbox's name follows a person's. */
  title: string;
  subtitle?: string;
  body: string;
  /**
   * `code` only: the code, so it can be copied from the alert. Absent for a sign-in link: an alert says there is one and
   * opens its mail, and never carries the link.
   */
  code?: string;
  /** When it was raised. */
  at: IsoTime;
}

/** `always`: every mail from them alerts, whatever it is and whatever the hours. `never`: none does. */
export type SenderAlerts = "always" | "never";

/** A sender the person chose for in one inbox. A blocked sender never alerts, whatever was chosen. */
export interface AlertSender {
  inboxId: Id;
  /** Lower case. */
  address: string;
  alerts: SenderAlerts;
  /** The name on their newest mail here, if any. */
  name?: string;
}

/** `default`: the sender follows the inbox again, and is no longer listed. */
export interface AlertSenderInput {
  inboxId: Id;
  address: string;
  alerts: SenderAlerts | "default";
}

export interface AlertsQuery {
  /** Only those raised after this; at most `ALERT_MAX_AGE_MS` back, which is also the default. */
  since?: IsoTime;
}

/**
 * How a phone is reached (docs/contract-alerts.md, "Reaching an iPhone"): what the app gives its own server. The server
 * seals each alert with `key` and hands it to `relay` with `ticket`; neither the relay nor Apple can open it.
 */
export interface PushRegistration {
  /** The relay's address, `https` only, without a path. */
  relay: string;
  /** What the relay gave the app for its device: opaque to the server, useful only at that relay. */
  ticket: string;
  /** 32 random bytes the app made, in base64. It never goes to the relay. */
  key: string;
}

/** What `PUT /v1/devices/me/push` answers. */
export interface PushRegistered {
  /**
   * Whether the server had this very registration already. False for a new one, and for one it forgot because the relay or
   * Apple no longer took it: an app that gives the same again then asks the relay for a fresh ticket.
   */
  kept: boolean;
}

/**
 * How handing an alert to the relay went. `sent`: Apple took it. `gone`: Apple no longer knows the device. `refused`: the
 * relay doesn't take the ticket any more. After either the server forgets the registration, and the app gives a new one
 * the next time it opens (`PushRegistered`). `limited`: too many at once. `failed`: the relay couldn't be reached, or Apple didn't take it.
 */
export type PushResult = "sent" | "gone" | "refused" | "limited" | "failed";

/** What `POST /v1/devices/me/push/test` answers. */
export interface PushTest {
  result: PushResult;
  /** What went wrong, in words, when it wasn't `sent`. */
  detail?: string;
}

/** The most a sealed alert may weigh, in characters of base64: Apple takes 4 KB in all. */
export const SEALED_ALERT_MAX = 3_000;

/** What a server sends the relay (`POST <relay>/v1/send`): one device, one alert. */
export interface RelaySend {
  ticket: string;
  /** The alert as JSON, sealed with AES-256-GCM: nonce, ciphertext and tag, in base64. */
  sealed: string;
  /** Two alerts with the same one replace each other on the phone. Says nothing about the mail. */
  collapse?: string;
}

/** What the relay answers a send with. */
export interface RelaySent {
  result: PushResult;
  detail?: string;
}

/** What the app sends the relay for its ticket (`POST <relay>/v1/tickets`). */
export interface RelayTicketInput {
  /** The device token Apple gave the app, in hexadecimal. */
  token: string;
  /** Which of Apple's two services the token belongs to: `development` for a build signed for development. */
  environment: "development" | "production";
}

export interface RelayTicket {
  ticket: string;
  /** From when the relay refuses it. The app asks for a new one well before. */
  expiresAt: IsoTime;
}

/** Whether `at` falls within the hours: always when there are none. */
export function withinAlertHours(hours: AlertHours | null, at: Date): boolean {
  if (!hours) return true;
  const { day, minutes } = clockIn(hours.timeZone, at);
  const from = minutesOf(hours.from);
  const to = minutesOf(hours.to);
  if (to > from) return hours.days.includes(day) && minutes >= from && minutes < to;
  // It ends on the next day, and belongs to the day it starts on.
  const before = day === 1 ? 7 : day - 1;
  return (hours.days.includes(day) && minutes >= from) || (hours.days.includes(before) && minutes < to);
}

const WEEKDAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
const clocks = new Map<string, Intl.DateTimeFormat>();

/** The day of the week (1 Monday to 7 Sunday) and the minutes since midnight in a time zone. */
function clockIn(timeZone: string, at: Date): { day: number; minutes: number } {
  let clock = clocks.get(timeZone);
  if (!clock) {
    clock = new Intl.DateTimeFormat("en-GB", { timeZone, weekday: "short", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
    clocks.set(timeZone, clock);
  }
  const parts = new Map(clock.formatToParts(at).map((part) => [part.type, part.value]));
  return {
    day: WEEKDAYS.indexOf(parts.get("weekday") ?? "") + 1,
    minutes: Number(parts.get("hour")) * 60 + Number(parts.get("minute")),
  };
}

function minutesOf(time: string): number {
  return Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5));
}
