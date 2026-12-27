import AppKit
import Darwin
import AttachBarCore

// Claude-Connector: Die Claude-App startet "AttachBar --mcp" (MCP über stdin/stdout). Dieser Prozess hat selbst keine
// Rechte (er läuft im Namen der Claude-App) und reicht jede Werkzeug-Anfrage über einen lokalen Unix-Socket an die
// laufende AttachBar-App weiter. Nur die App liest WhatsApp/iMessage und sendet. Der Socket liegt im eigenen
// Support-Ordner (nur dieser Benutzer) und nimmt nur Verbindungen vom AttachBar-Programm selbst an.

enum ConnectorSocket {
    static var path: String { AppSettings.supportDir.appendingPathComponent("claude.sock").path }

    static func address(_ path: String) -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8.prefix(103))
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    /// Eine Anfrage senden und die Antwort lesen (Bridge-Seite).
    static func request(_ payload: Data, timeout: TimeInterval = 60) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = address(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return nil }
        var out = payload
        out.append(0x0A)
        let written = out.withUnsafeBytes { write(fd, $0.baseAddress, out.count) }
        guard written == out.count else { return nil }
        shutdown(fd, SHUT_WR)
        return readAll(fd)
    }

    static func readAll(_ fd: Int32, limit: Int = 8_000_000) -> Data {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while data.count < limit {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.last == 0x0A { break }
        }
        return data
    }

    /// Pfad des Programms hinter einer Prozessnummer.
    static func executablePath(pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }
}

/// App-Seite: nimmt Anfragen auf dem Socket an und beantwortet sie mit den Werkzeugen.
final class ConnectorServer: @unchecked Sendable {
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "attachbar.connector")
    private let handle: @Sendable (Data) async -> Data

    init(handle: @escaping @Sendable (Data) async -> Data) { self.handle = handle }

    func start() {
        let path = ConnectorSocket.path
        try? AppSettings.prepareSupportDir()
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = ConnectorSocket.address(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); fd = -1; return }
        chmod(path, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.accept() }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel()
        source = nil
        if fd >= 0 { close(fd); fd = -1 }
        unlink(ConnectorSocket.path)
    }

    private func accept() {
        let conn = Darwin.accept(fd, nil, nil)
        guard conn >= 0 else { return }
        // Nur das AttachBar-Programm selbst (die Bridge) darf fragen
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(conn, SOL_LOCAL, LOCAL_PEERPID, &pid, &len)
        let own = Bundle.main.executableURL?.resolvingSymlinksInPath().path
        guard let peer = ConnectorSocket.executablePath(pid: pid), let own,
              URL(fileURLWithPath: peer).resolvingSymlinksInPath().path == own else {
            close(conn)
            return
        }
        let request = ConnectorSocket.readAll(conn)
        let handle = self.handle
        Task {
            var reply = await handle(request)
            reply.append(0x0A)
            reply.withUnsafeBytes { _ = write(conn, $0.baseAddress, reply.count) }
            close(conn)
        }
    }
}

/// Die Werkzeuge, die Claude sieht. Antworten sind kompaktes JSON (für Claude gut lesbar).
@MainActor
final class ConnectorTools {
    private let inbox: InboxWindowController
    private let memory: MemoryController

    init(inbox: InboxWindowController, memory: MemoryController) {
        self.inbox = inbox
        self.memory = memory
    }

    var model: InboxController { inbox.controller }

