import CoreGraphics
import XCTest
@testable import AutoMacCore

final class MacActionAndCoordinateTests: XCTestCase {
    func testNormalizedPointMappingWithOffsetDisplay() {
        let bounds = CGRect(x: 1920, y: 0, width: 1440, height: 900)
        let center = NormalizedPoint(x: 500, y: 500).toScreenPoint(in: bounds)
        XCTAssertEqual(center.x, 1920 + 720, accuracy: 0.001)
        XCTAssertEqual(center.y, 450, accuracy: 0.001)

        let clamped = NormalizedPoint(x: -50, y: 1500).toScreenPoint(in: bounds)
        XCTAssertEqual(clamped.x, 1920, accuracy: 0.001)
        XCTAssertEqual(clamped.y, 900, accuracy: 0.001)
    }

    func testDecodeActionsAndModifierAliases() throws {
        let json = """
        {
          "thought": "Focus address bar",
          "status": "continue",
          "spoken_response": "Focusing address bar",
          "action": {
            "type": "key_press",
            "key": "l",
            "modifiers": ["cmd", "shift"]
          }
        }
        """
        let decision = try JSONDecoder().decode(AgentDecision.self, from: Data(json.utf8))
        XCTAssertEqual(decision.status, .continue)
        XCTAssertEqual(decision.action, .keyPress(key: "l", modifiers: [.command, .shift]))
    }

    func testDecodeClickVariants() throws {
        let doubleClickJSON = """
        {"thought":"Open file","status":"continue","action":{"type":"double_click","x":250,"y":750}}
        """
        let decision = try JSONDecoder().decode(AgentDecision.self, from: Data(doubleClickJSON.utf8))
        XCTAssertEqual(decision.action, .click(x: 250, y: 750, button: .left, clickCount: 2))
    }

    func testKeyCodeMapper() {
        XCTAssertNotNil(KeyCodeMapper.keyCode(for: "return"))
        XCTAssertNotNil(KeyCodeMapper.keyCode(for: "Space"))
        XCTAssertNotNil(KeyCodeMapper.keyCode(for: "command-unknown") == nil ? 0 : nil)
        let flags = KeyCodeMapper.eventFlags(for: [.command, .option])
        XCTAssertTrue(flags.contains(.maskCommand))
        XCTAssertTrue(flags.contains(.maskAlternate))
        XCTAssertFalse(flags.contains(.maskShift))
    }

    func testScaledDimensionsPreservesAspectRatio() {
        let (w, h) = ScreenCaptureService.scaledDimensions(width: 2880, height: 1800, maxDimension: 1440)
        XCTAssertEqual(w, 1440)
        XCTAssertEqual(h, 900)

        let (smallW, smallH) = ScreenCaptureService.scaledDimensions(width: 1280, height: 800, maxDimension: 1440)
        XCTAssertEqual(smallW, 1280)
        XCTAssertEqual(smallH, 800)
    }
}
