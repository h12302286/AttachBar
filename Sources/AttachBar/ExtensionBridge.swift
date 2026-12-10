import Foundation
import AttachBarCore

/// Verbindung App ↔ Browser-Erweiterung, damit die Schnellauswahl Dateien direkt in Webseiten einsetzen kann.
///
/// Ablauf: Die Erweiterung hält eine dauerhafte Native-Messaging-Verbindung (connectNative). Chrome startet
/// dafür das AttachBar-Binary als Host; dieser Host verbindet sich über einen lokalen Unix-Socket
/// (nur für deinen Benutzer lesbar) mit der laufenden App. Die App schickt "insert" an den Host des
/// Browsers, der gerade vorne ist; der Host reicht es an die Erweiterung weiter, die Antwort kommt zurück.
/// Über den Socket laufen nur Dateipfade und Tokens, kein getippter Text.
final class ExtensionBridge: @unchecked Sendable {
    static let shared = ExtensionBridge()
    static var socketURL: URL { AppSettings.supportDir.appendingPathComponent("bridge.sock") }

    private let queue = DispatchQueue(label: "local.attachbar.bridge")
    private var listenFD: Int32 = -1
    private var listenSource: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]
    private var pending: [String: (Result) -> Void] = [:]
    private lazy var tokens = FileToken(secret: FileToken.loadSecret(at: AppSettings.supportDir.appendingPathComponent("host-secret")))

    /// Wird aufgerufen, wenn in der Erweiterung "Alle Dateien …" geklickt wurde.
    var onOpenPicker: (@MainActor () -> Void)?

    struct Result: Sendable { let ok: Bool; let error: String?; let how: String? }

    private final class Client {
        let fd: Int32
        let source: DispatchSourceRead
        var browserPid: pid_t = 0
        var buffer = Data()
        init(fd: Int32, source: DispatchSourceRead) { self.fd = fd; self.source = source }
    }

    // MARK: Server

    func start() {
        queue.async { self.listen() }
    }

    private func listen() {
        let path = Self.socketURL.path
        try? FileManager.default.createDirectory(at: AppSettings.supportDir, withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard path.utf8.count <= maxLen else { close(fd); NSLog("AttachBar: Socketpfad zu lang"); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0 else { close(fd); NSLog("AttachBar: Socket bind fehlgeschlagen (\(errno))"); return }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 8) == 0 else { close(fd); return }
        listenFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptClient() }
        src.resume()
        listenSource = src
    }

    private func acceptClient() {
        let cfd = accept(listenFD, nil, nil)
        guard cfd >= 0 else { return }
        var one: Int32 = 1
        setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let src = DispatchSource.makeReadSource(fileDescriptor: cfd, queue: queue)
        let client = Client(fd: cfd, source: src)
        src.setEventHandler { [weak self] in self?.readClient(client) }
        src.setCancelHandler { close(cfd) }
        clients[cfd] = client
        src.resume()
    }

    private func readClient(_ c: Client) {
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        let n = read(c.fd, &buf, buf.count)
        guard n > 0 else { drop(c); return }
        c.buffer.append(contentsOf: buf[0..<n])
        while let nl = c.buffer.firstIndex(of: 0x0A) {
            let line = c.buffer[c.buffer.startIndex..<nl]
            c.buffer.removeSubrange(c.buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(obj, from: c)
        }
    }

    private func handle(_ msg: [String: Any], from c: Client) {
        switch msg["type"] as? String {
        case "hello":
            c.browserPid = pid_t((msg["browserPid"] as? Int) ?? 0)
        case "insertResult":
            guard let id = msg["id"] as? String, let done = pending.removeValue(forKey: id) else { return }
            done(Result(ok: (msg["ok"] as? Bool) ?? false, error: msg["error"] as? String, how: msg["how"] as? String))
        case "openPicker":
            if let open = onOpenPicker { DispatchQueue.main.async { MainActor.assumeIsolated { open() } } }
        default: break
        }
    }

    private func drop(_ c: Client) {
        c.source.cancel()
        clients[c.fd] = nil
    }

    private func send(_ obj: [String: Any], to c: Client) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        data.append(0x0A)
        return data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let w = write(c.fd, raw.baseAddress! + off, raw.count - off)
                if w <= 0 { return false }
                off += w
            }
            return true
        }
    }

    // MARK: API

    /// Gibt es eine Erweiterungs-Verbindung zu diesem Browser-Prozess?
    func isConnected(browserPid: pid_t) -> Bool {
        queue.sync { clients.values.contains { $0.browserPid == browserPid } }
    }

    var connectedBrowserPids: Set<pid_t> {
        queue.sync { Set(clients.values.map(\.browserPid).filter { $0 > 0 }) }
    }

    /// Setzt die Datei im aktiven Tab ein (Upload-Feld, Einfügen in Textfeld). Nach `timeout` gilt es als fehlgeschlagen.
    func insert(_ url: URL, browserPid: pid_t, timeout: TimeInterval = 2.5) async -> Result {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let file: [String: Any] = [
            "name": url.lastPathComponent,
            "path": url.path,
            "token": tokens.sign(url.path),
            "size": values?.fileSize ?? 0,
            "modified": values?.contentModificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970,
        ]
        let id = UUID().uuidString
        return await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            queue.async {
                guard let client = self.clients.values.first(where: { $0.browserPid == browserPid }) else {
                    cont.resume(returning: Result(ok: false, error: "Erweiterung nicht verbunden", how: nil)); return
                }
                var finished = false
                self.pending[id] = { r in
                    guard !finished else { return }
                    finished = true
                    cont.resume(returning: r)
                }
                if !self.send(["type": "insert", "id": id, "file": file], to: client) {
                    self.pending[id]?(Result(ok: false, error: "Senden fehlgeschlagen", how: nil))
                    self.pending[id] = nil
                    return
                }
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if let done = self.pending.removeValue(forKey: id) {
                        done(Result(ok: false, error: "Zeitüberschreitung", how: nil))
                    }
                }
            }
        }
    }
}
