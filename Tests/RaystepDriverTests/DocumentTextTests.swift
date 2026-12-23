import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class DocumentTextTests: XCTestCase {
  private typealias Line = DocumentText.Line
  private let image = CGRect(x: 100, y: 40, width: 1000, height: 500)
  private let page = CGRect(x: 300, y: 140, width: 720, height: 380)
  private func line(_ text: String, _ x: CGFloat, _ y: CGFloat) -> Line {
    Line(text, box: CGRect(x: x, y: y, width: 0.10, height: 0.03))
  }

  func testAComparisonNeverShiftsTheRemainingValuesIntoAMissingColumn() {
    let heading = [line("Small", 0.36, 0.80), line("Large", 0.66, 0.80)]
    let values = [line("Pages", 0.1, 0.60), line("250", 0.37, 0.60), line("2,500", 0.65, 0.60)]
    func hint(_ rows: [Line], masks: [CGRect] = []) -> String {
      DocumentText(rows, image: image, page: image, masks: masks).comparison
    }
    XCTAssertEqual(hint(heading + values), "Pages | Small = 250 | Large = 2,500")
    XCTAssertEqual(hint(heading + values + [line("Users", 0.1, 0.45), line("30", 0.65, 0.45)]),
      "Pages | Small = 250 | Large = 2,500")
    XCTAssertEqual(hint(heading + values, masks: [CGRect(x: 480, y: 235, width: 40, height: 20)]), "")
    XCTAssertEqual(hint(heading + [values[0], line("100", 0.22, 0.60), values[2]]), "")
    XCTAssertEqual(hint([heading[0], line("Small", 0.66, 0.80)] + values), "")
    XCTAssertEqual(hint(values), "")
    let repeatedCaption = [line("Monthly", 0.36, 0.70), line("Quarterly", 0.66, 0.70)]
    XCTAssertEqual(hint(heading + repeatedCaption + values), "Pages | Small = 250 | Large = 2,500")
  }

  func testPassageAfterNavigationUsesJustTheTwoAlignedLines() {
    let header = line(String(repeating: "Item ", count: 100), 0.24, 0.72)
    let first = Line("Bring the original ticket to the entrance.",
      box: CGRect(x: 0.4, y: 0.6, width: 0.45, height: 0.03))
    let second = Line("Doors open at seven.",
      box: CGRect(x: 0.405, y: 0.56, width: 0.32, height: 0.03))
    let aside = line("Related events", 0.23, 0.6)
    let margin = line("More", 0.23, 0.58)
    let rows = [second, aside, first, margin]
    let text = DocumentText([header] + rows, image: image, page: page, masks: [])
    XCTAssertEqual(text.excerpt, String(header.text.prefix(480)))
    XCTAssertEqual(text.additionalPassage, first.text + "\n" + second.text)
    XCTAssertEqual(DocumentText(rows, image: image, page: page, masks: []).additionalPassage, "")
    let mask = CGRect(x: 570, y: 258, width: 20, height: 8)
    XCTAssertEqual(DocumentText([header] + rows, image: image, page: page, masks: [mask]).additionalPassage, "")
    XCTAssertEqual(DocumentText(rows, image: image, page: .zero, masks: []).additionalPassage, "")
  }

  func testPassageDeclinesSeparatedColumnsListRowsAndClippedNumbers() {
    let header = line(String(repeating: "Item ", count: 100), 0.24, 0.72)
    let first = Line("Admission and insurance",
      box: CGRect(x: 0.30, y: 0.60, width: 0.41, height: 0.03))
    for other in [
      Line("Price", box: CGRect(x: 0.41, y: 0.56, width: 0.3, height: 0.03)),
      Line("Total", box: CGRect(x: 0.3, y: 0.49, width: 0.3, height: 0.03)),
      Line("Password", box: CGRect(x: 0.3, y: 0.56, width: 0.3, height: 0.03)),
      Line(String(repeating: "b", count: 460) + " 199.00",
        box: CGRect(x: 0.3, y: 0.56, width: 0.3, height: 0.03)),
    ] {
      let text = DocumentText([header, first, other], image: image, page: page, masks: [])
      XCTAssertEqual(text.additionalPassage, "")
    }
  }

  func testOnlyReadTheActivePageInsideTheSharedImage() {
    let lines = [
      line("Other window", 0.01, 0.50), line("Browser tabs", 0.31, 0.90),
      line("12", 0.55, 0.44), line("Item", 0.21, 0.51), line("cost", 0.43, 0.52),
      line("coffee", 0.21, 0.43), line("Access token", 0.61, 0.66),
      line("clipped", 0.9, 0.63), line("field", 0.25, 0.24),
    ]
    let mask = CGRect(x: 448, y: 408, width: 10, height: 10)
    let words = DocumentText(lines, image: image, page: page, masks: [mask])
    XCTAssertEqual(words.excerpt, "Item | cost\ncoffee | 12")
    XCTAssertEqual(DocumentText(lines, image: image, page: page, masks: [page]).excerpt, "")
    XCTAssertEqual(DocumentText(lines, image: image, page: .zero, masks: []).excerpt, "")
  }

  func testTrailingExcerptPreservesScreenOrderAndWholePrices() {
    let banner = line(String(repeating: "a", count: 446) + " 109.99", 0.3, 0.62)
    let footer = [
      line("Guide to summer walks", 0.3, 0.34),
      line("19.99", 0.7, 0.34),
      line("Page 1 of 2", 0.4, 0.20), line("Next", 0.7, 0.20),
    ]
    let text = DocumentText([banner] + footer.reversed(), image: image, page: page, masks: [])
    XCTAssertFalse(text.excerpt.contains("Next"))
    XCTAssertEqual(text.trailingExcerpt, "Guide to summer walks | 19.99\nPage 1 of 2 | Next")
    let short = DocumentText(footer, image: image, page: page, masks: [])
    XCTAssertEqual(short.trailingExcerpt, short.excerpt)
    let long = line(String(repeating: "b", count: 540) + " 199.00", 0.3, 0.10)
    let clipped = DocumentText(footer + [long], image: image, page: page, masks: [])
    XCTAssertLessThanOrEqual(clipped.trailingExcerpt.count, 480)
    XCTAssertFalse(clipped.trailingExcerpt.contains("99.00"))
  }

  func testLabelExcerptGroupsVerifiedNamesInScreenOrder() {
    let row = CGRect(x: 321, y: 222, width: 117, height: 17)
    let items = [
      ("AXLink Second", row.offsetBy(dx: 0, dy: 24)),
      ("AXButton Details", row.offsetBy(dx: 170, dy: -2)),
      ("AXLink First", row),
      ("AXLink Cropped", row.offsetBy(dx: -30, dy: 60)),
      ("AXLink Thin", CGRect(x: 325, y: 141, width: 200, height: 1)),
      ("AXTextField Draft", row.offsetBy(dx: 0, dy: 84)),
      ("AXLink Access token", row.offsetBy(dx: 0, dy: 120)),
      ("AXButton ", row.offsetBy(dx: 0, dy: 150)),
    ]
    func text(_ edge: CGRectEdge, _ masks: [CGRect] = []) -> String {
      DocumentText.labelExcerpt(items, edge: edge, image: image, page: page, masks: masks)
    }
    let ordered = "\"AXLink First\" | \"AXButton Details\"\n\"AXLink Second\""
    XCTAssertEqual(text(.minYEdge), ordered)
    XCTAssertEqual(text(.maxYEdge), ordered)
    XCTAssertEqual(text(.minYEdge, [row]), "\"AXButton Details\"\n\"AXLink Second\"")
    XCTAssertEqual(text(.maxYEdge, [page]), "")
    XCTAssertEqual(text(.minXEdge), "")
    XCTAssertEqual(DocumentText.labelExcerpt(
      items, edge: .minYEdge, image: .zero, page: page, masks: []), "")
  }

  func testDenseControlLabelsStopBetweenRowsAtEitherEdge() {
    let rows = (0..<10).map { i in
      ("AXLink \(i) " + String(repeating: "a", count: 70),
        CGRect(x: 310, y: 150 + i * 24, width: 640, height: 17))
    }
    func text(_ edge: CGRectEdge) -> [String] {
      let value = DocumentText.labelExcerpt(
        rows.reversed(), edge: edge, image: image, page: page, masks: [])
      XCTAssertLessThanOrEqual(value.count, 480)
      return value.components(separatedBy: "\n")
    }
    let expected = rows.map { String(reflecting: $0.0) }
    XCTAssertEqual(text(.minYEdge), Array(expected.prefix(5)))
    XCTAssertEqual(text(.maxYEdge), Array(expected.suffix(5)))
  }

  func testChangedExcerptOnlyShowsCurrentVisibleTextWithItsRowContext() {
    let banner = line(String(repeating: "a", count: 512), 0.31, 0.68)
    func reading(_ message: String, _ y: CGFloat = 0.36, masks: [CGRect] = []) -> DocumentText {
      let lines = [banner, line("Report", 0.28, y), line(message, 0.61, y),
        line("Different window", 0.04, 0.42), line("Access token", 0.44, 0.20)]
      return DocumentText(lines, image: image, page: page, masks: masks)
    }
    let old = reading("Pending")
    XCTAssertEqual(reading("Pending", 0.29).changes(since: old), "")
    XCTAssertEqual(reading("Still pending").changes(since: old), "Report | Still pending")
    let masked = CGRect(x: 713, y: 354, width: 28, height: 12)
    let current = reading("Ready")
    XCTAssertEqual(current.changes(since: old), "Report | Ready")
    XCTAssertEqual(reading("Ready", masks: [masked]).changes(since: old), "")
    XCTAssertEqual(reading("Ready", masks: [page]).trailingExcerpt, "")
    XCTAssertEqual(old.changes(since: current), "Report | Pending")
    XCTAssertLessThanOrEqual(current.changes(since: DocumentText([], image: image, page: page, masks: [])).count, 480)
  }

  func testRoundedCellTextStaysBoundToItsUnmaskedPageAndOneCell() {
    let image = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let cell = CGRect(x: 46, y: 381, width: 101, height: 21)
    func reading(_ value: String, _ left: Double) -> Line {
      Line(value, box: CGRect(x: left / image.width, y: 1 - 399.3 / image.height,
        width: 29.7 / image.width, height: 16.2 / image.height))
    }
    let milk = reading("Milk", 45.9)
    func confirms(_ lines: [Line], page: CGRect? = nil, masks: [CGRect] = []) -> Bool {
      DocumentText(lines, image: image, page: page ?? image, masks: masks)
        .confirms(.init("Milk", in: cell, editor: cell), image: image)
    }
    XCTAssertTrue(confirms([milk, reading("Bread", 150)]))
    XCTAssertFalse(confirms([reading("Milk", 43)]))
    XCTAssertFalse(confirms([reading("milk", 46)]))
    XCTAssertFalse(confirms([milk, reading("Tea", 93)]))
    XCTAssertFalse(confirms([reading("Milk", 150)]))
    XCTAssertFalse(confirms([milk], page: cell))
    XCTAssertFalse(confirms([milk], masks: [CGRect(x: 45, y: 382, width: 1, height: 14)]))
  }

  func testCropKeepsTheOriginalOriginAndRejectsAdjacentContent() {
    // The image occupies a second display with a different origin.
    let image = CGRect(x: -800, y: 300, width: 800, height: 500)
    let crop = CGRect(x: 200, y: 400, width: 400, height: 100)
    let size = CGSize(width: 1600, height: 1000)
    let cell = CGRect(x: -700, y: 500, width: 100, height: 22)
    let wide = CGRect(x: -697, y: 503, width: 194, height: 16)
    let entry = DocumentText.Cell("Long description", in: cell, editor: wide)
    let local = Line(entry.text, box: CGRect(x: 0.02, y: 0.64, width: 0.65, height: 0.26))
    let placed = local.uncropped(from: crop, image: size)
    func confirms(_ line: Line, using item: DocumentText.Cell, masks: [CGRect] = []) -> Bool {
      DocumentText([line], image: image, page: image, masks: masks).confirms(item, image: image)
    }
    XCTAssertTrue(confirms(placed, using: entry))
    XCTAssertFalse(confirms(placed, using: .init(entry.text, in: cell, editor: cell)))
    XCTAssertFalse(confirms(placed, using: .init(entry.text, in: cell, editor: wide.offsetBy(dx: 0, dy: 22))))
    XCTAssertFalse(confirms(placed, using: .init(entry.text, in: cell, editor: wide.offsetBy(dx: 95, dy: 0))))
    XCTAssertFalse(confirms(placed, using: entry, masks: [CGRect(x: -590, y: 500, width: 5, height: 20)]))
    for offset in [(0.2, 0.64), (0.53, 0.64), (0.02, 0.20)] {
      let wrong = Line(entry.text, box: CGRect(x: offset.0, y: offset.1, width: 0.42, height: 0.26))
      XCTAssertFalse(confirms(wrong.uncropped(from: crop, image: size), using: entry))
    }
  }

  func testLimitAfterClippingAndKeepRepeatedWordsInSeparateRows() {
    let lines = [
      line(String(repeating: "A", count: 500), 0.35, 0.9), line("Tea", 0.22, 0.52),
      line("Tea", 0.22, 0.58), line(String(repeating: "B", count: 500), 0.25, 0.23),
    ]
    let text = DocumentText(lines, image: image, page: page, masks: []).excerpt
    XCTAssertEqual(text.count, 480)
    XCTAssertTrue(text.hasPrefix("Tea\nTea\nB"))
  }

  func testContradictoryReadingsVetoOnlyAnExactVisualClick() throws {
    var click = try Command.read("click 257 375")
    click.text = "Solar wind"
    let here = line("Solar wind", 0.21, 0.61)
    let other = line("solar WIND", 0.21, 0.35)
    XCTAssertTrue(DocumentText.conflicts(with: click, in: [here, other]))
    XCTAssertTrue(DocumentText.conflicts(with: click, in: [other]))
    XCTAssertTrue(DocumentText.conflicts(with: click, in: [line("Solar wind", 0.6, 0.61)]))
    XCTAssertFalse(DocumentText.conflicts(with: click, in: [here]))
    XCTAssertFalse(DocumentText.conflicts(with: click, in: [line("Solar wind", 0.258, 0.627)]))
    XCTAssertFalse(DocumentText.conflicts(with: click, in: [here, line("Solar winds", 0.21, 0.35)]))
    XCTAssertFalse(DocumentText.conflicts(with: click, in: []))
    XCTAssertFalse(DocumentText.conflicts(with: try Command.read("click 257 375"), in: [other]))
    XCTAssertFalse(DocumentText.conflicts(with: try Command.read("press 1"), in: [other]))
  }

  @MainActor func testColdRecognitionCannotHoldTheCallOrCompleteAnotherRequest() async throws {
    let latch = DispatchSemaphore(value: 0)
    let reader = DocumentReader { data, _ in
      if data.first == 1 { _ = latch.wait(timeout: .now() + 2) }
      return [Line(String(data.first ?? 0), box: .zero)]
    }
    let before = ContinuousClock.now
    let stale = try await reader.read(Data([1]), within: .milliseconds(35))
    XCTAssertNil(stale)
    let pending = try await reader.read(Data([2]))
    XCTAssertNil(pending)
    XCTAssertLessThan(ContinuousClock.now - before, .seconds(1))
    latch.signal()
    var fresh: [Line]?
    for _ in 0..<50 where fresh == nil {
      try await Task.sleep(for: .milliseconds(10))
      fresh = try await reader.read(Data([3]))
    }
    XCTAssertEqual(fresh?.first?.text, "3")
  }

  @MainActor func testCancellationStopsWaitingForRecognition() async throws {
    let latch = DispatchSemaphore(value: 0)
    let reader = DocumentReader { _, _ in
      _ = latch.wait(timeout: .now() + 2)
      return [Line("stale", box: .zero)]
    }
    defer { latch.signal() }
    let work = Task { try await reader.read(Data([1]), within: .seconds(2)) }
    try await Task.sleep(for: .milliseconds(20))
    work.cancel()
    do {
      _ = try await work.value
      XCTFail("Returned text after cancellation.")
    } catch is CancellationError {}
  }
}
