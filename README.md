# AttachBar

**A writing assistant for your Mac that knows what you know.** It completes your sentences in any app,
prepares replies to your messages in your own tone, finds the link you are about to look for, and gets you ready
for your meetings.
It lives in the menu bar, works in every app, and keeps your data on your Mac.

[![CI](https://github.com/h12302286/AttachBar/actions/workflows/ci.yml/badge.svg)](https://github.com/h12302286/AttachBar/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/h12302286/AttachBar)](https://github.com/h12302286/AttachBar/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)

<p align="center">
  <img src="docs/reply.png" width="49%" alt="Three replies in your tone, right above the WhatsApp input field">
  <img src="docs/rewrite.png" width="49%" alt="Improve any selected text with ⌥R">
</p>

**Highlights**

- **Writes like you.** It learns from your own sent messages how you write with each person: language,
  length, Du or Sie, greetings, emojis. Replies sound like you, not like a chatbot.
- **Works everywhere.** Any text field in any app: WhatsApp, Messages, Mail, Outlook, Slack, Notion, the browser.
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

1. **Permissions.** Accessibility (required), plus Full Disk Access for WhatsApp and Messages, Calendar and
   Contacts (optional). Each shows a live check mark once granted.
2. **Your AI.** Apple Intelligence (free, no key), Gemini, Claude or local only. A key is stored in your macOS
   Keychain. Get one at [aistudio.google.com/apikey](https://aistudio.google.com/apikey) (free tier) or
   [console.anthropic.com](https://console.anthropic.com/settings/keys).
3. **Learning your style.** AttachBar reads your own sent messages on your Mac and shows what it learned:
   your language, typical length, emojis, greetings, and with how many people you write in a different tone.
4. **Shortcuts.** A one-page cheat sheet, and the option to open AttachBar at login.

You can run the setup again any time from the menu bar icon → *Setup …*.

### The menu bar panel

<p align="center">
  <img src="docs/menu.png" width="40%" alt="Menu bar panel with status, pause and tool tiles">
  <img src="docs/settings.png" width="58%" alt="Settings with a sidebar of categories">
</p>

Click the paperclip in the menu bar: status and the active AI model at a glance, **Pause** for everything,
each tool as a tile you switch on or off with one click, and quick access to the Message Center and the
quick picker. **Settings** are sorted into pages (General, AI model, Writing, Shortcuts, Knowledge, Memory,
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

All conversations that are waiting for your reply, from WhatsApp, iMessage, Apple Mail and Outlook
(Microsoft 365), in one window. For each one AttachBar suggests three replies **in the tone you use with that
person on that channel**: greeting, sign-off, Du or Sie, length, emojis. Pick one, edit it, send it, with
five seconds to undo.

### Three replies right in WhatsApp and Messages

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

### ⌥R Improve anything you select

<img src="docs/rewrite.png" width="520" alt="Improved text with highlighted changes and alternatives">

Select a sentence, a paragraph or a whole mail and press **⌥R**. You get a better worded version with spelling
and grammar fixed, in the same language, tone and structure, with every changed word highlighted. **↑↓** to
choose between the improved version, *only corrected* (your wording, just the mistakes fixed), a shorter one
and one in another tone; **Return** or **Tab** replaces the selection, **esc** closes.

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
- **Appointments you agreed on** in a chat or mail are spotted and suggested. Nothing is added without your OK.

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
A local, encrypted long-term memory of links, your own messages, accepted suggestions and facts from pages
you read. Each request sends only the few matching entries. Private windows and sign-in pages are skipped.

### Claude connector
Optional MCP server: your Claude app can list unanswered messages, read tone profiles and memory, and send
replies you approve.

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
3. **Claude connector (optional).** Turn on *Claude connector* in Settings and restart AttachBar.

Try everything without your own data:

```bash
open -a AttachBar --args --demo --open-inbox
```

Demo mode shows invented conversations and never sends anything.

## Privacy

- Text you type stays in memory only while a suggestion is computed. No keystroke logging.
- With Apple Intelligence, the text is processed on your Mac.
- With Gemini, Vertex AI or Claude, this is sent to the provider you chose, and only there: the sentences before the
  cursor, the visible text of the current window, the open chat or mail, and a few matching context lines (events,
  contacts, memory entries, snippets from related chats and mails).
- Some features work in the background: reply drafts for new messages, and spotting appointments. For these, the
  conversation in question goes to the same provider. Both can be switched off in Settings.
- Short-term memory lives in RAM, expires after 20 minutes and is cleared when the Mac locks.
- Long-term memory is stored only on this Mac, encrypted with AES-256, and forgotten after the period
  you choose.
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
build/AttachBar.app/Contents/MacOS/AttachBar --eval "$PWD/Tests/eval/completions.json"
build/AttachBar.app/Contents/MacOS/AttachBar --reply-eval "$PWD/Tests/eval/replies.json"
build/AttachBar.app/Contents/MacOS/AttachBar --reply-eval "$PWD/Tests/eval/replies_chat.json"
```

They call the configured language model and cost a little API credit. `Tests/eval/LOG.md` records what
changed and how the scores moved. Change the prompt or the filters, run the dev set, then confirm on the
holdout set (`*_holdout.json`) before you keep a change.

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
