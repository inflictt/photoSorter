import Foundation
import AppKit
import SwiftUI
import Combine

struct FolderSummary: Identifiable, Hashable, Sendable {
    let relativeFolder: String
    let label: String
    let totalCount: Int
    let taggedCount: Int
    let keepPlusCount: Int
    var id: String { relativeFolder }
}

struct TallyCounts: Sendable {
    var total: Int = 0
    var untagged: Int = 0
    var keep: Int = 0
    var shortlist: Int = 0
    var hero: Int = 0
    var maybe: Int = 0
    var reject: Int = 0

    var keepPlus: Int { keep + shortlist + hero }
    var shortlistPlus: Int { shortlist + hero }
    var reviewed: Int { total - untagged }
    var progress: Double {
        total == 0 ? 0 : Double(reviewed) / Double(total)
    }
    var progressPercent: Int {
        Int((progress * 100.0).rounded())
    }
}

@MainActor
final class PhotoStore: ObservableObject {
    // MARK: - Published State

    @Published private(set) var rootFolderURL: URL?
    @Published private(set) var allPhotos: [PhotoItem] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var scanCount: Int = 0
    @Published private(set) var isIndexingEXIF: Bool = false

    @Published var filter: PhotoFilter = .all {
        didSet {
            guard oldValue != filter else { return }
            rebuildFilteredList(keepFocusIfPossible: true)
            scheduleSessionSave()
        }
    }

    /// nil = All subfolders combined
    @Published var folderFilter: String? = nil {
        didSet {
            guard oldValue != folderFilter else { return }
            rebuildFilteredList(keepFocusIfPossible: true)
            scheduleSessionSave()
        }
    }

    @Published var groupMode: GroupMode = .folder {
        didSet {
            guard oldValue != groupMode else { return }
            rebuildSections()
            scheduleSessionSave()
        }
    }

    @Published var sortOrder: SortOrder = .chronological {
        didSet {
            guard oldValue != sortOrder else { return }
            rebuildFilteredList(keepFocusIfPossible: true)
            scheduleSessionSave()
        }
    }

    @Published var viewMode: ViewMode = .loupe {
        didSet {
            guard oldValue != viewMode else { return }
            notifyCast()
        }
    }
    @Published private(set) var filteredPhotos: [PhotoItem] = []
    @Published private(set) var sections: [PhotoSection] = []
    @Published private(set) var folderSummaries: [FolderSummary] = []
    @Published private(set) var tallies: TallyCounts = TallyCounts()

    @Published var currentIndex: Int = 0 {
        didSet {
            guard oldValue != currentIndex else { return }
            updatePrefetch()
            notifyCast()
            scheduleSessionSave()
        }
    }

    /// Multi-selection in Grid view (photo IDs)
    @Published var selectedIDs: Set<String> = []
    /// Photo IDs currently loaded in Compare Mode (2...4)
    @Published var compareIDs: [String] = []

    /// Zoom state for Loupe Canvas
    @Published var isZoomed: Bool = false
    @Published var currentFaceIndex: Int = 0

    /// Battle / Elo state
    @Published private(set) var eloRanker = EloRanker()
    @Published private(set) var battlePair: (left: String, right: String)?
    private var lastBattlePair: (String, String)?
    private var battleUndoStack: [(left: String, right: String, prevLeft: Double, prevRight: Double)] = []

    /// UI flags & sheets
    @Published var preferences: AppPreferences
    @Published var showExportSheet: Bool = false
    @Published var showShortcutsSheet: Bool = false
    @Published var showSettingsSheet: Bool = false
    @Published var toastMessage: String?
    @Published var errorMessage: String?
    @Published private(set) var recentFolders: [String] = []
    @Published private(set) var canUndo: Bool = false

    /// Incremented whenever the cache updates so lightweight views refresh cleanly.
    @Published private(set) var folderRevision: Int = 0
    @Published var showTVCastPopover: Bool = false

    let tvCast = TVCastServer()
    let updater = UpdateService()

    // MARK: - Private Internals

    private var indexByID: [String: Int] = [:]
    private var undoStack: [UndoEntry] = []
    private var scanTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let sessionStore = SessionStore.shared
    let imageCache = ImageCacheManager.shared

