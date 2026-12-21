import AppKit
import Vision

/// A wheel event can be accepted over a toolbar or at the end of a list.
/// Prefer a native scroll position. A changing clock is not movement evidence.
@_spi(Raystep) public struct ScrollProbe {
  public enum Result { case moved, stationary, unknown }
  private let vertical: Bool
  private let delta: Int
  private let viewport: CGRect
  private let pane: AXUIElement?
  private let bar: AXUIElement?
  private let offset: Double?
  private let rows: [Row]
  private let reveal: Reveal?
  private let clipped: Bool
  private let path: [Int]

  // Refresh the row positions after the browser has processed the input.
  public var trackingRows: Bool { !rows.isEmpty }
  public var firstCheckMS: Int {
    if !path.isEmpty { return 0 }
    if reveal != nil { return 20 }
    return 28
  }

  public init(_ step: Step, in frame: Frame, covered: Bool = false) {
    let dy = step.verticalScroll(height: frame.bounds.height)
    let dx = step.dx ?? 0
    vertical = abs(dy) >= abs(dx)
    delta = vertical ? dy : dx
    let point = step.location(in: frame.bounds)
    let hit = Self.pane(at: point, in: frame, reveal: covered && dx == 0 ? dy : 0)
    clipped = hit?.clipped == true
    reveal = hit?.reveal
    pane = hit?.pane
    rows = hit?.rows ?? []
    viewport = (pane.flatMap(bounds) ?? frame.window.flatMap(bounds) ?? frame.bounds)
      .intersection(frame.bounds)
    path =
      clipped && covered && dx == 0
      ? ScrollMotion.waypoints(rows.map(\.line), in: viewport, delta: delta) : []
    let key = vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar"
    bar = pane.flatMap { elementAttribute($0, key) }
    offset = bar.flatMap { attribute($0, "AXValue") as? Double }
  }

  private static func markerAttribute(_ item: AXUIElement, _ key: String, _ input: CFTypeRef)
    -> CFTypeRef?
  {
    var value: CFTypeRef?
    guard
      AXUIElementCopyParameterizedAttributeValue(item, key as CFString, input, &value) == .success
    else { return nil }
    return value
  }

  // A row's frame can shrink to a sliver outside the pane. The text marker
  // range retains the full position, including any wrapped lines.
  private static func anchor(_ row: AXUIElement) -> CGRect? {
    var rect = CGRect.zero
    guard let span = markerAttribute(row, "AXTextMarkerRangeForUIElement", row),
      let result = markerAttribute(row, "AXBoundsForTextMarkerRange", span),
      CFGetTypeID(result) == AXValueGetTypeID(),
      AXValueGetValue(result as! AXValue, .cgRect, &rect), !rect.isEmpty
    else { return nil }
    return rect
  }
  private typealias Row = (node: AXUIElement, line: CGRect)
  private struct Reveal {
    let row: Row
    let element: AXUIElement
    let atEnd: Bool
    var bridge: Row?
  }

