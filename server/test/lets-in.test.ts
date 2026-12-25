// Mail that can let whoever reads it into an account (docs/contract-agents.md, "Kept from agents"), found by fixed rules
// as it is stored (src/codes/lets-in.ts): whether a mail says so itself, may be such mail, or shows nothing of the kind,
// in the seven languages; whose words count for less; and that a mail of any size is read in no time.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { letsIn, LETS_IN, type ShownMail, type LetsIn } from "../src/codes/lets-in.ts";

const { nothing, may, says } = LETS_IN;
const LINK = "Open https://acme.example/x to go on.";

/** A machine's mail to the inbox itself, not through a list. */
const machine = (subject: string, text: string, rest: Partial<ShownMail> = {}): LetsIn =>
  letsIn({ subject, text, html: null, listId: null, automated: true, ...rest });

describe("a machine's mail", () => {
  const cases: ReadonlyArray<readonly [subject: string, text: string, want: LetsIn]> = [
    // A code, its subject naming it.
    ["Your verification code", "Your code is 482913.", says],
    ["482913 is your Lumen code", "Enter it to sign in.", says],
    ["Ihr Bestätigungscode", "Ihr Code lautet 482913", says],
    ["Your mTAN", "Your code: 482913", says],
    ["Il tuo codice di verifica", "Il codice è 482913", says],
    ["Seu código de verificação", "Use 482913 para entrar", says],
    ["Il tuo codice Acme", "482913", says],
    // A password, signing in, and confirming an address or an account, beside a link.
    ["Reset your password", LINK, says],
    ["Your password was changed", LINK, says],
    ["Sign in to Lumen", LINK, says],
    ["New login from Berlin", LINK, says],
    ["Your magic link", LINK, says],
    ["Confirm your email address", LINK, says],
    ["Email confirmation", LINK, says],
    ["Please activate your account", LINK, says],
    ["Confirm it's you", LINK, says],
    ["Bestätige deine E-Mail-Adresse", LINK, says],
    ["Ihre Zugangsdaten", LINK, says],
    ["Restablece tu contraseña", LINK, says],
    ["Réinitialisez votre mot de passe", LINK, says],
    ["Confirmez votre adresse e-mail", LINK, says],
    ["Bevestig je e-mailadres", LINK, says],
    ["Wachtwoord vergeten?", LINK, says],
    // Or beside anything that may be a code.
    ["Sign in to Lumen", "Enter 4829 to go on.", says],
    ["Sign in to Lumen", "Enter 48291377 to go on.", says],
    ["Sign in to Lumen", "Enter 482 913 to go on.", says],
    ["Sign in to Lumen", "Your code is K7RT-92MX", says],
    ["Sign in to Lumen", "Now on the X48291 too.", nothing],
    // Only its text shows it.
    ["Welcome to Acme", `Please confirm your email address. ${LINK}`, may],
    ["Acme account", "Use code 482913 to continue", may],
    ["Your order has shipped", `Pickup code: 48291. ${LINK}`, may],
    ["20% off with your discount code", `Use code SPRING24 at checkout. ${LINK}`, may],
    ["Acme's autumn", "Your promo code: 482913", may],
    ["Hello from Acme", `Forgot your password? ${LINK}`, may],
    ["Hallo von Acme", `Passwort zurücksetzen: ${LINK}`, may],
    // Everyday mail that looks a little like it.
    ["Your order has shipped", `Order 48291 is on its way. ${LINK}`, nothing],
    ["Order confirmation", `Thanks for your order #48291. ${LINK}`, nothing],
    ["Registration confirmation: Harbor Conference", `See you there. ${LINK}`, nothing],
    ["Code review requested on usual-mail", `Please look at #4829. ${LINK}`, nothing],
    ["Pin your favourites", LINK, nothing],
    ["Un codice sconto per te", LINK, nothing],
    ["Invoice 2026-118", `Total EUR 1500. Kundennummer 48291. ${LINK}`, nothing],
    // Its subject names it, but the mail holds neither a code nor a link.
    ["About your password", "We will never ask you for it.", nothing],
    ["Lunch?", "", nothing],
  ];
  for (const [subject, text, want] of cases) {
    test(`"${subject}" ${["shows nothing", "may be one", "says so"][want]}`, () => assert.equal(machine(subject, text), want));
  }

  test("each word for a password, for signing in or for confirming, in a subject beside a link", () => {
    const subjects = [
      "Your new passcode", "Dein Passwort wurde geändert", "Neues Kennwort", "Ihre Anmeldedaten", "Su clave de acceso", "Sua nova senha",
      "Recuperar palavra-passe", "Je inloggegevens", "Your login details", "Your new credentials", "Two-factor is on", "Two-step is on",
      "2FA is on", "MFA is on",
      "Signing in from a new place", "Single sign-on at Acme", "Log on to Acme", "Trouble logging in?", "Neue Anmeldung", "Bei Acme anmelden",
      "Bei Acme einloggen", "Inicia sesión en Acme", "Nouvelle connexion", "Se connecter à Acme", "Connectez-vous à Acme", "Accedi ad Acme",
      "Nuovo accesso da Roma", "Iniciar sessão no Acme", "Entrar no Acme", "Inloggen bij Acme", "Nieuwe inlogpoging",
      "One verification left", "Vérification requise", "Verifizierung nötig", "Verificación pendiente", "Verifica in corso", "Verificação da conta",
      "Verificatie nodig", "E-Mail-Adresse bestätigen", "Konto jetzt aktivieren", "Aktiviere dein Konto", "Confirma tu cuenta",
      "Confirme seu e-mail", "Conferma il tuo indirizzo",
    ];
    for (const subject of subjects) assert.equal(machine(subject, LINK), says, subject);
  });

  const back = [
    "Recover your account", "Recover access to your Lumen account", "Get back into your account", "Regain access to your account",
    "Unlock your account", "Your account was locked", "Your account has been unlocked", "Account recovery", "Your recovery link",
    "New device or location", "Someone signed up from a new location", "New device detected", "Unrecognized browser",
    "Approve this device", "Authorise your new device", "Was this you?", "Is that really you?", "Your secure link", "Your one-time link",
    "Dein Konto entsperren", "Konto wiederherstellen", "Neues Gerät", "Warst du das?", "Recupera tu cuenta", "Nuevo dispositivo",
    "Recupere sua conta", "Récupérez votre compte", "Débloquer votre compte", "Nouvel appareil", "Recupera il tuo account",
    "Nuovo dispositivo", "Account herstellen", "Ontgrendel je account", "Nieuw apparaat",
  ];

  test("a way back into an account, or a device let in, beside a link", () => {
    for (const subject of back) {
      assert.equal(machine(subject, LINK), says, subject);
      assert.equal(machine(subject, "Nothing to open here."), nothing, `${subject}, without a link`);
      assert.equal(machine("Hello from Acme", `${subject}. ${LINK}`), may, `${subject}, in the text`);
    }
  });

  test("not a shop's, a bank's or a calendar's mail that sounds a little like one", () => {
    const subjects = [
      "Your new device has shipped", "A new location near you", "Your account statement", "Your meeting link", "Track your parcel with this link",
      "Neues von deinem Konto", "Recover from a long week", "Unlock 20% off", "Thank you for your order", "Your account manager",
    ];
    for (const subject of subjects) assert.equal(machine(subject, LINK), nothing, subject);
  });

  test("and in the text alone, where they only may mean it, and nothing without a link", () => {
    const texts = [
      "Choose a new password", "You asked for a password reset", "Forgotten password", "Here is your magic link", "Your login link",
      "A link to sign in", "Sign in with this link", "Verify this device", "Kennwort ändern", "Dein Anmeldelink", "Dein Login-Link",
      "Bitte E-Mail-Adresse bestätigen", "Konto zu aktivieren", "¿Olvidaste tu contraseña?", "Confirma tu correo", "Changer de mot de passe",
      "Mot de passe oublié", "Confirmez votre adresse", "Reimposta la tua password", "Password dimenticata", "Esqueceu sua senha?",
      "Wachtwoord wijzigen",
      "Open Lumen with this link and don’t share it with anyone", "Never forward this link",
    ];
    for (const words of texts) {
      assert.equal(machine("Hello from Acme", `${words}. ${LINK}`), may, words);
      assert.equal(machine("Hello from Acme", `${words}.`), nothing, `${words}, without a link`);
    }
  });

  test("its HTML is read when it has no text: the words and the links", () => {
    const html = (body: string): Partial<ShownMail> => ({ text: null, html: `<html><body>${body}</body></html>` });
    assert.equal(machine("Sign in to Lumen", "", html(`<a href="https://lumen.example/in">Sign in</a>`)), says);
    assert.equal(machine("Your code", "", html("<p>Your code is <b>482913</b></p>")), says);
    assert.equal(machine("Welcome to Acme", "", html(`<p>Please confirm your email address.</p><a href="https://acme.example/c">Confirm</a>`)), may);
    assert.equal(machine("Sign in to Lumen", "", html("<p>Come back soon</p>")), nothing);
  });

  test("a subject is read to 1,000 characters and a text to 4,000, as a model reads them", () => {
    assert.equal(machine(`${"x".repeat(900)} your verification code`, "482913"), says);
    assert.equal(machine(`${"x".repeat(1_100)} your verification code`, "482913"), nothing);
    assert.equal(machine("Hello", `${"word ".repeat(700)}your code is 482913`), may);
    assert.equal(machine("Hello", `${"word ".repeat(900)}your code is 482913`), nothing);
  });
});

