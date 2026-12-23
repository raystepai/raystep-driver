import CoreGraphics
import Foundation

/// Words read from a redacted screenshot. Never use these as control
/// references. Restrict the result to the shared document before grouping
/// by line so a browser toolbar or a different window can't fill the excerpt.
public struct DocumentText {
  public struct Line: Sendable {
    public let text: String
    /// Vision coordinates, normalized with the origin at the lower left.
    public let box: CGRect
    public init(_ text: String, box: CGRect) {
      self.text = text
      self.box = box
    }

    /// Vision uses the lower left of its input. A crop is measured
    /// from the upper left of the original image, in image pixels.
    public func uncropped(from crop: CGRect, image: CGSize) -> Line {
      Line(text, box: CGRect(
        x: (crop.minX + box.minX * crop.width) / image.width,
        y: (image.height - crop.maxY + box.minY * crop.height) / image.height,
        width: box.width * crop.width / image.width, height: box.height * crop.height / image.height))
    }

    fileprivate func bounds(in image: CGRect) -> CGRect {
      CGRect(
        x: image.minX + image.width * box.minX, y: image.minY + image.height * (1 - box.maxY),
        width: image.width * box.width, height: image.height * box.height)
    }
  }

  /// A second reading can veto a visual click, never supply its position.
  /// Missing text isn't evidence either way. Only an exact match elsewhere
  /// or several matches contradict the first reader's unique label.
  public static func conflicts(with click: Step, in lines: [Line]) -> Bool {
    guard click.op == .click, let text = click.text, !text.isEmpty,
      let x = click.x, let y = click.y else { return false }
    let point = CGPoint(x: CGFloat(x) / 1000, y: 1 - CGFloat(y) / 1000)
    var seen = false
    for line in lines where line.text.caseInsensitiveCompare(text) == .orderedSame {
      // Allow for the rounded click and small differences in glyph bounds.
      if seen || !line.box.insetBy(dx: -0.002, dy: -0.003).contains(point) { return true }
      seen = true
    }
    return false
  }

  private let rows: [[Line]]
  private let pageWidth: CGFloat

  public init(_ lines: [Line], image: CGRect, page: CGRect, masks: [CGRect]) {
    let content = image.intersection(page)
    pageWidth = content.isEmpty ? 0 : content.width / image.width
    let visible = lines.filter { line in
      let rect = line.bounds(in: image)
      return !rect.isEmpty && content.contains(rect) && !masks.contains(where: rect.intersects)
        && !line.text.isEmpty && !CaptureScope.sensitiveLabel(line.text)
    }.sorted { $0.box.midY > $1.box.midY }
    var result = [[Line]]()
    for line in visible {
      if let anchor = result.last?.first?.box,
        abs(anchor.midY - line.box.midY) <= 0.52 * min(anchor.height, line.box.height)
      {
        result[result.count - 1].append(line)
      } else {
        result.append([line])
      }
    }
    rows = result.map { $0.sorted { $0.box.minX < $1.box.minX } }
  }

  private static let limit = 480

  private static func format(_ row: [Line]) -> String {
    row.map(\.text).joined(separator: " | ")
  }

