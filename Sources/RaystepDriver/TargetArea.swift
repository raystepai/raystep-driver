import AppKit

/// A click aimed at a place in the view, not at a control Accessibility names, is rechecked
/// where it lands. A clock, a live feed or a game elsewhere in the view keeps changing the
/// screenshot, and a whole-view comparison discarded every such click (Realtime-Bench,
/// 2026-12-19: 9 of 9 on a booking page). What matters is whether the target moved, changed or
/// was covered: the controls under the point and the pixels around it. Any change there still
/// discards the step. Movement keys are checked the same way, against the keyboard focus.
extension Frame {
  func contactArea(from start: CGPoint, to end: CGPoint) -> CGRect {
    landing(at: start, around: nil).union(landing(at: end, around: nil))
  }

  /// A tab title or progress label can update during an automatic drag. Protect both
  /// endpoints and the entire path. Keep the full-view check for reviewed gestures.
  func dragArea(_ next: Frame, step: Step) -> Recheck {
    let start = step.location(in: bounds)
    let end = step.location(in: bounds, end: true)
    let path = contactArea(from: start, to: end)
    guard sameControls(as: next, ignoringLabelsOutside: path) else { return .changed }
    guard pixelSource != .absent, next.pixelSource != .absent else { return .needsPixels }
    return Pixels.differ(jpeg, next.jpeg, in: imageArea(path)) ? .changed : .same
  }

  /// The recheck of a pointer step aimed at a place, or nil for any other step.
  func targetArea(_ next: Frame, step: Step) -> Recheck? {
    guard step.element == nil, [Op.click, .double, .right, .move, .scroll].contains(step.op),
      step.x != nil, step.y != nil
    else { return nil }
    let point = step.location(in: bounds)
    let here = controls.filter { $0.rect.contains(point) }
    let there = next.controls.filter { $0.rect.contains(point) }
    // The target is the smallest control at the point. The page or a pane around it can change
    // its text as a clock ticks; that doesn't move the target. A control that wasn't there
    // before, over the point, is a cover.
    // A web page can rebuild its accessibility tree without changing what it shows, so a
    // control is matched by what it is and where it sits, not by its Accessibility element.
    let target = Self.smallest(here)
    let now = Self.smallest(there)
    let same = target.map { old in now.map { old.alike($0) } ?? false } ?? (now == nil)
    let covered = there.contains { item in !here.contains(where: { $0.alike(item) }) }
    guard same, !covered else {
      #if DEBUG
        Self.areaNote = "target area: " + (covered ? "a new control at the point" : "the target changed")
          + " (\(target?.label ?? "none") → \(now?.label ?? "none"))"
      #endif
      return .changed
    }
    guard pixelSource != .absent, next.pixelSource != .absent else { return .needsPixels }
    let (old, new) = (withoutCaret ?? jpeg, next.withoutCaret ?? next.jpeg)
    if step.plainClick, here.count > 1, here.allSatisfy({ $0.linkHash != nil }) {
      // Until dispatch, keep every overlapping face stable. The smallest
      // rectangle may belong to the link behind the visible one.
      return here.allSatisfy { link in
        there.contains { $0.same(as: link) }
          && !Pixels.differ(old, new, in: imageArea(link.rect.intersection(bounds)))
      } ? .same : .changed
    }
    if sameImage(as: next) { return .same }
    // A banner can animate right up against a fixed navigation link. For
    // a click safely inside the same link, check its entire visible face.
    // Dispatch verifies its destination and hit again before clicking.
    if step.plainClick, let target, target.linkHash != nil, target.ref == now?.ref,
      target.rect.insetBy(dx: 8, dy: 8).contains(point), bounds.contains(target.rect)
    {
      let face = imageArea(target.rect)
      return Pixels.differ(old, new, in: face) ? .changed : .same
    }
    let area = imageArea(landing(at: point, around: target))
    guard Pixels.differ(old, new, in: area) else { return .same }
    #if DEBUG
      Self.areaNote = "target area: pixels changed around the point"
    #endif
    return .changed
  }
  #if DEBUG
    /// Why the last target-area recheck refused, for the eval's trace.
    nonisolated(unsafe) public static var areaNote: String?
  #endif

  static func smallest(_ controls: [Control]) -> Control? {
    controls.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
  }

  /// The recheck of a movement key (arrows, page and line ends, with modifiers), or nil for
  /// any other step. A key goes to the keyboard focus, not to a place, so a game or a feed
  /// changing the view doesn't make it stale: the same focus, still listed where it was, does.
  /// The recheck has already required the same window and the same focused element.
  func movementKey(_ next: Frame, step: Step) -> Recheck? {
    guard step.element == nil, step.op == .key, let chord = step.text?.lowercased(),
      let key = chord.split(separator: "+").last.map(String.init),
      !step.harmful()
    else { return nil }
    var movement = Self.movementKeys.contains(key)
    #if DEBUG
      // The benchmark's animated games also publish single-key controls. Only the
      // listed, unmodified keys follow focus like arrows, never a shortcut or text edit.
      if gameKeys.contains(chord), chord.count == 1,
        !controls.contains(where: { $0.focused && $0.editable }),
        !next.controls.contains(where: { $0.focused && $0.editable })
      {
        movement = true
      }
    #endif
    guard movement else { return nil }
    let before = controls.filter(\.focused)
    let after = next.controls.filter(\.focused)
    guard before.count == after.count,
      zip(before, after).allSatisfy({ CFEqual($0.ref, $1.ref) && $0.rect == $1.rect })
    else { return .changed }
    return .same
  }
  static let movementKeys: Set<String> = [
    "left", "right", "up", "down", "pageup", "pagedown", "home", "end",
  ]

  /// Where a click at `point` lands: an 80-point square around it, grown to the target when that
  /// is button-sized, so a cover over the target's edge still counts. Neighbours inside the square
  /// count too: a list that redrew the same button in another row shows there.
  private func landing(at point: CGPoint, around target: Control?) -> CGRect {
    var area = CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80)
    if let target, target.rect.width <= 400, target.rect.height <= 200 {
      area = area.union(target.rect.insetBy(dx: -4, dy: -4))
    }
    return area.intersection(bounds)
  }
}

extension Control {
  /// The same label, frame, value and choice, whichever Accessibility element reports them.
  public func alike(_ other: Control) -> Bool {
    label == other.label && rect == other.rect && valueHash == other.valueHash && linkHash == other.linkHash
      && choice == other.choice && expansion == other.expansion && linkMenuOpen == other.linkMenuOpen
  }
}

#if DEBUG
  extension Control {
    /// The same control as another Accessibility element reports it, as after a web page rebuilds
    /// its tree without changing what it shows.
    init(_ other: Control, reportedBy ref: AXUIElement, destination: Int? = nil) {
      self.ref = ref
      rect = other.rect
      label = other.label
      focused = other.focused
      editable = other.editable
      valueHash = other.valueHash
      linkHash = destination ?? other.linkHash
      linkMenuOpen = other.linkMenuOpen
      choice = other.choice
      expansion = other.expansion
      selection = other.selection
      selectedTab = other.selectedTab
    }
  }
#endif
