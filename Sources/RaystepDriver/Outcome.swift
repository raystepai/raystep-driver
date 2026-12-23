import AppKit

extension Control {
  public var selected: Bool? {
    guard label.hasPrefix("AXRadioButton ") || label.hasPrefix("AXStaticText "),
      let choice, choice == 0 || choice == 1 else { return nil }
    return choice == 1
  }

  public var expanded: Bool? {
    guard let expansion else { return nil }
    if label.hasPrefix("AXDisclosureTriangle ") { return expansion }
    // Browsers answer false even for an ordinary button. Require a declared
    // attribute. Query names only for an expansion request or exported state.
    var names: CFArray?
    guard AXUIElementCopyAttributeNames(ref, &names) == .success,
      (names as? [String])?.contains("AXExpanded") == true else { return nil }
    return expansion
  }

  func outcome(_ step: Step) -> (value: Bool, goal: Bool)? {
    step.outcome(checked: checked, selected: selected, expanded: expanded)
  }
}

extension Step {
  func outcome(checked value: Bool?, selected: Bool?, expanded: @autoclosure () -> Bool?)
    -> (value: Bool, goal: Bool)?
  {
    if let checked, let value { return (value, checked) }
    switch intent {
    case .select: return selected.map { ($0, true) }
    case .expand, .collapse: return expanded().map { ($0, intent == .expand) }
    case nil: return nil
    }
  }
}

@_spi(Raystep) extension Frame {
  static func focusMatches(_ target: AXUIElement, keyboard: AXUIElement?, editor: AXUIElement?) -> Bool {
    // A form may have redirected focus while typing. A different requested
    // editor must still go through checked focus to bind subsequent typing.
    keyboard == target && (editor == nil || editor == target)
  }

  /// Only absolute requests can be satisfied without sending an input.
  public func needsChange(_ step: Step, replacing: Bool = false, edits: FormEdits? = nil) throws -> Bool {
    if step.op == .focus || (replacing && step.op == .type) {
      guard let item = control(step), item.editable else { return true }
      guard canReference(item),
        let now = Control(item.ref), now.same(as: item) else { throw ViewChanged() }
      if step.op == .type { return !now.hasText(step.text) }
      return !now.focused
        || !Self.focusMatches(item.ref, keyboard: keyboardFocus, editor: edits?.intendedEditor)
    }
    guard step.hasOutcome else { return true }
    guard step.op == .press, let item = control(step), let state = item.outcome(step),
      !item.fieldName.isEmpty, group(item).count == 1
    else { throw Observation.invalidSetting }
    guard canReference(item), let live = Control(item.ref), item.same(as: live),
      live.outcome(step)?.value == state.value else { throw ViewChanged() }
    return state.value != state.goal
  }

  func confirms(_ step: Step, on item: Control, after previous: Frame) -> Bool {
    guard let same = controls.first(where: { $0.ref == item.ref }),
      same.label == item.label, same.rect == item.rect,
      canReference(same), dialogOwner == previous.dialogOwner,
      let result = same.outcome(step), result.value == result.goal
    else { return false }
    if identity == previous.identity { return document == previous.document }
    // Selecting a native tab changes exactly the tab part of view identity.
    return step.intent == .select && same.selectedTab && identity.tab == item.ref
      && window != nil && window == previous.window && bounds == previous.bounds
      && followedID == previous.followedID
  }
}