    var currentPhoto: PhotoItem? {
        guard filteredPhotos.indices.contains(currentIndex) else { return nil }
        return filteredPhotos[currentIndex]
    }

    var currentDisplayPixelSize: Int {
        ImageCacheManager.recommendedDisplayPixelSize()
    }

    var hasSubfolders: Bool {
        folderSummaries.count > 1
    }

    init() {
        let prefs = sessionStore.loadPreferences()
        self.preferences = prefs
        self.recentFolders = sessionStore.loadRecentFolders()
        imageCache.updateBudget(mb: prefs.cacheBudgetMB)
        tvCast.attach(to: self)
        if prefs.autoCheckUpdates {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run {
                    self?.updater.checkForUpdates(silent: true)
                }
            }
        }
    }

    private func notifyCast() {
        if tvCast.isRunning {
            tvCast.publish(from: self)
        }
    }

    // MARK: - Preferences

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let oldSubfolders = preferences.includeSubfolders
        let oldBurst = preferences.burstThresholdSeconds
        let oldBudget = preferences.cacheBudgetMB

        mutate(&preferences)
        sessionStore.savePreferences(preferences)

        if preferences.cacheBudgetMB != oldBudget {
            imageCache.updateBudget(mb: preferences.cacheBudgetMB)
        }
        if preferences.burstThresholdSeconds != oldBurst {
            recomputeBursts()
        }
        if preferences.includeSubfolders != oldSubfolders, let url = rootFolderURL {
            openFolder(url)
        }
    }

    func toggleHUD() {
        preferences.showHUD.toggle()
        sessionStore.savePreferences(preferences)
    }

    func toggleFilmstrip() {
        preferences.showFilmstrip.toggle()
        sessionStore.savePreferences(preferences)
    }

    // MARK: - Folder Opening & Scanning

    func promptOpenFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Folder"
        panel.message = "Choose a folder of photos to cull (subfolders can be grouped by event)."
        if panel.runModal() == .OK, let url = panel.url {
            openFolder(url)
        }
    }

    func openFolder(_ url: URL) {
        let standardized = url.standardizedFileURL
        scanTask?.cancel()
        imageCache.clearAll()
        Task { await FaceDetector.shared.clear() }

        rootFolderURL = standardized
        allPhotos = []
        filteredPhotos = []
        sections = []
        folderSummaries = []
        indexByID = [:]
        selectedIDs = []
        compareIDs = []
        undoStack = []
        canUndo = false
        battlePair = nil
        battleUndoStack = []
        isZoomed = false
        currentIndex = 0
        scanCount = 0
        isScanning = true
        isIndexingEXIF = true
        errorMessage = nil

        sessionStore.recordRecentFolder(standardized.path)
        recentFolders = sessionStore.loadRecentFolders()

        let savedSession = sessionStore.loadSession(for: standardized.path)
        if let saved = savedSession {
            eloRanker = EloRanker(
                ratings: saved.eloRatings,
                comparisons: saved.eloComparisons,
                totalBattles: saved.totalBattles
            )
            filter = saved.lastFilter
            folderFilter = saved.lastFolderFilter
            groupMode = saved.lastGroupMode
            sortOrder = saved.lastSortOrder
        } else {
            eloRanker = EloRanker()
            filter = .all
            folderFilter = nil
            groupMode = .folder
            sortOrder = .chronological
        }

        let includeSub = preferences.includeSubfolders
        let burstThreshold = preferences.burstThresholdSeconds
        let savedLastPhotoID = savedSession?.lastPhotoID
        final class WeakStoreRef: @unchecked Sendable {
            weak var store: PhotoStore?
            init(_ store: PhotoStore) { self.store = store }
        }
        let storeBox = WeakStoreRef(self)

        scanTask = Task {
            var receivedInitial = false
            let result = await FolderScanner.scan(
                rootURL: standardized,
                includeSubfolders: includeSub,
                burstThresholdSeconds: burstThreshold,
                onProgress: { count in
                    Task { @MainActor in
                        storeBox.store?.scanCount = count
                    }
                },
                onInitialBatch: { initial in
                    Task { @MainActor in
                        guard let store = storeBox.store, !Task.isCancelled, !receivedInitial else { return }
                        receivedInitial = true
                        store.applyScannedPhotos(initial, isFinal: false, restorePhotoID: savedLastPhotoID)
                    }
                }
            )

            await MainActor.run {
                guard let store = storeBox.store, !Task.isCancelled else { return }
                store.applyScannedPhotos(result, isFinal: true, restorePhotoID: savedLastPhotoID)
                store.isScanning = false
                store.isIndexingEXIF = false
                if !store.hasSubfolders && store.groupMode == .folder {
                    // Single flat folder: switch default grouping to Burst for smarter view
                    store.groupMode = .burst
                }
                if store.viewMode == .battle {
                    store.prepareNextBattlePair()
                }
                store.showToast("Loaded \(result.count) photos")
            }
        }
    }

    func rescanCurrentFolder() {
        guard let url = rootFolderURL else { return }
        openFolder(url)
    }

    private func applyScannedPhotos(_ items: [PhotoItem], isFinal: Bool, restorePhotoID: String?) {
        let prevPhotoID = currentPhoto?.id ?? restorePhotoID

        allPhotos = items
        rebuildIndex()
        recomputeTalliesAndFolders()

        // Ensure saved folderFilter still exists once scan finishes.
        if isFinal, let activeFolder = folderFilter,
           !folderSummaries.contains(where: { $0.relativeFolder == activeFolder }) {
            folderFilter = nil
        }

        rebuildFilteredList(keepFocusIfPossible: false, targetPhotoID: prevPhotoID)
        folderRevision += 1
        updatePrefetch()
        notifyCast()
    }

    private func recomputeBursts() {
        guard !allPhotos.isEmpty else { return }
        var copy = allPhotos.sorted { lhs, rhs in
            if lhs.relativeFolder != rhs.relativeFolder {
                return lhs.relativeFolder < rhs.relativeFolder
            }
            if lhs.effectiveDate != rhs.effectiveDate {
                return lhs.effectiveDate < rhs.effectiveDate
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        FolderScanner.assignBursts(to: &copy, thresholdSeconds: preferences.burstThresholdSeconds)
        allPhotos = copy
        rebuildIndex()
        rebuildFilteredList(keepFocusIfPossible: true)
    }

    // MARK: - Indexing, Filtering, Grouping

    private func rebuildIndex() {
        indexByID.removeAll(keepingCapacity: true)
        for (idx, item) in allPhotos.enumerated() {
            indexByID[item.id] = idx
        }
    }

    private func recomputeTalliesAndFolders() {
        var t = TallyCounts()
        var folderMap: [String: (label: String, total: Int, tagged: Int, keepPlus: Int)] = [:]

        for item in allPhotos {
            t.total += 1
            switch item.tag {
            case .none: t.untagged += 1
            case .keep: t.keep += 1
            case .shortlist: t.shortlist += 1
            case .hero: t.hero += 1
            case .maybe: t.maybe += 1
            case .reject: t.reject += 1
            }

            let key = item.relativeFolder
            var bucket = folderMap[key] ?? (item.folderLabel, 0, 0, 0)
            bucket.total += 1
            if item.tag != nil { bucket.tagged += 1 }
            if item.tag?.isKeepOrHigher == true { bucket.keepPlus += 1 }
            folderMap[key] = bucket
        }

        tallies = t
        folderSummaries = folderMap.map { key, val in
            FolderSummary(
                relativeFolder: key,
                label: val.label,
                totalCount: val.total,
                taggedCount: val.tagged,
                keepPlusCount: val.keepPlus
            )
        }.sorted { lhs, rhs in
            if lhs.relativeFolder == "." { return true }
            if rhs.relativeFolder == "." { return false }
            return lhs.relativeFolder.localizedStandardCompare(rhs.relativeFolder) == .orderedAscending
        }
    }

    func rebuildFilteredList(keepFocusIfPossible: Bool, targetPhotoID: String? = nil) {
        let wantedID = targetPhotoID ?? (keepFocusIfPossible ? currentPhoto?.id : nil)
        let prevIndex = currentIndex

        var filtered = allPhotos.filter { item in
            if let folderFilter, item.relativeFolder != folderFilter {
                return false
            }
            return filter.matches(item.tag)
        }

        switch sortOrder {
        case .chronological:
            filtered.sort { lhs, rhs in
                if lhs.effectiveDate != rhs.effectiveDate {
                    return lhs.effectiveDate < rhs.effectiveDate
                }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        case .filename:
            filtered.sort { lhs, rhs in
                if lhs.relativeFolder != rhs.relativeFolder {
                    return lhs.relativeFolder.localizedStandardCompare(rhs.relativeFolder) == .orderedAscending
                }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        case .eloRank:
            filtered.sort { lhs, rhs in
                let ra = eloRanker.rating(for: lhs.id)
                let rb = eloRanker.rating(for: rhs.id)
                if abs(ra - rb) > 0.01 { return ra > rb }
                let ca = eloRanker.comparisonCount(for: lhs.id)
                let cb = eloRanker.comparisonCount(for: rhs.id)
                if ca != cb { return ca > cb }
                return lhs.effectiveDate < rhs.effectiveDate
            }
        }

        filteredPhotos = filtered
        rebuildSections()

        if filtered.isEmpty {
            currentIndex = 0
        } else if let wantedID, let idx = filtered.firstIndex(where: { $0.id == wantedID }) {
            currentIndex = idx
        } else {
            currentIndex = min(prevIndex, filtered.count - 1)
        }
        currentFaceIndex = 0
    }

    private func rebuildSections() {
        guard !filteredPhotos.isEmpty else {
            sections = []
            return
        }

        switch groupMode {
        case .flat:
            sections = [
                PhotoSection(
                    id: "flat",
                    title: folderFilter ?? (rootFolderURL?.lastPathComponent ?? "All Photos"),
                    subtitle: "\(filteredPhotos.count) photos",
                    accentColor: nil,
                    photos: filteredPhotos
                )
            ]

        case .folder:
            var orderedKeys: [String] = []
            var buckets: [String: [PhotoItem]] = [:]
            for item in filteredPhotos {
                if buckets[item.relativeFolder] == nil {
                    orderedKeys.append(item.relativeFolder)
                }
                buckets[item.relativeFolder, default: []].append(item)
            }
            orderedKeys.sort { a, b in
                if a == "." { return true }
                if b == "." { return false }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
            sections = orderedKeys.map { key in
                let list = buckets[key] ?? []
                let title = list.first?.folderLabel ?? key
                let subtitle = key == "." ? "Root folder" : nil
                return PhotoSection(id: "folder:\(key)", title: title, subtitle: subtitle, accentColor: nil, photos: list)
            }

        case .layer:
            let order: [(id: String, title: String, color: Color?, match: (PhotoTag?) -> Bool)] = [
                ("hero", "Hero", PhotoTag.hero.color, { $0 == .hero }),
                ("shortlist", "Shortlist", PhotoTag.shortlist.color, { $0 == .shortlist }),
                ("keep", "Keep", PhotoTag.keep.color, { $0 == .keep }),
                ("maybe", "Maybe", PhotoTag.maybe.color, { $0 == .maybe }),
                ("untagged", "Untagged", .secondary, { $0 == nil }),
                ("reject", "Reject", PhotoTag.reject.color, { $0 == .reject })
            ]
            sections = order.compactMap { group in
                let list = filteredPhotos.filter { group.match($0.tag) }
                guard !list.isEmpty else { return nil }
                return PhotoSection(id: "layer:\(group.id)", title: group.title, subtitle: nil, accentColor: group.color, photos: list)
            }

        case .burst:
            var result: [PhotoSection] = []
            var burstBuckets: [Int: [PhotoItem]] = [:]
            var singles: [PhotoItem] = []

            for item in filteredPhotos {
                if let bid = item.burstID, item.burstCount > 1 {
                    burstBuckets[bid, default: []].append(item)
                } else {
                    singles.append(item)
                }
            }

            let timeFormatter = DateFormatter()
            timeFormatter.timeStyle = .medium
            timeFormatter.dateStyle = .none

            let sortedBurstIDs = burstBuckets.keys.sorted { a, b in
                let da = burstBuckets[a]?.first?.effectiveDate ?? .distantPast
                let db = burstBuckets[b]?.first?.effectiveDate ?? .distantPast
                return da < db
            }
            for bid in sortedBurstIDs {
                let list = burstBuckets[bid] ?? []
                guard let first = list.first else { continue }
                let label = "Burst · \(list.count) shots"
                let sub = "\(first.folderLabel)  ·  \(timeFormatter.string(from: first.effectiveDate))"
                result.append(PhotoSection(id: "burst:\(bid)", title: label, subtitle: sub, accentColor: .orange, photos: list))
            }
            if !singles.isEmpty {
                result.append(PhotoSection(id: "burst:singles", title: "Individual Shots", subtitle: "\(singles.count) photos", accentColor: nil, photos: singles))
            }
            sections = result
        }
    }

    // MARK: - Navigation

    func nextPhoto() {
        guard !filteredPhotos.isEmpty else { return }
        if currentIndex < filteredPhotos.count - 1 {
            currentIndex += 1
            isZoomed = false
            currentFaceIndex = 0
        }
    }

    func previousPhoto() {
        guard !filteredPhotos.isEmpty else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            isZoomed = false
            currentFaceIndex = 0
        }
    }

    func jumpTo(photoID: String) {
        if let idx = filteredPhotos.firstIndex(where: { $0.id == photoID }) {
            currentIndex = idx
            isZoomed = false
            currentFaceIndex = 0
        }
    }

    func openInLoupe(photoID: String) {
        jumpTo(photoID: photoID)
        viewMode = .loupe
    }

    func cycleFaceZoom() {
        guard let photo = currentPhoto else { return }
        Task {
            if let faces = await FaceDetector.shared.cachedFaces(for: photo.id), !faces.isEmpty {
                await MainActor.run {
                    self.currentFaceIndex = (self.currentFaceIndex + 1) % faces.count
                    self.isZoomed = true
                }
            }
        }
    }

    // MARK: - Tagging & Undo (Optimistic 0ms UI + Serial Actor Disk Write)

    func tagCurrent(with newTag: PhotoTag?, advance: Bool) {
        guard let photo = currentPhoto else { return }
        let prevIndex = currentIndex
        let prevID = photo.id
        applyTagChange(to: [photo.id], newTag: newTag, focusID: prevID, label: newTag?.displayName ?? "Clear")

        if advance {
            if filter == .all || filter.matches(newTag) {
                if currentIndex < filteredPhotos.count - 1 {
                    currentIndex += 1
                }
            } else {
                // Photo was filtered out (e.g. tagging inside Untagged filter) — clamp at same slot.
                if !filteredPhotos.isEmpty {
                    currentIndex = min(prevIndex, filteredPhotos.count - 1)
                }
            }
            isZoomed = false
            currentFaceIndex = 0
        }
    }

    func tagPhotos(ids: [String], with newTag: PhotoTag?, label: String? = nil) {
        guard let first = ids.first else { return }
        applyTagChange(to: ids, newTag: newTag, focusID: first, label: label ?? (newTag?.displayName ?? "Clear"))
        if ids.count > 1 {
            let name = newTag?.displayName ?? "Untagged"
            showToast("Marked \(ids.count) photos as \(name)")
        }
    }

    func tagSelectedInGrid(with newTag: PhotoTag?) {
        let targets = Array(selectedIDs)
        guard !targets.isEmpty else { return }
        tagPhotos(ids: targets, with: newTag)
    }

    private func applyTagChange(to ids: [String], newTag: PhotoTag?, focusID: String, label: String) {
        var changes: [UndoChange] = []
        var writeJobs: [(id: String, previous: PhotoTag?, urls: [URL])] = []

        for id in ids {
            guard let idx = indexByID[id] else { continue }
            let previous = allPhotos[idx].tag
            guard previous != newTag else { continue }

            allPhotos[idx].tag = newTag
            changes.append(UndoChange(photoID: id, previousTag: previous, newTag: newTag))
            writeJobs.append((id, previous, allPhotos[idx].fileURLs))
        }

        guard !changes.isEmpty else { return }

        undoStack.append(UndoEntry(label: label, changes: changes, focusPhotoID: focusID))
        if undoStack.count > 200 { undoStack.removeFirst() }
        canUndo = !undoStack.isEmpty

        recomputeTalliesAndFolders()
        rebuildFilteredList(keepFocusIfPossible: true)
        folderRevision += 1
        notifyCast()
        scheduleSessionSave()

        // Async serial Finder tag write (preserves non-app tags and sets real color dots).
        Task {
            for job in writeJobs {
                do {
                    try await FinderTagService.shared.apply(tag: newTag, to: job.urls)
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if let idx = self.indexByID[job.id] {
                            self.allPhotos[idx].tag = job.previous
                        }
                        self.recomputeTalliesAndFolders()
                        self.rebuildFilteredList(keepFocusIfPossible: true)
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    func undoLastAction() {
        guard let entry = undoStack.popLast() else { return }
        canUndo = !undoStack.isEmpty

        var writeJobs: [(urls: [URL], tag: PhotoTag?)] = []
        for change in entry.changes {
            guard let idx = indexByID[change.photoID] else { continue }
            allPhotos[idx].tag = change.previousTag
            writeJobs.append((allPhotos[idx].fileURLs, change.previousTag))
        }

        recomputeTalliesAndFolders()
        rebuildFilteredList(keepFocusIfPossible: false, targetPhotoID: entry.focusPhotoID)
        folderRevision += 1
        notifyCast()

        if !filteredPhotos.contains(where: { $0.id == entry.focusPhotoID }) {
            filter = .all
            if let idx = filteredPhotos.firstIndex(where: { $0.id == entry.focusPhotoID }) {
                currentIndex = idx
            }
        }

        showToast("Undid \(entry.label)")
        Task {
            for job in writeJobs {
                try? await FinderTagService.shared.apply(tag: job.tag, to: job.urls)
            }
        }
    }

    // MARK: - Compare Mode (`C`)

    func toggleCompareMode() {
        if viewMode == .compare {
            viewMode = .loupe
            return
        }
        enterCompareMode()
    }

    func enterCompareMode(explicitIDs: [String]? = nil) {
        if let explicitIDs, explicitIDs.count >= 2 {
            compareIDs = Array(explicitIDs.prefix(4))
            viewMode = .compare
            return
        }

        // If user multi-selected 2–4 shots in Grid view, compare those directly.
        if viewMode == .grid && selectedIDs.count >= 2 {
            let ordered = filteredPhotos.map(\.id).filter { selectedIDs.contains($0) }
            compareIDs = Array(ordered.prefix(4))
            viewMode = .compare
            return
        }

        // Auto-load current burst (up to 4 shots) or current + next consecutive frames.
        guard let photo = currentPhoto else { return }
        var picks: [String] = []
        if let bid = photo.burstID, photo.burstCount >= 2 {
            let burstMembers = filteredPhotos.filter { $0.burstID == bid }.map(\.id)
            if let pos = burstMembers.firstIndex(of: photo.id) {
                let start = max(0, min(pos, burstMembers.count - min(4, burstMembers.count)))
                picks = Array(burstMembers[start..<min(burstMembers.count, start + 4)])
            } else {
                picks = Array(burstMembers.prefix(4))
            }
        }
        if picks.count < 2 {
            let start = max(0, min(currentIndex, filteredPhotos.count - min(2, filteredPhotos.count)))
            let end = min(filteredPhotos.count, start + 4)
            picks = filteredPhotos[start..<end].map(\.id)
        }

        guard picks.count >= 2 else {
            showToast("Need at least 2 photos to compare")
            return
        }
        compareIDs = picks
        viewMode = .compare
        notifyCast()
    }

    func comparePhotos() -> [PhotoItem] {
        compareIDs.compactMap { id in
            guard let idx = indexByID[id] else { return nil }
            return allPhotos[idx]
        }
    }

    // MARK: - Battle / Elo Mode (`B`)

    func toggleBattleMode() {
        if viewMode == .battle {
            viewMode = .loupe
            return
        }
        viewMode = .battle
        prepareNextBattlePair()
    }

    func prepareNextBattlePair() {
        let candidates = filteredPhotos.map(\.id)
        battlePair = eloRanker.nextPair(from: candidates, excluding: lastBattlePair)
        notifyCast()
    }

    func recordBattle(outcome: EloRanker.Outcome) {
        guard let pair = battlePair else { return }
        let previous = eloRanker.record(leftID: pair.left, rightID: pair.right, outcome: outcome)
        battleUndoStack.append((pair.left, pair.right, previous.prevLeft, previous.prevRight))
        if battleUndoStack.count > 100 { battleUndoStack.removeFirst() }
        lastBattlePair = pair
        prepareNextBattlePair()
        if sortOrder == .eloRank {
            rebuildFilteredList(keepFocusIfPossible: true)
        }
        scheduleSessionSave()
    }

    func undoLastBattle() {
        guard let last = battleUndoStack.popLast() else { return }
        eloRanker.undo(leftID: last.left, rightID: last.right, prevLeft: last.prevLeft, prevRight: last.prevRight)
        battlePair = (last.left, last.right)
        scheduleSessionSave()
        showToast("Undid last battle")
    }

    func demoteBothInBattle() {
        guard let pair = battlePair else { return }
        let lowerTag: PhotoTag?
        let leftTag = photo(withID: pair.left)?.tag
        if leftTag == .hero {
            lowerTag = .shortlist
        } else if leftTag == .shortlist {
            lowerTag = .keep
        } else {
            lowerTag = .maybe
        }
        tagPhotos(ids: [pair.left, pair.right], with: lowerTag, label: "Demote both")
        prepareNextBattlePair()
    }

    func promoteTopByElo(count: Int, to tag: PhotoTag) {
        let candidates = filteredPhotos.map(\.id)
        let ranked = eloRanker.ranked(candidateIDs: candidates)
        let top = Array(ranked.prefix(max(0, count)))
        guard !top.isEmpty else { return }
        tagPhotos(ids: top, with: tag, label: "Promote Top \(top.count) → \(tag.displayName)")
        showToast("Promoted top \(top.count) photos to \(tag.displayName)")
    }

    func resetEloRatings() {
        eloRanker = EloRanker()
        battleUndoStack = []
        lastBattlePair = nil
        prepareNextBattlePair()
        scheduleSessionSave()
        showToast("Reset Battle rankings")
    }

    func rankedPhotos(matching targetFilter: PhotoFilter, limit: Int? = nil) -> [PhotoItem] {
        let matching = allPhotos.filter { item in
            if let folderFilter, item.relativeFolder != folderFilter { return false }
            return targetFilter.matches(item.tag)
        }
        let sorted = matching.sorted { a, b in
            let ra = eloRanker.rating(for: a.id)
            let rb = eloRanker.rating(for: b.id)
            if abs(ra - rb) > 0.01 { return ra > rb }
            return a.effectiveDate < b.effectiveDate
        }
        if let limit, limit > 0 {
            return Array(sorted.prefix(limit))
        }
        return sorted
    }

    func photo(withID id: String) -> PhotoItem? {
        guard let idx = indexByID[id] else { return nil }
        return allPhotos[idx]
    }

    // MARK: - Trash Cleanup Sync

    func removeItemsFromMemory(ids: Set<String>) {
        allPhotos.removeAll { ids.contains($0.id) }
        selectedIDs.subtract(ids)
        compareIDs.removeAll { ids.contains($0) }
        rebuildIndex()
        recomputeTalliesAndFolders()
        rebuildFilteredList(keepFocusIfPossible: true)
        folderRevision += 1
    }

    // MARK: - Prefetching

    func updatePrefetch() {
        guard !filteredPhotos.isEmpty else { return }
        imageCache.updatePrefetchWindow(
            around: currentIndex,
            in: filteredPhotos,
            maxPixelSize: currentDisplayPixelSize
        )
    }

    // MARK: - Persistence & Toast

    private func scheduleSessionSave() {
        guard let root = rootFolderURL else { return }
        saveTask?.cancel()
        let snapshot = FolderSessionData(
            folderPath: root.path,
            lastPhotoID: currentPhoto?.id,
            lastFilter: filter,
            lastFolderFilter: folderFilter,
            lastGroupMode: groupMode,
            lastSortOrder: sortOrder,
            lastUpdated: Date(),
            eloRatings: eloRanker.ratings,
            eloComparisons: eloRanker.comparisons,
            totalBattles: eloRanker.totalBattles
        )
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            sessionStore.saveSession(snapshot)
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
}
