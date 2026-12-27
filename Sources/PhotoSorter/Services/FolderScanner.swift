import Foundation
import ImageIO

/// Fast background folder scanner with directory-scoped RAW+JPEG pairing,
/// header-only EXIF extraction, and automatic burst detection.
enum FolderScanner {
    struct PairKey: Hashable, Sendable {
        let directoryPath: String
        let lowerBaseName: String
    }

    /// Scans a root folder, groups RAW+JPEG pairs within the same directory, reads existing Finder tags,
    /// and returns sorted PhotoItems. Emits an early initial batch via `onBatch` so the first photo renders immediately.
    static func scan(
        rootURL: URL,
        includeSubfolders: Bool,
        burstThresholdSeconds: Double,
        onProgress: @Sendable (Int) -> Void = { _ in },
        onInitialBatch: @Sendable ([PhotoItem]) -> Void = { _ in }
    ) async -> [PhotoItem] {
        let standardizedRoot = rootURL.standardizedFileURL
        let rootPath = standardizedRoot.path
        let rootName = standardizedRoot.lastPathComponent

        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .creationDateKey,
            .tagNamesKey
        ]

        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !includeSubfolders {
            options.insert(.skipsSubdirectoryDescendants)
        }

        // Collect supported URLs grouped by (directory, lowercase base name).
        let rawCandidates = enumerateCandidates(
            at: standardizedRoot,
            resourceKeys: resourceKeys,
            options: options
        )

        if Task.isCancelled { return [] }

        var items = pairFiles(
            rawCandidates,
            rootPath: rootPath,
            rootName: rootName
        )

        // Sort deterministically by filename first so the initial image displays fast and predictably.
        items.sort { lhs, rhs in
            if lhs.relativeFolder != rhs.relativeFolder {
                return lhs.relativeFolder.localizedStandardCompare(rhs.relativeFolder) == .orderedAscending
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }

        // Immediately emit first batch so UI displays photo #1 before reading EXIF on all 5,000+ photos.
        if !items.isEmpty {
            let initialCount = min(40, items.count)
            onInitialBatch(Array(items.prefix(initialCount)))
        }
        onProgress(items.count)

        // Extract lightweight EXIF headers (no image decode!) in parallel batches.
        let populated = await populateMetadata(for: items)
        if Task.isCancelled { return [] }

        var finalItems = populated
        finalItems.sort { lhs, rhs in
            if lhs.effectiveDate != rhs.effectiveDate {
                return lhs.effectiveDate < rhs.effectiveDate
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        assignBursts(to: &finalItems, thresholdSeconds: burstThresholdSeconds)
        return finalItems
    }

    private static func enumerateCandidates(
        at rootURL: URL,
        resourceKeys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions
    ) -> [(url: URL, modDate: Date, tags: [String])] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: resourceKeys,
            options: options
        ) else {
            return []
        }
        let keySet = Set(resourceKeys)
        var rawCandidates: [(url: URL, modDate: Date, tags: [String])] = []
        rawCandidates.reserveCapacity(4096)

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension
            guard SupportedExtensions.isSupported(ext) else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: keySet),
                  values.isRegularFile == true else { continue }

