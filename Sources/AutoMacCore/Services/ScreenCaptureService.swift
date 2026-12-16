import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public protocol ScreenCapturing: Sendable {
    func captureVerificationScreen() async throws -> ScreenContext
    func captureActiveScreen(goal: String?) async throws -> ScreenContext
    func captureActiveScreen(goal: String?, cleanForBoxModel: Bool) async throws -> ScreenContext
}

public extension ScreenCapturing {
    func captureVerificationScreen() async throws -> ScreenContext {
        try await captureActiveScreen(goal: nil)
    }

    func captureActiveScreen() async throws -> ScreenContext {
        try await captureActiveScreen(goal: nil)
    }

    func captureActiveScreen(goal: String?, cleanForBoxModel: Bool) async throws -> ScreenContext {
        try await captureActiveScreen(goal: goal)
    }
}

public enum ScreenCaptureError: LocalizedError, Sendable {
    case permissionDenied
    case noDisplayFound
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required. Grant access to AutoMac in System Settings > Privacy & Security > Screen Recording."
        case .noDisplayFound:
            return "No active display was found to capture."
        case .encodingFailed:
            return "Failed to encode captured screenshot as JPEG."
        }
    }
}

public struct ScreenCaptureService: ScreenCapturing {
    private let maxDimension: Int
    private let jpegQuality: Double
    private let maxBytes: Int

    /// Defaults keep payloads fast (~120-260KB) and crisp (1536px wide, matching Jev's 1568px native ceiling)
    /// while capturing native Retina backing pixels in memory for razor-sharp Pass-2 zoom crops on dense UIs.
    public init(maxDimension: Int = 1536, jpegQuality: Double = 0.76, maxBytes: Int = 280_000) {
        self.maxDimension = maxDimension
        self.jpegQuality = jpegQuality
        self.maxBytes = maxBytes
    }

    public func captureActiveScreen(goal: String? = nil) async throws -> ScreenContext {
        try await capture(goal: goal, verificationOnly: false, cleanForBoxModel: false)
    }

    public func captureActiveScreen(goal: String?, cleanForBoxModel: Bool) async throws -> ScreenContext {
        try await capture(goal: goal, verificationOnly: false, cleanForBoxModel: cleanForBoxModel)
    }

    public func captureVerificationScreen() async throws -> ScreenContext {
        try await capture(goal: nil, verificationOnly: true, cleanForBoxModel: true)
    }

    private func capture(goal: String?, verificationOnly: Bool, cleanForBoxModel: Bool) async throws -> ScreenContext {
        if !CGPreflightScreenCaptureAccess() {
            throw ScreenCaptureError.permissionDenied
        }

        let trace = CommandTiming.current
        let discovery = trace?.begin(.discovery)
        let shareableContent = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: true
        )

        discovery?()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filter: SCContentFilter
        let displayBounds: CGRect
        let backingScale: CGFloat
        var verificationWindow: CGWindowID?
        if verificationOnly {
            guard let id = await Self.frontWindowID(),
                  let window = shareableContent.windows.first(where: { $0.windowID == id }) else {
                throw ScreenCaptureError.noDisplayFound
            }
            verificationWindow = id
            filter = SCContentFilter(desktopIndependentWindow: window)
            displayBounds = window.frame
            backingScale = 1.0
        } else {
            guard let display = Self.selectTargetDisplay(from: shareableContent.displays) else {
                throw ScreenCaptureError.noDisplayFound
            }
            let excludedApps = shareableContent.applications.filter { $0.processID == ownPID }
            filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let targetDisplayID = display.displayID
            displayBounds = CGDisplayBounds(targetDisplayID)
            backingScale = await MainActor.run {
                NSScreen.screens.first(where: {
                    let screenNum = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
                    return screenNum == targetDisplayID
                })?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            }
        }

