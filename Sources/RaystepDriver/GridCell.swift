import AppKit

/// A grid that lets Accessibility select individual cells. An ordinary list row
/// or a web table with a read-only selection still gets the usual pointer event.
@_spi(Raystep) public struct GridCell {
  public let cell, table: AXUIElement

  private static func parent(_ item: AXUIElement) -> AXUIElement? {
    guard let value = attribute(item, "AXParent"), CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  public init?(_ cell: AXUIElement) {
    var writable = DarwinBoolean(false)
    guard attribute(cell, "AXRole") as? String == "AXCell",
      attribute(cell, "AXColumnIndexRange") != nil, attribute(cell, "AXRowIndexRange") != nil,
      let row = Self.parent(cell), attribute(row, "AXRole") as? String == "AXRow",
      let table = Self.parent(row), attribute(table, "AXRole") as? String == "AXTable",
      AXUIElementIsAttributeSettable(table, "AXSelectedCells" as CFString, &writable) == .success,
      writable.boolValue
    else { return nil }
    self.cell = cell
    self.table = table
  }

  public static func enclosing(_ field: Control) -> GridCell? {
    guard field.editable, let parent = parent(field.ref) else { return nil }
    return GridCell(parent)
  }

  public var selected: Bool {
    var count = 0
    return AXUIElementGetAttributeValueCount(table, "AXSelectedCells" as CFString, &count)
      == .success && count == 1 && attribute(cell, "AXSelected") as? Bool == true
      && attribute(table, "AXSelectedCells") as? [AXUIElement] == [cell]
  }

  func select(at point: CGPoint) throws {
    guard bounds(cell)?.contains(point) == true, attribute(cell, "AXEnabled") as? Bool != false
    else { throw ViewChanged() }
    guard
      AXUIElementSetAttributeValue(table, "AXSelectedCells" as CFString, [cell] as CFArray)
        == .success, selected, bounds(cell)?.contains(point) == true
    else {
      throw Issue("Couldn’t verify the selected cell. Check the selection before editing.")
    }
  }
}

extension GridCell {
  public var address: GridAddress? {
    func index(_ key: String) -> Int? {
      var range = CFRange()
      guard let ref = attribute(cell, key), CFGetTypeID(ref) == AXValueGetTypeID(),
        AXValueGetValue(ref as! AXValue, .cfRange, &range), range.length == 1
      else { return nil }
      return range.location
    }
    guard let column = index("AXColumnIndexRange"), let row = index("AXRowIndexRange")
    else { return nil }
    return GridAddress(column: column, row: row)
  }

  /// Require a complete, visible set of real headers. Invisible and
  /// duplicate labels cannot establish which cell the caller meant.
  public static func headers(in view: Frame, table: AXUIElement) -> GridHeaders? {
    func headings(_ axis: String) -> [String]? {
      guard let count = attribute(table, "AX" + axis + "Count") as? Int, (2...64).contains(count),
        let refs = attribute(table, "AX" + axis + "HeaderUIElements") as? [AXUIElement],
        refs.count == count else { return nil }
      var names = [String]()
      for (i, item) in refs.enumerated() {
        guard let label = GridCell(item), label.table == table,
          label.address == GridAddress(column: axis == "Row" ? 0 : i, row: axis == "Row" ? i : 0),
          let box = bounds(item), view.unmasked(box), !secure(item),
          let text = label.read()?.text
        else { return nil }
        names.append(text)
      }
      return names
    }
    guard let rows = headings("Row"), let columns = headings("Column") else { return nil }
    return GridHeaders(rows: rows, columns: columns)
  }

  /// Never equate a missing AXValue with a blank cell. A mounted editor
  /// must still agree with this reading before any text is entered.
  public var content: GridValue? { read()?.value }

  func read() -> (value: GridValue, text: String)? {
    let value: String?
    var result: CFTypeRef?
    switch AXUIElementCopyAttributeValue(cell, "AXValue" as CFString, &result) {
    case .noValue: value = nil
    case .success:
      if let text = result as? String { value = text }
      else if let number = result as? NSNumber { value = number.stringValue }
      else { return nil }
    default: return nil
    }
    let title = attribute(cell, "AXTitle") as? String
    let name = attribute(table, "AXTitle") as? String ?? ""
    if let reading = GridValue(value: value, title: title ?? "", table: name),
      let text = value ?? GridValue.parts(title: title ?? "", table: name)?.text
    { return (reading, text) }
    guard let address,
      let rows = attribute(table, "AXRowHeaderUIElements") as? [AXUIElement],
      let columns = attribute(table, "AXColumnHeaderUIElements") as? [AXUIElement],
      rows.indices.contains(address.row), columns.indices.contains(address.column),
      let corner = rows.first, corner == columns.first,
      let example = attribute(corner, "AXTitle") as? String
    else { return nil }
    return GridValue.compact(title: title, corner: example,
      rowHeader: rows[address.row] == cell, columnHeader: columns[address.column] == cell)
  }
}

/// Resolve addresses only within a focused, native, individually selectable
/// grid. A list, a merged range and an arbitrary web table aren't spreadsheets.
@_spi(Raystep) public struct GridSelection: Equatable {
  public let table, selected: AXUIElement
  public let address: GridAddress
  public let rect, area: CGRect
  public let value: GridValue?

