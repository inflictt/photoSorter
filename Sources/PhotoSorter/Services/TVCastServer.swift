import Foundation
import Network
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

struct CastSnapshot: Codable, Equatable, Sendable {
    struct CastPhoto: Codable, Equatable, Sendable {
        let id: String
        let filename: String
        let tag: String?
        let tagColor: String?
        let folder: String
        let exif: String
        let imageURL: String
        let rating: Int?
        let isWinnerHint: Bool?
    }

    let seq: Int
    let mode: String // "idle" | "loupe" | "compare" | "battle"
    let index: Int
    let total: Int
    let showTagBadge: Bool
    let showFilename: Bool
    let allowRemoteVoting: Bool
    let photos: [CastPhoto]
}

enum CastRemoteAction: Sendable {
    case next
    case prev
    case tag(PhotoTag?)
    case battle(outcome: EloRanker.Outcome)
}

/// Zero-dependency local Wi-Fi HTTP + Server-Sent Events server for casting PhotoSorter
/// to any Android TV / Smart TV browser (e.g., iFFALCON TV) or via Google Chrome Cast tab.
@MainActor
final class TVCastServer: ObservableObject {
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var port: UInt16 = 8787
    @Published private(set) var localIP: String?
    @Published private(set) var connectedViewers: Int = 0
    @Published private(set) var lastError: String?

    @Published var showTagBadge: Bool = true {
        didSet { republishCurrentSnapshot() }
    }
    @Published var showFilename: Bool = false {
        didSet { republishCurrentSnapshot() }
    }
    @Published var allowRemoteVoting: Bool = false {
        didSet { republishCurrentSnapshot() }
    }

    var tvURLString: String? {
        guard let ip = localIP, isRunning else { return nil }
        return "http://\(ip):\(port)/tv"
    }

    var remoteURLString: String? {
        guard let ip = localIP, isRunning else { return nil }
        return "http://\(ip):\(port)/remote"
    }

    var localhostTVURL: URL? {
        guard isRunning else { return nil }
        return URL(string: "http://localhost:\(port)/tv")
    }

    var onRemoteAction: ((CastRemoteAction) -> Void)?
    var photoLookup: ((String) -> PhotoItem?)?

    private weak var store: PhotoStore?
    private let core = TVCastHTTPServer()
    private var seqCounter: Int = 0
    private var currentSnapshot: CastSnapshot = CastSnapshot(
        seq: 0, mode: "idle", index: 0, total: 0,
        showTagBadge: true, showFilename: false, allowRemoteVoting: false, photos: []
    )

    func attach(to store: PhotoStore) {
        self.store = store
        self.photoLookup = { [weak store] id in
            store?.photo(withID: id)
        }
        self.onRemoteAction = { [weak store] action in
            guard let store else { return }
            switch action {
            case .next:
                store.nextPhoto()
            case .prev:
                store.previousPhoto()
            case .tag(let tag):
                store.tagCurrent(with: tag, advance: false)
            case .battle(let outcome):
                if store.viewMode == .battle {
                    store.recordBattle(outcome: outcome)
                }
            }
        }
    }

    func toggle() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start(preferredPort: UInt16 = 8787) {
        guard !isRunning else { return }
        lastError = nil
        localIP = Self.detectWiFiIPv4() ?? "127.0.0.1"

        core.onClientCountChanged = { [weak self] count in
            Task { @MainActor in
                self?.connectedViewers = count
            }
        }
        core.onActionReceived = { [weak self] action in
            Task { @MainActor in
                guard let self, self.allowRemoteVoting else { return }
                self.onRemoteAction?(action)
            }
        }
        core.imageProvider = { [weak self] photoID, maxDim in
            guard let self else { return nil }
            let photo: PhotoItem? = await MainActor.run {
                self.photoLookup?(photoID)
            }
            guard let photo else { return nil }
            return await Self.encodeJPEG(for: photo, maxPixelSize: maxDim)
        }

        let portsToTry: [UInt16] = [preferredPort, preferredPort + 1, preferredPort + 2, 0]
        Task {
            for candidate in portsToTry {
                do {
                    let boundPort = try await core.start(port: candidate)
                    await MainActor.run {
                        self.port = boundPort
                        self.isRunning = true
                        self.lastError = nil
                        self.republishCurrentSnapshot()
                    }
                    return
                } catch {
                    continue
                }
            }
            await MainActor.run {
                self.isRunning = false
                self.lastError = "Could not start local TV server on Wi-Fi."
            }
        }
    }

