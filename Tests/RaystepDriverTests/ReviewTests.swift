import XCTest
@testable import RaystepDriver

final class ReviewTests: XCTestCase {
  func testSensitiveSettingsStillRequireReview() {
    let step = Step(op: .press, element: 1)
    for name in ["Automatic payments", "Screen sharing", "Two-factor authentication", "Auto-renewal"] {
      XCTAssertTrue(step.harmful(control: "AXCheckBox " + name), name)
    }
    XCTAssertFalse(step.harmful(control: "AXCheckBox Show previews"))
  }

  func testActionLabelsFromAccessibilityOrRecognitionGetTheSameReview() {
    for title in ["Place my order", "Make a payment", "Check out"] {
      XCTAssertTrue(Step(op: .press, element: 1).harmful(control: "AXButton " + title))
      XCTAssertTrue(Step(op: .click, x: 100, y: 300, text: title).harmful(control: "AXButton Continue"))
    }
    XCTAssertTrue(Step(op: .press, element: 2).harmful(control: "AXButton Block"))
    let draft = Step(op: .type, text: "Items to buy")
    XCTAssertFalse(draft.harmful(control: "AXTextArea Notes"))
    XCTAssertTrue(draft.harmful(control: "AXTextArea Payment"))
    XCTAssertTrue(draft.harmful())
  }
}
