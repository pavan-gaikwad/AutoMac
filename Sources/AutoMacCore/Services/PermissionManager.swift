import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Speech

public struct PermissionSnapshot: Equatable, Sendable {
    public let accessibility: Bool
    public let screenRecording: Bool
    public let microphone: Bool
    public let speechRecognition: Bool

    public var allGranted: Bool {
        accessibility && screenRecording && microphone && speechRecognition
    }

    public var missingPermissions: [String] {
        var missing: [String] = []
        if !accessibility { missing.append("Accessibility") }
        if !screenRecording { missing.append("Screen Recording") }
        if !microphone { missing.append("Microphone") }
        if !speechRecognition { missing.append("Speech Recognition") }
        return missing
    }

    public init(
        accessibility: Bool = false,
        screenRecording: Bool = false,
        microphone: Bool = false,
        speechRecognition: Bool = false
    ) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.microphone = microphone
        self.speechRecognition = speechRecognition
    }
}

@MainActor
public final class PermissionManager: ObservableObject {
    @Published public private(set) var snapshot: PermissionSnapshot

    public init() {
        self.snapshot = Self.currentSnapshot()
    }

    public func refresh() {
        snapshot = Self.currentSnapshot()
    }

    public static func currentSnapshot() -> PermissionSnapshot {
        let accessibility = AXIsProcessTrusted()
        let screenRecording = CGPreflightScreenCaptureAccess()
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        return PermissionSnapshot(
            accessibility: accessibility,
            screenRecording: screenRecording,
            microphone: microphone,
            speechRecognition: speech
        )
    }

    public func requestAccessibility() {
        let options: NSDictionary = ["AXTrustedCheckOptionPrompt": true]
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    public func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        refresh()
    }

    public func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    public func requestSpeechRecognition() async {
        _ = await Self.ensureSpeechAccess()
        refresh()
    }

    static func ensureSpeechAccess(
        status: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus(),
        request: (@escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void = {
            SFSpeechRecognizer.requestAuthorization($0)
        }
    ) async -> Bool {
        guard status == .notDetermined else { return status == .authorized }
        return await withCheckedContinuation { continuation in
            // TCC may call back on a background queue. Only the awaiting task is main-actor bound.
            request { @Sendable result in
                continuation.resume(returning: result == .authorized)
            }
        }
    }

    public func requestAllMissing() async {
        if !snapshot.microphone {
            await requestMicrophone()
        }
        if !snapshot.speechRecognition {
            await requestSpeechRecognition()
        }
        if !snapshot.screenRecording {
            requestScreenRecording()
        }
        if !snapshot.accessibility {
            requestAccessibility()
        }
        refresh()
    }

    public func openSystemSettings(pane: PrivacyPane) {
        if let url = URL(string: pane.settingsURLString) {
            NSWorkspace.shared.open(url)
        }
    }
}

public enum PrivacyPane: String, Sendable {
    case accessibility
    case screenRecording
    case microphone
    case speechRecognition

    public var settingsURLString: String {
        switch self {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        }
    }
}
