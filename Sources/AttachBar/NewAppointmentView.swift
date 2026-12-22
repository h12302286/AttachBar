import SwiftUI
import Combine
import AttachBarCore

extension MeetingPrepController {
    var calendarName: String { assistant.calendar.defaultCalendarName }

    func clashes(start: Date, end: Date) -> [String] {
        assistant.calendar.meetings(from: start, to: end).filter { $0.end > start && $0.start < end && !$0.allDay }.map(\.title)
    }

    /// Freien Text ("Kaffee mit Jonas Do 14 Uhr") mit dem Modell in Titel, Zeit und Ort zerlegen.
    func parseAppointment(_ text: String) async -> (title: String, start: Date, end: Date, location: String)? {
        guard let llm = assistant.makeSmartLLM() ?? assistant.makeLLM() else { return nil }
        let user = AssistantChat.user(message: "Trag in den Kalender ein: " + text, history: [], todos: [],
                                      agenda: assistant.calendar.agenda(), waiting: [], pendingAppointments: [], memory: "")
        guard let raw = try? await llm.complete(system: AssistantChat.system, user: user, schema: AssistantChat.schema, maxTokens: 600),
              let plan = AssistantChat.parse(raw) else { return nil }
        for a in plan.actions { if case .addEvent(let t, let s, let e, let l) = a { return (t, s, e, l) } }
        return nil
    }

    func addAppointment(title: String, start: Date, end: Date, location: String) -> Result<String, Error> {
        do {
            let id = try assistant.calendar.addEvent(title: title, start: start, end: end, location: location, notes: "")
            refresh()
            return .success(id)
        } catch { return .failure(error) }
    }
}

/// Neuer Termin im Meetings-Fenster: frei beschreiben ("Kaffee mit Jonas Do 14 Uhr") oder Felder ausfüllen.
struct NewAppointmentView: View {
    @ObservedObject var model: MeetingPrepController
    let close: () -> Void

    @State private var describe = ""
    @State private var title = ""
    @State private var start = NewAppointmentView.nextHalfHour()
    @State private var minutes = 60
    @State private var location = ""
    @State private var parsing = false
    @State private var message: String?
    @State private var failed = false
    @FocusState private var focus: Bool

    static func nextHalfHour(_ now: Date = Date()) -> Date {
        let cal = Calendar.current
        var c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let m = c.minute ?? 0
        c.minute = 0
        let hour = cal.date(from: c) ?? now
        return hour.addingTimeInterval(m < 30 ? 1800 : 3600)
    }

    private let durations = [15, 30, 45, 60, 90, 120, 180]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("New appointment").font(.system(size: 28, weight: .bold))
                    Text("Goes into \(model.calendarName.isEmpty ? "your default calendar" : "“\(model.calendarName)”")")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }

                card {
                    Label("Describe it", systemImage: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("e.g. Coffee with Jonas Thursday 2 pm at Café Central", text: $describe)
                            .textFieldStyle(.roundedBorder).font(.system(size: 13))
                            .focused($focus)
                            .onSubmit { Task { await fill() } }
                        Button { Task { await fill() } } label: {
                            if parsing { ProgressView().controlSize(.small).frame(width: 52) } else { Text("Fill in").frame(width: 52) }
                        }
                        .disabled(describe.trimmingCharacters(in: .whitespaces).isEmpty || parsing)
                    }
                }

                card {
                    Label("Details", systemImage: "calendar").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                        GridRow {
                            Text("Title").foregroundStyle(.secondary)
                            TextField("Meeting with …", text: $title).textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text("Starts").foregroundStyle(.secondary)
                            DatePicker("", selection: $start, displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden().datePickerStyle(.stepperField)
                        }
                        GridRow {
                            Text("Duration").foregroundStyle(.secondary)
                            Picker("", selection: $minutes) {
                                ForEach(durations, id: \.self) { d in
                                    Text(d < 60 ? "\(d) min" : d % 60 == 0 ? "\(d / 60) h" : "\(d / 60) h \(d % 60) min").tag(d)
                                }
                            }
                            .labelsHidden().pickerStyle(.segmented)
                        }
                        GridRow {
                            Text("Location").foregroundStyle(.secondary)
                            TextField("Optional", text: $location).textFieldStyle(.roundedBorder)
                        }
                    }
                    .font(.system(size: 13))
                    let clash = model.clashes(start: start, end: start.addingTimeInterval(Double(minutes) * 60))
                    if !clash.isEmpty {
                        Label("Overlaps with " + clash.prefix(3).joined(separator: ", "), systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 10) {
                    Button(action: add) {
                        Label("Add to calendar", systemImage: "calendar.badge.plus")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Capsule().fill(LinearGradient(colors: [Glow.colors[0], Glow.colors[2]],
                                                                      startPoint: .leading, endPoint: .trailing)))
                    }
                    .buttonStyle(.plain)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(title.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
                    .keyboardShortcut(.return, modifiers: .command)
                    Button("Cancel", action: close).buttonStyle(.borderless)
                    Spacer()
                }
                if let message {
                    Label(message, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(failed ? .orange : .green)
                }
            }
            .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 36)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { focus = true }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func fill() async {
        let text = describe.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !parsing else { return }
        parsing = true
        defer { parsing = false }
        if let e = await model.parseAppointment(text) {
            title = e.title
            start = e.start
            let d = Int(e.end.timeIntervalSince(e.start) / 60)
            minutes = durations.min { abs($0 - d) < abs($1 - d) } ?? 60
            location = e.location
            message = nil
        } else {
            failed = true
            message = "Couldn't read a date from that. Fill in the fields below."
        }
    }

    private func add() {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        switch model.addAppointment(title: t, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                                    location: location.trimmingCharacters(in: .whitespaces)) {
        case .success:
            failed = false
            message = "Added: \(t), \(start.formatted(date: .abbreviated, time: .shortened))"
            let added = model.meetings.first { $0.title == t && abs($0.start.timeIntervalSince(start)) < 60 }
            describe = ""; title = ""; location = ""
            if let added { model.selection = added.id; close() }
        case .failure(let e):
            failed = true
            message = "Couldn't add it: \(e.localizedDescription)"
        }
    }
}
