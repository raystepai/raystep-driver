import AppKit
import Carbon.HIToolbox

/// A web canvas can keep the whole blank line selected in an invisible input.
/// It opens the real editor on a single character, but echoes a longer event
/// into the invisible input without ever updating the document.
@_spi(Raystep) public struct CanvasEntry {
  let first: Step
  private let text: String
  private let application, page: AXUIElement
  private let location: Int

  static func region(_ field: Control) -> AXUIElement? {
    var node = field.ref
    for _ in 0..<12 {
      guard let parent = elementAttribute(node, "AXParent") else { return nil }
      if attribute(parent, "AXSubrole") as? String == "AXWebApplication" { return parent }
      if attribute(parent, "AXRole") as? String == "AXWebArea" { break }
      node = parent
    }
    return nil
  }

  public init?(_ step: Step, in view: Frame) {
    guard step.op == .type, step.element == nil, let value = step.text,
      let character = value.first, value.rangeOfCharacter(from: .controlCharacters) == nil,
      view.dialog == nil, let field = view.keyboardField, field.ref == view.keyboardFocus,
      field.focused, field.label == "AXTextArea ", field.rect.width <= 1,
      field.rect.height <= 1, let range = field.selectedRange, range.location == 0,
      (1...4).contains(range.length),
      field.hasText(String(repeating: "\n", count: range.length)),
      let region = Self.region(field), let document = field.webArea,
      let url = attribute(document, "AXURL") as? URL
    else { return nil }
    var start = step
    start.text = String(character)
    first = start
    text = value
    application = region
    page = document
    location = url.hashValue
  }

