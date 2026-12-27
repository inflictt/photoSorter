import Foundation
import Darwin

/// Manages reading and writing color-coded native macOS Finder tags on a serial actor.
/// Preserves any unrelated user-assigned Finder tags and updates paired RAW+JPEG files atomically per photo.
actor FinderTagService {
    static let shared = FinderTagService()

    private static let userTagsXattr = "com.apple.metadata:_kMDItemUserTags"

    /// Pure helper exposed for unit testing: merges an app-managed tag into existing Finder tag entries
    /// (format: `"TagName"` or `"TagName\ncolorIndex"`), preserving all unrelated user tags.
    nonisolated static func mergeTagEntries(existing: [String], newTag: PhotoTag?) -> [String] {
        var preserved: [String] = []
        for entry in existing {
            let name = entry.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? entry
            if !PhotoTag.allTagNames.contains(name) {
                preserved.append(entry)
            }
        }
        if let newTag {
            preserved.append("\(newTag.rawValue)\n\(newTag.finderColorIndex)")
        }
        return preserved
    }

    /// Reads the raw tag names (without color suffix) from a file URL.
    nonisolated static func readTagNames(at url: URL) -> [String] {
        if let values = try? url.resourceValues(forKeys: [.tagNamesKey]),
           let names = values.tagNames, !names.isEmpty {
            return names
        }
        return readRawUserTagEntries(at: url).map { entry in
            entry.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? entry
        }
    }

    /// Resolves the highest-precedence PhotoTag present across a set of paired URLs.
    nonisolated static func resolveTag(for urls: [URL]) -> PhotoTag? {
        var combined: [String] = []
        for url in urls {
            combined.append(contentsOf: readTagNames(at: url))
        }
        return PhotoTag.resolve(from: combined)
    }

    /// Writes the new layer tag (or clears app tags if nil) to all paired URLs.
    /// Throws if writing fails on any file in the group.
    func apply(tag: PhotoTag?, to urls: [URL]) throws {
        var lastError: Error?
        for url in urls {
            do {
                try Self.writeTag(tag, to: url)
            } catch {
                lastError = error
            }
        }
        if let lastError {
            throw lastError
        }
    }

    private static func writeTag(_ tag: PhotoTag?, to url: URL) throws {
        let existingEntries = readRawUserTagEntries(at: url)
        let mergedEntries = mergeTagEntries(existing: existingEntries, newTag: tag)
        let plainNames = mergedEntries.map { entry in
            entry.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? entry
        }

        // Write standard Finder resource value first so Finder/Spotlight stay consistent (NSURL works on macOS 10.9+).
        try (url as NSURL).setResourceValue(plainNames, forKey: .tagNamesKey)

        // Then write the color-coded xattr plist so macOS Finder displays real color dots
        // (Green=Keep, Blue=Shortlist, Purple=Hero, Yellow=Maybe, Red=Reject).
        if mergedEntries.isEmpty {
            _ = removexattr(url.path, userTagsXattr, 0)
        } else {
            let plistData = try PropertyListSerialization.data(
                fromPropertyList: mergedEntries,
                format: .binary,
                options: 0
            )
            let result = plistData.withUnsafeBytes { rawBuffer -> Int32 in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                return setxattr(url.path, userTagsXattr, baseAddress, rawBuffer.count, 0, 0)
            }
            if result != 0 {
                let code = errno
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(code),
                    userInfo: [
                        NSLocalizedDescriptionKey: "Failed to write Finder tag color to \(url.lastPathComponent) (errno \(code))."
                    ]
                )
            }
        }
    }

    private static func readRawUserTagEntries(at url: URL) -> [String] {
        let path = url.path
        let length = getxattr(path, userTagsXattr, nil, 0, 0, 0)
        guard length > 0 else {
            // Fall back to plain tag names if xattr wasn't present yet.
            if let values = try? url.resourceValues(forKeys: [.tagNamesKey]),
               let names = values.tagNames {
                return names
            }
            return []
        }

        var buffer = Data(count: length)
        let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> ssize_t in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            return getxattr(path, userTagsXattr, baseAddress, length, 0, 0)
        }
        guard bytesRead > 0 else { return [] }

        guard let plist = try? PropertyListSerialization.propertyList(
            from: buffer.prefix(bytesRead),
            options: [],
            format: nil
        ) as? [String] else {
            return []
        }
        return plist
    }
}
