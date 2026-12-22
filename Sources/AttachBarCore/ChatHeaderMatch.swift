import Foundation

/// Entscheidet, ob der offene WhatsApp-Chat der gewünschte ist. Verglichen wird nur der Chattitel (die Beschreibung
/// des Kopfzeilen-Knopfs), nie die Zeile darunter: dort stehen in Gruppen die Mitglieder, z. B. "Samira, Nadia, You".
public enum ChatHeaderMatch {
    /// So heißt der eigene Chat in der Datenbank.
    public static let selfNames: Set<String> = ["you", "du", "ich", "me", "myself"]

    public static func isSelfName(_ name: String) -> Bool { selfNames.contains(clean(name)) }

    /// Unsichtbare Richtungszeichen weg, klein, Leerraum zusammengefasst, "~" vor unbekannten Namen weg.
    public static func clean(_ s: String) -> String {
        let scalars = s.unicodeScalars.filter {
            !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        }
        var t = String(String.UnicodeScalarView(scalars)).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while t.hasPrefix("~") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return t
    }

    /// `title`: nur der Chattitel. `name`/`number`: der Chat, in den geschrieben werden soll.
    public static func matches(title: String, name: String, number: String) -> Bool {
        let t = clean(title)
        guard !t.isEmpty else { return false }
        let digits = number.filter(\.isNumber)
        // Titel ist eine Telefonnummer (Kontakt nicht gespeichert)
        if !t.contains(where: \.isLetter) {
            let td = t.filter(\.isNumber)
            return digits.count >= 7 && td.count >= 7 && td.suffix(9) == digits.suffix(9)
        }
        let n = clean(name)
        if selfNames.contains(n) {
            // Eigener Chat: "My notes (You)", "Alex Berger (Du)". Nie eine Liste mit Kommas.
            guard !t.contains(",") else { return false }
            return t.range(of: #"^[^(),]{1,60} \((you|du|ich|me)\)$"#, options: .regularExpression) != nil
                || ["message yourself", "nachricht an dich selbst"].contains(t)
        }
        return n.count >= 2 && t == n
    }
}
