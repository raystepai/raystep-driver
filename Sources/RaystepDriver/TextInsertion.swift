import AppKit

/// Some forms mount a new editor when suggestions appear. Bind focus and readback to
/// the original document and form. This never authorises another write.
@_spi(Raystep) public struct WebEdit {
  let field: Control
  let area, document: AXUIElement
  let location: Int

  init?(_ field: Control) {
    guard field.editable, !field.keyboardOnly, !field.fieldName.isEmpty,
      let area = field.searchArea, let document = field.webArea,
      let url = attribute(document, "AXURL") as? URL
    else { return nil }
    self.field = field
    self.area = area
    self.document = document
    location = url.hashValue
  }

  func replacement(in frame: Frame) -> Control? {
    guard let focus = frame.keyboardFocus, field.ref != focus,
      !frame.controls.contains(where: { $0.ref == field.ref }),
      let next = frame.controls.first(where: { $0.ref == focus }), next.focused, next.editable,
      !secure(next.ref),
      next.fieldName == field.fieldName, field.overlaps(next),
      next.searchArea == area, next.webArea == document,
      (attribute(document, "AXURL") as? URL)?.hashValue == location
    else { return nil }
    return next
  }
}

extension Step {
  /// Selecting a word or a line can focus another field as well.
  var leftClick: Bool {
    (op == .click || op == .double) && (button ?? "left") == "left"
  }
}

/// Local evidence for consecutive edits in one view. Keep value fingerprints,
/// never the text. A named write does not move the keyboard to that field.
@_spi(Raystep) public struct FormEdits {
  private var view: Frame.ViewIdentity?
  private enum Entry { case focus, insertion, replacement }
  private var last: (field: Control, entry: Entry)?
  private var webEdit: WebEdit?
  private var values = [AXUIElement: Int]()
  private var cell: GridCell?

  mutating func open(_ cell: GridCell, in frame: Frame) {
    self = FormEdits()
    self.cell = cell
    view = frame.identity
  }

  mutating func record(
    _ field: Control, in frame: Frame, expected: String? = nil, named: Bool = false,
    webEdit: WebEdit? = nil
  ) {
    guard field.formField, frame.window != nil else { return }
    if view != frame.identity { values.removeAll() }
    view = frame.identity
    last = (field, expected == nil ? .focus : named ? .replacement : .insertion)
    self.webEdit = webEdit
    cell = GridCell.enclosing(field)
    if let expected { values[field.ref] = expected.hashValue }
  }

  public func original(_ field: Control, in frame: Frame) -> AXUIElement? {
    guard field.editable, view == frame.identity, last?.entry == .replacement, let webEdit,
      webEdit.replacement(in: frame)?.ref == field.ref else { return nil }
    return webEdit.field.ref
  }

  /// A direct focus request on an empty field, an exact selection, or
  /// another named write can proceed while the prior action settles.
  func canType(
    _ step: Step, in frame: Frame, mode: Mode, replacing: Bool, selected: Control?
  ) -> Bool {
    guard step.op == .type, let text = step.text, !text.isEmpty,
      text.rangeOfCharacter(from: .controlCharacters) == nil,
      let field = frame.actionTarget(step), field.formField, frame.window != nil
    else { return false }
    if replacing {
      return (mode == .background || selected != nil) && step.element != nil
        && view == frame.identity && last?.entry == .replacement
    }
    guard step.element == nil, field.focused, field.ref == frame.keyboardFocus,
      field.selection != nil
    else { return false }
    if let selected { return selected.same(as: field) }
    // Drive can now write directly to a visible, empty web input too.
    // A keyboard-only editor still needs the usual wait.
    guard mode == .background || (!field.keyboardOnly && field.webField) else { return false }
    return view == frame.identity && field.valueHash == "".hashValue
      && last?.entry == .focus && last?.field.ref == field.ref && last?.field.alike(field) == true
  }

  func written(in frame: Frame) -> [Control] {
    guard !values.isEmpty, view == frame.identity else { return [] }
    return frame.formControls.filter { values[$0.ref] != nil }
  }

