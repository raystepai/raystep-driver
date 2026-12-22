import XCTest
@testable import RaystepDriver

final class LinkLandingTests: XCTestCase {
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
}
