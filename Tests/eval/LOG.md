# Eval-Log: Vervollständigung und Antwortvorschläge

Dateien:
- `completions.json`: alter Satz (113 Fälle, Do 19.11.2026)
- `completions_new.json`: neue Dev-Fälle (65, später 68; Di 8.12.2026, erfundene Personen, Firmen, Termine, Kontakte)
- `completions_holdout.json`: Holdout (34 Fälle), nur zu Beginn und am Ende gelaufen
- `replies.json` / `replies_holdout.json`: Ton der Antwortvorschläge (16 Dev, 8 Holdout), `--reply-eval`

Rauschen: etwa 1 bis 3 Fälle je Lauf (Netz-Timeouts, Modellschwankung, z. B. "Thanks for the meeting", "Grüssen").
Latenz schwankt mit dem Anbieter; bei langsamem Hauptmodell springt der Ersatz mit nur einem Kandidaten ein.

## Vervollständigung

| Schritt | Änderung | alt | neu (Dev) | Holdout |
|---|---|---|---|---|
| Basis | unverändert | 113, 110 (Median 679, 718 ms) | 51/65, 51/65 (772, 721 ms) | 27/34, 28/34 (875, 863 ms) |
| 1 | Eval: Kontakte/Adressbuch wie in der App; DateMath (relative Daten berechnet); genannte Termine auch außerhalb des Tagesplans (Agenda.mentioned); "am"/"im" nicht persönlich; Name am Satzanfang; Wörterbuch-Ende zählt nicht als Enthaltung; "10:30 am am" behoben; "between 10:30 am and 1 pm" als Bereich | 112 | 60/65 | |
| 2 | Sachgruppen im Kurzzeitgedächtnis (Lieferung = Zustellung = shipped); nackte Stunde im Englischen ("until 13" -> "1 pm"); Datumszeile direkt vor dem Text + Regel; "Ich bin am Tag bis" = Ende des letzten Termins | 111 (2 Timeouts im Dev) | 59/65 | |
| 3 | Fertiger Satz -> keine Anfrage (isFinished); Passwort/PIN nur wörtlich aus Kontext, Kennungen (Nummer, IBAN, Adresse) nur mit belegten Zahlen; "bis 13:15" ist ein Ende (Konfliktprüfung); Mail-Vervollständigung nur ein Satz | 111 | 65/65 | |
| 4 | Du/Sie aus der Anrede auch in Chats (Prompt + Filter); "Grüssen" -> "Grüßen" außer Schweiz; 3 Dev-Fälle Chat-Anrede | 109 (1 Timeout), 110, 112 | 66/68, 68/68 | 32/34, 32/34 (943, 873 ms) |

Latenz: Median der Fälle mit 3 Kandidaten blieb gleich (Basis 675/717 ms, Ende 713/711 ms). Höhere Gesamtmediane in
den letzten Läufen kommen von Fällen, in denen das Hauptmodell langsam war und der Ersatz einsprang.

## Antwortvorschläge (Nachrichten-Zentrale)

| Schritt | Änderung | Dev (16) | Holdout (8) |
|---|---|---|---|
| Basis | unverändert | 13/16, 13/16 (Vorschläge 39/48 je Lauf) | 8/8, 8/8 |
| 1 | ToneSignals (messbar: du/Sie, Begrüßung, Schluss auch im selben Absatz, Emojis, Kleinschreibung); ToneProfile: Begrüßungs-/Schlussquote, angesprochene Namen (isWith: Verlauf an diese Person oder nur allgemeine Mails); InboxPrompt.toneRules (feste Vorgaben: Anrede, kein Gruß im Chat, klein schreiben, keine Emojis, Förmlichkeit eines neuen Kontakts spiegeln); InboxPrompt.finish (falsche Anrede raus, Großschreibung am Anfang und Emojis wie im Verlauf, keine Gedankenstriche) | 16/16, 16/16, 16/16 | 7/8, 8/8 |

Offene Punkte: siehe Bericht (Emoji-Nutzer bekommt manchmal keinen Vorschlag mit Emoji; Code-Zeilen werden noch
vervollständigt; "Barrierefreih" ohne Wörterbuch-Treffer).

## Chat replies: refer to the conversation, three real options

New set `replies_chat.json` (8 invented WhatsApp/iMessage chats). Checks: at least two of three replies name
the topic from the history, no near-duplicate options, no laughing emojis on bad news, no placeholders in chats.

| Step | replies_chat | replies | replies_holdout |
|---|---|---|---|
| Baseline (old prompt, strict check "every reply") | 1/8 | 15/16 | |
| Rule "refer to history", majority check, sad-news filter, choose from offered options | 5/8 | 15/16 (1 timeout) | 7/8 (1 timeout) |
| Rule "name the topic in two of three", "read who owns what" | 7/8 | 16/16 | 8/8 |

## Apple Intelligence only (`--apple`), 2026-12-22

What someone without an API key gets. Same sets, on-device model, macOS 27.

| Set | Passed |
|---|---|
| completions | 75/113, 72/113 |
| replies | 11/16 |
| replies_chat | 3/8 |

