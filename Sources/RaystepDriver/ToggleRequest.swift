import AppKit

/// An explicit end state for each named switch. A press alone has no direction.
public struct ToggleRequest {
  struct Setting {
    let phrase: String
    let name: String
    let on: Bool
  }
  let settings: [Setting]
  public static let absent = Issue("No switch with that name is visible.")

  public init?(_ command: String) {
    guard command.count <= 500, !command.contains(where: \.isNewline) else { return nil }
    let text = command.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .replacing(#/^please /#, with: "").replacing(#/[.!]$/#, with: "")
    let parts = text.replacing(#/,? (?:and then|and|then) /#, with: "\n").components(separatedBy: "\n")
    var goals = [Setting]()
    for phrase in parts {
      let name: String, on: Bool
      if let m = phrase.wholeMatch(of: #/(?:turn|switch) (on|off) (.+)/#) {
        name = String(m.2)
        on = m.1 == "on"
      } else if let m = phrase.wholeMatch(of: #/(?:turn|switch) (.+) (on|off)/#) {
        name = String(m.1)
        on = m.2 == "on"
      } else if let m = phrase.wholeMatch(of: #/(enable|disable) (.+)/#) {
        name = String(m.2)
        on = m.1 == "enable"
      } else { return nil }
      guard !name.contains(#/[?,;]|\b(?:if|unless|or|not|on|off|except|until|without|instead)\b/#)
      else { return nil }
      goals.append(Setting(phrase: phrase, name: name, on: on))
    }
    settings = goals
  }

  /// Exact names only. A literal action label or a second matching control
  /// makes the request ambiguous even when only one of them has a state.
  func resolve(_ labels: [String], checked: (Int) -> Bool?) throws -> [(index: Int, on: Bool)] {
    let titles = labels.map { ControlLabel.normalized(String($0.drop(while: { $0 != " " }))) }
    var seen = Set<Int>()
    return try settings.map { setting in
      let name = setting.name.replacing(#/^the /#, with: "")
      let matches = titles.indices.filter { titles[$0] == name || titles[$0] == setting.name }
      if settings.count == 1, matches.isEmpty { throw Self.absent }
      guard matches.count == 1, let index = matches.first, !titles.contains(setting.phrase),
        labels[index].hasPrefix("AXCheckBox "), checked(index) != nil, seen.insert(index).inserted
      else { throw Issue("Each switch needs a unique visible name and a readable on or off state.") }
      return (index, setting.on)
    }
  }
}

extension Observation {
  fileprivate static let invalidSetting = Issue("Choose one named checkbox with a readable state.")

  /// Bind a requested checkbox result to this observation. A nil action means
  /// the requested value was observed, not permission to toggle again.
  public func setting(_ element: Int, checked: Bool) throws -> DriverAction? {
    guard !needsReview else { throw Issue("Review the previous input before continuing.") }
    guard let item = controls.first(where: { $0.id == element }),
      item.label.hasPrefix("AXCheckBox "), let state = item.checked
    else { throw Self.invalidSetting }
    let name = ControlLabel.normalized(item.label)
    guard name.contains(" "),
      !controls.contains(where: { $0.id != element && ControlLabel.normalized($0.label) == name })
    else { throw Self.invalidSetting }
    guard state != checked else { return nil }
    return try DriverAction(toggle: element, checked: checked, on: view)
  }

  /// Plan one change against this observation. Verify the result and observe
  /// again before continuing. Never retry a sent_unconfirmed input.
  public func nextToggle(for request: ToggleRequest) throws -> DriverAction? {
    guard !needsReview else { throw Issue("Review the previous input before continuing.") }
    let goals = try request.resolve(controls.map(\.label)) { controls[$0].checked }
    guard let next = goals.first(where: { controls[$0.index].checked != $0.on }) else { return nil }
    return try setting(controls[next.index].id, checked: next.on)
  }
}

@_spi(Raystep) extension ToggleRequest {
  /// A voice tool can pass only the label. Bind its proposed press back to
  /// the user's direction, even when several settings were named.
  public func desiredState(for item: Control, in frame: Frame) throws -> Bool {
    let goals = try resolve(frame.controls.map(\.label)) { frame.controls[$0].checked }
    guard let goal = goals.first(where: { frame.controls[$0.index].ref == item.ref }) else {
      throw Issue("That switch was not requested.")
    }
    return goal.on
  }

  /// Keep every switch tied to the same control in the original document.
  /// The host supplies normal per-step policy, review and checked dispatch.
  @MainActor public func apply(
    in start: Frame, press: (Step, Frame, Bool) async throws -> Frame
  ) async throws -> String {
    func resolveFrame(_ frame: Frame) throws -> [(index: Int, on: Bool)] {
      try resolve(frame.controls.map(\.label)) { frame.controls[$0].checked }
    }
    var goals = try resolveFrame(start)
    let original = goals.map { start.controls[$0.index] }
    let parents = original.map(\.formArea)
    var expected = original.map(\.checked)
    let changes = goals.indices.filter { goals[$0].on != expected[$0] }
    func confirm(_ frame: Frame) throws {
      try Task.checkCancellation()
      guard start.identity == frame.identity, start.dialogOwner == frame.dialogOwner else {
        throw ViewChanged()
      }
      goals = try resolveFrame(frame)
      for i in goals.indices {
        let control = frame.controls[goals[i].index]
        guard control.ref == original[i].ref, control.label == original[i].label,
          control.rect == original[i].rect, control.formArea == parents[i],
          frame.canReference(control), control.checked == expected[i],
          let now = Control(control.ref), control.same(as: now)
        else { throw ViewChanged() }
      }
    }
    try confirm(start)
    var frame = start
    for i in changes {
      let step = try Step(op: .press, element: goals[i].index + 1, checked: goals[i].on).validate()
      let after = try await press(step, frame, i == changes.last)
      expected[i] = goals[i].on
      do {
        try confirm(after)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw Issue.checkboxUnconfirmed
      }
      frame = after
    }
    let report = goals.indices.map { i in
      original[i].fieldName + (goals[i].on ? " on" : " off")
    }
    return (changes.isEmpty ? "Settings already match. " : "Verified. ") + report.joined(separator: ", ")
  }
}

@_spi(Raystep) extension Frame {
  /// Resolve a proposed result against the live checkbox. Repeat this check on
  /// the post-review frame before dispatch. A stale observation is never a no-op.
  public func needsChange(_ step: Step) throws -> Bool {
    guard let wanted = step.checked else { return true }
    guard step.op == .press, let item = control(step), let state = item.checked,
      !item.fieldName.isEmpty, group(item).count == 1
    else { throw Observation.invalidSetting }
    guard canReference(item),
      let live = Control(item.ref), item.same(as: live)
    else { throw ViewChanged() }
    return state != wanted
  }
}
