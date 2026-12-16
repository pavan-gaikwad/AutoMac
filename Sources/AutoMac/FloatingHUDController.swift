import AppKit
import AutoMacCore
import SwiftUI

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class FloatingHUDController {
    private var panel: NSPanel?
    private let rootViewBuilder: () -> AnyView
    private var isPassingThrough = false
    private var temporarilyHiddenForAction = false
    private var hasPositionedOnce = false
    private var userMovedPanel = false
    private var positionedScreenNumber: NSNumber?
    private var isProgrammaticFrameChange = false
    private var moveObserver: NSObjectProtocol?

    public init<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        self.rootViewBuilder = { AnyView(content()) }
    }

    public func show() {
        let panel = ensurePanel()
        isPassingThrough = false
        temporarilyHiddenForAction = false
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1.0
        positionIfNeeded(panel)
        panel.orderFrontRegardless()
    }

    public func hide() {
        isPassingThrough = false
        temporarilyHiddenForAction = false
        resignFocus()
        panel?.ignoresMouseEvents = false
        panel?.alphaValue = 1.0
        panel?.orderOut(nil)
    }

    /// Immediately releases key/first-responder focus from the HUD so typing or clicks
    /// never remain trapped inside AutoMac's floating panel.
    public func resignFocus() {
        guard let panel else { return }
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow {
            panel.resignKey()
        }
    }

    /// Makes the HUD click-through and focus-free before executing a native macOS action.
    /// If any target pointer coordinate overlaps the HUD frame, temporarily orders the HUD out
    /// so WindowServer hit-testing and visual click feedback hit the underlying app cleanly.
    /// - Returns: `true` if the panel was temporarily ordered out (caller should allow ~35ms for WindowServer commit).
    @discardableResult
    public func beginExecutionPassThrough(pointerScreenPoints: [CGPoint] = []) -> Bool {
        guard let panel else { return false }
        resignFocus()
        isPassingThrough = true
        panel.ignoresMouseEvents = true

        guard panel.isVisible else { return false }
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        let overlapsHUD = HUDHitGeometry.cgPoints(
            pointerScreenPoints,
            intersectAppKitFrame: panel.frame,
            mainDisplayHeight: mainDisplayHeight,
            margin: 36
        )

        if overlapsHUD {
            temporarilyHiddenForAction = true
            panel.orderOut(nil)
            return true
        }

        panel.alphaValue = 0.55
        return false
    }

    /// Restores normal HUD interactivity (and visibility if it ducked out of the way) after an action finishes.
    /// Always uses non-activating `orderFrontRegardless()` so it never steals focus from the target app.
    public func endExecutionPassThrough(shouldBeVisible: Bool) {
        guard let panel else {
            isPassingThrough = false
            temporarilyHiddenForAction = false
            return
        }
        let wasTemporarilyHidden = temporarilyHiddenForAction
        isPassingThrough = false
        temporarilyHiddenForAction = false
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1.0
        if wasTemporarilyHidden && shouldBeVisible {
            panel.orderFrontRegardless()
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: 396, height: 48)
        let newPanel = NonActivatingHUDPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true
        newPanel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: rootViewBuilder()
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { [weak self, weak newPanel] size in
                guard let self, let panel = newPanel, size.width > 0, size.height > 0 else { return }
                let visibleFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
                let maxAllowedH = min((visibleFrame?.height ?? 760) - 24, 680)
                let desiredW = min(max(ceil(size.width), 300), 600)
                let desiredH = min(ceil(size.height), maxAllowedH)
                if abs(panel.frame.width - desiredW) > 1 || abs(panel.frame.height - desiredH) > 1 {
                    var frame = panel.frame
                    // Keep the top-right corner anchored so pill <-> expanded card transitions cleanly
                    let rightEdge = frame.maxX
                    let topEdge = frame.maxY
                    frame.size.width = desiredW
                    frame.size.height = desiredH
                    frame.origin.x = rightEdge - desiredW
                    frame.origin.y = topEdge - desiredH
                    if let visibleFrame {
                        if frame.minX < visibleFrame.minX + 12 {
                            frame.origin.x = visibleFrame.minX + 12
                        }
                        if frame.maxX > visibleFrame.maxX - 12 {
                            frame.origin.x = visibleFrame.maxX - 12 - frame.size.width
                        }
                        if frame.minY < visibleFrame.minY + 12 {
                            frame.origin.y = visibleFrame.minY + 12
                        }
                        if frame.maxY > visibleFrame.maxY - 12 {
                            frame.origin.y = visibleFrame.maxY - 12 - frame.size.height
                        }
                    }
                    self.setPanelFrameProgrammatically(panel, frame: frame)
                }
            })
        hosting.translatesAutoresizingMaskIntoConstraints = false
        newPanel.contentView = hosting

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: newPanel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isProgrammaticFrameChange else { return }
                self.userMovedPanel = true
                self.positionedScreenNumber = self.panel?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            }
        }

        self.panel = newPanel
        return newPanel
    }

    private func setPanelFrameProgrammatically(_ panel: NSPanel, frame: NSRect) {
        isProgrammaticFrameChange = true
        panel.setFrame(frame, display: true)
        isProgrammaticFrameChange = false
    }

    private func positionIfNeeded(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        guard let visibleFrame = activeScreen?.visibleFrame else { return }
        let activeScreenNumber = activeScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber

        // Preserve user's custom position if they dragged the HUD on the active display and it remains on-screen
        if hasPositionedOnce,
           userMovedPanel,
           positionedScreenNumber == activeScreenNumber,
           visibleFrame.intersects(panel.frame) {
            return
        }

        let fittingSize = panel.contentView?.fittingSize ?? NSSize(width: 396, height: 48)
        let width = max(340, min(fittingSize.width, 600))
        let height = max(48, min(fittingSize.height, 680))

        // Place neatly at top-right below the menu bar so the HUD stays out of center click zones
        // (web content, video thumbnails, chat inputs, dialog buttons).
        let originX = visibleFrame.maxX - width - 20
        let originY = visibleFrame.maxY - height - 16
        setPanelFrameProgrammatically(panel, frame: NSRect(x: originX, y: originY, width: width, height: height))
        hasPositionedOnce = true
        positionedScreenNumber = activeScreenNumber
    }
}

