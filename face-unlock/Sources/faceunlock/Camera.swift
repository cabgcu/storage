import AVFoundation
import CoreVideo

enum CameraError: Error, CustomStringConvertible {
    case accessDenied, noCamera, cannotConfigure

    var description: String {
        switch self {
        case .accessDenied:
            return "Camera access denied. Allow it for your terminal app in System Settings > Privacy & Security > Camera."
        case .noCamera:
            return "No camera found."
        case .cannotConfigure:
            return "Could not configure the camera session."
        }
    }
}

/// Streams frames from the built-in camera as an AsyncStream of pixel buffers.
/// Only the newest frame is kept, so slow processing never builds up a backlog.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "faceunlock.camera")
    private var continuation: AsyncStream<CVPixelBuffer>.Continuation?

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func start() throws -> AsyncStream<CVPixelBuffer> {
        let builtIn = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices.first
        guard let device = builtIn ?? AVCaptureDevice.default(for: .video) else {
            throw CameraError.noCamera
        }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        // Small frames are plenty for a face at laptop distance and are processed
        // much faster, which means quicker matches and fewer missed blinks.
        for preset in [AVCaptureSession.Preset.vga640x480, .hd1280x720, .high] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        guard session.canAddInput(input) else { throw CameraError.cannotConfigure }
        session.addInput(input)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CameraError.cannotConfigure }
        session.addOutput(output)
        session.commitConfiguration()

        let stream = AsyncStream<CVPixelBuffer>(bufferingPolicy: .bufferingNewest(1)) { cont in
            self.continuation = cont
        }
        session.startRunning()
        return stream
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
        continuation?.finish()
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        continuation?.yield(pixelBuffer)
    }
}
