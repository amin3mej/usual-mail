// Whether a mail can let whoever reads it into an account (docs/contract-agents.md, "Kept from agents"): a one-time code,
// a sign-in link, a link that confirms an address, a password reset, a way back into an account. By fixed rules, as the mail is stored, so it is
// known before the server's AI has looked and while the AI is off. No agent sees such a thread (service/kept.ts).
//
// Two strengths. "Says so": the subject names it and the mail holds what it names, which settles it. "May": only the text
// shows it (a number that looks like a code beside a word for one, "reset your password" beside a link), which a receipt
// or a newsletter can show too; or the subject says so, but of mail that came through a mailing list or isn't marked as
// sent by a machine, where the words are often somebody's own ("Fix the login page"). That counts until somebody has
// decided what the mail is. Both lean to yes: a harmless mail an agent doesn't see costs little, a code it sees may cost
// an account. Somebody's answer in a conversation is none of these.
//
// What the inbox itself writes is none either, except a mail it passes on: that holds what the first one held, and nobody
// but a person files it, so it is read as mail a machine sent.
//
// The subject is read to 1,000 characters and the text as a model reads it, to 4,000, both as the finder of the code the
// apps show reads them (find.ts). Every pattern is linear and bounded: this runs under the server's lock.

import { CATEGORIZE_TEXT_LIMIT } from "@usualmail/core";
import { holdsLink } from "../ai/gate-evidence.ts";
import { holdsCode } from "../ai/gate.ts";
import { modelText } from "../ai/text.ts";
import { namesCode, pickCode } from "./find.ts";
import { phrases } from "./link.ts";

/** Nothing of the kind; it may be such mail; it says it is. The most of a thread's messages is the thread's. */
export const LETS_IN = { nothing: 0, may: 1, says: 2 } as const;
export type LetsIn = (typeof LETS_IN)[keyof typeof LETS_IN];

const SUBJECT_READ = 1_000;
/** How much of a message's stored text and HTML is made readable: enough for the 4,000 characters read of it. */
export const TEXT_READ = 40_000;
export const HTML_READ = 200_000;

/** Up to so many words in between, each apart from the one before, so a long word is read once. */
const between = (most: number): string => `(?:[\\s-]{1,3}\\p{L}{1,20}){0,${most}}`;
/** What such mail confirms, in English. */
const ADDRESS = "(?:e mail(?: address)?|address|account|sign up|registration|subscription|identity|device)";

/**
 * A way back into an account one is locked out of, and a device or a place let in: "Recover your account", "Unlock your
 * account", "New device or location", "Was this you?". Such a mail's link opens the account as a password reset's does.
 */
const WAY_BACK = [
  `(?:recover|restore|unlock|unblock|regain|reactivate|reclaim)${between(3)} accounts?`, `(?:back in ?to|access to)${between(2)} account`,
  "account (?:recovery|reactivation)", `account${between(2)} (?:un)?locked`, "recovery (?:link|code|key)s?",
  "(?:new|unknown|unrecogni[sz]ed|unfamiliar|another|different) (?:device|browser|location) (?:or|and) (?:device|browser|location)",
  "(?:from|on|using|with) an? (?:new|unknown|unrecogni[sz]ed|unfamiliar) (?:device|browser|location)",
  "new (?:device|browser) (?:detected|added|connected|used|request)", "(?:unknown|unrecogni[sz]ed) (?:device|browser)",
  "(?:approve|authori[sz]e|trust|allow|confirm|verify)(?: (?:your|this|the|a|new)){0,2} (?:device|browser)",
  "(?:was|is) (?:this|that|it) (?:really )?you", "(?:access|one time|secure|personal|private|temporary|unique) link",
  `konto${between(2)} (?:wiederherstellen|entsperren|gesperrt|freischalten)`, "neues ger[äa]t", "warst du das", "waren sie das",
  `(?:recupera|recuperar|desbloquea|desbloquear|desbloquei[ae]|recupere)${between(2)} (?:cuenta|conta)`, "nuevo dispositivo", "novo dispositivo",
  `(?:r[ée]cup[ée]rer|r[ée]cup[ée]rez|d[ée]bloquer|d[ée]bloquez)${between(2)} compte`, "nouvel appareil",
  `(?:recupera|recuperare|sblocca|sbloccare)${between(2)} account`, "nuovo dispositivo",
  `account${between(2)} (?:herstellen|ontgrendelen|deblokkeren)`, `(?:herstel|ontgrendel|deblokkeer)${between(2)} account`, "nieuw apparaat",
];

