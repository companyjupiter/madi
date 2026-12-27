import XCTest
@testable import SovereignCore

final class PreviewCommandTests: XCTestCase {
    private func command(_ forced: String, _ caps: Set<String>) -> String {
        EngineProcess.previewCommand(path: "/tmp/p 1.wav", offset: 12.5, forced: forced, capabilities: caps)
    }

    func testMarkersFollowTheDeclaredCapabilities() {
        XCTAssertEqual(command("안녕 하세요", []), "PREVIEW /tmp/p 1.wav")
        XCTAssertEqual(command("안녕\n하세요 ", ["preview-fp"]), "PREVIEW /tmp/p 1.wav %%FP 안녕 하세요")
        XCTAssertEqual(command("", ["preview-fp", "preview-at"]), "PREVIEW /tmp/p 1.wav %%AT 12.500")
        XCTAssertEqual(command("hi", ["preview-fp", "preview-at"]), "PREVIEW /tmp/p 1.wav %%AT 12.500 %%FP hi")
    }

    func testTextThatContainsTheMarkerIsNotForced() {
        XCTAssertEqual(command("a %%FP b", ["preview-fp"]), "PREVIEW /tmp/p 1.wav")
    }
}
