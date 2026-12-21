import AppKit

/// Decisions never travel over the agent connection. A nonactivating panel
/// lets the user review a step without stealing the editor's keyboard focus.
@MainActor final class LocalReview: NSObject {
  private let panel = NSPanel(
    contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
    backing: .buffered, defer: false)
  private let windows = NSPopUpButton()
  private let access = NSPopUpButton()
  private var answer: CheckedContinuation<Bool, Never>?
  private var timeout: Task<Void, Never>?
  private var deadline = ContinuousClock.now
  private var escape: Any?
  private var localEscape: Any?
  var onStop: (() -> Void)?
  var onResume: (() -> Void)?

  override init() {
    super.init()
    panel.title = "Raystep Driver"
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if event.keyCode == 53 { self?.stop() }
    }
    localEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if event.keyCode == 53 { self?.stop() }
      return event
    }
  }

  private func show(
    _ title: String, _ message: String, extra: [NSView] = [],
    allow: String? = nil, resume: Bool = false
  ) {
    let heading = NSTextField(wrappingLabelWithString: title)
    heading.font = .boldSystemFont(ofSize: 15)
    let detail = NSTextField(wrappingLabelWithString: message)
    detail.maximumNumberOfLines = 0
    let buttons = NSStackView()
    buttons.addArrangedSubview(
      NSButton(title: "Stop sharing", target: self, action: #selector(stop)))
    if let allow {
      buttons.addArrangedSubview(NSButton(title: "Deny", target: self, action: #selector(deny)))
      buttons.addArrangedSubview(NSButton(title: allow, target: self, action: #selector(approve)))
    } else if resume {
      buttons.addArrangedSubview(
        NSButton(title: "I checked the result", target: self, action: #selector(checked)))
    }
    let stack = NSStackView(views: [heading, detail] + extra + [buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.edgeInsets = .init(top: 16, left: 16, bottom: 16, right: 16)
    for view in [heading, detail] + extra {
      view.widthAnchor.constraint(equalToConstant: 400).isActive = true
    }
    panel.contentView = stack
    panel.setContentSize(stack.fittingSize)
    if let screen = NSScreen.main?.visibleFrame {
      panel.setFrameTopLeftPoint(
        CGPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
    }
    panel.orderFrontRegardless()
  }

  func select(_ targets: [Target]) async -> (Target, Mode)? {
    windows.addItem(withTitle: "Choose a window…")
    for target in targets {
      windows.addItem(withTitle: "\(target.title)  ·  \(target.id)")
    }
    access.addItems(withTitles: ["Observe only", "Background", "Drive (foreground and pointer)"])
    show(
      "Share one window for up to 30 minutes",
      "The client can read visible text and request masked screenshots. It may forward them to its provider. Input needs your approval each time. Escape stops sharing.",
      extra: [windows, access], allow: "Share window")
    guard await decision(), targets.indices.contains(windows.indexOfSelectedItem - 1) else {
      return nil
    }
    let modes: [Mode] = [.preview, .background, .drive]
    return (targets[windows.indexOfSelectedItem - 1], modes[access.indexOfSelectedItem])
  }

  func review(_ action: Step, target: Target, mode: Mode, control: Control?, replacing: Bool) async
    -> Bool
  {
    let name = control.map { " · " + $0.displayName } ?? ""
    let operation = replacing ? "Replace the field with" : "Insert"
    let detail = action.op == .type ? operation + " “" + (action.text ?? "") + "”" : action.label
    show(
      "Allow one \(mode.rawValue) action?", "\(target.title)\(name)\n\n\(detail)",
      allow: "Allow once")
    return await decision()
  }

  func sharing(_ target: Target, mode: Mode, uncertain: Bool) {
    let title = mode == .preview ? "Observe only" : mode.rawValue
    show(
      title + " · " + target.title,
      uncertain
        ? "Input may have landed. Inspect the window before continuing."
        : "Sharing this window. Press Escape to stop.",
      resume: uncertain)
  }

  private func decision() async -> Bool {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        answer = continuation
        deadline = .now + .seconds(60)
        timeout = Task {
          do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
          deny()
        }
      }
    } onCancel: {
      Task { @MainActor in self.deny() }
    }
  }

  private func resolve(_ allowed: Bool) {
    timeout?.cancel()
    timeout = nil
    let pending = answer
    answer = nil
    panel.orderOut(nil)
    pending?.resume(returning: allowed && .now < deadline)
  }

  @objc private func approve() { resolve(true) }
  @objc private func deny() { resolve(false) }
  @objc private func checked() { onResume?() }
  @objc private func stop() {
    close()
    onStop?()
  }

  func close() {
    resolve(false)
    panel.contentView = nil
    windows.removeAllItems()
    if let escape { NSEvent.removeMonitor(escape) }
    if let localEscape { NSEvent.removeMonitor(localEscape) }
    escape = nil
    localEscape = nil
  }
}