describe("whose words count for less", () => {
  const person = (subject: string, text: string): LetsIn => machine(subject, text, { automated: false });

  test("through a mailing list a subject only may mean it: it is often somebody's own words", () => {
    const list = { listId: "app.acme.github.example" };
    assert.equal(machine("[acme/app] Fix the login page (#45)", LINK, list), may);
    assert.equal(machine("Your verification code", "Your code is 482913", list), may);
    assert.equal(machine("[acme/app] Update docs (#45)", LINK, list), nothing);
    assert.equal(machine("Your weekly digest", `News. ${LINK} Unsubscribe`, list), nothing);
  });

  test("so it does in mail that doesn't say a machine sent it, as a small shop's reset mail doesn't", () => {
    assert.equal(person("Reset your password", LINK), may);
    assert.equal(person("Your verification code", "Your code is 482913"), may);
    assert.equal(person("The code for the door", "It is 482913"), may);
    assert.equal(person("Lunch?", LINK), nothing);
  });

  test("a person's answer in a conversation is none, whatever it talks about; a machine's still is", () => {
    for (const subject of ["Re: Reset your password", "RE: the login page", "AW: Zugangsdaten", "Antw: wachtwoord", "SV: lösenord login", "RES: senha", "Re[2]: Password", "Re : mot de passe"]) {
      assert.equal(person(subject, `${LINK} The code is 482913.`), nothing, subject);
    }
    assert.equal(machine("Re: Reset your password", LINK), says);
    // Not the start of an answer.
    assert.equal(person("Reset: password", LINK), may);
    assert.equal(person("Fwd: Reset your password", LINK), may);
  });
});

