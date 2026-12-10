import Foundation

/// Woher Kandidaten kommen.
public enum SourceKind: String, Codable, CaseIterable, Sendable {
    case screenshots   // macOS-Screenshot-Ordner (nur echte Bildschirmfotos)
    case downloads     // ~/Downloads
    case pinned        // in den Einstellungen angepinnter Ordner
    case spotlight     // ganzer Benutzerordner über Spotlight

    public var displayName: String {
        switch self {
        case .screenshots: return "Screenshots"
        case .downloads: return "Downloads"
        case .pinned: return "Pinned"
        case .spotlight: return "Mac"
        }
    }
}

/// Inhalt der editierbaren rules.json.
public struct RulesConfig: Codable, Equatable, Sendable {
    public static let currentVersion = 4

    public struct Category: Codable, Equatable, Identifiable, Sendable {
        /// Stabile ID, z. B. "screenshots".
        public var id: String
        /// Anzeigename im Panel.
        public var title: String
        /// Schlüsselwörter. Ein Wort passt, wenn es aus Keyword + erlaubter Endung besteht
        /// ("bild" passt auf "bilder", nicht auf "bildung"). Beim gerade getippten Wort reicht
        /// schon ein Anfang ab `minPrefixLength` Zeichen ("scre" -> "screenshot").
        public var keywords: [String]
        /// Ordner, die durchsucht werden.
        public var sources: [SourceKind]
        /// Erlaubte Dateitypen als UTType-Identifier (z. B. "public.image", "com.adobe.pdf").
        public var fileTypes: [String]
        /// Optionaler Inhaltsfilter für Bilder: "sticker" = freigestelltes Bild mit transparentem Hintergrund.
        public var requires: String?

        public init(id: String, title: String, keywords: [String], sources: [SourceKind],
                    fileTypes: [String], requires: String? = nil) {
            self.id = id; self.title = title; self.keywords = keywords
            self.sources = sources; self.fileTypes = fileTypes; self.requires = requires
        }
    }

    public struct Spotlight: Codable, Equatable, Sendable {
        /// Spotlight über den ganzen Benutzerordner nutzen.
        public var enabled: Bool
        /// Nur Dateien, die in den letzten N Tagen geändert wurden.
        public var days: Int
        /// Pfade, die diese Teile enthalten, werden ignoriert.
        public var excludePathContains: [String]
    }

    public var version: Int
    /// Erlaubte Wortendungen hinter einem Keyword (Plural, Beugung). "" = exakt.
    public var suffixes: [String]
    /// Ab so vielen Zeichen erkennt das gerade getippte Wort ein Keyword ("scr" -> Screenshots).
    public var minPrefixLength: Int
    /// Den neuesten Screenshot immer mit vorschlagen, wenn die Kategorie Bilder erlaubt.
    public var alwaysIncludeLatestScreenshot: Bool
    public var spotlight: Spotlight
    /// Deutsche Wörter -> Begriffe, die in Bildlabels (englisch), Bildtext oder Dateinamen vorkommen.
    public var synonyms: [String: [String]]
    public var categories: [Category]
    /// Wird beim manuellen Öffnen (Option+Leertaste) ohne erkannte Absicht verwendet.
    public var fallback: Category

    public func category(id: String) -> Category? {
        if fallback.id == id { return fallback }
        return categories.first { $0.id == id }
    }

    public init(from decoder: Decoder) throws {
        // Neue Felder sind optional, damit ältere rules.json-Dateien weiter laden.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RulesConfig.defaultsIfAvailable
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        suffixes = try c.decodeIfPresent([String].self, forKey: .suffixes) ?? d?.suffixes ?? [""]
        minPrefixLength = try c.decodeIfPresent(Int.self, forKey: .minPrefixLength) ?? 3
        alwaysIncludeLatestScreenshot = try c.decodeIfPresent(Bool.self, forKey: .alwaysIncludeLatestScreenshot) ?? true
        spotlight = try c.decodeIfPresent(Spotlight.self, forKey: .spotlight)
            ?? d?.spotlight ?? Spotlight(enabled: true, days: 30, excludePathContains: ["/Library/"])
        // Neue Standard-Synonyme kommen auch zu älteren rules.json dazu; eigene Einträge gewinnen.
        synonyms = (try c.decodeIfPresent([String: [String]].self, forKey: .synonyms) ?? [:])
            .merging(d?.synonyms ?? [:]) { own, _ in own }
        categories = try c.decode([Category].self, forKey: .categories)
        fallback = try c.decode(Category.self, forKey: .fallback)
    }

