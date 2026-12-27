import AVFoundation
import CoreAudio
import Foundation

/// Mikrofon. Startet neu, wenn das Gerät wechselt (AirPods rein oder raus).
final class MicCapture {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) { self.onBuffer = onBuffer }

    static var access: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static func requestAccess() async -> Bool {
        access == .authorized ? true : access == .notDetermined ? await AVCaptureDevice.requestAccess(for: .audio) : false
    }

    func start() throws {
        try run()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            try? self.run()
        }
    }

    private func run() throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noMicrophone }
        let send = onBuffer
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 12), format: format) { b, _ in send(b) }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Lautstärke 0…1 für die Anzeige.
    static func level(_ b: AVAudioPCMBuffer) -> Float {
        guard let d = b.floatChannelData, b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        let n = Int(b.frameLength)
        for i in stride(from: 0, to: n, by: 4) { sum += d[0][i] * d[0][i] }
        let db = 10 * log10(max(sum / Float(n / 4 + 1), 1e-9))
        return min(1, max(0, (db + 52) / 40))
    }
}

/// Der Ton, den der Mac ausgibt (die anderen im Call), ohne AttachBar selbst. macOS fragt beim ersten Mal nach der
/// Erlaubnis; ohne sie kommt nur Stille. Der Ton läuft für den Nutzer ganz normal weiter.
final class SystemAudio: @unchecked Sendable {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "attachbar.system-audio")
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private static var outputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) { self.onBuffer = onBuffer }

    struct Failed: LocalizedError {
        let step: String, code: OSStatus
        var errorDescription: String? { "The Mac's sound can't be captured (\(step), \(code))." }
    }

    @available(macOS 14.4, *)
    func start() throws {
        try queue.sync { try open() }
        let l: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.shut()
            try? self.open()
        }
        var a = Self.outputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, l)
        listener = l
    }

    func stop() {
        if let listener {
            var a = Self.outputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, listener)
        }
        listener = nil
        queue.sync { shut() }
    }

    @available(macOS 14.4, *)
    private func open() throws {
        func check(_ s: OSStatus, _ step: String) throws { if s != noErr { shut(); throw Failed(step: step, code: s) } }
        let own = AudioProcess.object(pid: ProcessInfo.processInfo.processIdentifier)
        let desc = CATapDescription(monoGlobalTapButExcludeProcesses: own.map { [$0] } ?? [])
        desc.name = "AttachBar meeting notes"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(desc, &tap), "tap")
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fa = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tap, &fa, 0, nil, &size, &format), "format")
        guard let av = AVAudioFormat(streamDescription: &format) else { shut(); throw Failed(step: "format", code: -1) }

        var output = AudioObjectID(kAudioObjectUnknown)
        size = UInt32(MemoryLayout<AudioObjectID>.size)
        var oa = Self.outputAddress
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &oa, 0, nil, &size, &output), "output")
        guard let uid = AudioProcess.string(output, kAudioDevicePropertyDeviceUID) else { shut(); throw Failed(step: "output", code: -1) }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AttachBar meeting notes",
            kAudioAggregateDeviceUIDKey: "attachbar-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "device")
        let send = onBuffer
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, data, _, _, _ in
            guard let view = AVAudioPCMBuffer(pcmFormat: av, bufferListNoCopy: data, deallocator: nil), view.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: av, frameCapacity: view.frameLength) else { return }
            // Der Puffer gehört dem System und wird gleich wiederverwendet
            copy.frameLength = view.frameLength
            let from = UnsafeMutableAudioBufferListPointer(view.mutableAudioBufferList), to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for i in 0..<min(from.count, to.count) {
                if let s = from[i].mData, let d = to[i].mData { memcpy(d, s, Int(min(from[i].mDataByteSize, to[i].mDataByteSize))) }
            }
            send(copy)
        }, "reader")
        try check(AudioDeviceStart(device, proc), "start")
    }

    private func shut() {
        if device != kAudioObjectUnknown {
            if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
            AudioHardwareDestroyAggregateDevice(device)
        }
        proc = nil
        device = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown, #available(macOS 14.4, *) { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }
}

/// Welche App nutzt gerade das Mikrofon? Daran erkennt AttachBar, dass ein Call läuft (nur der App-Name, kein Ton).
enum AudioProcess {
    static let meetingApps: [(prefix: String, name: String)] = [
        ("us.zoom", "Zoom"), ("com.microsoft.teams", "Microsoft Teams"), ("com.apple.FaceTime", "FaceTime"), ("com.apple.avconferenced", "FaceTime"),
        ("com.cisco.webex", "Webex"), ("Cisco-Systems.Spark", "Webex"), ("com.tinyspeck.slackmacgap", "Slack"), ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("com.hnc.Discord", "Discord"), ("com.google.Chrome", "Chrome"), ("company.thebrowser", "Arc"), ("com.apple.WebKit", "Safari"),
        ("com.apple.Safari", "Safari"), ("com.microsoft.edgemac", "Edge"), ("org.mozilla.firefox", "Firefox"), ("com.brave.Browser", "Brave"),
    ]

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var out: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &out) == noErr else { return nil }
        return out?.takeRetainedValue() as String?
    }

    static func object(pid: pid_t) -> AudioObjectID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var p = pid, out = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &out) == noErr,
              out != kAudioObjectUnknown else { return nil }
        return out
    }

    static func meetingAppUsingMic() -> String? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids {
            var r = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var on: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &r, 0, nil, &s, &on) == noErr, on != 0,
                  let bundle = string(id, kAudioProcessPropertyBundleID) else { continue }
            if let app = meetingApps.first(where: { bundle.hasPrefix($0.prefix) }) { return app.name }
        }
        return nil
    }
}