describe("what the inbox itself sent", () => {
  const own = (subject: string, text: string, rest: Partial<ShownMail> = {}): LetsIn => machine(subject, text, { automated: false, outgoing: true, ...rest });
  const LINE = "---------- Forwarded message ----------";

  test("its own words are none, whatever they say", () => {
    for (const subject of ["Your verification code", "Reset your password", "Re: Your verification code", "Forward: the code"]) {
      assert.equal(own(subject, `The code is 482913. ${LINK}`), nothing, subject);
    }
  });

  test("a mail it passes on shows what that one showed, by its subject or the line above it", () => {
    for (const start of ["Fwd:", "FW:", "Fw :", "WG:", "TR:", "RV:", "ENC:", "VB:", "Fwd[2]:"]) {
      assert.equal(own(`${start} Reset your password`, LINK), says, start);
      assert.equal(own(`${start} Lunch?`, LINK), nothing, start);
    }
    assert.equal(own("Can you do this?", `See below\n\n${LINE}\nFrom: Acme\nSubject: Your code\n\nYour code is 482913`), may);
    // Another program's line, and one that isn't one.
    assert.equal(own("Can you do this?", "-------- Forwarded Message --------\nYour code is 482913"), may);
    assert.equal(own("Can you do this?", `They wrote "${LINE}" and your code is 482913`), nothing);
  });

  test("it is read from that line on, however long the words above it are", () => {
    const words = "word ".repeat(2_000);
    assert.equal(own("Fwd: Hello from Acme", `${words}\n${LINE}\nYour code is 482913`), may);
    assert.equal(own("Fwd: Hello from Acme", `${words}\nYour code is 482913`), nothing);
  });
});

test("a megabyte of anything is read in no time", () => {
  for (const filler of ["a", " ", "ab ", "a-", "bestätigen ", "code 4829 ", "reset your ", "4829 ", "<a href=", "re ", "-", "---------- Forwarded message ---------\n"]) {
    const body = filler.repeat(Math.ceil(1_000_000 / filler.length));
    const from = performance.now();
    letsIn({ subject: body, text: body, html: `<p>${body}</p>`, listId: null, automated: true });
    letsIn({ subject: body, text: null, html: `<p>${body}</p>`, listId: null, automated: true });
    letsIn({ subject: body, text: body, html: `<p>${body}</p>`, listId: null, automated: false, outgoing: true });
    const took = performance.now() - from;
    // It takes a few milliseconds; a pattern that goes back and forth would take minutes.
    assert.ok(took < 2_000, `${JSON.stringify(filler)}: ${Math.round(took)} ms`);
  }
});
