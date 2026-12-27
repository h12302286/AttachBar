import AppKit
import AttachBarCore
import SwiftUI

/// Startseite des Notizen-Bereichs im Meetings-Fenster: läuft gerade etwas, sieht man die Mitschrift live. Sonst steht
/// hier, wie es geht und wo die Notizen landen.
struct NotesHomeView: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var settings: AppSettings
    let openSettings: () -> Void
    @State private var windowVisible = true
    @State private var dictations: [DictationController.Past] = []


    var body: some View {
        Group {
            if recorder.state == .running || recorder.state == .summarizing { live } else { guide }
        }
        .background(WindowVisibility(visible: $windowVisible))
        .onAppear { dictations = DictationController.current?.history ?? [] }
    }

    // MARK: Läuft

    private var live: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(recorder.title).font(.system(size: 22, weight: .bold)).lineLimit(1)
                Spacer()
                TimelineView(.animation(minimumInterval: 1, paused: !windowVisible || recorder.state != .running)) { t in
                    Text(Transcript.clock(t.date.timeIntervalSince(recorder.started))).font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary)
                }
                if recorder.state == .summarizing {
                    ProgressView().controlSize(.small)
                    Text("Writing your notes…").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Button { recorder.showPanel() } label: { Label("Show card", systemImage: "rectangle.on.rectangle") }.buttonStyle(SoftButton())
                    Button { Task { await recorder.finish() } } label: { Label("Finish", systemImage: "stop.fill") }.buttonStyle(AccentButton())
                }
            }
            if let w = recorder.warning { Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(.orange) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        if recorder.lines.isEmpty && recorder.current.isEmpty { Text("Listening…").font(.system(size: 13)).foregroundStyle(.secondary) }
                        ForEach(Array(recorder.lines.enumerated()), id: \.offset) { _, l in line(l) }
                        if !recorder.current.isEmpty { Text(recorder.current).font(.system(size: 13)).foregroundStyle(.secondary).padding(.leading, 56) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .background(card)
                .onChange(of: recorder.lines.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Your notes", systemImage: "pencil").font(.system(size: 12.5, weight: .semibold))
                TextEditor(text: $recorder.notes).font(.system(size: 13)).scrollContentBackground(.hidden).frame(height: 90)
            }
            .padding(14).background(card)
        }
        .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 24)
    }

    private func line(_ l: TranscriptLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Transcript.clock(l.start)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Look.faint).frame(width: 46, alignment: .trailing)
            (Text(l.speaker == .me ? "Me  " : "Others  ").fontWeight(.semibold).foregroundColor(l.speaker == .me ? Look.violetText : .secondary) + Text(l.text))
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    // MARK: So geht es

    private var guide: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Listen, don't type").font(.system(size: 26, weight: .bold, design: .rounded))
                            Text("AttachBar writes down your meetings and turns them into a summary with tasks.").font(.system(size: 13.5)).opacity(0.92)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button { Task { await recorder.start(recorder.currentMeeting()) } } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "waveform")
                                Text("Take notes now").font(.system(size: 14, weight: .semibold))
                                if !ShortcutStore.shared.label(.notes).isEmpty { Text(ShortcutStore.shared.label(.notes)).font(.system(size: 12, weight: .medium)).opacity(0.65) }
                            }
                            .foregroundStyle(Color(red: 0.36, green: 0.20, blue: 0.82)).padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Capsule().fill(.white)).contentShape(Capsule())
                        }
                        .buttonStyle(.plain).disabled(!DictationController.isSupported)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        ForEach(Array([22.0, 46, 74, 40, 90, 58, 30, 66, 36].enumerated()), id: \.offset) { _, h in Capsule().fill(.white.opacity(0.32)).frame(width: 5, height: h) }
                    }
                    .accessibilityHidden(true)
                }
                .foregroundStyle(.white)
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(LinearGradient(colors: [Look.violet, Color(red: 0.62, green: 0.29, blue: 0.80), Look.pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: Look.violet.opacity(0.30), radius: 16, y: 6)
                }

                section("How it works", "list.number", Look.violet) {
                    step(1, "Start", "When a call begins, AttachBar asks. Or press the button above. Tell the others first.")
                    step(2, "During the meeting", "A small card shows what you still wanted to raise. The words appear here, live.")
                    step(3, "Finish", "The notes open here by themselves: summary, decisions, tasks, transcript.")
                }
                section("Where your notes go", "lock.fill", Look.teal) {
                    text("Every meeting is in the list on the left, on this Mac only, encrypted. Audio is never saved.")
                    text(settings.transcriptDays == 0 ? "Transcripts are kept until you delete them." : "Transcripts are deleted after \(settings.transcriptDays) days. The summary stays.")
                    text("Open a note to copy it, save it as a file, or put a task into Reminders. The next time you meet the same people, it is part of the preparation.")
                }
                section("Dictation", "mic.fill", Look.orange) {
                    text(settings.dictationKey == .off ? "Choose a key in Settings to dictate in any app." : "Hold \(settings.dictationKey.label) and speak, in any app. The text lands where your cursor is.")
                    text("Say “Komma”, “Punkt”, “Fragezeichen”, “neuer Absatz”, “Stichpunkt …” or “erstens …, zweitens …” and you get punctuation and lists.")
                    ForEach(dictations.prefix(5)) { d in
                        HStack(alignment: .firstTextBaseline) {
                            Text(d.text).font(.system(size: 12.5)).lineLimit(2)
                            Spacer()
                            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d.text, forType: .string) }.buttonStyle(SoftButton())
                        }
                    }
                    Button("Voice settings …", action: openSettings).buttonStyle(SoftButton())
                }
            }
            .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 36)
            .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func text(_ t: String) -> some View { Text(t).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.system(size: 11, weight: .bold, design: .rounded)).frame(width: 20, height: 20).background(Circle().fill(Look.accent.opacity(0.3)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                text(detail)
            }
        }
    }

    private var card: some View { CardSurface() }

    private func section<C: View>(_ title: String, _ symbol: String, _ color: Color, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) { IconTile(symbol: symbol, color: color, size: 24); Text(title).font(.system(size: 14, weight: .semibold)) }
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).background(card)
    }
}

/// Der Schlüsselbund ist nach einem Update noch gesperrt: Dann schreibt das kleine Modell auf dem Mac, und nichts
/// Verschlüsseltes wird gelesen oder gespeichert. Das muss man sehen.
struct KeychainBanner: View {
    @State private var locked = Keychain.isLocked

    var body: some View {
        Group {
            if locked {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keychain is locked").font(.system(size: 12, weight: .semibold))
                        Text("Your AI key can't be read and notes aren't saved. Enter your Mac password once and choose Always Allow.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button("Allow …") { Keychain.unlock(asked: true) }.controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.12)))
            }
        }
        .onAppear { locked = Keychain.isLocked }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.didUnlock)) { _ in locked = Keychain.isLocked }
    }
}
