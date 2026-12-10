import Foundation
import QuickLookThumbnailing
import ImageIO
import UniformTypeIdentifiers
import AttachBarCore

/// Läuft, wenn Chrome das AttachBar-Binary als Native-Messaging-Host startet
/// (Argument "chrome-extension://…/"). Keine Oberfläche, nur stdin/stdout.
enum NativeHostMain {
    static func run() -> Never {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AttachBar", isDirectory: true)
        var rules = (try? Data(contentsOf: support.appendingPathComponent("rules.json")))
            .flatMap { try? RulesConfig.decode($0) } ?? .defaults
        if rules.version < RulesConfig.currentVersion { rules = .defaults }   // die App migriert die Datei beim Start
        let pinned = UserDefaults.standard.string(forKey: "pinnedFolder")
        var handler = NativeHostHandler(
            rules: rules,
            folders: .standard(pinned: pinned.map { URL(fileURLWithPath: $0, isDirectory: true) }),
            index: ImageIndex.readSnapshot(),
            tokens: FileToken(secret: FileToken.loadSecret(at: support.appendingPathComponent("host-secret"))),
            thumbnail: thumbnailDataURL
        )
        // Mitgebrachte Erweiterung: ist die laufende älter, lädt sie sich selbst neu
        if let m = try? Data(contentsOf: support.appendingPathComponent("ChromeExtension/manifest.json")),
           let obj = try? JSONSerialization.jsonObject(with: m) as? [String: Any] {
            handler.extensionVersion = obj["version"] as? String
        }

        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        let encoder = JSONEncoder()
        let bridge = BridgeClient(socketPath: support.appendingPathComponent("bridge.sock").path) { line in
            // Auftrag der App ("insert") an die Erweiterung durchreichen
            HostOutput.write(line, to: output)
        }
        bridge.start()
        while let msg = NativeMessaging.read(from: input) {
            // Antworten der Erweiterung auf Aufträge der App gehen zurück an die App
            if let obj = try? JSONSerialization.jsonObject(with: msg) as? [String: Any],
               let type = obj["type"] as? String, type == "insertResult" || type == "openPicker" {
                bridge.send(msg)
                continue
            }
            let response: HostResponse
            if let req = try? JSONDecoder().decode(HostRequest.self, from: msg) {
                response = handler.handle(req)
            } else {
                response = .failure("invalid request")
            }
            if let data = try? encoder.encode(response) { HostOutput.write(data, to: output) }
        }
        exit(0)
    }

    /// Kleines JPEG-Vorschaubild als data:-URL (Bilder per ImageIO, sonst Quick Look).
    @Sendable static func thumbnailDataURL(_ url: URL) -> String? {
        var image: CGImage? = nil
        if let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .image) {
            image = ImageAnalyzer.loadImage(url, maxPixel: 240)
        }
        if image == nil {
            let sem = DispatchSemaphore(value: 0)
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 120, height: 120), scale: 2,
                                                   representationTypes: .thumbnail)
            nonisolated(unsafe) var result: CGImage?
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                result = rep?.cgImage
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 2)
            image = result
        }
        guard let image else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return "data:image/jpeg;base64," + (out as Data).base64EncodedString()
    }
}

/// stdout wird vom Hauptthread (Antworten) und vom Socket-Thread (Aufträge der App) beschrieben.
enum HostOutput {
    private static let lock = NSLock()
    static func write(_ data: Data, to handle: FileHandle) {
        lock.lock(); defer { lock.unlock() }
        NativeMessaging.write(data, to: handle)
    }
}

/// Socket-Verbindung vom Host zur laufenden App (siehe ExtensionBridge). Versucht es alle 2 s erneut,
/// solange die App nicht läuft.
final class BridgeClient: @unchecked Sendable {
    let socketPath: String
    let onMessage: @Sendable (Data) -> Void
    private let lock = NSLock()
    private var fd: Int32 = -1

    init(socketPath: String, onMessage: @escaping @Sendable (Data) -> Void) {
        self.socketPath = socketPath
        self.onMessage = onMessage
    }

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                if let c = connectOnce() {
                    lock.lock(); fd = c; lock.unlock()
                    let hello: [String: Any] = ["type": "hello", "browserPid": Int(getppid())]
                    if let d = try? JSONSerialization.data(withJSONObject: hello) { send(d) }
                    readLoop(c)
                    lock.lock(); fd = -1; lock.unlock()
                    close(c)
                }
                Thread.sleep(forTimeInterval: 2)
            }
        }
    }

    func send(_ json: Data) {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return }
        var data = json
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let w = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if w <= 0 { return }
                off += w
            }
        }
    }

    private func connectOnce() -> Int32? {
        let c = socket(AF_UNIX, SOCK_STREAM, 0)
        guard c >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(c); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: socketPath.utf8)
            raw[socketPath.utf8.count] = 0
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(c, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 { close(c); return nil }
        return c
    }

    private func readLoop(_ c: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { onMessage(line) }
            }
        }
    }
}

/// Registriert AttachBar bei allen installierten Chromium-Browsern und legt die Erweiterung bereit.
@MainActor
enum NativeHostInstaller {
    static let extensionID = "eipmdamimhjmanihgnnjjanadackahmg"

    /// (Anzeigename, Ordner des Browsers in ~/Library/Application Support, Unterordner für Hosts)
    static let browsers: [(String, String, String)] = [
        ("Google Chrome", "Google/Chrome", "NativeMessagingHosts"),
        ("Chrome Beta", "Google/Chrome Beta", "NativeMessagingHosts"),
        ("Chrome Canary", "Google/Chrome Canary", "NativeMessagingHosts"),
        ("Chromium", "Chromium", "NativeMessagingHosts"),
        ("Brave", "BraveSoftware/Brave-Browser", "NativeMessagingHosts"),
        ("Microsoft Edge", "Microsoft Edge", "NativeMessagingHosts"),
        ("Vivaldi", "Vivaldi", "NativeMessagingHosts"),
        ("Arc", "Arc/User Data", "NativeMessagingHosts"),
        ("Dia", "Dia/User Data", "NativeMessagingHosts")
    ]

    static var extensionFolder: URL { AppSettings.supportDir.appendingPathComponent("ChromeExtension", isDirectory: true) }

    /// Gibt die Browser zurück, bei denen der Host eingetragen wurde.
    @discardableResult
    static func install() -> [String] {
        copyExtension()
        guard let exe = Bundle.main.executableURL?.path, Bundle.main.bundleURL.pathExtension == "app" else { return [] }
        let manifest: [String: Any] = [
            "name": NativeMessaging.hostName,
            "description": "AttachBar file suggestions",
            "path": exe,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return [] }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var installed: [String] = []
        for (name, dir, sub) in browsers {
            let browserDir = base.appendingPathComponent(dir, isDirectory: true)
            guard FileManager.default.fileExists(atPath: browserDir.path) else { continue }
            let hostDir = browserDir.appendingPathComponent(sub, isDirectory: true)
            try? FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
            let file = hostDir.appendingPathComponent("\(NativeMessaging.hostName).json")
            if (try? data.write(to: file, options: .atomic)) != nil { installed.append(name) }
        }
        return installed
    }

    /// Kopiert die Erweiterung aus dem App-Bundle an einen festen Ort zum "Entpackt laden".
    static func copyExtension() {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("ChromeExtension", isDirectory: true),
              FileManager.default.fileExists(atPath: src.path) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: AppSettings.supportDir, withIntermediateDirectories: true)
        try? fm.removeItem(at: extensionFolder)
        try? fm.copyItem(at: src, to: extensionFolder)
    }
}