  /// Check the whole series before the next edit or submission. A successful
  /// readback of the last write alone cannot detect a rollback of an earlier one.
  mutating func check(_ step: Step, in frame: Frame) throws {
    // Moving the pointer or scrolling through a form leaves the edits pending.
    guard let view, step.op != .scroll, step.op != .move else { return }
    let field = frame.actionTarget(step)
    let tab = step.op == .key && (step.text == "tab" || step.text == "shift+tab")
    let movement = step.op == .key && Frame.movementKeys.contains(step.text ?? "")
    let nextField = (step.leftClick || step.op == .focus) && field?.formField == true
    let choice = (step.leftClick || step.op == .press) && field?.choice != nil
    let select = step.selectsFieldText(in: .background)
    if Settle.applies(to: step) {
      guard view == frame.identity else {
        self = FormEdits()
        throw Issue.editorChanged
      }
      // A failed Save or Return must not clear its own guard. Allow a
      // correction in the exact field the user or planner has targeted.
      let correcting = nextField || (step.op == .type || select)
        && (step.element != nil || last?.entry == .focus && last?.field.ref == field?.ref)
      let controls = frame.formControls
      if let last, last.entry == .replacement, let replacement = webEdit?.replacement(in: frame),
        last.field.ref != replacement.ref, let expected = values[last.field.ref],
        replacement.valueHash == expected
      {
        values[last.field.ref] = nil
        values[replacement.ref] = expected
        self.last = (replacement, last.entry)
      }
      guard values.allSatisfy({ ref, value in
        correcting && field?.ref == ref
          || controls.contains { $0.ref == ref && $0.valueHash == value }
      }) else { throw Issue.editorChanged }

      let enter = step.op == .key && step.text == "return"
      if let cell, step.element == nil, step.op == .type || tab || select || enter {
        guard let field, frame.keyboardFocus == field.ref, cell.selected,
          GridCell.enclosing(field)?.cell == cell.cell
        else { throw Issue.editorChanged }
      }
      if let last, step.element == nil,
        step.op == .type || enter || (step.op == .key && last.entry != .replacement)
      {
        // Suggestions may mount after mouse-up. Only a newly targeted text
        // insertion may follow the same empty editor. Never transfer a key
        // such as Return, a selection, or an earlier write to another field.
        if step.op == .type, last.entry == .focus, let field, last.field.ref != field.ref, let webEdit,
          last.field.ref == webEdit.field.ref, last.field.valueHash == "".hashValue,
          field.valueHash == last.field.valueHash, field.ref == webEdit.replacement(in: frame)?.ref
        {
          return
        }
        guard frame.keyboardFocus == last.field.ref, field?.ref == last.field.ref
        else { throw Issue.editorChanged }
      }
    }

    // Tab commits a cell. Within a form it only changes focus, and the
    // new field can still undo an earlier edit.
    if cell == nil && (tab || nextField || choice) {
      last = nil
    } else if !movement && step.op != .type && !select {
      self = FormEdits()
    }
  }
}

extension Control {
  public var selectedRange: CFRange? {
    var range = CFRange()
    guard let selection, CFGetTypeID(selection) == AXValueGetTypeID(),
      AXValueGetValue(selection as! AXValue, .cfRange, &range),
      range.location >= 0, range.length >= 0
    else { return nil }
    return range
  }

  // A web input used only for typing can measure zero or one point.
  public var keyboardOnly: Bool {
    (rect.width < 2 || rect.height < 2)
      && (label.hasPrefix("AXTextField ") || label.hasPrefix("AXTextArea "))
  }

  // Some canvas editors expose an empty line as a zero-width marker and a
  // newline. A key replaces the marker. AXSelectedText can be silently ignored.
  var emptyWebLine: Bool {
    focused && !keyboardOnly && label.hasPrefix("AXTextArea ")
      && valueHash == "\u{FEFF}\n".hashValue && webField
      && selectedRange?.location == 0 && selectedRange?.length == 0
  }

  /// Rich web editors can expose plain AXValue alongside formatted children.
  /// Only rewrite a populated text area with a measurable, childless text buffer.
  public var plainTextArea: Bool {
    guard label.hasPrefix("AXTextArea "),
      let children = attribute(ref, "AXChildren") as? [AXUIElement], children.isEmpty,
      let first = Self.textBounds(of: CFRange(location: 0, length: 1), in: ref)
    else { return false }
    return !first.isEmpty
  }

  public var formField: Bool {
    guard valueHash != nil, !addressBar else { return false }
    if rect.width <= 2 || rect.height <= 2 { return keyboardOnly && focused && webField }
    // Suggestions can make a plain input an AXComboBox. Bind it to the
    // same form as the other editable fields, even when it has no popup.
    return label.hasPrefix("AXTextField ") || webField || GridCell.enclosing(self) != nil
  }

  /// Focusing a field can reveal a clear button or expand the editor. A named
  /// fill writes to the element itself. Re-read that element, never a neighbour
  /// at its old coordinates. A different label, value or location still stops it.
  func afterFocus(replacing: Bool) -> Control? {
    guard !secure(ref), let now = Control(ref), now.valueHash == valueHash,
      now.label == label, now.editable else { return nil }
    if rect == now.rect { return now }
    return replacing && !focused && now.focused && valueHash != nil && overlaps(now) ? now : nil
  }

