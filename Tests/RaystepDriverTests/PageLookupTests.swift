import AppKit
import XCTest
@_spi(Raystep) @testable import RaystepDriver

final class PageLookupTests: XCTestCase {
  private let viewport = CGRect(x: 20, y: 100, width: 800, height: 600)

  func testRequireOneExactWholeLabelAndACompleteSearch() {
    XCTAssertEqual(PageLookup.match("More", in: ["Learn more", "More", "More options"]), 1)
    XCTAssertEqual(PageLookup.match("View plans", in: ["VIEW  PLANS"]), 0)
    XCTAssertNil(PageLookup.match("More", in: ["More", "more"]))
    XCTAssertNil(PageLookup.match("Details", in: ["Details…"]))
    XCTAssertNil(PageLookup.match(" ", in: [" "]))
    XCTAssertNil(PageLookup.match("Details", in: ["Details"] + Array(repeating: "Other", count: 31)))
  }

  func testRefuseAmbiguousVisibleAlternativesAndSensitiveRequests() {
    XCTAssertTrue(PageLookup.eligible("Terms of Use", otherLinks: ["Terms of Service"]))
    XCTAssertFalse(PageLookup.eligible("Terms of Use", otherLinks: ["TERMS  of use"]))
    XCTAssertFalse(PageLookup.eligible("Details", otherLinks: ["Details…"]))
    for name in ["  ", "x", "Password", "A\nB", String(repeating: "x", count: 101)] {
      XCTAssertFalse(PageLookup.eligible(name, otherLinks: []))
    }
  }

  func testViewportMayGrowOnlyAfterInputAndMustContainTheOriginalPage() {
    let expanded = CGRect(x: 20, y: 40, width: 800, height: 660)
    let shifted = expanded.offsetBy(dx: 0, dy: 10)
    XCTAssertFalse(PageLookup.compatible(viewport, expanded, at: .below))
    XCTAssertFalse(PageLookup.compatible(viewport, shifted, at: .visible))
    XCTAssertFalse(PageLookup.compatible(expanded, viewport, at: .visible))
    XCTAssertTrue(PageLookup.compatible(viewport, expanded, at: .visible))
    XCTAssertTrue(PageLookup.compatible(viewport, viewport, at: .above))
  }

  func testShortQueryCanOnlyExpandToOneCompleteSuppliedLabel() {
    let choices = ["History and license", "license from this page"]
    XCTAssertEqual(PageLookup.match("History", in: ["History of search", "History and License"],
      alternatives: choices), 1)
    XCTAssertNil(PageLookup.match("History", in: ["History", "History and License"], alternatives: choices))
    XCTAssertNil(PageLookup.match("History", in: ["History of search"], alternatives: choices))
    XCTAssertNil(PageLookup.match("History", in: ["license from this page"], alternatives: choices))
    XCTAssertNil(PageLookup.match("History", in: ["History and License"]))
    XCTAssertNil(PageLookup.match("Story", in: ["History and license"], alternatives: choices))
  }

  func testClippedAndOffscreenLinksCanOnlySuggestScrolling() {
    func position(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) -> PageLookup.Position? {
      PageLookup.position(CGRect(x: x, y: y, width: 64, height: height), in: viewport)
    }
    XCTAssertEqual(position(50, 100, 22), .visible)
    XCTAssertEqual(position(50, 700, 0), .below)
    XCTAssertEqual(position(50, 699, 1), .below)
    XCTAssertEqual(position(50, 100, 0), .above)
    XCTAssertEqual(position(50, 52, 14), .above)
    XCTAssertEqual(position(50, 820, 14), .below)
    XCTAssertNil(position(50, 450, 0))
    XCTAssertNil(position(50, 675, 50))
    XCTAssertNil(position(815, 750, 16))
    XCTAssertNil(position(0, 0, 0))
  }
}
