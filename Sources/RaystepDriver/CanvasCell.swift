import AppKit

/// A drawn grid can expose a selection and a value bar without exposing
/// individual cells. The hidden keyboard input alone has no cell value.
@_spi(Raystep) public struct CanvasCell: Equatable {
  public let address: GridAddress
  public let editor: AXUIElement?
  public let region: AXUIElement
  public let box: CGRect
  public let indicator, value: Control
  public let blank: Bool
  private let location: Int?

  public static func == (lhs: CanvasCell, rhs: CanvasCell) -> Bool {
    lhs.address == rhs.address && lhs.region == rhs.region && lhs.editor == rhs.editor
      && lhs.box == rhs.box && lhs.blank == rhs.blank && lhs.location == rhs.location
      && lhs.indicator.same(as: rhs.indicator) && lhs.value.same(as: rhs.value)
  }

  /// Find the same cell's value bar while its editor has focus.
  public func bar(for control: Control, in view: Frame) -> Control? {
    guard let next = view.canvasCell, next.editor == control.ref, region == next.region,
      address == next.address, box == next.box, location == next.location, indicator.same(as: next.indicator),
      value.ref == next.value.ref, value.rect == next.value.rect
    else { return nil }
    return next.value
  }

  /// A document or a clipped input can own focus without being a safe
  /// keyboard destination. Open only the outlined blank cell under the pointer.
  public func opening(in view: Frame) throws -> Step {
    let (x, y) = view.center(of: box)
    let step = try Command.read("double \(x) \(y)")
    let point = step.location(in: view.bounds)
    guard blank, location != nil, self == view.canvasCell, view.keyboardField == nil,
      !view.controls.contains(where: { $0.rect.contains(point) }), box.insetBy(dx: 3, dy: 3).contains(point)
    else { throw ViewChanged() }
    return step
  }

  public func ownsSurface(_ hit: AXUIElement) -> Bool {
    guard let rect = bounds(hit), rect.contains(box.insetBy(dx: 2, dy: 2)),
      attribute(hit, "AXRole") as? String == "AXGroup", lies(hit, in: region),
      let page = indicator.webArea, let url = attribute(page, "AXURL") as? URL,
      url.hashValue == location, indicator.hasText(address.description),
      value.hasText("\n"), Control(value.ref).map({ value.same(as: $0) }) == true
    else { return false }
    return true
  }

  /// Both the in-place editor and the value bar must be empty before
  /// transferring a request from the original selection to a new editor.
  public func opened(in view: Frame) -> Control? {
    guard blank, let field = view.controls.first(where: { $0.ref == view.keyboardFocus }),
      field.emptyWebLine, field.hasText("\u{FEFF}\n"),
      let bar = bar(for: field, in: view), bar.hasText("\u{FEFF}\n")
    else { return nil }
    return field
  }

  /// The caret can reach the end before the editor exposes its final
  /// line terminator. Re-read only if the same editor still owns that caret.
  @MainActor func readDraft(_ text: String, after original: Frame, in target: Target) async throws -> (Control, Frame) {
    let expected = text + "\n"
    for delay in [45, 160] {
      try await Task.sleep(for: .milliseconds(delay))
      let (view, _) = try await target.currentState()
      guard view.identity == original.identity, let editor, editor == view.keyboardFocus,
        let field = view.controls.first(where: { $0.ref == editor }), let bar = bar(for: field, in: view),
        field.selectedRange?.location == text.utf16.count, field.selectedRange?.length == 0
      else { break }
      // The bar can retain its empty marker until navigation. This
      // confirms the in-place draft only, never a committed value.
      if field.valueHash == expected.hashValue, field.hasText(expected),
        bar.hasText(expected) || (value.valueHash == bar.valueHash && bar.hasText("\u{FEFF}\n"))
      { return (field, view) }
    }
    throw Issue.entryUnconfirmed
  }

  public func feedback(after step: Step, from prior: CanvasCell?) -> String? {
    guard step.op == .key, let prior, prior.address == address, prior.region == region,
      ["up", "down", "left", "right", "tab", "shift+tab", "return"].contains(step.text)
    else { return nil }
    return "The selection did NOT move. The address box still reads \(address). "
      + status + " Report the actual address. Do not repeat the key."
  }

  public var status: String {
    editor == nil
      ? "Cell \(address) is selected."
      : "Cell \(address) is still being edited. The entry is uncommitted."
  }

  /// Only release the old editor after seeing the requested neighbour
  /// selected in the same grid. An arrow can also just move the caret.
  public func moved(to next: CanvasCell, key: String) -> Bool {
    guard editor != nil, next.editor == nil, region == next.region, location == next.location,
      indicator.ref == next.indicator.ref, value.ref == next.value.ref
    else { return false }
    // Adjacent outlines may share a few pixels of border. If a scroll
    // or resize moved the grid, the address alone isn't enough.
    let sameColumn = box.minX == next.box.minX && box.width == next.box.width
    let sameRow = box.minY == next.box.minY && box.height == next.box.height
    switch (next.address.column - address.column, next.address.row - address.row) {
    case (0, 1): return ["down", "return"].contains(key) && sameColumn && abs(box.maxY - next.box.minY) <= 4
    case (0, -1): return key == "up" && sameColumn && abs(box.minY - next.box.maxY) <= 4
    case (1, 0): return ["right", "tab"].contains(key) && sameRow && abs(box.maxX - next.box.minX) <= 4
    case (-1, 0): return ["left", "shift+tab"].contains(key) && sameRow && abs(box.minX - next.box.maxX) <= 4
    default: return false
    }
  }

