import AppKit
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import SkydiveCore

struct ScreenCaptureResult: Sendable {
    let frame: ScreenFrame?
    let method: String
    let errorMessage: String?
}

/// Captures the active macOS desktop via ScreenCaptureKit with automatic `/usr/sbin/screencapture` CLI fallback,
/// never hard-blocking on stale `CGPreflightScreenCaptureAccess()`.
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
        let (filter, config) = try await makeFilterAndConfig(frameIntervalMs: frameIntervalMs)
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

    func captureFreshFrame() async -> ScreenFrame? {
        await captureFreshFrameWithDiagnostics().frame
    }

    /// Attempts live ScreenCaptureKit capture first (excluding Skydive's HUD), then falls back
    /// to macOS's `/usr/sbin/screencapture` if ScreenCaptureKit fails or hits a TCC quirk.
    func captureFreshFrameWithDiagnostics() async -> ScreenCaptureResult {
        var scError: String?

        // Tier 1: ScreenCaptureKit SCScreenshotManager (excludes Skydive HUD cleanly)
        do {
            let (filter, config) = try await makeFilterAndConfig(frameIntervalMs: 250)
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78]), !jpeg.isEmpty {
                let frame = ScreenFrame(jpegData: jpeg, width: cgImage.width, height: cgImage.height)
                storeLatest(frame)
                return ScreenCaptureResult(frame: frame, method: "ScreenCaptureKit", errorMessage: nil)
            }
        } catch {
            scError = error.localizedDescription
        }

        // Tier 2: Native macOS `/usr/sbin/screencapture` CLI fallback (reliable across macOS 14/15/26 TCC quirks)
        if let cliFrame = await captureViaScreencaptureCLI() {
            storeLatest(cliFrame)
            return ScreenCaptureResult(frame: cliFrame, method: "screencapture", errorMessage: nil)
        }

        // Tier 3: Reuse any valid recent SCStream frame if available
        if let cached = currentFrame(), !cached.jpegData.isEmpty {
            return ScreenCaptureResult(frame: cached, method: "SCStream cache", errorMessage: nil)
        }

        let detail = scError ?? "macOS denied screen capture."
        return ScreenCaptureResult(
            frame: nil,
            method: "none",
            errorMessage: "Screen capture failed (\(detail)). If you upgraded Skydive, open Settings (⌘,) → Permissions → click \"Reset Stale Permissions\", toggle Screen Recording ON, then quit & reopen Skydive."
        )
    }

    private func captureViaScreencaptureCLI() async -> ScreenFrame? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tmpPath = NSTemporaryDirectory() + "skydive-frame-\(UUID().uuidString).jpg"
                defer { try? FileManager.default.removeItem(atPath: tmpPath) }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-m", "-t", "jpg", tmpPath]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    guard proc.terminationStatus == 0,
                          let rawData = try? Data(contentsOf: URL(fileURLWithPath: tmpPath)),
                          let image = NSImage(data: rawData),
                          let tiff = image.tiffRepresentation,
                          let bitmap = NSBitmapImageRep(data: tiff),
                          bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
                        continuation.resume(returning: nil)
                        return
                    }

                    // Downscale to max 1280px wide so vision requests stay fast
                    let maxW = 1280
                    if bitmap.pixelsWide <= maxW {
                        continuation.resume(returning: ScreenFrame(
                            jpegData: rawData,
                            width: bitmap.pixelsWide,
                            height: bitmap.pixelsHigh
                        ))
                        return
                    }

                    let scale = Double(maxW) / Double(bitmap.pixelsWide)
                    let targetW = maxW
                    let targetH = max(360, Int((Double(bitmap.pixelsHigh) * scale).rounded()))
                    if let resized = Self.resizeBitmap(bitmap, width: targetW, height: targetH),
                       let jpeg = resized.representation(using: .jpeg, properties: [.compressionFactor: 0.78]) {
                        continuation.resume(returning: ScreenFrame(jpegData: jpeg, width: targetW, height: targetH))
                    } else {
                        continuation.resume(returning: ScreenFrame(jpegData: rawData, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
                    }
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func resizeBitmap(_ rep: NSBitmapImageRep, width: Int, height: Int) -> NSBitmapImageRep? {
        guard let cgImg = rep.cgImage else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let outCG = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: outCG)
    }

    private func storeLatest(_ frame: ScreenFrame) {
        frameLock.lock()
        latestFrame = frame
        frameLock.unlock()
    }

    private func makeFilterAndConfig(frameIntervalMs: Int) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "SkydiveScreenCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active display found."])
        }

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

        return (filter, config)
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
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            return
        }

        storeLatest(ScreenFrame(jpegData: jpeg, width: cgImage.width, height: cgImage.height))
    }
}
