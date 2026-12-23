import AppKit
import Vision

/// Keep identity, not a screenshot or the contents of an editable field.
@_spi(Raystep) public struct ControlReference {
  public init(item: Control, identity: Frame.ViewIdentity, created: ContinuousClock.Instant, review: Bool = false) {
    self.item = item
    self.identity = identity
    self.created = created
    self.review = review
  }
  public let item: Control
  public let identity: Frame.ViewIdentity
  public let created: ContinuousClock.Instant
  public var review = false

  public func match(in frame: Frame) -> Int? {
    guard frame.identity == identity, frame.canReference(item) else { return nil }
    return frame.controls.firstIndex { item.same(as: $0) }
  }

  /// Never carry a press across a tab change, even in the same window.
  /// The live caller may offer fresh choices in the current strip instead.
  public func expiredWithTab(in frame: Frame) -> Bool {
    guard identity.window != nil, identity.window == frame.identity.window,
      identity.tab != nil, identity.tab != frame.identity.tab,
      item.label.hasPrefix("AXRadioButton "), item.webArea == nil,
      let tab = identity.tab, let strip = elementAttribute(tab, "AXParent")
    else { return false }
    return elementAttribute(item.ref, "AXParent") == strip
  }
}

@_spi(Raystep) extension Control {
  public var dialogAncestor: AXUIElement? {
    var node = ref
    for _ in 0..<24 {
      guard let parent = elementAttribute(node, "AXParent") else { break }
      let role = attribute(parent, "AXSubrole") as? String
      if role == "AXApplicationDialog" || role == "AXApplicationAlertDialog" { return parent }
      node = parent
    }
    return nil
  }

  /// Off can mean either denied or undecided. Some dialogs describe the
  /// setting in two stacked labels next to the switch. Never read an editor
  /// or walk the whole dialog for a plausible explanation.
  @MainActor public func switchExplanation(in view: Frame) -> String? {
    guard checked != nil, let dialog = view.dialog, dialog.contains(rect), view.unmasked(rect),
      let current = Control(ref), current.same(as: self),
      let row = elementAttribute(ref, "AXParent"), !secure(row),
      let children = attribute(row, "AXChildren") as? [AXUIElement],
      (2...4).contains(children.count)
    else { return nil }
    func visible(_ line: AXUIElement) -> (String, CGRect)? {
      // A line can be wrapped in a single layout group.
      var node = line
      if attribute(line, "AXRole") as? String == "AXGroup", !secure(line),
        let labels = attribute(line, "AXChildren") as? [AXUIElement], labels.count == 1
      { node = labels[0] }
      guard attribute(node, "AXRole") as? String == "AXStaticText", !secure(node),
        let box = bounds(node), !box.isEmpty, dialog.contains(box), view.unmasked(box)
      else { return nil }
      guard visibleLabel(node, in: box) != nil,
        let text = attribute(node, "AXValue") as? String, (1...120).contains(text.count),
        !text.contains(where: \.isNewline), !CaptureScope.sensitiveLabel(text)
      else { return nil }
      return (text, box)
    }
    var result: String?
    for sibling in children where sibling != ref {
      guard attribute(sibling, "AXRole") as? String == "AXGroup", !secure(sibling),
        let pair = attribute(sibling, "AXChildren") as? [AXUIElement], pair.count == 2,
        let (name, first) = visible(pair[0]), ControlLabel.normalized(name) == fieldName,
        first.minY <= rect.midY, first.maxY >= rect.midY,
        let (detail, second) = visible(pair[1]), second.minY >= first.maxY - 1,
        second.minY - first.maxY < first.height, abs(second.minX - first.minX) <= 2
      else { continue }
      guard result == nil else { return nil }
      result = detail
    }
    return result
  }
}

