import CoreVideo
import Foundation

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Options {
    var store = FaceStore.defaultURL
    var model: URL?
    var samples = 25
    var timeout: TimeInterval = 8
    var requireBlink = true
    var threshold: Float?
    var requiredMatches = 2
    var verbose = false
}

let usageText = """
faceunlock: enroll and recognize your face with the Mac's camera.

USAGE
  faceunlock enroll  [--samples N] [--model PATH] [--store PATH]
  faceunlock verify  [--timeout SECONDS] [--threshold X] [--no-blink] [--verbose] [--store PATH]
  faceunlock watch   [--threshold X] [--store PATH]
  faceunlock info    [--store PATH]
  faceunlock reset   [--store PATH]
  faceunlock set-password
  faceunlock forget-password
  faceunlock unlock-test
  faceunlock agent   [--store PATH]

COMMANDS
  enroll   Capture your face and save a template.
  verify   Check the person at the camera. Exit code 0 = match, 1 = no match, 2 = error.
  watch    Show live match scores, to tune the threshold. Ctrl-C to quit.
  info     Show what is enrolled.
  reset    Delete the enrolled face.
  set-password     Check your Mac login password and save it in your login keychain.
  forget-password  Remove the saved password.
  unlock-test      Lock the screen; it types the saved password to test unlocking.
  agent            Background mode (run by the LaunchAgent): when the display wakes
                   on a locked screen, check your face and type your password.

OPTIONS
  --samples N        Samples to capture when enrolling (default 25).
  --model PATH       Core ML face-embedding model (.mlmodel/.mlpackage/.mlmodelc).
                     Without it, Vision's generic feature print is used.
  --store PATH       Template file (default ~/Library/Application Support/FaceUnlock/template.json).
  --timeout SECONDS  How long verify waits (default 8).
  --threshold X      Override the saved match threshold (lower = stricter).
  --no-blink         Skip the blink check (testing only).
  --verbose          Print per-frame scores during verify.
"""

