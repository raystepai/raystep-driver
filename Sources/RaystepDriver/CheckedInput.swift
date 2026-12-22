import AppKit
import RaystepExperience

/// The host owns consent, cancellation and any application-specific access policy.
/// Native dispatch, stale-view checks and evidence are shared by all front ends.
@_spi(Raystep) @MainActor public protocol InputHost: AnyObject {
  var mode: Mode { get }
  var pointer: Bool { get }
  var bypassReview: Bool { get }
  var held: HeldInput { get }
  var lastInput: ContinuousClock.Instant? { get set }
  var viewWatch: ViewWatch? { get }
  func checkTaskAccess() throws
  func checkRecheckAccess() throws
  func current(_ frame: Frame) -> Bool
  func observeAgain() throws
  #if DEBUG
    var preapproved: Bool { get }
    var gameKeys: Set<String> { get }
    var clickGap: Duration { get }
    var trace: [String] { get set }
  #endif
}

@_spi(Raystep) public enum InputEvent {
  case dispatching, notSent, sent
  case dispatched(ContinuousClock.Instant, Frame, scrolled: Bool)
  case verified(String)
}

@_spi(Raystep) extension InputHost {
  public func performChecked(
    _ step: Step, frame: Frame, target t: Target, reviewed review: Bool,
    replacing replaceField: Bool, menu: AppMenu?, asked: ContinuousClock.Instant,
    learning: ControlMap? = nil,
    validate: (Frame) throws -> Void, update: (InputEvent) throws -> Void,
    observed: (Feed.Evidence) -> Void
  ) async throws -> String {
    let control = frame.actionTarget(step)
    #if DEBUG
      let decided = ContinuousClock.now
    #endif
    try await ExpandedAccess.ready(t, for: step, in: mode, control: control)
    #if DEBUG
      let ready = ContinuousClock.now
    #endif
    // A quick approval can arrive before a form rolls back a write or
    // changes a button. Count time spent reviewing toward the same deadline.
    let selecting =
      step.selectsFieldText(in: mode) && step.element == nil
      && control?.focused == true && control?.editable == true
    let nativeSelection = selecting && control?.webField == false
    let selected = held.selection?.target(control)
    let continuingText =
      mode == .background && step.op == .type && step.element == nil
      && !replaceField && control?.focused == true && held.selection?.isCursor == true
      && control.map { selected?.same(as: $0) == true } == true
    let boundEdit =
      !held.active
      && held.edits.canType(
        step, in: frame, mode: mode, replacing: replaceField, selected: selected)
    if !selecting, !boundEdit, Settle.applies(to: step, continuingText: continuingText),
      let lastInput
    {
      try await Task.sleep(until: lastInput + Settle.after, clock: .continuous)
    }
    if mode == .background, step.op != .type, Settle.applies(to: step) {
      let written = held.edits.written(in: frame)
      if !written.isEmpty, t.browserCovered(in: frame) {
        try await refreshCovered(written, in: t, after: lastInput)
      }
    }
    let coveredScroll =
      step.op == .scroll && mode == .background && !t.launchedInBackground
      && t.browserCovered(in: frame)
    if step.op == .scroll, mode == .background, Browsers.chromium.contains(t.bundle) {
      t.refreshAccessibility(at: step.location(in: frame.bounds))
    }
    // A stale hit test can return the entire page until the next frame.
    // Ask early, then let the normal recheck and dispatch resolve the point.
    if learning != nil, mode == .background, step.plainClick,
      control?.editable == true, control?.webField == true
    {
      t.refreshAccessibility(at: step.location(in: frame.bounds))
    }
    var fresh = try await recheck(step, planned: frame, in: t, reviewed: review)
    var scroll = step.op == .scroll ? ScrollProbe(step, in: fresh, covered: coveredScroll) : nil
    // A covered browser can return the whole document while updating its
    // hit test. If we saw no rows, give that read one more frame. No input yet.
    if coveredScroll, scroll?.trackingRows == false {
      try await Task.sleep(for: .milliseconds(32))
      fresh = try await recheck(step, planned: frame, in: t, reviewed: review)
      guard t.browserCovered(in: fresh) else { throw ViewChanged() }
      scroll = ScrollProbe(step, in: fresh, covered: true)
    }
    try validate(fresh)
    // Typing already requires the exact native element, focus, value and
    // selection in Frame.recheck, including when an empty field widens.
    if !review, bypassReview, [.click, .press].contains(step.op) {
      // Unreviewed input needs the very control it was planned on, or, for a point with no
      // control, still none. Anything else is planned again on the fresh view.
      let now = fresh.actionTarget(step)
      // A web page can rebuild its accessibility tree between the two looks, so the control is
      // matched by what it shows and where, not by its Accessibility element.
      let same = control.map { old in now.map { old.alike($0) } ?? false } ?? (now == nil)
      guard same else {
        #if DEBUG
          trace.append("  recheck: the planned control changed")
        #endif
        try observeAgain()
        throw ViewChanged()
      }
    }
    guard ![Op.hold, .release].contains(step.op) else {
      throw Issue("Use an explicit sequence to hold keys or buttons.")
    }
    #if DEBUG
      let checked = ContinuousClock.now
    #endif
    try held.edits.check(step, in: fresh)
    // Return can also submit a form. Only continue typing early if the very
    // same editor reports a newline and the cursor advanced by one.
    let paragraph: String?
    if !held.active, step.op == .key, step.text == "return",
      let control, control.focused, control.ref == fresh.keyboardFocus,
      control.label.hasPrefix("AXTextArea "), control.selection != nil, !control.usesKeyboardInput,
      mode == .background || (control.webField && !control.keyboardOnly && control.plainTextArea)
    {
      paragraph = try? control.inserting("\n")
    } else {
      paragraph = nil
    }
    let expected = try control?.expectedText(after: step, replacing: replaceField)
    let webEdit = replaceField && mode == .drive ? control.flatMap(WebEdit.init) : nil
    #if DEBUG
      if step.op == .click, clickGap > .zero { try await Task.sleep(for: clickGap) }
    #endif
    let dispatched = ContinuousClock.now
    let blankTab =
      mode == .drive && step.op == .key && step.text == "cmd+t" && fresh.chromeTab != nil
    if (step.navigationKey || scroll != nil) && !current(frame) { throw ViewChanged() }
    try update(.dispatching)
    var verified = false
    if blankTab {
      verified = try await t.newChromeTab(in: fresh, held: held) && current(fresh)
    } else {
      do {
        try await t.perform(
          step, frame: fresh, mode: mode, pointer: pointer, held: held, replaceField: replaceField,
          menu: menu, scrollProbe: scroll, intendedLink: control?.linkHash == nil ? nil : control,
          observed: { observed(.view($0)) })
      } catch let change as ViewChanged where change.beforeFill {
        // A focus check rejected this named fill before writing. Lost
        // acknowledgements and readback failures must stay non-replayable.
        try update(.notSent)
        throw change
      }
    }
    try update(.sent)
    if mode == .background, step.leftClick,
      let field = fresh.actionTarget(step), field.editable, t.browserCovered(in: fresh)
    {
      // Let the click land before refreshing. Never click again or infer focus from dispatch.
      try await Task.sleep(for: .milliseconds(35))
      t.refreshBrowserField(field)
    }
    // A confirmed selection can leave the pixels and the visible text
    // unchanged. Capture the next view now. The next edit rechecks the range.
    if step.op == .key, case .range = held.selection { observed(.readback) }
    if verified { try update(.verified(Target.tabConfirmation)) }
    #if DEBUG
      trace.append(
        "  timing: planned \(TraceClock.ms(frame.captured)) (\(frame.timing.line)) · asked "
          + "\(TraceClock.ms(asked)) · decided \(TraceClock.ms(decided)) · ready "
          + "\(TraceClock.ms(ready)) · checked \(TraceClock.ms(checked)) · sent "
          + "\(TraceClock.ms(dispatched)) · posted \(TraceClock.ms())")
    #endif
    // Typing may include a focus change and several keystrokes. Validation
    // can start as late as the final keystroke.
    if !nativeSelection { lastInput = step.op == .type ? .now : dispatched }
    if let paragraph, let control {
      // Return can submit the form or move focus. Bind only the next
      // untargeted insertion, and verify it against the next actual view.
      held.selection = .lineBreak(control, paragraph.hashValue)
    }
    try update(.dispatched(dispatched, fresh, scrolled: scroll != nil))
    if let expected, let control {
      // Native insertion is synchronous. A web field can briefly echo a write it later drops.
      let confirm = mode == .background && !continuingText && control.formField
      var matched = false
      for attempt in (continuingText ? 0 : 1)...6 {
        if attempt > 0 { try await Task.sleep(for: .milliseconds(50)) }
        try checkTaskAccess()
        guard current(fresh) else { break }
        if control.hasText(expected) {
          if confirm && !matched {
            matched = true
            continue
          }
          if continuingText {
            guard let updated = control.afterInsertion(of: step.text ?? "", expected: expected)
            else { continue }
            held.selection = .cursor(updated)
          }
          held.edits.record(
            control, in: fresh, expected: expected, named: step.element != nil, webEdit: webEdit)
          try update(.verified(control.displayName))
          observed(.readback)
          return "Verified the value in " + control.displayName + ". Nothing submitted."
        }
        matched = false
        if attempt == 2, let webEdit, let state = try? await t.currentState().0,
          current(fresh), state.identity == fresh.identity,
          let next = webEdit.replacement(in: state), next.hasText(expected)
        {
          held.edits.record(next, in: state, expected: expected, named: true, webEdit: webEdit)
          try update(.verified(next.displayName))
          observed(.readback)
          return "Verified the value in " + next.displayName + ". Nothing submitted."
        }
        if mode == .background, attempt == 1 || attempt == 3 { t.refreshBrowserField(control) }
      }
      if mode == .background, t.browserCovered(in: fresh) { throw Issue.coveredBrowser }
      if !secure(control.ref), let value = attribute(control.ref, "AXValue") as? String,
        value.hashValue != control.valueHash, value.contains("\u{FFFC}"),
        !expected.contains("\u{FFFC}")
      {
        throw Issue.formattedEntry
      }
      var process: pid_t = 0
      if control.focused, let window = fresh.window,
        AXUIElementGetPid(window, &process) == .success, process > 0,
        let focus = attribute(AXUIElementCreateApplication(process), "AXFocusedWindow"),
        !CFEqual(window, focus)
      {
        throw Issue.editorChanged
      }
      throw Issue.entryUnconfirmed
    }
    if step.plainClick || step.op == .press,
      let box = fresh.actionTarget(step),
      let was = box.checked ?? (learning != nil ? box.expanded : nil)
    {
      // A form can undo an optimistic change. A covered page can also
      // defer the change itself until a later timer tick.
      if mode == .background, t.fullyCovered(in: fresh), box.webArea != nil {
        try await refreshCovered([box], in: t, after: .now)
      } else {
        try await Task.sleep(until: dispatched + Settle.after, clock: .continuous)
        try checkTaskAccess()
      }
      let after = try await t.currentState().0
      try checkTaskAccess()
      if learning != nil { try validate(after) }
      // AXPress addresses the element itself. Only a previously confirmed
      // reveal can explain movement after dispatch. Point clicks stay exact.
      func matchesPosition(_ same: Control) -> Bool {
        if box.rect == same.rect { return true }
        guard step.op == .press, let number = step.element, let learning,
          fresh.learnable, after.learnable else { return false }
        return learning.confirmedReflow(
          at: number - 1, from: fresh.mapItems, to: after.mapItems,
          original: box.rect, current: same.rect)
      }
      guard current(fresh), fresh.identity == after.identity,
        let same = after.controls.first(where: { CFEqual(box.ref, $0.ref) }),
        box.label == same.label, let checked = same.checked ?? same.expanded,
        checked != was, matchesPosition(same)
      else {
        if box.expanded != nil { throw Issue("Couldn’t verify the disclosure change.") }
        throw Issue.checkboxUnconfirmed
      }
      let report = box.expanded != nil
        ? (checked ? "Control expanded." : "Control collapsed.")
        : (checked ? "Checkbox is checked." : "Checkbox is unchecked.")
      observed(.view(after))
      try update(.verified(report))
      return report
    }
    if let scroll {
      let report = try await verifyScroll(scroll, after: fresh, in: t) { observed(.view($0)) }
      try update(.verified(report))
      return "Verified · " + report
    }
    return verified ? Target.tabConfirmation : "Sent " + step.label
  }
  /// A covered web view may still show a value the page has already undone.
  private func refreshCovered(
    _ fields: [Control], in target: Target, after input: ContinuousClock.Instant?
  ) async throws {
    if let input {
      if !Browsers.chromium.contains(target.bundle) {
        try await Task.sleep(until: input + Settle.after + .seconds(1), clock: .continuous)
      } else if target.launchedInBackground {
        try await Task.sleep(until: input + Settle.after, clock: .continuous)
      } else {
        let wait = Settle.coveredDelay(
          uptime: ProcessInfo.processInfo.systemUptime, elapsed: ContinuousClock.now - input)
        if wait > .zero { try await Task.sleep(for: wait) }
      }
    }
    for _ in 0..<2 {
      try checkTaskAccess()
      for field in fields { target.refreshControl(field) }
      try await Task.sleep(for: .milliseconds(50))
    }
    try checkTaskAccess()
  }