/// The floating call panel is excluded from shared pixels but can own the
/// system hit, even on its transparent parts. Only for reading labels, check
/// the first other window under it, then ask that app for the exact hit.
@_spi(Raystep) @MainActor public func visibleLabel(_ node: AXUIElement, in box: CGRect) -> AXUIElement? {
  func hit(_ anchor: AXUIElement) -> AXUIElement? {
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(
      anchor, Float(box.midX), Float(box.midY), &element) == .success else { return nil }
    return element
  }
  guard let top = hit(AXUIElementCreateSystemWide()) else { return nil }
  if lies(top, in: node) { return secure(top) ? nil : top }
  var pid: pid_t = 0
  guard AXUIElementGetPid(top, &pid) == .success, pid == getpid(),
    AXUIElementGetPid(node, &pid) == .success, pid > 0, pid != getpid(),
    let screen = NSScreen.screens.first
  else { return nil }
  let point = NSPoint(x: box.midX, y: screen.frame.maxY - box.midY)
  var number = 0
  for _ in 0..<4 {
    number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number)
    guard number > 0 else { return nil }
    if NSApp.window(withWindowNumber: number) != nil { continue }
    guard let window = CGWindowID(exactly: number),
      let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]],
      info.first?[kCGWindowOwnerPID as String] as? pid_t == pid,
      let local = hit(AXUIElementCreateApplication(pid)), !secure(local)
    else { return nil }
    return lies(local, in: node) ? local : nil
  }
  return nil
}

@_spi(Raystep) extension Frame {
  public func inActiveDialog(_ item: Control) -> Bool {
    guard dialog?.contains(item.rect) == true else { return false }
    return dialogOwner.map { lies(item.ref, in: $0) } ?? true
  }

  @MainActor public func alreadySelectedTab(_ item: Control) -> Bool {
    guard item.selectedTab, identity.tab == item.ref, dialog == nil, unmasked(item.rect),
      Target.frontApplication(in: self) != nil, let current = Control(item.ref)
    else { return false }
    return current.selectedTab && current.same(as: item)
  }

  /// Include the border used to mask private fields in the shared image.
  public func unmasked(_ rect: CGRect) -> Bool {
    bounds.contains(rect) && !masks.contains { $0.insetBy(dx: -maskMargin, dy: -maskMargin).intersects(rect) }
  }

  /// A dialog or a newly covered field can leave the underlying AX element intact.
  public func canReference(_ item: Control) -> Bool {
    !item.rect.isEmpty && unmasked(item.rect) && (dialog == nil || inActiveDialog(item))
  }

  static func singleBox(at point: CGPoint, among boxes: [CGRect]) -> Int? {
    let hits = boxes.indices.filter { boxes[$0].contains(point) }
    guard hits.count == 1, let index = hits.first, boxes[index].hasTargetArea else { return nil }
    return index
  }

  /// An explicit location takes precedence over the newly exposed edge.
  /// Otherwise offer one of each name before repeating a whole row of buttons.
  static func pageOrder(
    _ choices: [(String, CGRect)], in area: CGRect, near point: CGPoint?, edge: CGRectEdge? = nil
  ) -> [Int] {
    var candidates = choices.indices.filter {
      let box = choices[$0].1
      return box.hasTargetArea && area.contains(box)
    }
    if let point {
      guard point.x >= area.minX, point.x <= area.maxX,
        point.y >= area.minY, point.y <= area.maxY else { return [] }
      func distance(_ index: Int) -> CGFloat {
        let box = choices[index].1
        return hypot(box.midX - point.x, box.midY - point.y)
      }
      return candidates.sorted { distance($0) < distance($1) }
    }
    if let edge {
      func distance(_ index: Int) -> CGFloat {
        let box = choices[index].1
        switch edge {
        case .minXEdge: return box.midX - area.minX
        case .maxXEdge: return area.maxX - box.midX
        case .minYEdge: return box.midY - area.minY
        case .maxYEdge: return area.maxY - box.midY
        @unknown default: return 0
        }
      }
      candidates.sort { distance($0) < distance($1) }
    }
    var seen = Set<String>()
    let unique = candidates.filter { seen.insert(ControlLabel.normalized(choices[$0].0)).inserted }
    let first = Set(unique)
    return unique + candidates.filter { !first.contains($0) }
  }

