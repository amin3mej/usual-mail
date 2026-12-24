// What a message itself says, and whether that asks something, by plain rules (docs/contract-answers.md, "Did it ask
// something"). The rules decide without an AI key and always for threads that are done; the server's AI is given the same
// words (ask.ts). Every pattern has bounded gaps, so reading stays linear in the text. Pure.

import { modelText } from "../ai/text.ts";

/** Any of these as whole words, in lower case. */
const words = (...sources: string[]): RegExp => new RegExp(`(?<![\\p{L}\\p{N}])(?:${sources.join("|")})(?![\\p{L}\\p{N}])`, "gu");

/** The line some mail apps put over the mail they quote or pass on whole ("cleanText" leaves three of a run of dashes). */
const OVER_QUOTE = new RegExp(`^-{2,}\\s*(?:${[
  "original message", "forwarded message", "ursprüngliche nachricht", "weitergeleitete nachricht", "message d'origine", "message original",
  "message transféré", "mensaje original", "mensaje reenviado", "messaggio originale", "messaggio inoltrato", "oorspronkelijk bericht",
  "doorgestuurd bericht", "mensagem original", "mensagem encaminhada",
].join("|")})\\s*-{2,}$|^begin forwarded message:$|^anfang der weitergeleiteten nachricht:?$`, "i");
/** "On Monday, 16 November 2026 at 10:12, Ana <ana@…> wrote:", over a quoted mail. It may run over three lines. */
const WROTE_START = /^(?:on|am|le|el|il|op|em|den|a)\s/i;
const WROTE_END = /(?:wrote|schrieb|a écrit|escribió|ha scritto|schreef|escreveu|skrev)(?:\s[^:\n]{0,120})?\s?:$/i;
/** The head Outlook puts over it: "From: …", then "Sent: …" within a few lines. */
const HEAD_FROM = /^(?:from|von|de|da|van|fra|från)\s?:\s?\S/i;
const HEAD_SENT = /^(?:sent|gesendet|envoyé|enviado|enviada|inviato|verzonden|sendt|skickat|date|datum|fecha|data)\s?:/i;
const LONGEST_LINE = 400;

/** Where a line that names the quoted mail ends, when one starts at `at`; null otherwise. */
function wroteLine(lines: readonly string[], at: number): number | null {
  if (!WROTE_START.test(lines[at]!)) return null;
  let joined = "";
  for (let i = at; i < Math.min(at + 3, lines.length); i++) {
    joined = `${joined} ${lines[i]!}`.trim();
    if (joined.length > LONGEST_LINE) return null;
    if (WROTE_END.test(joined)) return i;
  }
  return null;
}

/**
 * The words a message's writer wrote in it, as a model reads mail: without the mail quoted under or between them, a
 * forwarded mail, or a signature set apart by "--".
 */
export function ownWords(text: string | null, html: string | null): string {
  const lines = modelText(text, html).split("\n");
  const own: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]!;
    if (line.startsWith(">")) continue;
    if (line === "--" || OVER_QUOTE.test(line)) break;
    if (HEAD_FROM.test(line) && lines.slice(i + 1, i + 5).some((next) => HEAD_SENT.test(next))) break;
    const end = wroteLine(lines, i);
    if (end !== null) {
      // Quoted with ">": what follows the quote is theirs again. Quoted without: everything below is the other mail.
      const next = lines.slice(end + 1).find((each) => each !== "");
      if (!next?.startsWith(">")) break;
      i = end;
      continue;
    }
    if (line !== "___") own.push(line);
  }
  return own.join("\n").trim();
}

/** Up to the end of the sentence. */
const REST = "[^.!?\\n]{0,120}";

/** Said to be polite: it names a question, or asks for word, without waiting for any. */
const POLITE: readonly RegExp[] = [
  // "How are you?"
  words("how are you(?: doing| all)?(?: today)?", "how's it going", "wie geht(?:'s| es)(?: dir| ihnen| euch)?", "alles gut bei (?:dir|euch|ihnen)",
    "ça va", "comment (?:vas-tu|allez-vous)", "¿?cómo est(?:ás|á|áis)", "¿?qué tal", "come (?:stai|sta|va)", "hoe gaat het(?: met (?:je|u|jullie))?", "tudo bem"),
  // "Let me know if you have any questions."
  words(`(?:(?:please |just |do |and ){0,3}(?:let (?:me|us) know|feel free[^.!?\\n]{0,40}|don'?t hesitate[^.!?\\n]{0,40}|reach out|get in touch|contact (?:me|us)|reply|write|call) )?`
    + `(?:if|should) (?:you|there)[^.!?\\n]{0,60}(?:questions?|anything|something else|concerns|problems|issues|further|more information|assistance|help)${REST}`),
  words(`(?:(?:bitte |gerne? |einfach ){0,3}(?:melde dich|melden sie sich|meldet euch)[^.!?\\n]{0,20} )?(?:bei|für) (?:weiteren |etwaigen |allfälligen )?(?:rück)?fragen${REST}`,
    `(?:falls|wenn|sollten|solltest) (?:du|sie|ihr)[^.!?\\n]{0,30}(?:rück)?fragen${REST}`),
  words(`n'hésite[sz]?[- ]?(?:pas)?${REST}`, `(?:si vous avez|si tu as|pour toute)[^.!?\\n]{0,30}questions?${REST}`),
  words(`(?:cualquier|si tienes?|si tenéis)[^.!?\\n]{0,30}(?:dudas?|preguntas?|consultas?)${REST}`, `no dud(?:es|e|éis) en${REST}`),
  words(`(?:per qualsiasi|se hai|se ha|se avete)[^.!?\\n]{0,30}(?:domand[ae]|dubbio?|chiariment[oi])${REST}`, `non esit(?:are|i|ate) a${REST}`),
  words(`(?:als je|als u|als jullie|mocht je|mocht u|bij)[^.!?\\n]{0,30}vragen${REST}`),
  words(`(?:qualquer|se tiver|se tiveres)[^.!?\\n]{0,30}(?:dúvidas?|quest(?:ão|ões)|perguntas?)${REST}`),
];

