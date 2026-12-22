import AppKit
import Carbon.HIToolbox
import RaystepExperience

public struct Permissions: Encodable {
  public let accessibility: Bool
  public let screenRecording: Bool
  public init() {
    accessibility = AXIsProcessTrusted()
    screenRecording = CGPreflightScreenCaptureAccess()
  }

  func check() throws {
    guard accessibility && screenRecording else {
      throw Issue(
        "Allow Accessibility and Screen Recording for the host in System Settings, then reopen it.")
    }
    if IsSecureEventInputEnabled() { throw CaptureIssue.protectedInput }
  }
}

/// A local, single-window session. Keep this instance alive until stop().
/// Calling selectWindow presents an AppKit picker. No target, access mode or
/// approval can be supplied by the connected client.
@MainActor public final class DriverSession {
  private let host: WindowHost
  private init(_ host: WindowHost) { self.host = host }

  public static func selectWindow(learning: Bool = false) async throws -> DriverSession {
    try Permissions().check()
    let targets = try await Target.list().filter {
      !$0.acrossApps && !$0.followsApp && !Target.blocked.contains($0.bundle)
    }
    try Task.checkCancellation()
    guard !targets.isEmpty else { throw Issue("Open a window to share first.") }
    let panel = LocalReview()
    guard let (target, mode) = await panel.select(targets), !Task.isCancelled else {
      panel.close()
      throw Issue("Window sharing declined or timed out.")
    }
    return DriverSession(WindowHost(target: target, mode: mode, panel: panel, learning: learning))
  }

  public func observe(includeImage: Bool = false, seeking field: String? = nil) async throws -> Observation {
    try await ControlMap.$readsDisclosures.withValue(host.learning) {
      try await host.observe(includeImage: includeImage, seeking: field)
    }
  }

  public func act(_ action: DriverAction, on view: UUID) async -> ActionResult {
    await ControlMap.$readsDisclosures.withValue(host.learning) {
      await host.act(action, on: view)
    }
  }

  public func stop() { host.stop() }
  deinit {
    let active = host
    Task { @MainActor in active.stop() }
  }
}

@MainActor private final class WindowHost: InputHost {
  let target: Target
  let mode: Mode
  let panel: LocalReview
  let pointer = true
  let bypassReview = false
  let held = HeldInput()
  var lastInput: ContinuousClock.Instant?
  let viewWatch: ViewWatch? = nil
  #if DEBUG
    let preapproved = false
    let gameKeys = Set<String>()
    let clickGap = Duration.zero
    var trace: [String] {
      get { [] }
      set {}
    }
  #endif

  private var state = Sharing()
  private var map: ControlMap?
  var learning: Bool { map != nil }
  private var frame: Frame?
  private var observing = false
  private var pending: Task<ActionResult, Never>?
  private var expiry: Task<Void, Never>?
  private let deadline = ContinuousClock.now + .seconds(1800)

  init(target: Target, mode: Mode, panel: LocalReview, learning: Bool) {
    map = learning ? ControlMap() : nil
    self.target = target.forActions(in: mode)
    self.mode = mode
    self.panel = panel
    panel.onStop = { [weak self] in self?.stop() }
    panel.onResume = { [weak self] in
      guard let self, self.state.uncertain else { return }
      self.state.resumeAfterReview()
      self.frame = nil
      self.panel.sharing(self.target, mode: self.mode, uncertain: false)
    }
    panel.sharing(target, mode: mode, uncertain: false)
    ExpandedAccess.request(target.pid)
    expiry = Task { [weak self, deadline] in
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      self?.stop()
    }
  }

  func stop() {
    guard expiry != nil else { return }
    state.stop()
    map = nil
    frame = nil
    pending?.cancel()
    expiry?.cancel()
    expiry = nil
    held.reset()
    panel.close()
    ExpandedAccess.release()
    Task { [target] in await target.frames?.stop() }
  }

  func checkTaskAccess() throws {
    try Task.checkCancellation()
    guard !state.stopped, .now < deadline else {
      stop()
      throw Issue("Window sharing ended.")
    }
    do {
      try Permissions().check()
      guard try target.windowSelection() != nil else { throw CaptureIssue.missingView }
    } catch {
      stop()
      throw error
    }
  }

  private func checkDocument(_ frame: Frame) throws {
    let document = SharedDocument(frame)
    guard state.accept(document) else {
      stop()
      throw Issue("The shared document changed. Select the window again.")
    }
    if map != nil && (!frame.learnable || (frame.webArea != nil && document.location == nil)) {
      map = ControlMap()
    }
  }

  func checkRecheckAccess() throws { try checkTaskAccess() }
  func current(_ frame: Frame) -> Bool { !state.stopped && .now < deadline }
  func observeAgain() throws {}