  private func verifyScroll(
    _ probe: ScrollProbe, after first: Frame, in target: Target, observed: (Frame) -> Void
  )
    async throws -> String
  {
    var result = ScrollProbe.Result.unknown
    var throughBar = false
    let initial = probe.firstCheckMS
    for (attempt, delay) in [initial, 420 - initial, 150].enumerated() {
      if attempt == 2 {
        // Chrome can defer the original scroll until its window is uncovered.
        if mode == .background, target.browserCovered(in: first) { throw Issue.coveredBrowser }
        // An app behind another can drop the wheel event. Once it has had time to land, move
        // the pane's scroll bar the same distance instead, then look once more.
        guard result == .stationary, mode == .background, probe.moveScrollBar() else { break }
        throughBar = true
      }
      try await Task.sleep(for: .milliseconds(delay))
      try checkTaskAccess()
      let changed = Issue("Scroll sent. The view changed before movement could be checked.")
      guard current(first),
        let movement = try? await probe.movement(from: first, in: target, observed: observed)
      else {
        try Task.checkCancellation()
        throw changed
      }
      result = movement
      try checkTaskAccess()
      guard current(first) else { throw changed }
      if result == .moved {
        return "Content moved in the requested direction"
          + (throughBar ? " through its scroll bar." : ".")
      }
    }
    throw result == .stationary ? Issue.scrollStationary : Issue.scrollUnknown
  }
}

