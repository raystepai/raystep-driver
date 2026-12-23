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
  private enum Entry { case focus, insertion, replacement, canvas }
  private var last: (field: Control, entry: Entry)?
  var intendedEditor: AXUIElement? { last?.field.ref }
  private var webEdit: WebEdit?
  private var values = [AXUIElement: Int]()
  private var restored = [AXUIElement: (value: Int, label: Int)]()
  private var drafts = [AXUIElement: DraftField]()
  private var cell: GridCell?

  mutating func open(_ cell: GridCell, in frame: Frame) {
    self = FormEdits()
    self.cell = cell
    view = frame.identity
  }

  mutating func record(
    _ field: Control, in frame: Frame, expected: String? = nil, named: Bool = false,
    webEdit: WebEdit? = nil, canvas: Bool = false
  ) {
    guard field.formField, frame.window != nil else { return }
    if view != frame.identity {
      values.removeAll()
      restored.removeAll()
      drafts.removeAll()
    }
    view = frame.identity
    last = (field, canvas ? .canvas : expected == nil ? .focus : named ? .replacement : .insertion)
    self.webEdit = webEdit
    cell = GridCell.enclosing(field)
    if let expected {
      values[field.ref] = expected.hashValue
      restored[field.ref] = nil
      drafts[field.ref] = named ? DraftField(field, in: frame) : nil
    }
  }

  /// Keep the failed value pending for Save and Return. Only a later,
  /// independently requested field edit can leave the original value alone.
  public mutating func noteRollback(_ field: Control, in frame: Frame, expected: Int) {
    guard view == frame.identity, cell == nil, let last, last.entry == .replacement,
      last.field.ref == field.ref, last.field.label == field.label, values[field.ref] == expected,
      let original = last.field.valueHash, field.valueHash == original, original != expected,
      frame.canReference(field), field.editable, !field.keyboardOnly, !field.searchBox, !field.addressBar,
      !secure(field.ref), !CaptureScope.sensitiveLabel(field.label), !ControlLabel.protectedField(field.fieldName)
    else { return }
    restored[field.ref] = (original, field.label.hashValue)
  }

  /// A previous write in this turn or conversation can be revised only
  /// while it still belongs to the same composer and has the verified value.
  public func wrote(_ item: DraftField, in frame: Frame) throws -> Bool {
    guard view == frame.identity, let draft = drafts[item.ref] else { return false }
    guard draft == item, let expected = values[item.ref],
      frame.controls.contains(where: { $0.ref == item.ref && $0.valueHash == expected })
    else { throw Issue.editorChanged }
    return true
  }

  public func original(_ field: Control, in frame: Frame) -> AXUIElement? {
    guard field.editable, view == frame.identity, last?.entry == .replacement, let webEdit,
      webEdit.replacement(in: frame)?.ref == field.ref else { return nil }
    return webEdit.field.ref
  }

  public mutating func movedCanvas(_ step: Step, from before: Frame, to after: Frame) {
    guard step.op == .key, let key = step.text, view == before.identity, view == after.identity,
      let last, last.entry == .canvas, let old = before.canvasCell, old.editor == last.field.ref,
      let next = after.canvasCell, old.moved(to: next, key: key)
    else { return }
    values[last.field.ref] = nil
    self.last = nil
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
    if let cell, last == nil, view == frame.identity, field.valueHash == "".hashValue,
      cell.selected, GridCell.enclosing(field)?.cell == cell.cell
    { return true }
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
  public mutating func check(_ step: Step, in frame: Frame, newFill: Bool = false) throws {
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
        if correcting && field?.ref == ref { return true }
        if let prior = restored[ref] {
          return newFill && step.op == .type && step.element != nil && controls.contains {
            $0.ref == ref && $0.label.hashValue == prior.label && $0.valueHash == prior.value
              && $0.editable && frame.canReference($0) && !secure($0.ref)
          }
        }
        return controls.contains { $0.ref == ref && $0.valueHash == value }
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

    // An arrow can move just the caret. Keep the guard for outlined
    // cells until movedCanvas verifies the requested neighbour.
    if step.op == .key, let last, last.entry == .canvas, frame.canvasCell?.editor == last.field.ref,
      tab || movement || step.text == "return"
    { return }
    // In a form, Tab only changes focus. The new field can undo an earlier edit.
    if tab, let last, last.entry == .canvas {
      // The temporary editor closes on commit. Other form edits still matter.
      values[last.field.ref] = nil
      self.last = nil
    } else if cell == nil && (tab || nextField || choice) {
      last = nil
    } else if !movement && step.op != .type && !select {
      self = FormEdits()
    }
  }
}

