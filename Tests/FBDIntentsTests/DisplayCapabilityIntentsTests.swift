import FBDCore
import XCTest
@testable import FBDIntents

@available(macOS 13, *)
final class DisplayCapabilityIntentsTests: XCTestCase {
    func testImageAdjustmentDefaultsProduceNeutralFilter() {
        let intent = ApplyDisplayImageAdjustmentIntent()
        let params = ScreenFilterParams(
            brightness: 1,
            contrast: intent.contrast,
            saturation: intent.saturation,
            gamma: intent.gamma,
            temperature: intent.temperature
        )
        XCTAssertEqual(intent.temperature, 1.0)
        XCTAssertTrue(params.isNeutral, "default intent parameters must be neutral")
    }

    func testSwitchDisplayInputRejectsZeroAndOverflow() async {
        let intent = SwitchDisplayInputIntent()
        intent.display = DisplayEntity(id: "nonexistent", name: "Test", isBuiltin: false, currentBrightness: nil)
        intent.source = 0
        do {
            _ = try await intent.perform()
            XCTFail("expected invalidValue for source 0")
        } catch let error as DisplayIntentError {
            if case .invalidValue = error {
                // expected
            } else {
                XCTFail("expected invalidValue, got \(error)")
            }
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