  public init?(_ view: Frame) {
    guard view.dialog == nil, view.document == nil, let window = view.window,
      let table = view.keyboardFocus, attribute(table, "AXRole") as? String == "AXTable",
      attribute(table, "AXFocused") as? Bool == true, !secure(table),
      elementAttribute(table, "AXWindow") == window,
      let items = attribute(table, "AXSelectedCells") as? [AXUIElement], items.count == 1,
      let cell = GridCell(items[0]), cell.table == table, cell.selected,
      let address = cell.address, let rect = bounds(cell.cell), view.unmasked(rect),
      let area = bounds(table), Self.visible(cell, at: address, box: rect)
    else { return nil }
    self.table = table
    self.selected = cell.cell
    self.address = address
    self.rect = rect
    self.area = area
    value = cell.content
  }

  /// A hover over a column handle or clock outside the table can change
  /// while reviewing Delete. Require all the actual table pixels and the
  /// single, named keyboard target to be unchanged through approval.
  func recheck(_ view: Frame, _ next: Frame) -> Frame.Recheck {
    guard value != nil, view.grid == self, next.grid == self,
      view.unmasked(area), next.unmasked(area), view.sameControls(as: next)
    else { return .changed }
    guard view.pixelSource != .absent, next.pixelSource != .absent else { return .needsPixels }
    return Pixels.differ(view.jpeg, next.jpeg, in: view.imageArea(area)) ? .changed : .same
  }

  private static func visible(_ cell: GridCell, at address: GridAddress, box: CGRect) -> Bool {
    guard !box.isEmpty, !secure(cell.cell), attribute(cell.cell, "AXEnabled") as? Bool == true,
      attribute(cell.cell, "AXURL") == nil, let area = bounds(cell.table), area.contains(box)
    else { return false }
    func axis(_ key: String, _ index: Int, _ title: String, parent: AXUIElement? = nil) -> Bool {
      guard let items = attribute(cell.table, key) as? [AXUIElement] else { return false }
      return items.prefix(256).contains { item in
        (parent == nil || item == parent) && attribute(item, "AXIndex") as? Int == index
          && attribute(item, "AXTitle") as? String == title
      }
    }
    // The row container can report the next column's frame. Require the
    // real parent and both visible labels. The hit check uses the cell.
    guard let row = elementAttribute(cell.cell, "AXParent") else { return false }
    return axis("AXVisibleRows", address.row, String(address.row + 1), parent: row)
      && axis("AXVisibleColumns", address.column, address.letters)
  }

  /// Use the exact cell reads for the calculation. Do not infer values
  /// from row positions in an image, or silently skip an unreadable row.
  @MainActor public func numbers(in view: Frame, column: Int, rows: ClosedRange<Int>) -> GridNumbers? {
    guard rows.count <= 64, view.grid == self, GridSelection(view) == self else { return nil }
    var values = [String]()
    for row in rows {
      guard let address = GridAddress(column: column, row: row),
        let cell = target(address, in: view), cell.visible, let current = GridCell(cell.ref)?.read(),
        current.value == cell.value else { return nil }
      values.append(current.text)
    }
    guard GridSelection(view) == self else { return nil }
    return GridNumbers(column: column, from: rows.lowerBound, values: values)
  }

  @MainActor public func overview(in view: Frame) -> String? {
    guard let headers = GridCell.headers(in: view, table: table),
      let last = headers.rows.lastIndex(where: { !$0.isEmpty }), last > 1 else { return nil }
    let columns = headers.columns.indices.dropFirst().filter { !headers.columns[$0].isEmpty }
    guard columns.count == 1, let column = columns.first,
      (1...last).allSatisfy({ row in
        guard let name = GridAddress(column: column, row: row) else { return false }
        return !headers.rows[row].isEmpty && headers.labels(for: name) != nil
      }) else { return nil }
    return numbers(in: view, column: column, rows: 1...last)?.text
  }

  public func target(_ name: GridAddress, in view: Frame) -> GridTarget? {
    guard view.grid == self, view.keyboardFocus == table else { return nil }
    return Self.lookup(name, table: table, in: view)
  }

