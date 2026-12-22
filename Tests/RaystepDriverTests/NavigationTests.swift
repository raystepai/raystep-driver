import Foundation
import XCTest
@testable import RaystepDriver

final class NavigationTests: XCTestCase {
  private let page = URL(string: "https://example.com/team/overview")!
  private func link(_ path: String, menu: Bool = false) -> SectionLink {
    SectionLink(destination: URL(string: path, relativeTo: page)!.absoluteURL, navigation: menu)
  }

  func testOnlyThePlainNavigationLinkRepresentsTheSection() {
    let sidebar = link("/team/reports", menu: true)
    let card = link("/team/reports?period=month")
    let footer = link("/team/reports")
    XCTAssertEqual(SectionLink.primary([card, sidebar], on: page), 1)
    XCTAssertEqual(SectionLink.primary([sidebar, card, footer], on: page), 0)
    XCTAssertEqual(SectionLink.primary([footer, sidebar], on: page), 1)
    XCTAssertNil(SectionLink.primary([card, footer], on: page))
    XCTAssertNil(SectionLink.primary([sidebar, sidebar], on: page))
    XCTAssertNil(SectionLink.primary([sidebar, link("/team/reports?period=week", menu: true)], on: page))
    XCTAssertNil(SectionLink.primary([card, link("/team/reports?period=year", menu: true)], on: page))
  }

  func testTwoLinksToTheSameArticleKeepTheChosenCopy() {
    let cover = link("/books/902")
    let title = link("/books/902")
    XCTAssertEqual(SectionLink.primary([cover, title], on: page, preferred: 0), 0)
    XCTAssertEqual(SectionLink.primary([cover, title], on: page, preferred: 1), 1)
    for other in ["/books/902?v=1", "/books/901", "/books/902#intro", "https://other.example.org/books/902"] {
      XCTAssertNil(SectionLink.primary([cover, link(other)], on: page))
    }
    for route in ["/team/overview", "/orders/confirm", "/subscribe", "/logout", "/activate?key=test"] {
      XCTAssertNil(SectionLink.primary([link(route), link(route)], on: page))
    }
  }

  func testDeepNavigationCanUseRemainingBudgetWithoutDisplacingAForm() {
    for role in ["AXLandmarkNavigation", "AXLandmarkComplementary", "AXLandmarkBanner"] {
      let region = WalkRegion.ordinary.entering(role, available: true)
      XCTAssertEqual(region, .navigation)
      XCTAssertEqual(region.entering(nil, available: true).entering("AXContentList", available: true), .navigation)
      XCTAssertGreaterThan(region.limit, WalkRegion.ordinary.limit)
      XCTAssertLessThanOrEqual(region.limit - WalkRegion.ordinary.limit, 64)
      XCTAssertEqual(WalkRegion.ordinary.entering(role, available: false), .ordinary)
    }
    XCTAssertEqual(WalkRegion.ordinary.limit, 500)
    XCTAssertEqual(WalkRegion.ordinary.entering("AXContentList", available: true), .ordinary)
  }

  func testOtherRoutesOriginsFragmentsAndActionsStayDistinct() {
    let main = link("/team/reports", menu: true)
    for other in [
      "/team/Reports", "/other/reports", "/team/reports/", "/team/reports#details",
      "/team%2Freports", "https://user@example.com/team/reports",
      "https://example.com:444/team/reports", "https://other.example.com/team/reports",
      "http://example.com/team/reports", "file:///team/reports"
    ] {
      XCTAssertNil(SectionLink.primary([main, link(other)], on: page), other)
    }
    for route in [
      "/team/reports?step=1", "/team/reports#now", "/team/subscribe", "/delete/1",
      "/%70ay", "/team/check-out", "/team/sign-out", "http://example.com/help",
      "https://example.net/other", "https://user@example.com/other"
    ] {
      XCTAssertNil(SectionLink.primary([link(route, menu: true), link(route)], on: page), route)
    }
  }
}
