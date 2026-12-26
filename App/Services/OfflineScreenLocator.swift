import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SkydiveCore
import Vision

struct LocatedScreenTarget: Sendable {
    let label: String
    let center: SkydiveCore.NormalizedPoint
    let normalizedX: Double
    let normalizedY: Double
    let normalizedWidth: Double
    let normalizedHeight: Double
    let source: String
}

/// 100% offline on-screen element finder & live Accessibility UI snapshot builder combining:
/// 1. Live macOS Accessibility UI Tree (`AXUIElement`) of the frontmost app
/// 2. On-device Apple Vision OCR (`VNRecognizeTextRequest`) on the live desktop frame
final class OfflineScreenLocator: Sendable {
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXPopUpButton", "AXCheckBox",
        "AXMenuItem", "AXMenuButton", "AXTabButton", "AXRadioButton", "AXLink",
        "AXComboBox", "AXSearchField", "AXToolbarButton", "AXStaticText"
    ]

    /// Extracts the frontmost app name, window title, and up to 40 visible interactive UI elements
    /// with normalized coordinates so Gemini / Local Vision AI can click with pixel precision.
    func captureDesktopUIContext() -> DesktopUIContext {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return DesktopUIContext(frontmostAppName: "Desktop")
        }
        let appName = frontApp.localizedName ?? "Unknown App"
        guard AXIsProcessTrusted() else {
            return DesktopUIContext(frontmostAppName: appName)
        }

        let screenBounds = CGDisplayBounds(CGMainDisplayID())
        guard screenBounds.width > 0, screenBounds.height > 0 else {
            return DesktopUIContext(frontmostAppName: appName)
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var winRef: CFTypeRef?
        var windowTitle = ""
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let win = winRef {
            windowTitle = copyStringAttribute(win as! AXUIElement, kAXTitleAttribute as CFString) ?? ""
        }

        var elements: [DesktopUIContext.ElementSummary] = []
        var seenLabels = Set<String>()
        var queue: [AXUIElement] = [appElement]
        var visited = 0

        while !queue.isEmpty && visited < 320 && elements.count < 40 {
            let elem = queue.removeFirst()
            visited += 1

            let role = copyStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if Self.interactiveRoles.contains(role),
               let rect = copyFrame(elem),
               rect.width >= 6, rect.height >= 6,
               rect.origin.x >= screenBounds.minX - 20,
               rect.origin.y >= screenBounds.minY - 20 {
                let rawLabel = [
                    copyStringAttribute(elem, kAXTitleAttribute as CFString),
                    copyStringAttribute(elem, kAXDescriptionAttribute as CFString),
                    copyStringAttribute(elem, kAXPlaceholderValueAttribute as CFString),
                    copyStringAttribute(elem, kAXHelpAttribute as CFString)
                ]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }

                if let label = rawLabel {
                    let cleanLabel = label.count > 44 ? String(label.prefix(44)) + "…" : label
                    let cx = Double((rect.midX - screenBounds.origin.x) / screenBounds.width)
                    let cy = Double((rect.midY - screenBounds.origin.y) / screenBounds.height)
                    let dedupKey = "\(role)|\(cleanLabel)|\(Int(cx * 20))|\(Int(cy * 20))"
                    if !seenLabels.contains(dedupKey) {
                        seenLabels.insert(dedupKey)
                        elements.append(
                            DesktopUIContext.ElementSummary(
                                role: role,
                                label: cleanLabel,
                                center: SkydiveCore.NormalizedPoint(x: cx, y: cy)
                            )
                        )
                    }
                }
            }

            if let children = copyChildren(elem) {
                queue.append(contentsOf: children.prefix(35))
            }
        }

        return DesktopUIContext(
            frontmostAppName: appName,
            windowTitle: windowTitle,
            visibleElements: elements
        )
    }

    func locate(query: String, latestFrame: ScreenFrame?) async -> LocatedScreenTarget? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }

        // Pass 1: Native macOS Accessibility UI Tree (instant, semantic buttons/menus/fields)
        if let axHit = locateViaAccessibilityTree(needle: needle) {
            return axHit
        }

        // Pass 2: On-device Apple Vision OCR over the live desktop image (works in browsers, Electron, canvases)
        return await locateViaVisionOCR(needle: needle, latestFrame: latestFrame)
    }

    // MARK: - Pass 1: Accessibility Tree

    private func locateViaAccessibilityTree(needle: String) -> LocatedScreenTarget? {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        let screenBounds = CGDisplayBounds(CGMainDisplayID())
        guard screenBounds.width > 0, screenBounds.height > 0 else { return nil }

        var queue: [AXUIElement] = [appElement]
        var visited = 0
        let maxNodes = 400
        var bestHit: (score: Int, target: LocatedScreenTarget)?

        while !queue.isEmpty && visited < maxNodes {
            let element = queue.removeFirst()
            visited += 1

            let candidateTexts = [
                copyStringAttribute(element, kAXTitleAttribute as CFString),
                copyStringAttribute(element, kAXDescriptionAttribute as CFString),
                copyStringAttribute(element, kAXHelpAttribute as CFString),
                copyStringAttribute(element, kAXValueAttribute as CFString)
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

            for text in candidateTexts {
                let lower = text.lowercased()
                let score: Int
                if lower == needle {
                    score = 100
                } else if lower.hasPrefix(needle) {
                    score = 80
                } else if lower.contains(needle) {
                    score = 60
                } else {
                    continue
                }

                if let rect = copyFrame(element), rect.width >= 4, rect.height >= 4 {
                    let nx = Double((rect.origin.x - screenBounds.origin.x) / screenBounds.width)
                    let ny = Double((rect.origin.y - screenBounds.origin.y) / screenBounds.height)
                    let nw = Double(rect.width / screenBounds.width)
                    let nh = Double(rect.height / screenBounds.height)
                    let target = LocatedScreenTarget(
                        label: text,
                        center: SkydiveCore.NormalizedPoint(x: nx + nw / 2.0, y: ny + nh / 2.0),
                        normalizedX: min(max(nx, 0), 1),
                        normalizedY: min(max(ny, 0), 1),
                        normalizedWidth: min(max(nw, 0.01), 1),
                        normalizedHeight: min(max(nh, 0.01), 1),
                        source: "Accessibility"
                    )
                    if bestHit == nil || score > bestHit!.score {
                        bestHit = (score, target)
                    }
                    if score == 100 {
                        return target
                    }
                }
            }

            if let children = copyChildren(element) {
                queue.append(contentsOf: children.prefix(40))
            }
        }

        return bestHit?.target
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private func copyChildren(_ element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? [AXUIElement]
    }

    private func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    // MARK: - Pass 2: On-Device Apple Vision OCR

    private func locateViaVisionOCR(needle: String, latestFrame: ScreenFrame?) async -> LocatedScreenTarget? {
        let cgImage: CGImage?
        if let jpeg = latestFrame?.jpegData,
           let rep = NSBitmapImageRep(data: jpeg),
           let img = rep.cgImage {
            cgImage = img
        } else {
            cgImage = nil
        }

        guard let image = cgImage else { return nil }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    var best: (score: Int, target: LocatedScreenTarget)?

                    for obs in observations {
                        guard let top = obs.topCandidates(1).first else { continue }
                        let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        let lower = text.lowercased()
                        let score: Int
                        if lower == needle {
                            score = 100
                        } else if lower.contains(needle) {
                            score = 75
                        } else {
                            continue
                        }

                        // Vision boundingBox origin is bottom-left; flip Y to top-left normalized coordinates
                        let box = obs.boundingBox
                        let nx = Double(box.origin.x)
                        let ny = Double(1.0 - box.origin.y - box.size.height)
                        let nw = Double(box.size.width)
                        let nh = Double(box.size.height)

                        let target = LocatedScreenTarget(
                            label: text,
                            center: SkydiveCore.NormalizedPoint(x: nx + nw / 2.0, y: ny + nh / 2.0),
                            normalizedX: min(max(nx, 0), 1),
                            normalizedY: min(max(ny, 0), 1),
                            normalizedWidth: min(max(nw, 0.01), 1),
                            normalizedHeight: min(max(nh, 0.01), 1),
                            source: "On-Device Vision OCR"
                        )
                        if best == nil || score > best!.score {
                            best = (score, target)
                        }
                    }
                    continuation.resume(returning: best?.target)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