    nonisolated(unsafe) static let tools: [[String: Any]] = [
        [
            "name": "list_unanswered",
            "description": "List the user's mails (Apple Mail, Microsoft 365) and, if turned on in AttachBar, chats (WhatsApp, iMessage) where the last message came from someone else and still needs a reply. Groups only appear when the user is named. Returns id, channel, name, how long they wait, the unanswered messages and how the user usually writes to this person (tone).",
            "inputSchema": ["type": "object", "properties": [
                "channel": ["type": "string", "enum": ["mail", "whatsapp", "imessage"], "description": "Only this channel"],
                "limit": ["type": "integer", "description": "Max conversations (default 15)"],
            ]],
        ],
        [
            "name": "get_conversation",
            "description": "Recent messages of one conversation (oldest first, isFromMe marks the user's own) plus the user's tone profile for this person: du/Sie, language, typical length, emojis, greeting, sign-off and real example messages. The latest photos, screenshots or stickers the other person sent are attached as images, and messages with an image carry a short on-device description of it. Use this before drafting a reply so it sounds like the user and answers what the images show.",
            "inputSchema": ["type": "object", "properties": [
                "id": ["type": "string", "description": "Conversation id from list_unanswered or search_chats"],
                "limit": ["type": "integer", "description": "Number of recent messages (default 25)"],
                "images": ["type": "boolean", "description": "Attach the latest photos, screenshots or stickers the other person sent (default true)"],
            ], "required": ["id"]],
        ],
        [
            "name": "search_chats",
            "description": "Find conversations from the last 14 days by person or group name, or by words in recent messages (also already answered ones).",
            "inputSchema": ["type": "object", "properties": [
                "query": ["type": "string"],
            ], "required": ["query"]],
        ],
        [
            "name": "search_memory",
            "description": "Search the user's private on-device memory: links they opened or shared, messages they sent, facts from pages they read. Good for finding a link someone asked for, or what was agreed earlier.",
            "inputSchema": ["type": "object", "properties": [
                "query": ["type": "string"],
                "limit": ["type": "integer", "description": "Max results (default 8)"],
            ], "required": ["query"]],
        ],
        [
            "name": "send_reply",
            "description": "Send a message as the user in this conversation (mail, WhatsApp or iMessage). AttachBar shows a 5-second undo bar before it goes out. Only call this after the user has approved the exact text. Write in the user's tone from get_conversation. Never include placeholders.",
            "inputSchema": ["type": "object", "properties": [
                "id": ["type": "string"],
                "text": ["type": "string", "description": "Exact message text"],
            ], "required": ["id", "text"]],
        ],
        [
            "name": "mark_done",
            "description": "Remove a conversation from the unanswered list without replying (it comes back when a new message arrives).",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]],
        ],
    ]

    /// Anfrage {"tool": name, "args": {…}} -> {"ok": true, "text": "…"} oder {"ok": false, "error": "…"}.
    func handle(_ data: Data) async -> Data {
        func reply(_ obj: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8) }
        guard let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tool = req["tool"] as? String else {
            return reply(["ok": false, "error": "Invalid request"])
        }
        let args = req["args"] as? [String: Any] ?? [:]
        do {
            if tool == "get_conversation" {
                let (text, images) = try await conversation(args)
                return reply(["ok": true, "text": text,
                              "images": images.map { ["data": $0.data.base64EncodedString(), "mimeType": $0.mimeType] }])
            }
            let text = try await run(tool, args)
            return reply(["ok": true, "text": text])
        } catch {
            return reply(["ok": false, "error": "\(error)"])
        }
    }

    struct ToolError: Error, CustomStringConvertible { let description: String }

    private func run(_ tool: String, _ args: [String: Any]) async throws -> String {
        switch tool {
        case "list_unanswered":
            await model.fresh()
            if let note = accessNote() , model.conversations.isEmpty { return note }
            var list = model.conversations
            if let ch = args["channel"] as? String { list = list.filter { $0.channel.rawValue == ch } }
            let limit = (args["limit"] as? Int) ?? 15
            let items = list.prefix(limit).map { c -> [String: Any] in
                [
                    "id": c.id, "channel": c.channel.label, "name": c.name, "isGroup": c.isGroup,
                    "waiting": c.waitingSince.map { Inbox.waitingLabel($0) } ?? "",
                    "unanswered": c.unanswered.suffix(6).map { m in
                        ["from": m.sender.isEmpty ? c.name : m.sender, "text": String(m.text.prefix(800)), "at": iso(m.date)]
                    },
                    "tone": model.tones[c.id]?.summary ?? "",
                ]
            }
            let loaded = Dictionary(grouping: model.allConversations, by: \.channel.label).mapValues(\.count)
            return json(["count": list.count, "conversations": Array(items), "note": accessNote() ?? "",
                         "loaded": loaded, "access": model.access.map { "\($0.key.label): \($0.value)" }.sorted()])

        case "search_chats":
            await model.fresh()
            let q = ((args["query"] as? String) ?? "").lowercased()
            guard !q.isEmpty else { throw ToolError(description: "Empty search") }
            let hits = model.allConversations.filter { c in
                c.name.lowercased().contains(q) || c.messages.suffix(25).contains { $0.text.lowercased().contains(q) }
            }.sorted { ($0.last?.date ?? .distantPast) > ($1.last?.date ?? .distantPast) }.prefix(10)
            return json(["conversations": hits.map { c in
                ["id": c.id, "channel": c.channel.label, "name": c.name, "isGroup": c.isGroup,
                 "last": [
                    "from": c.last?.isFromMe == true ? "me" : c.name,
                    "text": String((c.last?.text ?? "").prefix(300)),
                    "at": c.last.map { iso($0.date) } ?? "",
                 ] as [String: Any]]
            }])

        case "search_memory":
            let q = (args["query"] as? String) ?? ""
            guard !q.isEmpty else { throw ToolError(description: "Empty search") }
            let limit = (args["limit"] as? Int) ?? 8
            let hits = memory.store.search(q, queryVector: MemoryEmbedding.vector(q), limit: limit)
            return hits.isEmpty ? "Nothing matching in memory." : MemoryStore.promptText(hits, budget: 4000)

        case "send_reply":
            await model.fresh()
            guard let id = args["id"] as? String, let c = model.conversation(id) else { throw ToolError(description: "Conversation not found") }
            guard let text = args["text"] as? String, !text.isEmpty else { throw ToolError(description: "No text") }
            inbox.show()
            model.selectedID = c.id
            switch await model.send(text: text, to: c) {
            case .sent: return "Sent to \(c.name) (\(c.channel.label))."
            case .undone: return "The user undid sending. Not sent."
            case .busy: throw ToolError(description: "Another message is already being sent. Please try again in a moment.")
            case .needsPaste(let hint): return "Not sent automatically: \(hint)"
            case .failed(let why): throw ToolError(description: "Not sent: \(why)")
            }

        case "mark_done":
            await model.fresh()
            guard let id = args["id"] as? String, let c = model.conversation(id) else { throw ToolError(description: "Conversation not found") }
            model.markDone(c)
            return "\(c.name) is marked as done."

        default:
            throw ToolError(description: "Unknown tool \(tool)")
        }
    }

    /// Verlauf, Ton-Profil und die neuesten Bilder der anderen Person (lokal beschrieben und als Bild).
    private func conversation(_ args: [String: Any]) async throws -> (String, [LLMImage]) {
        await model.fresh()
        guard let id = args["id"] as? String, let found = model.conversation(id) else { throw ToolError(description: "Conversation not found") }
        let limit = (args["limit"] as? Int) ?? 25
        let wantsImages = (args["images"] as? Bool) ?? true
        let prepared = await ChatImageLoader.prepare(found, withImages: wantsImages)
        let c = prepared.conversation
        let tone = model.tones[c.id] ?? ToneProfile.build(for: c)
        let text = json([
            "id": c.id, "channel": c.channel.label, "name": c.name, "isGroup": c.isGroup,
            "messages": c.messages.suffix(limit).map { m -> [String: Any] in
                var item: [String: Any] = ["from": m.isFromMe ? "me" : (m.sender.isEmpty ? c.name : m.sender), "isFromMe": m.isFromMe,
                                           "text": String(m.text.prefix(2000)), "at": iso(m.date)]
                if let note = m.imageNote { item["image"] = note }
                return item
            },
            "tone": tone.promptText(name: c.name),
            "toneSummary": tone.summary,
            "imagesAttached": prepared.images.count,
            "imagesNote": prepared.images.isEmpty ? "" : "The attached images belong, in order, to the messages that have an \"image\" field.",
        ])
        return (text, prepared.images)
    }

    private func accessNote() -> String? {
        let blocked = model.access.filter { $0.value == .noPermission }.map(\.key.label).sorted()
        return blocked.isEmpty ? nil
            : "No access to \(blocked.joined(separator: ", ")): turn on AttachBar in System Settings under Privacy & Security → Full Disk Access."
    }

    private func iso(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EEE d.M.yyyy HH:mm"
        return f.string(from: d)
    }

    private func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}