  /// A grid may name the temporary editor after its selection. Require an
  /// independent, unchanged selection indicator from before the first key.
  private func matches(_ editor: Control, before: Frame, after: Frame) -> Bool {
    guard editor.label.hasPrefix("AXTextArea ") else { return false }
    let name = String(editor.label.dropFirst("AXTextArea ".count))
    if name.isEmpty { return true }
    guard name.range(of: #"^[A-Z]{1,3}[1-9][0-9]{0,6}$"#, options: .regularExpression) != nil
    else { return false }
    let indicators = before.controls.filter {
      $0.label.hasPrefix("AXTextField ") && !$0.focused && $0.valueHash == name.hashValue
        && $0.webArea == page
    }
    guard indicators.count == 1, let indicator = indicators.first else { return false }
    return after.controls.contains { $0.same(as: indicator) && $0.hasText(name) }
  }

  /// A blank cell can suggest "pears" after "p", selecting only "ears".
  /// The continuation may replace that selection, never an unselected
  /// suffix or a pre-existing value. AX ranges count UTF-16 code units.
  private func openingText(_ editor: Control, before: Frame) -> String? {
    guard let prefix = first.text, let range = editor.selectedRange,
      range.location == prefix.utf16.count else { return nil }
    if range.length == 0 { return prefix }
    guard text != prefix, before.canvasCell?.blank == true, !secure(editor.ref),
      let raw = attribute(editor.ref, "AXValue") as? String, raw.hasPrefix(prefix)
    else { return nil }
    let suggested = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
    guard range.length == suggested.utf16.count - range.location,
      suggested.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return suggested
  }

  /// A web editor may acquire a trailing newline when its value bar
  /// catches up. The same named grid editor can grow to the right for
  /// the finished text or for a fully selected suggestion. Bind any
  /// remaining input to the new snapshot, including its selection.
  @MainActor private func confirmed(
    _ value: String, in field: Control, before: Frame, after: Frame, target: Target,
    allowExpansion: Bool
  ) async throws -> (Control, String, Frame)? {
    let forms = [value, value + "\n"]
    guard let initial = forms.first(where: { $0.hashValue == field.valueHash }) else { return nil }
    guard let cell = before.canvasCell else { return field.hasText(initial) ? (field, initial, after) : nil }
    guard let bar = cell.bar(for: field, in: after) else { return nil }
    if bar.valueHash == field.valueHash, field.hasText(initial), bar.hasText(initial) {
      return (field, initial, after)
    }
    try await Task.sleep(for: .milliseconds(55))
    let (latest, _) = try await target.currentState()
    guard latest.identity == after.identity, latest.dialog == nil, latest.keyboardFocus == field.ref,
      let current = latest.controls.first(where: { $0.ref == field.ref }),
      current.focused, current.label == field.label,
      current.rect == field.rect || (allowExpansion && !current.fieldName.isEmpty
        && current.rect.origin == field.rect.origin && current.rect.height == field.rect.height
        && current.rect.width > field.rect.width && latest.canReference(current)),
      CFEqual(current.selection ?? kCFNull, field.selection ?? kCFNull), current.webArea == page,
      (attribute(page, "AXURL") as? URL)?.hashValue == location,
      let updated = cell.bar(for: current, in: latest), updated.valueHash == current.valueHash,
      let final = forms.first(where: { $0.hashValue == current.valueHash }),
      current.hasText(final), updated.hasText(final)
    else { return nil }
    return (current, final, latest)
  }

  /// Bind the remaining characters to the new, visible editor in the same
  /// application. Never transfer to an existing form, a dialog or a new tab.
  @MainActor func finish(in target: Target, after view: Frame, check: () throws -> Void)
    async throws -> Control
  {
    try await Task.sleep(for: .milliseconds(35))
    let (next, _) = try await target.currentState()
    try check()
    guard next.identity == view.identity, next.dialog == nil, let front = next.window,
      let focus = next.keyboardFocus, let field = next.controls.first(where: { $0.ref == focus }),
      field.focused, !field.keyboardOnly, matches(field, before: view, after: next),
      !view.controls.contains(where: { $0.ref == focus }),
      field.webArea == page, Self.region(field) == application,
      (attribute(page, "AXURL") as? URL)?.hashValue == location,
      let opening = openingText(field, before: view),
      let (editor, _, _) = try await confirmed(
        opening, in: field, before: view, after: next, target: target, allowExpansion: opening != first.text)
    else { throw Issue.editorChanged }
    let tail = String(text.dropFirst())
    if !tail.isEmpty {
      guard let app = NSWorkspace.shared.frontmostApplication else { throw Issue.editorChanged }
      let pid = app.processIdentifier
      let owner = AXUIElementCreateApplication(pid)
      try await SkyLight.type(tail, to: pid, singleEvent: true) {
        try check()
        guard !IsSecureEventInputEnabled(), !app.isTerminated, app.isActive,
          elementAttribute(owner, "AXFocusedWindow") == front,
          elementAttribute(owner, "AXFocusedUIElement") == focus,
          let now = Control(focus), editor.same(as: now)
        else { throw Issue.editorChanged }
      }
    }
    return editor
  }

  /// A contenteditable can add a line terminator or remount as it lays out
  /// the text. Read back from the final focused editor, not a detached node.
  @MainActor func readback(_ editor: Control, in target: Target, after view: Frame) async throws
    -> (Control, String, Frame)
  {
    try await Task.sleep(for: .milliseconds(45))
    let (next, _) = try await target.currentState()
    guard next.identity == view.identity, next.dialog == nil,
      let control = next.controls.first(where: { $0.ref == next.keyboardFocus }),
      control.focused, !control.keyboardOnly, control.label == editor.label,
      control.ref == editor.ref || (editor.overlaps(control) && !control.fieldName.isEmpty),
      control.webArea == page, Self.region(control) == application,
      (attribute(page, "AXURL") as? URL)?.hashValue == location,
      matches(control, before: view, after: next),
      let range = control.selectedRange, range.length == 0, range.location == text.utf16.count,
      let result = try await confirmed(
        text, in: control, before: view, after: next, target: target, allowExpansion: true)
    else { throw Issue.entryUnconfirmed }
    return result
  }
}
