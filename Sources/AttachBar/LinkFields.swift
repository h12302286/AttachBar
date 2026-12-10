import AppKit
import ApplicationServices
import AttachBarCore

/// Eigene Links aus den Mail-Signaturen (LinkedIn, Website …), je Konto. Gespeichert, damit sie auch ohne
/// geöffnete Nachrichten-Zentrale bekannt sind.
enum OwnLinks {
    static let key = "ownLinks"

    @MainActor static func save(from signatures: [String: String]) {
        let list = signatures.flatMap { LinkSuggest.links(inHTML: $0.value, account: $0.key) }
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static var all: [LinkSuggest.Candidate] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([LinkSuggest.Candidate].self, from: data) else { return [] }
        return list
    }

    /// Für das Modell beim Tippen: nur wenn der Satz nach so einem Link klingt ("mein LinkedIn", "Profil", "Website").
    static func promptText(for text: String) -> String {
        let list = all
        guard !list.isEmpty else { return "" }
        // Auslöser: allgemeine Wörter für eigene Seiten, dazu Wörter aus den eigenen Links selbst (Linktext, Domain),
        // so passt es zu jedem Nutzer ("mein GitHub", "unsere Website", Firmenname aus der Signatur)
        let t = " " + text.lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        var triggers: Set<String> = ["profil", "profile", "website", "webseite", "homepage", "link", "termin buchen", "portfolio"]
        for c in list {
            triggers.formUnion(LinkSuggest.words(c.title).filter { $0.count >= 4 })
            if let label = LinkSuggest.host(LinkSuggest.bare(c.url)).split(separator: ".").dropLast().last, label.count >= 4 {
                triggers.insert(String(label))
            }
        }
        guard triggers.contains(where: { t.contains($0) }) else { return "" }
        return "Eigene Links der Person (aus ihren Mail-Signaturen, je Konto):\n"
            + list.map { "- \($0.title.isEmpty ? "Link" : $0.title) (\($0.account)): \($0.url)" }.joined(separator: "\n")
    }
}

/// Links, die die Person selbst gesetzt hat: aus gesendeten Mails (bei jedem Laden neu) und aus Link-Fenstern
/// (gesammelt). Diese gehen im Link-Feld vor allem anderen.
enum UsedLinks {
    static let sentKey = "sentLinks", dialogKey = "dialogLinks"

    static func load(_ key: String) -> [LinkSuggest.Candidate] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([LinkSuggest.Candidate].self, from: data) else { return [] }
        return list
    }
    static func store(_ list: [LinkSuggest.Candidate], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func replaceSent(_ list: [LinkSuggest.Candidate]) {
        guard !list.isEmpty else { return }
        store(Array(LinkSuggest.merge(list).prefix(1500)), sentKey)
    }

    /// Im Link-Fenster bestätigt: Anzeigetext und Adresse merken.
    static func recordDialog(display: String, url: String, account: String?) {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard u.count >= 4, u.contains("."), !u.contains(" "), !u.lowercased().hasPrefix("mailto:") else { return }
        if !u.lowercased().hasPrefix("http") { u = "https://" + u }
        let c = LinkSuggest.Candidate(url: u, title: display, account: account ?? "", uses: 1, last: Date())
        store(Array(LinkSuggest.merge(load(dialogKey) + [c]).suffix(500)), dialogKey)
    }

    static var all: [LinkSuggest.Candidate] { LinkSuggest.merge(load(dialogKey) + load(sentKey)) }
}

/// Liest ein Link-Feld: ist es eines, was steht im Feld "Anzeigen als", und von welchem Konto geht die Mail?
enum LinkFieldReader {
    struct Info { let display: String; let account: String? }

    @MainActor static func read(_ ctx: AnyFieldContext, accounts: [String]) -> Info? {
        let app = AXUIElementCreateApplication(ctx.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focused = app.element(kAXFocusedUIElementAttribute) ?? FocusMonitor.systemFocused(pid: ctx.pid) else { return nil }
        var label = ctx.fieldLabel
        let container = focused.element(kAXParentAttribute)
        let siblings: [AXUIElement] = container?.attribute(kAXChildrenAttribute) ?? []
        if !LinkSuggest.isLinkField(label: label) {
            // Beschriftung als Text vor dem Feld im selben Container ("Web address (URL):")
            var lastText = ""
            for el in siblings {
                if CFEqual(el, focused) { label = lastText; break }
                if el.role == kAXStaticTextRole, let v: String = el.attribute(kAXValueAttribute) { lastText = v }
            }
        }
        guard LinkSuggest.isLinkField(label: label) else { return nil }

        // Angezeigter Text: das andere Textfeld im Dialog (auch eine Ebene höher)
        var display = ""
        let scopes = [container, container?.element(kAXParentAttribute)].compactMap { $0 }
        outer: for scope in scopes {
            for el in collect(scope, depth: 3) where !CFEqual(el, focused) {
                guard el.role == kAXTextFieldRole || el.role == kAXTextAreaRole, let v: String = el.attribute(kAXValueAttribute) else { continue }
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, t.count < 120 { display = t; break outer }
            }
        }
        // Konto: eigene Adresse irgendwo im Fenster (Absender-Feld der Mail)
        var account: String?
        if let window = app.element(kAXFocusedWindowAttribute) ?? focused.element(kAXWindowAttribute) {
            let text = texts(window, limit: 1500).lowercased()
            account = accounts.first { text.contains($0.lowercased()) }
                ?? accounts.first { a in a.split(separator: "@").last.map { text.contains("@" + $0) } ?? false }
        }
        return Info(display: display, account: account)
    }

    static func collect(_ root: AXUIElement, depth: Int) -> [AXUIElement] {
        guard depth > 0, let kids: [AXUIElement] = root.attribute(kAXChildrenAttribute) else { return [] }
        return kids.flatMap { [$0] + collect($0, depth: depth - 1) }
    }

    /// Sichtbare Texte eines Fensters (Titel, Werte, Beschreibungen), mit Obergrenze.
    static func texts(_ root: AXUIElement, limit: Int) -> String {
        var out: [String] = []
        var stack = [root], seen = 0
        while let el = stack.popLast(), seen < limit {
            seen += 1
            for a in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let s: String = el.attribute(a), !s.isEmpty, s.count < 300 { out.append(s) }
            }
            if let kids: [AXUIElement] = el.attribute(kAXChildrenAttribute) { stack.append(contentsOf: kids) }
        }
        return out.joined(separator: " ")
    }
}