  init?(
    in frame: Frame, focus: Control?, outlines: [[AXUIElement]], handles: [AXUIElement],
    ambiguous: inout Bool
  ) {
    guard frame.dialog == nil, frame.grid == nil, frame.window != nil,
      let document = frame.document, !outlines.isEmpty
    else { return nil }
    // The document can own focus until a visible cell is opened.
    // A page selection alone never establishes a keyboard destination.
    var application: AXUIElement?
    var editing: Control?
    if let focus {
      guard focus.ref == frame.keyboardFocus, focus.focused,
        let source = CanvasEntry.region(focus)
      else { return nil }
      application = source
      if focus.keyboardOnly || !focus.rect.intersects(frame.bounds) {
        guard ["AXTextArea ", "AXComboBox "].contains(focus.label), let selection = focus.selectedRange,
          selection.location == 0, (1...4).contains(selection.length),
          (selection.length...4).contains(where: {
            String(repeating: "\n", count: $0).hashValue == focus.valueHash
          })
        else { return nil }
      } else {
        guard GridAddress(focus.fieldName) != nil, frame.canReference(focus) else { return nil }
        editing = focus
      }
    } else {
      guard frame.keyboardFocus == document else { return nil }
    }
    let candidates = frame.controls.filter {
      $0.label == "AXTextField " && !$0.focused && $0.valueHash != nil && frame.canReference($0)
    }.compactMap { field -> (Control, GridAddress, AXUIElement)? in
      guard let name = attribute(field.ref, "AXValue") as? String, field.valueHash == name.hashValue,
        let address = GridAddress(name), name == address.description, field.webArea == document,
        let region = CanvasEntry.region(field), application == nil || region == application
      else { return nil }
      return (field, address, region)
    }
    if candidates.count > 1 { ambiguous = true }
    guard candidates.count == 1, let (indicator, address, region) = candidates.first,
      let area = bounds(region) else { return nil }
    let names = editing == nil ? [""] : ["", address.description]
    let labels = Set(names.flatMap { ["AXTextArea " + $0, "AXComboBox " + $0] })
    let bars = frame.controls.filter {
      labels.contains($0.label) && !$0.focused && $0.valueHash != nil && frame.canReference($0)
        && $0.rect.minX >= indicator.rect.maxX && $0.rect.width > indicator.rect.width
        && $0.rect.minY <= indicator.rect.midY && $0.rect.maxY >= indicator.rect.midY
        && CanvasEntry.region($0) == region
    }
    if bars.count > 1 { ambiguous = true }
    guard bars.count == 1, let value = bars.first else { return nil }
    var boxes = outlines.compactMap { edges -> CGRect? in
      guard let box = Self.outline(edges), box.minY >= value.rect.maxY,
        frame.unmasked(box), area.contains(box), lies(edges[0], in: region)
      else { return nil }
      return box
    }
    // Other viewers' cursors can draw identical outlines. While editing,
    // require the address-labelled editor inside just one outline. Otherwise
    // require one unique selection handle at the lower corner.
    if let editing {
      guard labels.contains(editing.label), !editing.fieldName.isEmpty else { return nil }
      boxes = boxes.filter { editing.rect.intersects($0.insetBy(dx: 2, dy: 2)) }
    } else if boxes.count > 1 {
      let grips = handles.compactMap { Self.handle($0, in: region, frame: frame) }
      boxes = boxes.filter { box in
        let corner = CGPoint(x: box.maxX - 1, y: box.maxY - 1)
        return grips.contains { $0.contains(corner) }
      }
    }
    guard boxes.count == 1, let box = boxes.first else {
      // Never fall back to sending a first character through a generic
      // keyboard proxy if we cannot resolve the selection.
      ambiguous = true
      return nil
    }
    self.region = region
    location = (attribute(document, "AXURL") as? URL)?.hashValue
    self.indicator = indicator
    self.value = value
    self.box = box
    self.address = address
    editor = editing?.ref
    blank = editing == nil && value.valueHash == "\n".hashValue && value.hasText("\n")
      && (attribute(value.ref, "AXChildren") as? [AXUIElement])?.isEmpty == true
  }

  private static func handle(_ item: AXUIElement, in region: AXUIElement, frame: Frame) -> CGRect? {
    func square(_ rect: CGRect) -> Bool {
      rect.width == rect.height && (4...14).contains(rect.width) && frame.unmasked(rect)
    }
    guard let rect = bounds(item), square(rect), lies(item, in: region),
      let parts = attribute(item, "AXChildren") as? [AXUIElement], parts.count == 2
    else { return nil }
    var common = rect
    for part in parts {
      guard let info = try? ElementInfo(part, geometry: true), !info.protected,
        info.role == "AXGroup", info.children.isEmpty, let area = info.rect, square(area)
      else { return nil }
      common = common.intersection(area)
    }
    return common
  }

  private static func outline(_ edges: [AXUIElement]) -> CGRect? {
    guard edges.count == 4 else { return nil }
    var lines = [CGRect]()
    for edge in edges {
      guard let info = try? ElementInfo(edge, geometry: true), info.role == "AXGroup",
        !info.protected, info.children.isEmpty, let rect = info.rect, !rect.isEmpty,
        min(rect.width, rect.height) <= 4, max(rect.width, rect.height) >= 12
      else { return nil }
      lines.append(rect)
    }
    let box = lines.reduce(CGRect.null) { $0.union($1) }
    let horizontal = lines.filter { $0.width == box.width }
    let vertical = lines.filter { $0.height == box.height }
    guard horizontal.count == 2, vertical.count == 2,
      horizontal.contains(where: { $0.minY == box.minY }),
      horizontal.contains(where: { $0.maxY == box.maxY }),
      vertical.contains(where: { $0.minX == box.minX }),
      vertical.contains(where: { $0.maxX == box.maxX })
    else { return nil }
    return box
  }
}
