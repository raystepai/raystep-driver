import AppKit

/// Ask a selected app for missing controls. A native document may initially expose only
/// empty scroll bars. Request its contents before capturing the window and its keyboard focus.
/// Apps built on Chromium show Accessibility only part of themselves until an assistive app asks
/// for more. Chromium browsers list a web page's controls but silently ignore a press on them
/// until asked through `AXEnhancedUserInterface`, as VoiceOver does, and for about two seconds
/// after that (2.1 s measured with Chrome 159, both soon after launch and when idle). Electron
/// apps list almost nothing until asked through their own documented switch,
/// `AXManualAccessibility`: Postman showed 9 elements before and 45 after, GitHub Desktop 12 and
/// 46, ready within 0.1 s and 2.0 s. Raystep asks when the person chooses the view or on its
/// first capture of the app, and waits out the rest of that time only if a capture or a press
/// comes sooner. It gives the request back when it stops showing that app, so the app doesn't
/// keep building its full tree, and window managers can move and resize its windows in one step
/// again (with the request on, Chrome applied only the resize).
@_spi(Raystep) public enum ExpandedAccess {
  public static let settle: Duration = .milliseconds(2300)
  enum Kind {
    case browser, electron, document
    var attribute: CFString {
      switch self {
      case .browser, .document: return "AXEnhancedUserInterface" as CFString
      case .electron: return "AXManualAccessibility" as CFString
      }
    }
  }
  private struct Grant {
    let running: NSRunningApplication, kind: Kind, time: ContinuousClock.Instant
    /// False when something else, such as VoiceOver, had already asked.
    let ours: Bool
  }
  /// Keyed by process and launch time, since a process ID can return for a new launch.
  nonisolated(unsafe) private static var asked: [String: Grant] = [:]
  private static let lock = NSLock()

  static func chromium(of running: NSRunningApplication) -> Kind? {
    if let id = running.bundleIdentifier, Browsers.chromium.contains(id) { return .browser }
    guard let bundle = running.bundleURL else { return nil }
    let framework = bundle.appendingPathComponent(
      "Contents/Frameworks/Electron Framework.framework")
    return FileManager.default.fileExists(atPath: framework.path) ? .electron : nil
  }

  private static func emptyDocument(_ app: AXUIElement) -> Bool {
    guard let focus = attribute(app, "AXFocusedUIElement"),
      CFGetTypeID(focus) == AXUIElementGetTypeID()
    else { return false }
    let pane = focus as! AXUIElement
    var count = 0
    guard attribute(pane, "AXRole") as? String == "AXScrollArea",
      AXUIElementGetAttributeValueCount(pane, "AXContents" as CFString, &count) == .success,
      count == 0, let children = attribute(pane, "AXChildren") as? [AXUIElement],
      children.allSatisfy({ attribute($0, "AXRole") as? String == "AXScrollBar" })
    else { return false }
    return true
  }

  @discardableResult private static func grant(_ process: pid_t, document: AXUIElement? = nil)
    -> Grant?
  {
    guard let running = NSRunningApplication(processIdentifier: process) else { return nil }
    let key = "\(process)-\(running.launchDate?.timeIntervalSince1970 ?? 0)"
    lock.lock()
    defer { lock.unlock() }
    if let grant = asked[key] { return grant }
    guard
      let kind = chromium(of: running)
        ?? (document.map(emptyDocument) == true ? .document : nil)
    else { return nil }
    let app = AXUIElementCreateApplication(process)
    AXUIElementSetMessagingTimeout(app, 0.2)
    var value: CFTypeRef?
    let read = AXUIElementCopyAttributeValue(app, kind.attribute, &value)
    if kind == .document && (read != .success || value as? Bool == nil) { return nil }
    let on = value as? Bool == true
    // Some apps report an unsupported write even when the setting changed.
    // Native documents can confirm the change. Electron can keep answering false.
    if !on {
      let status = AXUIElementSetAttributeValue(app, kind.attribute, kCFBooleanTrue)
      if kind == .document, status != .success,
        attribute(app, kind.attribute as String) as? Bool != true
      {
        return nil
      }
    }
    let grant = Grant(running: running, kind: kind, time: .now, ours: !on)
    asked[key] = grant
    return grant
  }

  /// Asks for the full tree without waiting, so it is ready by the time a task starts.
  public static func request(_ process: pid_t) { grant(process) }

