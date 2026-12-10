import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// Chrome Native Messaging: jede Nachricht = 4 Byte Länge (little endian) + UTF-8-JSON.
public enum NativeMessaging {
    public static let hostName = "local.attachbar"
    /// Chrome begrenzt Nachrichten vom Host auf 1 MB; Dateien gehen daher in Stücken.
    public static let chunkSize = 512 * 1024
    public static let maxFileSize = 50 * 1024 * 1024

    public static func frame(_ payload: Data) -> Data {
        var len = UInt32(payload.count).littleEndian
        var out = Data(bytes: &len, count: 4)
        out.append(payload)
        return out
    }

    /// Liest eine Nachricht aus einem Puffer. Gibt nil zurück, wenn sie noch unvollständig ist.
    public static func unframe(_ buffer: Data) -> (message: Data, consumed: Int)? {
        guard buffer.count >= 4 else { return nil }
        let len = buffer.prefix(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard buffer.count >= 4 + len else { return nil }
        let start = buffer.startIndex + 4
        return (Data(buffer[start..<start + len]), 4 + len)
    }

    public static func read(from handle: FileHandle) -> Data? {
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return nil }
        let len = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard len > 0, len < 8 * 1024 * 1024 else { return nil }
        var body = Data()
        while body.count < len {
            guard let part = try? handle.read(upToCount: len - body.count), !part.isEmpty else { return nil }
            body.append(part)
        }
        return body
    }

    public static func write(_ payload: Data, to handle: FileHandle) {
        handle.write(frame(payload))
    }
}

/// Signiert Pfade, damit der Host nur Dateien herausgibt, die er selbst vorgeschlagen hat.
public struct FileToken: Sendable {
    let key: SymmetricKey

    public init(secret: Data) { key = SymmetricKey(data: secret) }

    public func sign(_ path: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(path.utf8), using: key)
        return Data(mac).base64EncodedString()
    }

    public func verify(_ path: String, token: String) -> Bool {
        guard let mac = Data(base64Encoded: token) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(path.utf8), using: key)
    }

    /// Liest oder erzeugt das Geheimnis (32 Zufallsbytes, nur für den Benutzer lesbar).
    public static func loadSecret(at url: URL) -> Data {
        if let d = try? Data(contentsOf: url), d.count == 32 { return d }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        return data
    }
}

public struct HostRequest: Codable, Sendable {
    public var type: String              // "ping" | "suggest" | "read"
    public var accept: String?
    public var context: String?
    public var path: String?
    public var token: String?
    public var offset: Int?
    public init(type: String, accept: String? = nil, context: String? = nil, path: String? = nil,
                token: String? = nil, offset: Int? = nil) {
        self.type = type; self.accept = accept; self.context = context
        self.path = path; self.token = token; self.offset = offset
    }
}

public struct HostCandidate: Codable, Sendable, Equatable {
    public var name: String
    public var path: String
    public var token: String
    public var source: String
    public var modified: Double
    public var hint: String?
    public var mime: String
    public var size: Int
    public var thumb: String?
}

public struct HostResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var version: String?
    public var title: String?
    public var candidates: [HostCandidate]?
    public var name: String?
    public var mime: String?
    public var size: Int?
    public var offset: Int?
    public var data: String?
    public var done: Bool?
    /// Version der Erweiterung, die die App mitbringt (die Erweiterung lädt sich neu, wenn sie älter ist).
    public var extensionVersion: String?

    public static func failure(_ msg: String) -> HostResponse { HostResponse(ok: false, error: msg) }
    public init(ok: Bool, error: String? = nil) { self.ok = ok; self.error = error }
}

/// Beantwortet Anfragen der Chrome-Erweiterung. Reine Logik, unabhängig von stdin/stdout.
public struct NativeHostHandler: Sendable {
    public var rules: RulesConfig
    public var folders: FolderSet
    public var index: [String: ImageInfo]
    public var tokens: FileToken
    public var thumbnail: @Sendable (URL) -> String?
    public var stickerCheck: @Sendable (URL) -> Bool = { ImageAnalyzer.isSticker(url: $0) }
    public var extensionVersion: String?

    public init(rules: RulesConfig, folders: FolderSet, index: [String: ImageInfo], tokens: FileToken,
                thumbnail: @escaping @Sendable (URL) -> String?) {
        self.rules = rules; self.folders = folders; self.index = index; self.tokens = tokens; self.thumbnail = thumbnail
    }

    public func handle(_ req: HostRequest) -> HostResponse {
        switch req.type {
        case "ping":
            var r = HostResponse(ok: true); r.version = "1"; r.extensionVersion = extensionVersion; return r
        // Upload-Vorschläge auf Webseiten gibt es nicht mehr. Ältere Erweiterungen fragen noch danach:
        // leere Liste, dann zeigen sie nichts an.
        case "suggest":
            var r = HostResponse(ok: true); r.candidates = []; return r
        case "read": return read(req)
        default: return .failure("unknown type")
        }
    }

    func read(_ req: HostRequest) -> HostResponse {
        guard let path = req.path, let token = req.token, tokens.verify(path, token: token) else {
            return .failure("Access denied")
        }
        let url = URL(fileURLWithPath: path)
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              v.isRegularFile == true, let size = v.fileSize else { return .failure("File not found") }
        guard size <= NativeMessaging.maxFileSize else { return .failure("File too large (max. 50 MB)") }
        let offset = max(0, req.offset ?? 0)
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .failure("File not readable") }
        defer { try? fh.close() }
        try? fh.seek(toOffset: UInt64(offset))
        let chunk = (try? fh.read(upToCount: NativeMessaging.chunkSize)) ?? Data()
        var r = HostResponse(ok: true)
        r.name = url.lastPathComponent
        r.mime = Self.mime(url)
        r.size = size
        r.offset = offset
        r.data = chunk.base64EncodedString()
        r.done = offset + chunk.count >= size
        return r
    }

    static func mime(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}