  /// Find the neighbours of a position with logarithmically many AX reads.
  /// Offscreen element boxes may all be clipped to the same one-pixel strip.
  /// Text marker bounds retain line positions, even in uneven rows.
  private static func webRows(
    _ children: [AXUIElement], in box: CGRect, delta: Int
  ) -> (anchors: [Row], reveal: Reveal?)? {
    guard children.count > 2, box.height > 30, box.width > 30 else { return nil }
    func sample(_ index: Int) -> Row? {
      var node = children[index]
      for _ in 0..<3 {
        guard let role = attribute(node, "AXRole") as? String,
          ["AXGroup", "AXHeading", "AXLink", "AXRow", "AXCell"].contains(role)
        else { break }
        guard let parts = attribute(node, "AXChildren") as? [AXUIElement],
          let first = parts.prefix(3).first(where: {
            attribute($0, "AXRole") as? String != "AXListMarker"
          })
        else { return nil }
        node = first
      }
      guard attribute(node, "AXRole") as? String == "AXStaticText", let line = anchor(node),
        line.height > 0, line.height < box.height / 2, line.midX > box.minX, line.midX < box.maxX
      else { return nil }
      return (node, line)
    }

    func neighbours(of y: CGFloat) -> [(index: Int, row: Row)] {
      var lo = 0, hi = children.count
      var lower, upper: (index: Int, row: Row)?
      while lo < hi {
        var index = (lo + hi) / 2
        let row: Row
        if let text = sample(index) {
          row = text
        } else {
          // Skip a divider or image, never a line break inside a paragraph.
          // In some views revealing an inline label jumps to the paragraph start.
          guard let role = attribute(children[index], "AXRole") as? String,
            role == "AXSplitter" || role == "AXImage"
          else { return [] }
          if index == lo { break }
          index -= 1
          guard let previous = sample(index) else { return [] }
          row = previous
        }
        if row.line.midY < y {
          lower = (index, row)
          lo = index + 1
        } else {
          upper = (index, row)
          hi = index
        }
      }
      return [lower, upper].compactMap { $0 }
    }

    let middle = neighbours(of: box.midY)
    var visible = middle.map(\.row)
    guard visible.count == 2, visible.allSatisfy({ box.contains($0.line) }),
      visible[0].line.maxY <= visible[1].line.minY
    else { return nil }
    // A normal wheel already has pixel precision. Only substitute a reveal
    // in a covered list with a destination close to the requested position.
    let y = box.midY - CGFloat(delta)
    guard delta != 0 else { return (visible, nil) }
    // A request past the boundary cannot put the requested line at the
    // centre. Verify against the first or last line at the pane edge.
    let last = sample(delta < 0 ? children.count - 1 : 0)
    if let last,
      delta < 0
        ? (last.line.minY > box.maxY && last.line.maxY + CGFloat(delta) <= box.maxY)
        : (last.line.maxY < box.minY && last.line.minY + CGFloat(delta) >= box.minY)
    {
      return (visible, Reveal(row: last, element: last.node, atEnd: true))
    }
    var best: Reveal?
    var distance = CGFloat.infinity
    let candidates = neighbours(of: y)
    for (index, row) in candidates {
      guard let rect = bounds(row.node),
        (box.intersects(row.line) && rect.intersects(row.line))
          || (rect.height <= 1.5 && abs(rect.midY - (delta < 0 ? box.maxY : box.minY)) < 3)
          || (!box.intersects(rect) && rect.minY >= row.line.minY - 2
            && rect.maxY <= row.line.maxY + 2)
      else { continue }
      // A row with padding can be closer to the destination than the text inside it.
      let atEnd = index == (delta < 0 ? children.count - 1 : 0)
      func consider(_ node: AXUIElement, center: CGFloat) {
        let error = abs(center - y)
        guard error < distance, error <= ScrollMotion.margin else { return }
        best = Reveal(row: row, element: node, atEnd: atEnd)
        distance = error
      }
      let parent = children[index]
      // Some views align the whole line box even when we reveal a glyph.
      // Prefer the enclosing control if both visible labels are centred
      // in matching boxes. Use no estimated spacing between rows.
      let enclosing = CFEqual(parent, row.node) ? nil : bounds(parent)
      if let outer = enclosing,
        middle.allSatisfy({ index, label in
          guard let measured = bounds(children[index]), measured.width == outer.width,
            measured.minX == outer.minX,
            measured.contains(label.line), box.contains(measured)
          else { return false }
          return abs(measured.midY - label.line.midY) <= 1
        })
      {
        consider(parent, center: row.line.midY)
      }
      consider(row.node, center: row.line.midY)
      if let outer = enclosing, outer.height > 2,
        outer.minX <= row.line.minX, outer.maxX >= row.line.maxX,
        outer.maxY >= row.line.minY - 2, outer.minY <= row.line.maxY + 2
      {
        let full = outer.union(row.line)
        if full.height < box.height / 2 {
          consider(parent, center: full.midY)
        }
      }
    }
    // A wrapped row can have a second, independently addressable label.
    // A group between the labels can represent a shared paragraph break.
    // In that case the apparent lines may all scroll to the same place.
    if best == nil {
      for (index, row) in candidates where !box.intersects(row.line) {
        guard let labels = attribute(children[index], "AXChildren") as? [AXUIElement],
          (2...6).contains(labels.count),
          labels.allSatisfy({ attribute($0, "AXRole") as? String == "AXStaticText" })
        else { continue }
        for label in labels where label != row.node {
          guard let line = anchor(label), !box.intersects(line), line.height < box.height / 2,
            line.midX > box.minX, line.midX < box.maxX
          else { continue }
          let error = abs(line.midY - y)
          if error < distance, error <= ScrollMotion.margin {
            best = Reveal(row: (label, line), element: label, atEnd: false)
            distance = error
          }
        }
      }
    }
    // Chrome ignores scroll-to-visible on visible rows. For a short scroll,
    // move the row just off the opposite edge, then bring it back to centre.
    if let goal = best, box.intersects(goal.row.line) {
      // For a short move the destination may itself be one of the two
      // witnesses. Use its next neighbour for an independent measurement.
      if let k = visible.firstIndex(where: { CFEqual($0.node, goal.row.node) }) {
        let i = middle[k].index + (k == 0 ? -1 : 1)
        guard children.indices.contains(i), let other = sample(i), box.contains(other.line),
          k == 0 ? other.line.maxY <= goal.row.line.minY : other.line.minY >= goal.row.line.maxY
        else { return (visible, nil) }
        visible[k] = other
      }
      guard abs(delta) >= 2 * Int(ScrollMotion.tolerance), let edge = last,
        let item = bounds(goal.element), item.intersects(goal.row.line),
        let first = sample(0), let second = sample(1), first.line.maxY <= second.line.minY
      else { return (visible, nil) }
      let direction: CGFloat = delta < 0 ? 1 : -1
      let limit = item.midY + direction * (box.height / 2 + item.height / 2 + 2)
      guard
        let hop = neighbours(of: limit).map(\.row).first(where: {
          (0...box.height / 3).contains(($0.line.midY - limit) * direction)
            && (edge.line.midY - $0.line.midY) * direction >= box.height / 2
        })
      else { return (visible, nil) }
      best?.bridge = hop
    }
    return (visible, best)
  }