@_spi(Raystep) extension Issue {
  public static let coveredBrowser = Issue(
    "The browser is covered. Reveal part of it and check the result before repeating the action.")
  public static let checkboxUnconfirmed = Issue(
    "Couldn’t verify the checkbox change. Check its state before continuing. Don’t toggle it again."
  )
  /// A scroll that was sent but not seen to move the content it aimed at.
  public static let scrollStationary = Issue(
    "Content didn’t move. Check the edge of the page or point inside the pane to scroll.")
  public static let scrollUnknown = Issue(
    "Scroll sent. Couldn’t verify movement in the requested direction.")
  /// Text that was sent but not seen in the field afterwards.
  public static let entryUnconfirmed = Issue(
    "Couldn’t verify the field after entry. Check the result without repeating it.")
}

@_spi(Raystep) public struct ViewChanged: LocalizedError {
  public init(
    beforeFill: Bool = false, duringDrag: Bool = false, releasedAway: Bool = false,
    check: String = ""
  ) {
    self.beforeFill = beforeFill
    self.duringDrag = duringDrag
    self.releasedAway = releasedAway
    self.check = check
  }
  public var beforeFill = false
  public var duringDrag = false
  /// A press went out and its target moved before the release, which went elsewhere.
  public var releasedAway = false
  /// Which check found the change, for traces.
  public var check = ""
  public var errorDescription: String? {
    duringDrag
      ? "Drag interrupted. Check the result before continuing."
      : releasedAway
        ? "The target moved as the click arrived, so Raystep let go away from it. Check the result."
        : "The target changed. No input sent."
  }
}

extension Control {
  /// A mixed or unreadable state can't establish a binary change.
  public var checked: Bool? {
    guard label.hasPrefix("AXCheckBox "), let choice, choice == 0 || choice == 1 else { return nil }
    return choice == 1
  }
}
