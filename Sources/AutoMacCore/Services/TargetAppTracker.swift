import AppKit
import CoreGraphics
import Foundation

enum VisibleWindow {
    @MainActor static func hasWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return list?.contains {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid &&
            $0[kCGWindowLayer as String] as? Int == 0 &&
            ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
        } == true
    }
}

/// Tracks the user's last active non-AutoMac application and restores window focus
/// before executing native CGEvent keyboard/mouse actions so AutoMac's HUD or Menu Bar
/// never steals keyboard shortcuts (like Command+W) or swallows clicks.
@MainActor
public final class TargetAppTracker {
    public static let shared = TargetAppTracker()

    private(set) var activationGeneration = 0
    public private(set) var lastTargetPID: pid_t?
    public private(set) var lastTargetAppName: String?
    public private(set) var lastTargetBundleID: String?
    /// Tracks the browser app name whose media/audio was most recently paused or resumed,
    /// so follow-up commands like "and close the tab" target the exact browser that was playing!
    public var lastMediaBrowserName: String?

    private let ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    private var observer: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?

    private init() {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            record(front)
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.activationGeneration += 2 }
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.activationGeneration += 1
                self?.record(app)
            }
        }
    }

    public func record(_ app: NSRunningApplication) {
        guard app.processIdentifier != ownPID, !app.isTerminated else { return }
        // Never overwrite the tracked user app with background XPC/accessory services (e.g. LinkedNotesUIService).
        guard app.activationPolicy == .regular
            || (app.activationPolicy == .accessory && VisibleWindow.hasWindow(app.processIdentifier)) else {
            return
        }
        lastTargetPID = app.processIdentifier
        lastTargetAppName = MacSystemContextCollector.canonicalAppName(for: app) ?? app.localizedName
        lastTargetBundleID = app.bundleIdentifier
    }

    public struct RunningAppCandidate: Sendable, Equatable {
        public let pid: pid_t
        public let canonicalName: String
        public let localizedName: String
        public let isRegular: Bool
        public let isProhibited: Bool

        public init(pid: pid_t, canonicalName: String, localizedName: String, isRegular: Bool, isProhibited: Bool) {
            self.pid = pid
            self.canonicalName = canonicalName
            self.localizedName = localizedName
            self.isRegular = isRegular
            self.isProhibited = isProhibited
        }
    }

    /// Pure, deterministic ranking for `preferredAppName` that strictly prefers `.regular` GUI apps
    /// and exact matches over substring matches — preventing background `.accessory`/`.prohibited`
    /// system services (like `LinkedNotesUIService`) from hijacking `Notes` or other apps.
    public nonisolated static func selectBestPID(
        preferredAppName: String,
        candidates: [RunningAppCandidate],
        frontmostPID: pid_t?,
        ownPID: pid_t
    ) -> pid_t? {
        let lowered = preferredAppName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return nil }

        let eligible = candidates.filter { $0.pid != ownPID && !$0.isProhibited }
        let regular = eligible.filter(\.isRegular)

        func isExact(_ c: RunningAppCandidate) -> Bool {
            c.canonicalName.lowercased() == lowered || c.localizedName.lowercased() == lowered
        }
        func isSubstring(_ c: RunningAppCandidate) -> Bool {
            let can = c.canonicalName.lowercased()
            let loc = c.localizedName.lowercased()
            return (!can.isEmpty && (can.contains(lowered) || lowered.contains(can)))
                || (!loc.isEmpty && (loc.contains(lowered) || lowered.contains(loc)))
        }
        func pickPreferringFrontmost(_ list: [RunningAppCandidate]) -> pid_t? {
            if let frontmostPID, let front = list.first(where: { $0.pid == frontmostPID }) {
                return front.pid
            }
            return list.first?.pid
        }

        // 1. Exact match among regular GUI apps (with menu bars & normal windows)
        if let pid = pickPreferringFrontmost(regular.filter(isExact)) {
            return pid
        }
        // 2. Substring match among regular GUI apps
        if let pid = pickPreferringFrontmost(regular.filter(isSubstring)) {
            return pid
        }
        // 3. Exact match only among non-prohibited accessory apps (e.g. Spotlight / Raycast) — never substring!
        if let pid = pickPreferringFrontmost(eligible.filter { !$0.isRegular && isExact($0) }) {
            return pid
        }
        return nil
    }

    /// Resolves the best target application PID (never returning AutoMac's own PID).
    public func resolveTargetPID(preferredAppName: String? = nil) -> pid_t? {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let preferred = preferredAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !preferred.isEmpty {
            let candidates: [RunningAppCandidate] = NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.processIdentifier != ownPID, !app.isTerminated else { return nil }
                return RunningAppCandidate(
                    pid: app.processIdentifier,
                    canonicalName: MacSystemContextCollector.canonicalAppName(for: app) ?? "",
                    localizedName: MacSystemContextCollector.stripInvisibleMarks(app.localizedName ?? ""),
                    isRegular: app.activationPolicy == .regular,
                    isProhibited: app.activationPolicy == .prohibited
                )
            }
            if let matchedPID = Self.selectBestPID(
                preferredAppName: preferred,
                candidates: candidates,
                frontmostPID: frontPID,
                ownPID: ownPID
            ) {
                return matchedPID
            }
        }

        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID,
           front.activationPolicy == .regular {
            record(front)
            return front.processIdentifier
        }

        if let saved = lastTargetPID,
           let running = NSRunningApplication(processIdentifier: saved),
           !running.isTerminated,
           running.activationPolicy == .regular {
            return saved
        }

        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID,
           front.activationPolicy != .prohibited {
            record(front)
            return front.processIdentifier
        }

        return topNonAutoMacWindowOwnerPID()
    }

    /// Returns the non-AutoMac PID owning the topmost visible normal window under `screenPoint` (CG top-left coords).
    public func ownerPID(at screenPoint: CGPoint) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if rect.contains(screenPoint) {
                return pid
            }
        }
        return nil
    }

    /// Explicitly activates `pid`, yields AutoMac's focus, and polls until `pid` is truly frontmost.
    @discardableResult
    public func ensureFocused(pid: pid_t, timeoutMs: Int = 350) async -> Bool {
        guard !Task.isCancelled, pid != ownPID else { return false }
        let finish = CommandTiming.current?.begin(.focus)
        defer { finish?() }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }

        // Always resign AutoMac's own key windows (including .nonactivatingPanel HUDs)
        // BEFORE checking frontmostApplication, because a non-activating NSPanel can hold
        // key focus and swallow keyboard/mouse input even while another app is frontmost!
        var hadAutoMacKeyWindow = false
        for window in (NSApp?.windows ?? []) where window.isKeyWindow {
            hadAutoMacKeyWindow = true
            window.makeFirstResponder(nil)
            window.resignKey()
        }

        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            record(app)
            if hadAutoMacKeyWindow {
                app.activate(options: [.activateAllWindows])
                try? await Task.sleep(nanoseconds: 35_000_000)
            }
            return true
        }

        if NSApp?.isActive == true {
            NSApp?.deactivate()
        }

        // Use NSRunningApplication.activate (macOS 14+ activates cleanly even from LSUIElement apps)
        app.activate(options: [.activateAllWindows])

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline && !Task.isCancelled {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                record(app)
                // Brief settle for window server key-focus routing
                try? await Task.sleep(nanoseconds: 25_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        // Fallback via AppleScript "System Events" frontmost property when macOS blocks background activate
        let frontNow = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        if !Task.isCancelled, !frontNow, let appName = app.localizedName {
            _ = await activateViaAppleScript(appName: appName)
            try? await Task.sleep(nanoseconds: 80_000_000)
        }

        let succeeded = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        if succeeded {
            record(app)
        }
        return succeeded
    }

    /// Ensures the user's real target app (never AutoMac) is frontmost and ready for keyboard/scroll input.
    public func ensureTargetAppFocused(preferredAppName: String? = nil) async -> (focused: Bool, appName: String?) {
        guard let pid = resolveTargetPID(preferredAppName: preferredAppName) else {
            return (false, nil)
        }
        let ok = await ensureFocused(pid: pid)
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName
        return (ok, name)
    }

    /// Waits for a newly launched app or URL handler to become frontmost.
    public func waitForNonAutoMacFocus(preferredAppName: String? = nil, timeoutMs: Int = 900) async -> String? {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        let expectedLower = preferredAppName?.lowercased()
        while Date() < deadline && !Task.isCancelled {
            if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
                let canonical = MacSystemContextCollector.canonicalAppName(for: front) ?? ""
                let localized = MacSystemContextCollector.stripInvisibleMarks(front.localizedName ?? "")
                let displayName = !canonical.isEmpty ? canonical : localized
                if let expectedLower, !expectedLower.isEmpty {
                    let cLower = canonical.lowercased()
                    let lLower = localized.lowercased()
                    let matched = (!cLower.isEmpty && (cLower == expectedLower || cLower.contains(expectedLower) || expectedLower.contains(cLower)))
                        || (!lLower.isEmpty && (lLower == expectedLower || lLower.contains(expectedLower) || expectedLower.contains(lLower)))
                    if matched {
                        record(front)
                        return displayName
                    }
                } else {
                    record(front)
                    return displayName
                }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if !Task.isCancelled, let preferredAppName, let pid = resolveTargetPID(preferredAppName: preferredAppName) {
            _ = await ensureFocused(pid: pid, timeoutMs: 350)
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            record(front)
            return MacSystemContextCollector.canonicalAppName(for: front) ?? front.localizedName
        }
        return nil
    }

    private func topNonAutoMacWindowOwnerPID() -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0 else {
                continue
            }
            return pid
        }
        return nil
    }

    private func activateViaAppleScript(appName: String) async -> Bool {
        let trace = CommandTiming.current
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let escaped = appName.replacingOccurrences(of: "\"", with: "\\\"")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "tell application \"\(escaped)\" to activate"]
                do {
                    guard trace?.report.marks[.cancelled] == nil else { continuation.resume(returning: false); return }
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus == 0)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }
}
