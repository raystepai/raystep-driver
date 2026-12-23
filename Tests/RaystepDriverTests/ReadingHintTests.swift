import AppKit
import CoreText
import XCTest

@_spi(Raystep) @testable import RaystepDriver

final class ReadingHintTests: XCTestCase {
  func testSmallPrintRemainsBoundToTheDocumentAndItsMasks() throws {
    let bitmap = try XCTUnwrap(CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 960, height: 540))
    for (text, x, y) in [("Toolbar", 50, 500), ("April total", 80, 300), ("August total", 380, 300)] {
      bitmap.setFillColor(gray: 0, alpha: 1)
      bitmap.textMatrix = .identity
      bitmap.textPosition = CGPoint(x: x, y: y)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text,
        attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])), bitmap)
    }
    let image = try XCTUnwrap(bitmap.makeImage())
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    let lines = try DocumentReadback.quickLines(data)
    XCTAssertGreaterThanOrEqual(lines.count, 3)
    let text = DocumentText(lines, image: CGRect(x: 40, y: 10, width: 960, height: 540),
      page: CGRect(x: 40, y: 110, width: 960, height: 440),
      masks: [CGRect(x: 400, y: 205, width: 130, height: 90)])
    XCTAssertEqual(text.excerpt, "April total")
  }
}
