import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a click or an Accessibility press did where it landed, judged from the view before it
/// and the view once that spot settled. When nothing changed there, the planner hears so with a
/// close-up of the spot; otherwise it hears which controls came or went.
public struct Landing {
  /// Positions in pixels of a screenshot a model saw, instead of Raystep’s 0–999 grid.
  public typealias Size = (width: Int, height: Int)

  /// Where the input aimed, as the planner asked for it.
  public enum Aim: Equatable {
    /// A plain click at a point on the view’s 0–999 grid.
    case click(x: Int, y: Int)
    /// An Accessibility press of a numbered control.
    case press(element: Int)

    /// The input in words, such as “the click at 412, 300”.
    func phrase(_ size: Size?) -> String {
      switch self {
      case .click(let x, let y):
        let (px, py) = Landing.place(x, y, size)
        return "the click at \(px), \(py)"
      case .press(let element): return "pressing control #\(element)"
      }
    }

    /// Whether `step` is the same click at the same point.
    public func repeated(by step: Step) -> Bool {
      guard case .click(let x, let y) = self else { return false }
      return step.op == .click && step.x == x && step.y == y && step.button == nil
        && (step.count ?? 1) == 1
    }
  }

  /// What the pixels and controls say about one input.
  public enum Verdict: Equatable {
    /// The pixels around the target changed.
    case changed
    /// The pixels there held still, but the input showed elsewhere.
    case elsewhere
    /// Nothing changed around the target, and nothing else shows the input did anything.
    case nothing

    /// `near`: pixels around the target changed. `controls`: a control or the window changed.
    /// `pixels`: pixels changed anywhere. `reached`: the input surely reached a control, as a
    /// press does, or a click inside one, so a change anywhere can be its doing, such as
    /// Calculator’s display after a digit. A click that landed on no control is judged by its spot
    /// alone, since a page can change elsewhere on any click.
    public static func judge(near: Bool, controls: Bool, pixels: Bool, reached: Bool) -> Verdict {
      if near { return .changed }
      return controls || (reached && pixels) ? .elsewhere : .nothing
    }
  }

  public let aim: Aim
  /// The input changed nothing where it landed and no control changed.
  public let missed: Bool
  /// Pixels changed elsewhere in the view meanwhile, so the miss is less certain.
  public var elsewhere = false
  /// Controls that came or went, in words, when it did something.
  public var effect: String?
  /// The spot where it landed, enlarged, with a crosshair on it.
  public var closeUp: CloseUp?

  public init(
    aim: Aim, missed: Bool, elsewhere: Bool = false, effect: String? = nil,
    closeUp: CloseUp? = nil
  ) {
    self.aim = aim
    self.missed = missed
    self.elsewhere = elsewhere
    self.effect = effect
    self.closeUp = closeUp
  }

  /// Why the input needs another look, such as “the click at 412, 300 changed nothing”.
  public func clause(_ size: Size? = nil) -> String {
    aim.phrase(size) + " changed nothing" + (elsewhere ? " where it landed" : "")
  }

  /// What the planner hears next turn, or nil when there is nothing worth saying. It never starts
  /// like a sent step or a labelled section, which the planner context already uses.
  public func remark(_ size: Size? = nil) -> String? {
    if missed {
      let text = clause(size)
      let click = if case .click = aim { true } else { false }
      // Something else moved, which could be this input’s doing out of sight of the spot.
      let again =
        elsewhere
        ? ", though the view changed elsewhere. Check the view before trying again, and "
          + (click ? "never at the same point." : "don’t press it again.")
        : ". " + (click ? "Do not click the same point again." : "Do not press it again.")
      return text.prefix(1).uppercased() + String(text.dropFirst()) + again
    }
    return effect.map { "After " + aim.phrase(size) + " · " + $0 + "." }
  }

  /// Whether the last input counts as a visible change for the repeat guard. A click that
  /// changed nothing where it landed doesn’t, even when something else on screen moved, so only
  /// a click at another point may follow it.
  public static func viewChanged(unchanged: Bool, after last: Landing?) -> Bool {
    !unchanged && last?.missed != true
  }

  /// A grid position as pixels of `size`, at the middle of its grid cell.
  static func place(_ x: Int, _ y: Int, _ size: Size?) -> (Int, Int) {
    guard let size else { return (x, y) }
    return (
      Int((Double(x) + 0.5) * Double(size.width) / 1000),
      Int((Double(y) + 0.5) * Double(size.height) / 1000)
    )
  }
}

/// A part of the view around where an input landed, enlarged, with a red crosshair on the spot.
public struct CloseUp {
  public let image: Data
  /// The part of the full view it shows, on the 0–999 grid: left, top, right, bottom.
  public let region: [Int]