/// A message composer has a separate delivery control. Bind draft edits
/// to the actual text field and its container, never to an app or URL.
@_spi(Raystep) public struct DraftField: Equatable {
  let ref: AXUIElement
  private let root, delivery: AXUIElement
  private let document, form: AXUIElement?
  private let name: String

  public func sharesComposer(with other: DraftField) -> Bool {
    root == other.root && delivery == other.delivery
  }

  public init?(_ field: Control, in frame: Frame) {
    guard field.editable, !field.keyboardOnly, field.writableValue, frame.canReference(field),
      frame.grid == nil, frame.canvasCell == nil, frame.editingAddress == nil,
      (field.label.hasPrefix("AXTextField ") && field.fieldName == "subject")
        || (field.label.hasPrefix("AXTextArea ") && ["body", "message", "message body"].contains(field.fieldName)),
      !secure(field.ref), let area = field.dialogAncestor ?? field.searchArea
        ?? (field.webField ? nil : frame.window)
    else { return nil }
    let buttons = frame.controls.filter {
      $0.label.hasPrefix("AXButton ") && $0.fieldName == "send"
        && frame.canReference($0) && lies($0.ref, in: area)
    }
    guard buttons.count == 1, let button = buttons.first, button.ref != field.ref else { return nil }
    root = area
    ref = field.ref
    name = field.fieldName
    delivery = button.ref
    document = field.webArea
    form = field.searchArea
  }

  /// Focusing a field can collapse a header either before or during
  /// selection. Reacquire it from a new view, never by its old coordinates.
  /// This runs only before the first text event. No retry of the selection.
  @MainActor func movedField(
    _ field: Control, in frame: Frame, on target: Target, selected: Bool
  ) async throws -> Control {
    guard document != nil, field.ref == ref, bounds(ref) != field.rect,
      frame.group(field).count == 1, field.valueHash != nil
    else { throw ViewChanged(beforeFill: true) }
    let fresh = try await target.currentState().0
    try Task.checkCancellation()
    guard fresh.identity == frame.identity, fresh.dialogOwner == frame.dialogOwner,
      fresh.keyboardFocus == ref, let next = fresh.controls.first(where: { $0.ref == ref }),
      next.focused, next.rect.size == field.rect.size, next.rect.minX == field.rect.minX,
      next.label == field.label, next.valueHash == field.valueHash, fresh.group(next).count == 1,
      DraftField(next, in: fresh) == self, plainText(next)
    else { throw ViewChanged(beforeFill: true) }
    if selected {
      guard let range = next.selectedRange, range.location == 0, range.length > 0,
        let text = attribute(ref, "AXValue") as? String, range.length == text.utf16.count
      else { throw ViewChanged(beforeFill: true) }
    }
    return next
  }

  /// A plain web paragraph may expose its text again as one static
  /// child. Reject formatting runs, links, attachments and partial values.
  public func plainText(_ field: Control) -> Bool {
    guard field.ref == ref, let text = attribute(ref, "AXValue") as? String,
      field.valueHash == text.hashValue, !CaptureScope.sensitiveLabel(text),
      let children = attribute(ref, "AXChildren") as? [AXUIElement]
    else { return false }
    if children.isEmpty { return true }
    guard document != nil, children.count == 1, var leaf = children.first else { return false }
    // A restored paragraph may be inside one anonymous block. A named
    // group, control, link or multiple runs are not a plain paragraph.
    if attribute(leaf, "AXRole") as? String == "AXGroup" {
      guard !secure(leaf), attribute(leaf, "AXSubrole") == nil,
        attribute(leaf, "AXURL") == nil,
        ["AXTitle", "AXDescription", "AXValue"].allSatisfy({
          (attribute(leaf, $0) as? String ?? "").isEmpty
        }), let nodes = attribute(leaf, "AXChildren") as? [AXUIElement],
        nodes.count == 1, let child = nodes.first
      else { return false }
      leaf = child
    }
    guard attribute(leaf, "AXRole") as? String == "AXStaticText",
      (attribute(leaf, "AXChildren") as? [AXUIElement])?.isEmpty == true,
      !secure(leaf), let value = attribute(leaf, "AXValue") as? String,
      value.utf8.elementsEqual(text.utf8) else { return false }
    return true
  }
}