  /// Read-only suggestions from the active document. A location changes the
  /// order of the list, never which control an action resolves to.
  @MainActor public func pageSuggestions(near point: CGPoint?, limit: Int, edge: CGRectEdge? = nil) -> [Int] {
    guard limit > 0, let page = DocumentReadback(self) else { return [] }
    let order = Self.pageOrder(controls.map { ($0.label, $0.rect) }, in: page.area, near: point, edge: edge)
    var result = [Int]()
    let deadline = ContinuousClock.now + .milliseconds(60)
    for index in order {
      if result.count == limit || ContinuousClock.now >= deadline || Task.isCancelled { break }
      let item = controls[index]
      guard canReference(item), !item.fieldName.isEmpty, !CaptureScope.sensitiveLabel(item.label),
        item.webArea == page.document, visibleLabel(item.ref, in: item.rect) != nil,
        let current = Control(item.ref), current.same(as: item)
      else { continue }
      result.append(index)
    }
    return result
  }

  /// A partial reading of control names on a dense page. A row of links
  /// can fill a short suggestion list by itself. Group verified names by
  /// position before limiting the excerpt. No action references or values.
  @MainActor public func pageLabelExcerpt(edge: CGRectEdge) -> String {
    guard edge == .minYEdge || edge == .maxYEdge,
      pixelSource != .absent, !jpeg.isEmpty, grid == nil, editingAddress == nil,
      let page = DocumentReadback(self),
      let url = attribute(page.document, "AXURL") as? URL, showsPage(url)
    else { return "" }
    let indices = pageSuggestions(near: nil, limit: 20, edge: edge)
    guard !indices.isEmpty, !Task.isCancelled, DocumentReadback(self) == page else { return "" }
    let labels = indices.compactMap { index -> (String, CGRect)? in
      let item = controls[index]
      return item.editable ? nil : (item.label, item.rect)
    }
    return DocumentText.labelExcerpt(labels, edge: edge, image: bounds, page: page.area,
      masks: masks.map { $0.insetBy(dx: -maskMargin, dy: -maskMargin) })
  }

  /// Read-only. A visual estimate may help name a control, never authorize a
  /// click. Require the system hit and the shared control to agree, including
  /// when the icon inside a button owns the accessibility hit.
  @MainActor public func referenceIndex(at point: CGPoint) -> Int? {
    guard let index = Self.singleBox(at: point, among: controls.map(\.rect)) else { return nil }
    let item = controls[index]
    guard canReference(item), !item.fieldName.isEmpty, !CaptureScope.sensitiveLabel(item.label),
      visibleLabel(item.ref, in: CGRect(origin: point, size: .zero)) != nil,
      let current = Control(item.ref), item.same(as: current)
    else { return nil }
    return index
  }

  /// A permission panel may offer a switch with just the feature's name.
  /// Require the same review as for its explicit Allow or Block buttons.
  public func permissionSwitch(_ item: Control) -> Bool {
    guard item.label.hasPrefix("AXCheckBox "), let dialog, dialog.contains(item.rect) else { return false }
    if controls.contains(where: { dialog.contains($0.rect) && Step.permissionChoice($0.label) }) {
      return true
    }
    // A native alert can show only a switch when the permission is at its
    // default. A Reset button appears only after someone changes the setting.
    guard attribute(item.ref, "AXSubrole") as? String == "AXSwitch" else { return false }
    var node = item.ref
    for _ in 0..<24 {
      guard let parent = elementAttribute(node, "AXParent") else { break }
      if attribute(parent, "AXSubrole") as? String == "AXApplicationAlertDialog" { return true }
      node = parent
    }
    return false
  }

  public struct PageLabel {
    public var title: String?
    public let rect: CGRect
  }