@MainActor
public final class SettingsWindowController {
    private var window: NSWindow?
    private let rootViewBuilder: () -> AnyView

    public init<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        self.rootViewBuilder = { AnyView(content()) }
    }

    func hide() { window?.orderOut(nil) }

    public func show() {
        let window = ensureWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 550),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "AutoMac Settings"
        newWindow.isReleasedWhenClosed = false
        newWindow.contentView = NSHostingView(rootView: rootViewBuilder())
        self.window = newWindow
        return newWindow
    }
}

/// Animated, click-through AI Ghost Cursor that smoothly glides across the screen,
/// displays a compact frosted action pill beside its tip, and pulses a luminous ripple on click.
/// Excluded from ScreenCaptureKit automatically (belongs to AutoMac's own PID) and never intercepts input.
@MainActor
public final class AgentCursorOverlay {
    private var panel: NSPanel?
    private let state = AgentCursorState()
    private var currentCGPoint: CGPoint?
    private var moveTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?

    // Panel geometry: the cursor arrow tip sits at (tipOffsetX, tipOffsetYFromTop) inside the panel
    private let panelWidth: CGFloat = 240
    private let panelHeight: CGFloat = 76
    private let tipOffsetX: CGFloat = 28
    private let tipOffsetYFromTop: CGFloat = 28

    public init() {}

    public func perform(_ cue: AgentCursorCue) {
        moveTask?.cancel()
        fadeTask?.cancel()

        let overlay = ensurePanel()
        state.label = cue.label
        state.style = cue.style

        // Start from last ghost cursor position (or current real mouse cursor on first appearance)
        let startPoint: CGPoint = currentCGPoint ?? currentMouseCGPoint() ?? cue.targetPoint
        if currentCGPoint == nil {
            place(overlay, at: startPoint)
        }
        overlay.alphaValue = 1.0
        overlay.orderFrontRegardless()

        let distance = hypot(cue.targetPoint.x - startPoint.x, cue.targetPoint.y - startPoint.y)
        let glideSeconds = min(max(Double(distance) / 3800.0, 0.11), 0.21)

        moveTask = Task { [weak self] in
            guard let self else { return }
            await self.animateGlide(overlay: overlay, from: startPoint, to: cue.targetPoint, duration: glideSeconds)
            guard !Task.isCancelled else { return }

            if cue.style == .click || cue.style == .clickAndType || cue.style == .drag {
                self.state.triggerClickPulse()
            }

            if cue.style == .drag, let endPoint = cue.secondaryPoint {
                try? await Task.sleep(nanoseconds: 90_000_000)
                guard !Task.isCancelled else { return }
                await self.animateGlide(overlay: overlay, from: cue.targetPoint, to: endPoint, duration: 0.28)
            }

            self.scheduleIdleFade(overlay: overlay)
        }
    }

    public func hideImmediately() {
        moveTask?.cancel()
        fadeTask?.cancel()
        panel?.orderOut(nil)
        currentCGPoint = nil
    }

