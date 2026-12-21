import CoreGraphics
import RaystepExperience
import XCTest

final class ExperienceTests: XCTestCase {
  typealias Item = ControlMap.Item
  let a = Item("AXCheckBox Details", checked: false)
  let openA = Item("AXCheckBox Details", checked: true)
  let b = Item("AXCheckBox Extra", checked: false)
  let openB = Item("AXCheckBox Extra", checked: true)
  let item = Item("AXTextField Code", editable: true)
  let other = Item("AXTextField Name", editable: true)

  func testRequiresTheReverseTransitionAndRebindsByCurrentControl() {
    var map = ControlMap()
    let closed = [other, a]
    let opened = [openA, other, item]
    XCTAssertNil(map.reveal("Code", in: closed))
    map.verifiedToggle(at: 1, from: closed, to: opened)
    XCTAssertNil(map.reveal("Code", in: closed))
    map.verifiedToggle(at: 0, from: opened, to: closed)
    XCTAssertEqual(map.reveal("Code", in: [b, a, other]), 1)
    XCTAssertEqual(map.reveal("code", in: [a, other]), 0)
    XCTAssertNil(map.reveal("Code", in: opened))
    XCTAssertNil(map.reveal("Code", in: [a, a, other]))
    XCTAssertNil(map.reveal("Code", in: [a]))
    XCTAssertNil(map.reveal("Code", in: [openA, other]))
    XCTAssertNil(map.reveal("Name", in: closed))
  }

  func testReflowRequiresAnExactPreviouslyConfirmedOutcome() {
    var map = ControlMap()
    let start = [other, a]
    let end = [other, openA, item]
    let rect = CGRect(x: 240, y: 12, width: 25, height: 25)
    func matches(_ view: [Item], by dx: CGFloat = 15) -> Bool {
      map.confirmedReflow(
        at: 1, from: start, to: view, original: rect,
        current: rect.offsetBy(dx: dx, dy: 0))
    }
    map.verifiedToggle(at: 1, from: start, to: end)
    XCTAssertFalse(matches(end))
    map.verifiedToggle(at: 1, from: end, to: start)
    XCTAssertTrue(matches([item, openA, other]))
    XCTAssertFalse(matches(end, by: 40))
    XCTAssertFalse(matches([other, openA, b]))
    XCTAssertFalse(matches([other, openA, item, b]))
    XCTAssertFalse(matches([other, openA, item, item]))
    XCTAssertFalse(matches([other, a, item]))
  }

  func testComposesPrerequisitesAndForgetsDisprovenPrediction() {
    var map = ControlMap()
    let top = [a]
    let middle = [openA, b]
    let bottom = [openA, openB, item]
    map.verifiedToggle(at: 0, from: top, to: middle)
    map.verifiedToggle(at: 1, from: middle, to: bottom)
    map.verifiedToggle(at: 1, from: bottom, to: middle)
    map.verifiedToggle(at: 0, from: middle, to: top)
    XCTAssertEqual(map.reveal("Code", in: top), 0)
    XCTAssertEqual(map.reveal("Code", in: middle), 1)
    XCTAssertNil(map.reveal("Code", in: bottom))
    map.verifiedToggle(at: 1, from: middle, to: [openA, openB, other])
    XCTAssertNil(map.reveal("Code", in: middle))
    XCTAssertNil(map.reveal("Code", in: top))
  }

  func testDoesNotStartAChainWithAnUnmetInnerPrerequisite() {
    var map = ControlMap()
    map.verifiedToggle(at: 0, from: [a], to: [openA, b])
    map.verifiedToggle(at: 0, from: [openA, b], to: [a])
    let middle = [openA, b, other]
    let bottom = [openA, openB, other, item]
    map.verifiedToggle(at: 1, from: middle, to: bottom)
    map.verifiedToggle(at: 1, from: bottom, to: middle)
    XCTAssertNil(map.reveal("Code", in: [a]))
    XCTAssertEqual(map.reveal("Code", in: [a, other]), 0)
  }

  func testAlreadyCompletedFieldsCanRemainVisibleAcrossRepeatedReveals() {
    var map = ControlMap()
    map.verifiedToggle(at: 0, from: [a], to: [openA, item])
    map.verifiedToggle(at: 0, from: [openA, item], to: [a])
    XCTAssertEqual(map.reveal("Code", in: [a, other]), 0)
    map.verifiedToggle(at: 0, from: [a, other], to: [openA, other, item])
    XCTAssertEqual(map.reveal("Code", in: [a, other]), 0)
    map.verifiedToggle(at: 0, from: [a, other], to: [openA, item])
    XCTAssertNil(map.reveal("Code", in: [a, other]))
  }

  func testRejectsAmbiguousCausesAndUntrustedOutcomes() {
    var map = ControlMap()
    for opened in [
      [openA, openB, item], [openA, b, item, item], [a, b, item],
      [openA, b, Item("AXButton Code")],
    ] {
      map.verifiedToggle(at: 0, from: [a, b], to: opened)
      map.verifiedToggle(at: 0, from: opened, to: [a, b])
      XCTAssertNil(map.reveal("Code", in: [a, b]))
    }
    for (first, second) in [(a, openA), (b, openB)] {
      map.verifiedToggle(at: 0, from: [first], to: [second, item])
      map.verifiedToggle(at: 0, from: [second, item], to: [first])
    }
    XCTAssertNil(map.reveal("Code", in: [a, b]))
  }

  func testDisclosuresRequireMeasuredExpansionAndMatchingRoles() {
    let closed = Item("AXButton Advanced", expanded: false)
    let open = Item("AXButton Advanced", expanded: true)
    let plain = Item("AXButton Advanced")
    let unrelated = Item("AXCheckBox Advanced", checked: false)
    var map = ControlMap()
    map.verifiedToggle(at: 0, from: [closed], to: [open, item])
    map.verifiedToggle(at: 0, from: [open, item], to: [closed])
    XCTAssertEqual(map.reveal("Code", in: [closed]), 0)
    XCTAssertNil(map.reveal("Code", in: [plain]))
    XCTAssertNil(map.reveal("Code", in: [unrelated]))
    map.verifiedToggle(at: 0, from: [closed], to: [unrelated, item])
    XCTAssertNil(map.reveal("Code", in: [closed]))
  }

  func testNoChainingThroughAnUnrelatedControlWithTheSameTitle() {
    let closed = Item("AXButton Extra", expanded: false)
    let open = Item("AXButton Extra", expanded: true)
    var map = ControlMap()
    map.verifiedToggle(at: 0, from: [a], to: [openA, b])
    map.verifiedToggle(at: 0, from: [openA, b], to: [a])
    map.verifiedToggle(at: 1, from: [openA, closed], to: [openA, open, item])
    map.verifiedToggle(at: 1, from: [openA, open, item], to: [openA, closed])
    XCTAssertNil(map.reveal("Code", in: [a]))
    XCTAssertNil(map.reveal("Extra", in: [a]))
  }
}