        // Capture native Retina pixels (capped at 3072px on 5K/6K displays) so Pass-2 zoom crops on dense UIs
        // (Calendar dates, toolbars, spreadsheets) are razor-sharp instead of upscaling a blurry JPEG!
        let (nativeWidth, nativeHeight) = verificationOnly
            ? Self.scaledDimensions(width: Int(displayBounds.width), height: Int(displayBounds.height), maxDimension: maxDimension)
            : Self.scaledDimensions(
                width: Int((displayBounds.width * backingScale).rounded()),
                height: Int((displayBounds.height * backingScale).rounded()),
                maxDimension: 3072
            )

        let config = SCStreamConfiguration()
        config.width = nativeWidth
        config.height = nativeHeight
        config.showsCursor = true
        config.capturesAudio = false

        try Task.checkCancellation()
        let capture = trace?.begin(.capture)
        let nativeImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        )

        capture?()
        trace?.captured()
        try Task.checkCancellation()
        if let verificationWindow {
            guard await Self.frontWindowID() == verificationWindow else { throw ScreenCaptureError.noDisplayFound }
            let identity = await MainActor.run {
                let front = NSWorkspace.shared.frontmostApplication
                return (front?.localizedName, front?.bundleIdentifier)
            }
            let finish = trace?.begin(.jpeg)
            defer { finish?() }
            guard let data = Self.encodeAdaptiveJPEG(nativeImage, initialQuality: jpegQuality, maxBytes: maxBytes) else {
                throw ScreenCaptureError.encodingFailed
            }
            return ScreenContext(imageData: data, displayBounds: displayBounds, imageWidth: nativeImage.width,
                                 imageHeight: nativeImage.height, frontmostAppName: identity.0, frontmostAppBundleID: identity.1)
        }

        let (pass1Width, pass1Height) = Self.scaledDimensions(
            width: nativeImage.width,
            height: nativeImage.height,
            maxDimension: maxDimension
        )
        let pass1Image: CGImage = (nativeImage.width > pass1Width || nativeImage.height > pass1Height)
            ? (Self.resizeImage(nativeImage, width: pass1Width, height: pass1Height) ?? nativeImage)
            : nativeImage

        // Clean box-model fast path (~250-350ms faster!): skip AX tree walk, Vision OCR, and badge drawing!
        // Keep only the instant workspace snapshot + 1-call `focusedTextInputLabel` check.
        if cleanForBoxModel {
            let metadata = await Self.collectWorkspaceMetadata(
                excludingPID: ownPID,
                displayBounds: displayBounds,
                goal: goal,
                includeAXElements: false
            )
            try Task.checkCancellation()
            let jpeg = trace?.begin(.jpeg)
            defer { jpeg?() }
            guard let cleanJPEG = Self.encodeAdaptiveJPEG(pass1Image, initialQuality: jpegQuality, maxBytes: maxBytes) else {
                throw ScreenCaptureError.encodingFailed
            }
            return ScreenContext(
                imageData: cleanJPEG,
                cleanImageData: cleanJPEG,
                nativeImage: nativeImage,
                mimeType: "image/jpeg",
                displayBounds: displayBounds,
                imageWidth: pass1Image.width,
                imageHeight: pass1Image.height,
                frontmostAppName: metadata.frontmostAppName,
                frontmostAppBundleID: metadata.frontmostAppBundleID,
                visibleWindows: metadata.visibleWindows,
                uiElements: [],
                systemSnapshot: metadata.systemSnapshot,
                focusedTextInputLabel: metadata.focusedTextInputLabel,
                clickabilityMap: metadata.clickabilityMap,
                menuBarItems: metadata.menuBarItems
            )
        }

        // Fallback Set-of-Mark path for non-box decision models: run on-device Vision OCR in parallel with AX metadata
        let ocrTask = Task.detached(priority: .userInitiated) { () -> [VisionOCRService.RecognizedTextItem] in
            VisionOCRService.recognizeText(in: pass1Image, maxItems: 140)
        }
        let metadata = await Self.collectWorkspaceMetadata(
            excludingPID: ownPID,
            displayBounds: displayBounds,
            goal: goal,
            includeAXElements: true
        )
        try Task.checkCancellation()
        let ocr = trace?.begin(.ocr)
        let ocrItems = await ocrTask.value
        ocr?()
        let rankedElements = Self.mergeAndRankElements(
            axElements: metadata.axElements,
            ocrItems: ocrItems,
            goal: goal,
            maxElements: 10
        )

        try Task.checkCancellation()
        let jpeg = trace?.begin(.jpeg)
        defer { jpeg?() }
        guard let cleanJPEG = Self.encodeAdaptiveJPEG(pass1Image, initialQuality: jpegQuality, maxBytes: maxBytes) else {
            throw ScreenCaptureError.encodingFailed
        }
        let annotatedImage: CGImage
        let jpegData: Data
        if rankedElements.isEmpty {
            annotatedImage = pass1Image
            jpegData = cleanJPEG
        } else {
            annotatedImage = Self.annotateImage(pass1Image, elements: rankedElements) ?? pass1Image
            jpegData = Self.encodeAdaptiveJPEG(annotatedImage, initialQuality: jpegQuality, maxBytes: maxBytes) ?? cleanJPEG
        }

        return ScreenContext(
            imageData: jpegData,
            cleanImageData: cleanJPEG,
            nativeImage: nativeImage,
            mimeType: "image/jpeg",
            displayBounds: displayBounds,
            imageWidth: annotatedImage.width,
            imageHeight: annotatedImage.height,
            frontmostAppName: metadata.frontmostAppName,
            frontmostAppBundleID: metadata.frontmostAppBundleID,
            visibleWindows: metadata.visibleWindows,
            uiElements: rankedElements,
            systemSnapshot: metadata.systemSnapshot,
            focusedTextInputLabel: metadata.focusedTextInputLabel,
            clickabilityMap: metadata.clickabilityMap,
            menuBarItems: metadata.menuBarItems
        )
    }

    /// Merges Accessibility DOM/native controls with Vision OCR text detections, deduplicates
    /// overlapping items, and ranks the top `maxElements` by goal relevance and page-body priority.
    public static func mergeAndRankElements(
        axElements: [AccessibilityInspector.RawAXElement],
        ocrItems: [VisionOCRService.RecognizedTextItem],
        goal: String?,
        maxElements: Int = 12
    ) -> [UIElementTarget] {
        struct ScoredTarget {
            let role: String
            let label: String
            let center: NormalizedPoint
            let rect: CGRect
            let source: UIElementSource
            let isTextInput: Bool
            let score: Double
        }

        let goalTokens = tokenizeGoal(goal ?? "")
        var pool: [ScoredTarget] = []

        // 1. Add Accessibility elements
        for ax in axElements {
            let inToolbarStrip = ax.normalizedCenter.y < 105.0 && !ax.inWebContent
            var score = ax.inWebContent ? 6.0 : (inToolbarStrip ? 1.5 : 3.5)
            if ax.isTextInput {
                score += 4.5
            }
            if ax.role == "AXLink" || ax.role == "AXButton" {
                score += 1.5
            }
            score += keywordRelevanceScore(label: ax.label, goalTokens: goalTokens)
            pool.append(ScoredTarget(
                role: ax.role,
                label: ax.label,
                center: ax.normalizedCenter,
                rect: ax.normalizedRect,
                source: ax.inWebContent ? .accessibilityWeb : .accessibilityNative,
                isTextInput: ax.isTextInput,
                score: score
            ))
        }

        // 2. Add Vision OCR text targets (captures webpage links, videos, chat names, buttons AX misses!)
        for ocr in ocrItems {
            let inToolbarStrip = ocr.normalizedCenter.y < 95.0
            var score = inToolbarStrip ? 1.2 : 4.2
            let lowered = ocr.text.lowercased()
            let looksInteractive = lowered.contains("search")
                || lowered.contains("sign in")
                || lowered.contains("log in")
                || lowered.contains("continue")
                || lowered.contains("submit")
                || lowered.contains("accept")
                || lowered.contains("play")
                || lowered.contains("send")
                || lowered.contains("new")
                || lowered.contains("open")
                || lowered.contains("compose")
            if looksInteractive {
                score += 2.5
            }
            score += keywordRelevanceScore(label: ocr.text, goalTokens: goalTokens)
            pool.append(ScoredTarget(
                role: "OCRText",
                label: ocr.text,
                center: ocr.normalizedCenter,
                rect: ocr.normalizedRect,
                source: .visionOCR,
                isTextInput: lowered.contains("search") && ocr.normalizedRect.width > 120,
                score: score
            ))
        }

        // Sort highest score first, tie-break top-to-bottom
        let sorted = pool.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.01 {
                return lhs.score > rhs.score
            }
            return lhs.center.y < rhs.center.y
        }

        // Deduplicate spatially close targets (tightened to 14 normalized units so adjacent dates/buttons survive!)
        var chosen: [UIElementTarget] = []
        for item in sorted {
            let tooClose = chosen.contains { existing in
                let dx = existing.normalizedCenter.x - item.center.x
                let dy = existing.normalizedCenter.y - item.center.y
                return hypot(dx, dy) < 14.0
            }
            if tooClose { continue }

            chosen.append(UIElementTarget(
                index: chosen.count + 1,
                role: item.role,
                label: item.label,
                normalizedCenter: item.center,
                normalizedRect: item.rect,
                source: item.source,
                isTextInput: item.isTextInput
            ))

            if chosen.count >= maxElements {
                break
            }
        }

        return chosen
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "onto", "open",
        "click", "press", "type", "website", "page", "browser", "app", "mac", "please",
        "can", "you", "then", "after", "now", "here", "there"
    ]

    private static func tokenizeGoal(_ goal: String) -> [String] {
        goal.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { ($0.count >= 2 || (!$0.isEmpty && $0.allSatisfy(\.isNumber))) && !stopWords.contains($0) }
    }

    private static func keywordRelevanceScore(label: String, goalTokens: [String]) -> Double {
        guard !label.isEmpty, !goalTokens.isEmpty else { return 0 }
        let lowered = label.lowercased()
        var matches = 0.0
        for token in goalTokens {
            if lowered == token {
                matches += 14.0
            } else if lowered.contains(token) {
                matches += 8.0
            }
        }
        return matches
    }

    /// Crops a generous padded zoom window around a normalized bounding box (0..1 top-left) from JPEG data
    /// and returns `(croppedJPEG, cropRectNormalized0to1)` for Jev Pass-2 refinement.
    public static func cropZoomRegion(
        from imageData: Data,
        around box: CGRect,
        paddingFactor: Double = 3.2
    ) -> (data: Data, cropRect: CGRect)? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return cropZoomRegion(from: cgImage, around: box, paddingFactor: paddingFactor)
    }

    /// Crops directly from a native-resolution Retina `CGImage` so dense UI elements (Calendar dates,
    /// toolbar icons, spreadsheet cells) stay razor-sharp in Pass-2 refinement with surrounding context.
    public static func cropZoomRegion(
        from cgImage: CGImage,
        around box: CGRect,
        paddingFactor: Double = 3.2
    ) -> (data: Data, cropRect: CGRect)? {
        let imgW = Double(cgImage.width)
        let imgH = Double(cgImage.height)
        guard imgW > 0, imgH > 0 else { return nil }

        // Generous minimum context (28% of display) ensures neighboring cells/dates are visible even if Pass 1 was slightly off!
        let targetW = max(box.width, 0.09) * paddingFactor
        let targetH = max(box.height, 0.09) * paddingFactor
        let cropW = min(max(targetW, 0.28), 0.60)
        let cropH = min(max(targetH, 0.28), 0.60)

        let centerX = box.midX
        let centerY = box.midY
        let originX = min(max(centerX - cropW / 2.0, 0.0), 1.0 - cropW)
        let originY = min(max(centerY - cropH / 2.0, 0.0), 1.0 - cropH)

        let pixelRect = CGRect(
            x: (originX * imgW).rounded(),
            y: (originY * imgH).rounded(),
            width: (cropW * imgW).rounded(),
            height: (cropH * imgH).rounded()
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

        guard pixelRect.width >= 32, pixelRect.height >= 32,
              let cropped = cgImage.cropping(to: pixelRect) else {
            return nil
        }

        // Fit cleanly into Jev's ideal 512..1280px window (no blurry upscaling when cropping from native Retina!)
        let finalImage: CGImage
        if cropped.width < 320 || cropped.height < 320 {
            let scale = max(384.0 / Double(cropped.width), 384.0 / Double(cropped.height))
            let newW = min(Int((Double(cropped.width) * scale).rounded()), 1280)
            let newH = min(Int((Double(cropped.height) * scale).rounded()), 1280)
            finalImage = resizeImage(cropped, width: newW, height: newH) ?? cropped
        } else if cropped.width > 1280 || cropped.height > 1280 {
            let (newW, newH) = scaledDimensions(width: cropped.width, height: cropped.height, maxDimension: 1280)
            finalImage = resizeImage(cropped, width: newW, height: newH) ?? cropped
        } else {
            finalImage = cropped
        }

        guard let encoded = encodeAdaptiveJPEG(finalImage, initialQuality: 0.82, maxBytes: 220_000) else {
            return nil
        }
        let actualNormRect = CGRect(
            x: pixelRect.origin.x / imgW,
            y: pixelRect.origin.y / imgH,
            width: pixelRect.width / imgW,
            height: pixelRect.height / imgH
        )
        return (encoded, actualNormRect)
    }

    private static func resizeImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    @MainActor private static func frontWindowID() -> CGWindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return list.first {
            $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier &&
            $0[kCGWindowLayer as String] as? Int == 0 && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
        }?[kCGWindowNumber as String] as? CGWindowID
    }

    private static func selectTargetDisplay(from displays: [SCDisplay]) -> SCDisplay? {
        guard !displays.isEmpty else { return nil }
        if let mouseLocation = CGEvent(source: nil)?.location {
            if let matching = displays.first(where: { CGDisplayBounds($0.displayID).contains(mouseLocation) }) {
                return matching
            }
        }
        let mainID = CGMainDisplayID()
        return displays.first(where: { $0.displayID == mainID }) ?? displays.first
    }

    public static func scaledDimensions(width: Int, height: Int, maxDimension: Int) -> (Int, Int) {
        let safeW = max(width, 1)
        let safeH = max(height, 1)
        let longest = max(safeW, safeH)
        guard longest > maxDimension else {
            return (safeW, safeH)
        }
        let scale = Double(maxDimension) / Double(longest)
        return (max(Int(Double(safeW) * scale), 280), max(Int(Double(safeH) * scale), 280))
    }

    /// Draws subtle, non-obstructive numbered corner badges ([1]..[12]) on detected UI & OCR targets.
    private static func annotateImage(_ image: CGImage, elements: [UIElementTarget]) -> CGImage? {
        let width = image.width
        let height = image.height
        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(image, in: fullRect)

        let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let font = NSFont.boldSystemFont(ofSize: 11)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]

        for element in elements {
            let boxX = (element.normalizedRect.origin.x / 1000.0) * CGFloat(width)
            let boxW = (element.normalizedRect.width / 1000.0) * CGFloat(width)
            let boxH = (element.normalizedRect.height / 1000.0) * CGFloat(height)
            let boxYTopLeft = (element.normalizedRect.origin.y / 1000.0) * CGFloat(height)
            let boxYBottomLeft = CGFloat(height) - boxYTopLeft - boxH
            let rect = CGRect(x: boxX, y: boxYBottomLeft, width: boxW, height: boxH)

            let outlineColor: NSColor = element.source == .visionOCR ? .systemCyan : .systemOrange
            ctx.setStrokeColor(outlineColor.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(rect)

            let badgeText = "\(element.index)" as NSString
            let textSize = badgeText.size(withAttributes: textAttrs)
            let badgeW = max(textSize.width + 8, 17)
            let badgeH = textSize.height + 2
            // Place badge just outside top-left corner so it never covers the label text
            let badgeX = min(max(rect.minX - 2, 2), CGFloat(width) - badgeW - 2)
            let badgeY = min(max(rect.maxY + 1, 2), CGFloat(height) - badgeH - 2)
            let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

            let path = CGPath(roundedRect: badgeRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            let fillColor: NSColor = element.source == .visionOCR ? .systemBlue : .systemRed
            ctx.setFillColor(fillColor.withAlphaComponent(0.88).cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            let drawPoint = CGPoint(
                x: badgeRect.midX - textSize.width / 2,
                y: badgeRect.midY - textSize.height / 2
            )
            badgeText.draw(at: drawPoint, withAttributes: textAttrs)
        }

        return ctx.makeImage()
    }

    private static func encodeAdaptiveJPEG(_ image: CGImage, initialQuality: Double, maxBytes: Int) -> Data? {
        var quality = initialQuality
        var lastData: Data?
        for _ in 0..<4 {
            if let data = encodeJPEG(image, quality: quality) {
                lastData = data
                if data.count <= maxBytes {
                    return data
                }
            }
            quality = max(0.32, quality - 0.14)
        }
        return lastData
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    private struct WorkspaceMetadata: Sendable {
        let frontmostAppName: String?
        let frontmostAppBundleID: String?
        let visibleWindows: [String]
        let axElements: [AccessibilityInspector.RawAXElement]
        let systemSnapshot: MacSystemSnapshot
        let focusedTextInputLabel: String?
        let clickabilityMap: ScreenClickabilityMap?
        let menuBarItems: [MenuBarItem]
    }

    @MainActor
    private static func collectWorkspaceMetadata(
        excludingPID: pid_t,
        displayBounds: CGRect,
        goal: String? = nil,
        includeAXElements: Bool = true
    ) -> WorkspaceMetadata {
        let snapshot = MacSystemContextCollector.collect(excludingPID: excludingPID)
        let resolvedPID = TargetAppTracker.shared.resolveTargetPID()
        let frontName = snapshot.frontmostAppName
        let frontBundle = snapshot.frontmostAppBundleID

        var windowSummaries: [String] = []
        for app in snapshot.openApps {
            if app.windowTitles.isEmpty {
                continue
            }
            for title in app.windowTitles {
                let label = "\(app.name): \(title)"
                if !windowSummaries.contains(label) {
                    windowSummaries.append(label)
                }
                if windowSummaries.count >= 10 { break }
            }
            if windowSummaries.count >= 10 { break }
        }

        let axElements: [AccessibilityInspector.RawAXElement]
        let clickabilityMap: ScreenClickabilityMap?
        if includeAXElements {
            let ax = CommandTiming.current?.begin(.accessibility)
            defer { ax?() }
            axElements = AccessibilityInspector.inspectFrontmostWindowElements(
                displayBounds: displayBounds,
                excludingPID: excludingPID,
                preferredPID: resolvedPID,
                maxElements: 35
            )
            clickabilityMap = AccessibilityInspector.inspectClickabilityMap(
                displayBounds: displayBounds,
                excludingPID: excludingPID,
                preferredPID: resolvedPID
            )
        } else {
            axElements = []
            // Fast bounded <=55ms AX clickability scan (no OCR, no visual badges) so the model knows
            // which controls are actually clickable vs. non-clickable static headers (e.g. Calendar "December 2026")!
            let ax = CommandTiming.current?.begin(.accessibility)
            defer { ax?() }
            clickabilityMap = AccessibilityInspector.inspectClickabilityMap(
                displayBounds: displayBounds,
                excludingPID: excludingPID,
                preferredPID: resolvedPID
            )
        }
        let focusedInput = AccessibilityInspector.focusedTextInputLabel(
            excludingPID: excludingPID,
            preferredPID: resolvedPID
        )
        let relevantMenuItems: [MenuBarItem] = {
            guard let goal, !goal.isEmpty, let pid = resolvedPID, pid != excludingPID else { return [] }
            let all = MenuBarService.menuItems(forPID: pid, bundleID: frontBundle)
            return MenuBarService.relevantItems(for: goal, in: all, maxCount: 5)
        }()

        return WorkspaceMetadata(
            frontmostAppName: frontName,
            frontmostAppBundleID: frontBundle,
            visibleWindows: windowSummaries,
            axElements: axElements,
            systemSnapshot: snapshot,
            focusedTextInputLabel: focusedInput,
            clickabilityMap: clickabilityMap,
            menuBarItems: relevantMenuItems
        )
    }
}
