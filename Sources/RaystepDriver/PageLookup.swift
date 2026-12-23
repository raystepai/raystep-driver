import AppKit

/// A document can contain thousands of rows. Ask the browser for candidates
/// before limiting the result, without transferring its text or visiting links.
struct PageLookup {
  enum Position { case above, below, visible }

  static let limit = 32
  static func eligible(_ name: String, otherLinks: [String]) -> Bool {
    let label = ControlLabel.normalized(name)
    return (2...100).contains(name.count) && label.count >= 2 && !name.contains(where: \.isNewline)
      && !CaptureScope.sensitiveLabel(name)
      && !otherLinks.contains { ControlLabel.normalized($0) == label }
  }

  static func match(_ text: String, in names: [String], alternatives: [String] = []) -> Int? {
    func key(_ value: String) -> String {
      value.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let wanted = key(text)
    guard names.count < limit, !wanted.isEmpty, alternatives.count <= 36 else { return nil }
    // A search term may be a fragment. Only accept complete labels supplied
    // by the caller that contain that whole term. No fuzzy match or ranking.
    let allowed = Set(alternatives.filter { $0.count <= 100 }.map(key).filter {
      (" " + $0 + " ").contains(" " + wanted + " ")
    }).union([wanted])
    let matches = names.indices.filter { allowed.contains(key(names[$0])) }
    return matches.count == 1 ? matches.first : nil
  }

  // Some browsers retract the toolbar while scrolling down. Only accept
  // the larger, freshly checked document after input, never while planning.
  static func compatible(_ before: CGRect, _ after: CGRect, at position: Position) -> Bool {
    before == after || (position == .visible && after.contains(before)
      && before.width == after.width && before.maxY == after.maxY)
  }

  static func position(_ box: CGRect, in area: CGRect) -> Position? {
    guard !area.isEmpty, !box.isNull, box.width >= 2, box.minX >= area.minX, box.maxX <= area.maxX
    else { return nil }
    if box.targetableLink(in: area) { return .visible }
    // Chromium folds clipped links down to a zero or one point strip.
    if box.maxY <= area.minY + 1 { return .above }
    if box.minY >= area.maxY - 1 { return .below }
    return nil
  }

  let page: Frame.PageIdentity
  let document: AXUIElement
  let ref: AXUIElement
  let name: String
  let query: String
  let alternatives: [String]
  let destination: PageAddress
  let position: Position
  let viewport: CGRect

  @MainActor static func find(_ query: String, alternatives: [String], in view: Frame) -> Self? {
    guard !Task.isCancelled, eligible(query, otherLinks: []), let page = view.pageIdentity,
      view.dialogOwner == nil, view.grid == nil, view.canvasCell == nil, view.keyboardField == nil,
      let region = DocumentReadback(view), view.unmasked(region.area),
      let url = attribute(region.document, "AXURL") as? URL, view.showsPage(url)
    else { return nil }
    let params: [String: Any] = [
      "AXSearchKey": "AXLinkSearchKey", "AXDirection": "AXDirectionNext",
      "AXSearchText": query, "AXResultsLimit": limit, "AXVisibleOnly": false,
    ]
    let deadline = ContinuousClock.now + .milliseconds(75)
    var value: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(region.document,
      "AXUIElementsForSearchPredicate" as CFString, params as CFDictionary, &value) == .success,
      let refs = value as? [AXUIElement], !refs.isEmpty, refs.count < limit else { return nil }
    var names = [String]()
    for ref in refs {
      guard !Task.isCancelled, ContinuousClock.now < deadline,
        let node = try? ElementInfo(ref), node.role == "AXLink", !node.protected else { return nil }
      let title = attribute(ref, "AXTitle") as? String ?? ""
      names.append(!title.isEmpty ? title : attribute(ref, "AXDescription") as? String ?? "")
    }
    guard let index = match(query, in: names, alternatives: alternatives) else { return nil }
    let ref = refs[index], name = names[index]
    // A browser's search and the captured tree need not agree (for example,
    // a duplicate in a sticky header). Either source can veto the match.
    let key = ControlLabel.normalized(name)
    let others = view.controls.compactMap { item -> String? in
      guard item.ref != ref, item.linkHash != nil, item.fieldName == key,
        item.webArea == region.document else { return nil }
      return item.fieldName
    }
    guard eligible(name, otherLinks: others), let box = bounds(ref), let position = position(box, in: region.area),
      let link = attribute(ref, "AXURL") as? URL, let destination = PageAddress(link),
      !page.matches(link: link.absoluteString.hashValue)
    else { return nil }
    var node = ref
    for _ in 0..<32 {
      guard let parent = elementAttribute(node, "AXParent") else { return nil }
      if parent == region.document {
        guard ContinuousClock.now < deadline, DocumentReadback(view) == region, !Task.isCancelled else { return nil }
        return Self(page: page, document: region.document, ref: ref, name: name,
          query: query, alternatives: alternatives, destination: destination,
          position: position, viewport: region.area)
      }
      guard let data = try? ElementInfo(parent), !data.protected, !ControlLabel.field(data.role),
        data.role != "AXWebArea", data.subrole != "AXApplicationDialog",
        data.subrole != "AXApplicationAlertDialog" else { return nil }
      node = parent
    }
    return nil
  }

  @MainActor func matches(_ view: Frame, at expected: Position) -> Bool {
    guard view.pageIdentity == page, view.document == document,
      let current = Self.find(query, alternatives: alternatives, in: view),
      current.name == name, current.ref == ref, current.position == expected,
      current.destination == destination,
      Self.compatible(viewport, current.viewport, at: expected) else { return false }
    if expected == .visible {
      guard let control = Control(ref), control.webArea == document, view.canReference(control),
        visibleLabel(ref, in: control.rect) != nil else { return false }
    }
    return true
  }
}

@_spi(Raystep) extension Frame {
  /// Resolve only in a newly shared view. A replacement with identical text
  /// must never inherit the action of the link we scrolled to.
  @MainActor public func revealedLinkIndex(in next: Frame) -> Int? {
    guard let (link, _) = linkReveal, next.captured > captured, identity == next.identity,
      masks == next.masks, maskMargin == next.maskMargin, link.matches(next, at: .visible),
      let current = Control(link.ref),
      let index = next.controls.firstIndex(where: { $0.ref == link.ref }),
      next.controls[index].same(as: current) else { return nil }
    return index
  }

  /// Prepare an ordinary checked scroll. Never reveal an offscreen name or
  /// return a press target. The caller must inspect the resulting shared view.
  @MainActor public func scrollToLink(
    named name: String, alternatives: [String] = []
  ) -> (step: Step, frame: Frame)? {
    guard let match = PageLookup.find(name, alternatives: alternatives, in: self),
      match.position != .visible,
      let area = DocumentReadback(self)?.area else { return nil }
    var actions: CFArray?
    guard AXUIElementCopyActionNames(match.ref, &actions) == .success,
      (actions as? [String])?.contains("AXScrollToVisible") == true else { return nil }
    let (x, y) = center(of: area)
    let dy = match.position == .below ? -400 : 400
    guard let step = try? Command.read("scroll \(x) \(y) 0 \(dy)") else { return nil }
    var frame = self
    frame.linkReveal = (match, step)
    return (step, frame)
  }
}
