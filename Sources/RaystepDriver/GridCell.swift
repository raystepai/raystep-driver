import AppKit

/// A grid that lets Accessibility select individual cells. An ordinary list row
/// or a web table with a read-only selection still gets the usual pointer event.
struct GridCell {
  let cell, table: AXUIElement

  private static func parent(_ item: AXUIElement) -> AXUIElement? {
    guard let value = attribute(item, "AXParent"), CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  init?(_ cell: AXUIElement) {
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

  static func enclosing(_ field: Control) -> GridCell? {
    guard field.editable, let parent = parent(field.ref) else { return nil }
    return GridCell(parent)
  }

  var selected: Bool {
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
