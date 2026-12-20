import XCTest

final class CapsLockRemapperTests: XCTestCase {
    func testNoHIDMappingsAreAnEmptyList() {
        XCTAssertEqual(HIDMappingParser.parse(Data("(null)\n".utf8))?.count, 0)
    }

    func testPerServiceHIDMappingTableIsRead() {
        let output = """
            RegistryID  Key                   Value
            100000930   UserKeyMapping   (
                    {
                    HIDKeyboardModifierMappingDst = 30064771181;
                    HIDKeyboardModifierMappingSrc = 30064771129;
                }
            )
            100000b7f   UserKeyMapping   (
                    {
                    HIDKeyboardModifierMappingDst = 30064771181;
                    HIDKeyboardModifierMappingSrc = 30064771129;
                }
            )
            100000ccf   UserKeyMapping   (null)

            """
        let mappings = HIDMappingParser.parse(Data(output.utf8))
        XCTAssertEqual(mappings?.count, 1)
        XCTAssertEqual(mappings?.first?["HIDKeyboardModifierMappingSrc"] as? String, "30064771129")
        XCTAssertEqual(mappings?.first?["HIDKeyboardModifierMappingDst"] as? String, "30064771181")
    }

    func testCapsLockProblemShowsOnlyAfterSustainedFailure() {
        func problem(failingFor seconds: TimeInterval?, enabled: Bool = true) -> TenuoProblem? {
            TenuoProblem.current(
                isTrusted: true, isEnabled: enabled, isRunning: true, capsLockFailingFor: seconds)
        }
        XCTAssertNil(problem(failingFor: nil))
        XCTAssertNil(problem(failingFor: 2))
        XCTAssertEqual(problem(failingFor: 5), .capsLockUnavailable)
        XCTAssertNil(problem(failingFor: 60, enabled: false))
    }

    func testInvalidHIDMappingOutputIsRejected() {
        XCTAssertNil(HIDMappingParser.parse(Data("not a property list".utf8)))
    }
}