  /// Ask for an accessibility update only after the app has had time to scroll.
  /// Before another reveal, verify the window and pane again.
  private func scrollTo(
    _ item: AXUIElement, in target: Target, from frame: Frame, at point: CGPoint,
    intermediate: Bool
  ) async throws {
    try Task.checkCancellation()
    guard let pane, bounds(pane) == viewport,
      let owner = elementAttribute(item, "AXWindow"), frame.owns(owner),
      AXUIElementPerformAction(item, "AXScrollToVisible" as CFString) == .success
    else { throw Self.interrupted }
    try await Task.sleep(for: .milliseconds(24))
    target.refreshAccessibility(at: point)
    if intermediate {
      try await Task.sleep(for: .milliseconds(26))
      guard let (state, _) = try? await target.currentState(), state.identity == frame.identity,
        bounds(pane) == viewport
      else { throw Self.interrupted }
    }
  }
  private static let interrupted = Issue(
    "Could not verify how far the list scrolled. Check its position before continuing.")

  /// Never send a wheel as well. A hidden browser may replay it later.
  func revealRow(in target: Target, from frame: Frame, at point: CGPoint) async throws -> Bool {
    if !path.isEmpty {
      try await followRows(in: target, from: frame, at: point)
      return true
    }
    guard let reveal else { return false }
    guard Self.anchor(reveal.row.node) == reveal.row.line,
      rows.allSatisfy({ Self.anchor($0.node) == $0.line })
    else { throw ViewChanged() }
    if let hop = reveal.bridge {
      guard Self.anchor(hop.node) == hop.line else { throw ViewChanged() }
      try await scrollTo(hop.node, in: target, from: frame, at: point, intermediate: true)
      let positions = rows.compactMap { node, rect in Self.anchor(node).map { (rect, $0) } }
      guard positions.count == rows.count, let reached = Self.anchor(hop.node),
        abs(reached.midY - viewport.midY) <= 2,
        let goal = Self.anchor(reveal.row.node), !viewport.intersects(goal),
        ScrollMotion.matches(
          positions + [(hop.line, reached), (reveal.row.line, goal)], vertical: true, delta: delta)
      else { throw Self.interrupted }
    }
    try await scrollTo(reveal.element, in: target, from: frame, at: point, intermediate: false)
    return true
  }

