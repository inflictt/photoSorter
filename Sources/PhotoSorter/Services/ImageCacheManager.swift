import Foundation
import AppKit
import ImageIO

/// Explicit byte-cost-bounded LRU cache for predictable RAM usage.
final class ByteLRUCache<Key: Hashable> {
    private final class Node {
        let key: Key
        var value: CGImage
        var byteCost: Int
        var prev: Node?
        var next: Node?

        init(key: Key, value: CGImage, byteCost: Int) {
            self.key = key
            self.value = value
            self.byteCost = byteCost
        }
    }

    private var map: [Key: Node] = [:]
    private var head: Node? // Most recently used
    private var tail: Node? // Least recently used
    private(set) var currentCost: Int = 0
    private(set) var maxCost: Int
    private let lock = NSLock()

    init(maxCostBytes: Int) {
        self.maxCost = max(16 * 1024 * 1024, maxCostBytes)
    }

    func updateBudget(maxCostBytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        self.maxCost = max(16 * 1024 * 1024, maxCostBytes)
        evictIfNeeded()
    }

    func get(_ key: Key) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = map[key] else { return nil }
        moveToHead(node)
        return node.value
    }

    func set(_ value: CGImage, for key: Key, cost: Int? = nil) {
        let byteCost = cost ?? max(1, value.bytesPerRow * value.height)
        lock.lock()
        defer { lock.unlock() }

        if let existing = map[key] {
            currentCost -= existing.byteCost
            existing.value = value
            existing.byteCost = byteCost
            currentCost += byteCost
            moveToHead(existing)
        } else {
            let node = Node(key: key, value: value, byteCost: byteCost)
            map[key] = node
            insertAtHead(node)
            currentCost += byteCost
        }
        evictIfNeeded()
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        map.removeAll()
        head = nil
        tail = nil
        currentCost = 0
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return map.count
    }

    private func insertAtHead(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func moveToHead(_ node: Node) {
        guard head !== node else { return }
        if tail === node {
            tail = node.prev
        }
        node.prev?.next = node.next
        node.next?.prev = node.prev
        insertAtHead(node)
    }

    private func evictIfNeeded() {
        while currentCost > maxCost, let lru = tail {
            map.removeValue(forKey: lru.key)
            currentCost -= lru.byteCost
            if lru.prev == nil {
                head = nil
                tail = nil
            } else {
                tail = lru.prev
                tail?.next = nil
            }
        }
    }
}

/// High-speed image decoding, embedded RAW preview extraction, tiered caching,
/// and cancellation-aware prefetch windowing (+10 ahead / -5 behind).
final class ImageCacheManager: @unchecked Sendable {
    static let shared = ImageCacheManager()

    private let displayCache: ByteLRUCache<String>
    private let fullResCache: ByteLRUCache<String>
    private let thumbnailCache: ByteLRUCache<String>

    private let decodeQueue: OperationQueue
    private let thumbQueue: OperationQueue

    private var inflightPrefetch: [String: BlockOperation] = [:]
    private let prefetchLock = NSLock()

