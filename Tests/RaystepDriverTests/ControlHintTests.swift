import AppKit
import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class ControlHintTests: XCTestCase {
  func testSearchReadbackNeedsAnAttachedNonmodalList() {
    let field = CGRect(x: 110, y: 120, width: 280, height: 36)
    let list = CGRect(x: 110, y: 156, width: 320, height: 240)
    XCTAssertTrue(Frame.attachedSearchList(list, below: field, modal: false))
    let banner = CGRect(x: 0, y: 700, width: 950, height: 100)
    XCTAssertTrue(Frame.attachedSearchList(list, below: field, modal: false, otherPanels: [banner]))
    XCTAssertFalse(Frame.attachedSearchList(list, below: field, modal: false, otherPanels: [field]))
    XCTAssertFalse(Frame.attachedSearchList(list, below: field, modal: true))
    XCTAssertFalse(Frame.attachedSearchList(list, below: field, modal: nil))
    XCTAssertFalse(Frame.attachedSearchList(list.offsetBy(dx: 0, dy: -15), below: field, modal: false))
    XCTAssertFalse(Frame.attachedSearchList(list.offsetBy(dx: 300, dy: 0), below: field, modal: false))
  }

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

  func testPageHintsFollowTheRevealedEdgeWithoutMixingInBrowserChrome() {
    let page = CGRect(x: 80, y: 190, width: 900, height: 600)
    let row = CGRect(x: 444, y: 230, width: 48, height: 30)
    let items = [
      ("AXButton Window tools", row.offsetBy(dx: 0, dy: -80)),
      ("AXLink First", row),
      ("AXButton View", row.offsetBy(dx: 0, dy: 114)),
      ("AXButton View", row.offsetBy(dx: 0, dy: 417)),
      ("AXLink Continue", row.offsetBy(dx: 466, dy: 518)),
      ("AXButton Cut off", row.offsetBy(dx: 0, dy: 532)),
      ("AXLink Help", row.offsetBy(dx: -338, dy: 301)),
    ]
    func order(_ edge: CGRectEdge, at point: CGPoint? = nil) -> [Int] {
      Frame.pageOrder(items, in: page, near: point, edge: edge)
    }
    XCTAssertEqual(order(.maxYEdge), [4, 3, 6, 1, 2])
    XCTAssertEqual(order(.minYEdge), [1, 2, 6, 4, 3])
    XCTAssertEqual(order(.minXEdge).first, 6)
    XCTAssertEqual(order(.maxXEdge).first, 4)
    XCTAssertEqual(order(.maxYEdge, at: row.origin).first, 1)
    XCTAssertTrue(order(.maxYEdge, at: .zero).isEmpty)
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
