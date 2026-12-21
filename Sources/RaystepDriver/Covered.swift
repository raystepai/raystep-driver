import AppKit

/// An Accessibility press works whatever lies on top, so Raystep checks for covers itself.
/// Controls under a web dialog are left out of each capture (`hideControlsBehindDialogs`), and
/// the recheck before a press refuses when a control that wasn't in the planning capture now
/// lies over the target. Both compare what Accessibility lists. Hit tests were tried first and
/// dropped: Chrome's tab strip answered with groups outside the tab's own tree, and VS Code
/// with elements beside a third of its toolbar buttons, so they refused controls a person can
/// click.
extension Frame {
  /// Whether a control the earlier frame didn't list now covers part of `target`.
  public func newControl(over target: Control, since earlier: Frame) -> Bool {
    controls.contains { control in
      target.rect.covered(by: control.rect) && !CFEqual(control.ref, target.ref)
        && !earlier.controls.contains(where: { CFEqual($0.ref, control.ref) })
        // A part of the target that appeared inside it, such as a menu arrow on hover.
        && !lies(control.ref, in: target.ref)
    }
  }
}

extension CGRect {
  /// Whether `other` covers more than a tenth of this rectangle. Touching edges or a sliver of
  /// overlap isn't a cover.
  func covered(by other: CGRect) -> Bool {
    let overlap = intersection(other)
    return !overlap.isNull && overlap.width * overlap.height > width * height * 0.1
  }
}

/// Whether `item` is `outer` or lies inside it.
@_spi(Raystep) public func lies(_ item: AXUIElement, in outer: AXUIElement) -> Bool {
  var node = item
  for _ in 0..<24 {
    if CFEqual(node, outer) { return true }
    guard let parent = attribute(node, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID()
    else { return false }
    node = parent as! AXUIElement
  }
  return false
}