  /// For a list of controls without text bounds, use overlapping reveals.
  /// Every hop must leave two shared edges and a centred destination.
  private func followRows(in target: Target, from frame: Frame, at point: CGPoint) async throws {
    guard let sample = rows.first(where: { $0.line.height > 2 && viewport.contains($0.line) }),
      let role = attribute(sample.node, "AXRole") as? String,
      path.allSatisfy({ attribute(rows[$0].node, "AXRole") as? String == role }),
      rows.allSatisfy({ bounds($0.node) == $0.line })
    else { throw ViewChanged() }
    var positions = rows.map(\.line)
    var total: CGFloat = 0
    for index in path {
      let row = rows[index].node
      let remaining = delta - Int(total.rounded())
      let edge = positions[index]
      guard attribute(row, "AXRole") as? String == role, !secure(row),
        edge.height <= 1
          || (remaining < 0 ? edge.maxY >= viewport.maxY - 1 : edge.minY <= viewport.minY + 1)
      else { throw Self.interrupted }
      try await scrollTo(row, in: target, from: frame, at: point, intermediate: true)
      let next = rows.compactMap { bounds($0.node) }
      guard next.count == positions.count, abs(next[index].midY - viewport.midY) <= 2,
        let travel = ScrollMotion.travel(
          Array(zip(positions, next)), in: viewport, delta: remaining)
      else { throw Self.interrupted }
      total += travel
      positions = next
    }
    guard abs(total - CGFloat(delta)) <= ScrollMotion.tolerance else { throw Self.interrupted }
  }

  private struct Track {
    let pane: AXUIElement
    var rows = [Row]()
    var reveal: Reveal?
    var clipped = false
  }

  /// Some web views flatten a scrolling pane into the document. Sample the
  /// lines around the wheel target directly, without reading their contents.
  private static func nearby(_ point: CGPoint, in page: AXUIElement) -> Track? {
    guard let box = bounds(page), box.contains(point) else { return nil }
    func line(at p: CGPoint) -> Row? {
      var place = p
      guard box.contains(p), let position = AXValueCreate(.cgPoint, &place),
        let marker = markerAttribute(page, "AXTextMarkerForPosition", position),
        let object = markerAttribute(page, "AXUIElementForTextMarker", marker),
        CFGetTypeID(object) == AXUIElementGetTypeID()
      else { return nil }
      let node = object as! AXUIElement
      guard attribute(node, "AXRole") as? String == "AXStaticText", let rect = anchor(node),
        box.contains(rect),
        rect.insetBy(dx: -128, dy: -26).contains(p), rect.height <= 64
      else { return nil }
      return (node, rect)
    }
    for x in [point.x, point.x - 96, point.x + 96] {
      var candidate: Row?
      for y in [point.y, point.y + 36, point.y - 36] {
        guard let row = line(at: CGPoint(x: x, y: y)) else { continue }
        if let other = candidate {
          if !CFEqual(row.node, other.node), !row.line.intersects(other.line),
            max(row.line.minX, other.line.minX) < min(row.line.maxX, other.line.maxX)
          {
            return Track(pane: page, rows: [other, row])
          }
        } else {
          candidate = row
        }
      }
    }
    return nil
  }