  func observe(includeImage: Bool, seeking field: String?) async throws -> Observation {
    guard !observing, pending == nil else { throw Issue("A request is still in progress.") }
    observing = true
    defer { observing = false }
    frame = nil
    try checkTaskAccess()
    let captured = try await target.capture()
    try checkTaskAccess()
    try checkDocument(captured)
    let controls = captured.controls.enumerated().map { i, control in
      let (x, y) = captured.center(control)
      return Observation.Element(
        id: i + 1, label: control.label, focused: control.focused,
        editable: control.editable, checked: control.checked,
        expanded: map == nil ? nil : control.expanded, x: x, y: y)
    }
    if !state.uncertain && mode.canControl { frame = captured }
    let hint = field.flatMap { name in
      frame.flatMap { map?.reveal(name, in: $0.mapItems) }
    }
    return Observation(
      view: state.observe(), mode: mode == .preview ? "Observe" : mode.rawValue,
      controls: controls, jpeg: includeImage ? captured.jpeg : nil,
      needsReview: state.uncertain, reveal: hint.map { $0 + 1 })
  }

  func act(_ action: DriverAction, on view: UUID) async -> ActionResult {
    guard !observing, pending == nil, let plan = frame, state.begin(view) else {
      let reason =
        state.uncertain
        ? "Check the previous input on the Mac before continuing."
        : "No current observation with input permission. Observe the shared window again."
      return ActionResult(status: .notSent, reason: reason)
    }
    frame = nil
    let task = Task { await perform(action.step, plan: plan) }
    pending = task
    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    pending = nil
    if result.status == .unconfirmed, map != nil { map = ControlMap() }
    state.finish(result.status)
    if !state.stopped { panel.sharing(target, mode: mode, uncertain: state.uncertain) }
    return result
  }

  private func perform(_ step: Step, plan: Frame) async -> ActionResult {
    var status = ActionResult.Status.notSent
    var evidence = ""
    do {
      try checkTaskAccess()
      guard try step.gate(mode, pointer: pointer) == .confirm,
        step.element == nil || plan.control(step) != nil
      else { throw ViewChanged() }
      let menu = try step.menuPath.map { try AppMenu($0, frame: plan, mode: mode) }
      let replace = step.op == .type && step.element != nil
      let control = plan.actionTarget(step)
      let asked = ContinuousClock.now
      guard
        await panel.review(step, target: target, mode: mode, control: control, replacing: replace)
      else { throw Issue("The action was denied or timed out.") }
      try checkTaskAccess()
      var beforeToggle, afterToggle: Frame?
      _ = try await performChecked(
        step, frame: plan, target: target, reviewed: true, replacing: replace, menu: menu,
        asked: asked, learning: map,
        validate: { fresh in
          try checkDocument(fresh)
        },
        update: { event in
          switch event {
          case .dispatching:
            try checkTaskAccess()
            guard state.canSend else { throw CancellationError() }
            status = .unconfirmed
          case .notSent: status = .notSent
          case .sent: break
          case .dispatched(_, let fresh, _):
            if map != nil, fresh.learnable, step.plainClick || step.op == .press,
              control?.checked != nil || control?.expanded != nil {
              beforeToggle = fresh
            }
          case .verified(let report):
            status = .verified
            evidence =
              step.op == .type ? "Field value matched. Submission was not checked." : report
          }
        },
        observed: { observation in
          if beforeToggle != nil, case .view(let after) = observation { afterToggle = after }
          if step.op == .drag, case .view = observation {
            status = .verified
            evidence = "Pixels changed along the drag path."
          }
        })
      if status == .verified, let before = beforeToggle, let after = afterToggle, after.learnable,
        let control, let index = before.controls.firstIndex(where: { $0.ref == control.ref })
      {
        map?.verifiedToggle(at: index, from: before.mapItems, to: after.mapItems)
      }
      if step.op == .focus, let control, let after = try? await target.currentState().0,
        after.identity == plan.identity, after.keyboardFocus == control.ref
      {
        status = .verified
        evidence = "The selected control has keyboard focus."
      }
      if status == .unconfirmed {
        evidence = "Input was dispatched. Check its effect in the window."
      }
    } catch {
      if let issue = error as? Issue, [.noTextField, .coveredTarget].contains(issue) {
        status = .notSent
      }
      evidence =
        status == .unconfirmed
        ? "Input may have been delivered. Check the window before continuing."
        : error.localizedDescription
    }
    return ActionResult(status: status, reason: evidence)
  }
}

extension Frame {
  var learnable: Bool { window != nil && dialog == nil && masks.isEmpty }

  var mapItems: [ControlMap.Item] {
    controls.map { .init($0.label, editable: $0.editable, checked: $0.checked, expanded: $0.expanded) }
  }
}
