import Foundation

/// In welchen Feldern Vervollständigungen stören: Titel, Betreff, Ort, Namen, Suche, Adressen.
/// Dort tippt man Stichworte, keine Sätze.
public enum CompletionField {
    static let shortRoles: Set<String> = ["AXTextField", "AXSearchField", "AXComboBox"]
    static let labelWords = ["title", "titel", "subject", "betreff", "location", "ort", "standort", "place", "name",
                             "search", "suche", "suchen", "find", "to", "an", "cc", "bcc", "url", "address", "adresse",
                             "e-mail", "email", "phone", "telefon", "date", "datum", "time", "uhrzeit", "tag", "tags",
                             "label", "folder", "ordner", "filename", "dateiname"]

    public static func skip(role: String, label: String, isChat: Bool) -> Bool {
        if isChat { return false }
        if shortRoles.contains(role) { return true }
        let words = label.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init)
        return words.contains { labelWords.contains($0) }
    }
}