  /// Gives back every request Raystep made, except to the app it still shows.
  public static func release(keeping process: pid_t? = nil, documentsOnly: Bool = false) {
    lock.lock()
    defer { lock.unlock() }
    for (key, grant) in asked where grant.running.processIdentifier != process {
      if documentsOnly && grant.kind != .document { continue }
      if grant.ours, !grant.running.isTerminated {
        let app = AXUIElementCreateApplication(grant.running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        AXUIElementSetAttributeValue(app, grant.kind.attribute, kCFBooleanFalse)
      }
      asked[key] = nil
    }
  }

  /// Asks for the full tree, and for an Electron app, which lists its controls only once asked,
  /// returns when they are there. Call it before reading the controls.
  static func listed(_ process: pid_t, document: AXUIElement?) async throws {
    guard let grant = grant(process, document: document), grant.kind == .electron else { return }
    try await wait(since: grant.time)
  }

  /// Wait before the recheck, never between the recheck and input. A browser can
  /// take direct gestures and field input while it still ignores a button press.
  public static func ready(_ target: Target, for step: Step, in mode: Mode, control: Control? = nil)
    async throws
  {
    guard [Op.press, .focus].contains(step.op) || mode == .background,
      let process = target.acrossApps
        ? NSWorkspace.shared.frontmostApplication?.processIdentifier : target.pid,
      let grant = grant(process), grant.kind != .document, .now < grant.time + settle
    else { return }
    if grant.kind == .browser, mode == .background {
      switch step.op {
      case .double, .drag, .move, .right, .scroll: return
      case .click, .type, .key:
        guard let control, control.editable, control.webField else { break }
        // A direct write targets an already resolved field and checks its
        // value afterwards. It doesn't depend on focus or button readiness.
        if step.element != nil, step.op == .type, control.formField { return }
        if step.element == nil, step.op == .click || control.focused { return }
      default: break
      }
    }
    try await wait(since: grant.time)
  }

  private static func wait(since time: ContinuousClock.Instant) async throws {
    let remaining = time.advanced(by: settle) - .now
    if remaining > .zero { try await Task.sleep(for: remaining) }
  }
}

extension Target {
  /// A covered renderer can report stale focus or a partial value. Asking which
  /// element occupies the field refreshes the tree asynchronously, without input.
  /// The caller must still check the focus or value on the original field.
  public func refreshBrowserField(_ field: Control) {
    guard Browsers.chromium.contains(bundle), field.editable else { return }
    refreshControl(field)
  }

  public func refreshControl(_ field: Control) {
    guard !secure(field.ref), bounds(field.ref) == field.rect else { return }
    refreshAccessibility(at: CGPoint(x: field.rect.midX, y: field.rect.midY))
  }

  /// A covered web view can report controls from several edits ago. Give
  /// the browser a chance to update while the image is being captured.
  func primeAccessibility(in selection: Selection) {
    let area = selection.bounds
    guard !launchedInBackground, Browsers.chromium.contains(bundle), AXIsProcessTrusted(),
      selection.scope == Self.scope, selection.processes.contains(pid),
      fullyCovered(area, window: selection.followedID ?? id)
    else { return }
    refreshAccessibility(at: CGPoint(x: area.midX, y: area.midY))
  }

  public func refreshAccessibility(at point: CGPoint) {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    var hit: AXUIElement?
    AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
  }

  /// Chrome can keep receiving input while an opaque window covers it and accessibility
  /// still shows the old document. Coverage alone never proves that an action worked.
  public func browserCovered(in frame: Frame) -> Bool {
    Browsers.chromium.contains(bundle) && fullyCovered(in: frame)
  }

  public func fullyCovered(in frame: Frame) -> Bool {
    fullyCovered(frame.bounds, window: frame.followedID ?? id)
  }

  public func fullyCovered(_ bounds: CGRect, window: UInt64) -> Bool {
    guard let number = CGWindowID(exactly: window), number > 0,
      let above = CGWindowListCopyWindowInfo(
        [.optionOnScreenAboveWindow, .excludeDesktopElements], number) as? [[String: Any]]
    else { return false }
    return above.contains { info in
      guard info[kCGWindowLayer as String] as? Int == 0,
        info[kCGWindowAlpha as String] as? Double == 1,
        let box = info[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: box as CFDictionary)
      else { return false }
      return rect.contains(bounds)
    }
  }
}