            let modDate = values.contentModificationDate ?? values.creationDate ?? Date.distantPast
            let tags = values.tagNames ?? []
            rawCandidates.append((fileURL.standardizedFileURL, modDate, tags))
        }
        return rawCandidates
    }

    /// Pure helper exposed for unit testing: pairs RAW and JPEG/HEIC files sharing the same
    /// directory and case-insensitive basename.
    static func pairFiles(
        _ candidates: [(url: URL, modDate: Date, tags: [String])],
        rootPath: String,
        rootName: String
    ) -> [PhotoItem] {
        var groups: [PairKey: [(url: URL, modDate: Date, tags: [String])]] = [:]
        groups.reserveCapacity(candidates.count)

        for entry in candidates {
            let dir = entry.url.deletingLastPathComponent().path
            let base = entry.url.deletingPathExtension().lastPathComponent.lowercased()
            let key = PairKey(directoryPath: dir, lowerBaseName: base)
            groups[key, default: []].append(entry)
        }

        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var items: [PhotoItem] = []
        items.reserveCapacity(groups.count)

        for (key, entries) in groups {
            // Sort so standard image (JPEG/HEIC) comes first for fast preview rendering.
            let sorted = entries.sorted { a, b in
                let aStd = SupportedExtensions.isStandardImage(a.url.pathExtension)
                let bStd = SupportedExtensions.isStandardImage(b.url.pathExtension)
                if aStd != bStd { return aStd }
                return a.url.pathExtension.lowercased() < b.url.pathExtension.lowercased()
            }

            guard let primary = sorted.first else { continue }
            let hasRAW = sorted.contains { SupportedExtensions.isRAW($0.url.pathExtension) }
            let hasStandard = sorted.contains { SupportedExtensions.isStandardImage($0.url.pathExtension) }
            let isPaired = hasRAW && hasStandard

            let dirPath = key.directoryPath
            let relativeFolder: String
            if dirPath == rootPath {
                relativeFolder = "."
            } else if dirPath.hasPrefix(normalizedRoot) {
                relativeFolder = String(dirPath.dropFirst(normalizedRoot.count))
            } else {
                relativeFolder = URL(fileURLWithPath: dirPath).lastPathComponent
            }

            let folderLabel = (relativeFolder == ".") ? rootName : relativeFolder
            let itemID: String
            if relativeFolder == "." {
                itemID = key.lowerBaseName
            } else {
                itemID = "\(relativeFolder)/\(key.lowerBaseName)"
            }

            let combinedTags = sorted.flatMap(\.tags)
            let resolvedTag = PhotoTag.resolve(from: combinedTags)
            let earliestDate = sorted.map(\.modDate).min() ?? primary.modDate

            let item = PhotoItem(
                id: itemID,
                displayName: primary.url.lastPathComponent,
                relativeFolder: relativeFolder,
                folderLabel: folderLabel,
                previewURL: primary.url,
                fileURLs: sorted.map(\.url),
                hasRAW: hasRAW,
                isPaired: isPaired,
                fileDate: earliestDate,
                metadata: PhotoMetadata(),
                tag: resolvedTag
            )
            items.append(item)
        }
        return items
    }

    /// Pure helper exposed for unit testing: assigns sequential burst IDs to consecutive items
    /// in the same folder captured within `thresholdSeconds`.
    static func assignBursts(to items: inout [PhotoItem], thresholdSeconds: Double) {
        guard !items.isEmpty else { return }
        // Reset existing burst info first.
        for i in items.indices {
            items[i].burstID = nil
            items[i].burstIndex = 1
            items[i].burstCount = 1
        }
        guard thresholdSeconds > 0 else { return }

        var nextBurstID = 1
        var runStart = 0

        func finalizeRun(start: Int, end: Int) {
            let count = end - start + 1
            guard count >= 2 else { return }
            let id = nextBurstID
            nextBurstID += 1
            for offset in 0..<count {
                items[start + offset].burstID = id
                items[start + offset].burstIndex = offset + 1
                items[start + offset].burstCount = count
            }
        }

        for i in 1..<items.count {
            let prev = items[i - 1]
            let curr = items[i]
            let sameFolder = prev.relativeFolder == curr.relativeFolder
            let delta = abs(curr.effectiveDate.timeIntervalSince(prev.effectiveDate))
            if sameFolder && delta <= thresholdSeconds {
                continue
            } else {
                finalizeRun(start: runStart, end: i - 1)
                runStart = i
            }
        }
        finalizeRun(start: runStart, end: items.count - 1)
    }

    // MARK: - Concurrent EXIF Extraction

    private static func populateMetadata(for items: [PhotoItem]) async -> [PhotoItem] {
        var result = items
        let urls = items.map(\.previewURL)
        let total = urls.count
        let workerCount = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        let chunkSize = max(1, (total + workerCount - 1) / workerCount)

        let chunks = await withTaskGroup(of: (Int, [PhotoMetadata]).self) { group in
            for start in stride(from: 0, to: total, by: chunkSize) {
                let end = min(total, start + chunkSize)
                let slice = Array(urls[start..<end])
                group.addTask {
                    var metas: [PhotoMetadata] = []
                    metas.reserveCapacity(slice.count)
                    for url in slice {
                        if Task.isCancelled { break }
                        metas.append(Self.readMetadata(at: url))
                    }
                    return (start, metas)
                }
            }
            var collected: [(Int, [PhotoMetadata])] = []
            for await chunk in group {
                collected.append(chunk)
            }
            return collected
        }

        if Task.isCancelled { return items }
        for (start, metas) in chunks {
            for (offset, meta) in metas.enumerated() {
                let idx = start + offset
                if idx < result.count {
                    result[idx].metadata = meta
                }
            }
        }
        return result
    }

    /// Reads EXIF headers only via `CGImageSourceCopyPropertiesAtIndex` — does NOT decode pixels.
    static func readMetadata(at url: URL) -> PhotoMetadata {
        var meta = PhotoMetadata()
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return meta
        }

        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // Swap dimensions for 90° / 270° rotated orientations (5, 6, 7, 8).
        if (5...8).contains(orientation) {
            meta.pixelWidth = height
            meta.pixelHeight = width
        } else {
            meta.pixelWidth = width
            meta.pixelHeight = height
        }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            meta.cameraModel = tiff[kCGImagePropertyTIFFModel] as? String
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            meta.fNumber = exif[kCGImagePropertyExifFNumber] as? Double
            meta.exposureTime = exif[kCGImagePropertyExifExposureTime] as? Double
            meta.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
            if let isoArray = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let first = isoArray.first {
                meta.iso = first
            } else if let isoSingle = exif[kCGImagePropertyExifISOSpeedRatings] as? Int {
                meta.iso = isoSingle
            }
            if let dateStr = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                let subsec = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String
                meta.captureDate = parseExifDate(dateStr, subsec: subsec)
            } else if let dateStr = exif[kCGImagePropertyExifDateTimeDigitized] as? String {
                meta.captureDate = parseExifDate(dateStr, subsec: nil)
            }
        }

        if meta.captureDate == nil,
           let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let dateStr = tiff[kCGImagePropertyTIFFDateTime] as? String {
            meta.captureDate = parseExifDate(dateStr, subsec: nil)
        }

        return meta
    }

    /// Thread-safe EXIF timestamp parser supporting sub-second precision for accurate burst detection.
    private static func parseExifDate(_ string: String, subsec: String?) -> Date? {
        // Format: "yyyy:MM:dd HH:mm:ss"
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 19 else { return nil }

        let bytes = Array(trimmed.utf8)
        func parseInt(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var value = 0
            for i in start..<(start + count) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }

        guard let year = parseInt(0, 4),
              let month = parseInt(5, 2),
              let day = parseInt(8, 2),
              let hour = parseInt(11, 2),
              let minute = parseInt(14, 2),
              let second = parseInt(17, 2) else {
            return nil
        }

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        if let subsec = subsec?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subsec.isEmpty,
           let frac = Double("0.\(subsec)") {
            comps.nanosecond = Int(frac * 1_000_000_000)
        }
        return comps.date
    }
}
