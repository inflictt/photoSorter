import Foundation
import SwiftUI

// MARK: - App Layers / Tags

/// Mutually exclusive curation layers mapped to real color-coded macOS Finder tags.
/// Funnel: Keep (Green) -> Shortlist (Blue) -> Hero (Purple), alongside Maybe (Yellow) and Reject (Red).
enum PhotoTag: String, CaseIterable, Codable, Identifiable, Sendable {
    case hero = "Hero"
    case shortlist = "Shortlist"
    case keep = "Keep"
    case maybe = "Maybe"
    case reject = "Reject"

    var id: String { rawValue }

    var displayName: String { rawValue }

    var shortcutHint: String {
        switch self {
        case .keep: return "A / 1"
        case .maybe: return "S"
        case .reject: return "D"
        case .shortlist: return "2"
        case .hero: return "3"
        }
    }

    var systemImage: String {
        switch self {
        case .hero: return "crown.fill"
        case .shortlist: return "star.fill"
        case .keep: return "checkmark.circle.fill"
        case .maybe: return "questionmark.circle.fill"
        case .reject: return "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .hero: return Color(red: 0.72, green: 0.44, blue: 0.98)
        case .shortlist: return Color(red: 0.25, green: 0.62, blue: 1.0)
        case .keep: return Color(red: 0.24, green: 0.80, blue: 0.44)
        case .maybe: return Color(red: 0.98, green: 0.78, blue: 0.22)
        case .reject: return Color(red: 0.98, green: 0.34, blue: 0.36)
        }
    }

    /// macOS Finder tag color index used in `com.apple.metadata:_kMDItemUserTags`.
    /// 0=None, 1=Gray, 2=Green, 3=Purple, 4=Blue, 5=Yellow, 6=Red, 7=Orange
    var finderColorIndex: Int {
        switch self {
        case .keep: return 2
        case .hero: return 3
        case .shortlist: return 4
        case .maybe: return 5
        case .reject: return 6
        }
    }

    /// True if this tag belongs to the "Keep or higher" funnel.
    var isKeepOrHigher: Bool {
        switch self {
        case .keep, .shortlist, .hero: return true
        case .maybe, .reject: return false
        }
    }

    /// Priority when reading existing files that might carry more than one app tag.
    static let precedenceOrder: [PhotoTag] = [.hero, .shortlist, .keep, .maybe, .reject]
    static let allTagNames: Set<String> = Set(allCases.map(\.rawValue))

    static func resolve(from tagNames: [String]) -> PhotoTag? {
        let lookup = Set(tagNames)
        for tag in precedenceOrder where lookup.contains(tag.rawValue) {
            return tag
        }
        return nil
    }
}

// MARK: - Filter & View Modes

enum PhotoFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case all = "All"
    case untagged = "Untagged"
    case keepPlus = "Keep+"
    case keepOnly = "Keep"
    case shortlistPlus = "Shortlist+"
    case hero = "Hero"
    case maybe = "Maybe"
    case reject = "Reject"

    var id: String { rawValue }

    func matches(_ tag: PhotoTag?) -> Bool {
        switch self {
        case .all:
            return true
        case .untagged:
            return tag == nil
        case .keepPlus:
            return tag?.isKeepOrHigher == true
        case .keepOnly:
            return tag == .keep
        case .shortlistPlus:
            return tag == .shortlist || tag == .hero
        case .hero:
            return tag == .hero
        case .maybe:
            return tag == .maybe
        case .reject:
            return tag == .reject
        }
    }

    var accentColor: Color {
        switch self {
        case .all: return .primary
        case .untagged: return .secondary
        case .keepPlus, .keepOnly: return PhotoTag.keep.color
        case .shortlistPlus: return PhotoTag.shortlist.color
        case .hero: return PhotoTag.hero.color
        case .maybe: return PhotoTag.maybe.color
        case .reject: return PhotoTag.reject.color
        }
    }
}

enum ViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case loupe
    case grid
    case compare
    case battle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .loupe: return "Loupe"
        case .grid: return "Grid"
        case .compare: return "Compare"
        case .battle: return "Battle"
        }
    }

    var systemImage: String {
        switch self {
        case .loupe: return "photo"
        case .grid: return "square.grid.3x3"
        case .compare: return "rectangle.split.2x1"
        case .battle: return "trophy"
        }
    }
}

enum GroupMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case folder = "Folder"
    case burst = "Burst"
    case layer = "Layer"
    case flat = "Flat"

    var id: String { rawValue }
}

enum SortOrder: String, CaseIterable, Codable, Identifiable, Sendable {
    case chronological = "Capture Time"
    case filename = "Filename"
    case eloRank = "Battle Rank"

    var id: String { rawValue }
}

enum ZoomBehavior: String, CaseIterable, Codable, Identifiable, Sendable {
    case smart = "Hold to Peek / Tap to Toggle"
    case hold = "Hold Only"
    case toggle = "Tap to Toggle"

    var id: String { rawValue }
}

// MARK: - EXIF Metadata

struct PhotoMetadata: Equatable, Sendable {
    var captureDate: Date?
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var fNumber: Double?
    var exposureTime: Double?
    var iso: Int?
    var focalLength: Double?
    var cameraModel: String?