  /// A missing or hidden value must never shift a number into another
  /// column. Require an entire row of values under distinct headings.
  var comparison: String {
    var result = ""
    for (i, row) in rows.prefix(60).enumerated() where (3...9).contains(row.count) {
      let values = row.dropFirst()
      guard let label = row.first, label.text.contains(where: \.isLetter),
        values.allSatisfy({ $0.text.wholeMatch(of: #/[0-9]+(?:[,.][0-9]+)*%?/#) != nil })
      else { continue }
      // Column headings precede per-column captions and buttons.
      // Keep the search local so a distant section cannot title a row.
      let titles = rows[..<i].suffix(12).first { titles in
        titles.count == values.count && Set(titles.map(\.text)).count == titles.count
          && zip(titles, values).allSatisfy { title, value in
            title.text.contains(where: \.isLetter) && abs(title.box.midX - value.box.midX) < 0.025
          }
      }
      guard let titles else { continue }
      let pairs = zip(titles, values).map { $0.text + " = " + $1.text }
      let line = ([label.text] + pairs).joined(separator: " | ")
      guard result.count + line.count + 1 <= Self.limit else { break }
      result += (result.isEmpty ? "" : "\n") + line
    }
    return result
  }

  public var excerpt: String {
    String(rows.map(Self.format).joined(separator: "\n").prefix(Self.limit))
  }

  /// A toolbar or sidebar can fill the opening excerpt. Look for the
  /// first pair of wide, closely spaced lines sharing a left margin.
  /// Keep this separate from reading order and never rank links by it.
  @_spi(Raystep) public var additionalPassage: String {
    guard pageWidth > 0 else { return "" }
    // A small label in the margin can fall between the two baselines.
    let lines = rows.compactMap { row in row.max { $0.box.width < $1.box.width } }
      .filter { $0.box.width >= pageWidth / 6 }
    for (first, next) in zip(lines, lines.dropFirst()) {
      let a = first.box, b = next.box
      let spacing = a.midY - b.midY
      guard a.width >= pageWidth / 3, b.width >= a.width * 0.55,
        abs(a.minX - b.minX) <= a.width * 0.03,
        spacing >= min(a.height, b.height) * 0.7,
        spacing <= min(a.height, b.height) * 1.75
      else { continue }
      let passage = first.text + "\n" + next.text
      guard passage.count <= Self.limit else { return "" }
      let start = excerpt
      if start.contains(first.text) && start.contains(next.text) { return "" }
      return passage
    }
    return ""
  }

  /// Read the lower edge without turning a partial number into a different
  /// price or identifier. Keep complete rows in their original order.
  public var trailingExcerpt: String { Self.complete(rows, fromEnd: true) }

  /// Read only the names of verified controls. Keep the rows in screen
  /// order, even when they were found by starting at the bottom. Do not
  /// turn these labels into pixels for verifying edits or choosing clicks.
  static func labelExcerpt(
    _ labels: [(String, CGRect)], edge: CGRectEdge, image: CGRect, page: CGRect, masks: [CGRect]
  ) -> String {
    guard !image.isEmpty, edge == .minYEdge || edge == .maxYEdge else { return "" }
    let lines = labels.compactMap { name, box -> Line? in
      guard box.hasTargetArea, image.contains(box), page.contains(box),
        !masks.contains(where: box.intersects), !CaptureScope.sensitiveLabel(name),
        let space = name.firstIndex(of: " "), Control.pressRoles.contains(String(name[..<space])),
        name.index(after: space) < name.endIndex else { return nil }
      let rect = CGRect(
        x: (box.minX - image.minX) / image.width, y: (image.maxY - box.maxY) / image.height,
        width: box.width / image.width, height: box.height / image.height)
      return Line(String(reflecting: name), box: rect)
    }
    let text = Self(lines, image: image, page: page, masks: masks)
    return complete(text.rows, fromEnd: edge == .maxYEdge)
  }

  /// A reading aid for changing pages. Only include rows with newly seen
  /// text. A missing reading or a change in recognition is never proof of
  /// an action. The caller must check that both views show the same page.
  public func changes(since previous: Self) -> String {
    let known = Set(previous.rows.joined().map(\.text))
    let changed = rows.filter { row in row.contains { !known.contains($0.text) } }
    return Self.complete(changed, fromEnd: true)
  }

  private static func complete(_ rows: [[Line]], fromEnd: Bool) -> String {
    var result = [String]()
    var remaining = limit
    for offset in rows.indices {
      let row = rows[fromEnd ? rows.count - 1 - offset : offset]
      let text = format(row)
      guard text.count <= remaining else { break }
      result.append(text)
      remaining -= text.count + 1
    }
    if fromEnd { result.reverse() }
    return result.joined(separator: "\n")
  }

  public struct Cell {
    public let text: String
    public let box, extent: CGRect

    /// An editor may have expanded across a neighbour. Only follow
    /// a verified editor starting inside this cell, by at most one width.
    public init(_ text: String, in box: CGRect, editor: CGRect) {
      self.text = text
      self.box = box
      if box.contains(CGPoint(x: editor.minX, y: editor.midY)), editor.minX < box.midX,
        editor.maxX > box.maxX, editor.maxX <= box.maxX + box.width
      {
        extent = CGRect(x: box.minX, y: box.minY, width: editor.maxX - box.minX, height: box.height)
      } else {
        extent = box
      }
    }
  }

  /// Vision can round the left edge of text a fraction past a cell's
  /// border after resizing. Keep page and privacy bounds strict. Within
  /// the document require one exact reading centred in the original cell.
  public func confirms(_ entry: Cell, image: CGRect) -> Bool {
    let cell = entry.box
    let margin = min(2, cell.height / 10, cell.width / 10)
    let limit = cell.insetBy(dx: -margin, dy: -margin)
    var found = false
    for line in rows.joined() {
      let rect = line.bounds(in: image)
      guard cell.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
      let anchored = rect.minX <= cell.minX + min(8, cell.width / 8)
        && entry.extent.insetBy(dx: -margin, dy: -margin).contains(rect)
      guard !found, limit.contains(rect) || anchored, line.text == entry.text else { return false }
      found = true
    }
    return found
  }
}

/// The first recognition in a new build can take many seconds. Only run
/// one local request at a time. If a call moves on, discard the late result
/// instead of returning text from an earlier page.
@MainActor public final class DocumentReader {
  public typealias Recognize = @Sendable (Data, CGRect?) -> [DocumentText.Line]
  private let recognize: Recognize
  private var busy = false

  public init(recognize: @escaping Recognize) { self.recognize = recognize }

  public func read(_ image: Data, region: CGRect? = nil, within limit: Duration = .milliseconds(360)) async throws
    -> [DocumentText.Line]?
  {
    try Task.checkCancellation()
    guard !busy, !image.isEmpty else { return nil }
    busy = true
    let (stream, output) = AsyncStream<[DocumentText.Line]>.makeStream()
    let work = Task.detached(priority: .userInitiated) { [recognize] in recognize(image, region) }
    Task {
      let lines = await work.value
      busy = false
      output.yield(lines)
      output.finish()
    }
    let timeout = Task {
      try await Task.sleep(for: limit)
      output.finish()
    }
    defer { timeout.cancel() }
    var iterator = stream.makeAsyncIterator()
    let result = await iterator.next()
    try Task.checkCancellation()
    return result
  }
}
