import XCTest
@testable import RaystepDriver

final class ToggleTests: XCTestCase {
  private func view(_ controls: [(String, Bool?)]) -> Observation {
    Observation(
      view: UUID(), mode: "Drive",
      controls: controls.enumerated().map {
        .init(id: $0.offset + 1, label: $0.element.0, focused: false, editable: false,
              checked: $0.element.1, x: 50, y: $0.offset * 50)
      }, jpeg: nil, needsReview: false)
  }

  func testRequestSkipsSatisfiedSettingsAndOffersOneChangeAtATime() throws {
    let request = try XCTUnwrap(ToggleRequest("Please turn on Captions and switch the Auto Play off."))
    let done = view([("AXCheckBox Captions", true), ("AXCheckBox Auto Play", false)])
    XCTAssertNil(try done.nextToggle(for: request))
    let one = view([("AXCheckBox Captions", true), ("AXCheckBox Auto Play", true)])
    let choice = try XCTUnwrap(one.nextToggle(for: request))
    XCTAssertEqual(choice.step, Step(op: .press, element: 2, checked: false))
    XCTAssertTrue(choice.applies(to: one.view))
    XCTAssertFalse(choice.applies(to: done.view))
    let both = view([("AXCheckBox Captions", false), ("AXCheckBox Auto Play", true)])
    XCTAssertEqual(try both.nextToggle(for: request)?.step.element, 1)
  }

  func testEverySettingMustBeUniqueAndBinaryBeforeOfferingTheFirstPress() throws {
    let request = try XCTUnwrap(ToggleRequest("Turn captions on, then turn off autoplay"))
    for others: [(String, Bool?)] in [
      [], [("AXButton Autoplay", nil)], [("AXCheckBox Autoplay", nil)],
      [("AXCheckBox Autoplay", true), ("AXCheckBox Autoplay", false)],
      [("AXCheckBox Autoplay now", true)], [("AXCheckBox Autoplay", true), ("AXButton Autoplay", nil)],
    ] {
      let screen = view([("AXCheckBox Captions", false)] + others)
      XCTAssertThrowsError(try screen.nextToggle(for: request))
    }
    let request2 = try XCTUnwrap(ToggleRequest("Turn the captions off and turn on captions"))
    XCTAssertThrowsError(try view([("AXCheckBox Captions", true)]).nextToggle(for: request2))
  }

  func testDifferentRequestedResultsSurviveDecoding() throws {
    let on = try Step.parse(#"{"op":"press","element":1,"checked":true}"#)
    let off = try Step.parse(#"{"op":"press","element":1,"checked":false}"#)
    XCTAssertNotEqual(on, off)
    XCTAssertNotEqual(on, Step(op: .press, element: 1))
    XCTAssertThrowsError(try Step.parse(#"{"op":"focus","element":1,"checked":true}"#))
    XCTAssertThrowsError(try Step.parse(#"{"op":"click","x":2,"y":2,"checked":false}"#))
    XCTAssertThrowsError(try Step.parse(#"{"op":"press","element":1,"checked":"off"}"#))
  }

  func testExplicitEnableDisableResolveTheSameEndState() throws {
    let request = try XCTUnwrap(ToggleRequest("Enable Captions and disable auto play"))
    let screen = view([("AXCheckBox Captions", true), ("AXCheckBox Auto Play", false)])
    XCTAssertNil(try screen.nextToggle(for: request))
    let ambiguous = view([("AXCheckBox Captions", false), ("AXButton Enable Captions", nil)])
    XCTAssertThrowsError(try ambiguous.nextToggle(for: XCTUnwrap(ToggleRequest("Enable captions"))))
    XCTAssertNil(ToggleRequest("Do not enable captions"))
    XCTAssertNil(ToggleRequest("Disable captions if I join"))
  }

  func testSettingUsesTheObservedStateAndCannotReplayOnAnotherView() throws {
    let initial = view([("AXCheckBox Captions", false)])
    let after = view([("AXCheckBox Captions", true)])
    let action = try XCTUnwrap(initial.setting(1, checked: true))
    XCTAssertEqual(action.step, try Step.parse(#"{"op":"press","element":1,"checked":true}"#))
    XCTAssertTrue(action.applies(to: initial.view))
    XCTAssertFalse(action.applies(to: after.view))
    XCTAssertNil(try after.setting(1, checked: true))
    XCTAssertNil(try initial.setting(1, checked: false))
    XCTAssertThrowsError(try initial.setting(0, checked: false))
    for controls: [(String, Bool?)] in [
      [("AXButton Captions", nil)], [("AXCheckBox Captions", nil)], [("AXCheckBox  ", false)],
      [("AXCheckBox Captions", false), ("AXCheckBox CAPTIONS", true)],
    ] {
      XCTAssertThrowsError(try view(controls).setting(1, checked: true))
    }
    let pending = Observation(view: UUID(), mode: "Drive", controls: initial.controls,
                              jpeg: nil, needsReview: true)
    XCTAssertThrowsError(try pending.setting(1, checked: true))
  }

  func testNeverInferAStateFromAQuestionOrAnUnfinishedSequence() {
    for goal in [
      "Are captions turned on?", "Don't turn off autoplay", "Turn off captions?",
      "Turn captions on and publish", "Turn on captions and autoplay", "Toggle captions",
      "Turn on captions\nturn off autoplay", "Turn on captions if it's safe", "Turn on",
      "Turn on captions, no, turn off autoplay", "Please turn captions on or off",
    ] {
      XCTAssertNil(ToggleRequest(goal), goal)
    }
  }
}