extension Frame {
  /// An empty argument is never a request to erase text. Check the
  /// exact visible field and the live value without focusing or typing.
  public func verifiedBlank(_ name: String) throws -> Control {
    let label = ControlLabel.normalized(name)
    let matches = controls.filter { $0.editable && $0.fieldName == label }
    guard grid == nil, editingAddress == nil, !label.isEmpty, !name.hasPrefix("@"),
      matches.count == 1, let field = matches.first,
      canReference(field), !field.keyboardOnly, !field.addressBar, !field.searchBox,
      !CaptureScope.sensitiveLabel(field.label), !ControlLabel.protectedField(label),
      field.valueHash == "".hashValue, field.hasText(""), GridCell.enclosing(field) == nil
    else {
      throw Issue("No input sent. Couldn't verify a blank field. Leave it alone. Never fill empty text.")
    }
    return field
  }
}

/// A page can move a field into a different form or replace it with a
/// lookalike between a spoken interruption and the next tool request.
/// Keep only control references and fingerprints for that interval.
@_spi(Raystep) public struct InterruptedField {
  private let view: Frame.ViewIdentity
  private let ref: AXUIElement
  private let area: AXUIElement?
  private let label: Int
  private let value: Int?
  private let pending: Int

  public init(_ field: Control, text: String, in frame: Frame, area: AXUIElement?) {
    view = frame.identity
    ref = field.ref
    self.area = area
    label = field.fieldName.hashValue
    value = field.valueHash
    pending = ControlLabel.normalized(text).hashValue
  }

  public func check(_ field: Control, text: String, in frame: Frame) throws {
    guard ControlLabel.normalized(text).hashValue == pending else { return }
    let sameLabel = field.fieldName.hashValue == label
    guard field.ref == ref || (sameLabel && frame.identity == view) else { return }
    guard frame.identity == view, field.ref == ref, sameLabel, field.formArea == area,
      field.valueHash == value, frame.canReference(field)
    else { throw ViewChanged() }
  }
}

/// A tool can fill several fields, or skip one that's already correct.
/// Retain only fingerprints, including which other visible fields were
/// populated. A later edit can clear a value the model didn't have to type.
@_spi(Raystep) public struct LiveFields {
  // A web form can echo an edit and roll it back on a deferred validation
  // timer. Cover one upload interval before a button or a success report.
  public static let validation: Duration = .seconds(1)

  public init() {}

  public struct Change: LocalizedError {
    public init(detail: String = "Couldn't verify all requested fields.") { self.detail = detail }
    public var detail: String
    public var errorDescription: String? { detail }
  }
  private var view: Frame.ViewIdentity?
  private var values = [AXUIElement: Int]()
  private var requested = [AXUIElement: (label: Int, area: AXUIElement?, blank: Bool)]()
  public var isEmpty: Bool { values.isEmpty }

  public mutating func add(_ field: Control, value: String, in frame: Frame) {
    add(field, value: value, in: frame, area: field.formArea)
  }

  public mutating func add(_ field: Control, value: String, in frame: Frame, area: AXUIElement?) {
    if view == nil {
      view = frame.identity
      // Preserve existing values in this form, even when the model skips
      // them. A separate form or search widget can update independently.
      if !field.addressBar && !field.searchBox {
        for other in frame.controls {
          guard other.editable, other.ref != field.ref, !other.keyboardOnly, !other.addressBar,
            let hash = other.valueHash, hash != "".hashValue, frame.canReference(other),
            !other.searchBox, other.formArea == area
          else { continue }
          values[other.ref] = hash
        }
      }
    }
    requested[field.ref] = (field.label.hashValue, area, value.isEmpty)
    values[field.ref] = value.hashValue
  }

  public func check(_ frame: Frame, edits: FormEdits, reporting: Bool = false) throws {
    guard view == frame.identity else { throw Change() }
    let controls = frame.formControls
    func changed(_ field: Control) -> Change {
      guard !field.keyboardOnly, frame.canReference(field), !CaptureScope.sensitiveLabel(field.label)
      else { return Change() }
      let reason = field.valueHash == "".hashValue ? " is empty." : " changed during entry."
      return Change(detail: field.displayName + reason)
    }
    for (ref, value) in values {
      guard let field = controls.first(where: { $0.ref == ref })
        ?? controls.first(where: { edits.original($0, in: frame) == ref }),
        field.editable, field.valueHash != nil else { throw Change() }
      if reporting && (!frame.canReference(field) || CaptureScope.sensitiveLabel(field.label)
        || ControlLabel.protectedField(field.fieldName)) { throw Change() }
      if field.valueHash != value { throw changed(field) }
      if let target = requested[ref] {
        guard frame.canReference(field) || frame.searchListOwner == field.ref,
          field.label.hashValue == target.label, field.formArea == target.area,
          !target.blank || (try? frame.verifiedBlank(field.fieldName))?.ref == ref
        else { throw Change() }
      }
    }
  }