    func stop() {
        core.stop()
        isRunning = false
        connectedViewers = 0
    }

    func republishCurrentSnapshot() {
        guard let store else { return }
        publish(from: store)
    }

    func publish(from store: PhotoStore) {
        guard isRunning else { return }
        seqCounter += 1

        let castPhotos: [CastSnapshot.CastPhoto]
        let modeString: String

        switch store.viewMode {
        case .compare:
            modeString = "compare"
            castPhotos = store.comparePhotos().map { makeCastPhoto($0, rating: nil) }
        case .battle:
            modeString = "battle"
            if let pair = store.battlePair,
               let left = store.photo(withID: pair.left),
               let right = store.photo(withID: pair.right) {
                castPhotos = [
                    makeCastPhoto(left, rating: Int(store.eloRanker.rating(for: left.id).rounded())),
                    makeCastPhoto(right, rating: Int(store.eloRanker.rating(for: right.id).rounded()))
                ]
            } else {
                castPhotos = []
            }
        case .loupe, .grid:
            if let photo = store.currentPhoto {
                modeString = "loupe"
                castPhotos = [makeCastPhoto(photo, rating: nil)]
            } else {
                modeString = "idle"
                castPhotos = []
            }
        }

        let snapshot = CastSnapshot(
            seq: seqCounter,
            mode: modeString,
            index: store.filteredPhotos.isEmpty ? 0 : store.currentIndex + 1,
            total: store.filteredPhotos.count,
            showTagBadge: showTagBadge,
            showFilename: showFilename,
            allowRemoteVoting: allowRemoteVoting,
            photos: castPhotos
        )

        currentSnapshot = snapshot
        core.updateSnapshot(snapshot)
    }

    private func makeCastPhoto(_ photo: PhotoItem, rating: Int?) -> CastSnapshot.CastPhoto {
        let encodedID = Self.encodePhotoID(photo.id)
        return CastSnapshot.CastPhoto(
            id: photo.id,
            filename: photo.displayName,
            tag: photo.tag?.displayName,
            tagColor: photo.tag.map(Self.hexColor(for:)),
            folder: photo.folderLabel,
            exif: photo.metadata.exifSummary,
            imageURL: "/image/\(encodedID)?w=1920",
            rating: rating,
            isWinnerHint: nil
        )
    }

