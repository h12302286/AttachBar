import Foundation

/// Text einer Mail-Datei (.emlx, .eml) lesbar machen: alle Text-Teile (text/plain, text/html) dekodiert
/// (base64, quoted-printable) und aneinandergehängt. Anhänge und Bilder werden übersprungen.
public enum MIMEParts {
    public static func decode(_ raw: String) -> String {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // Grenzen der Teile aus den Kopfzeilen (boundary="…")
        var boundaries = Set<String>()
        if let re = try? NSRegularExpression(pattern: "boundary=\"?([^\";\\s]+)", options: [.caseInsensitive]) {
            let ns = raw as NSString
            for m in re.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let b = ns.substring(with: m.range(at: 1))
                boundaries.insert("--" + b)
                boundaries.insert("--" + b + "--")
            }
        }
        var out: [String] = []
        var inHeaders = true
        var type = "text/plain", encoding = ""
        var body: [String] = []

        func flush() {
            defer { body.removeAll() }
            guard type.hasPrefix("text/"), !body.isEmpty else { return }
            switch encoding {
            case "base64":
                let joined = body.joined()
                if let d = Data(base64Encoded: joined, options: .ignoreUnknownCharacters) { out.append(String(decoding: d, as: UTF8.self)) }
            case "quoted-printable":
                out.append(quotedPrintable(body.joined(separator: "\n")))
            default:
                out.append(body.joined(separator: "\n"))
            }
        }

        for line in lines {
            if line.hasPrefix("--"), boundaries.contains(line.trimmingCharacters(in: .whitespaces)) {
                // Grenze zwischen Teilen: Kopfzeilen des nächsten Teils folgen
                flush()
                inHeaders = true
                type = "text/plain"; encoding = ""
                continue
            }
            if inHeaders {
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    inHeaders = false
                    continue
                }
                if line.first == " " || line.first == "\t" { continue }   // gefaltete Kopfzeile
                let lower = line.lowercased()
                if lower.hasPrefix("content-type:") {
                    type = String(lower.dropFirst(13)).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("content-transfer-encoding:") {
                    encoding = String(lower.dropFirst(26)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            // multipart-Hüllen haben keinen eigenen Text
            if type.hasPrefix("multipart/") { continue }
            body.append(line)
        }
        flush()
        return out.joined(separator: "\n")
    }

    /// quoted-printable: weiche Umbrüche ("=" am Zeilenende) weg, "=XX" als Bytes (UTF-8).
    public static func quotedPrintable(_ s: String) -> String {
        let src = Array(s.replacingOccurrences(of: "=\n", with: "").utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(src.count)
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        while i < src.count {
            if src[i] == 61, i + 2 < src.count, let h = hex(src[i + 1]), let l = hex(src[i + 2]) {
                bytes.append(h << 4 | l)
                i += 3
            } else {
                bytes.append(src[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
