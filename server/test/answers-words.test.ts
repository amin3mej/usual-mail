// What a message itself says, and whether that asks something, by the server's own reading (docs/contract-answers.md,
// "Did it ask something"): quoted mail, forwarded mail and signatures left out; questions and requests in seven languages;
// words that are only polite; and reading that stays linear on any text.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { asksSomething, ownWords } from "../src/answers/words.ts";

const asks = (text: string): boolean => asksSomething(ownWords(text, null));

describe("A message's own words", () => {
  test("mail quoted with > is left out, wherever it stands", () => {
    assert.equal(ownWords("Tuesday works.\n\n> Could we meet on Tuesday?\n> Ana", null), "Tuesday works.");
    assert.equal(ownWords("> Which size?\nMedium, please send two.\n> And the colour?\nBlue.", null), "Medium, please send two.\nBlue.");
  });

  test("Apple Mail and Gmail: the line that names the quoted mail goes with it", () => {
    const apple = "Yes, let's do that.\n\nMara\n\n> On 16. Nov 2026, at 10:12, Ana Lima <ana@lima.example> wrote:\n> \n> Shall we sign?";
    assert.equal(ownWords(apple, null), "Yes, let's do that.\n\nMara");
    const gmail = "All good, thank you.\n\nOn Mon, 16 Nov 2026 at 10:12, Ana Lima <ana@lima.example> wrote:\n\n> Shall we sign?\n";
    assert.equal(ownWords(gmail, null), "All good, thank you.");
    // Over two lines, as Gmail wraps it.
    const wrapped = "Thanks.\n\nOn Mon, 16 Nov 2026 at 10:12, Ana Lima, Lima Studio <\nana@lima.example> wrote:\n\n> Shall we sign?\n";
    assert.equal(ownWords(wrapped, null), "Thanks.");
  });

  test("a quoted mail without > marks ends the words, in each language's line", () => {
    for (const line of [
      "On Mon, 16 Nov 2026 at 10:12, Ana <ana@lima.example> wrote:",
      "Am Mo., 16. Nov. 2026 um 10:12 Uhr schrieb Ana <ana@lima.example>:",
      "Le lun. 16 nov. 2026 à 10:12, Ana <ana@lima.example> a écrit :",
      "El lun, 16 nov 2026 a las 10:12, Ana (<ana@lima.example>) escribió:",
      "Il giorno lun 16 nov 2026 alle ore 10:12 Ana <ana@lima.example> ha scritto:",
      "Op ma 16 nov 2026 om 10:12 schreef Ana <ana@lima.example>:",
      "Em seg., 16 de nov. de 2026 às 10:12, Ana <ana@lima.example> escreveu:",
    ]) {
      assert.equal(ownWords(`Fine by me.\n\n${line}\nShall we sign on Tuesday?`, null), "Fine by me.", line);
    }
  });

  test("Outlook's head over the quoted mail ends them", () => {
    assert.equal(ownWords("Agreed.\n\nFrom: Ana Lima <ana@lima.example>\nSent: Monday, 16 November 2026 10:12\nTo: Mara\nSubject: Contract\n\nShall we sign?", null), "Agreed.");
    assert.equal(ownWords("Passt.\n\nVon: Ana Lima <ana@lima.example>\nGesendet: Montag, 16. November 2026 10:12\nAn: Mara\nBetreff: Vertrag\n\nUnterschreiben wir?", null), "Passt.");
    assert.equal(ownWords("D'accord.\n\nDe : Ana Lima <ana@lima.example>\nEnvoyé : lundi 16 novembre 2026 10:12\nÀ : Mara\nObjet : Contrat\n\nOn signe ?", null), "D'accord.");
    // "From:" in someone's own words, with no "Sent:" near it, ends nothing.
    assert.equal(ownWords("From: Berlin\nTo: Porto\nCan you book it?", null), "From: Berlin\nTo: Porto\nCan you book it?");
  });

  test("a forwarded mail and a signature end them", () => {
    assert.equal(ownWords("For your files.\n\n---------- Forwarded message ---------\nFrom: Ana\nDate: Mon\n\nShall we sign?", null), "For your files.");
    assert.equal(ownWords("Zur Info.\n\n-------- Weitergeleitete Nachricht --------\nBetreff: Vertrag\n\nUnterschreiben wir?", null), "Zur Info.");
    assert.equal(ownWords("Begin forwarded message:\n\nShall we sign?", null), "");
    assert.equal(ownWords("Sent the file.\n--\nMara Lind\nQuestions? Call me.", null), "Sent the file.");
    assert.equal(ownWords("Sent the file.\n-- \nMara Lind\nQuestions? Call me.", null), "Sent the file.");
  });

  test("HTML mail reads as its text; a quote in a blockquote is left out like one with >", () => {
    const html = "<div>Done, see the file.</div><br><div class=\"gmail_quote\"><div>On Mon, 16 Nov 2026 at 10:12, Ana &lt;ana@lima.example&gt; wrote:</div><blockquote>Can you send it?</blockquote></div>";
    assert.equal(asksSomething(ownWords(null, html)), false, ownWords(null, html));
    assert.match(ownWords(null, html), /^Done, see the file\.$/);
    const outlook = "<p>Agreed.</p><div style=\"border-top:solid #E1E1E1 1.0pt\"><p><b>From:</b> Ana Lima &lt;ana@lima.example&gt;<br><b>Sent:</b> Monday, 16 November 2026 10:12<br><b>To:</b> Mara<br><b>Subject:</b> Contract</p></div><p>Shall we sign?</p>";
    assert.equal(ownWords(null, outlook), "Agreed.");
  });
});

