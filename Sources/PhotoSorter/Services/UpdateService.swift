import Foundation
import AppKit
import CryptoKit

struct GitHubReleaseInfo: Codable, Equatable, Sendable {
    struct Asset: Codable, Equatable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }

    var macZipAsset: Asset? {
        assets.first { $0.name.lowercased().hasSuffix(".zip") && $0.name.lowercased().contains("macos") }
            ?? assets.first { $0.name.lowercased().hasSuffix(".zip") }
    }

    var checksumAsset: Asset? {
        assets.first { $0.name.uppercased() == "SHA256SUMS.TXT" }
    }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(GitHubReleaseInfo)
    case downloading(progress: Double, version: String)
    case verifying
    case installing
    case error(String)
}

@MainActor
final class UpdateService: ObservableObject {
    static let repoSlug = "inflictt/photoSorter"
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!

    @Published private(set) var state: UpdateState = .idle
    @Published var showUpdateSheet: Bool = false

    private var downloadTask: Task<Void, Never>?

    var currentVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty {
            return v
        }
        return "1.0.0"
    }

    var availableRelease: GitHubReleaseInfo? {
        if case .available(let info) = state { return info }
        return nil
    }

    var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    // MARK: - Version & Checksum Helpers (pure, unit-tested)

    nonisolated static func normalizeVersion(_ raw: String) -> [Int] {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip pre-release or build metadata (e.g. "-beta.1")
        if let dash = trimmed.firstIndex(of: "-") {
            trimmed = String(trimmed[..<dash])
        }
        return trimmed.split(separator: ".").map { Int($0) ?? 0 }
    }

    nonisolated static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let a = normalizeVersion(candidate)
        let b = normalizeVersion(current)
        let maxLen = max(a.count, b.count)
        for i in 0..<maxLen {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb {
                return va > vb
            }
        }
        return false
    }

    nonisolated static func parseChecksum(for filename: String, from checksumsText: String) -> String? {
        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == filename && hash.count == 64 {
                return hash
            }
        }
        return nil
    }

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Check for Updates

    func checkForUpdates(silent: Bool = false) {
        guard case .downloading = state else {
            runCheck(silent: silent)
            return
        }
        showUpdateSheet = true
    }

    private func runCheck(silent: Bool) {
        if !silent {
            state = .checking
            showUpdateSheet = true
        }

        Task {
            do {
                var request = URLRequest(url: Self.latestReleaseURL)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("PhotoSorter/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                request.timeoutInterval = 15

                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw UpdateError.invalidResponse
                }
                if http.statusCode == 404 {
                    if !silent { state = .upToDate }
                    return
                }
                guard http.statusCode == 200 else {
                    throw UpdateError.httpStatus(http.statusCode)
                }

                let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: data)
                if Self.isNewerVersion(release.tagName, than: currentVersion) {
                    state = .available(release)
                } else {
                    if !silent {
                        state = .upToDate
                    }
                }
            } catch {
                if !silent {
                    state = .error("Could not check for updates: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Download, Verify, Replace & Relaunch

    func downloadAndInstall(release: GitHubReleaseInfo) {
        guard let zipAsset = release.macZipAsset else {
            state = .error("This release does not include a macOS .zip archive. Open the release page to download manually.")
            return
        }

        downloadTask?.cancel()
        state = .downloading(progress: 0, version: release.tagName)

        downloadTask = Task {
            let fm = FileManager.default
            let workDir = fm.temporaryDirectory.appendingPathComponent("PhotoSorterUpdate-\(UUID().uuidString)", isDirectory: true)

            do {
                try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
                let zipURL = workDir.appendingPathComponent(zipAsset.name)

                // Stream download with real progress updates
                let (asyncBytes, response) = try await URLSession.shared.bytes(from: zipAsset.browserDownloadURL)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw UpdateError.invalidResponse
                }
                let expectedBytes = http.expectedContentLength > 0 ? http.expectedContentLength : zipAsset.size

                fm.createFile(atPath: zipURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: zipURL)
                defer { try? handle.close() }

                var received: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(65_536)
                var lastReportedProgress: Double = -1

                for try await byte in asyncBytes {
                    try Task.checkCancellation()
                    buffer.append(byte)
                    if buffer.count >= 32_768 {
                        handle.write(buffer)
                        received += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)
                        if expectedBytes > 0 {
                            let pct = min(1.0, Double(received) / Double(expectedBytes))
                            if pct - lastReportedProgress >= 0.02 {
                                lastReportedProgress = pct
                                state = .downloading(progress: pct, version: release.tagName)
                            }
                        }
                    }
                }
                if !buffer.isEmpty {
                    handle.write(buffer)
                    received += Int64(buffer.count)
                }
                try handle.close()

                // Verify SHA-256 checksum if SHA256SUMS.txt is attached to the release
                state = .verifying
                if let checksumAsset = release.checksumAsset {
                    let (csData, csResp) = try await URLSession.shared.data(from: checksumAsset.browserDownloadURL)
                    if let csHTTP = csResp as? HTTPURLResponse, csHTTP.statusCode == 200 {
                        let csText = String(decoding: csData, as: UTF8.self)
                        if let expectedHash = Self.parseChecksum(for: zipAsset.name, from: csText) {
                            let actualHash = try Self.sha256Hex(of: zipURL)
                            guard actualHash == expectedHash else {
                                throw UpdateError.checksumMismatch
                            }
                        }
                    }
                }

                // Extract .app using ditto (preserves symlinks, code signature & permissions)
                let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
                try Self.runProcess(executable: "/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path])

                guard let newAppURL = findAppBundle(in: extractDir) else {
                    throw UpdateError.appNotFoundInArchive
                }

                // Remove quarantine attribute if any was applied
                _ = try? Self.runProcess(executable: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", newAppURL.path])

                // Determine target location for swap
                let currentBundleURL = Bundle.main.bundleURL
                guard isRunningFromAppBundle else {
                    // Running via `swift run` in dev — just reveal the downloaded app
                    NSWorkspace.shared.activateFileViewerSelecting([newAppURL])
                    state = .idle
                    showUpdateSheet = false
                    return
                }

                let parentDir = currentBundleURL.deletingLastPathComponent()
                guard fm.isWritableFile(atPath: parentDir.path) else {
                    // App sits in a read-only folder — reveal new app for manual drag
                    NSWorkspace.shared.activateFileViewerSelecting([newAppURL])
                    state = .error("Downloaded update to a temp folder because \(parentDir.lastPathComponent) is not writable. Drag PhotoSorter.app into Applications manually.")
                    return
                }

                state = .installing
                try launchSwapAndRelaunch(
                    oldAppURL: currentBundleURL,
                    newAppURL: newAppURL,
                    workDir: workDir
                )
            } catch is CancellationError {
                try? fm.removeItem(at: workDir)
                state = .idle
            } catch {
                try? fm.removeItem(at: workDir)
                state = .error("Update failed: \(error.localizedDescription)")
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    private func findAppBundle(in dir: URL) -> URL? {
        let direct = dir.appendingPathComponent("PhotoSorter.app")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first { $0.pathExtension.lowercased() == "app" }
    }

    private func launchSwapAndRelaunch(oldAppURL: URL, newAppURL: URL, workDir: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = workDir.appendingPathComponent("install_update.sh")
        let timestamp = Int(Date().timeIntervalSince1970)
        let backupURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash/PhotoSorter-backup-\(timestamp).app")

        func shQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        let script = """
        #!/usr/bin/env bash
        set -euo pipefail
        PID=\(pid)
        OLD_APP=\(shQuote(oldAppURL.path))
        NEW_APP=\(shQuote(newAppURL.path))
        BACKUP_APP=\(shQuote(backupURL.path))
        WORK_DIR=\(shQuote(workDir.path))

        # Wait for the running app to quit cleanly
        while kill -0 "$PID" 2>/dev/null; do
            sleep 0.2
        done

        # Move old bundle to Trash as backup, then swap in the new bundle
        if [ -d "$OLD_APP" ]; then
            mv "$OLD_APP" "$BACKUP_APP"
        fi
        if mv "$NEW_APP" "$OLD_APP"; then
            open "$OLD_APP"
        else
            # Roll back if swap failed
            if [ -d "$BACKUP_APP" ]; then
                mv "$BACKUP_APP" "$OLD_APP"
            fi
            open "$OLD_APP"
        fi
        rm -rf "$WORK_DIR"
        """

        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        // Quit so the helper script can safely replace the bundle and relaunch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApplication.shared.terminate(nil)
        }
    }

    @discardableResult
    private static func runProcess(executable: String, arguments: [String]) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw UpdateError.commandFailed(executable, proc.terminationStatus)
        }
        return proc.terminationStatus
    }
}

enum UpdateError: LocalizedError {
    case invalidResponse
    case httpStatus(Int)
    case checksumMismatch
    case appNotFoundInArchive
    case commandFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid response from GitHub."
        case .httpStatus(let code): return "GitHub returned HTTP \(code)."
        case .checksumMismatch: return "SHA-256 verification failed — update aborted for safety."
        case .appNotFoundInArchive: return "Could not find PhotoSorter.app inside the downloaded archive."
        case .commandFailed(let cmd, let code): return "Command \(cmd) failed (exit \(code))."
        }
    }
}
