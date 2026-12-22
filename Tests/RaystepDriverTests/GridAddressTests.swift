import XCTest
@testable import RaystepDriver

final class GridAddressTests: XCTestCase {
  func testNamedBlankCellsRequireUniqueSafeHeadings() throws {
    let target = try XCTUnwrap(GridAddress("B2"))
    for name in ["Payment", "Account", "Password", "=1+1", "VALUE"] {
      XCTAssertNil(GridHeaders(rows: ["", "Row"], columns: ["", name, "Value"]).labels(for: target))
    }
    XCTAssertNotNil(GridHeaders(rows: ["", "Row"], columns: ["", "Item"]).labels(for: target))
  }

  func testOnlyKnownDraftsRelaxTheWordBuy() {
    XCTAssertTrue(RiskWords.risky("buy milk"))
    XCTAssertFalse(RiskWords.risky("what should we buy today?", drafting: true))
    XCTAssertTrue(RiskWords.risky("buy at checkout", drafting: true))
  }

  func testPixelInputNeverClampsAnInvalidTarget() throws {
    let image = PixelGrid(width: 1280, height: 720)
    let step = try Step.parse(#"{"op":"click","x":640,"y":360}"#, pixels: image)
    XCTAssertEqual(step.x, 500)
    XCTAssertEqual(step.y, 500)
    XCTAssertThrowsError(try Step.parse(#"{"op":"click","x":1280,"y":20}"#, pixels: image))
    XCTAssertThrowsError(try Step.parse(#"{"op":"drag","x":0,"y":0,"x2":32,"y2":-1}"#, pixels: image))
  }

  func testSingleCellCoordinates() throws {
    for (label, column, row) in [
      ("A1", 0, 0), ("B2", 1, 1), ("Z10", 25, 9), ("AA30", 26, 29),
      ("AZ101", 51, 100), ("BA2", 52, 1), ("ZZ12", 701, 11), ("AAA53", 702, 52),
      ("XFD1048576", 16_383, 1_048_575), ("ZZZ9999999", 18_277, 9_999_998),
    ] {
      let address = try XCTUnwrap(GridAddress(column: column, row: row))
      XCTAssertEqual(address.description, label)
      XCTAssertEqual(GridAddress(label.lowercased()), address)
      XCTAssertEqual(GridAddress("Cell " + label), address)
    }
    XCTAssertNil(GridAddress(column: -1, row: 1))
    XCTAssertNil(GridAddress(column: 1, row: .max))
  }

  func testAmbiguousReferencesAreNotCells() {
    for label in [
      "", "A0", "A01", "A1:B2", "A1 or B2", "A1\nB2", "Sheet1!A1", "C 2", "2", "A",
      "AAAA2", "$A$1", "A10000000", "=A1", "А1", "K2", "Open A1", "R2C1",
    ] {
      XCTAssertNil(GridAddress(label), label)
    }
  }
}

extension GridAddressTests {
  func testCommitNeedsTheExactNewValueAndSameMetadata() throws {
    let table = "Table 1, 5 rows, 4 columns"
    let suffix = "Table 1, row 2, column 3"
    func item(_ title: String) throws -> GridValue {
      try XCTUnwrap(GridValue(value: nil, title: title, table: table))
    }
    let empty = try item(suffix)
    XCTAssertEqual(empty.content, "".hashValue)
    let prior = try item("8, " + suffix)
    XCTAssertTrue(prior.confirms("8", since: empty))
    XCTAssertFalse(prior.confirms("8.0", since: empty))
    let next = try item("9, " + suffix)
    XCTAssertTrue(next.confirms("9", since: prior))
    XCTAssertFalse(try item("19, " + suffix).confirms("9", since: prior))
    XCTAssertFalse(try item("9, Table 1, row 3, column 3").confirms("9", since: prior))
    XCTAssertTrue(try item("Red, green, " + suffix).confirms("Red, green", since: prior))
    XCTAssertFalse(try item("Red, green, " + suffix).confirms("Red", since: prior))
    for title in ["", "Table 1", "Header", "9, A, B", "Table 1, " + suffix] {
      XCTAssertNil(GridValue(value: nil, title: title, table: table))
    }
    let direct = try XCTUnwrap(GridValue(value: "9", title: "unrelated", table: ""))
    XCTAssertFalse(direct.confirms("9", since: prior))
    XCTAssertTrue(direct.confirms("9", since: try XCTUnwrap(GridValue(value: "", title: "", table: ""))))
  }

  func testCompactGridTitlesRequireMatchingHeaderEvidence() throws {
    let corner = "Item, Column header cell, Row header cell"
    func read(_ title: String?, row: Bool = true, column: Bool = false) -> (value: GridValue, text: String)? {
      GridValue.compact(title: title, corner: corner, rowHeader: row, columnHeader: column)
    }
    let empty = try XCTUnwrap(read("Row header cell"))
    let new = try XCTUnwrap(read("Milk, Row header cell"))
    XCTAssertTrue(empty.value.isEmpty)
    XCTAssertTrue(new.value.confirms("Milk", since: empty.value))
    XCTAssertEqual(read("Milk, bread, Row header cell")?.text, "Milk, bread")
    XCTAssertEqual(read(corner, column: true)?.text, "Item")
    XCTAssertEqual(read("Cost, Column header cell", row: false, column: true)?.text, "Cost")
    XCTAssertEqual(read("9", row: false)?.text, "9")
    XCTAssertNil(read(nil, row: false))
    XCTAssertNil(read(""))
    XCTAssertNil(read("Milk, Column header cell"))
    XCTAssertNil(GridValue.compact(title: "", corner: "Item", rowHeader: false, columnHeader: false))
    XCTAssertFalse(try XCTUnwrap(read("Milk", row: false)).value.confirms("Milk", since: empty.value))
  }

  func testComputeOnlyCompletePlainRanges() throws {
    let items = ["12", "9", "6", "5", "4", "3"]
    let costs = try XCTUnwrap(GridNumbers(column: 1, from: 1, values: items))
    XCTAssertEqual(costs.sum, "39")
    XCTAssertEqual(costs.text, "Verified B2:B7 in order [12, 9, 6, 5, 4, 3]. Sum = 39.")
    XCTAssertEqual(GridNumbers(column: 0, from: 0, values: ["1.10", "0.20", "-0.3"])?.sum, "1")
    for invalid in ["", "3,2", "$4", "2x", "3%", "=1+1", "2/3", "1e3", "1234567890123", "NaN"] {
      XCTAssertNil(GridNumbers(column: 0, from: 0, values: items + [invalid]))
    }
    XCTAssertNil(GridNumbers(column: 0, from: 0, values: []))
    XCTAssertNil(GridNumbers(column: 0, from: 0, values: Array(repeating: "1", count: 65)))
    XCTAssertNil(GridNumbers(column: 0, from: 9_999_998, values: items))
  }
}