describe("Whether they ask something", () => {
  test("a question, in any language, also in quotes or before a bracket", () => {
    for (const text of [
      "Shall we meet on Tuesday?", "When does it arrive ?", "Did you mean \"net 30\"?", "Is that right (the second one)?",
      "Passt Dienstag?", "On se voit mardi ?", "¿Quedamos el martes?", "Ci vediamo martedì?", "Zien we elkaar dinsdag?", "Pode ser terça?", "明日は大丈夫ですか？",
    ]) assert.equal(asks(text), true, text);
  });

  test("a request without a question mark, in seven languages", () => {
    for (const text of [
      "Could you send me the signed copy by Friday.", "Please confirm the date.", "Let me know what you think.", "I need your approval before we ship.",
      "Looking forward to your reply.", "Any news on the contract would help.", "Would appreciate your feedback.",
      "I still need your bank details to pay you.", "Tell me which ten you want for the menu.", "I'd like your call before we make an offer.", "I would suggest Thursday at two.",
      "Bitte schicken Sie mir den Vertrag.", "Kannst du mir das kurz bestätigen", "Gib mir bitte Bescheid.", "Wir freuen uns auf Ihre Rückmeldung.",
      "Ich bräuchte noch den Preis für 200 Stück.", "Sag mir, welche Farbe du willst.",
      "Pourriez-vous m'envoyer le contrat signé.", "Merci de confirmer la date.", "Dites-moi si mardi vous convient.",
      "¿Puedes enviarme el contrato", "Por favor, confirma la fecha.", "Quedo a la espera de tu respuesta.",
      "Potresti inviarmi il contratto.", "Fammi sapere entro venerdì.", "Dimmi quale preferisci.", "Resto in attesa di un riscontro.",
      "Kun je me het contract sturen.", "Laat me weten wat je ervan vindt.", "Graag hoor ik van je.",
      "Pode enviar-me o contrato.", "Diga-me se terça serve.", "Fico a aguardar.",
    ]) assert.equal(asks(text), true, text);
  });

  test("thanks, a yes, news and a closing word don't", () => {
    for (const text of [
      "Thanks, that's all I needed!", "Perfect, see you on Tuesday.", "The parcel arrived this morning.", "Please find the invoice attached.", "Please note we are closed on Monday.",
      "Danke dir, passt so.", "Anbei die Rechnung. Bitte beachten Sie die neue Adresse.", "Super, bis Dienstag!",
      "Merci beaucoup, à mardi.", "Merci de votre aide.", "Veuillez trouver la facture ci-jointe.",
      "Gracias, todo perfecto.", "Grazie mille, a martedì.", "Dank je wel, tot dinsdag.", "Obrigada, até terça.",
    ]) assert.equal(asks(text), false, text);
  });

  test("words that are only polite don't: how are you, and any questions, let me know", () => {
    for (const text of [
      "Hi Mara, how are you? Here is the signed copy.", "If you have any questions, please let me know.", "Please let me know if you have any questions.",
      "Don't hesitate to reach out if you need anything else.", "Should you have any further questions, feel free to contact us.",
      "Hallo Mara, wie geht es dir? Anbei der Vertrag.", "Bei Fragen melde dich gerne.", "Melden Sie sich gerne bei Rückfragen.",
      "Bonjour, comment allez-vous ? Voici le contrat.", "N'hésitez pas à me contacter pour toute question.",
      "Hola, ¿qué tal? Te mando el contrato.", "Si tienes alguna duda, me dices.", "Ciao, come stai? Ecco il contratto.", "Hoe gaat het? Hier is het contract.",
      "Tudo bem? Segue o contrato.", "Se tiver alguma dúvida, estou disponível.",
    ]) assert.equal(asks(text), false, text);
  });

  test("a question beside the polite words still counts", () => {
    assert.equal(asks("Hi Mara, how are you? Could you sign the second page?"), true);
    assert.equal(asks("Hallo, wie geht es dir? Kannst du mir den Vertrag schicken?"), true);
    assert.equal(asks("Which colour do you want? If you have any questions, let me know."), true);
  });

  test("a question mark in a link or an address asks nothing", () => {
    assert.equal(asks("Here is the file: https://files.example/get?id=12&x=y?"), false);
    assert.equal(asks("Track it on www.parcels.example/track?no=4711"), false);
    assert.equal(asks("Done. ???"), false);
  });

  test("a question in the quoted mail or the signature isn't this writer's", () => {
    assert.equal(asks("Done!\n\n> Could you send it?"), false);
    assert.equal(asks("Done!\n\nOn Mon, 16 Nov 2026, Ana <ana@lima.example> wrote:\nCould you send it?"), false);
    assert.equal(asks("Done!\n-- \nMara\nQuestions? Call me."), false);
  });

  test("reading is quick on very long and hostile text", () => {
    const hostile = [
      "if you have ".repeat(20_000), "on ".repeat(50_000), "please ".repeat(40_000), "let me know if you ".repeat(20_000),
      "https://".repeat(20_000), "a@".repeat(60_000), "@".repeat(100_000), "-".repeat(100_000), "> ".repeat(60_000), "from: ".repeat(30_000),
      "wrote:\n".repeat(30_000), "On x\n".repeat(30_000), "From: x\n".repeat(30_000), "\"?".repeat(50_000), "bei weiteren ".repeat(20_000),
      "se tiver ".repeat(20_000), "n'hésitez pas ".repeat(20_000), "looking forward to ".repeat(15_000), "z".repeat(200_000),
    ];
    for (const text of hostile) {
      const started = performance.now();
      asks(text);
      const took = performance.now() - started;
      assert.ok(took < 1_000, `${JSON.stringify(text.slice(0, 24))} took ${Math.round(took)} ms`);
    }
  });
});