Typical misses: times and facts from the calendar or history are ignored, common phrases stay empty. Translate and
rewrite now use their own short prompts for this model, without variants, synonyms or alternatives (they were often
wrong), and refuse texts over 2000 characters instead of dropping the middle.

### Short requests for the on-device model, 2026-12-22

Own short prompts in the language of the reply (`SmallPrompt`), greedy, plain text instead of JSON for single texts, one
request at a time with typing first (`ModelQueue`). Links, fixed phrases, "uni bis", greeting, sign-off and name come
from code. Times that are not in the mail, chat or calendar are dropped.

| Set | Before | After | Median time before (4 at once) | Median time after (1 at a time) |
|---|---|---|---|---|
| completions | 75/113, 72/113 | 87/113 | 4.4 s | 0.5 s |
| completions_holdout | | 27/34 | | 0.6 s |
| completions_new | | 55/68 | | 0.5 s |
| replies | 11/16 | 15/16 | 15 s | 2.0 s |
| replies_chat | 3/8 | 4/8 | | 1.8 s |
| replies_holdout | | 6/8 | | 2.9 s |

The times before and after are not directly comparable: the old runs sent four requests at once. completions was used
for tuning. The misses in completions_holdout and completions_new were read once and led to four general fixes (places,
compound words, sign-off after a sentence, invented times), so they are no longer fully unseen. Still weak: replies that
pick up something from earlier in the chat, and free times worked out from a full calendar.

### Chat replies: questions and news apart, 2026-12-23

From Apple's guidance for the on-device model: decide in code which prompt applies (`asksSomething`), let the model first
write down what the message is about (guided generation, first field), and Apple's own wording for the reply language
("The person's locale is de_DE. You MUST respond in German."). Prewarming a session with its prompt and streaming were
measured too and brought nothing for these short answers (419 ms fresh, 481 ms prewarmed). macOS 27 doubles the context
to 8192 tokens, so long requests are cut later.

| Set | Before | After |
|---|---|---|
| replies_chat | 4/8 | 5/8 |
| replies_chat_holdout (new) | 4/8 | 4/8 |
| replies | 15/16 | 14/16 and 15/16 |
| completions, _holdout, _new | 87, 27, 55 | 87, 27, 55 |

The score hardly moves, the texts do: the old prompt answered "hat geklappt" with "ich bin total glücklich" (the wrong
person), now it congratulates. "oh nein, gute besserung!" counts as a miss when the other two do not name the illness.
About 0.5 s slower per request. replies_chat_holdout was read while tuning, so it is no longer unseen.

### Groups and mail replies, 2026-12-23

Groups: a message that mentions or addresses someone else never gets a suggestion (`Addressing`, checked in code, not by
the model). WhatsApp stores mentions as a numeric id, so the open chat was not recognised and a simpler path answered.
Mail: earlier mails of the thread, the person's newest own mails to the same person (Apple Mail handed them over oldest
first) and a check that the reply belongs to the quoted mail. No refusals without a reason, lowercase after "Hallo Lena,".

| Set (on-device model) | Before | After |
|---|---|---|
| replies_thread (new, used for tuning) | | 6/6 |
| replies | 14/16 and 15/16 | 14/16 |
| replies_holdout | 6/8 | 6/8 |

Gemini was not measured.

### Mail replies people would really write, 2026-12-26

The small model copied the instruction ("1. agree / 2. agree, but it takes longer") into labels and text and wrote
officialese ("ich nehme das Angebot an, ich wähle den Termin"). Now code decides what the mail is about (`SmallMail`):
offered slots, "when do you have time?", plain information and open questions are answered by code, slots and free times
with the calendar. For requests, invitations and yes/no questions the model gets one or two samples of that kind only.
Labels always come from code. Open questions are never guessed (it answered "red" when asked for a shirt colour).

| Set (on-device model) | Before | After |
|---|---|---|
| replies_mail (new, used for tuning, some word checks removed) | | 17/17 |
| replies_thread | 6/6 | 5/6 |
| replies | 14/16 | 15/16 |
| replies_holdout | 6/8 | 7/8 |
| replies_chat, _holdout (chats, unchanged) | 5/8, 4/8 | 5/8, 4/8 |

Gemini was not measured.

### Mails from keywords, 2026-12-27

New: keywords become the finished mail. The small model gets the mail and the keywords as a list, plus three samples in the
right form of address. Code adds greeting and sign-off and checks the result: every number from the keywords must be there,
no new numbers, no question nobody asked for, no "not" lost, no words taken from the samples. If that fails, it tries once more
without the mail, and then falls back to the tidied keywords.

| Set (on-device model) | First version | Now |
|---|---|---|
| replies_notes (used for tuning) | 5/5 | 5/5 |
| replies_notes_holdout (used for tuning after the first run) | 3/6 | 6/6 |
| replies_notes_holdout2 (new, not used for tuning except one pronoun) | | 8/8 |
| replies_mail | 17/17 | 17/17 |
| replies_thread | 5/6 | 5/6 |
| replies, _holdout | 15/16, 7/8 | 15/16, 7/8 |

Gemini was not measured.
