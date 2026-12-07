import CoreGraphics
import CoreML
import Vision

/// Turns a cropped face image into a vector. Faces of the same person should
/// produce vectors that are close together.
protocol FaceEmbedder {
    var name: String { get }
    func embed(_ image: CGImage) throws -> [Float]
}

enum EmbedderError: Error, CustomStringConvertible {
    case noOutput
    var description: String { "The embedding model produced no output." }
}

/// Default embedder: Apple's general-purpose image feature print.
/// It works out of the box but was not trained to tell faces apart, so it is
/// the weak link. Use a Core ML face-recognition model for real use.
struct FeaturePrintEmbedder: FaceEmbedder {
    let name = "vision-featureprint"

    func embed(_ image: CGImage) throws -> [Float] {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let observation = request.results?.first else { throw EmbedderError.noOutput }
        let values = observation.floatValues()
        guard !values.isEmpty else { throw EmbedderError.noOutput }
        return values
    }
}

/// Optional embedder: any Core ML model that takes an image and outputs a
/// single multi-array (e.g. a MobileFaceNet / ArcFace model converted with coremltools).
final class CoreMLEmbedder: FaceEmbedder {
    let name: String
    private let model: VNCoreMLModel

    init(url: URL) throws {
        var compiledURL = url
        if url.pathExtension == "mlmodel" || url.pathExtension == "mlpackage" {
            compiledURL = try MLModel.compileModel(at: url)
        }
        model = try VNCoreMLModel(for: MLModel(contentsOf: compiledURL))
        name = "coreml:" + url.lastPathComponent
    }

    func embed(_ image: CGImage) throws -> [Float] {
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let observation = request.results?.first as? VNCoreMLFeatureValueObservation,
              let array = observation.featureValue.multiArrayValue else {
            throw EmbedderError.noOutput
        }
        return (0..<array.count).map { array[$0].floatValue }
    }
}

extension VNFeaturePrintObservation {
    func floatValues() -> [Float] {
        switch elementType {
        case .float:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(elementCount)) }
        case .double:
            return data.withUnsafeBytes { $0.bindMemory(to: Double.self).prefix(elementCount).map(Float.init) }
        default:
            return []
        }
    }
}
