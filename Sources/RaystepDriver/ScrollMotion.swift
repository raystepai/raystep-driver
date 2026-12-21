import CoreGraphics

/// Positions are in screen coordinates. Scrolling down moves rows towards smaller y values.
public enum ScrollMotion {
  public static let tolerance: CGFloat = 12
  // Positions come back in whole points, while an actual scroll can
  // land on a fractional pixel. Leave room for that in the plan.
  public static let margin = tolerance - 1

  /// A card can move with its parent and clip at the leading edge.
  /// Use the trailing edge as a hypothesis for an independent pixel check.
  public static func panelTravel(_ before: CGRect, _ after: CGRect, delta: Int) -> CGFloat? {
    let top = after.minY - before.minY, bottom = after.maxY - before.maxY
    guard !before.isEmpty, !after.isEmpty, before.minX == after.minX, before.width == after.width,
      registered(travel: top, drift: 0, delta: delta),
      registered(travel: bottom, drift: 0, delta: delta)
    else { return nil }
    return delta < 0 ? bottom : top
  }

  /// Registration alone can pick up a small layout shift. Require meaningful
  /// travel in points, allowing for short gestures and hitting the end.
  public static func registered(travel: CGFloat, drift: CGFloat, delta: Int) -> Bool {
    delta != 0 && (travel < 0) == (delta < 0) && abs(travel) > max(2, abs(drift) * 2)
      && abs(travel) >= min(tolerance, abs(CGFloat(delta)) / 2)
  }

  /// A reveal can stop at the first or last row. Otherwise require the
  /// requested distance, allowing for rounding to the nearest line.
  public static func revealed(
    _ row: (CGRect, CGRect), in pane: CGRect, alongside anchors: [(CGRect, CGRect)],
    delta: Int, atEnd: Bool, centered: CGRect? = nil
  ) -> Bool {
    let (before, after) = row
    guard anchors.count >= 2, pane.contains(after),
      centered.map({ pane.contains($0) && $0.intersects(after) && abs($0.midY - pane.midY) <= 2 })
        ?? (delta < 0 ? before.minY > pane.maxY : before.maxY < pane.minY),
      matches(anchors + [row], vertical: true, delta: delta)
    else { return false }
    let travel = after.midY - before.midY
    if abs(travel - CGFloat(delta)) <= tolerance { return true }
    guard atEnd, abs(travel) < abs(CGFloat(delta)) else { return false }
    return delta < 0 ? pane.maxY - after.maxY <= tolerance : after.minY - pane.minY <= tolerance
  }

  /// A wheel can move every visible control out of view. Look for rows that
  /// vanish at one edge and different rows that arrive from the opposite edge.
  public static func crossed(_ rows: [(CGRect, CGRect)], in pane: CGRect, delta: Int) -> Bool {
    guard delta != 0 else { return false }
    var departed = Set<CGFloat>()
    var arrived = Set<CGFloat>()
    func inside(_ y: CGFloat) -> CGFloat { min(pane.maxY, max(pane.minY, y)) }
    for (before, after) in rows {
      let (a, b) = delta < 0 ? (before, after) : (after, before)
      guard a.minX == b.minX, a.width == b.width, inside(b.maxY) <= inside(a.maxY) + 1,
        inside(b.minY) <= inside(a.minY) + 1
      else { return false }
      if a.height > 2, pane.contains(a), b.maxY <= pane.minY + 2 {
        departed.insert(a.midY)
      }
      if b.height > 2, pane.contains(b), a.minY >= pane.maxY - 2 {
        arrived.insert(b.midY)
      }
    }
    return departed.count >= 2 && arrived.count >= 2
  }

