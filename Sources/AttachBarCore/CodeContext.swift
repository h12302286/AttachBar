import Foundation

/// Where inline completion should stay quiet: terminals (Tab is shell completion there), code, and code editors
/// unless the line is plain prose (a README, a commit message, a chat panel).
public enum CodeContext {
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "org.tabby",
    ]
    static let editors: Set<String> = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed", "dev.zed.Zed-Preview",
        "com.sublimetext.4", "com.sublimetext.3", "com.panic.Nova", "com.barebones.bbedit", "com.google.android.studio",
        "com.coteditor.CotEditor", "org.vim.MacVim", "com.qvacua.VimR",
    ]
    static let terminalNames = ["Terminal", "iTerm", "Warp", "Ghostty", "kitty", "Alacritty", "Hyper", "WezTerm", "Tabby"]
    static let editorNames = ["Visual Studio Code", "Code", "Xcode", "Cursor", "Windsurf", "Zed", "Sublime Text", "Nova",
                              "BBEdit", "IntelliJ IDEA", "PyCharm", "WebStorm", "GoLand", "CLion", "RubyMine", "PhpStorm",
                              "Rider", "Android Studio", "CotEditor", "MacVim", "VimR"]

    public static func isTerminal(bundleID: String?, app: String?) -> Bool {
        if let b = bundleID, terminals.contains(b) { return true }
        return app.map { terminalNames.contains($0) } ?? false
    }

    public static func isEditor(bundleID: String?, app: String?) -> Bool {
        if let b = bundleID, editors.contains(b) || b.hasPrefix("com.jetbrains.") { return true }
        return app.map { editorNames.contains($0) } ?? false
    }

    /// true: no completion here.
    public static func shouldSkip(text: String, bundleID: String? = nil, app: String? = nil) -> Bool {
        if isTerminal(bundleID: bundleID, app: app) { return true }
        if looksLikeCode(text) { return true }
        if isEditor(bundleID: bundleID, app: app) { return !isProse(lastLine(text)) }
        return false
    }

    static func lastLine(_ text: String) -> String {
        String(text.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
    }

    private static func has(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    /// Keywords that start a line of code, followed by code punctuation (prose rarely looks like this).
    static let strong = [
        #"^\s*(def|func|function|fn|elif|#include|#import|package)\b"#,
        #"^\s*(let|const|var|val)\s+[A-Za-z_$][\w$]*\s*[:=]"#,
        #"^\s*(if|for|while|switch|catch|guard)\s*\(.*(\)|\{)\s*$"#,
        #"^\s*(public|private|protected|static|override|internal)\s+(func|var|let|class|struct|enum|static|void|int|String|def|async|final|fun|val|const|readonly|override)\b"#,
        #"^\s*import\s+([\w]+\.[\w.]+|['"][^'"]+['"]|\{[^}]*\}|\*\s+as\s+\w+)"#,
        #"^\s*from\s+[\w.]+\s+import\s+\w+"#,
        #"^\s*import\s+.+\s+from\s+['"]"#,
        #"^\s*(class|struct|enum|interface|impl)\s+\w+.*[{:(]\s*$"#,
        #"^\s*(return|print|console\.log|echo)\b.*[;()]\s*$"#,
        #"^\s*(SELECT|INSERT INTO|UPDATE|DELETE FROM|CREATE TABLE)\b"#,
        #"^\s*</?[a-zA-Z][\w-]*(\s+[\w-]+=["'{][^>]*)?/?>"#,
        #"^\s*(//|/\*|#!)"#,
    ]
    /// Weaker signals; two of them on the line mean code.
    static let weak = [
        #"[{};]\s*$"#,
        #"(=>|===|!==|==|!=|&&|\|\||\+\+|::|\+=|-=|\?\?)"#,
        #"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\("#,
        #"\b[A-Za-z_]\w*\([^)]*\)"#,
        #"\b[a-z]+_[a-z_]+\b"#,
        #"\b[a-z]+[A-Z][a-zA-Z]*\b"#,
        #"[\[\]{}<>]"#,
        #"^\s{4,}\S|^\t+\S"#,
        #"\s=\s"#,
    ]

    /// Does the line at the caret look like code?
    public static func looksLikeCode(_ text: String) -> Bool {
        let line = lastLine(text)
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if line.contains("://") && !has(line, #"[;{}]"#) { return false }   // a URL in a sentence
        if strong.contains(where: { has(line, $0) }) { return true }
        // Emoticons like ";)" or ":-)" are not code
        let cleaned = line.replacingOccurrences(of: #"[:;]-?[)(DPp]"#, with: "", options: .regularExpression)
        return weak.filter { has(cleaned, $0) }.count >= 2
    }

    /// Plain sentence: mostly letters and spaces, several words, no code signs.
    public static func isProse(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let words = t.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, !looksLikeCode(t), !has(t, #"^(//|#|\*|-->|<!--)"#) else { return false }
        let letters = t.filter { $0.isLetter || $0 == " " }.count
        return Double(letters) / Double(max(t.count, 1)) >= 0.8
    }
}