/**
 * Words in a subject for a password, for signing in, for a way back into an account, and for confirming an address or an
 * account, in English, German, Spanish, French, Italian, Portuguese and Dutch. Not a noun a shop's mail uses too ("order
 * confirmation").
 */
const WAY_IN = phrases([
  // A password, whatever about it: "Reset your password", "Your password was changed", "Dein Passwort".
  "passwords?", "passcodes?", "(?:einmal)?passw(?:ort|örter|oerter)s?", "(?:einmal)?kennwort", "zugangsdaten", "anmeldedaten",
  "contrase[ñn]as?", "clave de acceso", "mots? de passe", "senhas?", "palavra passe", "wachtwoord(?:en)?", "inloggegevens",
  "credentials", "two factor", "two step", "2fa", "mfa",
  // Signing in: "Sign in to Lumen", "Your magic link", "New log-in", "Anmeldung", "Inicia sesión", "Connexion".
  "sign ins?", "signing in", "sign on", "log ins?", "log on", "logging in", "magic link", "anmeld(?:en|ung|elink)", "einloggen",
  "inici(?:ar|a|e|o)(?: de)? sesi[oó]n", "connexion", "se connecter", "connectez vous", "accedi", "accesso",
  "iniciar sess[aã]o", "entrar", "inlog(?:gen|link|poging)",
  ...WAY_BACK,
  // Confirming who it is, an address or an account: "Confirm your email", "Activate your account", "Verificación".
  "v[ée]rification", "verifizierung", "verificaci[oó]n", "verifica", "verifica[cç][aã]o", "verificatie",
  `(?:confirm|verify|validate|activate)(?: (?:your|the|this|my|new))? ${ADDRESS}`, "(?:confirm|verify) it'?s you",
  "(?:e mail(?: address)?|address|account) (?:confirmation|activation|validation)",
  `best[äa]tig(?:en|e|ung)${between(3)} (?:e mail(?: ?adresse)?|adresse|kontos?|registrierung|anmeldung)`,
  `(?:e mail(?: ?adresse)?|adresse|konto|registrierung)${between(2)} (?:best[äa]tigen|verifizieren|aktivieren)`,
  `aktivier(?:e|en)${between(2)} konto`,
  `(?:confirma|confirme|confirmar|verifique|verificar|activa|active|activar)${between(2)} (?:correo|cuenta|direcci[oó]n|registro|conta|e mail)`,
  `(?:confirmez|confirmer|v[ée]rifiez|v[ée]rifier|activez|activer|validez|valider)${between(2)} (?:adresse|compte|inscription|e mail|courriel)`,
  `(?:conferma|confermare|verificare|attiva|attivare)${between(2)} (?:indirizzo|account|e mail|registrazione)`,
  `(?:bevestig|bevestigen|verifieer|activeer)${between(2)} (?:e mail(?:adres)?|account|adres|registratie)`,
]);

/** Italian for a code, which the finder's own words leave out. */
const CODICE = phrases(["codic[ei]"]);

