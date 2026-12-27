import AppKit
import AttachBarCore
import SwiftUI

struct VoiceSettingsView: View {
    @ObservedObject var settings: AppSettings
    @State private var mic = MicCapture.access
    @State private var languages: [String] = []
    @State private var history: [DictationController.Past] = []

    private func caption(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary) }
    private func name(_ code: String) -> String { Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code }

    var body: some View {
        if !DictationController.isSupported {
            Section { Label(SpeechError.unsupported.localizedDescription, systemImage: "info.circle") }
        }
        Section("Dictation") {
            Toggle("Hold a key and speak, in any app", isOn: $settings.dictationEnabled)
                .task {
                    history = DictationController.current?.history ?? []
                    if #available(macOS 26.0, *) { languages = await SpeechSession.supportedLanguages() }
                }
            Picker("Key", selection: $settings.dictationKey) { ForEach(DictationKey.allCases) { Text($0.label).tag($0) } }
            caption("Hold to talk, let go to insert. Press twice for hands-free, once more to finish. esc cancels. Select text and hold ⇧ as well to change it by voice (“make this shorter”).")
            LabeledContent("Shortcut to start and stop") { ShortcutField(tool: .dictate) }
            if settings.dictationKey == .fn {
                caption("Set System Settings → Keyboard → “Press 🌐 key to” to “Do Nothing”, otherwise macOS opens its own panel. Turn off other dictation apps that use fn.")
            }
            LabeledContent("Bar while you speak") {
                Button("Move …") { DictationController.current?.showToMove() }
                Button("Back to the bottom") { DictationController.current?.resetPosition() }
            }
            Toggle("Clean up with your AI model (punctuation, slips, corrections)", isOn: $settings.dictationPolish)
            caption("Speech is turned into text on your Mac, without limits. Audio is never saved or sent. With cleanup on, the text goes to the model you chose.")
        }
        Section("Languages") {
            Picker("Main language", selection: language(0)) { options(optional: false) }
            Picker("Also recognize", selection: language(1)) { options(optional: true) }
            caption("Both are recognized at the same time, you don't have to switch. English words inside German text are fine. macOS downloads a missing language once.")
        }
        Section("Say it to format") {
            caption("“Komma”, “Punkt”, “Fragezeichen”, “Doppelpunkt”, “neue Zeile”, “neuer Absatz”, “Stichpunkt …”, “erstens …, zweitens …”, “Punkt eins …, Punkt zwei …”, “Klammer auf … Klammer zu”. English works too.")
        }
        Section("Your words") {
            TextEditor(text: $settings.dictationWords).font(.system(size: 12.5)).frame(minHeight: 90)
            caption("One per line: a name or term as it should be spelled, or “my address = Example Street 1” to expand what you say.")
        }
        Section("Meeting notes") {
            Toggle("Ask to take notes when a call starts", isOn: $settings.offerNotes)
            Toggle("Hints during the meeting from your prep, notes, chats and mails", isOn: $settings.liveHints)
            Picker("Keep transcripts", selection: $settings.transcriptDays) {
                Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365); Text("Forever").tag(0)
            }
            caption("Notes and transcripts are encrypted on this Mac, audio is never saved. Ask everyone before you take notes: in many countries, including Germany, recording a conversation without consent can be a crime.")
        }
        Section("Permissions") {
            HStack {
                Label("Microphone", systemImage: mic == .authorized ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(mic == .authorized ? .green : .orange)
                Spacer()
                if mic != .authorized {
                    Button("Allow …") {
                        if mic == .notDetermined { Task { _ = await MicCapture.requestAccess(); mic = MicCapture.access } } else { open("Privacy_Microphone") }
                    }
                }
            }
            HStack {
                caption("macOS asks for the sound of others in a call the first time you take notes.")
                Spacer()
                Button("Open …") { open("Privacy_ScreenCapture") }
            }
        }
        if !history.isEmpty {
            Section("Last dictations (only until you quit AttachBar)") {
                ForEach(history.prefix(8)) { h in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(h.text).lineLimit(2)
                            caption("\(h.app) · \(h.date.formatted(date: .omitted, time: .shortened))")
                        }
                        Spacer()
                        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(h.text, forType: .string) }.controlSize(.small)
                    }
                }
            }
        }
    }

    private func open(_ anchor: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(u) }
    }

    @ViewBuilder private func options(optional: Bool) -> some View {
        if optional { Text("None").tag("") }
        ForEach(Array(Set(languages + settings.speechLanguages)).sorted { name($0) < name($1) }, id: \.self) { Text(name($0)).tag($0) }
    }

    private func language(_ i: Int) -> Binding<String> {
        Binding(get: { settings.speechLanguages.indices.contains(i) ? settings.speechLanguages[i] : "" }, set: { v in
            var l = settings.speechLanguages
            if l.indices.contains(i) { l[i] = v } else { l.append(v) }
            var out: [String] = []
            for c in l where !c.isEmpty && !out.contains(c) { out.append(c) }
            if !out.isEmpty { settings.speechLanguages = out }
        })
    }
}