  public func noteRollback(in frame: Frame, edits: inout FormEdits) {
    guard view == frame.identity, requested.count == 1, let (ref, target) = requested.first,
      let expected = values[ref], let field = frame.controls.first(where: { $0.ref == ref }),
      field.formArea == target.area, field.label.hashValue == target.label
    else { return }
    edits.noteRollback(field, in: frame, expected: expected)
  }
}

extension Control {
  public var formArea: AXUIElement? { searchArea ?? webArea }

  public var selectedRange: CFRange? { Self.range(selection) }

  private static func range(_ selection: CFTypeRef?) -> CFRange? {
    var range = CFRange()
    guard let selection, CFGetTypeID(selection) == AXValueGetTypeID(),
      AXValueGetValue(selection as! AXValue, .cfRange, &range),
      range.location >= 0, range.length >= 0
    else { return nil }
    return range
  }

  // Read both measurements together without asking for the text itself.
  public var wholeTextVisible: Bool {
    var result: CFArray?
    let keys = ["AXVisibleCharacterRange", "AXNumberOfCharacters"] as CFArray
    guard AXUIElementCopyMultipleAttributeValues(ref, keys, [], &result) == .success,
      let values = result as? [AnyObject], values.count == 2,
      let visible = Self.range(values[0]), let count = values[1] as? Int
    else { return false }
    return visible.location == 0 && visible.length == count
  }

  // A web input used only for typing can measure zero or one point.
  public var keyboardOnly: Bool {
    (rect.width < 2 || rect.height < 2)
      && (label.hasPrefix("AXTextField ") || label.hasPrefix("AXTextArea "))
  }

  // Some canvas editors expose an empty line as a zero-width marker and a
  // newline. A key replaces the marker. AXSelectedText can be silently ignored.
  public var emptyWebLine: Bool {
    focused && !keyboardOnly
      && (label.hasPrefix("AXTextArea ") || (label.hasPrefix("AXComboBox ")
        && GridAddress(fieldName) != nil && CanvasEntry.region(self) != nil))
      && valueHash == "\u{FEFF}\n".hashValue && webField
      && selectedRange?.location == 0 && selectedRange?.length == 0
  }

  /// Some contenteditable fields expose their single empty line as a
  /// newline even before focus. Exclude rich content and input proxies.
  public func blankWebEditor(in frame: Frame) -> Bool {
    guard valueHash == "\n".hashValue, editable, !keyboardOnly, label.hasPrefix("AXTextArea "),
      frame.inActiveDialog(self), frame.unmasked(rect), webField, writableValue, hasText("\n"),
      attribute(ref, "AXNumberOfCharacters") as? Int == 1,
      let children = attribute(ref, "AXChildren") as? [AXUIElement], children.isEmpty
    else { return false }
    return true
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

// Compare the field and its contents, never page pixels. Search results
// change the screen without changing the query the person just submitted.
struct SearchSubmission: Equatable {
  let field: AXUIElement
  let value: Int
  let request: String?
}

@_spi(Raystep) public extension Issue {
  static let searchSubmitted = Issue(
    "This search was already submitted. Inspect the results. Do not submit the same query again.")
}

@_spi(Raystep) extension Frame {
  public var pairedSearchButton: Step? {
    guard let field = controls.first(where: { $0.searchBox && $0.ref == keyboardFocus }) else { return nil }
    return searchButton(for: field)
  }
  public func searchButton(for field: Control) -> Step? {
    guard let area = field.searchArea else { return nil }
    let buttons = controls.indices.filter { controls[$0].searchButton && controls[$0].searchArea == area }
    guard buttons.count == 1, let index = buttons.first else { return nil }
    return try? Step(op: .press, element: index + 1).validate()
  }

  func submission(_ step: Step, request: String?) -> SearchSubmission? {
    let field: Control
    if step == .returnKey {
      guard let focused = controls.first(where: { $0.ref == keyboardFocus && $0.searchBox })
      else { return nil }
      field = focused
    } else {
      guard step.op == .press || step.plainClick, let button = actionTarget(step),
        button.searchButton else { return nil }
      let area = button.formArea
      let fields = controls.filter { $0.searchBox && $0.formArea == area }
      guard fields.count == 1, let only = fields.first else { return nil }
      field = only
    }
    guard let value = field.valueHash, value != "".hashValue else { return nil }
    return SearchSubmission(field: field.ref, value: value, request: request)
  }
}