/// Bridge-Seite: MCP über stdin/stdout (eine JSON-Nachricht je Zeile). Läuft ohne Oberfläche.
enum MCPBridge {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            guard id != nil else { continue }   // Benachrichtigungen (notifications/…) brauchen keine Antwort
            switch method {
            case "initialize":
                let params = msg["params"] as? [String: Any]
                respond(id, result: [
                    "protocolVersion": params?["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "attachbar", "title": "AttachBar", "version": "1.0"],
                    "instructions": """
                    AttachBar connects the user's own mails and messages on this Mac (WhatsApp and iMessage only if turned on in AttachBar's settings) and their on-device memory. \
                    To help with replies: list_unanswered, then get_conversation for the tone profile, real \
                    examples and any photos or screenshots that were sent, draft in exactly that style, show the draft to the user, and only after their OK \
                    call send_reply. The user can still undo within 5 seconds.
                    """,
                ])
            case "ping":
                respond(id, result: [:])
            case "tools/list":
                respond(id, result: ["tools": ConnectorTools.tools])
            case "tools/call":
                let params = msg["params"] as? [String: Any] ?? [:]
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let (text, images, isError) = call(name, args)
                let content: [[String: Any]] = [["type": "text", "text": text]]
                    + images.map { ["type": "image", "data": $0.data, "mimeType": $0.mimeType] }
                respond(id, result: ["content": content, "isError": isError])
            default:
                respond(id, error: ["code": -32601, "message": "Unknown method \(method)"])
            }
        }
        exit(0)
    }

    static func call(_ name: String, _ args: [String: Any]) -> (String, [(data: String, mimeType: String)], Bool) {
        guard let payload = try? JSONSerialization.data(withJSONObject: ["tool": name, "args": args]) else { return ("Invalid arguments", [], true) }
        var answer = ConnectorSocket.request(payload)
        if answer == nil || answer?.isEmpty == true {
            // App läuft nicht: starten und kurz warten
            let app = Bundle.main.bundleURL
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", app.path]
            try? p.run()
            for _ in 0..<40 {
                usleep(250_000)
                answer = ConnectorSocket.request(payload)
                if answer?.isEmpty == false { break }
            }
        }
        guard let data = answer, !data.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("AttachBar is not responding. Is the app running (menu bar) and is the Claude connector turned on in Settings?", [], true)
        }
        if obj["ok"] as? Bool == true {
            let images = (obj["images"] as? [[String: Any]] ?? []).compactMap { i -> (data: String, mimeType: String)? in
                guard let d = i["data"] as? String, let m = i["mimeType"] as? String else { return nil }
                return (d, m)
            }
            return (obj["text"] as? String ?? "", images, false)
        }
        return (obj["error"] as? String ?? "Fehler", [], true)
    }

    static func respond(_ id: Any?, result: Any? = nil, error: [String: Any]? = nil) {
        var obj: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull()]
        if let error { obj["error"] = error } else { obj["result"] = result ?? [:] }
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(d)
        FileHandle.standardOutput.write(Data([0x0A]))
    }
}

/// Eintrag in der Konfiguration der Claude-App (claude_desktop_config.json). Bestehende Einträge bleiben erhalten.
enum ClaudeDesktopConfig {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    static var isConnected: Bool {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any] else { return false }
        return servers["attachbar"] != nil
    }

    /// Fügt "attachbar" hinzu (oder entfernt es). Vorher wird eine Sicherungskopie angelegt.
    static func set(connected: Bool) throws {
        var obj: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConnectorTools.ToolError(description: "The Claude configuration is not valid JSON, so it was left unchanged.")
            }
            obj = parsed
            try? data.write(to: url.appendingPathExtension("bak"))
        }
        var servers = obj["mcpServers"] as? [String: Any] ?? [:]
        if connected {
            let exe = Bundle.main.executableURL?.path ?? "/Applications/AttachBar.app/Contents/MacOS/AttachBar"
            servers["attachbar"] = ["command": exe, "args": ["--mcp"]]
        } else {
            servers["attachbar"] = nil
        }
        obj["mcpServers"] = servers
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }
}
