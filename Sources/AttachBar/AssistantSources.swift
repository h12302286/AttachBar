import AppKit
import EventKit
import Contacts
import PDFKit
import UniformTypeIdentifiers
import AttachBarCore

/// Fundstellen für den Schreibassistenten. Alles wird lokal gesucht; nur die wenigen besten
/// Ausschnitte gehen (wenn eingeschaltet) zusammen mit dem Satz an das Sprachmodell.

// MARK: - Kalender

final class CalendarSource: @unchecked Sendable {
    private let store = EKEventStore()
    private let lock = NSLock()
    private var cache: [EKEvent] = []
    private var cachedAt = Date.distantPast

    var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var remindersAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }
    var remindersNeedRequest: Bool { EKEventStore.authorizationStatus(for: .reminder) == .notDetermined }
    private var reminderCache: [EKReminder] = []
    private var remindersAt = Date.distantPast

    func requestReminders() async -> Bool {
        (try? await store.requestFullAccessToReminders()) ?? false
    }

    /// Offene Erinnerungen, die überfällig sind oder in den nächsten 7 Tagen fällig werden (5 min gecacht).
    func reminders() -> [EKReminder] {
        guard remindersAuthorized else { return [] }
        lock.lock()
        if Date().timeIntervalSince(remindersAt) < 300 { defer { lock.unlock() }; return reminderCache }
        lock.unlock()
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil,
                                                         ending: Date().addingTimeInterval(7 * 86400), calendars: nil)
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [EKReminder] = []
        store.fetchReminders(matching: pred) { list in result = list ?? []; sem.signal() }
        _ = sem.wait(timeout: .now() + 0.5)
        lock.lock(); reminderCache = result; remindersAt = Date(); lock.unlock()
        return result
    }

    func remindersText() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "EEE d.M. HH:mm"
        let lines = reminders().prefix(12).map { r -> String in
            let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " (fällig \(df.string(from: $0)))" } ?? ""
            return "- \(r.title ?? "Erinnerung")\(due)"
        }
        return lines.isEmpty ? "" : "Offene Erinnerungen:\n" + lines.joined(separator: "\n")
    }
    var needsRequest: Bool { EKEventStore.authorizationStatus(for: .event) == .notDetermined }

    /// Kalender, in die man schreiben kann: (Kennung, Name, Konto, Art).
    func writableCalendars() -> [(id: String, title: String, account: String, kind: String)] {
        guard isAuthorized else { return [] }
        return store.calendars(for: .event).filter(\.allowsContentModifications).map { c in
            let kind: String
            switch c.source?.sourceType {
            case .exchange: kind = "Exchange"
            case .calDAV: kind = "CalDAV"
            case .local: kind = "Lokal"
            case .subscribed: kind = "Abo"
            default: kind = "Andere"
            }
            return (c.calendarIdentifier, c.title, c.source?.title ?? "", kind)
        }
    }

    /// Termine je Kalender in den nächsten 14 Tagen und ob einer davon so heißt (Diagnose).
    func calendarStats(contains word: String) -> [String: (count: Int, hit: Bool)] {
        var out: [String: (count: Int, hit: Bool)] = [:]
        for e in events() where e.startDate > Date() && e.startDate < Date().addingTimeInterval(14 * 86400) {
            let id = e.calendar.calendarIdentifier
            let cur = out[id] ?? (0, false)
            out[id] = (cur.count + 1, cur.hit || (e.title ?? "").lowercased().contains(word))
        }
        return out
    }

    /// Kennungen der Termine, die AttachBar eingetragen hat.
    static var ownIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "attachbarEventIDs") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "attachbarEventIDs") }
    }

    /// Von AttachBar eingetragene Termine (auch ältere mit AttachBar-Notiz).
    func attachBarEvents() -> [EKEvent] {
        let ids = Set(Self.ownIDs)
        return events().filter { ids.contains($0.eventIdentifier ?? "") || ($0.notes ?? "").contains("von AttachBar") }
    }

    /// Von AttachBar eingetragene Termine in den Zielkalender verschieben und alte AttachBar-Notizen entfernen.
    /// Liefert die Anzahl geänderter Termine.
    func moveAttachBarEvents() -> Int {
        guard isAuthorized, let target = targetCalendar else { return 0 }
        var changed = 0
        for e in attachBarEvents() where e.startDate > Date().addingTimeInterval(-86400) {
            var dirty = false
            if (e.notes ?? "").contains("von AttachBar") { e.notes = nil; dirty = true }
            var newID = false
            if e.calendar.calendarIdentifier != target.calendarIdentifier {
                // In ein anderes Konto verschieben: neu anlegen und alten löschen (Exchange erlaubt kein Umhängen)
                let copy = EKEvent(eventStore: store)
                copy.title = e.title; copy.startDate = e.startDate; copy.endDate = e.endDate
                copy.location = e.location; copy.isAllDay = e.isAllDay; copy.calendar = target
                if (try? store.save(copy, span: .thisEvent, commit: true)) != nil {
                    try? store.remove(e, span: .thisEvent, commit: true)
                    Self.ownIDs = Self.ownIDs.filter { $0 != e.eventIdentifier } + [copy.eventIdentifier ?? ""]
                    newID = true
                    changed += 1
                }
            }
            if dirty, !newID, (try? store.save(e, span: .thisEvent, commit: true)) != nil { changed += 1 }
        }
        if changed > 0 { lock.lock(); cachedAt = .distantPast; lock.unlock() }
        return changed
    }

    /// Kurzbeschreibung der AttachBar-Termine (Diagnose: Titel, Zeit, Kalender).
    func attachBarEventsText() -> [String] {
        attachBarEvents().map { "\($0.title ?? "") · \($0.startDate.formatted(date: .abbreviated, time: .shortened)) · \($0.calendar.title) (\($0.calendar.source?.title ?? ""))" }
    }

    /// Gewählter Zielkalender (Einstellungen), sonst der Standardkalender von macOS.
    private var targetCalendar: EKCalendar? {
        if let id = UserDefaults.standard.string(forKey: "targetCalendarID"), !id.isEmpty,
           let c = store.calendar(withIdentifier: id), c.allowsContentModifications { return c }
        // Ohne Auswahl: privat vor Arbeit. Zuerst der Uni-Kalender, dann der private iCloud-Kalender, sonst macOS.
        let all = store.calendars(for: .event).filter(\.allowsContentModifications)
        let skip = ["birthday", "geburtstag", "holiday", "feiertag"]
        let usable = all.filter { c in !skip.contains { c.title.lowercased().contains($0) } }
        if let uni = usable.first(where: { Self.isAcademic($0.source?.title ?? "") }) { return uni }
        if let icloud = usable.first(where: { $0.source?.sourceType == .calDAV && ($0.source?.title ?? "").lowercased().contains("icloud") }) {
            return icloud
        }
        return store.defaultCalendarForNewEvents
    }

    static func isAcademic(_ account: String) -> Bool {
        let d = (account.split(separator: "@").last.map(String.init) ?? "").lowercased()
        return d.contains(".ac.") || d.hasSuffix(".edu") || d.hasPrefix("uni") || d.contains(".uni") || d.hasPrefix("s.")
            || d.contains("student") || d.contains("hochschule")
    }

    /// Name des Kalenders, in den neue Termine kommen.
    var defaultCalendarName: String {
        guard let c = targetCalendar else { return "" }
        let acc = c.source?.title ?? ""
        return acc.isEmpty ? c.title : "\(c.title) (\(acc))"
    }

    /// Termin in den Standardkalender eintragen. Liefert die Kennung des neuen Termins.
    /// Aufgabe aus einem Gespräch in Apples Erinnerungen, in die Standardliste.
    func addReminder(_ title: String, notes: String) throws {
        func fail(_ m: String) -> NSError { NSError(domain: "AttachBar", code: 3, userInfo: [NSLocalizedDescriptionKey: m]) }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            throw fail("Allow AttachBar in System Settings → Privacy & Security → Reminders.")
        }
        guard let list = store.defaultCalendarForNewReminders() else { throw fail("No default list set in Reminders") }
        let r = EKReminder(eventStore: store)
        r.title = title; r.notes = notes; r.calendar = list
        try store.save(r, commit: true)
    }

    func addEvent(title: String, start: Date, end: Date, location: String, notes: String) throws -> String {
        guard isAuthorized else { throw NSError(domain: "AttachBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "No calendar access"]) }
        guard let cal = targetCalendar else {
            throw NSError(domain: "AttachBar", code: 2, userInfo: [NSLocalizedDescriptionKey: "No default calendar set in Calendar"])
        }
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = end
        e.location = location.isEmpty ? nil : location
        // Keine Notiz im Termin: AttachBar merkt sich seine Termine selbst (für "rückgängig" und Umziehen)
        _ = notes
        e.calendar = cal
        try store.save(e, span: .thisEvent, commit: true)
        lock.lock(); cachedAt = .distantPast; lock.unlock()
        let id = e.eventIdentifier ?? ""
        if !id.isEmpty { Self.ownIDs = Array((Self.ownIDs + [id]).suffix(300)) }
        return id
    }

    /// Von AttachBar eingetragenen Termin wieder löschen ("rückgängig").
    func removeEvent(id: String) -> Bool {
        guard isAuthorized, let e = store.event(withIdentifier: id) else { return false }
        do { try store.remove(e, span: .thisEvent, commit: true) } catch { return false }
        lock.lock(); cachedAt = .distantPast; lock.unlock()
        return true
    }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    private func events() -> [EKEvent] {
        lock.lock(); defer { lock.unlock() }
        if Date().timeIntervalSince(cachedAt) > 300 {
            let start = Date().addingTimeInterval(-14 * 86400)
            let end = Date().addingTimeInterval(200 * 86400)
            let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            cache = store.events(matching: pred).sorted { $0.startDate < $1.startDate }
            cachedAt = Date()
        }
        return cache
    }

    /// Tagesplan heute, morgen und die Woche danach, mit Uhrzeiten von bis (für jede Anfrage).
    func agenda(now: Date = Date()) -> String {
        guard isAuthorized else { return "" }
        let from = Calendar.current.startOfDay(for: now)
        let to = from.addingTimeInterval(8 * 86400)
        let list = events().filter { $0.startDate < to && $0.endDate > from }.map {
            AgendaEvent(title: $0.title ?? "Termin", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay,
                        calendar: Self.label($0.calendar), location: $0.location ?? "")
        }
        return Agenda.text(list, now: now)
    }

    /// Termine als einfache Liste (für die Prüfung, ob ein Vorschlag in belegte Zeit fällt).
    func agendaEvents() -> [AgendaEvent] {
        guard isAuthorized else { return [] }
        return events().map {
            AgendaEvent(title: $0.title ?? "Termin", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay,
                        calendar: Self.label($0.calendar), location: $0.location ?? "")
        }
    }

    /// Belegt/frei an bestimmten Tagen (auch weiter weg, bis 90 Tage), z. B. "week of December 14th".
    func availability(days: [Date], now: Date = Date(), question: String = "") -> String {
        guard isAuthorized, !days.isEmpty else { return "" }
        let list = events().map {
            AgendaEvent(title: $0.title ?? "Termin", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay,
                        calendar: Self.label($0.calendar), location: $0.location ?? "")
        }
        return Agenda.availability(list, days: days, now: now, question: question)
    }

    /// Termine in einem Zeitraum für die Meeting-Vorbereitung (mit Teilnehmenden, ohne einen selbst).
    func meetings(from: Date, to: Date) -> [MeetingInfo] {
        guard isAuthorized else { return [] }
        return events().filter { $0.startDate < to && $0.endDate > from && $0.status != .canceled }.map(Self.meeting)
    }

    /// Frühere Termine mit gleichem Titel (Serien wie "Roadmap Sync"): Datum und Notizen.
    func previous(title: String, before: Date, days: Int = 60) -> [String] {
        guard isAuthorized, !title.isEmpty else { return [] }
        let since = before.addingTimeInterval(-Double(days) * 86400)
        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "d. MMM"
        return events().filter { ($0.title ?? "") == title && $0.startDate < before && $0.startDate > since }
            .suffix(5).map { e in
                let notes = (e.notes ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                return "- \(df.string(from: e.startDate))" + (notes.isEmpty ? "" : ": " + String(notes.prefix(300)))
            }
    }

    static func meeting(_ e: EKEvent) -> MeetingInfo {
        let people = (e.attendees ?? []).filter { !$0.isCurrentUser }.map { p -> MeetingInfo.Person in
            let mail = p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "").removingPercentEncoding ?? ""
            return .init(name: p.name ?? "", email: mail.contains("@") ? mail.lowercased() : "")
        }
        let id = (e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString) + "|" + String(Int(e.startDate.timeIntervalSince1970))
        var m = MeetingInfo(id: id, title: e.title ?? "Termin", start: e.startDate, end: e.endDate,
                            location: e.location ?? "", notes: e.notes ?? "", url: e.url?.absoluteString ?? "",
                            calendar: label(e.calendar), attendees: people, allDay: e.isAllDay)
        m.organizedByMe = e.organizer?.isCurrentUser ?? (e.attendees?.isEmpty ?? true)
        return m
    }

    /// Lesbarer Kalendername fürs Modell: Uni-Konten (z. B. …@student.uni.example) heißen "Uni", generische Namen
    /// wie "Kalender"/"Calendar" bekommen das Konto dazu. Die Adresse selbst wird nicht gesendet.
    static func label(_ c: EKCalendar?) -> String {
        guard let c else { return "" }
        let source = c.source?.title ?? ""
        let domain = source.contains("@") ? String(source.split(separator: "@").last ?? "") : ""
        let d = domain.lowercased()
        let academic = d.contains(".ac.") || d.hasSuffix(".edu") || d.hasPrefix("uni") || d.contains(".uni")
            || d.contains("student") || d.contains("hochschule") || d.hasPrefix("s.") || d.hasPrefix("stud.")
        if academic { return c.title.lowercased().contains("feiertag") || c.title.lowercased().contains("geburtstag") ? c.title : "Uni" }
        let generic = ["kalender", "calendar", "default"].contains(c.title.lowercased())
        guard generic else { return c.title }
        if !domain.isEmpty { return "\(c.title) (\(domain))" }
        if source == "Exchange" { return "Outlook" }
        return c.title
    }

    /// Ältere oder spätere Termine, die zum Text passen (der Tagesplan deckt die nächsten Tage schon ab).
    func search(terms: [String], names: [String]) -> [AssistantSnippet] {
        guard isAuthorized, !(terms.isEmpty && names.isEmpty) else { return [] }
        let lowerNames = names.map { KeywordIntentClassifier.normalize($0) }
        let todayStart = Calendar.current.startOfDay(for: Date())
        let soonEnd = todayStart.addingTimeInterval(8 * 86400)
        var matched: [AssistantSnippet] = []
        for (i, ev) in events().enumerated() {
            if ev.startDate >= todayStart && ev.startDate < soonEnd { continue }
            let attendees = (ev.attendees ?? []).compactMap(\.name)
            let hay = [ev.title ?? "", ev.location ?? "", ev.notes ?? "", attendees.joined(separator: " "),
                       ev.url?.absoluteString ?? ""].joined(separator: " ")
            var score = AssistantText.score(hay, terms: terms)
            let hayNorm = KeywordIntentClassifier.normalize(hay)
            score += Double(lowerNames.filter { hayNorm.contains($0) }.count) * 1.5
            guard score > 0 else { continue }
            var details: [String] = []
            if let loc = ev.location, !loc.isEmpty { details.append("Ort: \(loc)") }
            if !attendees.isEmpty { details.append("Teilnehmer: \(attendees.prefix(8).joined(separator: ", "))") }
            if let url = ev.url { details.append("Link: \(url.absoluteString)") }
            if let notes = ev.notes, !notes.isEmpty {
                details.append("Notizen: " + AssistantText.excerpt(notes, terms: terms, radius: 140, maxLength: 360))
            }
            matched.append(AssistantSnippet(id: "e\(i)", kind: .event, title: ev.title ?? "Termin",
                                            text: details.joined(separator: "\n"), date: ev.startDate, score: score))
        }
        matched.sort { $0.score > $1.score }
        return Array(matched.prefix(4))
    }
}

// MARK: - Kontakte

final class ContactsSource: @unchecked Sendable {
    private let store = CNContactStore()
    private let lock = NSLock()
    private var cache: [CNContact] = []
    private var cachedAt = Date.distantPast

    var isAuthorized: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }
    var needsRequest: Bool { CNContactStore.authorizationStatus(for: .contacts) == .notDetermined }

    func requestAccess() async -> Bool {
        (try? await store.requestAccess(for: .contacts)) ?? false
    }

    private func contacts() -> [CNContact] {
        lock.lock(); defer { lock.unlock() }
        if Date().timeIntervalSince(cachedAt) > 600 {
            let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                                           CNContactJobTitleKey, CNContactEmailAddressesKey, CNContactPhoneNumbersKey]
                .map { $0 as CNKeyDescriptor }
            var list: [CNContact] = []
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in list.append(c) }
            cache = list
            cachedAt = Date()
        }
        return cache
    }

    /// Alle Kontakte mit E-Mail-Adresse (für das Adressbuch).
    func addressEntries() -> [AddressBook.Entry] {
        guard isAuthorized else { return [] }
        return contacts().flatMap { c -> [AddressBook.Entry] in
            let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            return c.emailAddresses.map { AddressBook.Entry(name: name, email: $0.value as String, inContacts: true) }
        }
    }

    func search(names: [String]) -> [AssistantSnippet] {
        guard isAuthorized, !names.isEmpty else { return [] }
        let wanted = Set(names.map { KeywordIntentClassifier.normalize($0) })
        var out: [AssistantSnippet] = []
        for (i, c) in contacts().enumerated() {
            let given = KeywordIntentClassifier.normalize(c.givenName)
            let family = KeywordIntentClassifier.normalize(c.familyName)
            let hits = [given, family].filter { !$0.isEmpty && wanted.contains($0) }.count
            guard hits > 0 else { continue }
            let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            var details: [String] = []
            if !c.organizationName.isEmpty { details.append("Firma: \(c.organizationName)" + (c.jobTitle.isEmpty ? "" : " (\(c.jobTitle))")) }
            if let mail = c.emailAddresses.first?.value as String? { details.append("E-Mail: \(mail)") }
            if let phone = c.phoneNumbers.first?.value.stringValue { details.append("Telefon: \(phone)") }
            out.append(AssistantSnippet(id: "c\(i)", kind: .contact, title: full, text: details.joined(separator: "\n"),
                                        score: Double(hits) * 1.5))
            if out.count >= 6 { break }
        }
        return out.sorted { $0.score > $1.score }.prefix(3).map { $0 }
    }
}