func say(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func fmt(_ x: Float) -> String { String(format: "%.3f", x) }

func parseOptions(_ args: [String]) throws -> Options {
    var o = Options()
    var i = 0
    func value(for flag: String) throws -> String {
        i += 1
        guard i < args.count else { throw CLIError("\(flag) needs a value.") }
        return args[i]
    }
    while i < args.count {
        let flag = args[i]
        switch flag {
        case "--samples":
            guard let n = Int(try value(for: flag)), n >= 5 else { throw CLIError("--samples must be 5 or more.") }
            o.samples = n
        case "--model":
            o.model = URL(fileURLWithPath: try value(for: flag)).standardizedFileURL
        case "--store":
            o.store = URL(fileURLWithPath: (try value(for: flag) as NSString).expandingTildeInPath)
        case "--timeout":
            guard let t = Double(try value(for: flag)), t > 0 else { throw CLIError("--timeout must be a positive number.") }
            o.timeout = t
        case "--threshold":
            guard let t = Float(try value(for: flag)), t > 0 else { throw CLIError("--threshold must be a positive number.") }
            o.threshold = t
        case "--no-blink":
            o.requireBlink = false
        case "--verbose", "-v":
            o.verbose = true
        default:
            throw CLIError("Unknown option \(flag).")
        }
        i += 1
    }
    return o
}

private func makeEmbedder(modelPath: String?) throws -> FaceEmbedder {
    if let path = modelPath { return try CoreMLEmbedder(url: URL(fileURLWithPath: path)) }
    return FeaturePrintEmbedder()
}

private func openCamera() async throws -> (Camera, AsyncStream<CVPixelBuffer>) {
    guard await Camera.requestAccess() else { throw CameraError.accessDenied }
    let camera = Camera()
    let frames = try camera.start()
    return (camera, frames)
}

/// Stops the camera after `seconds`, so a camera that never delivers frames can't hang us.
private func watchdog(_ camera: Camera, after seconds: TimeInterval) -> Task<Void, Never> {
    Task {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        if !Task.isCancelled { camera.stop() }
    }
}

// MARK: - enroll

func enroll(_ o: Options) async throws {
    let embedder = try makeEmbedder(modelPath: o.model?.path)
    let analyzer = FaceAnalyzer(embedder: embedder)
    let (camera, frames) = try await openCamera()
    let guardTask = watchdog(camera, after: 90)
    defer { guardTask.cancel(); camera.stop() }

    say("Look at the camera in normal lighting. While I capture, slowly turn your head a little")
    say("left, right, up and down. Remove glasses partway through if you sometimes don't wear them.")

    var embeddings: [[Float]] = []
    var lastMessage = ""
    var frameCount = 0
    let deadline = Date().addingTimeInterval(60)

    for await pixelBuffer in frames {
        if Date() > deadline { break }
        frameCount += 1
        if frameCount <= 20 { continue }          // let auto-exposure settle
        if frameCount % 4 != 0 { continue }       // spread samples across head positions
        do {
            let frame = try analyzer.analyze(pixelBuffer)
            guard frame.quality >= 0.2 else {
                if lastMessage != "low" { say("  Image quality is low: add light or hold still."); lastMessage = "low" }
                continue
            }
            embeddings.append(frame.embedding)
            lastMessage = ""
            say("  captured \(embeddings.count)/\(o.samples)  (quality \(fmt(frame.quality)))")
            if embeddings.count >= o.samples { break }
        } catch let issue as FrameIssue {
            if lastMessage != issue.description { say("  \(issue.description)"); lastMessage = issue.description }
        }
    }

    guard embeddings.count >= max(5, o.samples / 2) else {
        throw CLIError("Only captured \(embeddings.count) good samples. Try again with better light, facing the camera.")
    }

    let threshold = o.threshold ?? Matcher.calibrate(embeddings)
    let template = FaceTemplate(embedder: embedder.name,
                                modelPath: o.model?.path,
                                embeddings: embeddings,
                                threshold: threshold,
                                created: Date())
    try FaceStore.save(template, to: o.store)
    say("Enrolled \(embeddings.count) samples with \(embedder.name).")
    say("Match threshold: \(fmt(threshold)). Saved to \(o.store.path)")
    say("Next: run `faceunlock watch` and compare your scores with a photo or another person.")
}

// MARK: - verify

func verify(_ o: Options) async throws -> Bool {
    let template = try FaceStore.load(from: o.store)
    let embedder = try makeEmbedder(modelPath: template.modelPath)
    let analyzer = FaceAnalyzer(embedder: embedder)
    let threshold = o.threshold ?? template.threshold

    let (camera, frames) = try await openCamera()
    let guardTask = watchdog(camera, after: o.timeout + 3)
    defer { guardTask.cancel(); camera.stop() }

    say(o.requireBlink ? "Look at the camera and blink." : "Look at the camera.")

    var blink = BlinkDetector()
    var matches = 0
    var bestScore: Float?
    let deadline = Date().addingTimeInterval(o.timeout)

    for await pixelBuffer in frames {
        if Date() > deadline { break }
        guard let frame = try? analyzer.analyze(pixelBuffer, measureQuality: false) else { continue }
        blink.add(frame.eyeOpenness)
        let score = Matcher.score(frame.embedding, against: template.embeddings)
        bestScore = min(bestScore ?? score, score)
        if score <= threshold { matches += 1 }
        if o.verbose {
            say("  score \(fmt(score)) \(score <= threshold ? "match" : "     ")  eyes \(fmt(frame.eyeOpenness))  blinked \(blink.blinked)")
        }
        if matches >= o.requiredMatches && (!o.requireBlink || blink.blinked) {
            return true
        }
    }

    let scoreText = bestScore.map { "best score \(fmt($0)) (threshold \(fmt(threshold)))" } ?? "no usable face seen"
    say("  timed out after \(Int(o.timeout))s: \(scoreText), \(matches) matching frames, blink \(blink.blinked ? "seen" : "NOT seen")")
    return false
}

// MARK: - watch

func watch(_ o: Options) async throws {
    let template = try FaceStore.load(from: o.store)
    let analyzer = FaceAnalyzer(embedder: try makeEmbedder(modelPath: template.modelPath))
    let threshold = o.threshold ?? template.threshold
    let (camera, frames) = try await openCamera()
    defer { camera.stop() }

    say("Threshold \(fmt(threshold)). Lower scores = more similar. Ctrl-C to quit.")
    say("Try: yourself, yourself in dim light, a photo of you on your phone, another person.")
    var blink = BlinkDetector()
    var lastLine = Date.distantPast

    for await pixelBuffer in frames {
        do {
            let frame = try analyzer.analyze(pixelBuffer)
            blink.add(frame.eyeOpenness)
            guard Date().timeIntervalSince(lastLine) > 0.25 else { continue }
            lastLine = Date()
            let score = Matcher.score(frame.embedding, against: template.embeddings)
            say("score \(fmt(score))  \(score <= threshold ? "MATCH   " : "no match")  quality \(fmt(frame.quality))  eyes \(fmt(frame.eyeOpenness))  blinked \(blink.blinked)")
        } catch let issue as FrameIssue {
            guard Date().timeIntervalSince(lastLine) > 1 else { continue }
            lastLine = Date()
            say(issue.description)
        }
    }
}

// MARK: - info / reset

func info(_ o: Options) throws {
    let t = try FaceStore.load(from: o.store)
    print("""
    Template:   \(o.store.path)
    Enrolled:   \(t.created)
    Embedder:   \(t.embedder)\(t.modelPath.map { " (\($0))" } ?? "")
    Samples:    \(t.embeddings.count) x \(t.embeddings.first?.count ?? 0) values
    Threshold:  \(fmt(t.threshold))
    """)
}

func reset(_ o: Options) throws {
    guard FileManager.default.fileExists(atPath: o.store.path) else {
        say("Nothing enrolled at \(o.store.path).")
        return
    }
    try FileManager.default.removeItem(at: o.store)
    say("Deleted \(o.store.path).")
}