/** Asks for something without a question mark, in seven languages. */
const REQUESTS: readonly RegExp[] = [
  words("(?:could|can|would|will) (?:you|someone|anyone)", "please (?!find|see|note|be aware|accept|ignore|disregard|don'?t|do not|feel)[a-z]+",
    "let (?:me|us) know", "tell (?:me|us) (?:what|which|when|if|whether|how|where|who|why)", "get back to (?:me|us)",
    "(?:i|we) (?:still |also |just )?need (?:you|your)", "(?:i|we)(?:'d| would) (?:like|love) (?:your|you to)", "(?:i|we)(?:'d| would) (?:suggest|propose)", "any (?:news|updates?|thoughts)",
    "appreciate (?:it if|your (?:help|feedback|reply|response|answer|thoughts))", "(?:waiting for|await|awaiting) your",
    "look(?:ing)? forward to (?:hearing|your (?:reply|answer|response|feedback|thoughts|confirmation))"),
  words("bitte(?! (?:beachten|finden|entnehmen|nicht|sehr|schön|ignorieren))", "(?:kannst|könntest|würdest|magst) du", "(?:können|könnten|würden|könnt|könntet) (?:sie|ihr)",
    "(?:gib|gebt|geben sie|sag|sagt|sagen sie)[^.!?\\n]{0,30} bescheid", "(?:sag|sagt|sagen sie) (?:mir|uns)", "(?:ich|wir) (?:brauchen?|bräuchten?)", "(?:freue|freuen|warte|warten)[^.!?\\n]{0,20} (?:auf|über)[^.!?\\n]{0,20} (?:antwort|rückmeldung|nachricht)",
    "um (?:eine )?(?:kurze )?(?:rückmeldung|antwort|bestätigung)"),
  words("(?:pouvez|pourriez|peux|pourrais)[- ](?:vous|tu)", "merci de (?!votre|vos|ton|ta|tes)[\\p{L}]+", "veuillez (?!trouver|noter|agréer|recevoir)[\\p{L}]+",
    "(?:dites|dis|tenez|tiens)[- ](?:moi|nous)", "dans l'attente de (?:votre|ta|vos)", "s'il (?:vous|te) pla[iî]t"),
  words("(?:puedes?|podrías?|podéis|podríais) [\\p{L}]+r(?:me|nos|lo|la|los|las)?", "por favor", "quedo a la espera", "espero (?:tu|su|vuestra) (?:respuesta|confirmación)",
    "avísa(?:me|nos)", "dime", "dígame", "envíame", "envíeme", "mándame"),
  words("(?:puoi|può|potete|potresti|potrebbe|potreste) [\\p{L}]+r(?:e|mi|ci|lo|la|gli)", "per (?:favore|cortesia|piacere)", "(?:fammi|facci|fatemi|fateci|mi faccia) sapere", "(?:dimmi|dicci|ditemi|mi dica)",
    "attendo", "in attesa di"),
  words("(?:kun|kunt|kan|zou|zoudt|wil|wilt) (?:je|jij|u|jullie)", "laat[^.!?\\n]{0,10} (?:me|mij|ons|het)[^.!?\\n]{0,10} weten", "alsjeblieft", "graag (?:ontvang|hoor|verneem)"),
  words("(?:pode|podes|podem|poderia|poderias|consegue|consegues) [\\p{L}]+r(?:-me|-nos)?", "se faz favor", "aguardo", "fico (?:a aguardar|à espera)", "(?:diga|diz|avise|avisa)-?me"),
];

/** An address or a link may hold a question mark of its own. */
const NOT_WORDS = /\bhttps?:\/\/\S{1,2000}|\bwww\.\S{1,2000}|\S{1,200}@\S{1,200}/gi;

/** Whether a message's own words ask something: a question mark, or a request, beyond what is only polite. */
export function asksSomething(own: string): boolean {
  let read = own.replace(NOT_WORDS, " ").replace(/[’‘`´]/g, "'").toLowerCase();
  for (const polite of POLITE) read = read.replace(polite, " ");
  // A question mark left over from "how are you?" stands alone.
  if (/[\p{L}\p{N}"'»”)\]] ?[?？؟]/u.test(read)) return true;
  return REQUESTS.some((request) => read.search(request) !== -1);
}