    nonisolated static func encodePhotoID(_ id: String) -> String {
        Data(id.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func decodePhotoID(_ token: String) -> String? {
        var b64 = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 {
            b64.append("=")
        }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func hexColor(for tag: PhotoTag) -> String {
        switch tag {
        case .hero: return "#b870fa"
        case .shortlist: return "#409eff"
        case .keep: return "#3dcc70"
        case .maybe: return "#fac738"
        case .reject: return "#fa575c"
        }
    }

    private static func encodeJPEG(for photo: PhotoItem, maxPixelSize: Int) async -> Data? {
        let cgImage: CGImage?
        if let cached = ImageCacheManager.shared.cachedDisplayImage(for: photo) {
            cgImage = cached
        } else {
            cgImage = await ImageCacheManager.shared.loadDisplayImage(for: photo, maxPixelSize: maxPixelSize)
        }
        guard let img = cgImage else { return nil }

        // Downscale if larger than requested TV size so Wi-Fi transfer stays super snappy.
        let srcW = img.width
        let srcH = img.height
        let targetImage: CGImage
        if max(srcW, srcH) > maxPixelSize, let resized = resizeCGImage(img, maxPixelSize: maxPixelSize) {
            targetImage = resized
        } else {
            targetImage = img
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.84]
        CGImageDestinationAddImage(dest, targetImage, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func resizeCGImage(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let w = image.width
        let h = image.height
        let scale = Double(maxPixelSize) / Double(max(w, h))
        guard scale < 1.0 else { return image }
        let newW = max(1, Int((Double(w) * scale).rounded()))
        let newH = max(1, Int((Double(h) * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage()
    }

    /// Finds the active LAN IPv4 address (prefers `en0` Wi-Fi interface).
    static func detectWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name != "lo0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") {
                        if name == "en0" { return ip }
                        if fallback == nil { fallback = ip }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return fallback
    }
}

// MARK: - Low-Level Network.framework HTTP + SSE Server

final class TVCastHTTPServer: @unchecked Sendable {
    var onClientCountChanged: (@Sendable (Int) -> Void)?
    var onActionReceived: (@Sendable (CastRemoteAction) -> Void)?
    var imageProvider: (@Sendable (String, Int) async -> Data?)?

    private let queue = DispatchQueue(label: "PhotoSorter.TVCastHTTP", qos: .userInitiated)
    private var listener: NWListener?
    private var sseClients: [ObjectIdentifier: NWConnection] = [:]
    private var latestSnapshotJSON: Data = Data("{\"seq\":0,\"mode\":\"idle\",\"index\":0,\"total\":0,\"showTagBadge\":true,\"showFilename\":false,\"allowRemoteVoting\":false,\"photos\":[]}".utf8)

    // Small in-memory JPEG cache so multiple viewers/reloads don't re-encode.
    private var jpegCache: [String: Data] = [:]
    private var jpegCacheOrder: [String] = []
    private let maxCachedJPEGs = 18

    func start(port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: params, on: nwPort)
        self.listener = listener

        return try await withCheckedThrowingContinuation { continuation in
            final class OnceFlag: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func run(_ body: () -> Void) {
                    lock.lock()
                    let shouldRun = !resumed
                    resumed = true
                    lock.unlock()
                    if shouldRun { body() }
                }
            }
            let once = OnceFlag()

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run {
                        let actualPort = listener.port?.rawValue ?? port
                        continuation.resume(returning: actualPort)
                    }
                case .failed(let err):
                    once.run {
                        continuation.resume(throwing: err)
                    }
                case .cancelled:
                    once.run {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            for (_, conn) in self.sseClients {
                conn.cancel()
            }
            self.sseClients.removeAll()
            self.jpegCache.removeAll()
            self.jpegCacheOrder.removeAll()
            self.onClientCountChanged?(0)
        }
    }

    func updateSnapshot(_ snapshot: CastSnapshot) {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(snapshot) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.latestSnapshotJSON = data
            let payload = self.sseFrame(from: data)
            for (id, conn) in self.sseClients {
                conn.send(content: payload, completion: .contentProcessed { [weak self] err in
                    if err != nil {
                        self?.removeSSEClient(id: id)
                    }
                })
            }
        }
    }

    private func sseFrame(from json: Data) -> Data {
        var frame = Data("data: ".utf8)
        frame.append(json)
        frame.append(Data("\n\n".utf8))
        return frame
    }

    private func removeSSEClient(id: ObjectIdentifier) {
        queue.async { [weak self] in
            guard let self else { return }
            if let conn = self.sseClients.removeValue(forKey: id) {
                conn.cancel()
                self.onClientCountChanged?(self.sseClients.count)
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(from: conn, buffer: Data())
    }

    private func readRequest(from conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                conn.cancel()
                return
            }
            var acc = buffer
            if let chunk {
                acc.append(chunk)
            }

            if let headerRange = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc[..<headerRange.lowerBound]
                let bodyStart = headerRange.upperBound
                let headerText = String(decoding: headerData, as: UTF8.self)
                let contentLength = Self.parseContentLength(headerText)
                let availableBody = acc.count - bodyStart

                if availableBody >= contentLength {
                    let bodyData = acc[bodyStart..<(bodyStart + contentLength)]
                    self.routeRequest(headerText: headerText, body: Data(bodyData), on: conn)
                    return
                }
            }

            if isComplete || acc.count > 262_144 {
                conn.cancel()
                return
            }
            self.readRequest(from: conn, buffer: acc)
        }
    }

    static func parseContentLength(_ headerText: String) -> Int {
        for line in headerText.split(separator: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let value = lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return max(0, Int(value) ?? 0)
            }
        }
        return 0
    }

    private func routeRequest(headerText: String, body: Data, on conn: NWConnection) {
        guard let requestLine = headerText.split(separator: "\r\n", maxSplits: 1).first else {
            sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }

        let method = String(parts[0])
        let fullTarget = String(parts[1])
        let components = URLComponents(string: "http://localhost\(fullTarget)")
        let path = components?.path ?? "/"
        let queryItems = components?.queryItems ?? []

        if method == "GET" && (path == "/" || path == "/tv") {
            sendResponse(conn: conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(TVCastHTML.tvPage.utf8))
            return
        }

        if method == "GET" && path == "/remote" {
            sendResponse(conn: conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(TVCastHTML.remotePage.utf8))
            return
        }

        if method == "GET" && path == "/state" {
            sendResponse(conn: conn, status: "200 OK", contentType: "application/json", body: latestSnapshotJSON, cacheControl: "no-store")
            return
        }

        if method == "GET" && path == "/events" {
            let headers = """
            HTTP/1.1 200 OK\r
            Content-Type: text/event-stream\r
            Cache-Control: no-cache\r
            Connection: keep-alive\r
            Access-Control-Allow-Origin: *\r
            \r\n
            """
            let id = ObjectIdentifier(conn)
            sseClients[id] = conn
            onClientCountChanged?(sseClients.count)

            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled:
                    self?.removeSSEClient(id: id)
                default:
                    break
                }
            }

            var initial = Data(headers.utf8)
            initial.append(sseFrame(from: latestSnapshotJSON))
            conn.send(content: initial, completion: .contentProcessed { [weak self] err in
                if err != nil {
                    self?.removeSSEClient(id: id)
                }
            })
            return
        }

        if method == "GET" && path.hasPrefix("/image/") {
            let token = String(path.dropFirst("/image/".count))
            guard let photoID = TVCastServer.decodePhotoID(token) else {
                sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data("Invalid photo ID".utf8))
                return
            }
            let maxDim = min(2560, max(640, Int(queryItems.first(where: { $0.name == "w" })?.value ?? "1920") ?? 1920))
            let cacheKey = "\(photoID)@\(maxDim)"
            if let hit = jpegCache[cacheKey] {
                sendResponse(conn: conn, status: "200 OK", contentType: "image/jpeg", body: hit, cacheControl: "public, max-age=300")
                return
            }

            let provider = self.imageProvider
            Task { [weak self] in
                guard let jpeg = await provider?(photoID, maxDim) else {
                    self?.queue.async {
                        self?.sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("Image unavailable".utf8))
                    }
                    return
                }
                self?.queue.async {
                    guard let self else { return }
                    self.storeJPEG(jpeg, forKey: cacheKey)
                    self.sendResponse(conn: conn, status: "200 OK", contentType: "image/jpeg", body: jpeg, cacheControl: "public, max-age=300")
                }
            }
            return
        }

