<p align="center"><img src="docs/logo.png" width="128" alt="AttachBar logo: a paperclip holding a glowing bar"></p>

# AttachBar

**Answers your mails the way you write.** Hit Reply in Outlook, Apple Mail or Gmail and three finished answers are
there, in your own tone. Or type a few keywords and get the whole mail. It also completes your sentences in any app,
finds the link you are about to look for, and gets you ready for your meetings.
It lives in the menu bar, works in every app, and keeps your data on your Mac.

[![CI](https://github.com/h12302286/AttachBar/actions/workflows/ci.yml/badge.svg)](https://github.com/h12302286/AttachBar/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/h12302286/AttachBar)](https://github.com/h12302286/AttachBar/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)

<p align="center">
  <img src="docs/reply.png" width="49%" alt="Three replies in your tone, right above the input field">
  <img src="docs/rewrite.png" width="49%" alt="Improve any selected text with ⌥R">
</p>

**Highlights**

- **Mail comes first.** Full answers with greeting and sign-off, free times from your calendar, mails from keywords,
  and a list of your own mails nobody has answered yet.
- **Writes like you.** It learns from your own sent messages how you write with each person: language,
  length, Du or Sie, greetings, emojis. Replies sound like you, not like a chatbot.
- **Works everywhere.** Any text field in any app: Outlook, Mail, Gmail, Slack, Notion, the browser.
- **Knows your context.** Your calendar, contacts, the chat that is open and what you just read, so a
  suggested time is really free and an address is really the right one.
- **Your data stays on your Mac.** Messages are read locally. With Apple Intelligence the writing happens on your
  Mac too. With Gemini or Claude, only the text needed for one task goes to that provider, with your own key.

## Install

You need macOS 14 (Sonoma) or newer. On macOS 26 or newer with Apple Intelligence turned on, AttachBar works
right away, free and without a key. Otherwise you need an API key (Google Gemini has a free tier). Gemini and
Claude also write better replies than Apple's on-device model.

**Option A: download.** Get **AttachBar-x.y.z.dmg** from the
[latest release](https://github.com/h12302286/AttachBar/releases/latest), open it and drag AttachBar into Applications.

AttachBar is open source and not notarized by Apple, so the first launch needs one extra click: open
AttachBar, click *Done* in the warning, then go to **System Settings → Privacy & Security**, scroll down and
click **Open Anyway**. You only do this once.

After an update, macOS treats AttachBar as a new app for the same reason. It may ask you to turn on Accessibility and
Full Disk Access again, and it asks once for your Mac password so AttachBar can read its Keychain entry. Click
*Always Allow* there.

**Option B: one line in the Terminal.** Downloads the latest release, installs it and opens it:

```bash
curl -fsSL https://raw.githubusercontent.com/h12302286/AttachBar/main/scripts/install.sh | bash
```

**Option C: build it yourself.** See [Build from source](#build-from-source).

### First launch: two minutes of setup

<p align="center">
  <img src="docs/setup-permissions.png" width="49%" alt="Setup: permissions with live status">
  <img src="docs/setup-style.png" width="49%" alt="Setup: what AttachBar learned about your writing style">
</p>

AttachBar opens a short setup guide:

1. **Permissions.** Accessibility (required), plus Full Disk Access for Apple Mail, Calendar and
   Contacts (optional). Each shows a live check mark once granted.
2. **Your AI.** Apple Intelligence (free, no key), Gemini, Claude or local only. A key is stored in your macOS
   Keychain. Get one at [aistudio.google.com/apikey](https://aistudio.google.com/apikey) (free tier) or
   [console.anthropic.com](https://console.anthropic.com/settings/keys).
3. **Learning your style.** AttachBar reads your own sent messages on your Mac and shows what it learned:
   your language, typical length, emojis, greetings, and with how many people you write in a different tone.
4. **Shortcuts.** A one-page cheat sheet, and the option to open AttachBar at login.

You can run the setup again any time from the menu bar icon → *Setup …*.

### Windows

While a window like Meetings or the Message Center is open, AttachBar has an icon in the Dock and shows up in ⌘ Tab.
Switch to another app and these windows step aside; click the Dock icon to get them back as they were. You can turn
this off in *Settings → General*.

### The menu bar panel

<p align="center">
  <img src="docs/menu.png" width="40%" alt="Menu bar panel with status, pause and tool tiles">
  <img src="docs/settings.png" width="58%" alt="Settings with a sidebar of categories">
</p>

Click the paperclip in the menu bar: status and the active AI model at a glance, **Pause** for everything,
each tool as a tile you switch on or off with one click, and quick access to the Message Center and the
quick picker. **Settings** are sorted into pages (General, AI model, Writing, Voice & meetings, Shortcuts, Knowledge, Memory,
Connections, Files & images), with live permission status and your API key shown as saved or missing.

### Updating

Download the new release (or run the one-liner again). Because releases are not signed with an Apple
Developer ID, macOS may ask you to turn Accessibility for AttachBar off and on again after an update.

## What it does

### ⇥ Complete anything, in any app
Pause while typing and the continuation appears in gray right after the cursor. **Tab** accepts all of it,
**⌥→** takes one word, **esc** hides it. Enter is never intercepted, so it still sends your message.

Suggestions are grounded in what is actually going on:

- **Your calendar.** "I'm free on Thursday" only suggests times that really are free.
- **Your contacts and mail history.** "You can reach Lena at" completes her real address.
- **What you just looked at.** The page you read, the text you copied, the chat that is open.
- **Your own words.** Long German compounds, names and spelling you use, without made-up numbers.

It stays quiet where it would get in the way: terminals, code in editors, password fields, finished sentences.

### ⌥⌘M Message Center

![Message Center with conversations waiting for a reply](docs/message-center.png)

All mails that are waiting for your reply, from Apple Mail and Outlook (Microsoft 365), in one window. For each one AttachBar suggests three replies **in the tone you use with that
person**: greeting, sign-off, Du or Sie, length. Pick one, edit it, and send it with five seconds to undo,
or save it as a draft and finish it in your mail app.

- **Keywords.** Type "yes, but only from 3 pm, ask for the slides" and get the finished mail.
- **Waiting for them.** Your own mails with a question nobody has answered after three days, with a friendly reminder ready.
- **Just for your information.** Mails that ask nothing of you are folded away at the bottom.

### Mails from keywords, right in Outlook, Apple Mail and Gmail

Hit Reply, type a few keywords and press **⌥R** with nothing selected. AttachBar writes the finished mail from them,
with nothing left out and nothing invented. **Return** replaces your keywords with it.

### Optional: three replies right in WhatsApp and Messages

This is **off by default**. Turn it on in *Settings → Writing → Chats*.

<img src="docs/reply.png" width="520" alt="Reply card with three suggestions">

Open a chat with an unanswered message and three replies appear above the input field, written with the whole
conversation in mind and in your tone with that person. **↑↓** to choose, **Return**, **Tab** or **⌥1 to ⌥3**
to insert, **esc** to dismiss. After esc the card stays closed in that chat for 20 minutes, even when new
messages arrive; press **Tab** in the empty field to bring it back right away. You can drag the card anywhere; it remembers the spot (double-click resets it).

### Replies that are ready before you start
New mails get a reply drafted in the background. When you hit Reply in Outlook or Apple Mail, the draft is
already there. Tab to take it.

### ⌥T Translate anything you select

<img src="docs/translate.png" width="460" alt="Translation card for a selected word">

Select a word or a paragraph in any app and press **⌥T**. A small card appears right at the selection: the best
translation for this context (not word for word), alternatives with a different nuance, synonyms, a one-line
meaning and an example. **Tab** replaces the selection in text fields (or copies), **⌥1 to ⌥3** takes an
alternative, a click copies any word, **esc** closes. It translates into your system language, and text that is
already in your language into English. You can pick another target language in Settings.

Click the languages at the top right of the card to translate from or into another one, just this once or always.

With Apple Intelligence or *Local only*, Apple's own translator does this offline: the translation, plus the whole sentence
for context when you select a single word (no alternatives or synonyms).

### ⌥R Improve anything you select

<img src="docs/rewrite.png" width="520" alt="Improved text with highlighted changes and alternatives">

Select a sentence, a paragraph or a whole mail and press **⌥R**. You get a better worded version with spelling
and grammar fixed, in the same language, tone and structure, with every changed word highlighted. **↑↓** to
choose between the improved version, *only corrected* (your wording, just the mistakes fixed), a shorter one
and one in another tone; **Return** or **Tab** replaces the selection, **esc** closes.

### Hold right ⌘ Dictate in any app
Hold the **right ⌘ key**, speak, let go: the text appears where your cursor is. Needs **macOS 26** or later.

- **No limits and no audio in the cloud.** Apple's speech recognition turns speech into text on your Mac.
- **Cleaned up.** Fillers and stutters go, punctuation comes in. Your AI model does the finer work, such as
  "at three, no, at four". Without a model you still get text without fillers.
- **Two languages at once**, for example German and English, without switching.
- **Your words.** Add names and terms to a list in Settings → Voice & meetings, or shortcuts such as
  "my address = Example Street 1".
- **Hands-free:** press the key twice, and once more to finish. **esc** cancels.
- **Say how it should look:** "Komma", "Punkt", "Fragezeichen", "neuer Absatz", "Stichpunkt …" or "erstens …, zweitens …"
  become punctuation and lists. "Das ist ein guter Punkt" stays a sentence.
- **English words in German text** ("Follow-up", "Use Case") are part of the vocabulary.
- **The small bar** can be dragged anywhere and stays there.
- **Edit by voice:** select text, hold **⇧** and the key, and say what should change ("make this shorter").

Pick the key in the menu bar panel, right on the **Dictate** tile (right ⌘, right ⌥, fn, left ⌃ …), or record your own shortcut
to start and stop. If you use right ⌘ for shortcuts, they keep working: pressing any other
key cancels the dictation.

### Links you were about to search for
Type "Here is the link to the summer party:" in a chat or mail and AttachBar looks up the link in your own mails
and chats and offers it. **Tab** inserts it. The card shows where it comes from, for example "From 12 mails". This
search runs on your Mac.

When you ask someone for a link, a file or a date, AttachBar first checks whether the answer is already on your Mac.

### ⌥⌘K Meetings
Your next meetings in one window. For each one, AttachBar can prepare a short brief from your calendar, mails and
chats: what it is about, the last status, open points and questions to ask, with the source next to it.

- **Add appointments** right in the window, to the calendar you choose (iCloud, Outlook, Google, any calendar on
  your Mac).
- **Appointments you agreed on** in a chat or mail are spotted, and you get a macOS notification with *Add to
  calendar*. Nothing is added without your OK.

### ⌃⌥N Meeting notes with live hints
When a call starts, AttachBar asks if it should take notes. It writes down your microphone and the sound of the call,
separately, so the notes know what you said and what the others said. Needs **macOS 26** or later.

- **During the meeting** a small card shows what is still open from your preparation and your own notes, and ticks off
  what was covered. With Gemini or Claude it also gives hints with their source, for example the number from your last
  offer when somebody asks for it.
- **Afterwards** you get a summary with decisions, open questions and tasks. One click puts a task into Reminders.
- **All notes** are in the *Notes* tab of the Meetings window (**⌥⌘K**), with search and *Save as file*. While notes are
  running, you see the transcript there live.
- **The next time** you meet the same people, those notes are part of the preparation.

**Ask everyone first.** AttachBar never starts by itself. In many countries, including Germany (§ 201 StGB), recording
a conversation without consent can be a crime.

### WhatsApp assistant in your own chat (optional)
Write "attachbar" to yourself in WhatsApp and connect it in the Meetings window. From then on you can write to your
own chat from your phone: "put lunch with Jonas on Thursday at 12 in my calendar", "buy milk" (goes on a to-do
list), or a question about your meetings, mails and chats. "rückgängig" removes the last event it added.

Good to know:

- Its fixed messages and commands are in **German** for now.
- Your Mac has to be awake with WhatsApp open, because the assistant runs there and not on a server.
- It only writes to your own chat. Before each message it checks the title of the open chat, and it pauses if a
  message does not arrive there.

### ⌥ Space quick picker
Your newest files, screenshots and downloads, one keystroke away in any app. Search for everything else.
Enter inserts the file: into an Open dialog or by pasting.
To send several files at once, mark them with **⇧↑/⇧↓**, **⌘-click** or **⇧-click**. Marks stay while you
search for the next file, so you can collect files from different places; **Enter** inserts them all.

### Your own shortcuts
Every tool shortcut can be changed or removed in Settings → Shortcuts.

### Memory
A local, encrypted (AES-256) long-term memory of links, your own messages, accepted suggestions and facts from pages
you read. Each request sends only the few matching entries. Private windows and sign-in pages are skipped.

### Claude connector
Optional MCP server: your Claude app can list unanswered messages, read tone profiles and memory, and send
replies you approve. It is off until you turn it on: while it is on, other programs on your Mac could use the same
connection to read your chats.

## Build from source

Requirements: macOS 14 or newer (Apple silicon or Intel) and Xcode or the Command Line Tools
(`xcode-select --install`).

```bash
git clone https://github.com/h12302286/AttachBar.git
cd AttachBar
scripts/build-app.sh --install
```

This builds `build/AttachBar.app`, signs it and copies it to `/Applications`. Then open AttachBar from the
Applications folder and follow the permission prompts. Without `--install` the app stays in `build/`.

With the Command Line Tools only (no Xcode), the script builds against the newest installed SDK up to
macOS 26, because the SwiftUI macros of newer SDKs ship with Xcode only (`scripts/sdk.sh`, override with
`SDKROOT=…`).

### Keep permissions across rebuilds (recommended for development)

macOS ties permissions to the code signature. Ad-hoc builds get a new identity on every build, so you would
have to grant Accessibility again each time. Create a self-signed certificate once:

1. Keychain Access → *Certificate Assistant* → *Create a Certificate…*
2. Name `AttachBar Local Signing`, identity type *Self-Signed Root*, certificate type *Code Signing*
3. Check with `security find-identity -v -p codesigning`

`scripts/build-app.sh` uses it automatically when it exists.

## Permissions

| Permission | Why |
|---|---|
| Accessibility | Read the text field you are typing in and insert completions |
| Full Disk Access | Read the local WhatsApp, iMessage and Apple Mail databases (read only) |
| Calendar, Reminders, Contacts | Ground suggestions in your schedule and address book, add appointments you confirm |
| Notifications | Tell you about a new appointment found in a chat or mail |
| Microphone | Optional: dictation and meeting notes |
| System Audio Recording | Optional: the other people in a call, only while you take notes |
| Automation (Chrome, Safari) | Optional: titles and addresses of open tabs |

Every source can be switched off in Settings. If a permission seems stuck after a rebuild:

```bash
tccutil reset Accessibility local.attachbar.AttachBar
```

## More setup (optional)

1. **Language model.** Change it any time in Settings → Writing assistant → *Write with* (Apple Intelligence,
   Gemini, Vertex AI, Claude or local only).
2. **Outlook / Microsoft 365 (optional).** Register an app in Microsoft Entra (public client, redirect URI
   `http://localhost`, delegated permissions `User.Read`, `Mail.ReadWrite`, `Mail.Send`, `offline_access`) and paste its
   client ID in Settings under *Mail (Microsoft 365)*. Apple Mail needs no setup.
3. **Claude connector (optional).** Turn on *Claude connector* in Settings.

Try everything without your own data:

```bash
open -a AttachBar --args --demo --open-inbox
```

Demo mode shows invented conversations and never sends anything.

## Privacy

- Text you type stays in memory only while a suggestion is computed. No keystroke logging.
- With Apple Intelligence, the text is processed on your Mac. Translations use Apple's built-in translator, also on your Mac.
- With Gemini, Vertex AI or Claude, this is sent to the provider you chose, and only there: the sentences before the
  cursor, the visible text of the current window, the open chat or mail, and a few matching context lines (events,
  contacts, memory entries, snippets from related chats and mails).
- Some features work in the background: reply drafts for new messages, and spotting appointments. For these, the
  conversation in question goes to the same provider. Both can be switched off in Settings.
- Short-term memory lives in RAM, expires after 20 minutes and is cleared when the Mac locks.
- Long-term memory is stored only on this Mac, encrypted with AES-256, and forgotten after the period
  you choose. To-dos, meeting briefs and detected appointments are encrypted the same way.
- Speech becomes text on your Mac. Audio is never saved and never sent. Only the recognized text goes to the provider you
  chose: a dictation for cleanup, and during meeting notes the transcript with your points and matching snippets.
- Meeting notes and transcripts are encrypted like the memory. Transcripts are deleted after 90 days unless you change it.
- API keys, the Outlook sign-in and the encryption key are in one entry in your macOS Keychain.
- To read WhatsApp, Messages and Apple Mail, AttachBar makes a temporary copy of their databases that only your user
  account can open. The copies are deleted when AttachBar quits, and leftovers at the next start.
- The app runs with Apple's Hardened Runtime, so other programs cannot load code into it to use its permissions.
- Messages to other people are only sent when you press Send (with five seconds to undo). The optional WhatsApp
  assistant sends messages by itself, but only to your own chat, and only after you connected it.

## Project layout

| Path | Contents |
|---|---|
| `Sources/AttachBarCore` | Pure logic without UI or permissions: prompts, tone profiles, completion filters, calendar math, matching. Fully unit tested. |
| `Sources/AttachBar` | The menu bar app: AppKit and SwiftUI, Accessibility, data sources, language model clients |
| `Tests/AttachBarCoreTests` | Unit tests (`scripts/test.sh` or `swift test`) |
| `Tests/eval` | Evaluation sets for completions and replies, with invented data |

## Measuring quality

Completions and replies are measured against evaluation sets, not by feel. The sets use invented people
and companies.

```bash
DIAGNOSTICS=1 scripts/build-app.sh      # releases refuse these options
build/AttachBar.app/Contents/MacOS/AttachBar --eval "$PWD/Tests/eval/completions.json"
build/AttachBar.app/Contents/MacOS/AttachBar --reply-eval "$PWD/Tests/eval/replies.json"
build/AttachBar.app/Contents/MacOS/AttachBar --reply-eval "$PWD/Tests/eval/replies_chat.json"
build/AttachBar.app/Contents/MacOS/AttachBar --voice-eval "$PWD/Tests/eval/dictation.json"
```

They call the configured language model and cost a little API credit. Add `--apple` to use Apple Intelligence. `Tests/eval/LOG.md` records what
changed and how the scores moved. Change the prompt or the filters, run the dev set, then confirm on the
holdout set (`*_holdout.json`) before you keep a change.

A bare binary (`swift run`) and diagnostic builds with their own bundle ID never touch the Keychain or the data of the
installed app: secrets stay in memory, files go to a separate folder. `--idle-check` measures what hidden cards cost.

## Releasing

Releases are built by GitHub Actions. Push a version tag and the
[Release workflow](.github/workflows/release.yml) runs the tests, builds a universal app (Apple silicon and
Intel), and publishes `AttachBar-<version>.dmg` and `.zip`:

```bash
git tag v1.0.0 && git push origin v1.0.0
```

To build the same packages locally: `VERSION=1.0.0 scripts/package.sh`.

## Contributing

Issues and pull requests are welcome. Please:

- keep logic in `AttachBarCore` with a unit test where possible,
- never put real personal data in tests or eval sets,
- run `scripts/test.sh` before opening a pull request.

## License

[MIT](LICENSE)
