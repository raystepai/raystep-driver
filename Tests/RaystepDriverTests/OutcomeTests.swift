import ApplicationServices
import XCTest
@_spi(Raystep) @testable import RaystepDriver

final class OutcomeTests: XCTestCase {
  func testAFormRedirectIsNotAnExplicitRetarget() {
    let requested = AXUIElementCreateApplication(getpid())
    let other = AXUIElementCreateSystemWide()
    XCTAssertTrue(Frame.focusMatches(requested, keyboard: requested, editor: nil))
    XCTAssertTrue(Frame.focusMatches(requested, keyboard: requested, editor: requested))
    XCTAssertFalse(Frame.focusMatches(requested, keyboard: requested, editor: other))
    XCTAssertFalse(Frame.focusMatches(requested, keyboard: other, editor: requested))
    XCTAssertFalse(Frame.focusMatches(requested, keyboard: nil, editor: nil))
  }

  func testTheSameIntentRequiresFreshMatchingEvidence() throws {
    func view(_ label: String, selected: Bool? = nil, expanded: Bool? = nil,
              pending: Bool = false, duplicate: Bool = false) -> Observation {
      Observation(view: UUID(), mode: "Drive", controls: (1...(duplicate ? 2 : 1)).map {
        .init(id: $0, label: label, focused: false, editable: false, checked: nil,
              selected: selected, expanded: expanded, x: 50, y: $0 * 30)
      }, jpeg: nil, needsReview: pending)
    }
    let option = view("AXRadioButton Small", selected: false)
    let action = try XCTUnwrap(option.setting(1, intent: .select))
    XCTAssertTrue(action.applies(to: option.view))
    XCTAssertFalse(action.applies(to: UUID()))
    XCTAssertNil(try view("AXStaticText Spring", selected: true).setting(1, intent: .select))
    XCTAssertThrowsError(try option.setting(1, intent: .expand))
    let more = view("AXButton Details", expanded: false)
    XCTAssertEqual(try more.setting(1, intent: .expand)?.step, try DriverAction("expand #1").step)
    XCTAssertNil(try more.setting(1, intent: .collapse))
    for bad in [view("AXButton Continue"), view("AXButton Details", expanded: false, pending: true),
                view("AXDisclosureTriangle ", expanded: true),
                view("AXButton Details", expanded: true, duplicate: true)] {
      XCTAssertThrowsError(try bad.setting(1, intent: .expand))
    }
    XCTAssertThrowsError(try more.setting(1, checked: false))
  }

  func testRequestsHaveOneDirectionAndOneTarget() throws {
    for verb in ["select", "expand", "collapse", "check", "uncheck"] {
      let action = try DriverAction(verb + " #2")
      XCTAssertEqual(action.step.label, verb.capitalized + " control #2")
      XCTAssertThrowsError(try DriverAction(verb + " #2 #3"))
    }
    XCTAssertThrowsError(try Step.parse(#"{"op":"press","element":1,"intent":"collapse","checked":true}"#))
    XCTAssertThrowsError(try Step.parse(#"{"op":"click","x":1,"y":2,"intent":"select"}"#))
    XCTAssertThrowsError(try Step.parse(#"{"op":"press","element":1,"intent":"unknown"}"#))
  }
}
