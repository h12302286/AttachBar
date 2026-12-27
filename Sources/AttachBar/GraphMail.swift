import AppKit
import CryptoKit
import Darwin
import AttachBarCore

/// Outlook-Mails über Microsoft Graph (das neue Outlook hat keinen lokalen Zugang). Anmeldung im Browser mit PKCE
/// über eine eigene App-Registrierung (Client-ID in den Einstellungen); Refresh-Tokens liegen im Schlüsselbund.
/// Gelesen werden nur Posteingang und Gesendete Elemente der letzten Tage, gesendet wird als Antwort im selben Verlauf.
actor GraphMail {
    static let shared = GraphMail()

    struct Account: Codable, Equatable, Sendable {
        let email: String
        let name: String
    }

    enum GraphError: Error, CustomStringConvertible {
        case noClientID, notSignedIn(String), http(Int, String), cancelled, badResponse
        var description: String {
            switch self {
            case .noClientID: return "No client ID entered (Settings → Mail)."
            case .notSignedIn(let e): return "\(e) is no longer signed in. Please sign in again in Settings."
            case .http(let code, let msg): return "Microsoft reports \(code): \(msg)"
            case .cancelled: return "Sign-in canceled."
            case .badResponse: return "Unexpected response from Microsoft."
            }
        }
    }

    static let scopes = "offline_access User.Read Mail.ReadWrite Mail.Send"
    static let authority = "https://login.microsoftonline.com/organizations/oauth2/v2.0"

    private var tokens: [String: (token: String, expires: Date)] = [:]

    // MARK: Konten

    nonisolated static var clientID: String { UserDefaults.standard.string(forKey: "graphClientID")?.trimmingCharacters(in: .whitespaces) ?? "" }

    nonisolated static var accounts: [Account] {
        guard let data = UserDefaults.standard.data(forKey: "graphAccounts"),
              let list = try? JSONDecoder().decode([Account].self, from: data) else { return [] }
        return list
    }

    nonisolated static func saveAccounts(_ list: [Account]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "graphAccounts")
    }

    nonisolated static func remove(_ email: String) {
        saveAccounts(accounts.filter { $0.email != email })
        Keychain.set(nil, account: "graph-refresh:" + email)
    }

    // MARK: Anmeldung (Browser, PKCE, Rückleitung auf localhost)

    func signIn() async throws -> Account {
        let client = Self.clientID
        guard !client.isEmpty else { throw GraphError.noClientID }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        let server = try LoopbackServer()
        let redirect = "http://localhost:\(server.port)"
        var comps = URLComponents(string: Self.authority + "/authorize")!
        comps.queryItems = [
            .init(name: "client_id", value: client), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirect), .init(name: "response_mode", value: "query"),
            .init(name: "scope", value: Self.scopes), .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "prompt", value: "select_account"),
        ]
        let authURL = comps.url!
        await MainActor.run { _ = NSWorkspace.shared.open(authURL) }
        let query = try await server.waitForRedirect(timeout: 300)
        guard query["state"] == state else { throw GraphError.cancelled }
        if let err = query["error"] {
            throw GraphError.http(400, (query["error_description"] ?? err).replacingOccurrences(of: "+", with: " "))
        }
        guard let code = query["code"] else { throw GraphError.cancelled }
        let tok = try await tokenRequest([
            "client_id": client, "grant_type": "authorization_code", "code": code,
            "redirect_uri": redirect, "code_verifier": verifier, "scope": Self.scopes,
        ])
        // Wer ist das?
        let me = try await get("https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName,displayName", token: tok.access)
        let email = ((me["mail"] as? String) ?? (me["userPrincipalName"] as? String) ?? "").lowercased()
        guard !email.isEmpty else { throw GraphError.badResponse }
        let account = Account(email: email, name: me["displayName"] as? String ?? email)
        if let r = tok.refresh { Keychain.set(r, account: "graph-refresh:" + email) }
        tokens[email] = (tok.access, Date().addingTimeInterval(tok.expires - 120))
        var list = Self.accounts.filter { $0.email != email }
        list.append(account)
        Self.saveAccounts(list)
        return account
    }

    private func accessToken(_ email: String) async throws -> String {
        if let t = tokens[email], t.expires > Date() { return t.token }
        guard let refresh = Keychain.get("graph-refresh:" + email) else { throw GraphError.notSignedIn(email) }
        do {
            let tok = try await tokenRequest(["client_id": Self.clientID, "grant_type": "refresh_token",
                                              "refresh_token": refresh, "scope": Self.scopes])
            if let r = tok.refresh { Keychain.set(r, account: "graph-refresh:" + email) }
            tokens[email] = (tok.access, Date().addingTimeInterval(tok.expires - 120))
            return tok.access
        } catch GraphError.http(let code, _) where code == 400 || code == 401 {
            throw GraphError.notSignedIn(email)
        }
    }

    private func tokenRequest(_ form: [String: String]) async throws -> (access: String, refresh: String?, expires: Double) {
        var req = URLRequest(url: URL(string: Self.authority + "/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let access = obj["access_token"] as? String else {
            throw GraphError.http(status, (obj["error_description"] as? String ?? "").components(separatedBy: "\r\n").first ?? "")
        }
        return (access, obj["refresh_token"] as? String, (obj["expires_in"] as? Double) ?? Double(obj["expires_in"] as? Int ?? 3600))
    }

    // MARK: HTTP

    private func request(_ method: String, _ url: String, token: String, body: Any? = nil) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("outlook.body-content-type=\"text\"", forHTTPHeaderField: "Prefer")
        req.timeoutInterval = 20
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 {
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? ""
            throw GraphError.http(status, msg)
        }
        return (status, data)
    }

    private func get(_ url: String, token: String) async throws -> [String: Any] {
        let (_, data) = try await request("GET", url, token: token)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Lesen

    struct Mail: Sendable {
        let id: String
        let conversationID: String
        let subject: String
        let fromName: String
        let fromEmail: String
        let to: [String]
        var toNames: [String] = []
        let cc: [String]
        let date: Date
        let text: String
        let focused: Bool
        let isEvent: Bool
        /// Ganzer Text mit zitiertem Verlauf.
        let raw: String
    }

    /// Eigene Mails je Empfänger und allgemein (neueste zuletzt), vom letzten Laden.
    private(set) var ownTo: [String: [String]] = [:]
    private(set) var ownGeneral: [String] = []
    /// Eigene Mails, auf die nach einigen Tagen noch niemand geantwortet hat (höchstens alle 10 Minuten neu gesucht).
    private(set) var waiting: [Conversation] = []
    private var waitingAt: [String: Date] = [:]

    /// Unterhaltungen der letzten `days` Tage je Konto (Posteingang + Gesendet, nach Verlauf gruppiert).
    func conversations(days: Int = 14) async -> (list: [Conversation], errors: [String]) {
        var out: [Conversation] = []
        var errors: [String] = []
        for account in Self.accounts {
            do {
                out += try await conversations(account, days: days)
            } catch {
                errors.append("\(error)")
            }
        }
        return (out, errors)
    }

    private func conversations(_ account: Account, days: Int) async throws -> [Conversation] {
        let token = try await accessToken(account.email)
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(days) * 86400))
        let select = "id,conversationId,subject,from,toRecipients,ccRecipients,receivedDateTime,sentDateTime,body,inferenceClassification"
        let inbox = try await list("https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages?$top=100&$orderby=receivedDateTime%20desc"
                                   + "&$filter=receivedDateTime%20ge%20\(since)&$select=\(select)", token: token, dateKey: "receivedDateTime")
        let sentSince = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 86400))
        let sent = try await list("https://graph.microsoft.com/v1.0/me/mailFolders/sentitems/messages?$top=120&$orderby=sentDateTime%20desc"
                                  + "&$filter=sentDateTime%20ge%20\(sentSince)&$select=\(select)", token: token, dateKey: "sentDateTime")
        let me = account.email
        // Eigene Mails je Empfänger (für das Ton-Profil) und allgemein
        var toPerson: [String: [String]] = [:]
        func own(_ m: Mail) -> String { MailBody.withoutSignature(m.text, name: NSFullUserName()) }
        for m in sent.reversed() { for r in m.to { toPerson[r, default: []].append(own(m)) } }
        let general = sent.prefix(30).reversed().map(own)
        ownTo.merge(toPerson.mapValues { Array($0.suffix(30)) }) { _, new in new }
        if !general.isEmpty { ownGeneral = general }

        var out: [Conversation] = []
        for (convID, group) in Dictionary(grouping: inbox, by: \.conversationID) {
            let incoming = group.sorted { $0.date < $1.date }
            guard let last = incoming.last, !last.isEvent, last.fromEmail != me,
                  // Nur in CC, Rundmail, "Sonstige": meistens keine Antwort nötig, außer man ist persönlich gefragt
                  MailTriage.wanted(sender: last.fromEmail, subject: last.subject, text: last.text, raw: last.raw,
                                    direct: !(last.cc.contains(me) && !last.to.contains(me)), focused: last.focused,
                                    known: toPerson[last.fromEmail] != nil, myName: NSFullUserName()) else { continue }
            let mine = sent.filter { $0.conversationID == convID }
            let known = (incoming.map {
                InboxMessage(id: $0.id, sender: $0.fromName, text: $0.text, date: $0.date, isFromMe: false)
            } + mine.map {
                InboxMessage(id: $0.id, sender: "", text: own($0), date: $0.date, isFromMe: true)
            }).sorted { $0.date < $1.date }
            let messages = MailMatch.merged(known, history: MailThread.messages(
                Array(MailThread.parse(last.raw).prefix(6)), myAddresses: [me], myName: NSFullUserName(), now: last.date))
            // Mails mit derselben Person zu anderen Themen
            var related = inbox.filter { $0.fromEmail == last.fromEmail && $0.conversationID != convID }.prefix(3).map {
                InboxMessage(id: $0.id, sender: $0.fromName, text: String($0.text.prefix(600)), date: $0.date, isFromMe: false)
            }
            related += sent.filter { $0.to.contains(last.fromEmail) && $0.conversationID != convID }.prefix(3).map {
                InboxMessage(id: $0.id, sender: "", text: String(own($0).prefix(600)), date: $0.date, isFromMe: true)
            }
            related.sort { $0.date < $1.date }
            let history = toPerson[last.fromEmail] ?? []
            let others = Array(Set(last.to + last.cc).subtracting([me, last.fromEmail])).sorted()
            var c = Conversation(channel: .mail, chatID: account.email + "|" + convID, name: last.fromName.isEmpty ? last.fromEmail : last.fromName,
                                    isGroup: false, handle: last.fromEmail, messages: Array(messages.suffix(8)),
                                    ownHistory: history.isEmpty ? general : Array(history.suffix(30)),
                                    subject: last.subject, account: account.email, others: others)
            c.historyIsGeneral = history.isEmpty
            c.related = related.isEmpty ? nil : Array(related.suffix(4))
            out.append(c)
        }
        await findWaiting(account, sent: sent, token: token, toPerson: toPerson, general: general)
        return out
    }

    /// Offene eigene Fragen. Verglichen wird mit allen eingegangenen Mails, auch archivierten; ohne diese Liste lieber nichts zeigen.
    private func findWaiting(_ account: Account, sent: [Mail], token: String, toPerson: [String: [String]], general: [String]) async {
        guard Date().timeIntervalSince(waitingAt[account.email] ?? .distantPast) > 600 else { return }
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-21 * 86400))
        var received: [FollowUp.Received] = []
        var next: String? = "https://graph.microsoft.com/v1.0/me/messages?$top=500&$orderby=receivedDateTime%20desc"
            + "&$filter=receivedDateTime%20ge%20\(since)&$select=conversationId,from,receivedDateTime"
        let iso = ISO8601DateFormatter()
        var pages = 0
        while let url = next {
            // Unvollständige Liste: jemand könnte geantwortet haben, dann lieber keine Nachfrage vorschlagen
            guard pages < 6, let page = try? await get(url, token: token) else { return }
            pages += 1
            for m in (page["value"] as? [[String: Any]]) ?? [] {
                let from = ((m["from"] as? [String: Any])?["emailAddress"] as? [String: Any])?["address"] as? String ?? ""
                guard from.lowercased() != account.email.lowercased(), let d = (m["receivedDateTime"] as? String).flatMap(iso.date) else { continue }
                received.append(.init(thread: m["conversationId"] as? String ?? "", from: from.lowercased(), date: d))
            }
            next = page["@odata.nextLink"] as? String
        }
        let mine = Set(Self.accounts.map { $0.email.lowercased() })
        let list = FollowUp.open(sent.filter { !$0.isEvent }.map { m in
            FollowUp.Sent(id: m.id, thread: m.conversationID, subject: m.subject, text: MailBody.withoutSignature(m.text, name: NSFullUserName()), account: account.email,
                          to: zip(m.toNames, m.to).map { ($0, $1) }.filter { !mine.contains($0.1) }, date: m.date)
        }, received: received, mine: mine)
        waitingAt[account.email] = Date()
        waiting.removeAll { $0.account == account.email }
        waiting += list.prefix(12).map { s in
            let own = s.to.first.flatMap { toPerson[$0.email] } ?? []
            return FollowUp.conversation(s, source: "graph", own: own.isEmpty ? general : Array(own.suffix(30)), general: own.isEmpty)
        }
    }

    private func list(_ url: String, token: String, dateKey: String) async throws -> [Mail] {
        let obj = try await get(url, token: token)
        let iso = ISO8601DateFormatter()
        func addr(_ v: Any?) -> (String, String) {
            let e = (v as? [String: Any])?["emailAddress"] as? [String: Any]
            return ((e?["name"] as? String) ?? "", ((e?["address"] as? String) ?? "").lowercased())
        }
        let values: [[String: Any]] = (obj["value"] as? [[String: Any]]) ?? []
        return values.compactMap { (m: [String: Any]) -> Mail? in
            guard let id = m["id"] as? String else { return nil }
            let from = addr(m["from"])
            let body = ((m["body"] as? [String: Any])?["content"] as? String) ?? ""
            return Mail(id: id, conversationID: m["conversationId"] as? String ?? id, subject: m["subject"] as? String ?? "",
                        fromName: from.0, fromEmail: from.1,
                        to: ((m["toRecipients"] as? [Any]) ?? []).map { addr($0).1 },
                        toNames: ((m["toRecipients"] as? [Any]) ?? []).map { addr($0).0 },
                        cc: ((m["ccRecipients"] as? [Any]) ?? []).map { addr($0).1 },
                        date: (m[dateKey] as? String).flatMap(iso.date) ?? Date(),
                        text: String(MailBody.stripQuoted(body).prefix(4000)),
                        focused: (m["inferenceClassification"] as? String ?? "focused") == "focused",
                        isEvent: (m["@odata.type"] as? String ?? "").contains("eventMessage"),
                        raw: String(body.prefix(20000)))
        }
    }

    /// Personen, mit denen das Konto zuletzt Mails getauscht hat (für die Empfänger-Auswahl).
    func recentPeople() async -> [(name: String, email: String, account: String)] {
        var out: [(String, String, String)] = []
        var seen = Set<String>()
        for account in Self.accounts {
            guard let token = try? await accessToken(account.email),
                  let obj = try? await get("https://graph.microsoft.com/v1.0/me/people?$top=60&$select=displayName,scoredEmailAddresses", token: token)
            else { continue }
            for p in (obj["value"] as? [[String: Any]]) ?? [] {
                let name = p["displayName"] as? String ?? ""
                for e in (p["scoredEmailAddresses"] as? [[String: Any]]) ?? [] {
                    let mail = (e["address"] as? String ?? "").lowercased()
                    guard mail.contains("@"), seen.insert(mail).inserted else { continue }
                    out.append((name, mail, account.email))
                }
            }
        }
        return out
    }

    /// Eigene Mails an eine Adresse (für das Ton-Profil einer neuen Mail).
    func sentTo(_ email: String, account: String) async -> [String] {
        guard let token = try? await accessToken(account) else { return [] }
        let q = "https://graph.microsoft.com/v1.0/me/mailFolders/sentitems/messages?$top=15&$select=body,sentDateTime"
            + "&$search=%22to:\(email.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? email)%22"
        guard let obj = try? await get(q, token: token) else { return [] }
        let values: [[String: Any]] = (obj["value"] as? [[String: Any]]) ?? []
        let texts: [String] = values.compactMap { (m: [String: Any]) -> String? in
            ((m["body"] as? [String: Any])?["content"] as? String).map(MailBody.stripQuoted)
        }
        return texts.reversed()
    }

    // MARK: Senden

    /// Antwort im selben Verlauf (an alle, wenn weitere Empfänger dabei waren). Der zitierte Verlauf bleibt darunter.
    /// `recipients`: bei einer Nachfrage auf die eigene Mail, sonst ginge die Antwort an einen selbst.
    /// `draftOnly`: liegt danach fertig in den Entwürfen und wird nicht gesendet.
    func reply(to messageID: String, account: String, text: String, all: Bool, recipients: [String]? = nil, draftOnly: Bool = false) async throws {
        let token = try await accessToken(account)
        let base = "https://graph.microsoft.com/v1.0/me/messages/"
        let (_, data) = try await request("POST", base + messageID + (all ? "/createReplyAll" : "/createReply"), token: token, body: [:])
        guard let draft = try JSONSerialization.jsonObject(with: data) as? [String: Any], let draftID = draft["id"] as? String else {
            throw GraphError.badResponse
        }
        // Entwurf als HTML holen, eigenen Text oben einsetzen
        var req = URLRequest(url: URL(string: base + draftID + "?$select=body")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("outlook.body-content-type=\"html\"", forHTTPHeaderField: "Prefer")
        let (bodyData, _) = try await URLSession.shared.data(for: req)
        let html = (((try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any])?["body"] as? [String: Any])?["content"] as? String) ?? ""
        let mine = Self.html(text)
        let merged: String
        if let r = html.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            merged = html.replacingCharacters(in: r, with: String(html[r]) + mine)
        } else {
            merged = mine + html
        }
        var change: [String: Any] = ["body": ["contentType": "HTML", "content": merged]]
        if let recipients {
            change["toRecipients"] = recipients.map { ["emailAddress": ["address": $0]] }
            change["ccRecipients"] = [Any]()
        }
        _ = try await request("PATCH", base + draftID, token: token, body: change)
        if draftOnly { return }
        _ = try await request("POST", base + draftID + "/send", token: token, body: [:])
    }

    /// Neue Mail.
    func send(to: String, subject: String, text: String, account: String) async throws {
        let token = try await accessToken(account)
        let body: [String: Any] = ["message": [
            "subject": subject,
            "body": ["contentType": "HTML", "content": Self.html(text)],
            "toRecipients": [["emailAddress": ["address": to]]],
        ], "saveToSentItems": true]
        _ = try await request("POST", "https://graph.microsoft.com/v1.0/me/sendMail", token: token, body: body)
    }

    static func html(_ text: String) -> String {
        let esc = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
        return "<div style=\"font-family:Aptos,Calibri,Helvetica,sans-serif;font-size:11pt\">\(esc)</div><br>"
    }

    // MARK: Hilfen

    static func randomString(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return Data(bytes).base64URL
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Wartet einmal auf die Rückleitung des Browsers nach der Anmeldung (nur 127.0.0.1).
final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32

    init() throws {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0, listen(sock, 4) == 0 else { close(sock); throw GraphMail.GraphError.badResponse }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
        }
        fd = sock
        port = UInt16(bigEndian: bound.sin_port)
    }

    deinit { close(fd) }

    func waitForRedirect(timeout: TimeInterval) async throws -> [String: String] {
        let fd = self.fd
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                while true {
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { cont.resume(throwing: GraphMail.GraphError.cancelled); return }
                    let conn = accept(fd, nil, nil)
                    guard conn >= 0 else { continue }
                    var buf = [UInt8](repeating: 0, count: 16384)
                    let n = read(conn, &buf, buf.count)
                    let request = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
                    let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
                    let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    guard path.hasPrefix("/?") || path.hasPrefix("/?code") || path.contains("code=") || path.contains("error=") else {
                        let r = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        _ = r.withCString { write(conn, $0, strlen($0)) }
                        close(conn)
                        continue
                    }
                    let html = "<html><body style=\"font-family:-apple-system;padding:40px\"><h2>AttachBar is signed in.</h2><p>You can close this window.</p></body></html>"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    _ = resp.withCString { write(conn, $0, strlen($0)) }
                    close(conn)
                    var query: [String: String] = [:]
                    for item in URLComponents(string: "http://localhost" + path)?.queryItems ?? [] { query[item.name] = item.value }
                    cont.resume(returning: query)
                    return
                }
            }
        }
    }
}
