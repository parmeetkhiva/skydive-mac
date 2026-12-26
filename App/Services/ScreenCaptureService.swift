import AppKit
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import SkydiveCore

/// Continuously captures the active macOS desktop via ScreenCaptureKit while excluding Skydive's own HUD/overlays.
final class ScreenCaptureService: NSObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.skydive.screencapture", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let frameLock = NSLock()

    private var stream: SCStream?
    private var latestFrame: ScreenFrame?
    private var isRunning = false
    private var captureWidth = 1280
    private var captureHeight = 720

    func start(frameIntervalMs: Int) async throws {
        guard !isRunning else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            return
        }

        // Exclude Skydive's own HUD & annotation windows so the vision model sees the clean desktop.
        let ownBundleId = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { win in
            win.owningApplication?.bundleIdentifier == ownBundleId
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        let aspect = Double(display.width) / max(Double(display.height), 1.0)
        captureWidth = 1280
        captureHeight = max(360, Int((1280.0 / aspect).rounded()))

        config.width = captureWidth
        config.height = captureHeight
        config.minimumFrameInterval = CMTime(value: Int64(max(frameIntervalMs, 100)), timescale: 1000)
        config.queueDepth = 3
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let scStream = SCStream(filter: filter, configuration: config, delegate: nil)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await scStream.startCapture()

        stream = scStream
        isRunning = true
    }

    func stop() async {
        guard isRunning, let activeStream = stream else { return }
        try? await activeStream.stopCapture()
        stream = nil
        isRunning = false
    }

    func currentFrame() -> ScreenFrame? {
        frameLock.lock()
        defer { frameLock.unlock() }
        return latestFrame
    }
}

extension ScreenCaptureService: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let ciImage = CIImage(cvImageBuffer: imageBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            return
        }

        let frame = ScreenFrame(jpegData: jpeg, width: cgImage.width, height: cgImage.height)
        frameLock.lock()
        latestFrame = frame
        frameLock.unlock()
    }
}
