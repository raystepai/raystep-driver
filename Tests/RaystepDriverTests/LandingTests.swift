import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import RaystepDriver

/// A white JPEG with grey squares, each given from the top left.
func picture(_ width: Int, _ height: Int, _ marks: [(CGRect, CGFloat)] = []) -> Data {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  for (rect, gray) in marks {
    context.setFillColor(gray: gray, alpha: 1)
    context.fill(
      CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
  }
  return try! jpeg(context.makeImage()!, quality: 0.9)
}

final class LandingTests: XCTestCase {
  func testScrollMatchesContentAcrossThePaneDespiteAStationaryHeader() {
    let box = CGRect(x: 0, y: 32, width: 480, height: 500)
    let header = CGRect(x: 0, y: 32, width: 480, height: 92)
    func image(_ offset: CGFloat, single: Bool = false) -> Data {
      var parts: [(CGRect, CGFloat)] = [(header, 0.12)]
      for i in 0..<(single ? 1 : 7) {
        let y = 238 + CGFloat(i * 39) + offset
        let line = CGRect(x: CGFloat(60 + i * 9), y: y, width: CGFloat(132 + i * 18), height: 15)
        parts.append((line, 0.18))
      }
      return picture(480, 560, parts)
    }
    let before = image(0), after = image(-96)
    XCTAssertTrue(Pixels.scrolled(before, after, in: box, by: -96))
    // Scaling the pane to the JPEG can put its lower edge a fraction past the last pixel.
    let scaled = CGRect(x: 0, y: 32, width: 480, height: 528.0000000000001)
    XCTAssertTrue(Pixels.scrolled(before, after, in: scaled, by: -96))
    XCTAssertTrue(Pixels.scrolled(after, before, in: box, by: 96))
    XCTAssertFalse(Pixels.scrolled(before, before, in: box, by: -96))
    XCTAssertFalse(Pixels.scrolled(before, after, in: box, by: 96))
    XCTAssertFalse(Pixels.scrolled(before, after, in: header, by: -96))
    XCTAssertFalse(Pixels.scrolled(before, picture(480, 560), in: box, by: -96))
    XCTAssertFalse(Pixels.scrolled(image(0, single: true), image(-96, single: true), in: box, by: -96))
    // Content moves past a stationary, heavily patterned toolbar.
    func pinnedPage(_ offset: CGFloat) -> Data {
      var parts: [(CGRect, CGFloat)] = []
      for y in stride(from: 48, to: 216, by: 8) {
        parts.append((CGRect(x: 0, y: y, width: 480, height: 4), 0))
      }
      for y in [262, 408, 493] {
        let line = CGRect(x: 50, y: CGFloat(y) + offset, width: 160, height: 15)
        parts.append((line, 0))
      }
      return picture(480, 560, parts)
    }
    XCTAssertTrue(Pixels.scrolled(pinnedPage(0), pinnedPage(-36), in: box, by: -36))
    XCTAssertFalse(Pixels.scrolled(pinnedPage(0), pinnedPage(-36), in: box, by: -16))
  }

  func testTextBaselinesCanRoundOnePixelAcrossAResizedCapture() {
    let area = CGRect(x: 0, y: 0, width: 480, height: 360)
    func page(_ offsets: [Int]) -> Data {
      var lines: [(CGRect, CGFloat)] = []
      for (index, offset) in offsets.enumerated() {
        let y = 129 + 30 * index + offset
        lines.append((CGRect(x: 50, y: y, width: 155 + 11 * index, height: 1), 0.1))
      }
      return picture(480, 360, lines)
    }
    let start = page(Array(repeating: 0, count: 8))
    let end = page(Array(repeating: -95, count: 8))
    XCTAssertTrue(Pixels.scrolled(start, end, in: area, by: -95.7))
    XCTAssertTrue(Pixels.scrolled(end, start, in: area, by: 94.3))
    XCTAssertFalse(Pixels.scrolled(start, end, in: area, by: -72))
    XCTAssertFalse(Pixels.scrolled(start, end, in: area, by: 96))
  }

  func testScrollProofSurvivesARepaintButNotAnAnimatedBannerAlone() {
    let area = CGRect(x: 0, y: 0, width: 640, height: 640)
    func page(_ offset: Int, animated: Bool, content: Bool) -> Data {
      var parts: [(CGRect, CGFloat)] = []
      if content {
        for y in [222, 336, 449, 575] {
          parts.append((CGRect(x: 70, y: y + offset, width: 160, height: 19), 0.2))
        }
      }
      for y in stride(from: animated ? 8 : 11, to: 110, by: 9) {
        parts.append((CGRect(x: 0, y: y, width: 640, height: 4), 0))
      }
      return picture(640, 640, parts)
    }
    let before = page(0, animated: false, content: true)
    let moved = page(-96, animated: true, content: true)
    XCTAssertTrue(Pixels.scrolled(before, moved, in: area, by: -96))
    XCTAssertFalse(Pixels.scrolled(before, moved, in: area, by: -60))
    XCTAssertFalse(Pixels.scrolled(before, page(0, animated: true, content: true), in: area, by: -96))
    XCTAssertFalse(Pixels.scrolled(before, page(0, animated: true, content: false), in: area, by: -96))
  }

  func testScrollAboveAnIndependentlyPaintedPanel() {
    let area = CGRect(x: 0, y: 0, width: 600, height: 600)
    func page(_ shift: Int) -> Data {
      var marks: [(CGRect, CGFloat)] = []
      for y in [108, 152, 228] {
        marks.append((CGRect(x: 60, y: y + shift, width: 210, height: 12), 0.12))
      }
      if shift != 0 {
        for y in stride(from: 260, to: 450, by: 11) {
          marks.append((CGRect(x: 0, y: y, width: 600, height: 5), 0))
        }
      }
      return picture(600, 600, marks)
    }
    let before = page(0), after = page(-96)
    XCTAssertTrue(Pixels.scrolled(before, after, in: area, by: -96))
    XCTAssertFalse(Pixels.scrolled(before, after, in: area, by: -46))
  }

  func testDragNeedsEvidenceNearItsPath() {
    let blank = picture(400, 300)
    let a = CGPoint(x: 20, y: 40)
    let b = CGPoint(x: 320, y: 240)
    func changed(_ point: CGPoint) -> Data {
      picture(400, 300, [(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8), 0)])
    }
    XCTAssertTrue(Pixels.changedAlongDrag(blank, changed(a), from: a, to: b))
    XCTAssertTrue(Pixels.changedAlongDrag(blank, changed(b), from: b, to: a))
    XCTAssertTrue(Pixels.changedAlongDrag(blank, changed(CGPoint(x: 170, y: 140)), from: a, to: b))
    // Even a change inside the bounding box can be far from a diagonal stroke.
    XCTAssertFalse(Pixels.changedAlongDrag(blank, changed(CGPoint(x: 300, y: 80)), from: a, to: b))
    XCTAssertFalse(Pixels.changedAlongDrag(blank, blank, from: a, to: b))
    XCTAssertFalse(Pixels.changedAlongDrag(blank, Data(), from: a, to: b))
  }

  func testPixelsIgnoreNoiseAndChangesOutsideTheArea() {
    let view = picture(400, 300)
    let square = picture(400, 300, [(CGRect(x: 300, y: 200, width: 20, height: 20), 0)])
    XCTAssertFalse(Pixels.differ(view, view, in: CGRect(x: 0, y: 0, width: 400, height: 300)))
    XCTAssertFalse(Pixels.differ(view, square, in: CGRect(x: 0, y: 0, width: 100, height: 100)))
    XCTAssertTrue(Pixels.differ(view, square, in: CGRect(x: 280, y: 180, width: 60, height: 60)))
    // A shade JPEG noise could make is not a change.
    let faint = picture(400, 300, [(CGRect(x: 10, y: 10, width: 50, height: 50), 0.97)])
    XCTAssertFalse(Pixels.differ(view, faint, in: CGRect(x: 0, y: 0, width: 100, height: 100)))
    // A view that can’t be compared never reads as a miss.
    XCTAssertTrue(Pixels.differ(view, picture(300, 300), in: CGRect(x: 0, y: 0, width: 50, height: 50)))
    XCTAssertTrue(Pixels.differ(view, Data("x".utf8), in: CGRect(x: 0, y: 0, width: 50, height: 50)))
  }

  func testPixelsCanSetAsideOneArea() {
    let view = picture(400, 300)
    // A blinking insertion point inside a field, and the same with a popup elsewhere.
    let caret = picture(400, 300, [(CGRect(x: 200, y: 20, width: 2, height: 16), 0)])
    let popup = picture(
      400, 300,
      [(CGRect(x: 200, y: 20, width: 2, height: 16), 0), (CGRect(x: 100, y: 100, width: 80, height: 40), 0)])
    let field = CGRect(x: 120, y: 12, width: 200, height: 32)
    XCTAssertTrue(Pixels.differ(view, caret, in: field))
    XCTAssertFalse(Pixels.differ(view, caret, outside: field))
    XCTAssertTrue(Pixels.differ(view, popup, outside: field))
    XCTAssertTrue(Pixels.differ(view, picture(300, 300), outside: field))
  }

  func testFaintChangesLookAlikeAndRealOnesDoNot() {
    let view = picture(400, 300)
    // A pressed button fading back, everywhere below JPEG noise, looks the same.
    let fading = picture(400, 300, [(CGRect(x: 0, y: 0, width: 400, height: 300), 0.95)])
    XCTAssertTrue(Pixels.alike(view, view))
    XCTAssertTrue(Pixels.alike(view, fading))
    // A small dark dot or a new popup does not, nor a view of another size.
    XCTAssertFalse(Pixels.alike(view, picture(400, 300, [(CGRect(x: 390, y: 290, width: 4, height: 4), 0)])))
    XCTAssertFalse(Pixels.alike(view, picture(400, 300, [(CGRect(x: 100, y: 80, width: 200, height: 120), 0.8)])))
    XCTAssertFalse(Pixels.alike(view, picture(300, 300)))
    XCTAssertFalse(Pixels.alike(Data("x".utf8), view))
  }

  /// The middle of the red pixels in a close-up, from its top left.
  func crosshair(_ data: Data) throws -> (x: Double, y: Double, width: Int, height: Int) {
    let image = try XCTUnwrap(Pixels.decode(data))
    let bytes = try XCTUnwrap(Pixels.bytes(image))
    var (sx, sy, n) = (0.0, 0.0, 0.0)
    for y in 0..<image.height {
      for x in 0..<image.width {
        let i = (y * image.width + x) * 4
        if bytes[i] > 170, bytes[i + 1] < 90, bytes[i + 2] < 90 {
          sx += Double(x)
          sy += Double(y)
          n += 1
        }
      }
    }
    XCTAssertGreaterThan(n, 50, "The crosshair is drawn.")
    return (sx / max(n, 1), sy / max(n, 1), image.width, image.height)
  }

  func testCloseUpMarksWhereTheInputLandedEvenAtAnEdge() throws {
    let view = picture(1000, 800)
    let middle = try CloseUp(view, x: 500, y: 500, span: (200, 250))
    XCTAssertEqual(middle.region, [400, 375, 600, 625])
    let centre = try crosshair(middle.image)
    XCTAssertEqual([centre.width, centre.height], [400, 400], "Enlarged twice.")
    XCTAssertEqual(centre.x, 200, accuracy: 2)
    XCTAssertEqual(centre.y, 200, accuracy: 2)

    // Near the top right the region stays inside the view and the crosshair moves off centre,
    // counted from the top as the view is.
    let corner = try CloseUp(view, x: 980, y: 20, span: (200, 250))
    XCTAssertEqual(corner.region, [800, 0, 999, 250])
    let mark = try crosshair(corner.image)
    XCTAssertEqual(mark.x, 360, accuracy: 2)
    XCTAssertEqual(mark.y, 32, accuracy: 2)
    XCTAssertTrue(corner.caption().contains("x 800–999, y 0–250"))
    XCTAssertTrue(
      corner.caption((width: 2000, height: 1600)).contains("x 1601–1999, y 0–400"),
      "Pixel positions for a model that sees pixels.")
    XCTAssertThrowsError(try CloseUp(Data("x".utf8), x: 1, y: 1, span: (10, 10)))
  }

  func testOnlyAStillSpotWithNothingElseToShowForItCountsAsAMiss() {
    typealias V = Landing.Verdict
    for reached in [false, true] {
      XCTAssertEqual(V.judge(near: true, controls: false, pixels: true, reached: reached), .changed)
      XCTAssertEqual(V.judge(near: false, controls: true, pixels: true, reached: reached), .elsewhere)
      XCTAssertEqual(V.judge(near: false, controls: false, pixels: false, reached: reached), .nothing)
    }
    // Calculator’s display changes after a digit, though the digit and every control look the same.
    XCTAssertEqual(V.judge(near: false, controls: false, pixels: true, reached: true), .elsewhere)
    // A click on nothing that only closed a tip elsewhere still missed.
    XCTAssertEqual(V.judge(near: false, controls: false, pixels: true, reached: false), .nothing)
  }
}
