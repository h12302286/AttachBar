import AppKit
import ApplicationServices

/// Liest den sichtbaren Text im aktuellen Fenster über die Bedienungshilfen: den Chatverlauf in WhatsApp,
/// die offene Mail, die Webseite im Browser. Damit weiß die Vervollständigung, worauf man gerade antwortet.
///
/// Nur lesen, nichts speichern. Harte Grenzen: Zeitbudget, Anzahl Elemente, Zeichen. Passwortfelder werden
/// übersprungen; ausgeschlossene Apps erreicht der Aufruf gar nicht (siehe FocusMonitor.readAny).
enum ScreenContext {
    private static let textRoles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXCell"]
    private static let inputRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]

    /// Zeilenumbrüche weg, unsichtbare Richtungszeichen (WhatsApp setzt U+200E vor jedes Label) entfernen.
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
            .filter { !["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}"].contains($0) }
            .trimmingCharacters(in: .whitespaces)
    }

    /// `markOwn`: In Chats stehen eigene Nachrichten rechts. Blasen in der rechten Hälfte der Chatspalte
    /// bekommen "Ich: " vorangestellt, damit klar ist, wer zuletzt geschrieben hat (Antwort-Vorschläge).
    static func read(pid: pid_t, budget: TimeInterval = 0.15, limit: Int = 2500, markOwn: Bool = false) -> String {
        let start = Date()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        // Im Hintergrund melden manche Apps kein fokussiertes Fenster: dann Haupt- oder erstes Fenster
        let windows: [AXUIElement] = app.attribute(kAXWindowsAttribute) ?? []
        guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) ?? windows.first
        else { return "" }
        // Nur ein echtes Eingabefeld zählt als "eigenes Feld". WhatsApp meldet ohne Fokus im Eingabefeld die ganze
        // Chatfläche als fokussiert; die zu überspringen hieße, den ganzen Chat zu übersehen.
        let field = app.element(kAXFocusedUIElementAttribute).flatMap { el -> AXUIElement? in
            Self.inputRoles.contains(el.role ?? "") ? el : nil
        }
        let fieldFrame = field?.axFrame
        let windowFrame = window.axFrame

        var found: [(text: String, frame: CGRect)] = []
        var queue: [AXUIElement] = [window]
        var visited = 0
        while !queue.isEmpty, visited < 2500, Date().timeIntervalSince(start) < budget {
            let el = queue.removeFirst()
            visited += 1
            if let f = field, CFEqual(el, f) { continue }               // das eigene Eingabefeld nicht
            let role = el.role ?? ""
            if role == "AXSecureTextField" { continue }
            let frame = el.axFrame
            // Nur was im Fenster sichtbar ist (lange Chats/Seiten haben viel Unsichtbares)
            if let frame, let wf = windowFrame, !frame.intersects(wf) { continue }
            // Lange Beschriftungen von Buttons/Links sind Inhalt (WhatsApp: "Message from Clara, …, 14:45"),
            // kurze sind Bedienelemente ("Emoji picker").
            let isContentControl = role == "AXButton" || role == "AXLink"
            if textRoles.contains(role) || isContentControl, let frame {
                let v: String? = el.attribute(kAXValueAttribute)
                let d: String? = el.attribute(kAXDescriptionAttribute)
                let t: String? = el.attribute(kAXTitleAttribute)
                let raw = isContentControl ? [d, v, t].compactMap { $0 }.max(by: { $0.count < $1.count })
                                           : (v?.isEmpty == false ? v : nil) ?? d ?? t
                if let raw {
                    let t = clean(raw)
                    if t.count >= (isContentControl ? 25 : 2) { found.append((String(t.prefix(400)), frame)) }
                }
                if role == "AXStaticText" || role == "AXHeading" || isContentControl { continue }
            }
            let children: [AXUIElement] = el.attribute(kAXChildrenAttribute) ?? []
            queue.append(contentsOf: children.prefix(300))
        }
        // Für Antworten zählt nur die Spalte mit dem Eingabefeld: Die Chatliste daneben zeigt fremde letzte
        // Nachrichten ("…, Received from Jan"), die sonst wie die neueste Nachricht im offenen Chat aussehen.
        if markOwn, let ff = fieldFrame, ff.width > 100 {
            let column = found.filter { $0.frame.maxX > ff.minX + 20 && $0.frame.minX < ff.maxX - 20 }
            if !column.isEmpty { found = column }
        }
        // Doppelte erst nach der Spaltenwahl entfernen: Die Chatliste zeigt die neueste Nachricht wortgleich wie die
        // Blase im Chat. Würde zuerst entdoppelt, bliebe nur die Zeile der Chatliste, und die fällt oben weg.
        var seen = Set<String>()
        found = found.filter { seen.insert($0.text).inserted }
        guard !found.isEmpty else { return "" }

        // Am nächsten am Eingabefeld zuerst auswählen (im Chat sind das die neuesten Nachrichten),
        // dann in Lesereihenfolge (oben nach unten) ausgeben.
        func distance(_ r: CGRect) -> CGFloat {
            guard let ff = fieldFrame else { return r.minY }
            // Andere Spalte (z. B. die Chatliste links neben dem offenen Chat) kommt erst danach
            let sameColumn = r.maxX > ff.minX + 20 && r.minX < ff.maxX - 20
            let vertical = r.maxY <= ff.minY ? ff.minY - r.maxY : abs(r.minY - ff.maxY) + 2000   // darüber bevorzugt
            return vertical + (sameColumn ? 0 : 5000)
        }
        var picked: [(String, CGRect)] = []
        var total = 0
        for item in found.sorted(by: { distance($0.frame) < distance($1.frame) }) {
            if total + item.text.count > limit { break }
            picked.append(item)
            total += item.text.count + 1
        }
        func mark(_ text: String, _ r: CGRect) -> String {
            guard markOwn, let ff = fieldFrame, ff.width > 100, r.width < ff.width * 0.85,
                  r.maxX > ff.minX, r.minX < ff.maxX else { return text }
            let rel = (r.midX - ff.minX) / ff.width
            return rel > 0.58 ? "Ich: " + text : text
        }
        return picked.sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }.map { mark($0.0, $0.1) }.joined(separator: "\n")
    }
}