        if method == "POST" && path == "/action" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let cmd = obj["action"] as? String {
                switch cmd {
                case "next": onActionReceived?(.next)
                case "prev": onActionReceived?(.prev)
                case "tag":
                    let raw = obj["tag"] as? String
                    let tag = raw.flatMap { PhotoTag(rawValue: $0) }
                    onActionReceived?(.tag(tag))
                case "battle":
                    if let outcome = obj["outcome"] as? String {
                        switch outcome {
                        case "left": onActionReceived?(.battle(outcome: .leftWins))
                        case "right": onActionReceived?(.battle(outcome: .rightWins))
                        case "tie": onActionReceived?(.battle(outcome: .tie))
                        default: break
                        }
                    }
                default:
                    break
                }
                sendResponse(conn: conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                return
            }
            sendResponse(conn: conn, status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
            return
        }

        sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func storeJPEG(_ data: Data, forKey key: String) {
        if jpegCache[key] == nil {
            jpegCacheOrder.append(key)
        }
        jpegCache[key] = data
        while jpegCacheOrder.count > maxCachedJPEGs {
            let oldest = jpegCacheOrder.removeFirst()
            jpegCache.removeValue(forKey: oldest)
        }
    }

    private func sendResponse(
        conn: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        cacheControl: String = "no-cache"
    ) {
        let header = """
        HTTP/1.1 \(status)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Cache-Control: \(cacheControl)\r
        Connection: close\r
        Access-Control-Allow-Origin: *\r
        \r\n
        """
        var packet = Data(header.utf8)
        packet.append(body)
        conn.send(content: packet, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

// MARK: - Embedded Self-Contained HTML Clients (TV Display + Couch Remote)

private enum TVCastHTML {
    static let tvPage = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>PhotoSorter TV</title>
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body {
    width: 100%; height: 100%; overflow: hidden;
    background: #070709; color: #fff;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    user-select: none;
  }
  #stage {
    position: relative; width: 100%; height: 100%;
    display: flex; align-items: center; justify-content: center;
    padding: 12px;
  }
  .single-img {
    max-width: 100%; max-height: 100%;
    object-fit: contain;
    border-radius: 6px;
    transition: opacity 0.16s ease;
    box-shadow: 0 24px 80px rgba(0,0,0,0.65);
  }
  .grid {
    width: 100%; height: 100%;
    display: grid; gap: 12px;
  }
  .grid.n2 { grid-template-columns: 1fr 1fr; grid-template-rows: 1fr; }
  .grid.n3, .grid.n4 { grid-template-columns: 1fr 1fr; grid-template-rows: 1fr 1fr; }
  .pane {
    position: relative; width: 100%; height: 100%;
    background: #0d0d11; border-radius: 10px;
    overflow: hidden; display: flex; align-items: center; justify-content: center;
    border: 2px solid rgba(255,255,255,0.10);
  }
  .pane img {
    max-width: 100%; max-height: 100%; object-fit: contain;
  }
  .badge {
    position: absolute; top: 18px; left: 18px;
    display: inline-flex; align-items: center; gap: 8px;
    padding: 7px 14px; border-radius: 999px;
    font-size: 16px; font-weight: 700; letter-spacing: 0.04em;
    background: rgba(0,0,0,0.68); backdrop-filter: blur(12px);
    text-transform: uppercase;
    box-shadow: 0 6px 20px rgba(0,0,0,0.45);
  }
  .dot { width: 11px; height: 11px; border-radius: 50%; }
  .side-label {
    position: absolute; top: 14px; left: 14px;
    padding: 6px 12px; border-radius: 999px;
    font-size: 14px; font-weight: 700;
    background: rgba(0,0,0,0.72);
  }
  .meta {
    position: absolute; bottom: 18px; left: 20px; right: 20px;
    display: flex; justify-content: space-between; align-items: center;
    pointer-events: none;
  }
  .pill {
    padding: 6px 13px; border-radius: 999px;
    background: rgba(0,0,0,0.62);
    font-size: 14px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    color: rgba(255,255,255,0.88);
  }
  #status {
    position: fixed; top: 16px; right: 18px;
    padding: 5px 11px; border-radius: 999px;
    font-size: 12px; font-weight: 600;
    background: rgba(0,0,0,0.62); color: rgba(255,255,255,0.7);
    opacity: 0; transition: opacity 0.3s ease;
  }
  #status.visible { opacity: 1; }
  .empty {
    text-align: center; color: rgba(255,255,255,0.55); font-size: 20px;
  }
  .fs-hint {
    position: fixed; bottom: 16px; right: 18px;
    font-size: 12px; color: rgba(255,255,255,0.4);
  }
  body.fullscreen .fs-hint { display: none; }
</style>
</head>
<body>
  <div id="stage"><div class="empty">Waiting for PhotoSorter…</div></div>
  <div id="status">Connecting…</div>
  <div class="fs-hint">Click or press OK/Enter for Full Screen</div>
<script>
  const stage = document.getElementById('stage');
  const statusEl = document.getElementById('status');
  let lastSeq = -1;
  let lastRenderedKey = '';

  function setStatus(text, show) {
    statusEl.textContent = text;
    statusEl.className = show ? 'visible' : '';
  }

  function render(state) {
    if (!state || state.seq === lastSeq) return;
    lastSeq = state.seq;

    if (!state.photos || state.photos.length === 0) {
      stage.innerHTML = '<div class="empty">Open a folder in PhotoSorter to start viewing</div>';
      lastRenderedKey = 'empty';
      return;
    }

    if (state.mode === 'loupe' || state.photos.length === 1) {
      const p = state.photos[0];
      const key = `loupe:${p.id}:${p.tag}:${state.showTagBadge}:${state.showFilename}:${state.index}:${state.total}`;
      if (key === lastRenderedKey) return;
      lastRenderedKey = key;

      const wrap = document.createElement('div');
      wrap.style.cssText = 'position:relative;width:100%;height:100%;display:flex;align-items:center;justify-content:center;';

      const img = document.createElement('img');
      img.className = 'single-img';
      img.src = p.imageURL;
      img.alt = p.filename;
      if (p.tagColor && state.showTagBadge) {
        img.style.outline = `3px solid ${p.tagColor}88`;
      }
      wrap.appendChild(img);

      if (state.showTagBadge && p.tag) {
        const b = document.createElement('div');
        b.className = 'badge';
        b.innerHTML = `<span class="dot" style="background:${p.tagColor}"></span><span>${p.tag}</span>`;
        wrap.appendChild(b);
      }

      if (state.showFilename) {
        const m = document.createElement('div');
        m.className = 'meta';
        m.innerHTML = `<div class="pill">${p.filename}</div><div class="pill">${state.index} / ${state.total}</div>`;
        wrap.appendChild(m);
      }

      stage.replaceChildren(wrap);
      return;
    }

    // Compare or Battle multi-pane grid
    const count = state.photos.length;
    const grid = document.createElement('div');
    grid.className = `grid n${Math.min(4, Math.max(2, count))}`;

    state.photos.forEach((p, idx) => {
      const pane = document.createElement('div');
      pane.className = 'pane';
      if (p.tagColor && state.showTagBadge) {
        pane.style.borderColor = p.tagColor;
      }

      const img = document.createElement('img');
      img.src = p.imageURL;
      pane.appendChild(img);

      if (state.mode === 'battle') {
        const side = document.createElement('div');
        side.className = 'side-label';
        side.textContent = idx === 0 ? `← LEFT${p.rating ? ' · ' + p.rating : ''}` : `RIGHT →${p.rating ? ' · ' + p.rating : ''}`;
        pane.appendChild(side);
      } else if (state.showTagBadge && p.tag) {
        const b = document.createElement('div');
        b.className = 'badge';
        b.style.cssText = 'top:12px;left:12px;font-size:13px;padding:5px 11px;';
        b.innerHTML = `<span class="dot" style="background:${p.tagColor}"></span><span>${p.tag}</span>`;
        pane.appendChild(b);
      }

      if (state.showFilename) {
        const f = document.createElement('div');
        f.className = 'pill';
        f.style.cssText = 'position:absolute;bottom:10px;left:10px;font-size:12px;';
        f.textContent = p.filename;
        pane.appendChild(f);
      }
      grid.appendChild(pane);
    });

    stage.replaceChildren(grid);
    lastRenderedKey = `${state.mode}:${state.seq}`;
  }

  function toggleFullScreen() {
    if (!document.fullscreenElement) {
      document.documentElement.requestFullscreen?.().catch(() => {});
    } else {
      document.exitFullscreen?.().catch(() => {});
    }
  }
  document.addEventListener('fullscreenchange', () => {
    document.body.classList.toggle('fullscreen', !!document.fullscreenElement);
  });
  document.body.addEventListener('click', toggleFullScreen);
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' || e.key === ' ') toggleFullScreen();
  });

