import AppKit
import AttachBarCore
import NaturalLanguage
import SwiftUI

/// Notizen eines Gesprächs im Meeting-Fenster.
struct MeetingRecordView: View {
    let record: MeetingRecord
    @ObservedObject var recorder: MeetingRecorder
    let addReminder: (MeetingSummary.Task) -> String?
    let onDelete: () -> Void
    @State private var transcript: [TranscriptLine] = []
    @State private var showTranscript = false
    @State private var added: Set<String> = []
    @State private var error: String?
    @State private var confirmDelete = false

    private var date: String { record.start.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(date) · \(max(1, Int(record.end.timeIntervalSince(record.start) / 60))) min").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(record.title).font(.system(size: 28, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    if !record.people.isEmpty { Text(record.people.joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                HStack(spacing: 8) {
                    if let s = record.summary {
                        Button { copy(s.plainText(title: record.title, date: date, german: german)) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    }
                    Button { save() } label: { Label("Save as file …", systemImage: "square.and.arrow.down") }
                    Button { Task { await recorder.summarize(record, lines: transcript) } } label: {
                        Label(record.summary == nil ? "Write summary" : "Write again", systemImage: "sparkles")
                    }
                    .disabled(transcript.isEmpty || recorder.writing.contains(record.id))
                    if recorder.writing.contains(record.id) { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }.help("Delete these notes")
                }
                .buttonStyle(SoftButton())
                if let e = error ?? recorder.summaryError { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange) }
                if let s = record.summary { summary(s) }
                if !record.notes.isEmpty { section("Your notes", "pencil") { Text(record.notes).font(.system(size: 13)).textSelection(.enabled) } }
                transcriptSection
            }
            .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 36)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { transcript = MeetingArchive.shared.transcript(record.id) }
        .confirmationDialog("Delete the notes and transcript of “\(record.title)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: onDelete)
        } message: { Text("This can't be undone.") }
    }

    private var german: Bool { record.summary.map { NLLanguageRecognizer.dominantLanguage(for: $0.overview) == .german } ?? true }

    @ViewBuilder private func summary(_ s: MeetingSummary) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(Look.accent).frame(width: 4)
            Text(s.overview).font(.system(size: 14.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(18).background(card)
        if !s.tasks.isEmpty {
            section("Tasks", "checklist") {
                ForEach(Array(s.tasks.enumerated()), id: \.offset) { _, t in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        (Text(t.who.isEmpty ? "" : t.who + ": ").fontWeight(.semibold) + Text(t.what) + Text(t.due.isEmpty ? "" : "  \(t.due)").foregroundColor(.secondary))
                            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 8)
                        if added.contains(t.what) { Image(systemName: "checkmark").foregroundStyle(.green) }
                        else if t.mine {
                            Button("Add to Reminders") {
                                if let e = addReminder(t) { error = e } else { error = nil; added.insert(t.what) }
                            }
                            .buttonStyle(SoftButton())
                        }
                    }
                }
            }
        }
        if !s.decisions.isEmpty { section("Decisions", "checkmark.seal.fill") { bullets(s.decisions) } }
        ForEach(Array(s.topics.enumerated()), id: \.offset) { _, t in section(t.title, "text.alignleft") { bullets(t.points) } }
        if !s.open.isEmpty { section("Still open", "questionmark.circle.fill") { bullets(s.open) } }
    }

    private var transcriptSection: some View {
        section("Transcript", "waveform") {
            if transcript.isEmpty {
                Text("No transcript saved.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(showTranscript ? "Hide" : "Show") { withAnimation { showTranscript.toggle() } }
                    Button("Copy") { copy(Transcript.text(transcript, me: "Me", others: "Others")) }
                }
                .buttonStyle(SoftButton())
                if showTranscript {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(transcript.enumerated()), id: \.offset) { _, l in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Transcript.clock(l.start)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Look.faint).frame(width: 46, alignment: .trailing)
                                (Text(l.speaker == .me ? "Me  " : "Others  ").fontWeight(.semibold).foregroundColor(l.speaker == .me ? Look.violetText : .secondary) + Text(l.text))
                                    .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private func bullets(_ items: [String]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, t in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(t).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private var card: some View { CardSurface() }

    private func section<C: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).background(card)
    }

    private func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = record.title.replacingOccurrences(of: "/", with: "-") + ".md"
        guard p.runModal() == .OK, let url = p.url else { return }
        var out = "# \(record.title)\n\(date)\n"
        if let s = record.summary { out += "\n" + s.plainText(title: "", date: "", german: german).trimmingCharacters(in: .whitespacesAndNewlines) + "\n" }
        if !record.notes.isEmpty { out += "\n## Your notes\n\n\(record.notes)\n" }
        if !transcript.isEmpty { out += "\n## Transcript\n\n" + Transcript.text(transcript, me: "Me", others: "Others") + "\n" }
        do { try Data(out.utf8).write(to: url) } catch { self.error = error.localizedDescription }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// Eigene Notizen zu einem Termin, schon vor dem Gespräch.
struct OwnNotesBox: View {
    let meetingID: String
    @ObservedObject private var archive = MeetingArchive.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Your notes", systemImage: "pencil").font(.system(size: 13, weight: .semibold))
            TextEditor(text: Binding(get: { archive.notes(for: meetingID) }, set: { archive.setNotes($0, for: meetingID) }))
                .font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 70)
            Text("Lines starting with “- ” become points to raise during the meeting.").font(.system(size: 11)).foregroundStyle(Look.faint)
        }
        .padding(18)
        .background(CardSurface())
    }
}
