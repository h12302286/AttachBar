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