  // Live SSE connection + polling fallback for older Android TV WebViews
  let es;
  function connect() {
    setStatus('Connecting…', true);
    es = new EventSource('/events');
    es.onopen = () => setStatus('Live', false);
    es.onmessage = (evt) => {
      try {
        render(JSON.parse(evt.data));
        setStatus('Live', false);
      } catch {}
    };
    es.onerror = () => {
      setStatus('Reconnecting…', true);
      es.close();
      setTimeout(connect, 2000);
    };
  }
  connect();
  setInterval(async () => {
    try {
      const res = await fetch('/state', { cache: 'no-store' });
      if (res.ok) render(await res.json());
    } catch {}
  }, 3000);
</script>
</body>
</html>
"""#

    static let remotePage = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
<title>PhotoSorter Remote</title>
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; -webkit-tap-highlight-color: transparent; }
  body {
    background: #0d0d10; color: #fff;
    font-family: -apple-system, BlinkMacSystemFont, sans-serif;
    display: flex; flex-direction: column; height: 100dvh; padding: 12px; gap: 10px;
  }
  .top { display: flex; justify-content: space-between; align-items: center; font-size: 13px; color: rgba(255,255,255,0.75); }
  .preview {
    flex: 1; background: #050507; border-radius: 12px; overflow: hidden;
    display: flex; align-items: center; justify-content: center; gap: 6px; padding: 4px;
    border: 2px solid rgba(255,255,255,0.08);
  }
  .preview img { max-width: 100%; max-height: 100%; object-fit: contain; border-radius: 6px; }
  .preview.two img { width: calc(50% - 3px); height: 100%; }
  .nav { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }
  .tags { display: grid; grid-template-columns: repeat(5, 1fr); gap: 6px; }
  button {
    border: none; border-radius: 12px; padding: 13px 6px;
    font-size: 14px; font-weight: 700; color: #fff;
    background: rgba(255,255,255,0.12);
  }
  button:active { transform: scale(0.96); opacity: 0.85; }
  button:disabled { opacity: 0.35; }
  .keep { background: #26994d; }
  .shortlist { background: #1e73cc; }
  .hero { background: #8c3fd9; }
  .maybe { background: #c4940f; }
  .reject { background: #c93439; }
  .banner {
    text-align: center; font-size: 12px; padding: 8px; border-radius: 8px;
    background: rgba(255,196,0,0.15); color: #ffd45e; display: none;
  }
</style>
</head>
<body>
  <div class="top">
    <span id="fname">PhotoSorter Remote</span>
    <span id="counter">—</span>
  </div>
  <div id="banner" class="banner">Voting is disabled on the Mac (turn on "Allow couch voting" in TV Cast).</div>
  <div id="preview" class="preview"></div>
  <div id="controls"></div>
<script>
  const preview = document.getElementById('preview');
  const controls = document.getElementById('controls');
  const fname = document.getElementById('fname');
  const counter = document.getElementById('counter');
  const banner = document.getElementById('banner');

  async function send(body) {
    await fetch('/action', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    });
  }

  function render(state) {
    banner.style.display = state.allowRemoteVoting ? 'none' : 'block';
    const disabled = state.allowRemoteVoting ? '' : 'disabled';
    counter.textContent = state.total ? `${state.index} / ${state.total}` : '—';

    if (!state.photos || !state.photos.length) {
      preview.innerHTML = '';
      fname.textContent = 'Waiting…';
      return;
    }

    preview.className = 'preview' + (state.mode === 'battle' && state.photos.length === 2 ? ' two' : '');
    preview.innerHTML = state.photos.slice(0, 2).map(p => `<img src="${p.imageURL}" />`).join('');
    fname.textContent = state.photos[0].filename + (state.photos[0].tag ? ` · ${state.photos[0].tag}` : '');

    if (state.mode === 'battle') {
      controls.innerHTML = `
        <div class="nav">
          <button class="keep" ${disabled} onclick="send({action:'battle',outcome:'left'})">← Left Wins</button>
          <button class="keep" ${disabled} onclick="send({action:'battle',outcome:'right'})">Right Wins →</button>
        </div>
        <div class="nav" style="margin-top:8px;grid-template-columns:1fr;">
          <button ${disabled} onclick="send({action:'battle',outcome:'tie'})">Tie</button>
        </div>`;
    } else {
      controls.innerHTML = `
        <div class="tags" style="margin-bottom:8px;">
          <button class="keep" ${disabled} onclick="send({action:'tag',tag:'Keep'})">Keep</button>
          <button class="shortlist" ${disabled} onclick="send({action:'tag',tag:'Shortlist'})">Short</button>
          <button class="hero" ${disabled} onclick="send({action:'tag',tag:'Hero'})">Hero</button>
          <button class="maybe" ${disabled} onclick="send({action:'tag',tag:'Maybe'})">Maybe</button>
          <button class="reject" ${disabled} onclick="send({action:'tag',tag:'Reject'})">Rej</button>
        </div>
        <div class="nav">
          <button ${disabled} onclick="send({action:'prev'})">← Prev</button>
          <button ${disabled} onclick="send({action:'next'})">Next →</button>
        </div>`;
    }
  }

  const es = new EventSource('/events');
  es.onmessage = (e) => { try { render(JSON.parse(e.data)); } catch {} };
</script>
</body>
</html>
"""#
}