  func overlaps(_ other: Control) -> Bool {
    !keyboardOnly && !other.keyboardOnly
      && rect.contains(CGPoint(x: other.rect.midX, y: other.rect.midY))
      && other.rect.contains(CGPoint(x: rect.midX, y: rect.midY))
  }

  public var writableValue: Bool { settable(kAXValueAttribute) }

  private func settable(_ key: String) -> Bool {
    var writable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(ref, key as CFString, &writable)
      == .success && writable.boolValue
  }

  func replaceValue(with text: String) throws {
    guard editable, !secure(ref), writableValue, let current = Control(ref), current.same(as: self)
    else { throw ViewChanged() }
    guard
      AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, text as CFString)
        == .success
    else {
      throw Issue(
        "This field does not allow a background edit. Bring it to the front and use Drive.")
    }
  }

  /// A full value write normally leaves the cursor at the end. Restore it
  /// for an edit in the middle, only on the same focused field with exactly
  /// the predicted text and no other selection change.
  @MainActor func replacePlainText(with value: String, inserting text: String, refresh: () -> Void)
    async throws
  {
    try replaceValue(with: value)
    guard value != text, let range = selectedRange else { return }
    let end = range.location + text.utf16.count
    guard end < value.utf16.count else { return }
    refresh()
    for delay in [0, 12, 24, 48, 96] {
      if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
      guard !secure(ref), let after = Control(ref), after.focused, after.rect == rect,
        after.label == label
      else { throw Issue.editorChanged }
      if after.valueHash != value.hashValue, after.valueHash == valueHash {
        if delay == 48 { refresh() }
        continue
      }
      guard after.valueHash == value.hashValue, let caret = after.selectedRange,
        caret.length == 0
      else { throw Issue.editorChanged }
      if caret.location == end { return }
      guard caret.location == value.utf16.count else { throw Issue.editorChanged }
      do {
        _ = try await after.select(CFRange(location: end, length: 0), refresh: refresh)
      } catch {
        // The text was already sent. Never treat this as a pre-dispatch failure.
        try Task.checkCancellation()
        throw Issue.editorChanged
      }
      return
    }
    throw Issue.editorChanged
  }

  @MainActor func selectAll(
    post: (@MainActor () -> Void)? = nil, refresh: () -> Void = {}
  ) async throws -> Control {
    guard editable, !secure(ref), let text = attribute(ref, "AXValue") as? String,
      text.hashValue == valueHash
    else { throw Issue("Select an editable field in the shared window first.") }
    return try await select(
      CFRange(location: 0, length: text.utf16.count), post: post, refresh: refresh)
  }

  @MainActor private func select(
    _ requested: CFRange, post: (@MainActor () -> Void)? = nil, refresh: () -> Void = {}
  ) async throws -> Control {
    var target = requested
    let failed = Issue("Couldn’t verify the text selection. Check the field before typing.")
    guard let range = AXValueCreate(.cfRange, &target) else { throw failed }
    if let post {
      post()
    } else if AXUIElementSetAttributeValue(ref, kAXSelectedTextRangeAttribute as CFString, range)
      != .success
    {
      throw failed
    }
    refresh()
    // Selection changes can arrive on the next rendering frame. Read again, never select twice.
    for delay in [0, 10, 20, 40, 80] {
      if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
      guard !secure(ref), let updated = Control(ref), updated.alike(self),
        updated.focused || !focused
      else { throw Issue.editorChanged }
      if updated.focused, let actual = updated.selection, CFEqual(actual, range) { return updated }
      if delay == 10 || delay == 40 { refresh() }
    }
    throw failed
  }

  /// A custom text area can expose text and selection ranges without supporting
  /// pointer-to-text mapping. These editors can accept a direct write and discard it.
  public var usesKeyboardInput: Bool {
    guard focused, selection != nil, valueHash != nil, label.hasPrefix("AXTextArea ") else {
      return false
    }
    var names: CFArray?
    guard AXUIElementCopyParameterizedAttributeNames(ref, &names) == .success,
      let capabilities = names as? [String], capabilities.contains("AXStringForRange"),
      capabilities.contains("AXBoundsForRange"), !capabilities.contains("AXRangeForPosition"),
      !webField
    else { return false }
    return settable(kAXSelectedTextAttribute)
  }

  public static func textBounds(of range: CFRange, in field: AXUIElement) -> CGRect? {
    var range = range
    var result: CFTypeRef?
    var rect = CGRect.zero
    guard let value = AXValueCreate(.cfRange, &range),
      AXUIElementCopyParameterizedAttributeValue(
        field, kAXBoundsForRangeParameterizedAttribute as CFString, value, &result) == .success,
      let result, CFGetTypeID(result) == AXValueGetTypeID(),
      AXValueGetValue(result as! AXValue, .cgRect, &rect)
    else { return nil }
    return rect
  }

  /// Some web inputs report offset zero for every point. Locate the click
  /// between measured caret positions on a single left-to-right line.
  /// Only return nil before dispatch, so we can never click a second time.
  @MainActor func placeWebInsertion(at point: CGPoint, refresh: () -> Void) async throws -> Control? {
    guard editable, label.hasPrefix("AXTextField "), !addressBar, !keyboardOnly,
      valueHash != "".hashValue, webField, !secure(ref), writableValue,
      settable(kAXSelectedTextRangeAttribute),
      attribute(ref, "AXSubrole") as? String != "AXSearchField",
      attribute(ref, "AXHasPopup") as? Bool != true,
      let text = attribute(ref, "AXValue") as? String, text.hashValue == valueHash,
      !text.isEmpty, text.utf16.count <= 1024,
      text.range(of: #"[\p{bc=R}\p{bc=AL}\p{Bidi_Control}]"#, options: .regularExpression) == nil
    else { return nil }
    // AX uses UTF-16. Only consider boundaries between complete characters.
    let offsets = text.indices.map { $0.utf16Offset(in: text) } + [text.utf16.count]
    func x(_ index: Int) -> CGFloat? {
      let position = CFRange(location: offsets[index], length: 0)
      guard let r = Self.textBounds(of: position, in: ref), r.width < 2,
        r.minY <= point.y, point.y < r.maxY, rect.contains(CGPoint(x: r.midX, y: point.y))
      else { return nil }
      return r.midX
    }
    var start = 0, end = offsets.count - 1
    guard var left = x(start), var right = x(end), left < right else { return nil }
    while end - start > 1, point.x > left, point.x < right {
      let middle = (start + end) / 2
      guard let split = x(middle), left < split, split < right else { return nil }
      if point.x < split { (end, right) = (middle, split) }
      else { (start, left) = (middle, split) }
    }
    let midpoint = (left + right) / 2
    // Accessibility rounds glyph coordinates. Leave ties to a real click.
    guard abs(point.x - midpoint) > 1 else { return nil }
    guard let current = Control(ref), same(as: current) else { throw ViewChanged() }
    let offset = offsets[point.x < midpoint ? start : end]
    return try await select(CFRange(location: offset, length: 0), refresh: refresh)
  }

  /// Focusing a native editor leaves its old selection in place. Resolve the click in the
  /// editor itself, using the whole character range so an emoji can't be split in two.
  func placeInsertion(at point: CGPoint) throws -> Control {
    let unavailable = Issue("Couldn’t place the cursor. Click where the text should go.")
    guard rect.contains(point), !secure(ref), bounds(ref) == rect,
      let value = attribute(ref, "AXValue") as? String, value.hashValue == valueHash
    else { throw ViewChanged() }
    var hit = CFRange(location: 0, length: 0)
    if !value.isEmpty {
      var xy = point
      var result: CFTypeRef?
      guard let input = AXValueCreate(.cgPoint, &xy),
        AXUIElementCopyParameterizedAttributeValue(
          ref, kAXRangeForPositionParameterizedAttribute as CFString, input, &result) == .success,
        let result, CFGetTypeID(result) == AXValueGetTypeID(),
        AXValueGetValue(result as! AXValue, .cfRange, &hit),
        hit.location >= 0, hit.location <= value.utf16.count, hit.length >= 0,
        hit.length <= value.utf16.count - hit.location
      else { throw unavailable }
      if hit.length > 0 {
        guard let glyph = Self.textBounds(of: hit, in: ref) else { throw unavailable }
        if point.x > glyph.midX { hit.location += hit.length }
        hit.length = 0
      }
    }
    guard let range = AXValueCreate(.cfRange, &hit),
      AXUIElementSetAttributeValue(ref, kAXSelectedTextRangeAttribute as CFString, range)
        == .success,
      let updated = Control(ref), updated.focused, updated.rect == rect,
      updated.valueHash == valueHash, let actual = updated.selection, CFEqual(actual, range)
    else { throw unavailable }
    return updated
  }

  /// An edit that landed while the user moved the cursor must not authorise the next edit.
  func afterInsertion(of text: String, expected: String) -> Control? {
    guard !secure(ref), let start = selectedRange, start.length == 0,
      let updated = Control(ref), updated.focused, updated.rect == rect,
      updated.valueHash == expected.hashValue, let end = updated.selectedRange,
      end.length == 0, end.location == start.location + text.utf16.count
    else { return nil }
    return updated
  }
}
