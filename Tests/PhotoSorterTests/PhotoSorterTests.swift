import Testing
import Foundation
import CoreGraphics
import Darwin
@testable import PhotoSorter

@Suite("PhotoSorter Core Tests")
struct PhotoSorterTests {
    @Test("RAW+JPEG pairing is case-insensitive and scoped per directory")
    func rawJpegPairingIsDirectoryScoped() {
        let now = Date()
        let root = "/tmp/Wedding"
        let candidates: [(url: URL, modDate: Date, tags: [String])] = [
            (URL(fileURLWithPath: "/tmp/Wedding/01_Haldi/DSC0123.JPG"), now, ["Keep"]),
            (URL(fileURLWithPath: "/tmp/Wedding/01_Haldi/dsc0123.arw"), now, []),
            (URL(fileURLWithPath: "/tmp/Wedding/02_Sangeet/DSC0123.ARW"), now, ["Hero"]),
            (URL(fileURLWithPath: "/tmp/Wedding/02_Sangeet/DSC0124.RAF"), now, [])
        ]

        let items = FolderScanner.pairFiles(candidates, rootPath: root, rootName: "Wedding")
        #expect(items.count == 3)

        let haldiPair = items.first { $0.relativeFolder == "01_Haldi" }
        #expect(haldiPair != nil)
        #expect(haldiPair?.isPaired == true)
        #expect(haldiPair?.fileURLs.count == 2)
        #expect(haldiPair?.previewURL.pathExtension.uppercased() == "JPG")
        #expect(haldiPair?.tag == .keep)

        let sangeetSingle = items.first { $0.relativeFolder == "02_Sangeet" && $0.displayName == "DSC0123.ARW" }
        #expect(sangeetSingle != nil)
        #expect(sangeetSingle?.isPaired == false)
        #expect(sangeetSingle?.tag == .hero)
    }

    @Test("Burst grouping respects time threshold and folder boundaries")
    func burstGroupingRespectsThresholdAndFolder() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        func makeItem(_ id: String, folder: String, offset: TimeInterval) -> PhotoItem {
            PhotoItem(
                id: id,
                displayName: "\(id).JPG",
                relativeFolder: folder,
                folderLabel: folder,
                previewURL: URL(fileURLWithPath: "/tmp/\(folder)/\(id).JPG"),
                fileURLs: [URL(fileURLWithPath: "/tmp/\(folder)/\(id).JPG")],
                hasRAW: false,
                isPaired: false,
                fileDate: base.addingTimeInterval(offset),
                metadata: PhotoMetadata(),
                tag: nil
            )
        }

        var items = [
            makeItem("A1", folder: "Haldi", offset: 0.0),
            makeItem("A2", folder: "Haldi", offset: 0.8),
            makeItem("A3", folder: "Haldi", offset: 1.9),
            makeItem("A4", folder: "Haldi", offset: 10.0),
            makeItem("B1", folder: "Sangeet", offset: 10.5),
            makeItem("B2", folder: "Sangeet", offset: 11.2)
        ]

        FolderScanner.assignBursts(to: &items, thresholdSeconds: 2.0)

        #expect(items[0].burstID != nil)
        #expect(items[0].burstID == items[1].burstID)
        #expect(items[1].burstID == items[2].burstID)
        #expect(items[0].burstCount == 3)
        #expect(items[2].burstIndex == 3)

        #expect(items[3].burstID == nil)

