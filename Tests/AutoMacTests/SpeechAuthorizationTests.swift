import Speech
import XCTest
@testable import AutoMacCore

@MainActor
final class SpeechAuthorizationTests: XCTestCase {
    func testBackgroundResponseResumesOnMainActor() async {
        for status in [SFSpeechRecognizerAuthorizationStatus.authorized, .denied, .restricted, .notDetermined] {
            let granted = await PermissionManager.ensureSpeechAccess(status: .notDetermined) { respond in
                DispatchQueue.global(qos: .default).async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    respond(status)
                }
            }
            MainActor.assertIsolated()
            XCTAssertEqual(granted, status == .authorized)
        }
    }

    func testDeterminedStatusNeverPromptsAgain() async {
        for status in [SFSpeechRecognizerAuthorizationStatus.authorized, .denied, .restricted] {
            let granted = await PermissionManager.ensureSpeechAccess(status: status) { respond in
                XCTFail("Already determined access should not prompt again")
                respond(.denied)
            }
            XCTAssertEqual(granted, status == .authorized)
        }
    }
}