// MARK: - Dateien und Apple Mail (Spotlight + Textauszug)

enum DocumentSource {
    static let documentTypes = ["com.adobe.pdf", "public.composite-content", "public.text", "public.presentation",
                                "public.spreadsheet", "com.apple.iwork.pages.sffpages", "com.apple.iwork.keynote.sffkey"]

    /// Sucht Dokumente bzw. Mails, die Suchbegriffe enthalten, und schneidet die passenden Stellen aus.
    static func search(terms: [String], files: Bool, mail: Bool, exclude: [String], deadline: TimeInterval = 0.7) -> [AssistantSnippet] {
        guard !terms.isEmpty else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let start = Date()
        // Dateinamen (jedes Alter), Dateiinhalt (letztes Jahr) und Mails gleichzeitig suchen
        let lock = NSLock()
        nonisolated(unsafe) var hits: [SpotlightSearch.Hit] = []
        nonisolated(unsafe) var mails: [AssistantSnippet] = []
        // Bei vielen Suchbegriffen müssen mindestens zwei passen, sonst ist es Zufall ("screen" in "screening").
        let minScore: Double = terms.count >= 3 ? 2 : 1
        DispatchQueue.concurrentPerform(iterations: 3) { i in
            var found: [SpotlightSearch.Hit] = []
            switch i {
            case 0 where files:
                found = SpotlightSearch.names(terms: terms, types: documentTypes, root: home, exclude: exclude)
            case 1 where files:
                found = SpotlightSearch.matching(terms: terms, types: documentTypes, days: 365, root: home,
                                                 exclude: exclude, limit: 25)
            case 2 where mail:
                // Apple Mail über die eigene Datenbank (Spotlight kennt Mails oft nicht), mit den passenden Links
                var list: [AssistantSnippet] = []
                for (j, h) in MailIndex.shared.search(terms: terms, need: Int(minScore), limit: 8).enumerated() {
                    if Date().timeIntervalSince(start) > deadline { break }
                    guard let f = h.file else { continue }
                    let doc = MailText.read(f)
                    let body = doc.body ?? ""
                    let score = AssistantText.score(doc.title + " " + body, terms: terms)
                    guard score >= minScore else { continue }
                    var text = AssistantText.excerpt(body, terms: terms, radius: 150, maxLength: 420)
                    let raw = (try? FileHandle(forReadingFrom: f).read(upToCount: 300_000)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                    let links = MailLinks.extract(raw).filter { l in terms.contains { LinkSuggest.bare(l).contains($0.lowercased()) } }
                    if !links.isEmpty { text += "\nLinks: " + links.prefix(3).joined(separator: " ") }
                    list.append(AssistantSnippet(id: "m\(j)", kind: .mail, title: doc.title, text: text, date: h.date, score: score))
                }
                lock.lock(); mails = list; lock.unlock()
            default: break
            }
            lock.lock(); hits += found; lock.unlock()
        }
        // Doppelte entfernen; Treffer im Namen zuerst, dann die neuesten
        var seen = Set<String>()
        let ranked = hits.filter { seen.insert($0.url.path).inserted }.map { hit -> (SpotlightSearch.Hit, Double) in
            (hit, AssistantText.score(hit.url.deletingPathExtension().lastPathComponent, terms: terms))
        }.sorted { ($0.1, $0.0.modified) > ($1.1, $1.0.modified) }

        var out: [AssistantSnippet] = mails
        for (i, (hit, nameScore)) in ranked.prefix(16).enumerated() {
            if Date().timeIntervalSince(start) > deadline { break }
            let isMail = hit.url.pathExtension == "emlx"
            let doc = isMail ? MailText.read(hit.url) : (title: hit.url.lastPathComponent, body: TextExtractor.text(hit.url))
            let body = doc.body ?? ""
            let score = max(nameScore, AssistantText.score(doc.title + " " + body, terms: terms))
            guard score >= minScore else { continue }
            out.append(AssistantSnippet(
                id: (isMail ? "m" : "f") + "\(i)", kind: isMail ? .mail : .file, title: doc.title,
                text: AssistantText.excerpt(body, terms: terms, radius: 150, maxLength: 420),
                date: hit.modified, fileURL: isMail ? nil : hit.url, score: score))
        }
        return out.sorted { $0.score > $1.score }.prefix(4).map { $0 }
    }
}

/// Text aus Dokumenten ziehen (PDF, Word, RTF, HTML, Text). Höchstens die ersten ~60.000 Zeichen.
enum TextExtractor {
    static func text(_ url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return nil }
            var s = ""
            for i in 0..<min(doc.pageCount, 10) {
                s += (doc.page(at: i)?.string ?? "") + "\n"
                if s.count > 60_000 { break }
            }
            return s
        }
        if ["txt", "md", "markdown", "csv", "json", "tex"].contains(ext) {
            guard let d = try? FileHandle(forReadingFrom: url).read(upToCount: 120_000) else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        if ["docx", "doc", "rtf", "rtfd", "html", "htm", "odt", "webarchive"].contains(ext) {
            let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string
            return s.map { String($0.prefix(60_000)) }
        }
        return nil   // Keynote, Pages, Excel …: nur der Dateiname zählt
    }
}

