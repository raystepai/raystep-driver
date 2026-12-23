import AppKit

/// The host owns consent, cancellation and any application-specific access policy.
/// Native dispatch, stale-view checks and evidence are shared by all front ends.
@_spi(Raystep) @MainActor public protocol InputHost: AnyObject {
  var mode: Mode { get }
  var pointer: Bool { get }
  var bypassReview: Bool { get }
  /// An interrupted command must not continue into a new input session.
  var inputID: String? { get }
  var inputPaused: Bool { get }
  func waitForInput() async throws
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
  case dispatching, notSent
  case sent(Control?, Frame)
  case unverifiedEntry(partial: Bool)
  case editorVerified(Control, Frame)
  case replacementVerified(Control, Frame)
  case dispatched(ContinuousClock.Instant, Frame, scrolled: Bool)
  case verified(String)
}

@_spi(Raystep) extension InputHost {
  public func performChecked(
    _ step: Step, frame: Frame, target t: Target, reviewed review: Bool,
    replacing replaceField: Bool, menu: AppMenu?, asked: ContinuousClock.Instant,
    cell: GridTarget? = nil, validate: (Frame) throws -> Bool, update: (InputEvent) throws -> Void,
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
    // Never reuse a view from before an input interruption.
    var fresh: Frame
    repeat {
      if !held.active { try await waitForInput() }
      fresh = try await recheck(step, planned: frame, in: t, reviewed: review)
    } while !held.active && inputPaused
    if let (link, requested) = frame.linkReveal {
      guard step == requested, mode == .drive, step.op == .scroll, !held.active,
        frame.pageIdentity == fresh.pageIdentity, fresh.document == frame.document,
        frame.masks == fresh.masks, frame.maskMargin == fresh.maskMargin
      else { throw ViewChanged() }
      fresh.linkReveal = (link, requested)
    }
    var scroll = step.op == .scroll && fresh.linkReveal == nil ? ScrollProbe(step, in: fresh, covered: coveredScroll) : nil
    // A covered browser can return the whole document while updating its
    // hit test. If we saw no rows, give that read one more frame. No input yet.
    if coveredScroll, scroll?.trackingRows == false {
      try await Task.sleep(for: .milliseconds(32))
      fresh = try await recheck(step, planned: frame, in: t, reviewed: review)
      guard t.browserCovered(in: fresh) else { throw ViewChanged() }
      scroll = ScrollProbe(step, in: fresh, covered: true)
    }
    if step.hasOutcome {
      guard let before = control, let after = fresh.control(step), before.same(as: after),
        try fresh.needsChange(step)
      else { throw ViewChanged() }
    }
    let newFill = try validate(fresh)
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
    let submission = fresh.submission(step, request: inputID)
    if !review { try held.checkSubmission(submission) }
    try held.edits.check(step, in: fresh, newFill: newFill)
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
    var destination = control
    let canvas = mode == .drive && !replaceField ? CanvasEntry(step, in: fresh) : nil
    let editor = mode == .drive && step.op == .type && step.element == nil && !replaceField
      && control?.emptyWebLine == true && fresh.canvasCell?.editor == control?.ref
      ? fresh.canvasCell : nil
    let commandID = inputID
    let webEdit = replaceField && mode == .drive ? control.flatMap(WebEdit.init) : nil
    #if DEBUG
      if step.op == .click, clickGap > .zero { try await Task.sleep(for: clickGap) }
    #endif
    let dispatched = ContinuousClock.now
    let blankTab =
      mode == .drive && step.op == .key && step.text == "cmd+t" && fresh.chromeTab != nil
    try Task.checkCancellation()
    if !held.active, inputPaused { throw ViewChanged() }
    if (step.navigationKey || scroll != nil) && !current(frame) { throw ViewChanged() }
    try update(.dispatching)
    // A lost acknowledgement is not permission for a second submission.
    if ![.focus, .move, .scroll].contains(step.op) { held.submitted = submission }
    var startedCanvas = false
    var checkingEntry = false
    defer {
      if startedCanvas || checkingEntry, inputID == commandID {
        try? update(.unverifiedEntry(partial: startedCanvas))
      }
    }
    var verified = false
    if blankTab {
      verified = try await t.newChromeTab(in: fresh, held: held) && current(fresh)
    } else {
      do {
        try await t.perform(
          canvas?.first ?? step, frame: fresh, mode: mode, pointer: pointer, held: held,
          replaceField: replaceField,
          menu: menu, scrollProbe: scroll, intendedLink: control?.linkHash == nil ? nil : control,
          cell: cell, observed: { observed(.view($0)) })
        if editor != nil { startedCanvas = true }
        if let canvas {
          startedCanvas = true
          destination = try await canvas.finish(in: t, after: fresh) {
            try self.checkTaskAccess()
            guard self.current(fresh), self.inputID == commandID
            else { throw Issue.editorChanged }
          }
        }
      } catch let change as ViewChanged where change.beforeFill {
        // A focus check rejected this named fill before writing. Lost
        // acknowledgements and readback failures must stay non-replayable.
        try update(.notSent)
        throw change
      } catch let issue as Issue where issue == .editorChanged {
        checkingEntry = true
        throw issue
      }
    }
    try update(.sent(destination, fresh))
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
    if step.op == .focus, let control, let after = try? await t.currentState().0,
      fresh.identity == after.identity, fresh.document == after.document,
      after.keyboardFocus == control.ref, current(fresh), inputID == commandID
    {
      try checkTaskAccess()
      let report = "The selected control has keyboard focus."
      try update(.verified(report))
      observed(.view(after))
      return report
    }
    if let editor, let text = step.text {
      let (field, readback) = try await editor.readDraft(text, after: fresh, in: t)
      try checkTaskAccess()
      guard current(fresh), inputID == commandID else { throw Issue.entryUnconfirmed }
      startedCanvas = false
      try update(.editorVerified(field, fresh))
      held.edits.record(field, in: fresh, expected: text + "\n", canvas: true)
      try update(.verified(field.displayName))
      observed(.view(readback))
      return "Verified text in the editor for \(editor.address). It is uncommitted. "
        + "Do not retype. Tab finishes and moves right. Arrows can leave the cell in edit mode."
    }
    if let canvas, let editor = destination {
      let (control, text, readback) = try await canvas.readback(editor, in: t, after: fresh)
      try checkTaskAccess()
      guard current(fresh), inputID == commandID else { throw Issue.entryUnconfirmed }
      startedCanvas = false
      try update(.editorVerified(control, fresh))
      held.edits.record(control, in: fresh, expected: text, canvas: true)
      try update(.verified(control.displayName))
      observed(fresh.canvasCell == nil ? .readback : .view(readback))
      let next = fresh.canvasCell == nil
        ? "To move one cell right use screen op key with text tab."
        : "Use key down to finish and move down, tab for right. Do not use Return or retype."
      return "Verified text in " + control.displayName + ". It is still being edited. "
        + next + " Check the new selection before typing."
    }
    if let expected, let control = destination {
      // Native insertion is synchronous. A web field can briefly echo a write it later drops.
      checkingEntry = true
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
          // A hidden keyboard proxy can echo the exact event without changing
          // the document. Never promote that to a verified user-visible edit.
          if control.keyboardOnly {
            checkingEntry = false
            return "Text sent to the keyboard editor. Check the visible document before claiming success. Do not repeat the input."
          }
          if continuingText {
            guard let updated = control.afterInsertion(of: step.text ?? "", expected: expected)
            else { continue }
            held.selection = .cursor(updated)
          }
          held.edits.record(
            control, in: fresh, expected: expected, named: step.element != nil, webEdit: webEdit)
          checkingEntry = false
          try update(.verified(control.displayName))
          if replaceField, commandID == inputID {
            try update(.replacementVerified(control, fresh))
          }
          observed(.readback)
          return "Verified the value in " + control.displayName + ". Nothing submitted."
        }
        matched = false
        if attempt == 2, let webEdit, let state = try? await t.currentState().0,
          current(fresh), state.identity == fresh.identity,
          let next = webEdit.replacement(in: state), next.hasText(expected)
        {
          held.edits.record(next, in: state, expected: expected, named: true, webEdit: webEdit)
          checkingEntry = false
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
      let box = fresh.actionTarget(step), box.checked != nil || step.intent != nil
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
      var expected = step
      if !step.hasOutcome, let was = box.checked { expected.checked = !was }
      guard current(fresh), inputID == commandID, after.confirms(expected, on: box, after: fresh) else {
        if expected.checked != nil { throw Issue.checkboxUnconfirmed }
        throw Issue("Input sent. Could not confirm the requested state. Check it before continuing.")
      }
      let report: String
      switch expected.intent {
      case .select: report = "Option is selected."
      case .expand: report = "Control is expanded."
      case .collapse: report = "Control is collapsed."
      case nil: report = expected.checked == true ? "Checkbox is checked." : "Checkbox is unchecked."
      }
      observed(.view(after))
      try update(.verified(report))
      return report
    }
    if let (link, _) = fresh.linkReveal {
      // Movement alone cannot tell us whether the requested link arrived.
      // Never send a wheel or a press on an uncertain reveal.
      // The browser may animate the full jump. Wait on cheap geometry
      // reads before spending a capture. A rectangle is never proof alone.
      let deadline = ContinuousClock.now + .seconds(2)
      var attempts = 0
      while ContinuousClock.now < deadline, attempts < 2 {
        try await Task.sleep(for: .milliseconds(60))
        try checkTaskAccess()
        guard current(fresh), let rect = bounds(link.ref) else { throw ViewChanged() }
        guard rect.targetableLink(in: link.viewport) else { continue }
        attempts += 1
        let after = try await t.capture()
        try checkTaskAccess()
        guard current(fresh), current(after), after.pageIdentity == link.page,
          after.document == link.document, after.masks == fresh.masks,
          after.maskMargin == fresh.maskMargin else { throw ViewChanged() }
        if link.matches(after, at: .visible) {
          observed(.view(after))
          let report = "The requested link is visible after scrolling. It has not been pressed."
          try update(.verified(report))
          return "Verified · " + report
        }
      }
      throw Issue("Scroll sent. Could not verify the link in view. No press sent.")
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