        #expect(items[4].burstID != nil)
        #expect(items[4].burstID == items[5].burstID)
        #expect(items[4].burstID != items[0].burstID)
    }

    @Test("Merging Finder tags preserves unrelated user tags")
    func mergeTagEntriesPreservesUnrelatedUserTags() {
        let existing = ["BrideFamily\n7", "Keep\n2", "Favorites"]
        let promoted = FinderTagService.mergeTagEntries(existing: existing, newTag: .hero)
        #expect(promoted == ["BrideFamily\n7", "Favorites", "Hero\n3"])

        let cleared = FinderTagService.mergeTagEntries(existing: promoted, newTag: nil)
        #expect(cleared == ["BrideFamily\n7", "Favorites"])
    }

    @Test("Finder tag color xattr and tagNamesKey round-trip on paired RAW+JPEG")
    func finderTagRoundTripOnDisk() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoSorterTagTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let jpg = tempDir.appendingPathComponent("TEST01.JPG")
        let arw = tempDir.appendingPathComponent("TEST01.ARW")
        try Data("jpg".utf8).write(to: jpg)
        try Data("arw".utf8).write(to: arw)

        // Write Shortlist (Blue=4) to both paired files
        try await FinderTagService.shared.apply(tag: .shortlist, to: [jpg, arw])
        #expect(FinderTagService.resolveTag(for: [jpg]) == .shortlist)
        #expect(FinderTagService.resolveTag(for: [arw]) == .shortlist)

        // Verify xattr actually carries the color suffix "\n4"
        let xattrName = "com.apple.metadata:_kMDItemUserTags"
        let len = getxattr(jpg.path, xattrName, nil, 0, 0, 0)
        #expect(len > 0)
        var data = Data(count: len)
        let readLen = data.withUnsafeMutableBytes { buf in
            getxattr(jpg.path, xattrName, buf.baseAddress, len, 0, 0)
        }
        #expect(readLen == len)
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
        #expect(decoded == ["Shortlist\n4"])

        // Promote to Hero (Purple=3)
        try await FinderTagService.shared.apply(tag: .hero, to: [jpg, arw])
        #expect(FinderTagService.readTagNames(at: jpg) == ["Hero"])
        #expect(FinderTagService.readTagNames(at: arw) == ["Hero"])

        // Clear
        try await FinderTagService.shared.apply(tag: nil, to: [jpg, arw])
        #expect(FinderTagService.resolveTag(for: [jpg, arw]) == nil)
    }

    @Test("EloRanker records battles, ranks properly, and undoes accurately")
    func eloRankerRecordUndoAndRanking() {
        var ranker = EloRanker()
        let prev = ranker.record(leftID: "A", rightID: "B", outcome: .leftWins)
        #expect(ranker.rating(for: "A") > ranker.rating(for: "B"))
        #expect(ranker.totalBattles == 1)

        let sorted = ranker.ranked(candidateIDs: ["B", "A", "C"])
        #expect(sorted.first == "A")
        #expect(sorted.last == "B")

        ranker.undo(leftID: "A", rightID: "B", prevLeft: prev.prevLeft, prevRight: prev.prevRight)
        #expect(abs(ranker.rating(for: "A") - EloRanker.defaultRating) < 0.001)
        #expect(abs(ranker.rating(for: "B") - EloRanker.defaultRating) < 0.001)
        #expect(ranker.totalBattles == 0)
    }

    @Test("ByteLRUCache evicts least-recently-used image when budget is exceeded")
    func byteLRUCacheEvictsLeastRecentlyUsed() {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        func makeImage(side: Int = 10) -> CGImage {
            let ctx = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }

        let cache = ByteLRUCache<String>(maxCostBytes: 16 * 1024 * 1024)
        let img = makeImage()
        cache.set(img, for: "a", cost: 8 * 1024 * 1024)
        cache.set(img, for: "b", cost: 8 * 1024 * 1024)
        // Touch "a" so "b" becomes least recently used
        #expect(cache.get("a") != nil)
        // Insert "c" (8 MB) -> should evict "b"
        cache.set(img, for: "c", cost: 8 * 1024 * 1024)
        #expect(cache.get("a") != nil)
        #expect(cache.get("b") == nil)
        #expect(cache.get("c") != nil)
    }

    @Test("TV Cast photo ID encoding handles subfolder slashes and Unicode safely")
    func tvCastPhotoIDRoundTrip() {
        let samples = ["DSC0123", "01_Haldi/IMG_0001", "Day 1/Sangeet + Dance/photo#2"]
        for sample in samples {
            let encoded = TVCastServer.encodePhotoID(sample)
            #expect(!encoded.contains("/"))
            #expect(!encoded.contains("+"))
            #expect(!encoded.contains("="))
            #expect(TVCastServer.decodePhotoID(encoded) == sample)
        }
    }

    @Test("TV Cast HTTP Content-Length parser handles mixed case headers")
    func tvCastContentLengthParser() {
        let req = "POST /action HTTP/1.1\r\nHost: localhost\r\ncontent-length: 42\r\nContent-Type: application/json"
        #expect(TVCastHTTPServer.parseContentLength(req) == 42)
        #expect(TVCastHTTPServer.parseContentLength("GET /tv HTTP/1.1\r\nHost: localhost") == 0)
    }

    @Test("TV Cast HTTP server serves /tv and /state on localhost")
    func tvCastServerLiveSmokeTest() async throws {
        let server = TVCastHTTPServer()
        let port = try await server.start(port: 0)
        defer { server.stop() }

        let tvURL = URL(string: "http://127.0.0.1:\(port)/tv")!
        let (tvData, tvResp) = try await URLSession.shared.data(from: tvURL)
        let httpTV = try #require(tvResp as? HTTPURLResponse)
        #expect(httpTV.statusCode == 200)
        #expect(String(decoding: tvData, as: UTF8.self).contains("PhotoSorter TV"))

        let snapshot = CastSnapshot(
            seq: 7,
            mode: "loupe",
            index: 1,
            total: 10,
            showTagBadge: true,
            showFilename: false,
            allowRemoteVoting: false,
            photos: []
        )
        server.updateSnapshot(snapshot)
        try await Task.sleep(nanoseconds: 50_000_000)

        let stateURL = URL(string: "http://127.0.0.1:\(port)/state")!
        let (stateData, stateResp) = try await URLSession.shared.data(from: stateURL)
        let httpState = try #require(stateResp as? HTTPURLResponse)
        #expect(httpState.statusCode == 200)
        let decoded = try JSONDecoder().decode(CastSnapshot.self, from: stateData)
        #expect(decoded == snapshot)
    }

    @Test("UpdateService compares semantic versions accurately")
    func updateServiceVersionComparison() {
        #expect(UpdateService.isNewerVersion("v1.0.1", than: "1.0.0") == true)
        #expect(UpdateService.isNewerVersion("v1.10.0", than: "1.2.0") == true)
        #expect(UpdateService.isNewerVersion("v2.0", than: "1.9.9") == true)
        #expect(UpdateService.isNewerVersion("v1.0.0", than: "1.0.0") == false)
        #expect(UpdateService.isNewerVersion("v1.0", than: "1.0.0") == false)
        #expect(UpdateService.isNewerVersion("0.9.9", than: "1.0.0") == false)
    }

    @Test("UpdateService parses GitHub release JSON and SHA256SUMS.txt")
    func updateServiceReleaseParsingAndChecksum() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "name": "PhotoSorter v1.2.0",
          "body": "Bug fixes and speed improvements",
          "html_url": "https://github.com/inflictt/photoSorter/releases/tag/v1.2.0",
          "assets": [
            {
              "name": "PhotoSorter-v1.2.0-macOS.dmg",
              "browser_download_url": "https://example.com/app.dmg",
              "size": 1200000
            },
            {
              "name": "PhotoSorter-v1.2.0-macOS.zip",
              "browser_download_url": "https://example.com/app.zip",
              "size": 750000
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://example.com/SHA256SUMS.txt",
              "size": 190
            }
          ]
        }
        """
        let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: Data(json.utf8))
        #expect(release.tagName == "v1.2.0")
        #expect(release.macZipAsset?.name == "PhotoSorter-v1.2.0-macOS.zip")
        #expect(release.checksumAsset?.name == "SHA256SUMS.txt")

        let expected = String(repeating: "a", count: 64)
        let sums = """
        \(String(repeating: "b", count: 64))  PhotoSorter-v1.2.0-macOS.dmg
        \(expected)  PhotoSorter-v1.2.0-macOS.zip
        """
        #expect(UpdateService.parseChecksum(for: "PhotoSorter-v1.2.0-macOS.zip", from: sums) == expected)
        #expect(UpdateService.parseChecksum(for: "missing.zip", from: sums) == nil)
    }
}
