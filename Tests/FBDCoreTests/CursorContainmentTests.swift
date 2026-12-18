import CoreGraphics
import XCTest
@testable import FBDCore

/// Pure geometry edge-case tests for `CursorContainment`.
final class CursorContainmentEdgeCaseTests: XCTestCase {
    func testPointerOutsideForbiddenReturnsNil() {
        let forbidden = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let fallback = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertNil(CursorContainment.repelledPosition(
            cursor: CGPoint(x: 500, y: 500), forbidden: forbidden, fallback: fallback
        ))
    }

    /// When the forbidden display is taller than the fallback display, the
    /// repelled Y coordinate must be clamped inside the fallback rect rather
    /// than landing in dead space below it.
    func testRepelledPositionClampsOrthogonalAxisInsideFallback() {
        let fallback = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let forbidden = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let target = CursorContainment.repelledPosition(
            cursor: CGPoint(x: 2000, y: 1350), forbidden: forbidden, fallback: fallback
        )
        XCTAssertNotNil(target)
        XCTAssertTrue(fallback.contains(target!))
        XCTAssertEqual(target, CGPoint(x: 1919, y: 1079))
    }

    /// In a 3-display arrangement where `forbidden` sits in the middle between
    /// two fallback displays, evaluating each fallback rect individually lands
    /// on the nearest real fallback display instead of inside `forbidden`.
    func testMultiDisplayOverloadNeverLandsInsideForbidden() {
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let forbidden = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let right = CGRect(x: 3840, y: 0, width: 1920, height: 1080)
        let target = CursorContainment.repelledPosition(
            cursor: CGPoint(x: 2000, y: 540),
            forbidden: forbidden,
            fallbacks: [left, right]
        )
        XCTAssertNotNil(target)
        XCTAssertFalse(forbidden.contains(target!))
        XCTAssertTrue(left.contains(target!))
    }
}