  /// Offscreen controls can all have the same clipped bounds. Infer the
  /// destination only for a regular column. Keep some rows in view between
  /// reveals so the distance can be measured independently at every step.
  public static func waypoints(_ rows: [CGRect], in pane: CGRect, delta: Int) -> [Int] {
    let full = rows.indices.filter { index in
      let r = rows[index]
      return r.height > 2 && r.width > 2 && pane.contains(r)
        && r.minY > pane.minY + 1 && r.maxY < pane.maxY - 1
    }
    guard delta != 0, full.count >= 3 else { return [] }
    let pivot = full[0]
    let first = rows[pivot]
    let pitch = rows[full[1]].minY - first.minY
    func distance(_ index: Int) -> CGFloat {
      first.midY - pane.midY + CGFloat(index - pivot) * pitch
    }
    guard pitch >= first.height, pitch < pane.height / 3,
      rows.allSatisfy({ $0.height <= first.height + 1 }),
      full.allSatisfy({ index in
        let r = rows[index]
        return r.size == first.size && r.minX == first.minX
          && abs(distance(index) - (r.midY - pane.midY)) < 1
      })
    else { return [] }
    let goal = -CGFloat(delta)
    guard abs(goal) <= 4 * pane.height else { return [] }
    let end = pivot + Int(((goal - distance(pivot)) / pitch).rounded())
    guard rows.indices.contains(end), abs(distance(end) - goal) <= margin else { return [] }
    let minimum = (pane.height - first.height) / 2
    let maximum = pane.height - pitch - 3
    // For a visible control, bring it just beyond the opposite edge
    // before asking to centre it. Require overlap and room for both steps.
    if abs(distance(end)) <= minimum, abs(distance(end)) > 2 * tolerance {
      let sign = goal > 0 ? 1 : -1
      let step = Int(minimum / pitch) + 1
      let bridge = end + sign * step
      if abs(distance(bridge)) <= maximum,
        rows.indices.contains(bridge + sign * Int((pane.height / 2 / pitch).rounded(.up)))
      {
        return [bridge, end]
      }
    }
    for count in 1...4 {
      let stride = distance(end) / pitch / CGFloat(count)
      let path = (0..<count).reversed().map { end - Int((stride * CGFloat($0)).rounded()) }
      var previous: CGFloat = 0
      if path.allSatisfy({ index in
        let next = distance(index)
        let hop = (next - previous) * (delta < 0 ? 1 : -1)
        previous = next
        return rows.indices.contains(index) && hop > minimum && hop <= maximum
      }) {
        return path
      }
    }
    return []
  }

  /// Compare the same unclipped edge of each control in both views.
  public static func travel(_ rows: [(CGRect, CGRect)], in pane: CGRect, delta: Int) -> CGFloat? {
    var edges = [(CGRect, CGRect)]()
    for (before, after) in rows {
      guard before.height > 1, after.height > 1,
        let edge = [\CGRect.minY, \CGRect.maxY].first(where: { key in
          [before, after].allSatisfy { r in
            r[keyPath: key] > pane.minY + 1 && r[keyPath: key] < pane.maxY - 1
          }
        })
      else { continue }
      func strip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: r[keyPath: edge], width: r.width, height: 1)
      }
      edges.append((strip(before), strip(after)))
    }
    guard matches(edges, vertical: true, delta: delta), let (first, last) = edges.first else {
      return nil
    }
    return last.minY - first.minY
  }

  /// A toolbar can stay fixed or shrink as the page moves. Look for separate
  /// rows travelling together near the requested distance.
  public static func controls(_ rows: [(CGRect, CGRect)], delta: Int) -> Bool {
    let moved = rows.filter { before, after in
      !before.isEmpty && !after.isEmpty && abs(after.minY - before.minY) > 2
        && abs(after.minY - before.minY - CGFloat(delta)) <= tolerance
    }
    guard let (first, _) = moved.first,
      moved.contains(where: { $0.0.minY >= first.maxY || $0.0.maxY <= first.minY })
    else { return false }
    return matches(moved, vertical: true, delta: delta)
  }

  public static func matches(
    _ rows: [(CGRect, CGRect)], vertical: Bool, delta: Int
  ) -> Bool {
    guard delta != 0, rows.count >= 2, let (start, end) = rows.first else { return false }
    let travel = vertical ? end.minY - start.minY : end.minX - start.minX
    guard abs(travel) > 2, (travel < 0) == (delta < 0) else { return false }
    return rows.allSatisfy { before, after in
      let dx = after.minX - before.minX
      let dy = after.minY - before.minY
      // Fractional glyphs can round to a different height after scrolling.
      // Both edges must still travel with the other rows.
      let height = after.height - before.height
      return before.width == after.width && abs(height) <= (vertical ? 1 : 0)
        && abs(dx - (vertical ? 0 : travel)) <= 1 && abs(dy - (vertical ? travel : 0)) <= 1
        && (!vertical || abs(dy + height - travel) <= 1)
    }
  }
}
