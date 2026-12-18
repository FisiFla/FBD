import CoreGraphics
import XCTest
@testable import FBDCore

/// Controller-level tests for `DisconnectController.apply(_:)`.
///
/// The display IDs used here are deliberately not real, so the underlying CGS
/// calls fail and the controller must *degrade* (skip the step, return a count)
/// rather than crash. Real topology changes need attached hardware and are out
/// of scope for a unit test.
final class DisconnectControllerTests: XCTestCase {

    /// A display ID that will not resolve to a connected display.
    private let unknownA: CGDirectDisplayID = 424242
    private let unknownB: CGDirectDisplayID = 424243

    func testApplyEmptyPlanReturnsZero() {
        let controller = DisconnectController()
        XCTAssertEqual(controller.apply([]), 0)
    }

    func testApplyReturnsZeroWhenEveryStepIsRefused() {
        let controller = DisconnectController()
        let plan = [
            ConnectionStep(displayID: unknownA, enable: true, reason: "connect unknown"),
            ConnectionStep(displayID: unknownB, enable: false, reason: "disconnect unknown"),
        ]
        XCTAssertEqual(controller.apply(plan), 0)
    }

    func testApplyDoesNotThrowOnUnknownDisplays() {
        let controller = DisconnectController()
        // Exercising both a connect and a disconnect of an unknown display must
        // not trap — the worst case is a refused step.
        let count = controller.apply([
            ConnectionStep(displayID: unknownA, enable: true, reason: "enable"),
            ConnectionStep(displayID: unknownA, enable: false, reason: "disable"),
        ])
        XCTAssertGreaterThanOrEqual(count, 0)
        XCTAssertLessThanOrEqual(count, 2)
    }

    func testApplyCountNeverExceedsStepCount() {
        let controller = DisconnectController()
        let plan = (0..<5).map {
            ConnectionStep(
                displayID: CGDirectDisplayID(500000 + $0),
                enable: $0.isMultiple(of: 2),
                reason: "step \($0)"
            )
        }
        let applied = controller.apply(plan)
        XCTAssertGreaterThanOrEqual(applied, 0)
        XCTAssertLessThanOrEqual(applied, plan.count)
    }

    func testApplyWithUnknownDisableStepIsRefused() {
        let controller = DisconnectController()
        let applied = controller.apply([
            ConnectionStep(displayID: unknownB, enable: false, reason: "disconnect unknown"),
        ])
        XCTAssertEqual(applied, 0)
    }

    func testApplyReturnsIntAndIsDiscardable() {
        let controller = DisconnectController()
        // The return value is informational; calling for effect alone must compile.
        controller.apply([ConnectionStep(displayID: unknownA, enable: true, reason: "enable")])
    }

    func testBuiltInDisabledFlagPersistsAcrossInstances() {
        let suite = "test.fbd.disconnect"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = DisconnectController(defaults: defaults)
        XCTAssertFalse(first.builtInDisabledByUs)
        first.builtInDisabledByUs = true

        XCTAssertTrue(DisconnectController(defaults: defaults).builtInDisabledByUs)
    }

    /// Regression for macOS 27 hardware behaviour: a soft-disconnected built-in
    /// panel drops out of `CGGetOnlineDisplayList`, so `topology.builtinDisplayID()`
    /// returns `nil` while it is off. The controller must still bring it back
    /// using the persisted `builtInDisabledDisplayID` once nothing wants it off.
    func testDockedBuiltInRestoresEvenWhenDisabledBuiltInLeavesOnlineList() {
        let suite = "test.fbd.disconnect.offline-builtin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let builtInID: CGDirectDisplayID = 1
        let externalID: CGDirectDisplayID = 4
        let topology = FakeDisplayTopology()
        topology.builtin = builtInID
        topology.online = [builtInID: "builtin-1", externalID: "ext-4"]
        topology.active = [builtInID, externalID]

        let enabler = RecordingDisplayEnabler()
        var dockedSetting = true
        let controller = DisconnectController(defaults: defaults, topology: topology, enabler: enabler)
        controller.allowsBuiltInDisconnect = { true }
        controller.dockedBuiltInOffEnabled = { dockedSetting }
        controller.autoDisconnectBuiltInOnExternal = { false }

        // Policy turns the built-in off and records its display ID.
        controller.evaluateBuiltInDisplay()
        XCTAssertEqual(enabler.calls.count, 1)
        XCTAssertEqual(enabler.calls.first?.enabled, false)
        XCTAssertEqual(enabler.calls.first?.displayID, builtInID)
        XCTAssertTrue(controller.builtInDisabledByUs)
        XCTAssertEqual(controller.builtInDisabledDisplayID, builtInID)

        // Simulate macOS removing the soft-disconnected built-in from the online list.
        topology.builtin = nil
        topology.online = [externalID: "ext-4"]
        topology.active = [externalID]

        // Turning the policy off must still re-enable the persisted built-in ID.
        dockedSetting = false
        controller.evaluateBuiltInDisplay()
        XCTAssertEqual(enabler.calls.count, 2)
        XCTAssertEqual(enabler.calls.last?.enabled, true)
        XCTAssertEqual(enabler.calls.last?.displayID, builtInID)
        XCTAssertFalse(controller.builtInDisabledByUs)
        XCTAssertNil(controller.builtInDisabledDisplayID)
    }
}
