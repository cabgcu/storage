import Foundation

/// The enrolled face, saved to disk.
struct FaceTemplate: Codable {
    var version = 1
    var embedder: String
    var modelPath: String?
    var embeddings: [[Float]]
    var threshold: Float
    var created: Date
}

enum FaceStore {
    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FaceUnlock/template.json")
    }

    static func save(_ template: FaceTemplate, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(),
                               withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(template).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load(from url: URL) throws -> FaceTemplate {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError("No face enrolled at \(url.path). Run `faceunlock enroll` first.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(FaceTemplate.self, from: Data(contentsOf: url))
    }
}

enum Matcher {
    static func normalize(_ v: [Float]) -> [Float] {
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? v.map { $0 / norm } : v
    }

    /// Cosine distance between two normalized vectors: 0 = identical, 2 = opposite.
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 2 }
        var dot: Float = 0
        for i in a.indices { dot += a[i] * b[i] }
        return 1 - dot
    }

    /// Average distance to the k closest enrolled samples. Lower = more similar.
    static func score(_ embedding: [Float], against enrolled: [[Float]], k: Int = 3) -> Float {
        let distances = enrolled.map { distance(embedding, $0) }.sorted()
        let n = min(k, distances.count)
        guard n > 0 else { return 2 }
        return distances.prefix(n).reduce(0, +) / Float(n)
    }

    /// Picks a starting threshold from how much the enrolled samples vary:
    /// score each sample against the others, take a high percentile, add margin.
    /// Check it with `faceunlock watch` and override with --threshold.
    static func calibrate(_ enrolled: [[Float]]) -> Float {
        guard enrolled.count > 1 else { return 0.2 }
        var scores: [Float] = []
        for i in enrolled.indices {
            var rest = enrolled
            rest.remove(at: i)
            scores.append(score(enrolled[i], against: rest))
        }
        scores.sort()
        let p95 = scores[min(scores.count - 1, Int(Float(scores.count) * 0.95))]
        return p95 * 1.5
    }
}

/// Basic liveness check: requires the eyes to close and open again.
/// This stops a printed photo. It does not stop a video of you on a screen.
struct BlinkDetector {
    private var recent: [Float] = []
    private var eyesClosed = false
    private(set) var blinked = false

    mutating func add(_ openness: Float) {
        guard openness > 0 else { return }
        recent.append(openness)
        if recent.count > 30 { recent.removeFirst() }
        guard recent.count >= 3 else { return }

        // The 80th percentile of recent frames approximates "eyes open".
        let sorted = recent.sorted()
        let openBaseline = sorted[Int(Float(sorted.count - 1) * 0.8)]

        if !eyesClosed && openness < openBaseline * 0.55 {
            eyesClosed = true
        } else if eyesClosed && openness > openBaseline * 0.8 {
            eyesClosed = false
            blinked = true
        }
    }
}