    public static func decode(_ data: Data) throws -> RulesConfig {
        try JSONDecoder().decode(RulesConfig.self, from: data)
    }

    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public static let defaultJSON = """
    {
      "version": 4,
      "suffixes": ["", "s", "e", "n", "en", "er", "ern", "es"],
      "minPrefixLength": 3,
      "alwaysIncludeLatestScreenshot": true,
      "spotlight": {
        "enabled": true,
        "days": 30,
        "excludePathContains": ["/Library/", "/.Trash/", "/node_modules/", ".app/", "/.git/", "/DerivedData/", "/.build/", ".photoslibrary/", "/Caches/"]
      },
      "synonyms": {
        "sticker": ["sticker", "aufkleber"],
        "hund": ["dog", "puppy"], "katze": ["cat", "kitten"], "auto": ["car", "vehicle"],
        "essen": ["food", "meal", "dish"], "baum": ["tree"], "blume": ["flower"], "haus": ["house", "building"],
        "strand": ["beach"], "meer": ["sea", "ocean"], "berg": ["mountain"], "himmel": ["sky"],
        "person": ["person", "people", "portrait"], "mensch": ["person", "people"], "gesicht": ["face", "portrait"],
        "kind": ["child", "baby"], "baby": ["baby", "child"], "tier": ["animal"], "vogel": ["bird"],
        "pferd": ["horse"], "fahrrad": ["bicycle", "bike"], "zug": ["train"], "flugzeug": ["airplane", "aircraft"],
        "schiff": ["ship", "boat"], "boot": ["boat"], "stadt": ["city", "cityscape"], "straße": ["street", "road"],
        "kuchen": ["cake", "dessert"], "pizza": ["pizza"], "kaffee": ["coffee"], "getränk": ["drink", "beverage"],
        "schnee": ["snow"], "sonnenuntergang": ["sunset"], "nacht": ["night"], "garten": ["garden"],
        "zimmer": ["room", "interior"], "büro": ["office"], "computer": ["computer", "laptop", "screen"],
        "handy": ["phone", "smartphone"], "telefon": ["phone"], "dokument": ["document", "paper", "text"],
        "rechnung": ["invoice", "receipt", "rechnung"], "quittung": ["receipt"], "diagramm": ["chart", "diagram", "graph"],
        "tabelle": ["table", "spreadsheet"], "karte": ["map", "card"], "plakat": ["poster"], "schild": ["sign"],
        "kleidung": ["clothing", "apparel"], "schuh": ["shoe", "footwear"], "zeichnung": ["drawing", "illustration", "sketch"],
        "illustration": ["illustration", "drawing"], "symbol": ["icon", "symbol"], "icon": ["icon"],
        "pflanze": ["plant", "foliage", "houseplant"], "menschenmenge": ["crowd", "people"], "publikum": ["crowd", "audience"],
        "konzert": ["concert", "crowd", "stage"], "drohne": ["drone", "aerial", "dji"], "luftbild": ["aerial", "drone"],
        "gebaude": ["building", "structure", "architecture"], "architektur": ["architecture", "structure", "building"],
        "kuppel": ["dome"], "kirche": ["church"], "wolke": ["cloud", "cloudy"], "wald": ["forest", "tree"],
        "fluss": ["river"], "brucke": ["bridge"], "mobel": ["furniture"], "tisch": ["table"],
        "stuhl": ["chair"], "fenster": ["window"], "zaun": ["fence"], "buhne": ["stage"], "selfie": ["selfie", "portrait", "face"],
        "blau": ["blue"], "rot": ["red"], "grun": ["green"], "gelb": ["yellow"], "schwarz": ["black"],
        "weiss": ["white"], "gruppe": ["group", "people"], "leute": ["people", "crowd"], "folie": ["slide", "presentation"],
        "graph": ["chart", "graph"]
      },
      "categories": [
        {
          "id": "screenshots",
          "title": "Screenshots",
          "keywords": ["screenshot", "screen", "bildschirmfoto", "bildschirmaufnahme", "bildschirm"],
          "sources": ["screenshots"],
          "fileTypes": ["public.image"]
        },
        {
          "id": "stickers",
          "title": "Stickers",
          "keywords": ["sticker", "aufkleber"],
          "sources": ["screenshots", "downloads", "pinned", "spotlight"],
          "fileTypes": ["public.image"],
          "requires": "sticker"
        },
        {
          "id": "images",
          "title": "Images",
          "keywords": ["bild", "foto", "logo", "image", "photo", "grafik", "pic", "picture"],
          "sources": ["screenshots", "downloads", "pinned", "spotlight"],
          "fileTypes": ["public.image"]
        },
        {
          "id": "documents",
          "title": "Documents",
          "keywords": ["pdf", "dokument", "document", "rechnung", "vertrag", "präsentation", "tabelle"],
          "sources": ["downloads", "pinned", "spotlight"],
          "fileTypes": ["com.adobe.pdf", "public.composite-content", "public.plain-text", "public.spreadsheet", "public.presentation"]
        }
      ],
      "fallback": {
        "id": "recent",
        "title": "Recent Files",
        "keywords": [],
        "sources": ["screenshots", "downloads", "pinned", "spotlight"],
        "fileTypes": ["public.content"]
      }
    }
    """

    nonisolated(unsafe) private static var defaultsIfAvailable: RulesConfig?

    public static let defaults: RulesConfig = {
        // Fest eingebaut, damit die App auch ohne Ressourcen-Bundle startet.
        let cfg = try! JSONDecoder().decode(RulesConfig.self, from: Data(defaultJSON.utf8))
        defaultsIfAvailable = cfg
        return cfg
    }()
}