  private static func pane(at point: CGPoint, in frame: Frame, reveal: Int) -> Track?
  {
    var pid: pid_t = 0
    var hit: AXUIElement?
    guard let window = frame.window, AXUIElementGetPid(window, &pid) == .success else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
      var item = hit, let parent = elementAttribute(item, "AXWindow"), frame.owns(parent)
    else { return nil }
    var groups = [AXUIElement]()
    for _ in 0..<16 {
      let role = attribute(item, "AXRole") as? String
      if role == "AXScrollArea" { return Track(pane: item) }
      if role == "AXGroup", groups.count < 3 { groups.append(item) }
      if role == "AXWebArea" {
        // Web views can expose nested scrolling lists as groups with no scroll bar. Two distinct
        // rows can move out of the pane even when the rest of the window looks identical.
        var sparse: Track?
        for group in groups {
          guard let box = bounds(group), box.contains(point), box.height >= 30,
            frame.bounds.contains(box),
            let children = attribute(group, "AXChildren") as? [AXUIElement]
          else { continue }
          var lines = children
          if children.count == 1, let only = children.first,
            let kind = attribute(only, "AXRole") as? String,
            ["AXList", "AXGroup", "AXTable"].contains(kind),
            let area = bounds(only), abs(area.midY - box.midY) < 3,
            abs(area.height - box.height) < 3,
            let parts = attribute(only, kind == "AXTable" ? "AXRows" : "AXChildren")
              as? [AXUIElement]
          {
            lines = parts
          }
          if let list = webRows(lines, in: box, delta: reveal) {
            // A card of fully visible text lines can look like a pane. Let
            // its enclosing list supply the scroll target in that case.
            if reveal != 0, list.reveal == nil, (3...6).contains(children.count),
              elementAttribute(group, "AXVerticalScrollBar") == nil,
              children.allSatisfy({ label in
                attribute(label, "AXRole") as? String == "AXStaticText"
                  && anchor(label).map { box.contains($0) } == true
              })
            {
              sparse = Track(pane: group, rows: list.anchors)
              continue
            }
            return Track(pane: group, rows: list.anchors, reveal: list.reveal)
          }
          // Sparse pages may have two lines followed by empty space.
          var rows = [Row]()
          for child in children.prefix(12) {
            guard attribute(child, "AXRole") as? String == "AXStaticText",
              let rect = anchor(child), box.intersects(rect),
              rows.first.map({ rect.minY >= $0.line.maxY }) ?? true
            else { continue }
            rows.append((child, rect))
            if rows.count == 2 {
              sparse = Track(pane: group, rows: rows)
              break
            }
          }
          // Controls with no text geometry, such as a list of action buttons.
          if (4...160).contains(lines.count) {
            let edges = lines.compactMap { item in bounds(item).map { (node: item, line: $0) } }
            if edges.count == lines.count,
              edges.contains(where: { $0.line.height <= 1 && $0.line.width > 2 }),
              edges.filter({ $0.line.height > 2 && box.contains($0.line) }).count >= 2
            {
              return Track(pane: group, rows: edges, clipped: true)
            }
          }
        }
        if let references = sparse ?? nearby(point, in: item) { return references }
        groups.removeAll()
      }
      guard !CFEqual(item, window), let next = elementAttribute(item, "AXParent") else { break }
      item = next
    }
    return nil
  }
  /// Moves the pane's scroll bar the same distance through Accessibility, for an app that drops
  /// a wheel event while it's behind another. False when the pane has no scroll bar that takes
  /// a value, its content size is unknown, or the bar is already at that end.
  func moveScrollBar() -> Bool {
    // The document view, or its children when Accessibility leaves a plain view out.
    guard let pane, let bar, let offset,
      let parts = attribute(pane, "AXContents") as? [AXUIElement],
      let size = parts.compactMap(bounds).reduce(nil, { ($0 ?? $1).union($1) as CGRect? })?.size
    else { return false }
    let extent = vertical ? size.height : size.width
    let visible = vertical ? viewport.height : viewport.width
    guard extent > visible + 1 else { return false }
    let value = min(1, max(0, offset - Double(delta) / Double(extent - visible)))
    guard abs(value - offset) > 0.0005 else { return false }
    return AXUIElementSetAttributeValue(bar, "AXValue" as CFString, value as CFNumber) == .success
  }
  /// A fresh accessibility read can prove movement without capturing another image.
  /// If the app omits its scroll position, keep the normal visual comparison.
  public func movement(
    from before: Frame, in target: Target, observed: (Frame) -> Void = { _ in }
  ) async throws -> Result {
    guard viewport.width > 20, viewport.height > 20 else { return .unknown }
    if offset != nil || !rows.isEmpty {
      let (state, _) = try await target.currentState()
      guard before.identity == state.identity else { throw ViewChanged() }
      if let result = positionChange() {
        if result == .moved { observed(state) }
        return result
      }
    }
    let after = try await target.capture()
    guard before.identity == after.identity else { throw ViewChanged() }
    let result = visualMovement(from: before, to: after)
    if result == .moved { observed(after) }
    return result
  }

  private func positionChange() -> Result? {
    if let last = path.last {
      guard let pane, bounds(pane) == viewport, let end = bounds(rows[last].node),
        viewport.contains(end), abs(end.midY - viewport.midY) <= 2
      else { return .unknown }
      return .moved
    }
    if let bar, let offset, let value = attribute(bar, "AXValue") as? Double {
      if value == offset { return .stationary }
      return (value > offset) == (delta < 0) ? .moved : .unknown
    }
    if !rows.isEmpty, let pane, let box = bounds(pane),
      viewport.insetBy(dx: -2, dy: -2).contains(box), box.insetBy(dx: -2, dy: -2).contains(viewport)
    {
      let positions = rows.compactMap { node, rect in
        (clipped ? bounds(node) : Self.anchor(node)).map { (rect, $0) }
      }
      if clipped {
        guard positions.count == rows.count, vertical else { return nil }
        let visible = positions.filter { a, b in
          a.height > 2 && a.size == b.size && (box.contains(a) || box.contains(b))
        }
        return ScrollMotion.crossed(positions, in: viewport, delta: delta)
          || ScrollMotion.matches(visible, vertical: true, delta: delta) ? .moved : nil
      }
      if let reveal {
        let centered = reveal.bridge != nil ? bounds(reveal.element) : nil
        guard let end = Self.anchor(reveal.row.node),
          ScrollMotion.revealed(
            (reveal.row.line, end), in: viewport, alongside: positions,
            delta: delta, atEnd: reveal.atEnd, centered: centered)
        else { return .unknown }
        return .moved
      }
      if ScrollMotion.matches(positions, vertical: vertical, delta: delta) { return .moved }
    }
    return reveal == nil ? nil : .unknown
  }

