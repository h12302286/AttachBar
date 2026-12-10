import Testing
@testable import AttachBarCore

struct CodeContextTests {
    @Test func codeLinesAreSkipped() {
        for line in ["for (let i = 0; i < items.length; i++) {", "const total = items.reduce((a, b) => a + b, 0)",
                     "def parse_config(path):", "import React from 'react'", "from pathlib import Path",
                     "  return user.name;", "if (count > 0) {", "SELECT name FROM users WHERE", "<div className=\"card\">",
                     "// TODO: fix the", "let result = try await client.fetch(", "user_id = request.args.get("] {
            #expect(CodeContext.looksLikeCode(line), "\(line)")
        }
    }

    @Test func proseAndChatAreNot() {
        for line in ["Hallo Max, wie geht es dir", "Ich komme aus Berlin -> München dauert 6h", "from Berlin with love",
                     "for (almost) everyone this works", "ok cool ;) bis morgen", "* Wer viele Emojis nutzt, bekommt",
                     "Treffen (morgen) um 10", "Mein neues iPhone ist", "Schau mal auf https://example.com/a?b=1 da",
                     "private Termine trage ich nicht ein", "Import the data and send me the"] {
            #expect(!CodeContext.looksLikeCode(line), "\(line)")
        }
    }

    @Test func appsDecide() {
        #expect(CodeContext.shouldSkip(text: "git commit -m \"fix the", bundleID: "com.apple.Terminal"))
        #expect(CodeContext.shouldSkip(text: "ls -la", app: "iTerm"))
        // Editors: prose is fine (README, commit message), anything else is not
        #expect(!CodeContext.shouldSkip(text: "This project helps you find the", bundleID: "com.microsoft.VSCode"))
        #expect(CodeContext.shouldSkip(text: "    items.map", bundleID: "com.jetbrains.intellij"))
        #expect(CodeContext.shouldSkip(text: "for (let i = 0; i < items.length; i++) {", app: "Visual Studio Code"))
        #expect(!CodeContext.shouldSkip(text: "Hallo Max, wie geht es dir", bundleID: "net.whatsapp.WhatsApp"))
    }
}