    private func animateGlide(overlay: NSPanel, from start: CGPoint, to target: CGPoint, duration: Double) async {
        let frames = max(Int(duration * 60.0), 6)
        let stepNanos = UInt64((duration / Double(frames)) * 1_000_000_000)
        for frame in 1...frames {
            if Task.isCancelled { return }
            let linear = Double(frame) / Double(frames)
            // Cubic ease-out for fluid natural deceleration
            let eased = 1.0 - pow(1.0 - linear, 3.0)
            let pt = CGPoint(
                x: start.x + (target.x - start.x) * eased,
                y: start.y + (target.y - start.y) * eased
            )
            place(overlay, at: pt)
            currentCGPoint = pt
            if frame < frames {
                try? await Task.sleep(nanoseconds: stepNanos)
            }
        }
        place(overlay, at: target)
        currentCGPoint = target
    }

    private func scheduleIdleFade(overlay: NSPanel) {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled, let self else { return }
            for step in 1...10 {
                if Task.isCancelled { return }
                overlay.alphaValue = CGFloat(10 - step) / 10.0
                try? await Task.sleep(nanoseconds: 24_000_000)
            }
            overlay.orderOut(nil)
            overlay.alphaValue = 1.0
            self.currentCGPoint = nil
        }
    }

    private func place(_ overlay: NSPanel, at cgPoint: CGPoint) {
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        let appKitTipY = mainDisplayHeight - cgPoint.y
        let originX = cgPoint.x - tipOffsetX
        let originY = appKitTipY - (panelHeight - tipOffsetYFromTop)
        overlay.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func currentMouseCGPoint() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .screenSaver
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.contentView = NSHostingView(rootView: AgentCursorView(state: state))
        self.panel = newPanel
        return newPanel
    }
}

@MainActor
private final class AgentCursorState: ObservableObject {
    @Published var label: String = "Click"
    @Published var style: AgentCursorCue.Style = .click
    @Published var pulseScale: CGFloat = 0.4
    @Published var pulseOpacity: Double = 0.0
    @Published var pointerScale: CGFloat = 1.0

    func triggerClickPulse() {
        pulseScale = 0.35
        pulseOpacity = 0.95
        pointerScale = 0.82
        withAnimation(.easeOut(duration: 0.36)) {
            pulseScale = 1.45
            pulseOpacity = 0.0
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) {
            pointerScale = 1.0
        }
    }
}

private struct AgentCursorView: View {
    @ObservedObject var state: AgentCursorState

    private var accentGradient: LinearGradient {
        switch state.style {
        case .clickAndType:
            return LinearGradient(colors: [.mint, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .scroll, .drag:
            return LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(colors: [.cyan, .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var accentColor: Color {
        switch state.style {
        case .clickAndType: return .mint
        case .scroll, .drag: return .orange
        default: return .cyan
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Expanding click ripple centered right at the cursor tip (28, 28)
            Circle()
                .strokeBorder(accentColor, lineWidth: 2.5)
                .background(Circle().fill(accentColor.opacity(0.22)))
                .frame(width: 44, height: 44)
                .scaleEffect(state.pulseScale)
                .opacity(state.pulseOpacity)
                .position(x: 28, y: 28)

            // Soft luminous halo behind pointer tip
            Circle()
                .fill(accentColor.opacity(0.28))
                .frame(width: 14, height: 14)
                .blur(radius: 3)
                .position(x: 28, y: 28)

            // Crisp custom glowing AI pointer arrow anchored at (28, 28)
            CursorArrowShape()
                .fill(accentGradient)
                .overlay(
                    CursorArrowShape()
                        .stroke(Color.white, lineWidth: 1.7)
                )
                .shadow(color: accentColor.opacity(0.65), radius: 6, y: 2)
                .frame(width: 22, height: 26)
                .scaleEffect(state.pointerScale, anchor: .topLeading)
                .offset(x: 27, y: 26)

            // Compact frosted pill badge next to cursor showing what the agent is doing
            if !state.label.isEmpty {
                HStack(spacing: 4) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 5, height: 5)
                    Text(state.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.76))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(accentColor.opacity(0.55), lineWidth: 0.9)
                        )
                )
                .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
                .offset(x: 46, y: 42)
            }
        }
        .frame(width: 240, height: 76, alignment: .topLeading)
    }
}

private struct CursorArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY * 0.88))
        path.addLine(to: CGPoint(x: rect.maxX * 0.34, y: rect.maxY * 0.66))
        path.addLine(to: CGPoint(x: rect.maxX * 0.56, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX * 0.74, y: rect.maxY * 0.90))
        path.addLine(to: CGPoint(x: rect.maxX * 0.52, y: rect.maxY * 0.57))
        path.addLine(to: CGPoint(x: rect.maxX * 0.92, y: rect.maxY * 0.52))
        path.closeSubpath()
        return path
    }
}