    init(budgetMB: Int = 1024) {
        let totalBytes = max(256, budgetMB) * 1024 * 1024
        // Split budget: 60% display buffers, 28% full-res zoom buffers, 12% thumbnails.
        self.displayCache = ByteLRUCache(maxCostBytes: Int(Double(totalBytes) * 0.60))
        self.fullResCache = ByteLRUCache(maxCostBytes: Int(Double(totalBytes) * 0.28))
        self.thumbnailCache = ByteLRUCache(maxCostBytes: Int(Double(totalBytes) * 0.12))

        let dQueue = OperationQueue()
        dQueue.name = "PhotoSorter.DisplayDecode"
        dQueue.qualityOfService = .userInitiated
        dQueue.maxConcurrentOperationCount = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
        self.decodeQueue = dQueue

        let tQueue = OperationQueue()
        tQueue.name = "PhotoSorter.ThumbDecode"
        tQueue.qualityOfService = .utility
        tQueue.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount))
        self.thumbQueue = tQueue
    }

    func updateBudget(mb: Int) {
        let totalBytes = max(256, mb) * 1024 * 1024
        displayCache.updateBudget(maxCostBytes: Int(Double(totalBytes) * 0.60))
        fullResCache.updateBudget(maxCostBytes: Int(Double(totalBytes) * 0.28))
        thumbnailCache.updateBudget(maxCostBytes: Int(Double(totalBytes) * 0.12))
    }

    func clearAll() {
        cancelAllPrefetch()
        displayCache.removeAll()
        fullResCache.removeAll()
        thumbnailCache.removeAll()
    }

    // MARK: - Cache Lookups (0ms synchronous)

    func cachedDisplayImage(for item: PhotoItem) -> CGImage? {
        if let full = fullResCache.get(item.id) { return full }
        return displayCache.get(item.id)
    }

    func cachedFullResImage(for item: PhotoItem) -> CGImage? {
        fullResCache.get(item.id)
    }

    func cachedThumbnail(for item: PhotoItem) -> CGImage? {
        thumbnailCache.get(item.id)
    }

    // MARK: - Async Loads

    func loadDisplayImage(for item: PhotoItem, maxPixelSize: Int) async -> CGImage? {
        if let hit = displayCache.get(item.id) {
            return hit
        }
        return await withCheckedContinuation { continuation in
            let op = BlockOperation { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let hit = self.displayCache.get(item.id) {
                    continuation.resume(returning: hit)
                    return
                }
                let img = Self.decodeImage(url: item.previewURL, maxPixelSize: maxPixelSize, preferEmbeddedPreview: item.hasRAW && !item.isPaired)
                if let img {
                    self.displayCache.set(img, for: item.id)
                }
                continuation.resume(returning: img)
            }
            op.queuePriority = .veryHigh
            op.qualityOfService = .userInteractive
            decodeQueue.addOperation(op)
        }
    }

    func loadFullResImage(for item: PhotoItem) async -> CGImage? {
        if let hit = fullResCache.get(item.id) {
            return hit
        }
        return await withCheckedContinuation { continuation in
            let op = BlockOperation { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let hit = self.fullResCache.get(item.id) {
                    continuation.resume(returning: hit)
                    return
                }
                // For pure RAW files, extract largest embedded JPEG first (massive speed win over full RAW demosaic).
                // For paired RAW+JPEG, previewURL is already the full JPEG!
                let img = Self.decodeFullImage(url: item.previewURL, isUnpairedRAW: item.hasRAW && !item.isPaired)
                if let img {
                    self.fullResCache.set(img, for: item.id)
                }
                continuation.resume(returning: img)
            }
            op.queuePriority = .veryHigh
            op.qualityOfService = .userInteractive
            decodeQueue.addOperation(op)
        }
    }

    func loadThumbnail(for item: PhotoItem, maxPixelSize: Int = 280) async -> CGImage? {
        if let hit = thumbnailCache.get(item.id) {
            return hit
        }
        return await withCheckedContinuation { continuation in
            let op = BlockOperation { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let hit = self.thumbnailCache.get(item.id) {
                    continuation.resume(returning: hit)
                    return
                }
                let img = Self.decodeImage(url: item.previewURL, maxPixelSize: maxPixelSize, preferEmbeddedPreview: true)
                if let img {
                    self.thumbnailCache.set(img, for: item.id)
                }
                continuation.resume(returning: img)
            }
            op.queuePriority = .normal
            op.qualityOfService = .utility
            thumbQueue.addOperation(op)
        }
    }

    // MARK: - Windowed Prefetching

    /// Prefetches the next 10 photos (highest priority for +1..+3) and retains previous 5.
    /// Cancels stale in-flight prefetch jobs when the user scrubs rapidly.
    func updatePrefetchWindow(around index: Int, in items: [PhotoItem], maxPixelSize: Int) {
        guard !items.isEmpty, items.indices.contains(index) else { return }

        let ahead = 10
        let behind = 5
        var wanted: [(item: PhotoItem, priority: Operation.QueuePriority)] = []
        var wantedIDs: Set<String> = []

        for offset in 1...ahead {
            let idx = index + offset
            if items.indices.contains(idx) {
                let priority: Operation.QueuePriority = offset <= 3 ? .high : .normal
                wanted.append((items[idx], priority))
                wantedIDs.insert(items[idx].id)
            }
        }
        for offset in 1...behind {
            let idx = index - offset
            if items.indices.contains(idx) {
                wanted.append((items[idx], .low))
                wantedIDs.insert(items[idx].id)
            }
        }

        prefetchLock.lock()
        // Cancel stale operations outside our new window.
        for (id, op) in inflightPrefetch where !wantedIDs.contains(id) {
            op.cancel()
            inflightPrefetch.removeValue(forKey: id)
        }
        prefetchLock.unlock()

        for entry in wanted {
            let item = entry.item
            if displayCache.get(item.id) != nil { continue }

            prefetchLock.lock()
            let alreadyQueued = inflightPrefetch[item.id] != nil
            prefetchLock.unlock()
            if alreadyQueued { continue }

            let op = BlockOperation()
            op.queuePriority = entry.priority
            op.qualityOfService = entry.priority == .high ? .userInitiated : .utility
            op.addExecutionBlock { [weak self, weak op] in
                guard let self, let op, !op.isCancelled else { return }
                defer {
                    self.prefetchLock.lock()
                    self.inflightPrefetch.removeValue(forKey: item.id)
                    self.prefetchLock.unlock()
                }
                if self.displayCache.get(item.id) != nil { return }
                if let img = Self.decodeImage(
                    url: item.previewURL,
                    maxPixelSize: maxPixelSize,
                    preferEmbeddedPreview: item.hasRAW && !item.isPaired
                ) {
                    if !op.isCancelled {
                        self.displayCache.set(img, for: item.id)
                    }
                }
            }

            prefetchLock.lock()
            inflightPrefetch[item.id] = op
            prefetchLock.unlock()
            decodeQueue.addOperation(op)
        }
    }

    func cancelAllPrefetch() {
        prefetchLock.lock()
        for (_, op) in inflightPrefetch {
            op.cancel()
        }
        inflightPrefetch.removeAll()
        prefetchLock.unlock()
    }

    // MARK: - Core CGImageSource Decoders

    static func decodeImage(url: URL, maxPixelSize: Int, preferEmbeddedPreview: Bool) -> CGImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }

        if preferEmbeddedPreview {
            // Fast path: extract embedded JPEG thumbnail without triggering full RAW demosaic.
            let embeddedOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                kCGImageSourceCreateThumbnailFromImageAlways: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, embeddedOpts as CFDictionary),
               embedded.width >= min(240, maxPixelSize / 4) || embedded.height >= min(240, maxPixelSize / 4) {
                return embedded
            }
        }

        let fallbackOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOpts as CFDictionary)
    }

    static func decodeFullImage(url: URL, isUnpairedRAW: Bool) -> CGImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }

        if isUnpairedRAW {
            // Grab the largest embedded preview (Sony ARW / Canon CR3 / Nikon NEF / Fuji RAF embed full-size JPEGs).
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let rawW = props?[kCGImagePropertyPixelWidth] as? Int ?? 6000
            let rawH = props?[kCGImagePropertyPixelHeight] as? Int ?? 4000
            let maxDim = max(rawW, rawH, 4096)
            let embeddedOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, embeddedOpts as CFDictionary) {
                return embedded
            }
        }

        // Standard JPEG / HEIC / PNG: decode full-resolution with orientation applied.
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let maxDim = max(w, h)
        if maxDim > 0 {
            let fullOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let img = CGImageSourceCreateThumbnailAtIndex(source, 0, fullOpts as CFDictionary) {
                return img
            }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Computes a crisp Retina-aware display pixel target for the active main screen.
    static func recommendedDisplayPixelSize() -> Int {
        if let screen = NSScreen.main {
            let scale = screen.backingScaleFactor
            let maxSide = max(screen.frame.width, screen.frame.height) * scale
            return Int(max(1800, min(3200, maxSide)))
        }
        return 2560
    }
}
