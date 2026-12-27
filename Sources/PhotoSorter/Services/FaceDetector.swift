import Foundation
import Vision
import CoreGraphics

/// Lightweight Vision face detector with in-memory caching.
/// Powers instant face-centered 100% zoom (`Space`/`Z`) and `Tab` face cycling in wedding group shots.
actor FaceDetector {
    static let shared = FaceDetector()

    /// Stored in normalized image coordinates (origin = TOP-LEFT, x/y in 0...1).
    private var cache: [String: [CGRect]] = [:]
    private let maxCachedEntries = 200

    func cachedFaces(for photoID: String) -> [CGRect]? {
        cache[photoID]
    }

    func detectFaces(for photoID: String, in image: CGImage) -> [CGRect] {
        if let cached = cache[photoID] {
            return cached
        }

        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let results = (request.results ?? [])
            .map { obs -> CGRect in
                let b = obs.boundingBox // Vision returns bottom-left origin
                return CGRect(
                    x: b.origin.x,
                    y: 1.0 - b.origin.y - b.height,
                    width: b.width,
                    height: b.height
                )
            }
            // Sort largest-first or left-to-right; left-to-right feels natural with Tab cycling.
            .sorted { a, b in
                if abs(a.midX - b.midX) > 0.08 {
                    return a.midX < b.midX
                }
                return a.midY < b.midY
            }

        if cache.count >= maxCachedEntries, let firstKey = cache.keys.first {
            cache.removeValue(forKey: firstKey)
        }
        cache[photoID] = results
        return results
    }

    func clear() {
        cache.removeAll()
    }
}