  public struct PageText {
    var labels = [PageLabel]()
    public var firstGap: CGFloat?
    /// Two cards in a row can have titles of different heights. Compare
    /// their tops, and never promote the second card past a missing title.
    public var ordered: [PageLabel] {
      labels.filter { $0.rect.minY < (firstGap ?? .infinity) }.sorted {
        ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX)
      }
    }
    public var settling: Bool {
      (firstGap != nil || !labels.isEmpty) && !ordered.contains { $0.title != nil }
    }
  }

  /// Read the visible document on demand. A toolbar or a long list can
  /// exhaust the normal control walk before it reaches even the first
  /// result. These labels never become additional action targets.
  @MainActor public func pageText() async -> PageText {
    guard dialog == nil, let document, let window, lies(document, in: window),
      let application, Browsers.all.contains(application) else { return PageText() }
    let deadline = ContinuousClock.now + .milliseconds(110)
    var seen = Set<AXUIElement>()
    var stack = [document]
    var page = PageText()
    while let ref = stack.popLast(), seen.count < 800, page.labels.count < 8,
      ContinuousClock.now < deadline, !Task.isCancelled
    {
      guard seen.insert(ref).inserted, let node = try? ElementInfo(ref, geometry: true),
        !node.protected, !ControlLabel.field(node.role), let box = node.rect,
        !box.isEmpty, bounds.intersects(box)
      else { continue }
      if node.role == "AXStaticText" {
        // Only recognize a disclosure. Never quote arbitrary text nodes.
        if unmasked(box), let text = attribute(ref, "AXValue") as? String,
          ["sponsored", "advertisement", "promoted", "ad"].contains(text.lowercased()),
          visibleLabel(ref, in: box) != nil
        { page.labels.append(PageLabel(rect: box)) }
        continue
      }
      if node.role != "AXHeading" {
        if !Control.pressRoles.contains(node.role) {
          stack.append(contentsOf: node.children.prefix(800 - stack.count).reversed())
        }
        continue
      }
      guard node.children.count == 1, let link = node.children.first, let item = Control(link),
        item.label.hasPrefix("AXLink "), unmasked(item.rect),
        elementAttribute(link, "AXParent") == ref
      else { continue }
      // Browsers can answer a first hit with the surrounding group while
      // computing the element at the new point. Keep retries within the
      // same read budget. A missed heading can change the order of results.
      var hit = visibleLabel(link, in: item.rect)
      for delay in [10, 25] where hit == nil {
        guard ContinuousClock.now + .milliseconds(delay) < deadline else { break }
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return PageText() }
        guard let fresh = Control(link), fresh.same(as: item),
          elementAttribute(link, "AXParent") == ref else { break }
        hit = visibleLabel(link, in: item.rect)
      }
      guard let hit else {
        page.firstGap = min(page.firstGap ?? .infinity, item.rect.minY)
        continue
      }
      var title = String(item.label.dropFirst("AXLink ".count))
      guard !title.isEmpty, !CaptureScope.sensitiveLabel(title) else { continue }
      // Some links append metadata such as duration to the visible title.
      // Only shorten the already shared label. Never disclose unrelated help.
      let visible = attribute(hit, "AXRole") as? String == "AXStaticText"
        ? attribute(hit, "AXValue") as? String : nil
      if let prefix = (visible ?? attribute(item.ref, "AXHelp") as? String)?
        .split(whereSeparator: \.isWhitespace).joined(separator: " "),
        !prefix.isEmpty, title.hasPrefix(prefix + " ") { title = prefix }
      page.labels.append(PageLabel(title: title, rect: item.rect))
    }
    return page
  }

  /// Read only the redacted image already shared with the live model.
  public func visibleLines() async throws -> [VNRecognizedText] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(data: jpeg).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first }
  }

  /// Only exact, unique text is usable. Vision reports a normalized rectangle.
  public func labelBox(_ text: String) async throws -> CGRect {
    let lines = try await visibleLines()
    let matches = lines.filter { $0.string.caseInsensitiveCompare(text) == .orderedSame }
    guard matches.count == 1, let line = matches.first, line.confidence > 0,
      let box = try line.boundingBox(for: line.string.startIndex..<line.string.endIndex)?
        .boundingBox
    else { throw Issue("No unique readable label.") }
    return box
  }

  public func recognize(_ text: String) async throws -> Step {
    let box = try await labelBox(text)
    let x = Int(1000 * box.midX)
    let y = Int(1000 * (1 - box.midY))
    var step = try Command.read("click \(x) \(y)")
    step.text = text
    return step
  }
}