/// Liest Betreff, Absender und Text einer Apple-Mail-Datei (.emlx). Braucht ggf. "Festplattenvollzugriff".
enum MailText {
    static func read(_ url: URL) -> (title: String, body: String?) {
        guard let data = try? FileHandle(forReadingFrom: url).read(upToCount: 200_000) else {
            return (url.deletingPathExtension().lastPathComponent, nil)
        }
        var raw = String(decoding: data, as: UTF8.self)
        if let nl = raw.firstIndex(of: "\n") { raw = String(raw[raw.index(after: nl)...]) }   // Längenzeile
        let parts = raw.components(separatedBy: "\n\n")
        let headers = parts.first ?? ""
        func header(_ name: String) -> String? {
            headers.components(separatedBy: "\n").first { $0.lowercased().hasPrefix(name.lowercased() + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        let subject = decodeMIMEHeader(header("Subject") ?? "Mail")
        let from = decodeMIMEHeader(header("From") ?? "")
        var body = raw.range(of: "content-transfer-encoding:", options: .caseInsensitive) != nil
            ? MIMEParts.decode(raw) : parts.dropFirst().joined(separator: "\n\n")
        body = body.replacingOccurrences(of: "(?s)<style[^>]*>.*?</style>", with: " ", options: [.regularExpression, .caseInsensitive])
        body = body.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        body = body.replacingOccurrences(of: "=\r\n", with: "").replacingOccurrences(of: "=\n", with: "")
        body = body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        body = body.replacingOccurrences(of: "=C3=A4", with: "ä").replacingOccurrences(of: "=C3=B6", with: "ö")
            .replacingOccurrences(of: "=C3=BC", with: "ü").replacingOccurrences(of: "=C3=9F", with: "ß")
            .replacingOccurrences(of: "=20", with: " ")
        return ("\(subject)" + (from.isEmpty ? "" : " (von \(from))"), "Betreff: \(subject)\n" + String(body.prefix(60_000)))
    }

    /// =?UTF-8?Q?…?= bzw. =?UTF-8?B?…?= in Kopfzeilen dekodieren.
    static func decodeMIMEHeader(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let pattern = "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?="
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let out = NSMutableString(string: s)
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let enc = ns.substring(with: m.range(at: 2)).uppercased()
            let txt = ns.substring(with: m.range(at: 3))
            var decoded: String?
            if enc == "B" {
                decoded = Data(base64Encoded: txt).map { String(decoding: $0, as: UTF8.self) }
            } else {
                var bytes: [UInt8] = []
                var i = txt.startIndex
                while i < txt.endIndex {
                    let c = txt[i]
                    if c == "=", let j = txt.index(i, offsetBy: 3, limitedBy: txt.endIndex),
                       let b = UInt8(txt[txt.index(after: i)..<j], radix: 16) {
                        bytes.append(b); i = j; continue
                    }
                    bytes.append(c == "_" ? 0x20 : (c.asciiValue ?? 0x3F))
                    i = txt.index(after: i)
                }
                decoded = String(decoding: bytes, as: UTF8.self)
            }
            if let decoded { out.replaceCharacters(in: m.range, with: decoded) }
        }
        return out as String
    }
}

enum AssistantDebug {
    static func run(_ text: String) -> Never {
        let rules = RulesConfig.defaults
        let terms = AssistantText.terms(text, rules: rules)
        let names = AssistantText.nameCandidates(text)
        print("Begriffe:", terms, "Namen:", names)
        let t0 = Date()
        let cal = CalendarSource()
        let con = ContactsSource()
        print("Kalender-Zugriff:", cal.isAuthorized, "Kontakte-Zugriff:", con.isAuthorized)
        var snippets = cal.search(terms: terms, names: names) + con.search(names: names)
        snippets += DocumentSource.search(terms: terms, files: true, mail: true, exclude: rules.spotlight.excludePathContains)
        snippets.sort { $0.score > $1.score }
        print("Dauer:", Int(Date().timeIntervalSince(t0) * 1000), "ms")
        for s in snippets.prefix(8) {
            print("[\(s.id)] \(s.kindLabel) · \(s.title) · score \(s.score)")
            print("    " + s.text.prefix(220).replacingOccurrences(of: "\n", with: " | "))
        }
        exit(0)
    }
}

/// Diagnose: AttachBar --complete-debug "Text" führt die echte Vervollständigung einmal aus (Kalender + Modell)
/// und gibt Kalenderplan, Vorschlag und Dauer im Terminal aus. Nichts wird gespeichert.
enum CompletionDebug {
    static func run(_ texts: [String]) -> Never {
        let d = UserDefaults.standard
        let provider = d.string(forKey: "assistantProvider") ?? "gemini"
        let llm: AssistantLLM?
        if provider == "vertex", let k = Keychain.get("google-api-key"), !k.isEmpty {
            llm = GeminiClient.raced(apiKey: k, model: d.string(forKey: "geminiModel") ?? GeminiClient.defaultModel, vertex: true)
        } else if provider == "claude", let k = Keychain.get("anthropic-api-key"), !k.isEmpty {
            llm = ClaudeTextClient(apiKey: k, model: d.string(forKey: "claudeModel") ?? "claude-haiku-5-5")
        } else if let k = Keychain.get("google-api-key"), !k.isEmpty {
            llm = GeminiClient.raced(apiKey: k, model: GeminiClient.defaultModel)
        } else { llm = nil }

        let cal = CalendarSource()
        let st = EKEventStore.authorizationStatus(for: .event)
        print("Kalender-Zugriff:", cal.isAuthorized, "Status:", st.rawValue)
        if st == .notDetermined {
            let s2 = DispatchSemaphore(value: 0)
            Task.detached { print("Anfrage:", await cal.requestAccess()); s2.signal() }
            s2.wait()
        }
        for c in EKEventStore().calendars(for: .event) {
            print("Kalender: \(c.title) · Konto: \(c.source.title) (Typ \(c.source.sourceType.rawValue))")
        }
        let agenda = cal.agenda()
        print("--- Kalender ---\n" + (agenda.isEmpty ? "(leer)" : agenda) + "\n---")
        guard let llm else { print("Kein API-Schlüssel gespeichert"); exit(1) }

        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            for text in texts {
                let t0 = Date()
                let user = CompletionPrompt.user(text: text, app: "Nachrichten", window: "", agenda: AssistantText.isAboutSchedule(text) ? agenda : "", context: [])
                do {
                    let raw = try await llm.complete(system: CompletionPrompt.system, user: user,
                                                     schema: LLMSchemas.completion, maxTokens: 80)
                    let sent = AssistantText.isAboutSchedule(text) ? agenda : ""
                    let parsed = CompletionPrompt.parse(raw, after: text)
                    let c = parsed.map { CompletionPrompt.isGrounded($0, text: text, agenda: sent) ? $0 : "(verworfen: \($0))" }
                        ?? "(kein Vorschlag)"
                    print("[\(Int(Date().timeIntervalSince(t0) * 1000)) ms] \(text)⟨\(c)⟩")
                } catch {
                    print("Fehler: \(error.localizedDescription)")
                }
            }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }
}

/// Diagnose: AttachBar --llm-bench misst, welche Gemini-Modelle für kurze Vervollständigungen am schnellsten sind.
enum LLMBench {
    static func run() -> Never {
        guard let key = Keychain.get("google-api-key"), !key.isEmpty else { print("Kein Google-Schlüssel"); exit(1) }
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            var names: [String] = []
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = json["models"] as? [[String: Any]] {
                names = models.compactMap { m -> String? in
                    guard let n = m["name"] as? String, n.contains("flash"),
                          (m["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true,
                          !n.contains("image"), !n.contains("tts"), !n.contains("audio"), !n.contains("live") else { return nil }
                    return String(n.dropFirst("models/".count))
                }
            }
            print("Modelle:", names.joined(separator: ", "))
            let text = "Ich habe Uni bis"
            let user = CompletionPrompt.user(text: text, app: "Nachrichten", window: "",
                                             agenda: "Heute: 10:00–16:15 Vorlesung · Kalender: Uni", context: [])
            for name in names.prefix(12) {
                for level in ["minimal", nil] as [String?] {
                    var times: [Int] = []
                    var out = ""
                    for _ in 0..<3 {
                        var gen: [String: Any] = ["responseMimeType": "application/json", "maxOutputTokens": 80]
                        if let level { gen["thinkingConfig"] = ["thinkingLevel": level] }
                        let body: [String: Any] = ["systemInstruction": ["parts": [["text": CompletionPrompt.system]]],
                                                   "contents": [["role": "user", "parts": [["text": user]]]],
                                                   "generationConfig": gen]
                        var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!)
                        r.httpMethod = "POST"; r.timeoutInterval = 15
                        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
                        let t0 = Date()
                        guard let (data, resp) = try? await URLSession.shared.data(for: r) else { out = "Netzfehler"; break }
                        times.append(Int(Date().timeIntervalSince(t0) * 1000))
                        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                        if (resp as? HTTPURLResponse)?.statusCode != 200 {
                            out = "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0): " + String((((json?["error"] as? [String: Any])?["message"] as? String) ?? "").prefix(90))
                            break
                        }
                        let parts = ((json?["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
                        let usage = json?["usageMetadata"] as? [String: Any]
                        out = ((parts ?? []).compactMap { $0["text"] as? String }.joined())
                            + " | in \(usage?["promptTokenCount"] ?? "?") denk \(usage?["thoughtsTokenCount"] ?? 0)"
                    }
                    print("\(name) [\(level ?? "standard")]: \(times) ms → \(out)")
                }
            }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }
}


/// Diagnose: AttachBar --eval <completions.json> prüft die Vervollständigung gegen feste Testfälle
/// (fester Kalender, feste Uhrzeit) mit dem eingestellten Modell. Gibt je Fall ✔/✘ und eine Bilanz aus.
enum CompletionEvalRunner {
    static func run(_ path: String) -> Never {
        guard let file = try? CompletionEvalFile.load(URL(fileURLWithPath: path)) else { print("Datei nicht lesbar"); exit(1) }
        let d = UserDefaults.standard
        let provider = d.string(forKey: "assistantProvider") ?? "gemini"
        let apple = CommandLine.arguments.contains("--apple") ? AppleIntelligence.make() : nil
        let key = Keychain.get("google-api-key") ?? ""
        guard apple != nil || !key.isEmpty else { print("Kein Google-Schlüssel"); exit(1) }
        let llm: AssistantLLM = apple ?? GeminiClient.raced(apiKey: key, model: d.string(forKey: "geminiModel") ?? GeminiClient.defaultModel,
                                                            vertex: provider == "vertex")
        let agenda = Agenda.text(file.agendaEvents, now: file.now)
        let smart: AssistantLLM = apple ?? GeminiClient.smart(apiKey: key, vertex: provider == "vertex")
        let useSmart = CommandLine.arguments.contains("--smart")
        let fastOnly = CommandLine.arguments.contains("--fast-only")
        nonisolated(unsafe) var done = false
        Task.detached {
            let results = await withTaskGroup(of: (Int, String?, Int, String?).self) { group in
                var out: [(Int, String?, Int, String?)] = []
                var next = 0
                func add(_ i: Int) {
                    let c = file.cases[i]
                    group.addTask {
                        let screen = c.screen ?? ""
                        let recent = file.recentText(c)
                        let events = file.agendaEvents
                        let t0 = Date()
                        func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
                        do {
                            switch c.mode {
                            case "reply":
                                guard let last = ReplyPrompt.lastMessage(in: screen) else { return (i, nil, ms(), nil) }
                                guard case let .incoming(sig) = last else {
                                    if case .own = last { return (i, nil, ms(), nil) }
                                    if case let .unknown(u) = last { _ = u }
                                    return (i, nil, ms(), nil)
                                }
                                let days = DateMentions.days(in: sig, now: file.now)
                                let ag = [agenda, Agenda.availability(events, days: days, now: file.now, question: sig)].filter { !$0.isEmpty }.joined(separator: "\n")
                                let mem = file.recall(c, query: sig)
                                let user = ReplyPrompt.user(app: "WhatsApp", window: "", screen: screen, last: sig, agenda: ag,
                                                            recent: recent, memory: mem.text, context: [], now: file.now, small: smart.isSmall)
                                let raw = try await smart.complete(system: ReplyPrompt.system, user: user, schema: LLMSchemas.completion, maxTokens: 200)
                                var r = ReplyPrompt.parse(raw)
                                if let x = r, !ReplyPrompt.isGrounded(x, known: screen + " " + ag + " " + recent + " " + mem.text, freeTimes: ag.contains("Verfügbarkeit")) { r = nil }
                                return (i, r, ms(), nil)
                            case "mail":
                                let before = c.before ?? "", original = MailPrompt.original(c.after ?? "")
                                let days = DateMentions.days(in: original, now: file.now)
                                let avail = Agenda.availability(events, days: days, now: file.now)
                                let user = MailPrompt.user(app: "Outlook", window: "", before: before, original: original,
                                                           availability: avail, agenda: "", recent: recent, name: "Alex Berger", now: file.now, small: smart.isSmall)
                                let raw = try await smart.complete(system: MailPrompt.system, user: user, schema: LLMSchemas.completion, maxTokens: 600)
                                var r = MailPrompt.parse(raw, before: before)
                                if let x = r, !ReplyPrompt.isGrounded(x, known: [original, avail, recent, before, "2026"].joined(separator: " "), freeTimes: !avail.isEmpty) {
                                    return (i, nil, ms(), "ℹ︎Filter: \(x.replacingOccurrences(of: "\n", with: " ⏎ "))")
                                }
                                r = r?.replacingOccurrences(of: "\n", with: " ⏎ ")
                                return (i, r, ms(), nil)
                            default:
                                // Wie in der App: Adresse für "Name: " sofort aus dem Adressbuch, ohne Modell
                                let book = file.addressBook.merging(AddressBook.scan((c.after ?? "") + "\n" + c.text))
                                if let a = book.completion(for: c.text) { return (i, a.text, ms(), nil) }
                                // Wie worthCompleting in der App: fertiger Satz -> keine Anfrage
                                if CompletionPrompt.isFinished(c.text) { return (i, nil, ms(), nil) }
                                // Wie in der App: Terminals, Code und Code-Editoren auslassen
                                if CodeContext.shouldSkip(text: c.text, app: c.app) { return (i, nil, ms(), nil) }
                                let names = AssistantText.nameCandidates(c.text)
                                let contacts = file.contactSnippets(names: names)
                                let knownMails = Set(contacts.map(\.text))
                                let context = contacts + book.snippets(names: names).filter { s in !knownMails.contains { $0.contains(s.text) } }
                                let contextText = context.map { $0.title + " " + $0.text }.joined(separator: " ")
                                let wants = AssistantText.wantsCalendar(text: c.text, screen: screen)
                                var ag = wants ? agenda : ""
                                let isMail = c.app.map { $0.contains("Outlook") || $0.contains("Mail") } ?? false
                                let days = SchedulePlan.days(for: c.text, aboutSchedule: wants, now: file.now)
                                if !days.isEmpty, wants || AssistantText.isPersonal(c.text) {
                                    ag += (ag.isEmpty ? "" : "\n") + Agenda.availability(events, days: days, now: file.now, question: c.text)
                                }
                                let named = Agenda.mentionedText(Agenda.mentioned(events, in: c.text, now: file.now), now: file.now)
                                if !named.isEmpty { ag += (ag.isEmpty ? "" : "\n") + named }
                                let dates = DateMath.promptLine(DateMath.resolve(c.text, now: file.now))
                                let mem = file.recall(c, query: c.text)
                                let user = CompletionPrompt.user(text: c.text, app: c.app ?? (c.field == nil ? "WhatsApp" : "Microsoft Word"), window: "",
                                                                 field: c.field ?? "", agenda: ag,
                                                                 screen: screen, recent: recent, memory: mem.text, examples: mem.examples,
                                                                 dates: dates, context: context, mail: isMail, now: file.now, small: llm.isSmall)
                                let raws = try await (useSmart ? smart : llm).completeMany(system: CompletionPrompt.system, user: user,
                                    schema: LLMSchemas.completion, maxTokens: isMail ? 140 : 80,
                                    count: fastOnly || !(!ag.isEmpty || !dates.isEmpty || AssistantText.isPersonal(c.text) || !recent.isEmpty || !(c.memory ?? []).isEmpty) ? 1 : 3)
                                let lexicon = await MainActor.run { WordCompleter.lexicon(from: [agenda, screen, recent, file.recall(c, query: c.text).text] + context.map(\.title)) }
                                var parsedAll: [String?] = [], checkedAll: [String?] = []
                                for r in raws {
                                    let p = CompletionPrompt.parse(r, after: c.text)
                                    let f = await MainActor.run { WordCompleter.fix(p, text: c.text, lexicon: lexicon) }
                                    parsedAll.append(p)
                                    checkedAll.append(f.flatMap { CompletionPrompt.grounded($0, text: c.text, agenda: ag, extra: screen + " " + recent + " " + mem.text + " " + dates + " " + contextText) }
                                        .flatMap { Agenda.conflicts($0, context: c.text, events: events, now: file.now) ? nil : $0 }
                                        .flatMap { CompletionPrompt.fitsForm($0, CompletionPrompt.form(of: c.text)) ? (isMail ? CompletionPrompt.tidyMail($0) : $0) : nil })
                                }
                                let ok = CompletionPrompt.pick(raw: parsedAll, checked: checkedAll, evidence: ag + " " + dates + " " + CompletionPrompt.withoutAges(recent) + " " + mem.text)
                                let parsed = parsedAll.first ?? nil, fixed = ok
                                let note: String? = parsed == nil && checkedAll.count < 2 ? nil
                                    : "Kandidaten: " + zip(parsedAll, checkedAll).map { p, c in c ?? "✗\(p ?? "∅")" }.joined(separator: " | ")
                                return (i, ok, ms(), note.map { "ℹ︎" + $0 })
                            }
                        } catch {
                            return (i, nil, ms(), error.localizedDescription)
                        }
                    }
                }
                while next < min(llm.isSmall ? 1 : 4, file.cases.count) { add(next); next += 1 }
                for await r in group {
                    out.append(r)
                    if next < file.cases.count { add(next); next += 1 }
                }
                return out.sorted { $0.0 < $1.0 }
            }
            var passed = 0
            var byCat: [String: (Int, Int)] = [:]
            var times: [Int] = []
            for (i, completion, ms, err) in results {
                let c = file.cases[i]
                let info = err?.hasPrefix("ℹ︎") == true ? err : nil
                let fail = (info == nil ? err.map { "Fehler: \($0)" } : nil) ?? c.failure(completion)
                if fail == nil { passed += 1 }
                times.append(ms)
                let b = byCat[c.cat] ?? (0, 0)
                byCat[c.cat] = (b.0 + (fail == nil ? 1 : 0), b.1 + 1)
                print("\(fail == nil ? "✔" : "✘") [\(c.cat)] \(c.text)⟨\(completion ?? "")⟩\(fail.map { "  ← \($0)" } ?? "")  \(ms) ms\(info.map { "  (\($0.dropFirst(1)))" } ?? "")")
            }
            print("\nBestanden: \(passed)/\(file.cases.count)")
            for (cat, (p, n)) in byCat.sorted(by: { $0.key < $1.key }) { print("  \(cat): \(p)/\(n)") }
            let sorted = times.sorted()
            print("Dauer Median \(sorted[sorted.count / 2]) ms, langsamste \(sorted.last ?? 0) ms")
            done = true
        }
        // Hauptschleife laufen lassen: das Wörterbuch (NSSpellChecker) arbeitet auf dem Hauptthread
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        exit(0)
    }
}

/// Diagnose: AttachBar --reply-eval <replies.json> erzeugt Antwortvorschläge wie die Nachrichten-Zentrale (gleiches
/// Modell, gleicher Prompt, gleiche Filter) für erfundene Unterhaltungen und prüft den Ton (du/Sie, Begrüßung, Schluss,
/// Länge, Emojis, Kleinschreibung, Sprache). Es wird nichts gesendet.
enum ReplyEvalRunner {
    static func run(_ path: String) -> Never {
        let file: ReplyEvalFile
        do { file = try ReplyEvalFile.load(URL(fileURLWithPath: path)) } catch { print("Datei nicht lesbar: \(error)"); exit(1) }
        let d = UserDefaults.standard
        let provider = d.string(forKey: "assistantProvider") ?? "gemini"
        let apple = CommandLine.arguments.contains("--apple") ? AppleIntelligence.make() : nil
        let key = Keychain.get("google-api-key") ?? ""
        guard apple != nil || !key.isEmpty else { print("Kein Google-Schlüssel"); exit(1) }
        let llm: AssistantLLM = apple ?? GeminiClient.smart(apiKey: key, vertex: provider == "vertex")
        let events = file.agendaEvents
        nonisolated(unsafe) var done = false
        Task.detached {
            let results = await withTaskGroup(of: (Int, [InboxPrompt.Suggestion], Int).self) { group in
                var out: [(Int, [InboxPrompt.Suggestion], Int)] = []
                var next = 0
                func add(_ i: Int) {
                    let c = file.cases[i]
                    group.addTask {
                        let conv = file.conversation(c)
                        let t0 = Date()
                        let tone = ToneProfile.build(for: conv)
                        let question = conv.unanswered.map(\.text).joined(separator: "\n")
                        var days = DateMentions.days(in: question, now: file.now)
                        if days.isEmpty, Agenda.isOffer(question) { days = DateMentions.workdays(from: file.now, count: 5) }
                        let agenda = events.isEmpty ? "" : Agenda.text(events, now: file.now)
                        let availability = events.isEmpty ? "" : Agenda.availability(events, days: days, now: file.now, question: question)
                        let user = InboxPrompt.user(conv, tone: tone, myName: file.myName, agenda: agenda, availability: availability,
                                                    memory: "", now: file.now, small: llm.isSmall, notes: c.notes ?? "")
                        let raw = try? await llm.complete(system: c.notes == nil ? InboxPrompt.system : MailNotes.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
                        var parsed = raw.map { InboxPrompt.finish($0, conversation: conv, tone: tone, myName: file.myName) } ?? []
                        if let lang = InboxPrompt.replyLanguage(conv), !parsed.isEmpty {
                            var ok = InboxPrompt.inLanguage(parsed, lang)
                            if ok.isEmpty {
                                let again = try? await llm.complete(system: InboxPrompt.system, user: user + "\n" + InboxPrompt.languageRetry(lang),
                                                                    schema: InboxPrompt.schema, maxTokens: 1500)
                                ok = InboxPrompt.inLanguage(again.map { InboxPrompt.finish($0, conversation: conv, tone: tone, myName: file.myName) } ?? [], lang)
                            }
                            if !ok.isEmpty { parsed = ok }
                        }
                        parsed = parsed.filter { !Agenda.conflicts($0.text, context: question, events: events, now: file.now) }
                        return (i, parsed, Int(Date().timeIntervalSince(t0) * 1000))
                    }
                }
                while next < min(llm.isSmall ? 1 : 4, file.cases.count) { add(next); next += 1 }
                for await r in group {
                    out.append(r)
                    if next < file.cases.count { add(next); next += 1 }
                }
                return out.sorted { $0.0 < $1.0 }
            }
            var passed = 0, suggestionsOK = 0, suggestionsAll = 0
            var byCat: [String: (Int, Int)] = [:]
            var byCheck: [String: Int] = [:]
            var times: [Int] = []
            for (i, s, ms) in results {
                let c = file.cases[i]
                let texts = c.notes == nil ? s.map(\.text) : Array(s.map(\.text).prefix(1))
                let fails = file.failures(texts, c.expect)
                for t in texts { suggestionsAll += 1; if file.check(t, c.expect).isEmpty { suggestionsOK += 1 } }
                if fails.isEmpty { passed += 1 }
                for f in fails { byCheck[f.split(separator: " ").prefix(2).joined(separator: " "), default: 0] += 1 }
                times.append(ms)
                let b = byCat[c.cat] ?? (0, 0)
                byCat[c.cat] = (b.0 + (fails.isEmpty ? 1 : 0), b.1 + 1)
                print("\(fails.isEmpty ? "✔" : "✘") [\(c.cat)] \(c.name)\(fails.isEmpty ? "" : "  ← " + fails.joined(separator: ", "))  \(ms) ms")
                for t in texts { print("    » " + t.replacingOccurrences(of: "\n", with: " ⏎ ")) }
            }
            print("\nBestanden: \(passed)/\(file.cases.count) (Vorschläge einzeln: \(suggestionsOK)/\(suggestionsAll))")
            for (cat, (p, n)) in byCat.sorted(by: { $0.key < $1.key }) { print("  \(cat): \(p)/\(n)") }
            print("Fehler je Prüfung: " + byCheck.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
            let sorted = times.sorted()
            print("Dauer Median \(sorted[sorted.count / 2]) ms, langsamste \(sorted.last ?? 0) ms")
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        exit(0)
    }
}

/// Diagnose: AttachBar --chat-generate "<Text der letzten eingehenden Nachricht>" erzeugt für genau diesen Chat
/// die drei Antworten wie im Betrieb und zeigt nur Zahlen je Schritt (keine Inhalte). Fragt das Modell einmal.
enum ChatGenerateDebug {
    static func run(_ needle: String) -> Never {
        let names = ContactNames()
        let all: [Conversation] = MessageSources.iMessages(names: names) + MessageSources.whatsApp(names: names)
        let hits = all.filter { c in c.unanswered.contains { $0.text.localizedCaseInsensitiveContains(needle) } }
        print("Chats mit dieser letzten Nachricht: \(hits.count)")
        guard let c = hits.first else { exit(1) }
        let me = NSFullUserName().split(separator: " ").map(String.init)
        print("Unbeantwortet: \(c.unanswered.count) · Gruppe: \(c.isGroup) · braucht Antwort: \(Inbox.needsReply(c, myNames: me)) · Sprache: \(InboxPrompt.replyLanguage(c) ?? "-")")
        let d = UserDefaults.standard
        let provider = d.string(forKey: "assistantProvider") ?? "gemini"
        guard let key = Keychain.get("google-api-key") else { print("Kein Google-Schlüssel"); exit(1) }
        let llm = GeminiClient.smart(apiKey: key, vertex: provider == "vertex")
        let myName = NSFullUserName()
        nonisolated(unsafe) var done = false
        Task.detached {
            let tone = ToneProfile.build(for: c)
            let user = InboxPrompt.user(c, tone: tone, myName: myName, agenda: "", availability: "", memory: "")
            let t0 = Date()
            do {
                let raw = try await llm.complete(system: InboxPrompt.system, user: user, schema: InboxPrompt.schema, maxTokens: 1500)
                print("Modell: \(Int(Date().timeIntervalSince(t0) * 1000)) ms, \(raw.count) Zeichen")
                let parsed = InboxPrompt.finish(raw, conversation: c, tone: tone, myName: myName)
                print("Nach finish(): \(parsed.count) Vorschläge")
                if let lang = InboxPrompt.replyLanguage(c) {
                    print("In der Sprache \(lang): \(InboxPrompt.inLanguage(parsed, lang).count)")
                }
            } catch {
                print("Modellfehler: \(error.localizedDescription)")
            }
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        exit(0)
    }
}

enum LinkDebug {
    /// Zeigt Suchbegriffe, Mail-Ausschnitte (nur Art, Punkte, Links) und welchen Link "link für X:" vorschlägt.
    static func run(_ text: String) -> Never {
        let rules = RulesConfig.defaults
        let terms = AssistantText.terms(text, rules: rules)
        print("terms:", terms)
        let t0 = Date()
        let snips = DocumentSource.search(terms: terms, files: true, mail: true, exclude: rules.spotlight.excludePathContains, deadline: 3)
        print("DocumentSource: \(snips.count) snippets in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        for s in snips { print("  \(s.kind) score \(s.score) links: \(MailLinks.extract(s.text).prefix(3))") }
        guard let ask = LinkAsk.parse(text) else { print("not a link ask"); exit(0) }
        let t1 = Date()
        let cands = MailIndex.shared.links(topic: ask.topic)
        let t2 = Date()
        let msgs = MessageSources.linkMessages(topic: ask.topic)
        let chats = ChatLinkCandidates.from(msgs)
        let chatOnly = CommandLine.arguments.contains("--chats-only")
        let s = LinkSuggest.suggest(display: ask.topic.joined(separator: " "), typed: "", account: nil,
                                    candidates: LinkSuggest.merge((chatOnly ? [] : OwnLinks.all + UsedLinks.all + cands) + chats))
        print("link ask \(ask.topic): \(cands.count) mail links in \(Int(t2.timeIntervalSince(t1) * 1000)) ms, \(msgs.count) chat messages -> \(chats.count) chat links in \(Int(Date().timeIntervalSince(t2) * 1000)) ms -> \(s?.url ?? "none")")
        let t3 = Date()
        _ = ChatLinkCandidates.from(MessageSources.linkMessages(topic: ask.topic))
        print("second chat lookup (cached): \(Int(Date().timeIntervalSince(t3) * 1000)) ms")
        for c in cands.prefix(3) { print("  mail \(c.uses ?? 0)x \(c.url.prefix(90))") }
        for c in chats.prefix(5) { print("  chat \(c.uses ?? 0)x \(c.url.prefix(90)) titled \(!c.title.isEmpty)") }
        exit(0)
    }
}