/** In the text alone: words that such mail uses and others seldom do, which count beside a link. */
const TEXT_MAY = phrases([
  ...WAY_BACK,
  "(?:do not|don['’]?t|never) (?:share|forward) (?:this|the|your|it)(?: (?:link|e mail|message|with anyone))?",
  "(?:reset|set|change|choose|create)(?: (?:your|a|the|my|new)){0,2} password", "password reset", "forgot(?:ten)?(?: (?:your|my))? password",
  "magic link", "(?:sign|log) in link", "link to (?:sign|log) in", "(?:sign|log) in (?:with|using) (?:this|the) link",
  `(?:confirm|verify|validate|activate) (?:your|this|the|my) ${ADDRESS}`,
  "(?:passwort|kennwort) (?:zur[üu]cksetzen|[äa]ndern|vergessen|festlegen)", "anmeldelink",
  "e mail adresse (?:zu )?best[äa]tigen", "(?:konto|registrierung) (?:zu )?(?:best[äa]tigen|aktivieren)",
  `(?:restablecer|cambiar|olvid(?:aste|ado|[oó])|crear)${between(2)} contrase[ñn]a`, "confirmar? tu (?:correo|cuenta|direcci[oó]n)",
  `(?:r[ée]initialiser|modifier|changer|oubli[ée])${between(2)} mot de passe`, "mot de passe oubli[ée]",
  "(?:confirmer|confirmez|activer|activez) (?:votre|ton) (?:adresse|compte|inscription)",
  `(?:reimpostare|reimposta|cambiare|cambia)${between(2)} password`, "password dimenticata",
  `(?:redefinir|alterar|esqueceu)${between(2)} senha`, "wachtwoord (?:opnieuw instellen|vergeten|wijzigen|resetten)",
]);

/** Under a subject that names one, any run of digits may be it: four to eight, or two groups of three or four. */
const ANY_CODE = /(?<![\p{L}\p{N}])(?:\d{4,8}|\d{3,4}[ -]\d{3,4})(?![\p{L}\p{N}])/u;

/** The start of an answer's subject, as mail programs write it: "Re: ", "AW: ", "Antw: ", "SV: ", "RES: ", "Re[2]: ". */
const ANSWER = /^\s{0,20}(?:re|aw|antw(?:ort)?|sv|vs|odp|rif|res|r|ynt)(?:\[\d{1,3}\]|\(\d{1,3}\))?\s?:/iu;

/** The start of a passed-on mail's subject: "Fwd: ", "FW: ", "WG: ", "TR: ", "RV: ", "ENC: ", "VB: ", "VS: ". */
const FORWARD = /^\s{0,20}(?:fwd?|wg|tr|rv|enc|vb|vs|doorst|i)(?:\[\d{1,3}\]|\(\d{1,3}\))?\s?:/iu;
/** The line this server and others write above a mail they pass on, whatever its subject says. */
const PASSED_ON = /^-{8,10} Forwarded message -{8,10}$/im;

/** A message as it is stored. */
export interface ShownMail {
  subject: string;
  text?: string | null;
  html?: string | null;
  /** The mailing list it came through. */
  listId?: string | null;
  /** Whether its headers or its sender say a machine sent it. Much of such mail doesn't: a small shop's reset mail. */
  automated: boolean;
  /** Whether the inbox sent it. */
  outgoing?: boolean;
}

/** What a message shows of a way into an account. */
export function letsIn(mail: ShownMail): LetsIn {
  const subject = mail.subject.slice(0, SUBJECT_READ);
  let text = mail.text?.slice(0, TEXT_READ) ?? null;
  const html = mail.html?.slice(0, HTML_READ) ?? null;
  if (mail.outgoing) {
    const passedOn = PASSED_ON.exec(text ?? "");
    if (!passedOn && !FORWARD.test(subject)) return LETS_IN.nothing;
    // From that line on: the person's own words above it may be long.
    if (passedOn) text = text!.slice(passedOn.index);
  } else if (!mail.automated && ANSWER.test(subject)) return LETS_IN.nothing;
  const words = `${subject}\n${modelText(text, html).slice(0, CATEGORIZE_TEXT_LIMIT)}`;
  const link = holdsLink(text, html);
  const code = pickCode(words, subject.length) !== null || holdsCode(words);
  // A code's words name one only when the mail holds one: "Code review" and "Your QR code" don't.
  const says = (WAY_IN.test(subject) && (link || code || ANY_CODE.test(words)))
    || (code && namesCode(subject)) || (CODICE.test(subject) && ANY_CODE.test(words));
  if (says) return mail.outgoing || (mail.automated && !mail.listId) ? LETS_IN.says : LETS_IN.may;
  return code || (link && TEXT_MAY.test(words)) ? LETS_IN.may : LETS_IN.nothing;
}