  /// `view` is a JPEG of the whole view, the sharper the better. `span` is the region’s width
  /// and height on the grid. The region shifts to stay inside the view, so near an edge the
  /// crosshair sits off centre. The result is enlarged to at least `side` pixels across.
  public init(_ view: Data, x: Int, y: Int, span: (Int, Int), side: Double = 400) throws {
    let unreadable = Issue("The view couldn’t be read as an image.")
    guard let source = CGImageSourceCreateWithData(view as CFData, nil),
      let full = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw unreadable }
    let width = Double(full.width), height = Double(full.height)
    let w = min(width, max(8, Double(span.0) * width / 1000)).rounded(.down)
    let h = min(height, max(8, Double(span.1) * height / 1000)).rounded(.down)
    let px = Double(x) * width / 1000, py = Double(y) * height / 1000
    let left = min(max(0, px - w / 2), width - w).rounded(.down)
    let top = min(max(0, py - h / 2), height - h).rounded(.down)
    guard let crop = full.cropping(to: CGRect(x: left, y: top, width: w, height: h)) else {
      throw unreadable
    }
    let scale = min(4, max(1, side / min(w, h)))
    let size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    guard
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw unreadable }
    context.interpolationQuality = .high
    context.draw(crop, in: CGRect(origin: .zero, size: size))
    // Core Graphics counts up from the bottom; the view counts down from the top.
    let cx = (px - left) * scale
    let cy = size.height - (py - top) * scale
    for (color, line) in [(CGColor(gray: 1, alpha: 0.9), 6.0), (CGColor(red: 0.9, green: 0, blue: 0, alpha: 1), 3.0)] {
      context.setStrokeColor(color)
      context.setLineWidth(line)
      context.strokeLineSegments(between: [
        CGPoint(x: cx - 20, y: cy), CGPoint(x: cx + 20, y: cy),
        CGPoint(x: cx, y: cy - 20), CGPoint(x: cx, y: cy + 20),
      ])
      context.strokeEllipse(in: CGRect(x: cx - 12, y: cy - 12, width: 24, height: 24))
    }
    guard let drawn = context.makeImage() else { throw unreadable }
    image = try jpeg(drawn, quality: 0.8)
    region = [
      Int((left * 1000 / width).rounded()), Int((top * 1000 / height).rounded()),
      min(999, Int(((left + w) * 1000 / width).rounded())),
      min(999, Int(((top + h) * 1000 / height).rounded())),
    ]
  }

  /// Words that go with the image, with positions as in `Landing.remark`.
  public func caption(_ size: Landing.Size? = nil) -> String {
    let (left, top) = Landing.place(region[0], region[1], size)
    let (right, bottom) = Landing.place(region[2], region[3], size)
    return
      "The close-up image shows x \(left)–\(right), y \(top)–\(bottom) of the full view, enlarged, with a red crosshair where the input landed. If the target is near it, aim at the target’s center in full-view coordinates."
  }
}

/// Compares two screenshots of the same view in one area.
public enum Pixels {
  /// Check for the requested vertical shift in pixels. Follow contrasting
  /// edges rather than blank space, a fixed header or a single moving badge.
  public static func scrolled(_ a: Data, _ b: Data, in area: CGRect, by delta: CGFloat) -> Bool {
    guard let one = decode(a), let two = decode(b), one.width == two.width, one.height == two.height
    else { return false }
    let region = area.integral.intersection(CGRect(x: 0, y: 0, width: one.width, height: one.height))
    guard !region.isEmpty, abs(delta) >= 8, abs(delta) < region.height - 32,
      let first = one.cropping(to: region).flatMap(bytes),
      let second = two.cropping(to: region).flatMap(bytes)
    else { return false }
    let (before, after) = delta < 0 ? (first, second) : (second, first)
    let width = Int(region.width), height = Int(region.height)
    // A scale change from points to pixels can put individual edges on
    // either side of the same fractional shift. Both ends must match together.
    let distance = Int(ceil(abs(delta)))
    let near = Int(floor(abs(delta)))
    let across = max(1, width / 120), down = max(2, height / 120)
    var edges = 0, matches = 0, firstRow = height, lastRow = 0
    // About ten sample rows per strip, with enough vertical resolution
    // to distinguish motion in a third of the pane.
    var bands = Array(repeating: (edges: 0, matches: 0), count: 12)
    for y in stride(from: 1, to: height - distance - down, by: down) {
      let band = y * bands.count / height
      for x in stride(from: 0, to: width, by: across) {
        let i = (y * width + x) * 4 + 1
        let gap = down * width * 4
        let top = Int(after[i]), bottom = Int(after[i + gap])
        guard abs(top - bottom) > 48,
          abs(top - Int(before[i])) + abs(bottom - Int(before[i + gap])) > 56
        else { continue }
        edges += 1
        bands[band].edges += 1
        for shift in near...distance {
          let j = i + shift * width * 4
          guard abs(top - Int(before[j])) + abs(bottom - Int(before[j + gap])) < 36 else { continue }
          matches += 1
          bands[band].matches += 1
          firstRow = min(firstRow, y)
          lastRow = y
          break
        }
      }
    }
    guard matches >= 12, lastRow - firstRow >= height / 5 else { return false }
    if matches * 2 > edges { return true }
    // An animated banner can outnumber the rest of the page's edges. Require
    // separate parts of the pane to agree on the requested displacement.
    return bands.filter { $0.matches >= 12 && $0.matches * 2 > $0.edges }.count >= 3
  }