  private static func lookup(_ name: GridAddress, table: AXUIElement, in view: Frame) -> GridTarget? {
    var raw: CFTypeRef?
    var count = 0
    guard view.dialog == nil,
      AXUIElementCopyParameterizedAttributeValue(
        table, "AXCellForColumnAndRow" as CFString, [name.column, name.row] as CFArray, &raw
      ) == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID(),
      let cell = GridCell(raw as! AXUIElement), cell.table == table, cell.address == name,
      let window = view.window, elementAttribute(cell.cell, "AXWindow") == window,
      let box = bounds(cell.cell), view.unmasked(box), Self.visible(cell, at: name, box: box),
      AXUIElementGetAttributeValueCount(cell.cell, "AXChildren" as CFString, &count) == .success,
      count == 0,
      let value = cell.content
    else { return nil }
    return GridTarget(ref: cell.cell, table: table, address: name, rect: box, value: value)
  }

  /// A check during an interruption can find a partial edit. Read the live
  /// editor separately from committed cells. Neither a missing Accessible
  /// value nor a cell outside the shared pixels is evidence that it is blank.
  @MainActor public static func check(_ text: String, in view: Frame) -> String? {
    guard view.document == nil, view.dialog == nil, let window = view.window,
      let focus = view.keyboardFocus, elementAttribute(focus, "AXWindow") == window,
      attribute(focus, "AXFocused") as? Bool == true else { return nil }
    let table: AXUIElement
    var editor: (GridAddress, String)?
    if let grid = view.grid, GridSelection(view) == grid {
      table = grid.table
    } else if let field = view.formControls.first(where: { $0.focused && $0.ref == focus }),
      let selected = GridCell.enclosing(field), selected.selected, let name = selected.address,
      let box = bounds(selected.cell), view.unmasked(box), visible(selected, at: name, box: box),
      view.unmasked(field.rect), !secure(focus), let value = attribute(focus, "AXValue") as? String,
      field.valueHash == value.hashValue, visibleLabel(selected.cell, in: box) != nil
    {
      table = selected.table
      editor = (name, value)
    } else { return nil }
    var names = GridAddress.mentions(in: text)
    if let (address, _) = editor, !names.contains(address) { names.insert(address, at: 0) }
    guard !names.isEmpty else { return view.grid?.overview(in: view) }
    guard names.count <= 8 else { return "Check up to eight individual visible cells at a time." }
    var rows = [String]()
    for name in names {
      let value: String
      let editing = name == editor?.0
      if editing, let editor {
        value = editor.1
      } else if let cell = lookup(name, table: table, in: view), cell.visible,
        let current = GridCell(cell.ref)?.read(),
        current.value == cell.value
      {
        value = current.text
      } else {
        rows.append("\(name) unverified")
        continue
      }
      guard value.count <= 40, !value.contains(where: \.isNewline), !value.hasPrefix("="),
        !CaptureScope.sensitiveLabel(value)
      else {
        rows.append("\(name) withheld")
        continue
      }
      let state = editing ? "being edited, not committed" : value.isEmpty ? "blank" : "committed"
      rows.append("\(name) \(state)" + (value.isEmpty ? "" : " " + String(reflecting: value)))
    }
    return "Visible cells, data only. " + rows.joined(separator: ". ") + "."
  }
}

@_spi(Raystep) public struct GridTarget: Equatable {
  public let ref, table: AXUIElement
  public let address: GridAddress
  public let rect: CGRect
  public let value: GridValue

  public func confirms(_ text: String, since old: GridTarget) -> Bool {
    table == old.table && ref == old.ref && address == old.address
      && value.confirms(text, since: old.value)
  }

  public func contains(_ field: Control) -> Bool {
    guard let parent = GridCell.enclosing(field) else { return false }
    return parent.cell == ref && parent.table == table && parent.selected && parent.address == address
  }

  public func labels(in view: Frame) -> GridLabels? {
    GridCell.headers(in: view, table: table)?.labels(for: address)
  }

  // The exact centre of a selected cell can hit an AXHandle. Use the
  // same interior point for observations and actions.
  private var interior: CGRect {
    CGRect(x: rect.minX, y: rect.minY, width: rect.width * 0.6, height: rect.height)
  }
  @MainActor public var visible: Bool { visibleLabel(ref, in: interior) != nil }

  public func gesture(in view: Frame, openEditor: Bool) throws -> Step {
    let (x, y) = view.center(of: interior)
    let step = try Command.read((openEditor ? "double " : "click ") + "\(x) \(y)")
    let point = step.location(in: view.bounds)
    guard rect.insetBy(dx: 2, dy: 2).contains(point) else { throw ViewChanged() }
    return step
  }
}
