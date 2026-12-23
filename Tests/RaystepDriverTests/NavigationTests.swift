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

  func testRepeatedContentIdentifiersKeepTheExactSelectedLink() {
    for route in [
      "/watch?v=aB_2-7", "/reader?id=8392", "/library?item=note-2&page=4",
      "/watch?v=abc123&pp=c2FtcGxlZA%3D%3D", "/reader?id=42&ref=YQ=="
    ] {
      let copies = [link(route), link(route)]
      XCTAssertEqual(SectionLink.primary(copies, on: page), 0, route)
      XCTAssertEqual(SectionLink.primary(copies, on: page, preferred: 1, checkingSelection: true), 1, route)
      XCTAssertNil(SectionLink.primary(copies, on: copies[0].destination), route)
    }
    let item = link("/watch?v=aB_2-7")
    for other in ["/watch?v=ab_2-7", "/watch?v=aB_2-7&page=3", "/watch", "/other?v=aB_2-7"] {
      XCTAssertNil(SectionLink.primary([item, link(other)], on: page, checkingSelection: true), other)
    }
  }

  func testDifferentContentLinksNeedAChoiceAndNeverResolveByName() {
    let links = [link("/watch?v=abc"), link("/watch?v=ABC")]
    XCTAssertTrue(SectionLink.contentChoices(links, on: page))
    XCTAssertNil(SectionLink.primary(links, on: page, checkingSelection: true))
    XCTAssertFalse(SectionLink.contentChoices([links[0], link("/pay?id=4")], on: page))
    XCTAssertFalse(SectionLink.contentChoices([links[0], link("/about", menu: true)], on: page))
    XCTAssertFalse(SectionLink.contentChoices([links[0], link("/team/overview")], on: page))
  }

  func testAQueryCannotTurnAnActionOrAnUntrustedURLIntoAContentLink() {
    for route in [
      "/checkout?id=9", "/%64elete?id=7", "/sign-out?v=1", "/activate?key=test", "/order?id=9&action=pay",
      "/change?id=delete", "/reader?id=2&id=3", "/watch?v=", "/reader?id=4#confirm",
      "/watch?v=abc%26action%3Ddelete", "/activate?ref=test", "/request?id=2&token=abc",
      "/subscribe?item=report", "/account/authorize?id=test", "/pay?id=9", "/view?next=https://example.org",
      "http://example.com/watch?v=8", "https://example.org/watch?v=8",
      "https://example.com:444/watch?v=8", "https://user@example.com/watch?v=8"
    ] {
      let copies = [link(route), link(route)]
      XCTAssertFalse(SectionLink.contentChoices(copies, on: page), route)
      XCTAssertNil(SectionLink.primary(copies, on: page), route)
      XCTAssertNil(SectionLink.primary(copies, on: page, preferred: 1, checkingSelection: true), route)
    }
  }

  func testAnExplicitReturnMustMatchExactlyOneSafeNavigationDestination() throws {
    let home = link("/team", menu: true)
    let folder = link("/team/files", menu: true)
    let start = try XCTUnwrap(PageAddress(home.destination))
    XCTAssertNil(SectionLink.primary([home, folder], on: page))
    XCTAssertEqual(SectionLink.primary([home, folder], on: page, returningTo: start), 0)
    XCTAssertEqual(SectionLink.primary([folder, home], on: page, returningTo: start), 1)
    XCTAssertNil(SectionLink.primary([folder, home, home], on: page, returningTo: start))
    XCTAssertNil(SectionLink.primary([folder, link("/team", menu: false)], on: page, returningTo: start))
    for other in ["/team/", "/Team", "/different", "/team?ref=old", "/team#news"] {
      let wrong = PageAddress(link(other).destination)
      XCTAssertNil(SectionLink.primary([folder, home], on: page, returningTo: wrong))
    }
    for route in [
      "/team/overview", "/sign-out", "/buy", "/%72eset", "/%2562uy", "/team/orders?confirm",
      "/team#more", "http://example.com/team", "https://other.example.com/team",
      "https://example.com:8443/team", "https://user@example.com/team"
    ] {
      let other = link(route, menu: true)
      XCTAssertNil(SectionLink.primary([home, other], on: page, returningTo: start), route)
      XCTAssertNil(SectionLink.primary([home, other], on: page, returningTo: PageAddress(other.destination)), route)
    }
  }

  func testArticleCopiesOfBothNavigationChoicesCannotCrowdOutTheReturn() throws {
    let a = link("/reference/widgets", menu: true)
    let b = link("/reference/browser/widgets", menu: true)
    let article = [link("/reference/widgets"), link("/reference/browser/widgets")]
    let start = try XCTUnwrap(PageAddress(b.destination))
    for links in [[a, b] + article, article + [b, a]] {
      XCTAssertNil(SectionLink.primary(links, on: page))
      let back = try XCTUnwrap(SectionLink.primary(links, on: page, returningTo: start))
      XCTAssertEqual(links[back].destination, b.destination)
      XCTAssertTrue(links[back].navigation)
      for index in links.indices {
        let checked = SectionLink.primary(links, on: page, preferred: index,
          returningTo: start, checkingSelection: true)
        XCTAssertEqual(checked, links[index].destination == b.destination ? index : nil)
      }
    }
    let other = link("/other")
    XCTAssertNil(SectionLink.primary([a, b, other], on: page, returningTo: start))
    XCTAssertNil(SectionLink.primary([a, b, b] + article, on: page, returningTo: start))
    XCTAssertNil(SectionLink.primary([a, b, link("/reference/widgets#other")], on: page, returningTo: start))
  }

  func testCheckingAnAlreadyChosenAlternativeKeepsTheCurrentPageOutOfContention() {
    let here = link("/team/overview", menu: true)
    let elsewhere = link("/other/overview", menu: true)
    for pair in [[here, elsewhere], [elsewhere, here]] {
      let next = pair[0].destination == page ? 1 : 0
      XCTAssertNil(SectionLink.primary(pair, on: page, preferred: next))
      XCTAssertEqual(SectionLink.primary(pair, on: page, preferred: next, checkingSelection: true), next)
      XCTAssertNil(SectionLink.primary(pair, on: page, preferred: 1 - next, checkingSelection: true))
    }
    for other in [
      "/team/overview#here", "/team/overview?sort=asc", "/other/overview",
      "/second/overview", "https://elsewhere.org/team/overview"
    ] {
      let pair = [elsewhere, link(other, menu: true)]
      XCTAssertNil(SectionLink.primary(pair, on: page, checkingSelection: true), other)
    }
    for other in [
      "/pay", "/logout", "/account/reset", "/download", "/%64elete", "/profile?change",
      "/other#anchor", "http://example.com/team", "https://other.example.com/team"
    ] {
      XCTAssertNil(SectionLink.primary([link(other, menu: true), here], on: page, checkingSelection: true), other)
    }
    XCTAssertNil(SectionLink.primary([elsewhere, here, here], on: page, checkingSelection: true))
    XCTAssertNil(SectionLink.primary([elsewhere, link("/team/overview")], on: page, checkingSelection: true))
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

  func testVisibleContainersCanReachTheirControlsWithoutASectionLandmark() {
    let root = WalkRegion.ordinary
    for role: String? in [nil, "AXDocumentArticle", "AXContentList", "AXLandmarkMain"] {
      let card = root.entering(role, available: true, visible: true)
      XCTAssertTrue(card.canAppend(count: 500, extra: 0, children: 3))
      XCTAssertEqual(card.entering(nil, available: true, visible: false), .ordinary)
      XCTAssertEqual(root.entering(role, available: false, visible: true), .ordinary)
      XCTAssertEqual(root.entering(role, available: true, visible: false), .ordinary)
    }
    XCTAssertEqual(WalkRegion.navigation.entering(nil, available: true, visible: true), .navigation)
  }

  func testBoundsChecksStartOnlyWhenTheChildrenWouldExceedTheOrdinaryLimit() {
    XCTAssertFalse(WalkRegion.needsBounds(count: 100, extra: 0, children: 400))
    XCTAssertTrue(WalkRegion.needsBounds(count: 100, extra: 0, children: 401))
    XCTAssertFalse(WalkRegion.needsBounds(count: 596, extra: 96, children: 2))
    XCTAssertFalse(WalkRegion.needsBounds(count: 564, extra: 0, children: 0))
    XCTAssertTrue(WalkRegion.needsBounds(count: 595, extra: 95, children: 1))
    for region in [WalkRegion.ordinary, .navigation] {
      XCTAssertEqual(region.entering(nil, available: false, visible: unexpectedBoundsRead()), .ordinary)
      XCTAssertEqual(region.entering("AXLandmarkBanner", available: true, visible: unexpectedBoundsRead()),
        .navigation)
    }
    func unexpectedBoundsRead() -> Bool {
      XCTFail("An unavailable or navigation branch does not need a bounds check.")
      return true
    }
  }

  func testLargeGroupsLeaveSomeCapacityForLaterSingleChildContainers() {
    let visible = WalkRegion.visible
    XCTAssertTrue(visible.canAppend(count: 595, extra: 95, children: 30))
    XCTAssertFalse(visible.canAppend(count: 596, extra: 96, children: 30))
    XCTAssertTrue(WalkRegion.needsBounds(count: 596, extra: 96, children: 1))
    XCTAssertTrue(visible.canAppend(count: 596, extra: 96, children: 1))
    XCTAssertFalse(WalkRegion.ordinary.canAppend(count: 596, extra: 96, children: 1))
    XCTAssertFalse(WalkRegion.needsBounds(count: 628, extra: 128, children: 1))
    XCTAssertFalse(visible.canAppend(count: 628, extra: 128, children: 1))
  }

  func testOnlyVisibleSectionBranchesGetExtraRoom() {
    let viewport = CGRect(x: 100, y: 200, width: 800, height: 650)
    let visible = CGRect(x: 120, y: 350, width: 470, height: 3000)
    let clipped = CGRect(x: 120, y: 120, width: 470, height: 81)
    let root = WalkRegion.ordinary
    let role = "AXLandmarkRegion"
    let region = root.entering(role, available: true, visible: visible.intersection(viewport).hasTargetArea)
    XCTAssertEqual(region, .visible)
    XCTAssertEqual(region.entering(nil, available: true, visible: true), .visible)
    XCTAssertEqual(region.entering(role, available: true, visible: clipped.intersection(viewport).hasTargetArea),
      .ordinary)
    XCTAssertEqual(region.entering(nil, available: true, visible: false), .ordinary)
    XCTAssertEqual(root.entering(role, available: false, visible: true), .ordinary)
    XCTAssertEqual(root.entering("AXLandmarkMain", available: true, visible: false), .ordinary)
    XCTAssertEqual(region.entering("AXLandmarkNavigation", available: true, visible: true), .navigation)
  }

  func testSectionAndNavigationDoNotSpendEachOthersSlots() {
    XCTAssertTrue(WalkRegion.visible.canAppend(count: 500, extra: 0, children: 2))
    XCTAssertFalse(WalkRegion.ordinary.canAppend(count: 500, extra: 0, children: 2))
    XCTAssertTrue(WalkRegion.navigation.canAppend(count: 596, extra: 96, children: 2))
    XCTAssertFalse(WalkRegion.visible.canAppend(count: 596, extra: 96, children: 2))
    XCTAssertTrue(WalkRegion.visible.canAppend(count: 564, extra: 0, children: 2))
    XCTAssertFalse(WalkRegion.navigation.canAppend(count: 564, extra: 0, children: 2))
    XCTAssertFalse(WalkRegion.visible.canAppend(count: 660, extra: 96, children: 2))
  }

  func testAClippedLinkIsNotAnInputTarget() {
    for box in [CGRect.null, .zero, CGRect(x: 10, y: 30, width: 48, height: 1),
      CGRect(x: 48, y: 91, width: 1, height: 32)]
    {
      XCTAssertFalse(box.hasTargetArea)
    }
    XCTAssertTrue(CGRect(x: 30, y: 22, width: 45, height: 17).hasTargetArea)
  }

  func testLinksInsideTheDisplayCanStillBeOutsideTheirDocument() {
    let display = CGRect(x: 0, y: 0, width: 1600, height: 1100)
    let window = CGRect(x: 180, y: 45, width: 1190, height: 900)
    let pane = CGRect(x: 181, y: 127, width: 1180, height: 815)
    let page = CGRect(x: 181, y: -2700, width: 1180, height: 8000)
    let visible = display.intersection(window).intersection(pane).intersection(page)
    let below = CGRect(x: 310, y: 971, width: 371, height: 21)
    XCTAssertTrue(display.contains(below))
    XCTAssertTrue(page.contains(below))
    XCTAssertFalse(below.targetableLink(in: visible))
    XCTAssertTrue(below.targetableLink(in: nil))
    XCTAssertFalse(below.targetableLink(in: .null))
    XCTAssertFalse(CGRect(x: 260, y: 118, width: 90, height: 22).targetableLink(in: visible))
    XCTAssertFalse(CGRect(x: 260, y: 127, width: 90, height: 1).targetableLink(in: visible))
    let item = CGRect(x: 260, y: 127, width: 90, height: 22)
    XCTAssertTrue(item.targetableLink(in: visible))
    XCTAssertFalse(item.targetableLink(in: visible.intersection(
      CGRect(x: 480, y: 160, width: 200, height: 400))))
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
