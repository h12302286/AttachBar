import Foundation

/// Where this copy of the app keeps its data. Only the real app may touch the real folder and Keychain entry.
///
/// Folder and Keychain always change together: a test run with the real folder but without the real key would encrypt
/// with a new key and overwrite files that nobody can read afterwards.
public struct StorageScope: Equatable, Sendable {
    public static let appID = "local.attachbar.AttachBar"

    /// Folder in Application Support.
    public let folder: String
    /// Keychain entry. Nil: secrets only live in memory, the Keychain is never asked.
    public let keychainService: String?
    /// May macOS show its Keychain dialog without the person having asked for it?
    public let mayAsk: Bool

    /// - `bundleID`: nil for a bare binary (`swift run`, the evaluations).
    /// - `diagnostics`: a build for testing (`DIAGNOSTICS=1`).
    public init(bundleID: String?, diagnostics: Bool) {
        guard let bundleID else {
            folder = "AttachBar Test"; keychainService = nil; mayAsk = false
            return
        }
        let real = bundleID == Self.appID
        folder = real ? "AttachBar" : bundleID
        keychainService = real || !diagnostics ? bundleID : nil
        mayAsk = !diagnostics
    }

    public static let current: StorageScope = {
        #if DIAGNOSTICS
        return StorageScope(bundleID: Bundle.main.bundleIdentifier, diagnostics: true)
        #else
        return StorageScope(bundleID: Bundle.main.bundleIdentifier, diagnostics: false)
        #endif
    }()
}
