import Foundation

struct ExportResult: Sendable {
    var copiedPhotos: Int = 0
    var copiedFiles: Int = 0
    var skippedFiles: Int = 0
    var errors: [String] = []
}

struct TrashResult: Sendable {
    var trashedPhotos: Int = 0
    var trashedFiles: Int = 0
    var errors: [String] = []
}

/// Safe post-culling batch actions. Uses FileManager copy (which triggers instant APFS clonefile on same volume)
/// and Finder-safe `trashItem` for moving Rejects to macOS Trash.
enum ExportService {
    static func copyPhotos(
        _ photos: [PhotoItem],
        to destinationRoot: URL,
        preserveSubfolders: Bool,
        copyRAWAndJPEG: Bool,
        onProgress: @Sendable (Int, Int) -> Void
    ) async -> ExportResult {
        let fm = FileManager.default
        var result = ExportResult()
        let total = photos.count

        do {
            try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        } catch {
            result.errors.append("Could not create destination folder: \(error.localizedDescription)")
            return result
        }

        for (index, photo) in photos.enumerated() {
            if Task.isCancelled { break }
            let targetDir: URL
            if preserveSubfolders && photo.relativeFolder != "." {
                targetDir = destinationRoot.appendingPathComponent(photo.relativeFolder, isDirectory: true)
                try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            } else {
                targetDir = destinationRoot
            }

            let urlsToCopy: [URL]
            if copyRAWAndJPEG {
                urlsToCopy = photo.fileURLs
            } else {
                urlsToCopy = [photo.previewURL]
            }

            var photoCopied = false
            for srcURL in urlsToCopy {
                let dstURL = uniqueDestinationURL(in: targetDir, filename: srcURL.lastPathComponent, preserveExactIfSame: false)
                do {
                    if fm.fileExists(atPath: targetDir.appendingPathComponent(srcURL.lastPathComponent).path) {
                        result.skippedFiles += 1
                        continue
                    }
                    try fm.copyItem(at: srcURL, to: dstURL)
                    result.copiedFiles += 1
                    photoCopied = true
                } catch {
                    result.errors.append("\(srcURL.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if photoCopied {
                result.copiedPhotos += 1
            }
            onProgress(index + 1, total)
        }
        return result
    }

    static func trashPhotos(
        _ photos: [PhotoItem],
        onProgress: @Sendable (Int, Int) -> Void
    ) async -> TrashResult {
        let fm = FileManager.default
        var result = TrashResult()
        let total = photos.count

        for (index, photo) in photos.enumerated() {
            if Task.isCancelled { break }
            var trashedAny = false
            for url in photo.fileURLs {
                guard fm.fileExists(atPath: url.path) else { continue }
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    result.trashedFiles += 1
                    trashedAny = true
                } catch {
                    result.errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if trashedAny {
                result.trashedPhotos += 1
            }
            onProgress(index + 1, total)
        }
        return result
    }

    private static func uniqueDestinationURL(in dir: URL, filename: String, preserveExactIfSame: Bool) -> URL {
        let candidate = dir.appendingPathComponent(filename)
        if !preserveExactIfSame || !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var n = 2
        while true {
            let nextName = ext.isEmpty ? "\(stem)_\(n)" : "\(stem)_\(n).\(ext)"
            let nextURL = dir.appendingPathComponent(nextName)
            if !FileManager.default.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            n += 1
        }
    }
}
