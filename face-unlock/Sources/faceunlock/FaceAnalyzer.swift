import CoreImage
import CoreVideo
import Vision

/// What we learn from one camera frame that contains exactly one usable face.
struct FaceFrame {
    let embedding: [Float]   // L2-normalized identity vector
    let eyeOpenness: Float   // average eye height/width ratio, used for blink detection
    let quality: Float       // Vision face capture quality, 0...1
}

/// Reasons a frame was skipped. These are normal and expected, not failures.
enum FrameIssue: Error, CustomStringConvertible {
    case noFace, multipleFaces, faceTooSmall, badPose, cropFailed

    var description: String {
        switch self {
        case .noFace: return "No face in view."
        case .multipleFaces: return "More than one face in view."
        case .faceTooSmall: return "Move closer to the camera."
        case .badPose: return "Face the camera more directly."
        case .cropFailed: return "Could not crop the face."
        }
    }
}

final class FaceAnalyzer {
    private let embedder: FaceEmbedder
    private let ciContext = CIContext()

    init(embedder: FaceEmbedder) {
        self.embedder = embedder
    }

    func analyze(_ pixelBuffer: CVPixelBuffer, measureQuality: Bool = true) throws -> FaceFrame {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        let landmarksRequest = VNDetectFaceLandmarksRequest()
        landmarksRequest.constellation = .constellation76Points
        try handler.perform([landmarksRequest])

        let faces = landmarksRequest.results ?? []
        guard !faces.isEmpty else { throw FrameIssue.noFace }
        guard faces.count == 1 else { throw FrameIssue.multipleFaces }
        let face = faces[0]

        guard face.boundingBox.width >= 0.12 else { throw FrameIssue.faceTooSmall }
        let yaw = face.yaw?.floatValue ?? 0
        let roll = face.roll?.floatValue ?? 0
        guard abs(yaw) < 0.45, abs(roll) < 0.45 else { throw FrameIssue.badPose }

        var quality: Float = 0
        if measureQuality {
            let qualityRequest = VNDetectFaceCaptureQualityRequest()
            qualityRequest.inputFaceObservations = [face]
            try handler.perform([qualityRequest])
            quality = qualityRequest.results?.first?.faceCaptureQuality ?? 0
        }

        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                               height: CVPixelBufferGetHeight(pixelBuffer))
        let crop = try faceCrop(pixelBuffer, face: face, imageSize: imageSize)
        let embedding = Matcher.normalize(try embedder.embed(crop))

        return FaceFrame(embedding: embedding,
                         eyeOpenness: eyeOpenness(face, imageSize: imageSize),
                         quality: quality)
    }

    /// Crops the face (plus a small margin) out of the frame.
    /// Vision and Core Image both use a bottom-left origin, so the rect maps directly.
    private func faceCrop(_ pixelBuffer: CVPixelBuffer, face: VNFaceObservation, imageSize: CGSize) throws -> CGImage {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        var rect = VNImageRectForNormalizedRect(face.boundingBox, Int(imageSize.width), Int(imageSize.height))
        rect = rect.insetBy(dx: -rect.width * 0.15, dy: -rect.height * 0.15).intersection(image.extent)
        guard !rect.isEmpty, let cg = ciContext.createCGImage(image.cropped(to: rect), from: rect) else {
            throw FrameIssue.cropFailed
        }
        return cg
    }

    private func eyeOpenness(_ face: VNFaceObservation, imageSize: CGSize) -> Float {
        guard let landmarks = face.landmarks,
              let left = landmarks.leftEye,
              let right = landmarks.rightEye else { return 0 }
        let l = aspectRatio(left.pointsInImage(imageSize: imageSize))
        let r = aspectRatio(right.pointsInImage(imageSize: imageSize))
        return (l + r) / 2
    }

    private func aspectRatio(_ points: [CGPoint]) -> Float {
        guard points.count >= 4,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max(),
              maxX > minX else { return 0 }
        return Float((maxY - minY) / (maxX - minX))
    }
}
