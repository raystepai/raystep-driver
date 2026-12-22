import AppKit
import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class ControlHintTests: XCTestCase {
  func testAControlListCanPreferDifferentLabelsInsideThePage() {
    let page = CGRect(x: 140, y: 180, width: 900, height: 600)
    let item = CGRect(x: 160, y: 280, width: 80, height: 36)
    let boxes = [
      ("AXButton Back", item.offsetBy(dx: 0, dy: -180)),
      ("AXButton Open", item), ("AXButton Open", item.offsetBy(dx: 0, dy: 42)),
      ("AXLink More", item.offsetBy(dx: 0, dy: 84)),
      ("AXPopUpButton Filters", item.offsetBy(dx: 780, dy: -90)),
      ("AXLink Outside", item.offsetBy(dx: 0, dy: 499)),
      ("AXLink Clipped", CGRect(x: 152, y: 217, width: 24, height: 1)),
    ]
    XCTAssertEqual(Frame.pageOrder(boxes, in: page, near: nil), [1, 3, 4, 2])
    XCTAssertEqual(Frame.pageOrder(boxes, in: page, near: CGPoint(x: 1040, y: 180)).first, 4)
    XCTAssertEqual(Frame.pageOrder(boxes, in: page, near: CGPoint(x: 200, y: 341)).first, 2)
    XCTAssertEqual(Frame.pageOrder(boxes, in: page, near: CGPoint(x: 130, y: 100)), [])
    XCTAssertTrue(Frame.pageOrder(boxes, in: .zero, near: nil).isEmpty)
  }

  func testAVisualHintMustFallInsideOneVisibleBox() {
    let point = CGPoint(x: 729, y: 38)
    let outer = CGRect(x: 700, y: 22, width: 44, height: 44)
    let inner = CGRect(x: 718, y: 30, width: 16, height: 16)
    let adjacent = outer.offsetBy(dx: -44, dy: 0)
    XCTAssertEqual(Frame.singleBox(at: point, among: [adjacent, outer]), 1)
    XCTAssertNil(Frame.singleBox(at: point, among: [adjacent]))
    XCTAssertNil(Frame.singleBox(at: point, among: [outer, inner]))
    XCTAssertNil(Frame.singleBox(at: point, among: [outer, outer]))
    XCTAssertNil(Frame.singleBox(at: point, among: [CGRect(x: 712, y: 38, width: 24, height: 1)]))
    XCTAssertNil(Frame.singleBox(at: point, among: []))
  }

  func testTheWholeControlMustClearTheMaskMargin() {
    let outer = CGRect(x: 700, y: 22, width: 44, height: 44)
    var frame = Frame(jpeg: Data(), bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
      controls: [], captured: .now)
    XCTAssertTrue(frame.unmasked(outer))
    frame.masks = [CGRect(x: 744, y: 32, width: 20, height: 22)]
    XCTAssertFalse(frame.unmasked(outer))
    XCTAssertFalse(frame.unmasked(outer.offsetBy(dx: 66, dy: 0)))
  }
}