    var exposureString: String? {
        guard let t = exposureTime, t > 0 else { return nil }
        if t >= 1.0 {
            return String(format: "%.1fs", t)
        }
        let denom = Int((1.0 / t).rounded())
        return "1/\(max(denom, 1))s"
    }

    var apertureString: String? {
        guard let f = fNumber, f > 0 else { return nil }
        if f.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "f/%.0f", f)
        }
        return String(format: "f/%.1f", f)
    }

    var isoString: String? {
        guard let iso, iso > 0 else { return nil }
        return "ISO \(iso)"
    }

    var focalString: String? {
        guard let focal = focalLength, focal > 0 else { return nil }
        return String(format: "%.0fmm", focal)
    }

    var exifSummary: String {
        [apertureString, exposureString, isoString, focalString]
            .compactMap { $0 }
            .joined(separator: "  ·  ")
    }

    var dimensionsString: String? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}

// MARK: - PhotoItem

struct PhotoItem: Identifiable, Equatable, Sendable {
    /// Stable relative key used across sessions (relative path without extension when paired, or relative path).
    let id: String
    /// Display filename (prefers JPEG name when paired, otherwise primary file).
    let displayName: String
    /// Relative folder path from the opened root (e.g., "." or "01_Haldi" or "Day1/Sangeet").
    let relativeFolder: String
    /// User-friendly folder label (root folder name for ".").
    let folderLabel: String
    /// Fast-preview source URL (JPEG/HEIC if paired, otherwise RAW).
    let previewURL: URL
    /// All paired file URLs that receive Finder tags, Export, and Trash together.
    let fileURLs: [URL]
    /// True when the group contains at least one RAW file.
    let hasRAW: Bool
    /// True when both a RAW and a JPEG/HEIC are paired together.
    let isPaired: Bool
    /// File modification date fallback when EXIF timestamp is unavailable.
    let fileDate: Date
    /// Lightweight EXIF data extracted during background indexing.
    var metadata: PhotoMetadata
    /// Current app-managed layer tag (synced to Finder).
    var tag: PhotoTag?
    /// Assigned burst ID when consecutive photos fall within the burst threshold.
    var burstID: Int?
    /// 1-based index inside the burst.
    var burstIndex: Int = 1
    /// Total photo count in the burst.
    var burstCount: Int = 1

    var effectiveDate: Date {
        metadata.captureDate ?? fileDate
    }

    var isPartOfBurst: Bool {
        burstID != nil && burstCount > 1
    }

    var fileExtensionBadge: String {
        if isPaired { return "RAW+JPG" }
        return previewURL.pathExtension.uppercased()
    }

    static func == (lhs: PhotoItem, rhs: PhotoItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.tag == rhs.tag &&
        lhs.burstID == rhs.burstID &&
        lhs.burstIndex == rhs.burstIndex &&
        lhs.burstCount == rhs.burstCount &&
        lhs.metadata == rhs.metadata
    }
}

// MARK: - Grouped Section Model

struct PhotoSection: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let accentColor: Color?
    let photos: [PhotoItem]

    var totalCount: Int { photos.count }
    var taggedCount: Int { photos.reduce(0) { $0 + ($1.tag != nil ? 1 : 0) } }
    var keepPlusCount: Int { photos.reduce(0) { $0 + ($1.tag?.isKeepOrHigher == true ? 1 : 0) } }
}

// MARK: - Undo

struct UndoChange: Sendable {
    let photoID: String
    let previousTag: PhotoTag?
    let newTag: PhotoTag?
}

struct UndoEntry: Sendable {
    let label: String
    let changes: [UndoChange]
    let focusPhotoID: String
}

// MARK: - Session Persistence

struct AppPreferences: Codable, Equatable, Sendable {
    var includeSubfolders: Bool = true
    var burstThresholdSeconds: Double = 2.0
    var zoomBehavior: ZoomBehavior = .smart
    var cacheBudgetMB: Int = 1024
    var showHUD: Bool = true
    var showFilmstrip: Bool = true
    var autoCheckUpdates: Bool = true
}

struct FolderSessionData: Codable, Sendable {
    var folderPath: String
    var lastPhotoID: String?
    var lastFilter: PhotoFilter = .all
    var lastFolderFilter: String?
    var lastGroupMode: GroupMode = .folder
    var lastSortOrder: SortOrder = .chronological
    var lastUpdated: Date = Date()
    var eloRatings: [String: Double] = [:]
    var eloComparisons: [String: Int] = [:]
    var totalBattles: Int = 0
}

// MARK: - Supported Extensions

enum SupportedExtensions {
    static let standardImages: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp"
    ]
    static let rawImages: Set<String> = [
        "arw", "cr2", "cr3", "nef", "nrw", "raf", "dng", "rw2", "orf", "pef", "srw", "iiq"
    ]
    static let all: Set<String> = standardImages.union(rawImages)

    static func isSupported(_ ext: String) -> Bool {
        all.contains(ext.lowercased())
    }

    static func isRAW(_ ext: String) -> Bool {
        rawImages.contains(ext.lowercased())
    }

    static func isStandardImage(_ ext: String) -> Bool {
        standardImages.contains(ext.lowercased())
    }
}