  /// Whether `a` and `b` differ inside `area`, in pixels from the top left. A pixel counts when
  /// a channel moved by more than JPEG noise, and a few must move. Images that can’t be compared
  /// count as different, so a doubt never reads as a miss.
  public static func differ(_ a: Data, _ b: Data, in area: CGRect) -> Bool {
    moved(a, b, in: area) { _ in true } ?? true
  }

  /// Whether `a` and `b` differ anywhere outside `area`, in pixels from the top left.
  public static func differ(_ a: Data, _ b: Data, outside area: CGRect) -> Bool {
    guard let one = decode(a) else { return true }
    let hole = area.integral
    return moved(a, b, in: CGRect(x: 0, y: 0, width: one.width, height: one.height)) {
      !hole.contains($0)
    } ?? true
  }

  /// Moving an object can change just its endpoints. A stroke also changes the space
  /// between them. Neither should get credit for an unrelated animation elsewhere.
  public static func changedAlongDrag(_ a: Data, _ b: Data, from: CGPoint, to: CGPoint) -> Bool {
    let radius: CGFloat = 16
    let dx = to.x - from.x
    let dy = to.y - from.y
    let area = CGRect(x: from.x, y: from.y, width: dx, height: dy).standardized
      .insetBy(dx: -radius, dy: -radius)
    let lengthSquared = max(dx * dx + dy * dy, 1)
    return moved(a, b, in: area) { point in
      let x = point.x - from.x
      let y = point.y - from.y
      let t = min(1, max(0, (x * dx + y * dy) / lengthSquared))
      return hypot(x - t * dx, y - t * dy) <= radius
    } ?? false
  }

  private static func moved(
    _ a: Data, _ b: Data, in area: CGRect, counting: (CGPoint) -> Bool
  ) -> Bool? {
    guard let one = decode(a), let two = decode(b), one.width == two.width,
      one.height == two.height
    else { return nil }
    let rect = area.integral.intersection(CGRect(x: 0, y: 0, width: one.width, height: one.height))
    guard !rect.isEmpty, let first = one.cropping(to: rect).flatMap(bytes),
      let second = two.cropping(to: rect).flatMap(bytes), first.count == second.count
    else { return nil }
    let width = Int(rect.width)
    var moved = 0
    for i in stride(from: 0, to: first.count, by: 4) {
      if (0..<3).contains(where: { abs(Int(first[i + $0]) - Int(second[i + $0])) > 24 }) {
        let point = CGPoint(
          x: Int(rect.minX) + (i / 4) % width, y: Int(rect.minY) + (i / 4) / width)
        guard counting(point) else { continue }
        moved += 1
        if moved >= 6 { return true }
      }
    }
    return false
  }

  /// Whether two screenshots of a view look alike: same size, and nothing moved beyond JPEG
  /// noise anywhere, such as a pressed button still fading or the edge of a blinking caret.
  public static func alike(_ a: Data, _ b: Data) -> Bool {
    guard let one = decode(a) else { return false }
    return !differ(a, b, in: CGRect(x: 0, y: 0, width: one.width, height: one.height))
  }

  public static func decode(_ data: Data) -> CGImage? {
    CGImageSourceCreateWithData(data as CFData, nil).flatMap {
      CGImageSourceCreateImageAtIndex($0, 0, nil)
    }
  }

  public static func bytes(_ image: CGImage) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = out.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height,
          bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    return drawn ? out : nil
  }
}

/// Which controls an input brought or took away.
public enum Effect {
  /// Controls that appeared or went away, compared as unordered lists so that rows trading places
  /// don’t read as progress. Nil when the same controls are there.
  public static func summary(before: [String], after: [String], limit: Int = 5) -> String? {
    func extra(_ list: [String], over other: [String]) -> [String] {
      var left = Dictionary(other.map { ($0, 1) }, uniquingKeysWith: +)
      return list.filter { item in
        guard let count = left[item], count > 0 else { return true }
        left[item] = count - 1
        return false
      }
    }
    func words(_ items: [String]) -> String {
      let shown = items.prefix(limit).map { String($0.prefix(60)) }.joined(separator: ", ")
      return items.count > limit ? shown + " and \(items.count - limit) more" : shown
    }
    let new = extra(after, over: before)
    let gone = extra(before, over: after)
    let parts =
      (new.isEmpty ? [] : ["new " + words(new)]) + (gone.isEmpty ? [] : ["gone " + words(gone)])
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// A JPEG of `image`.
public func jpeg(_ image: CGImage, quality: Double) throws -> Data {
  try encode(image, as: .jpeg, [kCGImageDestinationLossyCompressionQuality: quality])
}

/// A PNG of `image`.
public func png(_ image: CGImage) throws -> Data { try encode(image, as: .png, [:]) }

private func encode(_ image: CGImage, as type: UTType, _ options: [CFString: Any]) throws -> Data {
  let out = NSMutableData()
  guard
    let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
  else { throw Issue("The image couldn’t be encoded.") }
  CGImageDestinationAddImage(destination, image, options as CFDictionary)
  guard CGImageDestinationFinalize(destination) else {
    throw Issue("The image couldn’t be encoded.")
  }
  return out as Data
}