  func visualMovement(from before: Frame, to after: Frame) -> Result {
    guard before.identity == after.identity else { return .unknown }
    if before.jpeg == after.jpeg { return .stationary }
    // Fixed headers and animated banners can dominate image registration.
    // Read the original controls, including those now beyond the pane edge.
    if vertical, pane != nil, reveal == nil, !clipped {
      let positions = before.controls.compactMap { item -> (CGRect, CGRect)? in
        guard viewport.contains(item.rect), let next = bounds(item.ref) else { return nil }
        return (item.rect, next)
      }
      if ScrollMotion.controls(positions, delta: delta) { return .moved }
    }
    if vertical {
      // A hit on a card can look like a nested scrolling pane. If the whole
      // card travelled, require the page under it to have moved just as far.
      if reveal == nil, path.isEmpty, let pane, let next = bounds(pane),
        before.bounds.contains(next),
        let shift = ScrollMotion.panelTravel(viewport, next, delta: delta)
      {
        let column = CGRect(
          x: viewport.minX, y: before.bounds.minY, width: viewport.width, height: before.bounds.height)
        // Measure the area swept by the card first. If the card has little
        // texture, its neighbours may give a clearer reading.
        for rect in [viewport.union(next), column] {
          let box = before.imageArea(rect)
          if Pixels.scrolled(before.jpeg, after.jpeg, in: box, by: shift * box.height / rect.height) {
            return .moved
          }
        }
      }
      let area = before.imageArea(viewport)
      let travel = CGFloat(delta) * area.height / viewport.height
      if Pixels.scrolled(before.jpeg, after.jpeg, in: area, by: travel) { return .moved }
    }
    func crop(_ frame: Frame) -> CIImage? {
      guard let image = CIImage(data: frame.jpeg) else { return nil }
      let box = CGRect(
        x: viewport.minX - frame.bounds.minX, y: frame.bounds.maxY - viewport.maxY,
        width: viewport.width, height: viewport.height
      )
      .applying(
        .init(
          scaleX: image.extent.width / frame.bounds.width,
          y: image.extent.height / frame.bounds.height)
      ).integral
      return image.cropped(to: box).transformed(by: .init(translationX: -box.minX, y: -box.minY))
    }
    guard let first = crop(before), let latest = crop(after) else { return .unknown }
    let match = VNTranslationalImageRegistrationRequest(targetedCIImage: first)
    do { try VNImageRequestHandler(ciImage: latest).perform([match]) } catch { return .unknown }
    guard let result = match.results?.first else { return .unknown }
    let shift = result.alignmentTransform
    // Vision uses a lower-left origin. Wheel-down moves pixels up,
    // whereas wheel-right moves pixels left.
    let travel = vertical ? shift.ty : -shift.tx
    let drift = vertical ? shift.tx : shift.ty
    if abs(travel) < 1 && abs(drift) < 1 { return .stationary }
    let scale = before.pixels.width / before.bounds.width
    if ScrollMotion.registered(travel: -travel / scale, drift: drift / scale, delta: delta) {
      return .moved
    }
    // A clipped group can grow to fill the viewport. A diagonal registration
    // only suggests a distance. Check the vertical shift at unchanged x positions.
    if vertical, reveal == nil, path.isEmpty,
      ScrollMotion.registered(travel: -travel / scale, drift: 0, delta: delta),
      let pane, let next = bounds(pane), next.width == viewport.width, next != viewport,
      next.contains(viewport), before.bounds.contains(next),
      Pixels.scrolled(before.jpeg, after.jpeg, in: before.imageArea(viewport), by: -travel)
    {
      return .moved
    }
    return .unknown
  }
}
