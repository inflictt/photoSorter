import Foundation
import CryptoKit

/// Persists per-folder resume state, Battle Mode Elo ratings, and user preferences
/// inside `~/Library/Application Support/PhotoSorter/` so photo folders stay clean.
final class SessionStore: @unchecked Sendable {
    static let shared = SessionStore()

    private let fm = FileManager.default
    private let baseURL: URL
    private let sessionsURL: URL
    private let prefsURL: URL
    private let recentURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.baseURL = appSupport.appendingPathComponent("PhotoSorter", isDirectory: true)
        self.sessionsURL = baseURL.appendingPathComponent("sessions", isDirectory: true)
        self.prefsURL = baseURL.appendingPathComponent("preferences.json")
        self.recentURL = baseURL.appendingPathComponent("recent_folders.json")

        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601

        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        try? fm.createDirectory(at: sessionsURL, withIntermediateDirectories: true)
    }

    // MARK: - Preferences

    func loadPreferences() -> AppPreferences {
        guard let data = try? Data(contentsOf: prefsURL),
              let prefs = try? decoder.decode(AppPreferences.self, from: data) else {
            return AppPreferences()
        }
        return prefs
    }

    func savePreferences(_ prefs: AppPreferences) {
        guard let data = try? encoder.encode(prefs) else { return }
        try? data.write(to: prefsURL, options: .atomic)
    }

    // MARK: - Recent Folders

    func loadRecentFolders() -> [String] {
        guard let data = try? Data(contentsOf: recentURL),
              let paths = try? decoder.decode([String].self, from: data) else {
            return []
        }
        return paths.filter { fm.fileExists(atPath: $0) }
    }

    func recordRecentFolder(_ path: String) {
        var list = loadRecentFolders().filter { $0 != path }
        list.insert(path, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        guard let data = try? encoder.encode(list) else { return }
        try? data.write(to: recentURL, options: .atomic)
    }

    // MARK: - Per-Folder Session

    private func sessionFileURL(for folderPath: String) -> URL {
        let hash = SHA256.hash(data: Data(folderPath.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
            .prefix(24)
        return sessionsURL.appendingPathComponent("\(hash).json")
    }

    func loadSession(for folderPath: String) -> FolderSessionData? {
        let url = sessionFileURL(for: folderPath)
        guard let data = try? Data(contentsOf: url),
              let session = try? decoder.decode(FolderSessionData.self, from: data) else {
            return nil
        }
        return session
    }

    func saveSession(_ session: FolderSessionData) {
        let url = sessionFileURL(for: session.folderPath)
        guard let data = try? encoder.encode(session) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
