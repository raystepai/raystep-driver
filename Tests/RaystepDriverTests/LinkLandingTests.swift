import AppKit
import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class LinkLandingTests: XCTestCase {
  func testPageIdentitySurvivesRecreatedControlsButNotNavigationOrDialogs() throws {
    let ref = AXUIElementCreateApplication(getpid())
    let box = CGRect(x: 80, y: 140, width: 900, height: 720)
    let url = try XCTUnwrap(URL(string: "https://example.org/library#guide"))
    var first = Frame(jpeg: Data(), bounds: box, controls: [], captured: .now, document: ref, window: ref)
    XCTAssertNil(first.pageIdentity)
    first.pageAddress = PageAddress(url)
    let visited = try XCTUnwrap(first.pageIdentity)
    XCTAssertTrue(visited.matches(link: url.absoluteString.hashValue))
    XCTAssertFalse(visited.matches(link: "https://example.org/library#intro".hashValue))
    XCTAssertFalse(visited.matches(link: nil))

    var next = first
    next.document = AXUIElementCreateSystemWide()
    next.documentTitle = 42
    XCTAssertEqual(visited, next.pageIdentity)
    XCTAssertFalse(first.changedPage(in: next))
    next.pageAddress = PageAddress(URL(string: "https://example.org/library#intro"))
    XCTAssertNotEqual(visited, next.pageIdentity)
    XCTAssertTrue(first.changedPage(in: next))
    next.dialog = box
    XCTAssertNil(next.pageIdentity)
    XCTAssertFalse(first.changedPage(in: next))
    next = first
    next.followedID = 3
    XCTAssertNotEqual(visited, next.pageIdentity)
    next.window = nil
    XCTAssertNil(next.pageIdentity)
    next = first
    next.document = nil
    XCTAssertNil(next.pageIdentity)
  }

  func testAReceiptRequiresTheExactChangedAddressIncludingHashAndQuery() throws {
    let start = try XCTUnwrap(PageAddress(URL(string: "https://example.org/#/invoices")))
    let url = try XCTUnwrap(URL(string: "https://example.org/#/reports"))
    let end = try XCTUnwrap(PageAddress(url))
    let expected = url.absoluteString.hashValue
    XCTAssertTrue(end.reached(expected, from: start))
    XCTAssertFalse(end.reached(expected, from: nil))
    XCTAssertFalse(end.reached(expected, from: end))
    XCTAssertFalse(end.reached(nil, from: start))
    XCTAssertFalse(start.reached(expected, from: end))
    for value in [
      "https://example.org/#/reports?page=1", "https://example.org/#/Reports",
      "https://example.org/reports", "https://other.example.org/#/reports",
      "https://example.org:8080/#/reports"
    ] {
      let other = try XCTUnwrap(PageAddress(URL(string: value)))
      XCTAssertFalse(other.reached(expected, from: start), value)
    }
  }

  func testOnlyOrdinaryWebDocumentsAndExactOriginsCanMatch() throws {
    let page = try XCTUnwrap(PageAddress(URL(string: "https://example.org/docs")))
    XCTAssertTrue(page.sameOrigin(as: URL(string: "https://example.org/help")!))
    XCTAssertFalse(page.sameOrigin(as: URL(string: "https://example.org:8443/docs")!))
    XCTAssertFalse(page.sameOrigin(as: URL(string: "https://cdn.example.org/docs")!))
    for value in ["/docs", "file:///docs", "http://example.org/docs", "https://user@example.org/docs"] {
      let url = try XCTUnwrap(URL(string: value))
      XCTAssertNil(PageAddress(url))
      XCTAssertFalse(page.sameOrigin(as: url))
    }
  }

  func testAHistoryChangeIsEvidenceOfNavigationOnly() throws {
    let before = try XCTUnwrap(PageAddress(URL(string: "https://example.org/catalog/12")))
    let after = try XCTUnwrap(PageAddress(URL(string: "https://example.org/catalog#summer")))
    XCTAssertTrue(after.changed(from: before))
    XCTAssertFalse(before.changed(from: before))
    XCTAssertFalse(after.changed(from: nil))
    XCTAssertFalse(after.reached(nil, from: before))
    XCTAssertFalse(after.reached("https://example.org/catalog".hashValue, from: before))
  }
}
