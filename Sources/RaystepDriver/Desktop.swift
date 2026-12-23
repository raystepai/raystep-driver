import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

@_spi(Raystep) public enum CaptureIssue: LocalizedError {
  case emptyDisplay, protectedInput, focusUnknown, ambiguousWindow, missingView, hiddenApp
  public var errorDescription: String? {
    switch self {
    case .emptyDisplay: return "No visible applications on that display."
    case .hiddenApp: return "Sharing held. Switch to an app that allows sharing."
    case .missingView: return "The shared view is unavailable. Restore it or choose another."
    case .protectedInput: return "Sharing held while a private field is active."
    case .focusUnknown: return "Couldn’t check the focused field. Click in the shared app."
    case .ambiguousWindow:
      return "Two windows look alike. Move or resize the shared window."
    }
  }
}

@_spi(Raystep) public extension Issue {
  static let editorChanged = Issue(
    "The editor changed during entry. Check the new view and any partial text. Do not repeat the input."
  )
  static let formattedEntry = Issue(
    "The editor converted text to objects. Verify them visually before continuing. Do not retype.")
  static let dragUnconfirmed = Issue(
    "Drag sent, but I couldn’t see the result. Check the window before retrying. If nothing changed, try Drive."
  )
  static let coveredTarget = Issue(
    "The pointer target is covered or outside the chosen window. Reveal it and try again.")

  /// Nothing was typed: no text field had focus, or it refused the text. Keystrokes elsewhere can
  /// act as an app's shortcuts, so they aren't sent.
  static let noTextField = Issue("Focus an editable, non-password text field first.")
}

@_spi(Raystep) public struct Target: Identifiable {
  public let id: UInt64, pid: pid_t, title: String, bundle: String
  public var launchedInBackground = false
  public private(set) var frames: WindowFrames?

  public func forActions(in mode: Mode) -> Target {
    // A foreground stream can add a floating dialog to the target's window list.
    // Keep Drive's single-window checks and use a still if the user switches here.
    var selected = self
    if mode != .background {
      selected.frames = nil
    } else if !acrossApps, !followsWindow, frames == nil {
      // Starting or stopping a stream changes a native editor's title bar.
      // Keep planning, review and verification on the same kind of still.
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.25)
      if currentApp != nil, Self.scope.visible(bundle), AXIsProcessTrusted(),
        let focus = elementAttribute(app, "AXFocusedUIElement"), documentEditor(focus)
      {
        return selected
      }
      selected.frames = WindowFrames(self)
    }
    return selected
  }

  private let instance: NSRunningApplication?
  private var currentApp: NSRunningApplication? {
    // Programs started from a terminal can lack a launch date. Compare app
    // instances so a recycled process number cannot inherit the selection.
    guard let instance, !instance.isTerminated,
      let running = NSRunningApplication(processIdentifier: pid), instance.isEqual(running),
      running.bundleIdentifier == bundle
    else { return nil }
    return running
  }
  private let appName: String?
  private var fixedWindow: (window: SCWindow, scope: CaptureScope)?
  public static let frontWindow = Target(pid: 0, bundle: "front.window", id: .max)
  #if DEBUG
    /// What the moved-control guard saw on the last click, for the eval trace.
    // Only the app's debug harness opts into diagnostic experiments.
    nonisolated(unsafe) public static var diagnosticOptions = [String: String]()
    @MainActor public static var guardNote: String?
    /// Stands in for an app that ignores a wheel event while it's in the background.
    @MainActor static var dropBackgroundWheel = false
  #endif
  public var followsFront: Bool { id == Self.frontWindow.id }
  public var followsApp: Bool { appName != nil }
  private var followsWindow: Bool { followsApp || followsFront }
  public var acrossApps: Bool { pid == 0 }
  public var display: Bool { acrossApps && !followsFront }
  public var consentScope: String {
    if followsApp { return "app." + bundle }
    if followsFront { return "follow" }
    return display ? "display" : "window"
  }
  public var scopeNotice: String? {
    if let appName {
      return
        "Only \(appName)’s active window is shared. Switching documents or accounts in this app changes what’s visible."
    }
    if followsFront { return "Follows you across apps. Sharing pauses in excluded apps." }
    if display {
      return "Other windows on this display may be visible. Choose one window for privacy."
    }
    return nil
  }
  public static var scope: CaptureScope {
    CaptureScope(
      excluded: UserDefaults.standard.string(forKey: "exclude") ?? "",
      own: Bundle.main.bundleIdentifier ?? "")
  }
  init?(_ window: SCWindow) {
    let scope = Self.scope
    guard let app = window.owningApplication, app.processID != getpid(),
      scope.visible(app.bundleIdentifier), window.windowLayer == 0, window.frame.width > 120,
      window.frame.height > 70
    else { return nil }
    id = UInt64(window.windowID)
    fixedWindow = (window, scope)
    appName = nil
    pid = app.processID
    instance = NSRunningApplication(processIdentifier: pid)
    bundle = app.bundleIdentifier
    title = [app.applicationName, window.title ?? ""].filter { !$0.isEmpty }.joined(
      separator: " · ")
  }
  private init(pid: pid_t, bundle: String, id: UInt64 = 0) {
    self.id = id
    appName = nil
    title = id == .max ? "Follow front window" : bundle
    instance = NSRunningApplication(processIdentifier: pid)
    self.pid = pid
    self.bundle = bundle
  }
  #if DEBUG
    public static let sample = Target(pid: 0, bundle: "Projects", id: 1 << 32)
    public static func sample(named name: String) -> Target { Target(pid: 0, bundle: name, id: 1 << 32) }
  #endif
  init(display: SCDisplay, index: Int) {
    pid = 0
    appName = nil
    instance = nil
    id = UInt64(display.displayID) + (1 << 32)
    title = "Display \(index+1) · \(display.width) × \(display.height)"
    bundle = "display.\(display.displayID)"
  }
  // SCWindow IDs occupy the first 32 bits. Keep app and display IDs in
  // distinct ranges and bind a private selection to this process lifetime.
  private init?(app: SCRunningApplication) {
    guard app.processID > 0, !Self.blocked.contains(app.bundleIdentifier),
      let running = NSRunningApplication(processIdentifier: app.processID),
      running.bundleIdentifier == app.bundleIdentifier
    else { return nil }
    id = (2 << 32) + UInt64(app.processID)
    pid = app.processID
    bundle = app.bundleIdentifier
    instance = running
    appName = app.applicationName
    title = "Follow " + app.applicationName
  }
  public static func list() async throws -> [Target] {
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let windows = content.windows.compactMap { Target($0) }
    let displays = content.displays.enumerated().map {
      Target(display: $0.element, index: $0.offset)
    }
    guard AXIsProcessTrusted() else { return windows + displays }
    var visible = Set(windows.map(\.pid))
    let apps = content.applications.filter { visible.remove($0.processID) != nil }
      .compactMap { Target(app: $0) }
      .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    return [Self.frontWindow] + windows + displays + apps
  }
  public struct Selection: Equatable {
    public let bounds: CGRect, processes: Set<pid_t>
    let title: String?
    public let scope: CaptureScope
    public var followedID: UInt64?
    var focusedWindow: AXUIElement?
    var windows: [pid_t: [CGRect]] = [:]
    mutating func includeWindows(_ candidates: [SCWindow]) {
      for window in candidates where window.windowLayer == 0 && window.frame.intersects(bounds) {
        guard let owner = window.owningApplication, processes.contains(owner.processID),
          scope.visible(owner.bundleIdentifier)
        else { continue }
        windows[owner.processID, default: []].append(window.frame)
      }
    }
  }
  private static func allowedFront() throws -> pid_t {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
      let name = app.bundleIdentifier, scope.visible(name), !blocked.contains(name)
    else { throw CaptureIssue.hiddenApp }
    guard AXIsProcessTrusted() else { throw CaptureIssue.focusUnknown }
    return app.processIdentifier
  }
  private static func focusedWindow(_ pid: pid_t) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard let raw = attribute(app, "AXFocusedWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID()
    else { throw CaptureIssue.focusUnknown }
    return raw as! AXUIElement
  }
  private func followedProcess() throws -> pid_t {
    if followsFront { return try Self.allowedFront() }
    guard followsApp, Self.scope.visible(bundle), !Self.blocked.contains(bundle),
      AXIsProcessTrusted()
    else { throw CaptureIssue.hiddenApp }
    guard currentApp != nil else { throw CaptureIssue.missingView }
    return pid
  }
  /// Window titles alone can match several documents. Require a single window
  /// belonging to the selected process at the focused window's exact bounds.
  private func followedSource(in content: SCShareableContent) throws -> (SCWindow, AXUIElement) {
    let pid = try followedProcess()
    let focus = try Self.focusedWindow(pid)
    guard let area = bounds(focus) else { throw CaptureIssue.focusUnknown }
    var matches = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame == area
    }
    if matches.count > 1 {
      guard let title = attribute(focus, "AXTitle") as? String, !title.isEmpty else {
        throw CaptureIssue.ambiguousWindow
      }
      matches = matches.filter { $0.title == title }
    }
    guard let window = matches.first else { throw CaptureIssue.missingView }
    guard matches.count == 1 else { throw CaptureIssue.ambiguousWindow }
    return (window, focus)
  }
  public func source() async throws -> (SCContentFilter, Selection, SCStreamConfiguration) {
    try await Self.readView { try await discover() }
  }
  private func discover() async throws -> (SCContentFilter, Selection, SCStreamConfiguration) {
    // Request any missing controls before reading the window identity and focus.
    let process = acrossApps ? NSWorkspace.shared.frontmostApplication?.processIdentifier : pid
    if let process, process != getpid(), AXIsProcessTrusted(),
      let owner = NSRunningApplication(processIdentifier: process)?.bundleIdentifier,
      Self.scope.visible(owner), !Self.blocked.contains(owner)
    {
      let app = AXUIElementCreateApplication(process)
      AXUIElementSetMessagingTimeout(app, 0.2)
      _ = attribute(app, "AXRole")
      try await ExpandedAccess.listed(process, document: currentApp == nil ? nil : app)
    }
    // Reuse only the handle the user picked. Read identity, geometry, permissions
    // and title afresh, including the same attached-editor check as discovery.
    if let fixedWindow, currentApp?.isActive == true, fixedWindow.window.isOnScreen,
      let selected = try windowSelection(), selected.scope == fixedWindow.scope,
      selected.bounds == fixedWindow.window.frame, let attached = hasContainer(selected.bounds)
    {
      let config = Self.configuration(for: selected.bounds, attached: attached)
      return (SCContentFilter(desktopIndependentWindow: fixedWindow.window), selected, config)
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let rect: CGRect
    var windowTitle: String?
    let filter: SCContentFilter
    let processes: Set<pid_t>
    let scope = Self.scope
    var followedID: UInt64?
    var focused: AXUIElement?
    if followsWindow {
      let (window, focus) = try followedSource(in: content)
      guard let owner = window.owningApplication else { throw CaptureIssue.missingView }
      processes = [owner.processID]
      followedID = UInt64(window.windowID)
      focused = focus
      rect = window.frame
      windowTitle = window.title
      filter = SCContentFilter(desktopIndependentWindow: window)
    } else if display,
      let screen = content.displays.first(where: { UInt64($0.displayID) + (1 << 32) == id })
    {
      rect = screen.frame
      let allowed = content.applications.filter {
        scope.visible($0.bundleIdentifier) && $0.processID != getpid()
      }
      guard !allowed.isEmpty else { throw CaptureIssue.emptyDisplay }
      processes = Set(allowed.map(\.processID))
      filter = SCContentFilter(display: screen, including: allowed, exceptingWindows: [])
    } else if !acrossApps, scope.visible(bundle), currentApp != nil,
      let window = content.windows.first(where: {
        UInt64($0.windowID) == id && $0.owningApplication?.processID == pid
          && $0.owningApplication?.bundleIdentifier == bundle
      })
    {
      rect = window.frame
      windowTitle = window.title
      processes = [pid]
      filter = SCContentFilter(desktopIndependentWindow: window)
    } else {
      throw CaptureIssue.missingView
    }
    guard rect.width > 0, rect.height > 0 else {
      throw Issue("Restore the selected view and try again.")
    }
    var selection = Selection(
      bounds: rect, processes: processes, title: windowTitle, scope: scope,
      followedID: followedID, focusedWindow: focused)
    if display { selection.includeWindows(content.windows) }
    if acrossApps {
      // A display has no single currentApp. Only request missing document
      // controls in the same foreground window that is being shared.
      let front = try? Self.allowedFront()
      ExpandedAccess.release(keeping: front, documentsOnly: true)
      if let front, front == process, processes.contains(front),
        let window = try? Self.focusedWindow(front), let area = bounds(window),
        window == focused || selection.windows[front]?.contains(area) == true
      {
        try Task.checkCancellation()
        let app = AXUIElementCreateApplication(front)
        AXUIElementSetMessagingTimeout(app, 0.2)
        try await ExpandedAccess.listed(front, document: app)
      }
    }
    let attached = !display && content.windows.contains { other in
      other.windowLayer == 0 && other.frame != rect && other.frame.contains(rect)
        && other.owningApplication.map { processes.contains($0.processID) } == true
    }
    return (filter, selection, Self.configuration(for: rect, attached: attached))
  }
  private func hasContainer(_ bounds: CGRect) -> Bool? {
    guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
      as? [[String: Any]]
    else { return nil }
    var found = false
    for info in list where info[kCGWindowOwnerPID as String] as? pid_t == pid
      && info[kCGWindowLayer as String] as? Int == 0
    {
      guard let box = info[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: box as CFDictionary)
      else { return nil }
      if info[kCGWindowNumber as String] as? UInt64 == id {
        guard rect == bounds else { return nil }
        found = true
      } else if rect != bounds && rect.contains(bounds) {
        return true
      }
    }
    return found ? false : nil
  }
  /// A single shared window's selection from the window server's own list, for a recheck that
  /// takes no screenshot and so needs no content filter. Listing one window costs a fraction of
  /// listing every shareable one. Nil for displays and followed apps.
  public func windowSelection() throws -> Selection? {
    guard !acrossApps, !followsWindow else { return nil }
    let scope = Self.scope
    guard scope.visible(bundle), currentApp != nil,
      let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id))
        as? [[String: Any]])?.first,
      (info[kCGWindowNumber as String] as? NSNumber)?.uint64Value == id,
      (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
      (info[kCGWindowIsOnscreen as String] as? Bool) == true,
      (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
      let raw = info[kCGWindowBounds as String] as CFTypeRef?,
      CFGetTypeID(raw) == CFDictionaryGetTypeID(),
      let rect = CGRect(dictionaryRepresentation: raw as! CFDictionary)
    else { throw CaptureIssue.missingView }
    guard rect.width > 0, rect.height > 0 else {
      throw Issue("Restore the selected view and try again.")
    }
    // The same read as before a capture, for apps that expose controls only after it.
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    _ = attribute(app, "AXRole")
    return Selection(
      bounds: rect, processes: [pid], title: info[kCGWindowName as String] as? String,
      scope: scope)
  }
  public static func configuration(for rect: CGRect, attached: Bool = false) -> SCStreamConfiguration {
    let c = SCStreamConfiguration()
    // An attached editor can get its entire parent composited into the editor's
    // tiny frame. Its coordinates and privacy masks belong to the editor alone.
    if #available(macOS 14.2, *), attached { c.includeChildWindows = false }
    c.showsCursor = false
    c.ignoreShadowsSingleWindow = true
    c.minimumFrameInterval = CMTime(value: 1, timescale: 10)
    c.queueDepth = 3
    c.pixelFormat = kCVPixelFormatType_32BGRA
    c.colorSpaceName = CGColorSpace.sRGB
    let scale = min(2, 1280 / max(rect.width, rect.height))
    c.width = max(1, Int(rect.width * scale))
    c.height = max(1, Int(rect.height * scale))
    return c
  }
  public static let context = CIContext(options: [.cacheIntermediates: false])
  /// The view apart from its pixels: controls, focus, private fields and the insertion point.
  /// Every capture reads it, and the recheck before input reads it alone when its pixels are
  /// already proven or not compared.
  func state(in selection: Selection, at time: ContinuousClock.Instant) throws -> Frame {
    guard selection.scope == Self.scope else { throw CaptureIssue.hiddenApp }
    let rect = selection.bounds
    if followsWindow, try !selection.processes.contains(followedProcess()) {
      throw CaptureIssue.missingView
    }
    #if DEBUG
      let walk = ContinuousClock.now
    #endif
    var inspection = try inspect(rect, title: selection.title, processes: selection.processes)
    if display, AXIsProcessTrusted() { try inspection.coverOtherWindows(in: selection) }
    if followsWindow {
      let active = try followedProcess()
      guard let window = inspection.window, window == selection.focusedWindow,
        bounds(window) == rect,
        selection.processes.contains(active), try Self.focusedWindow(active) == window
      else { throw CaptureIssue.missingView }
    }
    try Task.checkCancellation()
    var frame = Frame(
      jpeg: Data(), bounds: rect, controls: inspection.controls, captured: time,
      window: inspection.window, followedID: selection.followedID,
      keyboardFocus: inspection.keyboardFocus, pixelSource: .absent, masks: inspection.masks)
    let panel = inspection.activeDialog
    frame.dialog = panel?.rect.intersection(rect)
    if inspection.dialogs.count > 1 { frame.dialogOwner = panel?.ref }
    if let panel,
      let field = frame.controls.first(where: { $0.ref == frame.keyboardFocus }),
      field.focused, field.searchInput, field.webField, frame.unmasked(field.rect),
      Frame.attachedSearchList(panel.rect, below: field.rect,
        modal: attribute(panel.ref, "AXModal") as? Bool,
        otherPanels: inspection.dialogs.filter { $0.ref != panel.ref }.map(\.rect)),
      let linked = attribute(field.ref, "AXLinkedUIElements") as? [AXUIElement],
      linked.contains(where: { lies($0, in: panel.ref) })
    {
      frame.searchListOwner = field.ref
    }
    frame.document = inspection.document
    frame.pageAddress = frame.document.flatMap { PageAddress(attribute($0, "AXURL") as? URL) }
    if let document = frame.document, let name = attribute(document, "AXTitle") as? String,
      !name.isEmpty
    { frame.documentTitle = name.hashValue }
    if inspection.dialogs.count == 1, inspection.clippedButtons >= 2,
      let dialog = frame.dialog, !dialog.isEmpty
    {
      let (x, y) = frame.center(of: dialog)
      frame.revealChoices = try? Command.read("scroll \(x) \(y) 0 -400")
    }
    // Finder's rename editor has keyboard focus but sits outside the window's tree, so the
    // walk never lists it: read its caret from the focused element itself.
    let typing =
      inspection.controls.first(where: \.focused)
      ?? inspection.keyboardFocus.flatMap(Control.init).flatMap { $0.focused ? $0 : nil }
    frame.keyboardField = inspection.keyboardField
    frame.grid = GridSelection(frame)
    if frame.grid == nil, typing != nil || frame.document != nil {
      var ambiguous = false
      frame.canvasCell = CanvasCell(
        in: frame, focus: typing, outlines: inspection.outlines, handles: inspection.handles,
        ambiguous: &ambiguous)
      frame.ambiguousCanvas = ambiguous
    }
    if frame.document == nil, frame.dialog == nil, frame.grid == nil,
      let field = frame.formControls.first(where: { $0.focused && $0.ref == frame.keyboardFocus }),
      let cell = GridCell.enclosing(field), cell.selected, frame.unmasked(field.rect)
    {
      frame.editingAddress = cell.address
    }
    frame.caret = typing?.keyboardOnly == true ? nil : typing?.caret
    #if DEBUG
      frame.timing.walk = .now - walk
    #endif
    return frame
  }
  func frame(
    _ buffer: CMSampleBuffer, in selection: Selection, at time: ContinuousClock.Instant,
    output: CGSize? = nil
  )
    throws
    -> Frame
  {
    var frame = try state(in: selection, at: time)
    guard let surface = buffer.imageBuffer else { throw Issue("No image available.") }
    #if DEBUG
      let encoding = ContinuousClock.now
    #endif
    let rect = selection.bounds
    var image = CIImage(cvPixelBuffer: surface)
    if let output, image.extent.size != output {
      let scale = CGAffineTransform(
        scaleX: output.width / image.extent.width, y: output.height / image.extent.height)
      image = image.transformed(by: scale).cropped(to: CGRect(origin: .zero, size: output))
    }
    let sx = image.extent.width / rect.width
    let sy = image.extent.height / rect.height
    func covering(_ field: CGRect, margin: CGFloat) -> CIImage {
      // Accessibility starts at the upper left. Core Image starts at the lower left.
      let box = CGRect(
        x: (field.minX - rect.minX) * sx, y: (rect.maxY - field.maxY) * sy,
        width: field.width * sx, height: field.height * sy
      )
      .insetBy(dx: -margin, dy: -margin).integral.intersection(image.extent)
      if box.isEmpty { return image }
      return CIImage(color: .black).cropped(to: box).composited(over: image)
    }
    func encode(_ image: CIImage) -> Data? {
      Self.context.jpegRepresentation(
        of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        options: [
          CIImageRepresentationOption(
            rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.80
        ])
    }
    let border: CGFloat = 6
    // Include the outward rounding to whole pixels for related label checks.
    frame.maskMargin = (border + 1) / min(sx, sy)
    for field in frame.masks { image = covering(field, margin: border) }
    guard let data = encode(image) else { throw Issue("No image available.") }
    frame.jpeg = data
    frame.pixelSource = .captured
    // A second image with the insertion point covered, so a blinking caret doesn’t count as a
    // change: the live upload filter and the recheck before input compare it. Models,
    // visual grounding and everything else get the full protected image.
    // Scaling a Retina capture down spreads the caret a few pixels past its own rectangle.
    if let caret = frame.caret {
      frame.withoutCaret = encode(covering(caret, margin: 4))
    }
    #if DEBUG
      frame.timing.encode = .now - encoding
    #endif
    return frame
  }
  public func capture(live: Bool = false) async throws -> Frame {
    try await Self.readView {
      if !live, let frames {
        if currentApp?.isActive != false {
          await frames.stop()
        } else if let frame = try await frames.capture() {
          return frame
        }
      }
      #if DEBUG
        let start = ContinuousClock.now
        let source = try await discover()
        let found = ContinuousClock.now - start
        var frame = try await snapshot(source)
        frame.timing.source = found
        return frame
      #else
        return try await snapshot(discover())
      #endif
    }
  }
  static func readView<T>(_ read: () async throws -> T) async throws -> T {
    // A document can replace an AX element twice as the editor settles.
    // Discard each incomplete read. Only observation gets a second retry,
    // within the same 180 ms sleep budget. Never retry protected input.
    try Task.checkCancellation()
    do {
      return try await read()
    } catch CaptureIssue.focusUnknown {
      try await Task.sleep(for: .milliseconds(60))
      do { return try await read() }
      catch CaptureIssue.focusUnknown, CaptureIssue.missingView {
        try await Task.sleep(for: .milliseconds(120))
      }
    } catch CaptureIssue.missingView {
      try await Task.sleep(for: .milliseconds(180))
    }
    return try await read()
  }
  func snapshot(_ source: (SCContentFilter, Selection, SCStreamConfiguration)) async throws -> Frame {
    let (filter, selection, c) = source
    try Task.checkCancellation()
    primeAccessibility(in: selection)
    // ScreenCaptureKit can vary the last scanline when scaling a display,
    // even at rest. Scale the native still locally before masking. Keep the
    // requested dimensions and exact comparisons for uploads and rechecks.
    var capture = c
    var output: CGSize?
    if display {
      let scale = CGFloat(filter.pointPixelScale)
      let width = Int((selection.bounds.width * scale).rounded())
      let height = Int((selection.bounds.height * scale).rounded())
      if width > c.width, height > c.height, let native = c.copy() as? SCStreamConfiguration {
        output = CGSize(width: c.width, height: c.height)
        native.width = width
        native.height = height
        capture = native
      }
    }
    let start = ContinuousClock.now
    let buffer = try await SCScreenshotManager.captureSampleBuffer(
      contentFilter: filter, configuration: capture)
    try Task.checkCancellation()
    if fixedWindow != nil, let latest = try windowSelection(),
      latest.bounds != selection.bounds || latest.scope != selection.scope
    {
      throw CaptureIssue.missingView
    }
    #if DEBUG
      let shot = ContinuousClock.now - start
      var frame = try frame(buffer, in: selection, at: start, output: output)
      frame.timing.image = shot
      return frame
    #else
      return try frame(buffer, in: selection, at: start, output: output)
    #endif
  }
  struct Inspection {
    var controls: [Control] = []
    var masks: [CGRect] = []
    /// Web dialogs and alerts in the page, which cover whatever lies beneath them.
    var dialogs: [(ref: AXUIElement, rect: CGRect)] = []
    private(set) var documents = [CGRect]()
    private(set) var document: AXUIElement?
    var clippedButtons = 0
    var window: AXUIElement?
    var keyboardFocus: AXUIElement?
    var keyboardField: Control?
    var outlines = [[AXUIElement]]()
    var handles = [AXUIElement]()

    /// A notice and a form can both be dialogs. Traversal order is not
    /// focus order. Respect a blocking modal even if focus has not moved yet.
    var activeDialog: (ref: AXUIElement, rect: CGRect)? {
      guard dialogs.count > 1 else { return dialogs.last }
      let modal = dialogs.filter { attribute($0.ref, "AXModal") as? Bool == true }
      let candidates = modal.isEmpty ? dialogs : modal
      if let keyboardFocus,
        let active = candidates.last(where: { lies(keyboardFocus, in: $0.ref) })
      { return active }
      return candidates.last
    }

    // Inspect only other windows on this display which ScreenCaptureKit includes.
    // Never return any controls or keyboard focus from these windows.
    mutating func coverOtherWindows(in selection: Selection) throws {
      let limit = ContinuousClock.now + .milliseconds(80)
      var roots = [(AXUIElement, Bool)]()
      for (pid, frames) in selection.windows {
        if ContinuousClock.now >= limit { break }
        try Task.checkCancellation()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.025)
        guard let listed = attribute(app, "AXWindows") as? [AXUIElement] else { continue }
        for other in listed where other != window {
          if ContinuousClock.now >= limit { break }
          AXUIElementSetMessagingTimeout(other, 0.025)
          if let area = bounds(other), frames.contains(area) { roots.append((other, false)) }
        }
      }
      try scan(roots, in: selection.bounds, until: limit, background: true)
    }

    mutating func scan(
      _ roots: [(AXUIElement, Bool)], in rect: CGRect,
      until limit: ContinuousClock.Instant, background: Bool = false
    ) throws {
      // A single editor can be a descendant of both its table row and its column.
      // Keep distinct controls even when they have identical labels and bounds.
      var seen = Set<AXUIElement>()
      // Document clipping belongs to a branch, not the whole tree. A web
      // view and native controls can be siblings, as can two web views.
      typealias Entry = (AXUIElement, Bool, WalkRegion, CGRect?)
      var queue: [Entry] = roots.filter { seen.insert($0.0).inserted }.map { ($0.0, $0.1, .ordinary, nil) }
      // A long list of results can fill the entire breadth-first queue
      // between a form and its fields. Give small interactive regions a
      // bounded head start, without taking slots away from the ordinary walk.
      var priority = [Entry]()
      var extra = 0
      var openMenus = Set<AXUIElement>()
      var listChildren = Set<AXUIElement>()
      var next = 0
      var i = 0
      while next < priority.count || i < queue.count, ContinuousClock.now < limit {
        try Task.checkCancellation()
        let inside = next < priority.count
        let (element, available, region, clip) = inside ? priority[next] : queue[i]
        if inside { next += 1 } else { i += 1 }
        if background { AXUIElementSetMessagingTimeout(element, 0.025) }
        let node = try? ElementInfo(element, tree: true)
        guard let node, !node.protected else {
          guard let field = bounds(element), !field.isEmpty else {
            if background { continue }
            throw CaptureIssue.focusUnknown
          }
          if field.intersects(rect) { masks.append(field) }
          continue
        }
        if available, controls.count < Step.controlLimit + 64 || Control.textRoles.contains(node.role),
          node.role != "AXStaticText" || listChildren.contains(element),
          let item = Control(element, checked: node)
        {
          if item.keyboardOnly {
            // Retain the focused web input for verification only. It cannot
            // be picked or clicked by name, even when it has a label.
            if item.ref == keyboardFocus, item.focused, rect.contains(item.rect.origin),
              item.webField
            {
              keyboardField = item
            }
          } else if rect.contains(item.rect), node.role != "AXLink" || item.rect.targetableLink(in: clip) {
            controls.append(item)
            // A menu can be a sibling of its trigger. Prioritise its children
            // only if the walk reaches it in this same window and dialog.
            if item.linkMenuOpen == true,
              let linked = attribute(item.ref, "AXLinkedUIElements") as? [AXUIElement]
            {
              openMenus.formUnion(linked)
            }
          }
        } else if available, node.role == "AXButton", clippedButtons < 2, dialogs.count == 1,
          let dialog = dialogs.first, let box = bounds(element), box.height == 0,
          box.midY >= min(dialog.rect.maxY, rect.maxY) - 24, box.midY <= rect.maxY,
          lies(element, in: dialog.ref)
        {
          // Browsers can collapse offscreen controls to the bottom of a scroll
          // pane. Count them only as evidence to scroll. Never target them.
          clippedButtons += 1
        }
        let isDialog = available
          && ["AXApplicationDialog", "AXApplicationAlertDialog"].contains(node.subrole)
        var viewport = clip
        if available, node.role == "AXWebArea" {
          let area = bounds(element) ?? .null
          var visible = (clip ?? rect).intersection(area)
          if clip == nil, let window, let surface = bounds(window) {
            visible = visible.intersection(surface)
          }
          if let parent = elementAttribute(element, "AXParent"),
            attribute(parent, "AXRole") as? String == "AXScrollArea", let pane = bounds(parent)
          { visible = visible.intersection(pane) }
          viewport = visible
          if area.intersects(rect) {
            if documents.isEmpty { document = element }
            documents.append(area)
          }
        }
        if isDialog, let area = bounds(element), area.intersects(rect)
        {
          dialogs.append((element, area))
        }
        // Some canvases draw the selection with four accessible edges.
        // Defer all geometry reads until we have a matching address bar.
        if available, node.role == "AXGroup" {
          if node.children.count == 4 { outlines.append(node.children) }
          if node.children.count == 2 { handles.append(element) }
        }
        let prefer = inside || isDialog || openMenus.contains(element)
          || ["AXLandmarkSearch", "AXLandmarkForm"].contains(node.subrole)
        let branch = region.entering(
          node.subrole, available: available && !background,
          visible: viewport?.isEmpty == false && node.role != "AXLink"
            && WalkRegion.needsBounds(count: queue.count, extra: extra, children: node.children.count)
            && bounds(element)?.intersection(viewport ?? .null).hasTargetArea == true)
        for child in node.children {
          let early = prefer && priority.count < 64
          if !early && !branch.canAppend(count: queue.count, extra: extra, children: node.children.count) {
            break
          }
          if available, node.role == "AXList" { listChildren.insert(child) }
          guard seen.insert(child).inserted else { continue }
          if !early, queue.count - extra >= branch.limit { extra += 1 }
          let entry: Entry = (child, available, branch, viewport)
          if early { priority.append(entry) } else { queue.append(entry) }
        }
      }
    }

    /// Keep the visible controls addressable by both the planner and the driver.
    /// A toolbar full of buttons should not push the active editor or dialog out.
    mutating func limitControls() {
      guard controls.count > Step.controlLimit else { return }
      func priority(_ item: Control) -> Int {
        if item.focused || item.selectedTab { return 0 }
        if item.editable || dialogs.contains(where: { $0.rect.contains(item.rect) }) { return 1 }
        if item.label.hasSuffix(" ") { return 3 }
        return 2
      }
      controls = Array(controls.sorted { priority($0) < priority($1) }.prefix(Step.controlLimit))
    }

    /// A person can't reach a control under a dialog it isn't part of, and Accessibility would
    /// press it anyway. Drop those, as a native sheet already hides its parent's controls.
    mutating func hideControlsBehindDialogs() {
      guard !dialogs.isEmpty else { return }
      // A web backdrop may extend beyond the document in the AX tree.
      // The host draws it only inside the web view's visible rectangle.
      for i in dialogs.indices {
        guard let page = Control.webArea(above: dialogs[i].ref), var viewport = bounds(page)
        else { continue }
        if let parent = elementAttribute(page, "AXParent"),
          attribute(parent, "AXRole") as? String == "AXScrollArea", let clip = bounds(parent)
        {
          viewport = viewport.intersection(clip)
        }
        let visible = dialogs[i].rect.intersection(viewport)
        if !visible.isEmpty { dialogs[i].rect = visible }
      }
      controls.removeAll { control in
        dialogs.contains { dialog in
          control.rect.covered(by: dialog.rect) && !lies(control.ref, in: dialog.ref)
        }
      }
      // A nonmodal toolbar notice can cover buttons without blocking the
      // page, even with focus in the address bar or while a tab loads.
      if !documents.isEmpty {
        dialogs.removeAll { dialog in
          !documents.contains(where: { $0.intersects(dialog.rect) })
            && attribute(dialog.ref, "AXSubrole") as? String == "AXApplicationAlertDialog"
            && attribute(dialog.ref, "AXModal") as? Bool == false
            && Control.webArea(above: dialog.ref) == nil
            && keyboardFocus.map { !lies($0, in: dialog.ref) } != false
        }
      }
      if let field = keyboardField, dialogs.contains(where: { !lies(field.ref, in: $0.ref) }) {
        keyboardField = nil
      }
    }
  }
  func inspect(_ rect: CGRect, title: String? = nil, processes: Set<pid_t>? = nil) throws
    -> Inspection
  {
    guard !IsSecureEventInputEnabled() else { throw CaptureIssue.protectedInput }
    guard AXIsProcessTrusted() else { return Inspection() }
    let owner: pid_t
    let allowControls: Bool
    if acrossApps {
      guard let front = NSWorkspace.shared.frontmostApplication, let name = front.bundleIdentifier,
        front.processIdentifier != getpid(), Self.scope.visible(name),
        processes?.contains(front.processIdentifier) != false
      else { return Inspection() }
      owner = front.processIdentifier
      allowControls = !Self.blocked.contains(name)
    } else {
      owner = pid
      allowControls = !Self.blocked.contains(bundle)
    }
    let app = AXUIElementCreateApplication(owner)
    AXUIElementSetMessagingTimeout(app, 0.25)
    var focused: CFTypeRef?
    var editing = false
    switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) {
    case .success:
      guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
        throw CaptureIssue.focusUnknown
      }
      let info = try ElementInfo(focused as! AXUIElement)
      if info.protected { throw CaptureIssue.protectedInput }
      editing = Control.textRoles.contains(info.role)
    case .noValue, .attributeUnsupported: break
    default: throw CaptureIssue.focusUnknown
    }
    let root: AXUIElement
    if acrossApps || followsApp {
      guard let front = attribute(app, "AXFocusedWindow"),
        let area = bounds(front as! AXUIElement), area.intersects(rect)
      else { return Inspection() }
      root = front as! AXUIElement
    } else {
      guard let windows = attribute(app, "AXWindows") as? [AXUIElement] else { return Inspection() }
      let matches = windows.filter { bounds($0) == rect }
      guard let first = matches.first else { return Inspection() }
      if matches.count == 1 {
        root = first
      } else {
        // Maximised windows frequently share a rectangle. Use the current
        // ScreenCaptureKit title, never the title from the original picker.
        guard let title, !title.isEmpty else { throw CaptureIssue.ambiguousWindow }
        let named = matches.filter { attribute($0, "AXTitle") as? String == title }
        guard named.count == 1 else { throw CaptureIssue.ambiguousWindow }
        root = named[0]
      }
    }
    var result = Inspection(window: root)
    if let focused, allowControls {
      let item = focused as! AXUIElement
      if CFEqual(item, root) || inFocusedWindow(item, root) { result.keyboardFocus = item }
    }
    // A sheet blocks every control in its parent, even when both expose the same name.
    let sheets = attribute(root, "AXSheets") as? [AXUIElement] ?? []
    let children = attribute(root, "AXChildren") as? [AXUIElement] ?? []
    let dialog =
      sheets.first
      ?? children.first {
        ["AXSheet", "AXPopover", "AXMenu"].contains(attribute($0, "AXRole") as? String ?? "")
      }
    var queue = [(dialog ?? root, allowControls)]
    if dialog != nil { queue.append((root, false)) }
    // Large documents can exhaust the walk before it reaches the active editor.
    // Include only the verified window's field, never one behind a sheet.
    if dialog == nil, editing, let field = result.keyboardFocus { queue.append((field, true)) }
    if acrossApps || followsApp, attribute(root, "AXRole") as? String == "AXSheet",
      let parent = attribute(root, "AXWindow"), !CFEqual(parent, root)
    {
      queue.append((parent as! AXUIElement, false))
    }
    try result.scan(queue, in: rect, until: .now + .milliseconds(450))
    result.hideControlsBehindDialogs()
    result.limitControls()
    // Anchor each row to its topmost centre. AppKit offsets a button's
    // centre by a point relative to its neighbouring text field.
    result.controls.sort { $0.rect.midY < $1.rect.midY }
    var startIndex = 0
    while startIndex < result.controls.count {
      let limit = result.controls[startIndex].rect.midY + 6
      var end = startIndex + 1
      while end < result.controls.count && result.controls[end].rect.midY <= limit { end += 1 }
      result.controls[startIndex..<end].sort { $0.rect.midX < $1.rect.midX }
      startIndex = end
    }
    return result
  }
  public static let blocked = [
    "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.keychainaccess",
    "com.apple.Passwords", "com.apple.systempreferences", "com.apple.ScriptEditor2",
  ]
  public static let tabConfirmation = "New Chrome tab selected"
  /// Keep a blank tab in the Chrome window the user shared, including its profile.
  /// A switch to an existing tab is not evidence a new one was created.
  @MainActor public func newChromeTab(in frame: Frame, held: HeldInput) async throws -> Bool {
    guard !held.active, Self.scope.visible("com.google.Chrome"),
      let original = frame.chromeTab, let parent = attribute(original, "AXParent"),
      CFGetTypeID(parent) == AXUIElementGetTypeID()
    else { throw ViewChanged() }
    let group = parent as! AXUIElement
    func tabs() -> [AXUIElement] {
      (attribute(group, "AXChildren") as? [AXUIElement] ?? []).filter {
        attribute($0, "AXRole") as? String == "AXRadioButton"
      }
    }
    var process: pid_t = 0
    let before = tabs()
    guard before.contains(where: { CFEqual($0, original) }),
      attribute(original, "AXValue") as? Int == 1,
      AXUIElementGetPid(original, &process) == .success,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
      acrossApps || pid == process,
      let front = attribute(AXUIElementCreateApplication(process), "AXFocusedWindow"),
      inFocusedWindow(original, front)
    else { throw ViewChanged() }
    let window = acrossApps ? Target(pid: process, bundle: "com.google.Chrome") : self
    try await window.perform(
      try Command.read("press cmd+t"), frame: frame, mode: .drive, pointer: true, held: held)
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(75))
      let after = tabs()
      if after.count == before.count + 1,
        after.contains(where: { CFEqual($0, original) }),
        let selected = after.first(where: { attribute($0, "AXValue") as? Int == 1 }),
        !before.contains(where: { CFEqual($0, selected) }),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == process,
        let focus = attribute(AXUIElementCreateApplication(process), "AXFocusedWindow"),
        CFEqual(focus, front)
      {
        return true
      }
    }
    return false
  }
  private static func checkApplication(_ running: NSRunningApplication, at url: URL) throws {
    guard let path = running.bundleURL?.resolvingSymlinksInPath().path,
      path == url.resolvingSymlinksInPath().path
    else {
      throw Issue("macOS did not confirm the selected application.")
    }
  }
  @discardableResult public static func backgroundApp(at url: URL) throws -> String {
    guard let bundle = Bundle(url: url)?.bundleIdentifier, scope.visible(bundle),
      !blocked.contains(bundle), AXIsProcessTrusted()
    else { throw CaptureIssue.hiddenApp }
    return bundle
  }
  public func isCurrentWindow(of url: URL, in frame: Frame) -> Bool {
    guard let app = currentApp,
      app.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path,
      let focused = try? Self.focusedWindow(pid)
    else { return false }
    return frame.owns(focused)
  }
  /// Never describe an unshared application just because it has taken focus.
  @MainActor public static func frontApplication(in frame: Frame) -> NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      let pid = try? allowedFront(), app.processIdentifier == pid,
      let focused = try? focusedWindow(pid), frame.owns(focused),
      NSWorkspace.shared.frontmostApplication == app else { return nil }
    return app
  }
  @MainActor public static func isFrontWindow(of url: URL, in frame: Frame) -> Bool {
    guard let actual = frontApplication(in: frame)?.bundleURL else { return false }
    return same(url, actual)
  }
  /// Route by the exact process and window. A different app becoming active
  /// during startup must never receive the next command.
  @MainActor public static func openInBackground(at url: URL) async throws -> Target {
    try Task.checkCancellation()
    let bundle = try backgroundApp(at: url)
    let path = url.resolvingSymlinksInPath().path
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter {
      !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == path
    }
    guard matches.count <= 1 else {
      throw Issue("Several copies are running. Choose the window directly.")
    }
    let front = NSWorkspace.shared.frontmostApplication
    let running: NSRunningApplication
    if let existing = matches.first {
      running = existing
    } else {
      let setup = NSWorkspace.OpenConfiguration()
      setup.activates = false
      setup.promptsUserIfNeeded = false
      setup.arguments = Browsers.backgroundArguments(for: bundle)
      running = try await NSWorkspace.shared.openApplication(at: url, configuration: setup)
    }
    try checkApplication(running, at: url)
    let deadline = ContinuousClock.now + .seconds(3)
    repeat {
      try Task.checkCancellation()
      guard scope.visible(bundle), running.bundleIdentifier == bundle, !running.isTerminated
      else { throw CaptureIssue.missingView }
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      try Task.checkCancellation()
      if let process = content.applications.first(where: {
        $0.processID == running.processIdentifier
      }),
        let app = Target(app: process), app.currentApp == running,
        let (window, _) = try? app.followedSource(in: content), var selected = Target(window),
        selected.currentApp == running
      {
        guard front == running || NSWorkspace.shared.frontmostApplication != running else {
          throw Issue("The app brought itself forward. Check the window before continuing.")
        }
        selected.launchedInBackground = matches.isEmpty
        return selected
      }
      try await Task.sleep(for: .milliseconds(75))
    } while ContinuousClock.now < deadline
    throw Issue(
      "The app opened without a usable window. Show its window and select it to continue.")
  }
  @MainActor public static func launchApplication(at url: URL) async throws -> Bool {
    let running = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
    return try await confirmForeground(running, at: url)
  }
  @MainActor public static func confirmForeground(_ running: NSRunningApplication, at url: URL)
    async throws -> Bool
  {
    try checkApplication(running, at: url)
    for _ in 0..<16 {
      try Task.checkCancellation()
      if running.isTerminated { break }
      if NSWorkspace.shared.frontmostApplication == running { return true }
      try await Task.sleep(for: .milliseconds(50))
    }
    return false
  }
  /// Safari lives in the system's app cryptex, protected like the rest of the system;
  /// /Applications holds only a link to it.
  static let systemCryptexApps =
    URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true)
    .resolvingSymlinksInPath().path
  // An ambiguity or restriction still belongs to the launch path, where it
  // can be reported. Only a definite miss should defer to another route.
  public static func hasApplication(_ name: String) -> Bool {
    (try? installedApplication(name) != nil) ?? true
  }
  public static func application(_ name: String) throws -> URL {
    if let url = try installedApplication(name) { return url }
    throw Issue(
      "No installed Mac app is named \(name). If it’s a website or web app, open its address in a browser tab instead."
    )
  }

  /// A missing name may refer to something inside the selected window.
  /// An ambiguous or blocked application must still stop the caller.
  public static func installedApplication(_ name: String) throws -> URL? {
    guard case .app(let name) = try Destination(name) else { throw Issue("Choose an app name.") }
    func allowed(_ url: URL) -> Bool {
      guard url.pathExtension.lowercased() == "app", let id = Bundle(url: url)?.bundleIdentifier,
        !blocked.contains(id)
      else { return false }
      return Destination.routineApps[name].map { $0 == id } ?? true
    }
    let filename = name.hasSuffix(".app") ? name : name + ".app"
    let paths =
      name == "Finder"
      ? ["/System/Library/CoreServices"]
      : [
        "/System/Applications", "/System/Applications/Utilities", "/Applications",
        "/Applications/Utilities",
        FileManager.default.homeDirectoryForCurrentUser.path + "/Applications",
      ]
    let roots = paths.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath() }
    for root in roots {
      let url = root.appendingPathComponent(filename).resolvingSymlinksInPath()
      let parent = url.deletingLastPathComponent().path
      guard parent == root.path || parent == systemCryptexApps else { continue }
      if let id = Bundle(url: url)?.bundleIdentifier, blocked.contains(id) {
        throw Issue("Actions in this app are disabled. Use Guide instead.")
      }
      if allowed(url) { return url }
    }
    // A running app may have a localised display name or a different filename.
    let matches = Set(
      NSWorkspace.shared.runningApplications.compactMap { app -> URL? in
        guard app.activationPolicy == .regular, !app.isTerminated,
          app.localizedName?.caseInsensitiveCompare(name) == .orderedSame
            || app.bundleURL?.lastPathComponent.caseInsensitiveCompare(filename) == .orderedSame,
          let url = app.bundleURL?.resolvingSymlinksInPath(), allowed(url)
        else { return nil }
        return url
      })
    if matches.count == 1, let url = matches.first { return url }
    if matches.count > 1 { throw Issue("More than one running app matches that name.") }
    // A product's short name can differ from its filename. Include app bundles inside
    // their own same-named folder. Don't follow links or descend into other bundles.
    var aliases = [URL: [String]]()
    for root in roots {
      let entries = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: .skipsHiddenFiles)
      for entry in entries ?? [] {
        guard let info = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
          info.isDirectory == true, info.isSymbolicLink == false
        else { continue }
        let url =
          entry.pathExtension.lowercased() == "app"
          ? entry : entry.appendingPathComponent(entry.lastPathComponent + ".app")
        guard url.resolvingSymlinksInPath().path == url.path, allowed(url) else { continue }
        aliases[url] = Destination.names(of: url)
      }
    }
    return try Destination.installed(name, among: aliases)
  }
  public static let webLink = URL(string: "https://example.org")!
  @MainActor public static var browserNames: [String: [String]] {
    var names = [String: [String]]()
    for app in NSWorkspace.shared.urlsForApplications(toOpen: webLink) {
      guard let bundle = Bundle(url: app)?.bundleIdentifier, Browsers.all.contains(bundle),
        !blocked.contains(bundle) else { continue }
      names[app.deletingPathExtension().lastPathComponent] = Destination.names(of: app)
    }
    return names
  }
  /// The app this Mac opens a kind of link with, unless it is one Raystep never drives.
  @MainActor public static func handler(for link: URL, kind: String, fix: String) throws -> URL {
    guard let app = NSWorkspace.shared.urlForApplication(toOpen: link) else {
      throw Issue("No app on this Mac opens " + kind + ". " + fix)
    }
    guard let id = Bundle(url: app)?.bundleIdentifier, !blocked.contains(id) else {
      throw Issue("Raystep doesn’t open " + kind + " in " + app.deletingPathExtension().lastPathComponent + ".")
    }
    return app
  }
  /// Whether two app URLs name the same bundle. LaunchServices returns directory URLs with a
  /// trailing slash and a built path has none, so compare resolved paths, not URLs.
  public static func same(_ a: URL, _ b: URL) -> Bool {
    a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
  }
  public static func folder(_ name: String) throws -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let path: URL
    if ["Home", "~"].contains(name) {
      path = home
    } else if name == "Applications" {
      path = URL(fileURLWithPath: "/Applications")
    } else if name.hasPrefix("/") {
      path = URL(fileURLWithPath: name)
    } else {
      path = home.appendingPathComponent(name.hasPrefix("~/") ? String(name.dropFirst(2)) : name)
    }
    let resolved = path.resolvingSymlinksInPath()
    guard let info = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
      info.isDirectory == true, info.isPackage == false
    else { throw Issue("Choose an existing plain folder in Finder.") }
    return resolved
  }
  /// The app approves a local hold sequence as one unit, with one initial recheck.
  @MainActor public func performHeld(_ step: Step, frame: Frame, mode: Mode, held: HeldInput) async throws {
    guard mode == .drive, [.hold, .release, .key, .move].contains(step.op) else { throw ViewChanged() }
    try await perform(step, frame: frame, mode: mode, pointer: false, held: held)
  }

  @MainActor func perform(
    _ step: Step, frame: Frame, mode: Mode, pointer: Bool, held: HeldInput,
    replaceField: Bool = false, menu: AppMenu? = nil, scrollProbe: ScrollProbe? = nil,
    intendedLink: Control? = nil, cell: GridTarget? = nil, sharedView: Target? = nil,
    observed: (Frame) -> Void = { _ in }
  ) async throws {
    try Task.checkCancellation()
    if IsSecureEventInputEnabled() && step.op != .release { throw CaptureIssue.protectedInput }
    guard try step.gate(mode, pointer: pointer) == .confirm, AXIsProcessTrusted() else {
      throw Issue("Accessibility access is required.")
    }
    let blocked = Self.blocked
    if acrossApps {
      guard mode == .drive, let current = NSWorkspace.shared.frontmostApplication,
        let name = current.bundleIdentifier, Self.scope.visible(name), !blocked.contains(name)
      else { throw Issue("Select an app or window for background actions.") }
      let app = AXUIElementCreateApplication(current.processIdentifier)
      guard let front = attribute(app, "AXFocusedWindow"), let area = bounds(front as! AXUIElement),
        area.intersects(frame.bounds)
      else { throw Issue("Bring a window to the front on this display.") }
      let owner = Target(pid: current.processIdentifier, bundle: name)
      if let item = frame.control(step) {
        guard inFocusedWindow(item.ref, front) else {
          throw ViewChanged()
        }
      }
      // The input owner has a PID but no window ID. Renew any view
      // evidence against the original display or followed window.
      try await owner.perform(
        step, frame: frame, mode: mode, pointer: pointer, held: held,
        replaceField: replaceField, menu: menu, scrollProbe: scrollProbe, intendedLink: intendedLink,
        cell: cell, sharedView: self, observed: observed)
      return
    }
    guard let running = currentApp, Self.scope.visible(bundle), !blocked.contains(bundle)
    else {
      throw Issue("Actions in this app are disabled. Use Guide instead.")
    }
    if followsApp {
      let current = try Self.focusedWindow(followedProcess())
      guard frame.window == current, bounds(current) == frame.bounds else { throw ViewChanged() }
    }
    if step.op == .menu {
      guard let menu, let path = step.menuPath, !held.active else { throw ViewChanged() }
      return try menu.choose(path, frame: frame, mode: mode)
    }
    let stale = Issue("The selected window or control changed. Ask again.")
    let input = step.op == .type ? frame.actionTarget(step) : nil
    var selection: Control?
    if let pending = held.selection, step.op == .type,
      !(pending.isCursor && replaceField && step.element != nil)
    {
      guard let input, let chosen = pending.target(input), chosen.same(as: input)
      else { throw ViewChanged() }
      selection = chosen
    }
    // A rejected continuation must also block an immediate retry.
    held.selection = nil
    // A named replacement can go straight to the control without activating
    // another window of the same app or taking keyboard focus from the user.
    let keyboardInput =
      input?.usesKeyboardInput == true && ExpandedAccess.chromium(of: running) == nil
    if mode == .background, replaceField, step.op == .type, !keyboardInput,
      let item = frame.control(step)
    {
      guard item.editable, !secure(item.ref), let window = attribute(item.ref, "AXWindow"),
        CFGetTypeID(window) == AXUIElementGetTypeID(),
        bounds(window as! AXUIElement) == frame.bounds, let text = step.text
      else { throw ViewChanged() }
      try item.replaceValue(with: text)
      return
    }
    // Some disclosures expose their state but offer no press action. Pick
    // one delivery method up front. Never click after trying an AX action.
    if step.hasOutcome, try !frame.needsChange(step) { throw ViewChanged() }
    let disclosure: Control?
    if step.intent == .expand || step.intent == .collapse,
      let item = frame.control(step), item.label.hasPrefix("AXDisclosureTriangle ")
    {
      var actions: CFArray?
      guard AXUIElementCopyActionNames(item.ref, &actions) == .success,
        let names = actions as? [String] else { throw ViewChanged() }
      disclosure = names.contains(kAXPressAction) ? nil : item
    } else { disclosure = nil }
    var step = step
    if let disclosure {
      guard mode == .drive, !held.active else { throw ViewChanged() }
      let (x, y) = frame.center(disclosure)
      step = Step(op: .click, x: x, y: y)
    }
    if step.op == .press || step.op == .focus {
      guard let item = frame.control(step), !secure(item.ref) else { throw stale }
      // A link can keep the same label and position but change destination.
      guard Control(item.ref)?.alike(item) == true else { throw ViewChanged() }
      if mode == .drive {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let front = attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow"),
          inFocusedWindow(item.ref, front)
        else { throw ViewChanged() }
      }
      let status =
        step.op == .press
        ? AXUIElementPerformAction(item.ref, kAXPressAction as CFString)
        : AXUIElementSetAttributeValue(item.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      guard status == .success else { throw Issue("That control did not accept the action.") }
      if step.op == .focus { held.edits.record(item, in: frame) }
      return
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.35)
    let background = mode == .background
    // A Chromium or Electron window behind the front app takes keys only while it believes it's
    // key, which the private route arranges without bringing it forward (SkyLight.swift).
    let keyWindow: CGWindowID? = {
      let number = followsApp ? frame.followedID ?? 0 : UInt64(id)
      guard background, SkyLight.available, ExpandedAccess.chromium(of: running) != nil, number > 0,
        number <= UInt32.max
      else { return nil }
      return CGWindowID(number)
    }()
    // Finder reports no focused window while its inline rename field is open. In the
    // foreground, keys then go to its main window, which must still be the selected one.
    let focusedWindow =
      attribute(app, "AXFocusedWindow")
      ?? (background || NSWorkspace.shared.frontmostApplication?.processIdentifier != pid
        ? nil : attribute(app, "AXMainWindow"))
    guard let front = focusedWindow, let area = bounds(front as! AXUIElement),
      frame.owns(front),
      area == frame.bounds || (id == 0 && area.intersects(frame.bounds))
        || (attribute(front as! AXUIElement, "AXRole") as? String == "AXSheet"
          && attribute(front as! AXUIElement, "AXWindow").flatMap { bounds($0 as! AXUIElement) }
            == frame.bounds),
      background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else {
      throw Issue("Focus the selected window before requesting that action.")
    }
    // A background document may need to be key to receive shortcuts or direct
    // manipulation. Keep this to a local, nonmodal document with no sheet.
    let command = step.op == .key && step.text?.split(separator: "+").contains("cmd") == true
    lazy var document: String? = {
      guard background,
        let window = frame.window, CFEqual(window, front), area == frame.bounds,
        command || step.op == .click || frame.keyboardFocus == nil || frame.keyboardFocus == window,
        attribute(window, "AXSubrole") as? String == "AXStandardWindow",
        attribute(window, "AXModal") as? Bool == false,
        (attribute(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty,
        let file = attribute(window, "AXDocument") as? String,
        file.hasPrefix("/") || URL(string: file)?.isFileURL == true
      else { return nil }
      return file
    }()
    lazy var documentWindow: CGWindowID? = {
      guard document != nil, !running.isActive, SkyLight.available,
        let number = CGWindowID(exactly: frame.followedID ?? id), number > 0
      else { return nil }
      return number
    }()
    func checkKeyWindow(_ fresh: Frame, file: String?, web: Bool = false) throws {
      var expected = frame
      // Activating an unfocused page can give its root focus. Never allow focus
      // to jump to another field, sheet or document during activation.
      if web, expected.keyboardFocus == nil, let focus = fresh.keyboardFocus,
        attribute(focus, "AXRole") as? String == "AXWebArea", inFocusedWindow(focus, front)
      {
        expected.keyboardFocus = focus
      }
      guard fresh.sameControls(as: expected),
        !IsSecureEventInputEnabled(), !running.isTerminated, !running.isActive,
        let focus = attribute(app, "AXFocusedWindow"), CFEqual(focus, front),
        attribute(front as! AXUIElement, "AXDocument") as? String == file
      else { throw ViewChanged() }
    }
    func checkFocus(_ field: AXUIElement) throws {
      guard !running.isTerminated, !IsSecureEventInputEnabled(), !secure(field),
        background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let window = attribute(app, "AXFocusedWindow"), CFEqual(window, front),
        let focus = attribute(app, "AXFocusedUIElement"), CFEqual(focus, field)
      else { throw Issue.editorChanged }
    }
    if step.op == .type || step.op == .key || step.op == .hold {
      var webFill: Control?
      var draft: DraftField?
      if !keyboardInput, let item = frame.control(step) {
        let replacingWebField = step.op == .type && replaceField && item.webField
        if replacingWebField, !item.writableValue { throw ViewChanged(beforeFill: true) }
        if replacingWebField, mode == .drive, let editor = DraftField(item, in: frame),
          editor.plainText(item)
        {
          draft = editor
        }
        guard !secure(item.ref), bounds(item.ref) == item.rect,
          inFocusedWindow(item.ref, front),
          AXUIElementSetAttributeValue(item.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            == .success
        else { throw stale }
        // Web controls can accept a focus request before Chrome reports the change.
        for _ in 0..<12 {
          if let focused = attribute(app, "AXFocusedUIElement"), CFEqual(focused, item.ref) {
            break
          }
          try await Task.sleep(for: .milliseconds(25))
        }
        guard background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let window = attribute(app, "AXFocusedWindow"), CFEqual(window, front),
          frame.controls.first(where: \.selectedTab).map({
            attribute($0.ref, "AXValue") as? Int == 1
          }) ?? true
        else { throw ViewChanged(beforeFill: step.op == .type && replaceField) }
        if let current = item.afterFocus(replacing: replaceField) {
          if replacingWebField { webFill = current }
        } else if let draft, !item.focused {
          webFill = try await draft.movedField(item, in: frame, on: sharedView ?? self, selected: false)
        } else {
          throw ViewChanged(beforeFill: step.op == .type && replaceField)
        }
      }
      var focusedNow: CFTypeRef?
      let focusStatus = AXUIElementCopyAttributeValue(
        app, kAXFocusedUIElementAttribute as CFString, &focusedNow)
      // An explicit tool key may go to the verified document when the app reports
      // no selection. Timeouts, unreadable focus and free-form text still stop.
      if focusStatus == .noValue, frame.keyboardFocus == nil, step.documentToolKey,
        document != nil, !held.active, !frame.controls.contains(where: \.focused)
      {
        focusedNow = front
      }
      // Chromium reports no focused element while its window isn't key. Ask once more as the key
      // window, and accept the answer only as an editable control from the reviewed capture.
      if focusedNow == nil, let keyWindow {
        focusedNow = try await SkyLight.asKeyWindow(keyWindow, in: running) {
          for _ in 0..<8 {
            if let element = attribute(app, "AXFocusedUIElement") { return element }
            try await Task.sleep(for: .milliseconds(25))
          }
          return nil
        }
        // VS Code's editor keeps a zero-width text area at its caret, which isn't in the
        // capture's controls: accept a text field that sits inside the shared window.
        guard let element = focusedNow, CFGetTypeID(element) == AXUIElementGetTypeID(),
          Control.textRoles.contains(attribute(element as! AXUIElement, "AXRole") as? String ?? ""),
          let place = bounds(element as! AXUIElement), frame.bounds.contains(place.origin)
        else { throw stale }
      }
      guard let focused = focusedNow, CFGetTypeID(focused) == AXUIElementGetTypeID()
      else { throw stale }
      let field = focused as! AXUIElement
      if step.element == nil, let focus = frame.keyboardFocus, !CFEqual(field, focus) {
        throw ViewChanged()
      }
      guard !secure(field), let rect = bounds(field),
        inFocusedWindow(field, front),
        frame.actionTarget(step).map({ CFEqual($0.ref, field) }) ?? true
      else { throw stale }
      // A skip link can park focus on a clipped marker or an offscreen link.
      // Allow page navigation, never activation or typing into that target.
      let outside = rect.isEmpty || !rect.intersects(frame.bounds)
      let marker = rect.width <= 1 && rect.height <= 1
        && !frame.bounds.insetBy(dx: 1, dy: 1).contains(rect)
      if (marker || outside), let role = attribute(field, "AXRole") as? String,
        role == "AXLink" || role == "AXGroup"
      {
        guard step.op == .key, step.element == nil, frame.keyboardFocus == field,
          step.navigationKey
            || ["home", "end", "pageup", "pagedown", "cmd+up", "cmd+down"].contains(step.text),
          role == "AXLink" || frame.bounds.insetBy(dx: -1, dy: -1).contains(rect),
          let document = Control.webArea(above: field), let area = bounds(document),
          area.intersects(frame.bounds), inFocusedWindow(document, front)
        else { throw stale }
      } else {
        // A caret-sized text area can be zero points wide. Count it as one point.
        let size = CGSize(width: max(rect.width, 1), height: max(rect.height, 1))
        guard CGRect(origin: rect.origin, size: size).intersects(frame.bounds) else { throw stale }
      }
      if step.selectsFieldText(in: mode) {
        guard let item = frame.actionTarget(step)
        else { throw Issue("Select an editable field in the shared window first.") }
        // A covered editor can accept the selection but keep reporting
        // the old caret. Refresh that field without repeating the command.
        held.selection = .range(try await item.selectAll(refresh: { refreshBrowserField(item) }))
        return
      }
      if step.op == .type {
        if let cell {
          guard mode == .drive, let input, cell.contains(input), input.valueHash == cell.value.content
          else { throw ViewChanged() }
        }
        if input == nil, Control(field)?.keyboardOnly == true {
          throw Issue.editorChanged
        }
        if let selection {
          guard let current = Control(field), selection.same(as: current) else {
            throw ViewChanged()
          }
        }
        // Revalidate after focus. Choose one delivery method before editing.
        if let webFill, let text = step.text {
          guard webFill.focused, !webFill.keyboardOnly, webFill.ref == field
          else { throw ViewChanged(beforeFill: true) }
          try checkFocus(field)
          // Some applications echo a direct AXValue write but don't start
          // saving the draft. Give a focused plain editor a single text event.
          if let draft, !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil {
            guard draft == DraftField(webFill, in: frame), draft.plainText(webFill)
            else { throw ViewChanged(beforeFill: true) }
            let destination: Control
            if webFill.hasText("") || webFill.blankWebEditor(in: frame) {
              destination = webFill
            } else {
              do {
                destination = try await webFill.selectAll()
              } catch let issue as Issue where issue == .editorChanged {
                destination = try await draft.movedField(
                  webFill, in: frame, on: sharedView ?? self, selected: true)
              }
            }
            try await SkyLight.type(text, to: pid, singleEvent: true) {
              try checkFocus(field)
              guard let active = Control(field), destination.same(as: active),
                draft == DraftField(active, in: frame), draft.plainText(active)
              else { throw Issue.editorChanged }
            }
            return
          }
          if mode == .drive, webFill.searchInput, !text.isEmpty,
            text.rangeOfCharacter(from: .controlCharacters) == nil
          {
            let target = webFill.hasText("") ? webFill : try await webFill.selectAll()
            try await SkyLight.type(text, to: pid, singleEvent: true, beforeRelease: {
              // A page can replace the editor during input. Never send a
              // release to its successor. Let normal readback verify the
              // replacement against the original field, form and location.
              var role: CFTypeRef?
              if AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .invalidUIElement {
                return false
              }
              try checkFocus(field)
              guard target.hasText(text) else { throw Issue.editorChanged }
              return true
            }) {
              try checkFocus(field)
              guard let current = Control(field), current.writableValue, target.same(as: current)
              else { throw Issue.editorChanged }
            }
            return
          }
          try webFill.replaceValue(with: text)
          return
        }
        // Send the edit once to the open editor. Never type into a bare table selection.
        if keyboardInput, let input {
          let cell = GridCell.enclosing(input)
          guard input.ref == field, let current = Control(field), input.same(as: current),
            cell?.selected != false,
            let text = step.text,
            try input.expectedText(after: step, replacing: replaceField) != nil
          else { throw ViewChanged() }
          if replaceField { _ = try await input.selectAll() }
          try await SkyLight.type(text, to: pid) {
            guard cell?.selected != false else { throw Issue.editorChanged }
            try checkFocus(field)
          }
          return
        }
        // Some web fields accept AXSelectedText but discard the input. Use
        // the exact result for a simple search or a full plain-field replacement.
        // Avoid flattening rich documents. Never retry a dispatched edit.
        var replacement = replaceField ? step.text : nil
        if !replaceField, let prior = frame.actionTarget(step) {
          // An empty web field needs this even when focus only just moved to it.
          if prior.webField, prior.focused || prior.hasText("") {
            let result = try prior.expectedText(after: step, replacing: false)
            if prior.hasText("") || step.isSearchEntry(in: prior.label)
              || (keyWindow == nil && prior.label.hasPrefix("AXTextField ") && result == step.text)
            {
              replacement = result
            }
          }
          if prior.focused {
            guard let current = Control(field), prior.same(as: current) else { throw ViewChanged() }
          }
        }
        guard Control.textRoles.contains(attribute(field, "AXRole") as? String ?? "") else { throw Issue.noTextField }
        let text = replacement ?? step.text ?? ""
        let before = attribute(field, kAXValueAttribute) as? String
        // Types into the focused field as keystrokes. The old text is selected first only when
        // the field shows it: an editor that hides its document would otherwise lose all of it.
        func keystrokes() async throws {
          AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
          try await Task.sleep(for: .milliseconds(30))
          if replacement != nil, before?.isEmpty == false {
            try checkFocus(field)
            try SkyLight.press(0, flags: .maskCommand, to: pid)
          }
          try await SkyLight.type(text, to: pid) {
            try checkFocus(field)
          }
        }
        // Address plain web edits to the field even in Drive. In the background,
        // activation runs focus handlers that might otherwise first fire on Return.
        if let input, input.focused, !input.keyboardOnly, !input.emptyWebLine,
          input.formField, input.webField, let insertion = step.text,
          let before, !before.contains("\u{FFFC}"),
          let value = try input.expectedText(after: step, replacing: replaceField),
          !value.contains("\u{FFFC}"),
          before.isEmpty || input.label.hasPrefix("AXTextField ") || input.plainTextArea
            || (input.label.hasPrefix("AXComboBox ") && value == insertion)
        {
          func write() async throws {
            try checkFocus(field)
            try await input.replacePlainText(with: value, inserting: insertion) {
              refreshBrowserField(input)
            }
          }
          if let keyWindow {
            try await SkyLight.asKeyWindow(keyWindow, in: running) { try await write() }
          } else {
            try await write()
          }
          return
        }
        if !replaceField, let input, input.focused, input.webField,
          input.keyboardOnly || (mode == .drive && input.emptyWebLine)
        {
          // The editor may disappear on its first input event. Don't select,
          // replace or replay a document that we can't see through this field.
          func enter() async throws {
            try await SkyLight.type(text, to: pid, singleEvent: true) { try checkFocus(field) }
          }
          if let keyWindow {
            try await SkyLight.asKeyWindow(keyWindow, in: running) { try await enter() }
          } else {
            try await enter()
          }
          return
        }
        if let keyWindow {
          try await SkyLight.asKeyWindow(keyWindow, in: running) { try await keystrokes() }
          return
        }
        // The Chrome address bar can display an Accessibility edit without updating
        // the destination Return will open. Send real keys there and in caret-sized editors.
        let chromium = ExpandedAccess.chromium(of: running)
        if replacement == nil, input?.webField == true {
          try await keystrokes()
          return
        }
        if chromium != nil, let place = bounds(field),
          place.width < 2 || place.height < 2 || frame.actionTarget(step)?.addressBar == true
        {
          try await keystrokes()
          return
        }
        let accepted =
          AXUIElementSetAttributeValue(
            field, (replacement != nil ? kAXValueAttribute : kAXSelectedTextAttribute) as CFString,
            text as CFString) == .success
        // Some Electron editors discard AX writes. Keep their keyboard fallback out of
        // browsers, where a stale AXValue can hide a successful edit and cause double typing.
        if chromium == .electron, accepted, !text.isEmpty, let before, replacement != before {
          var landed = false
          for _ in 0..<6 where !landed {
            try await Task.sleep(for: .milliseconds(50))
            landed = attribute(field, kAXValueAttribute) as? String != before
          }
          if !landed {
            try await keystrokes()
            return
          }
        }
        guard accepted else { throw Issue.noTextField }
        return
      }
    }
    let start = step.location(in: frame.bounds)
    let end = step.location(in: frame.bounds, end: true)
    func hit(_ point: CGPoint) -> AXUIElement? {
      var node: AXUIElement?
      guard
        AXUIElementCopyElementAtPosition(
          background ? app : AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &node)
          == .success,
        let node, !secure(node), inFocusedWindow(node, front)
      else { return nil }
      return node
    }
    if step.op == .release || step.op == .hold {
      guard mode == .drive, let location = CGEvent(source: nil)?.location,
        step.text != "mouse" || hit(location) != nil
      else { throw stale }
      try held.change(step, pid: pid, location: location)
      return
    }
    if step.op == .key {
      if let grid = frame.grid, step.text == "delete" {
        guard !held.active, GridSelection(frame) == grid,
          grid.target(grid.address, in: frame)?.value == grid.value
        else { throw ViewChanged() }
        try checkFocus(grid.table)
      }
      if let cell {
        guard mode == .drive, !held.active, step.text == "tab", let field = frame.actionTarget(step),
          cell.contains(field), let now = Control(field.ref), field.same(as: now)
        else { throw ViewChanged() }
        try checkFocus(field.ref)
      }
      let keys = (step.text ?? "").components(separatedBy: "+")
      var flags = held.flags
      if keys.contains("cmd") { flags.insert(.maskCommand) }
      if keys.contains("ctrl") { flags.insert(.maskControl) }
      if keys.contains("shift") { flags.insert(.maskShift) }
      if keys.contains("option") { flags.insert(.maskAlternate) }
      let stroke = try Keyboard.shortcut(keys.last ?? "", flags: flags)
      guard let down = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: false)
      else { throw stale }
      down.flags = stroke.flags
      up.flags = stroke.flags
      if let number = keyWindow ?? (command ? documentWindow : nil) {
        try await SkyLight.asKeyWindow(number, in: running) {
          if keyWindow == nil {
            let fresh = try await currentState().0
            try checkKeyWindow(fresh, file: document)
            guard let field = fresh.keyboardFocus, !secure(field),
              let focus = attribute(app, "AXFocusedUIElement"), CFEqual(field, focus)
            else { throw ViewChanged() }
          } else if let input = frame.actionTarget(step), input.editable {
            try checkFocus(input.ref)
            guard let current = Control(input.ref), input.same(as: current)
            else { throw Issue.editorChanged }
          }
          try SkyLight.press(stroke.code, flags: stroke.flags, to: pid)
        }
        return
      }
      func press() {
        down.postToPid(pid)
        up.postToPid(pid)
      }
      // Drive still sends the shortcut. Bind the next edit to its actual
      // selection, just as for a selection made through Accessibility.
      if mode == .drive, !held.active, step.text == "cmd+a",
        let input = frame.actionTarget(step), input.ref == frame.keyboardFocus,
        input.focused, input.formField, input.label.hasPrefix("AXTextField "), input.webField
      {
        held.selection = .range(try await input.selectAll(post: press))
      } else {
        press()
      }
      return
    }
    if step.op == .open {
      switch try Destination(step.text ?? "") {
      case .folder(let name):
        let folder = try Self.folder(name)
        _ = try await NSWorkspace.shared.open(
          [folder], withApplicationAt: Self.application("Finder"), configuration: .init())
      case .link(let url):
        guard NSWorkspace.shared.open(url) else {
          throw Issue("No application can open this link.")
        }
      case .app(let name):
        guard try await Self.launchApplication(at: Self.application(name)) else {
          throw Issue("The Mac accepted the launch but the app didn’t come to the front.")
        }
      }
      return
    }
    let endHit = step.op == .drag ? hit(end) : nil
    guard let startHit = hit(start), step.op != .drag || endHit != nil else {
      #if DEBUG
        Self.guardNote = "hit refused: " + Self.describeHit(at: start, background ? app : nil, front)
      #endif
      throw Issue.coveredTarget
    }
    // The recheck compared pixels a moment ago, but a page can move its controls in the time
    // that took, and the click would land on whatever took the reviewed control's place. Read
    // where each control under the point is once more, as the press path does.
    if let cell {
      guard mode == .drive, step.leftClick, !held.active, startHit == cell.ref,
        frame.grid == GridSelection(frame),
        frame.grid?.target(cell.address, in: frame) == cell
      else { throw ViewChanged() }
      guard let target = GridCell(cell.ref) else { throw ViewChanged() }
      if step.plainClick { return try target.select(at: start) }
      // Prefer the cell's own edit action. Only use a physical double
      // click if the surface offers no press. Never retry a dispatched press.
      var actions: CFArray?
      if step.op == .double,
        AXUIElementCopyActionNames(cell.ref, &actions) == .success,
        (actions as? [String])?.contains(kAXPressAction) == true
      {
        guard AXUIElementPerformAction(cell.ref, kAXPressAction as CFString) == .success
        else { throw Issue("Couldn't open the selected cell for editing.") }
        held.edits.open(target, in: frame)
        return
      }
    }
    if step.op == .double, let selected = frame.canvasCell, selected.blank, selected.box.contains(start) {
      guard mode == .drive, !held.active, selected.ownsSurface(startHit) else { throw ViewChanged() }
    }
    let under = frame.controls.filter { $0.rect.contains(start) }
    if let disclosure {
      guard under.count == 1, under.first?.ref == disclosure.ref,
        startHit == disclosure.ref || (elementAttribute(startHit, "AXParent") == disclosure.ref
          && attribute(startHit, "AXRole") as? String == "AXStaticText"),
        Control(disclosure.ref)?.same(as: disclosure) == true
      else { throw ViewChanged(check: "the disclosure is no longer under the point") }
    }
    let moved = under.filter { bounds($0.ref) != $0.rect }
    #if DEBUG
      let guarded = Self.diagnosticOptions["RAYSTEP_NO_MOVE_GUARD"] == nil
      if step.op == .click {
        Self.guardNote =
          "guard: under \(under.map(\.label)) moved \(moved.count) · recheck capture "
          + "\((ContinuousClock.now - frame.captured).ms) ms old · posting at "
          + "\(Int(Date().timeIntervalSince1970 * 1000))" + (guarded ? "" : " · guard off")
      }
    #else
      let guarded = true
    #endif
    if guarded, step.op != .move, !moved.isEmpty {
      throw ViewChanged(check: "a control under the point moved")
    }
    if step.plainClick, intendedLink == nil, under.count > 1, under.allSatisfy({ $0.linkHash != nil }) {
      throw ViewChanged(check: "ambiguous links")
    }
    if step.plainClick, let link = intendedLink ?? Frame.smallest(under), link.linkHash != nil {
      guard let current = under.first(where: { $0.alike(link) && lies(startHit, in: $0.ref) }),
        Control(current.ref)?.same(as: current) == true
      else { throw ViewChanged(check: "the link changed or was covered") }
    }
    var enteringGrid: GridCell?
    if background, step.plainClick {
      var node: AXUIElement?
      if AXUIElementCopyElementAtPosition(app, Float(start.x), Float(start.y), &node) == .success,
        let node, !secure(node), inFocusedWindow(node, front)
      {
        let role = attribute(node, "AXRole") as? String ?? ""
        // A direct selection can leave the keyboard in a separate field.
        // Enter a grid with a click. Once inside, select cells directly.
        if role == "AXCell", let cell = GridCell(node) {
          guard node == startHit else { throw ViewChanged() }
          if frame.keyboardFocus == cell.table {
            try cell.select(at: start)
            return
          }
          enteringGrid = cell
        }
        // Selecting a zero-length range can focus a covered text field and
        // place the caret in one operation. Check both before accepting it.
        if !held.active, under.count == 1, let field = under.first, field.ref == node,
          node == startHit,
          let placed = try await field.placeWebInsertion(at: start, refresh: {
            refreshBrowserField(field)
          })
        {
          try checkFocus(node)
          held.edits.record(field, in: frame)
          held.selection = .range(placed)
          return
        }
        // Focus alone can leave an old caret in place. Deliver the actual
        // click for an existing editor whose insertion point is uncertain.
        if ["AXTextField", "AXTextArea"].contains(role),
          !under.contains(where: { $0.ref == node && $0.webField && $0.valueHash != "".hashValue }),
          AXUIElementSetAttributeValue(node, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            == .success
        {
          if let field = under.first(where: { CFEqual($0.ref, node) }) {
            if field.editable, field.valueHash != nil, !Browsers.all.contains(bundle),
              ExpandedAccess.chromium(of: running) == nil, !field.webField
            {
              held.selection = .cursor(try field.placeInsertion(at: start))
            } else {
              held.edits.record(field, in: frame)
            }
          } else if let field = Control(node) {
            held.edits.record(field, in: frame)
          }
          return
        }
        // A press on a canvas, image or group reports success but lands at the element's
        // corner, not the point asked for. Those get the window-addressed click below, which
        // lands on the exact point in Chromium and Electron windows behind the front app.
        if Control.pressRoles.contains(role),
          AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
        {
          return
        }
      }
    }
    func postToWindow(_ raw: CGEvent?) throws {
      // The picker identifies an app for the whole session. AppKit needs
      // the actual window number from this specific, revalidated frame.
      let number = followsApp ? frame.followedID ?? 0 : id
      guard number > 0, number <= UInt32.max, area == frame.bounds, let raw,
        let kind = NSEvent.EventType(rawValue: UInt(raw.type.rawValue))
      else { throw stale }
      // A Quartz event posted straight to another process has no AppKit window number.
      // The receiving window expects local coordinates from the top left, but NSEvent
      // flips y around the main screen when building an event for a foreign window.
      let offset = CGPoint(
        x: raw.location.x - area.minX,
        y: CGDisplayBounds(CGMainDisplayID()).height - (raw.location.y - area.minY))
      guard
        let event = NSEvent.mouseEvent(
          with: raw.type == .scrollWheel ? .mouseMoved : kind, location: offset,
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: Int(number), context: nil, eventNumber: 0,
          clickCount: Int(raw.getIntegerValueField(.mouseEventClickState)), pressure: 1)?.cgEvent
      else { throw stale }
      if raw.type == .scrollWheel {
        event.type = .scrollWheel
        for field: CGEventField in [
          .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
          .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
          .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
          .scrollWheelEventIsContinuous,
        ] {
          event.setIntegerValueField(field, value: raw.getIntegerValueField(field))
        }
      } else {
        event.setIntegerValueField(
          .mouseEventButtonNumber, value: raw.getIntegerValueField(.mouseEventButtonNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
        event.setIntegerValueField(
          .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
      }
      event.flags = held.flags
      event.postToPid(pid)
    }
    if step.op == .scroll {
      if let (link, requested) = frame.linkReveal {
        guard step == requested, !background, !held.active, let window = frame.window, CFEqual(window, front),
          link.matches(frame, at: link.position) else { throw ViewChanged() }
        try Task.checkCancellation()
        guard AXUIElementPerformAction(link.ref, "AXScrollToVisible" as CFString) == .success
        else { throw Issue("The page did not confirm the scroll request. No press sent.") }
        return
      }
      if background, let scrollProbe {
        if try await scrollProbe.revealRow(in: self, from: frame, at: start) { return }
        // A covered renderer can replay a queued wheel when it becomes visible.
        if !launchedInBackground, browserCovered(in: frame) { throw Issue.coveredBrowser }
      }
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
        wheel1: Int32(step.verticalScroll(height: frame.bounds.height)),
        wheel2: Int32(step.dx ?? 0),
        wheel3: 0)
      event?.location = start
      if id == 0 || area != frame.bounds {
        guard !background, let event else { throw stale }
        event.flags = held.flags
        event.post(tap: .cghidEventTap)
      } else {
        #if DEBUG
          if Self.dropBackgroundWheel, background { return }
        #endif
        try postToWindow(event)
      }
      if background, scrollProbe?.trackingRows == true {
        try await Task.sleep(for: .milliseconds(40))
        refreshAccessibility(at: start)
      }
      return
    }
    let mouseButton =
      held.mouseButton ?? HeldInput.button(step.op == .right ? "right" : step.button)
    let events = HeldInput.events(mouseButton)
    func mouse(_ type: CGEventType, _ pos: CGPoint, _ taps: Int = 1) throws {
      guard
        let e = CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: pos, mouseButton: mouseButton
        )
      else { throw stale }
      e.setIntegerValueField(.mouseEventClickState, value: Int64(taps))
      e.flags = held.flags
      if background { try postToWindow(e) } else { e.post(tap: .cghidEventTap) }
    }
    func drag(canvas: Bool) async throws {
      let revision = held.revision
      try mouse(held.drag ?? .mouseMoved, start)
      try mouse(events.down, start)
      var position = start
      do {
        // Give the receiver time to start tracking. Posting a burst can coalesce
        // all movement into one jump, skipping the drag target entirely.
        let samples = canvas ? 20 : 12
        // A canvas kept every sample after 16 ms. Keep the longer hold for drag-and-drop.
        let first = background ? (canvas ? 16 : 45) : 60
        // At 8 ms AppKit sometimes merged brush movements. At 9 ms it kept all 20.
        let interval = background ? (canvas ? 9 : 8) : 12
        for j in 1...samples {
          try await Task.sleep(for: .milliseconds(j == 1 ? first : interval))
          guard held.revision == revision, !running.isTerminated,
            background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
          else { throw ViewChanged(duringDrag: true) }
          if j == 1 || j == samples {
            guard bounds(front as! AXUIElement) == area,
              let focused = attribute(app, "AXFocusedWindow"), CFEqual(focused, front),
              hit(end) != nil
            else { throw ViewChanged(duringDrag: true) }
          }
          // Give a smoothed brush time to catch up before the release.
          let fraction = CGFloat(j) / CGFloat(samples)
          let t = canvas ? 1 - pow(1 - fraction, 3) : fraction
          position = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
          try mouse(events.drag, position)
        }
        // Some receivers read the live button state as they process each move.
        // Releasing immediately can turn the last segment into a hover.
        if !background {
          try await Task.sleep(for: .milliseconds(32))
          guard held.revision == revision, !running.isTerminated,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
          else { throw ViewChanged(duringDrag: true) }
        }
        try mouse(events.up, end)
      } catch {
        if !canvas { try? mouse(events.drag, start) }
        try? mouse(events.up, canvas ? position : start)
        throw error
      }
    }
    func direct(
      to finish: CGPoint, documentID: CGWindowID? = nil, _ send: () async throws -> Void
    ) async throws {
      // A browser launched without activation can ignore the first gesture.
      // Reuse the local key-window route, without a preliminary click.
      let web =
        launchedInBackground && !running.isActive && [.click, .double, .drag].contains(step.op)
      guard let number = documentID ?? (web ? keyWindow : nil) else { return try await send() }
      let file =
        documentID == nil ? attribute(front as! AXUIElement, "AXDocument") as? String : document
      try await SkyLight.asKeyWindow(number, in: running) {
        let fresh = try await capture()
        try checkKeyWindow(fresh, file: file, web: documentID == nil)
        let path = frame.contactArea(from: start, to: finish)
        guard !Pixels.differ(frame.jpeg, fresh.jpeg, in: frame.imageArea(path)),
          hit(start) == startHit, hit(finish) == (endHit ?? startHit)
        else { throw ViewChanged() }
        try Task.checkCancellation()
        try await send()
      }
    }
    if let cell = enteringGrid, let number = documentWindow {
      try await direct(to: start, documentID: number) {
        try mouse(.mouseMoved, start)
        try mouse(events.down, start)
        try mouse(events.up, start)
      }
      guard cell.selected, let focus = attribute(app, "AXFocusedUIElement"),
        CFEqual(focus, cell.table)
      else {
        throw Issue("The grid didn’t take keyboard focus. Check the selection before typing.")
      }
      return
    }
    if step.op == .drag {
      let canvas = CFEqual(startHit, front) && endHit == startHit
      try await direct(to: end, documentID: canvas ? documentWindow : nil) {
        try await drag(canvas: canvas)
      }
      if background {
        try await Task.sleep(for: .milliseconds(160))
        let after = try await capture()
        let image = CGRect(origin: .zero, size: frame.pixels)
        guard after.identity == frame.identity, after.masks == frame.masks,
          Pixels.changedAlongDrag(
            frame.jpeg, after.jpeg, from: step.location(in: image),
            to: step.location(in: image, end: true))
        else { throw Issue.dragUnconfirmed }
        observed(after)
      }
      return
    }
    let editor = !background && step.plainClick && under.count == 1
      ? under.first.flatMap(WebEdit.init) : nil
    var replacement: Control?
    try await direct(to: start) {
      try mouse(held.drag ?? .mouseMoved, start)
      if step.op == .move { return }
      let count = step.count ?? (step.op == .double ? 2 : 1)
      #if DEBUG
        let confirmsPress = Self.diagnosticOptions["RAYSTEP_NO_PRESS_CHECK"] == nil
      #else
        let confirmsPress = true
      #endif
      for i in 1...count {
        try mouse(events.down, start, i)
        // A click takes about 20-30 ms to reach an app, and a page can move its controls in that
        // time, after every check above. Buttons act on release, so hold the press until it has
        // arrived, look once more, and if a control that was under the point has left it, release
        // away from the point. A hover lift or a pressed button shrinking still contains it. The
        // release comes without a drag before it, so nothing under the press is dragged.
        if confirmsPress, count == 1, step.op == .click, !under.isEmpty {
          let away = CGPoint(x: frame.bounds.midX, y: frame.bounds.minY + 6)
          do {
            try await Task.sleep(for: .milliseconds(40))
          } catch {
            try? mouse(events.up, away, i)
            throw error
          }
          if under.contains(where: { !(bounds($0.ref)?.contains(start) ?? false) }) {
            try mouse(events.up, away, i)
            // A text box can hand focus to a new suggestions widget on
            // mouse-down. Never release over a replacement or press twice.
            // Keep focus only if the same unchanged field owns the point.
            if let editor, editor.field.valueHash == "".hashValue,
              let next = try? await currentState().0, next.identity == frame.identity,
              let field = editor.replacement(in: next), field.valueHash == editor.field.valueHash,
              field.rect.contains(start), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let owner = hit(start), lies(owner, in: field.ref)
            {
              replacement = field
              return
            }
            throw ViewChanged(
              releasedAway: true, check: "the target moved as the press arrived, released away")
          }
        }
        try mouse(events.up, start, i)
      }
    }
    if background || cell != nil, step.op == .double, let opened = GridCell(startHit) {
      held.edits.open(opened, in: frame)
    } else if step.leftClick, let field = replacement ?? frame.actionTarget(step) {
      held.edits.record(field, in: frame, webEdit: replacement == nil ? editor : nil)
    }
    if !background, step.op == .double {
      // An editable selection can appear only after both mouse-ups, for
      // example in a grid. This is a capture hint, never permission to type.
      let until = ContinuousClock.now + .milliseconds(80)
      repeat {
        try await Task.sleep(for: .milliseconds(10))
        guard let focus = attribute(app, "AXFocusedUIElement"),
          CFGetTypeID(focus) == AXUIElementGetTypeID()
        else { continue }
        let item = focus as! AXUIElement
        if let area = bounds(item), area.contains(start), inFocusedWindow(item, front),
          !secure(item), let live = Control(item), live.focused, live.writableValue,
          let range = live.selectedRange,
          range.length > 0 || live.valueHash == "".hashValue
        { break }
      } while ContinuousClock.now < until
    }
  }
}

@_spi(Raystep) public func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
  var value: CFTypeRef?
  AXUIElementCopyAttributeValue(element, key as CFString, &value)
  return value
}
@_spi(Raystep) public func elementAttribute(_ node: AXUIElement, _ key: String) -> AXUIElement? {
  guard let ref = attribute(node, key), CFGetTypeID(ref) == AXUIElementGetTypeID() else {
    return nil
  }
  return (ref as! AXUIElement)
}
// AppKit reports the sheet as focused but the parent as its controls’ AXWindow.
// Require a real ancestor match. A sibling in the window underneath must fail.
#if DEBUG
  extension Target {
    /// What Accessibility found at `point` and how it relates to `front`, for the eval's trace.
    public static func describeHit(at point: CGPoint, _ app: AXUIElement?, _ front: CFTypeRef) -> String {
      var node: AXUIElement?
      let code = AXUIElementCopyElementAtPosition(
        app ?? AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &node)
      guard code == .success, let node else { return "no element (\(code.rawValue))" }
      var pid: pid_t = 0
      AXUIElementGetPid(node, &pid)
      let role = attribute(node, "AXRole") as? String ?? "?"
      let window = attribute(node, "AXWindow")
      var depth = 0
      var cursor = node
      var reached = false
      while depth < 200, let up = attribute(cursor, "AXParent"),
        CFGetTypeID(up) == AXUIElementGetTypeID()
      {
        depth += 1
        if CFEqual(up, front) { reached = true; break }
        cursor = up as! AXUIElement
      }
      return "\(role) pid \(pid) window \(window == nil ? "none" : CFEqual(window, front) ? "front" : "other")"
        + " parents \(depth) \(reached ? "reached the window" : "never reached the window")"
        + " at \(Int(point.x)),\(Int(point.y))"
    }
  }
#endif

private func inFocusedWindow(_ item: AXUIElement, _ front: CFTypeRef) -> Bool {
  if CFEqual(item, front) { return true }
  if let parent = attribute(item, "AXWindow"), CFEqual(parent, front) { return true }
  // Finder’s inline rename field belongs to no window: its parent is the app itself. Accept
  // such an editor only when it lies wholly inside the focused window. Callers have already
  // checked that window is the selected one and that its app receives the keys.
  if attribute(item, "AXWindow") == nil,
    let parent = attribute(item, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID(),
    attribute(parent as! AXUIElement, "AXRole") as? String == "AXApplication",
    let area = bounds(front as! AXUIElement), let rect = bounds(item), area.contains(rect)
  {
    return true
  }
  // A sheet can name its parent window while it sits inside it. Its parents show where it is.
  var node = item
  for _ in 0..<16 {
    guard let next = attribute(node, "AXParent"), CFGetTypeID(next) == AXUIElementGetTypeID() else {
      return false
    }
    if CFEqual(next, front) { return true }
    node = next as! AXUIElement
  }
  return false
}
private func documentEditor(_ field: AXUIElement) -> Bool {
  guard attribute(field, "AXRole") as? String == "AXTextArea",
    let area = elementAttribute(field, "AXParent"),
    attribute(area, "AXRole") as? String == "AXScrollArea",
    let window = elementAttribute(area, "AXParent")
  else { return false }
  return attribute(window, "AXRole") as? String == "AXWindow"
}
private func linkedTitle(_ linked: CFTypeRef?) -> String? {
  if let linked, CFGetTypeID(linked) == AXUIElementGetTypeID() {
    var label = linked as! AXUIElement
    // AppKit can link the label's wrapper. Never source a title from an editable value.
    if attribute(label, "AXRole") as? String == "AXUnknown",
      let children = attribute(label, "AXChildren") as? [AXUIElement], children.count == 1
    {
      label = children[0]
    }
    if attribute(label, "AXRole") as? String == "AXStaticText",
      let title = attribute(label, "AXValue") as? String, !title.isEmpty
    {
      return title
    }
  }
  return nil
}
private let labelKeys = ["AXTitle", "AXDescription", "AXTitleUIElement", "AXPlaceholderValue"]
private func fieldLabels(_ read: @escaping (String) -> CFTypeRef?) -> some Sequence<String> {
  labelKeys.lazy.compactMap { key in
    key == "AXTitleUIElement" ? linkedTitle(read(key)) : read(key) as? String
  }
}
/// Read non-content attributes together. The same protection checks apply when
/// walking a large document and when checking a single control just before input.
struct ElementInfo {
  let role: String, subrole: String?, protected: Bool
  let children: [AXUIElement]
  let rect: CGRect?
  private static let fields = ["AXRole", "AXSubrole", "AXProtectedContent"]
  private static let branch = fields + ["AXChildren"]
  private static let visible = branch + ["AXPosition", "AXSize"]

  private static func inspect(_ element: AXUIElement, _ keys: [String]) throws -> [AnyObject] {
    var result: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
      let values = result as? [AnyObject], values.count == keys.count
    else { throw CaptureIssue.focusUnknown }
    // A timeout on a privacy attribute must never mean a field is public.
    for (key, value) in zip(keys, values) where CFGetTypeID(value) == AXValueGetTypeID() {
      if key == "AXPosition" || key == "AXSize" { continue }
      var error = AXError.failure
      guard AXValueGetValue(value as! AXValue, .axError, &error)
      else { throw CaptureIssue.focusUnknown }
      if error == .attributeUnsupported || error == .noValue { continue }
      // AppKit document editors can advertise a description but return
      // kAXErrorFailure for it, even on a direct read. Never ignore a timeout
      // or an error on the role, secure state or other labels.
      guard error == .failure, key == "AXDescription", documentEditor(element)
      else { throw CaptureIssue.focusUnknown }
    }
    return values
  }

  init(_ element: AXUIElement, tree: Bool = false, geometry: Bool = false) throws {
    let values = try Self.inspect(element, geometry ? Self.visible : tree ? Self.branch : Self.fields)
    role = values[0] as? String ?? ""
    subrole = values[1] as? String
    children = tree || geometry ? values[3] as? [AXUIElement] ?? [] : []
    rect = geometry ? readBounds { $0 == "AXPosition" ? values[4] : values[5] } : nil
    if role == "AXSecureTextField" || subrole == "AXSecureTextField" || values[2] as? Bool == true {
      protected = true
    } else if ControlLabel.field(role) {
      let labels = try Self.inspect(element, Self.labels)
      // Identifiers and help are privacy hints only. Keep them out of the control list.
      protected = fieldLabels { key in Self.labels.firstIndex(of: key).map { labels[$0] } }
        .contains(where: CaptureScope.sensitiveLabel)
        || labels.dropFirst(labelKeys.count).contains {
          ($0 as? String).map(CaptureScope.sensitiveLabel) == true
        }
    } else {
      protected = false
    }
  }

  private static let labels = labelKeys + ["AXDOMIdentifier", "AXIdentifier", "AXHelp"]
}
@_spi(Raystep) public func secure(_ element: AXUIElement) -> Bool {
  (try? ElementInfo(element).protected) ?? true
}
@_spi(Raystep) public func bounds(_ element: AXUIElement) -> CGRect? {
  readBounds { attribute(element, $0) }
}
private func readBounds(_ read: (String) -> CFTypeRef?) -> CGRect? {
  guard let p = read("AXPosition"), let s = read("AXSize"),
    CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
  else { return nil }
  var origin = CGPoint.zero
  var size = CGSize.zero
  guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
    AXValueGetValue(s as! AXValue, .cgSize, &size)
  else { return nil }
  return CGRect(origin: origin, size: size)
}
@_spi(Raystep) public struct Control {
  public let ref: AXUIElement, rect: CGRect, label: String
  public let focused: Bool, editable: Bool
  // Compare edits locally. Never put field values into labels or tool results.
  public let valueHash: Int?
  // A link can change its destination without changing a single pixel.
  public let linkHash: Int?
  public let linkMenuOpen: Bool?
  public let choice: Int?
  let expansion: Bool?
  public let selection: CFTypeRef?
  public let selectedTab: Bool
  /// Roles whose press does the same thing wherever on the control the pointer would land.
  public static let pressRoles: Set<String> = [
    "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXPopUpButton",
    "AXDisclosureTriangle",
  ]
  public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
  public init?(_ element: AXUIElement) {
    guard let info = try? ElementInfo(element) else { return nil }
    self.init(element, checked: info)
  }
  private static let commonKeys = ["AXPosition", "AXSize", "AXEnabled"] + labelKeys
  private static let optionKeys = commonKeys + ["AXValue", "AXSelected"]
  private static let choiceKeys = commonKeys + ["AXValue"]
  private static let buttonKeys = commonKeys + ["AXExpanded"]
  private static let linkKeys = commonKeys + ["AXURL", "AXHasPopup", "AXExpanded"]
  private static let textKeys = commonKeys + ["AXFocused", "AXValue", "AXSelectedTextRange"]
  // Both the tree walk and individual spot checks must confirm that the
  // field is safe before the batch can include its value.
  fileprivate init?(_ element: AXUIElement, checked info: ElementInfo) {
    guard !info.protected else { return nil }
    let role = info.role == "AXButton" && info.subrole == "AXSwitch" ? "AXCheckBox" : info.role
    // Some listboxes expose each option as static text, with its visible
    // name in AXValue. Ordinary text (including text inside an editor) is
    // never a control. Recheck the parent and action on dispatch too.
    let option = role == "AXStaticText"
    if option {
      var actions: CFArray?
      guard let parent = elementAttribute(element, "AXParent"),
        attribute(parent, "AXRole") as? String == "AXList",
        AXUIElementCopyActionNames(element, &actions) == .success,
        (actions as? [String])?.contains(kAXPressAction) == true
      else { return nil }
    }
    let button = option || Self.pressRoles.contains(role)
    guard button || Self.textRoles.contains(role) else { return nil }
    var result: CFArray?
    let read: (String) -> CFTypeRef?
    let keys: [String]
    switch role {
    case "AXStaticText": keys = Self.optionKeys
    case "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle": keys = Self.choiceKeys
    case "AXButton": keys = Self.buttonKeys
    case "AXLink": keys = Self.linkKeys
    default: keys = button ? Self.commonKeys : Self.textKeys
    }
    if AXUIElementCopyMultipleAttributeValues(
      element, keys as CFArray, [], &result) == .success,
      let values = result as? [AnyObject], values.count == keys.count
    {
      read = { key in keys.firstIndex(of: key).map { values[$0] } }
    } else {
      read = { attribute(element, $0) }
    }
    guard let r = readBounds(read),
      !r.isEmpty
        || ((role == "AXTextField" || role == "AXTextArea")
          && read("AXFocused") as? Bool == true
          && !secure(element)),
      read("AXEnabled") as? Bool != false
    else { return nil }
    let title = fieldLabels(read).first(where: { !$0.isEmpty })
      ?? (option ? read("AXValue") as? String : nil) ?? ""
    if option, title.isEmpty || title.count > 100 || CaptureScope.sensitiveLabel(title) { return nil }
    ref = element
    rect = r
    let clean = title.components(separatedBy: .controlCharacters.union(.newlines))
      .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    label = role + " " + clean.prefix(100)
    editable = ControlLabel.field(role)
    focused = editable && read("AXFocused") as? Bool == true
    valueHash = editable ? (read("AXValue") as? String)?.hashValue : nil
    if role == "AXLink", let url = read("AXURL") as? URL, url.scheme == "https", url.host != nil {
      linkHash = url.absoluteString.hashValue
      linkMenuOpen = read("AXHasPopup") as? Bool == true ? read("AXExpanded") as? Bool : nil
    } else {
      linkHash = nil
      linkMenuOpen = nil
    }
    if focused, let range = read("AXSelectedTextRange"),
      CFGetTypeID(range) == AXValueGetTypeID(), AXValueGetType(range as! AXValue) == .cfRange
    { selection = range } else { selection = nil }
    if option {
      choice = (read("AXSelected") as? Bool).map { $0 ? 1 : 0 }
    } else {
      choice = role == "AXRadioButton" || role == "AXCheckBox" ? read("AXValue") as? Int : nil
    }
    if role == "AXDisclosureTriangle" {
      expansion = read("AXValue") as? Bool
    } else {
      expansion = role == "AXButton" ? read("AXExpanded") as? Bool : nil
    }
    if role == "AXRadioButton", choice == 1,
      let parent = attribute(element, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID()
    {
      // Some tab strips expose the tab's subrole instead of a tab group.
      // A selected tab in the document must never identify the browser tab.
      let tab = attribute(parent as! AXUIElement, "AXRole") as? String == "AXTabGroup"
        || attribute(element, "AXSubrole") as? String == "AXTabButton"
      selectedTab = tab && Self.webArea(above: element) == nil
    } else {
      selectedTab = false
    }
  }
  public var addressBar: Bool { label.lowercased() == "axtextfield address and search bar" }
  public var displayName: String {
    let parts = label.split(separator: " ", maxSplits: 1)
    let kind =
      switch parts.first {
      case "AXButton": "button"
      case "AXRadioButton": "option"
      case "AXCheckBox": "checkbox"
      case "AXLink": "link"
      case "AXMenuItem": "menu item"
      case "AXStaticText": "option"
      case "AXPopUpButton": "menu"
      default: editable ? "field" : "control"
      }
    return parts.count > 1 ? "“" + String(parts[1]) + "” " + kind : "the " + kind
  }
  public var caret: CGRect? {
    var result: CFTypeRef?
    var position = CGRect.zero
    let area = label.hasPrefix("AXTextArea")
    guard focused, area || label.hasPrefix("AXTextField "), valueHash != nil,
      area || rect.height <= 60,
      let selection, selectedRange?.length == 0,
      AXUIElementCopyParameterizedAttributeValue(
        ref, kAXBoundsForRangeParameterizedAttribute as CFString, selection, &result) == .success,
      let result, CFGetTypeID(result) == AXValueGetTypeID(),
      AXValueGetValue(result as! AXValue, .cgRect, &position),
      position.width <= 2, position.height > 0, (rect.minX...rect.maxX).contains(position.midX),
      area
        ? (rect.minY - position.height...rect.maxY).contains(position.midY)
        : abs(position.midY - rect.midY) <= rect.height
    else { return nil }
    // A text area’s own frame can start a line below its first caret position, and some
    // apps report the caret a line high. Cover the reported line and the one below it.
    if area {
      return CGRect(
        x: position.midX - 3, y: position.minY - 2, width: 6, height: position.height * 2 + 4)
    }
    // AppKit can report the range one line above the caret in single-line fields.
    return CGRect(x: position.midX - 3, y: rect.minY, width: 6, height: rect.height).intersection(
      rect)
  }
  public var fieldName: String {
    ControlLabel.normalized(String(label.drop(while: { $0 != " " })))
  }
  // An ungrouped live search can listen for keys without providing a
  // submit action. This signal must never authorise pressing Return.
  public var searchInput: Bool {
    guard editable, !keyboardOnly, !addressBar else { return false }
    let name = fieldName
    return name == "search" || name.hasPrefix("search ")
      || attribute(ref, "AXSubrole") as? String == "AXSearchField"
  }
  public var searchBox: Bool {
    searchInput && (fieldName == "search" || searchArea != nil)
  }
  public var searchButton: Bool {
    guard label.hasPrefix("AXButton ") else { return false }
    let name = ControlLabel.normalized(label)
    if name == "axbutton search" { return true }
    if name == "axbutton submit search" { return true }
    if name == "axbutton go" {
      return searchArea.flatMap { attribute($0, "AXSubrole") as? String } == "AXLandmarkSearch"
    }
    guard name.hasPrefix("axbutton search "), let area = webArea,
      let host = (attribute(area, "AXURL") as? URL)?.host?.lowercased()
    else { return false }
    return name == "axbutton search " + host
      || (host.hasPrefix("www.") && name == "axbutton search " + host.dropFirst(4))
  }
  public var searchArea: AXUIElement? {
    var node = ref
    var form: AXUIElement?
    for _ in 0..<32 {
      guard let parent = elementAttribute(node, "AXParent") else { break }
      node = parent
      let kind = attribute(node, "AXSubrole") as? String
      if kind == "AXLandmarkSearch" { return node }
      if form == nil, kind == "AXLandmarkForm" || attribute(node, "AXRoleDescription") as? String == "form" {
        form = node
      }
      if attribute(node, "AXRole") as? String == "AXWebArea" { return form }
    }
    return nil
  }
  public func hasText(_ text: String?) -> Bool {
    guard let text, !secure(ref) else { return false }
    return attribute(ref, "AXValue") as? String == text
  }
  public var webField: Bool { webArea != nil }
  public var webArea: AXUIElement? { Self.webArea(above: ref) }
  fileprivate static func webArea(above ref: AXUIElement) -> AXUIElement? {
    var item = ref
    for _ in 0..<32 {
      guard let parent = elementAttribute(item, "AXParent") else { break }
      item = parent
      let role = attribute(item, "AXRole") as? String
      if role == "AXWebArea" { return item }
      if role == "AXWindow" { break }
    }
    return nil
  }
  // An AX selection is a UTF-16 range. Keep the prediction only through
  // the local readback, never in the action receipt or planner history.
  public func expectedText(after step: Step, replacing: Bool) throws -> String? {
    guard step.op == .type, editable, let text = step.text else { return nil }
    if replacing { return text }
    return try inserting(text)
  }
  public func inserting(_ text: String) throws -> String? {
    // An empty web field holds just the text afterwards, even if focus only just moved to it.
    // Native fields can complete what was typed, so only a focused one is predicted.
    guard let valueHash, focused || webField else { return nil }
    guard !secure(ref), let value = attribute(ref, "AXValue") as? String,
      value.hashValue == valueHash
    else { throw ViewChanged() }
    if value.isEmpty { return text }
    if emptyWebLine { return text + "\n" }
    guard focused else { return nil }
    guard let range = selectedRange, range.location <= value.utf16.count,
      range.length <= value.utf16.count - range.location,
      let indices = Range(NSRange(location: range.location, length: range.length), in: value)
    else { return nil }
    return value.replacingCharacters(in: indices, with: text)
  }
  public func same(
    as other: Control, ignoringLabelsOutside area: CGRect? = nil, allowWidening: Bool = false,
    sameFormDocument: Bool = false
  ) -> Bool {
    let distant = !editable && !other.editable && area?.intersects(rect) == false
    // A native tab's description can gain a live memory reading. The
    // document itself identifies the page when comparing form state.
    let tab = sameFormDocument && selectedTab && other.selectedTab
    // Some empty fields expand horizontally on focus. Only a direct write
    // to this same field can follow it. A click or Return still needs a new plan.
    let wider = allowWidening && other.rect.width > rect.width && other.rect.height == rect.height
      && other.rect.contains(rect) && focused && selection != nil && valueHash == "".hashValue
      && label.hasPrefix("AXTextField ") && !keyboardOnly && !addressBar
      && webField && other.writableValue
    return (label == other.label || distant || tab) && (rect == other.rect || wider) && CFEqual(ref, other.ref)
      && focused == other.focused && valueHash == other.valueHash && linkHash == other.linkHash
      && choice == other.choice && expansion == other.expansion && linkMenuOpen == other.linkMenuOpen
      && CFEqual(selection ?? kCFNull, other.selection ?? kCFNull)
  }
}
@_spi(Raystep) public struct Frame {
  public init(
    jpeg: Data, bounds: CGRect, controls: [Control], captured: ContinuousClock.Instant,
    document: AXUIElement? = nil, documentTitle: Int? = nil,
    window: AXUIElement? = nil, followedID: UInt64? = nil, keyboardFocus: AXUIElement? = nil,
    pixelSource: PixelSource = .captured, masks: [CGRect] = []
  ) {
    self.window = window
    self.document = document
    self.documentTitle = documentTitle
    self.followedID = followedID
    self.keyboardFocus = keyboardFocus
    self.pixelSource = pixelSource
    self.masks = masks
    self.jpeg = jpeg
    self.bounds = bounds
    self.controls = controls
    self.captured = captured
  }
  public var jpeg: Data
  public let bounds: CGRect, controls: [Control], captured: ContinuousClock.Instant
  public var dialog: CGRect?
  var linkReveal: (PageLookup, Step)?
  public var dialogOwner: AXUIElement?
  // Readback only. This never makes controls behind a dialog actionable.
  var searchListOwner: AXUIElement?
  static func attachedSearchList(
    _ list: CGRect, below field: CGRect, modal: Bool?, otherPanels: [CGRect] = []
  ) -> Bool {
    modal == false && !list.isEmpty && !field.isEmpty && !otherPanels.contains(where: field.intersects)
      && abs(list.minX - field.minX) <= 2
      && list.minY >= field.maxY && list.minY - field.maxY <= 4
  }
  public var document: AXUIElement?
  public var documentTitle: Int?
  var pageAddress: PageAddress?
  public var grid: GridSelection?
  public var canvasCell: CanvasCell?
  public var ambiguousCanvas = false
  public var editingAddress: GridAddress?
  public var revealChoices: Step?
  public var window: AXUIElement?
  public var followedID: UInt64?
  public var withoutCaret: Data?
  public var keyboardFocus: AXUIElement?
  public var keyboardField: Control?
  public var formControls: [Control] { keyboardField.map { controls + [$0] } ?? controls }
  /// Where `jpeg` came from. A frame read for its controls alone has no pixels, and one the
  /// recheck proved unchanged carries the planning capture's.
  public enum PixelSource { case captured, proven, absent }
  public var pixelSource = PixelSource.captured
  /// Private fields covered in the image, and the insertion point covered in `withoutCaret`.
  public var masks: [CGRect] = []
  public var maskMargin: CGFloat = 7
  public var caret: CGRect?
  #if DEBUG
    public var timing = CaptureTiming()
    public var gameKeys = Set<String>()
  #endif
  public struct ViewIdentity: Equatable {
    public let bounds: CGRect
    public let window, tab: AXUIElement?
    public let followedID: UInt64?
  }
  public var identity: ViewIdentity {
    ViewIdentity(
      bounds: bounds, window: window, tab: controls.first(where: \.selectedTab)?.ref,
      followedID: followedID)
  }
  public func selectedNewTab(since previous: Frame?) -> Bool {
    guard let previous, let window, window == previous.window,
      let old = previous.identity.tab, let current = identity.tab, old != current
    else { return false }
    return controls.contains { $0.ref == old } && !previous.controls.contains { $0.ref == current }
  }
  public var application: String? {
    var process: pid_t = 0
    guard let window, AXUIElementGetPid(window, &process) == .success else { return nil }
    return NSRunningApplication(processIdentifier: process)?.bundleIdentifier
  }
  public func owns(_ front: CFTypeRef) -> Bool {
    guard let window else { return false }
    if CFEqual(window, front) { return true }
    return attribute(front as! AXUIElement, "AXRole") as? String == "AXSheet"
      && attribute(front as! AXUIElement, "AXWindow").map { CFEqual(window, $0) } == true
  }
  /// Used only to prioritise uploads. Local input still compares the actual controls and pixels.
  public var context: Int {
    var signature = Hasher()
    func include(_ rect: CGRect) {
      signature.combine(rect.minX)
      signature.combine(rect.minY)
      signature.combine(rect.width)
      signature.combine(rect.height)
    }
    include(bounds)
    signature.combine(followedID)
    if let window { signature.combine(CFHash(window)) }
    for item in controls {
      signature.combine(CFHash(item.ref))
      signature.combine(item.label)
      signature.combine(item.focused)
      signature.combine(item.selectedTab)
      signature.combine(item.choice)
      signature.combine(item.expansion)
      signature.combine(item.linkHash)
      signature.combine(item.linkMenuOpen)
      signature.combine(item.valueHash)
      include(item.rect)
    }
    return signature.finalize()
  }
  public func center(_ item: Control) -> (Int, Int) {
    center(of: item.rect)
  }
  public func center(of rect: CGRect) -> (Int, Int) {
    let x = Int(1000 * (rect.midX - bounds.minX) / bounds.width)
    let y = Int(1000 * (rect.midY - bounds.minY) / bounds.height)
    return (x, y)
  }
  public func position(_ item: Control) -> String {
    let (x, y) = center(item)
    return "x=\(x), y=\(y)"
  }
  public func control(_ step: Step) -> Control? {
    guard let index = step.element, controls.indices.contains(index - 1) else { return nil }
    return controls[index - 1]
  }
  public func group(_ item: Control) -> [Control] {
    let label = ControlLabel.normalized(item.label)
    return controls.filter { ControlLabel.normalized($0.label) == label }
  }
  public func actionTarget(_ step: Step) -> Control? {
    if step.element != nil { return control(step) }
    guard [.click, .double, .type, .key].contains(step.op) else { return nil }
    if let keyboardField, step.op == .type || step.op == .key { return keyboardField }
    let matches = controls.filter { item in
      if step.op == .click || step.op == .double {
        return item.rect.contains(step.location(in: bounds))
      }
      return item.focused
    }
    // Menu links can have overlapping accessibility rectangles. Ask the
    // selected app which one owns this point before reviewing the click.
    if matches.count > 1, step.plainClick, matches.allSatisfy({ $0.linkHash != nil }) {
      var pid: pid_t = 0
      var hit: AXUIElement?
      let point = step.location(in: bounds)
      guard let window, AXUIElementGetPid(window, &pid) == .success,
        AXUIElementCopyElementAtPosition(
          AXUIElementCreateApplication(pid), Float(point.x), Float(point.y), &hit) == .success,
        let hit
      else { return nil }
      let owners = matches.filter { lies(hit, in: $0.ref) }
      return owners.count == 1 ? owners.first : nil
    }
    return matches.count == 1 ? matches.first : nil
  }
  public var chromeTab: AXUIElement? {
    var pid: pid_t = 0
    guard let tab = controls.first(where: \.selectedTab),
      AXUIElementGetPid(tab.ref, &pid) == .success,
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.google.Chrome"
    else { return nil }
    return tab.ref
  }
  public func chromeSearch(_ type: Step, in mode: Mode) throws -> Step {
    guard mode == .drive, type.op == .type else { throw Issue("Choose Drive to type in Chrome.") }
    let page = controls.indices.filter { controls[$0].searchBox }
    let candidates = page.isEmpty ? controls.indices.filter { controls[$0].addressBar } : page
    var pid: pid_t = 0
    guard controls.contains(where: \.selectedTab), candidates.count == 1, let i = candidates.first,
      AXUIElementGetPid(controls[i].ref, &pid) == .success,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.google.Chrome"
    else { throw Issue("Bring the shared Chrome tab to the front and try again.") }
    var step = type
    step.element = i + 1
    return step
  }
  public func matches(_ next: Frame, step: Step, reviewed: Bool = false) -> Bool {
    recheck(next, step: step, reviewed: reviewed) == .same
  }
  /// What the recheck before input found. A frame read without pixels can't settle a check that
  /// compares them, so the recheck then takes a screenshot and asks again.
  public enum Recheck {
    case same, changed, needsPixels
    /// Only pixels changed, all of them faintly: the same view once it holds still.
    case settling
  }
  public func recheck(_ next: Frame, step: Step, reviewed: Bool = false) -> Recheck {
    guard identity == next.identity, grid == next.grid else { return .changed }
    if step.op == .double, let selected = canvasCell, selected.box.contains(step.location(in: bounds)) {
      guard keyboardFocus == next.keyboardFocus, selected == next.canvasCell else { return .changed }
    }
    if step.element == nil, step.op == .key || step.op == .type || step.op == .menu {
      guard keyboardFocus == next.keyboardFocus, canvasCell == next.canvasCell,
        ambiguousCanvas == next.ambiguousCanvas else { return .changed }
    }
    // Find widgets can finish populating unrelated toolbar items during
    // review. For entry alone, require the same focused search field. The
    // value, selection, geometry and matching siblings are checked below.
    if reviewed {
      switch form(next) {
      case .same: break
      case .needsPixels: return .needsPixels
      case .changed, .settling:
        guard step.element == nil, let field = actionTarget(step),
          field.focused, keyboardFocus == field.ref, field.valueHash != nil, !field.keyboardOnly,
          step.isSearchEntry(in: field.label)
        else { return .changed }
      }
    }
    if reviewed, let grid, step.op == .key, step.element == nil, step.text == "delete" {
      return grid.recheck(self, next)
    }
    // A PDF can still be repainting at the end of a zoom. Limit this exception
    // to navigation and selection with exactly the same native controls.
    if step.op == .menu, let path = step.text?.lowercased(),
      ["view > zoom in", "view > zoom out", "edit > select all"].contains(path)
    {
      return window != nil && context == next.context ? form(next) : .changed
    }
    // A clock or animated page does not affect the destination of a blank tab.
    if step.op == .key, step.text == "cmd+t", chromeTab != nil { return .same }
    // Some editors expose keyboard focus through a zero-width text area,
    // separate from the controls that are big enough to click.
    if step.navigationKey, keyboardFocus != nil { return form(next) }
    // A clock or blinking caret can animate in an unchanged view. This
    // exception is limited to navigation, never arbitrary keys or clicks.
    // If a live feed changes the layout elsewhere, check the scroll's
    // destination as precisely as a click before discarding the step.
    if step.op == .scroll {
      guard window != nil else { return .changed }
      if controls.count == next.controls.count,
        zip(controls, next.controls).allSatisfy({ $0.rect == $1.rect })
      { return .same }
      return targetArea(next, step: step) ?? .changed
    }
    // A blinking caret is common while committing a cell. Tab can use
    // the same native editor, selection, contents and all unchanged controls.
    if step.op == .key, step.text == "tab", !reviewed, window != nil, document == nil,
      dialog == nil, next.dialog == nil, sameControls(as: next), let field = steadyField(next),
      field.selection != nil, unmasked(field.rect), GridCell.enclosing(field)?.selected == true
    { return form(next) }
    // A drawing surface may animate a caret, collaborator or save badge
    // while leaving a cell. The selection, editor, value bar and form must all agree.
    if !reviewed, step.op == .key, step.element == nil, ["tab", "shift+tab", "escape", "down"].contains(step.text),
      let editor = canvasCell?.editor
    {
      guard document != nil, document == next.document, documentTitle == next.documentTitle,
        dialog == nil, next.dialog == nil, masks == next.masks,
        let field = steadyField(next), field.ref == editor, field.selection != nil,
        canReference(field), next.canReference(field), !next.newControl(over: field, since: self)
      else { return .changed }
      return form(next)
    }
    if step.navigationKey {
      return window != nil && controls.count == next.controls.count
        && zip(controls, next.controls).allSatisfy { $0.same(as: $1) } ? .same : .changed
    }
    if step.element != nil || step.op == .type
      || (step.op == .key && ["return", "cmd+a", "cmd+z"].contains(step.text ?? ""))
    {
      let old = actionTarget(step)
      let new = next.actionTarget(step)
      if step.element != nil || old != nil || new != nil {
        guard let old, let new else { return .changed }
        let typing = !reviewed && step.op == .type && step.element == nil && keyboardFocus == old.ref
          && bounds.contains(new.rect)
        guard old.same(as: new, allowWidening: typing), !next.newControl(over: new, since: self)
        else { return .changed }
        let rows = group(old)
        let updated = next.group(new)
        guard rows.count == updated.count,
          zip(rows, updated).allSatisfy({ CFEqual($0.ref, $1.ref) })
        else { return .changed }
        // A blinking insertion point changes the screenshot while an edit
        // stays put. Require the same native selection, contents and focus.
        if step.op == .key, step.text == "cmd+a" || step.text == "cmd+z",
          old.focused, old.valueHash != nil, old.selection != nil
        {
          return form(next)
        }
        if step.op == .key && !(old.searchBox || old.addressBar) { return image(next) }
        if step.op == .type && old.valueHash == nil { return image(next) }
        return .same
      }
    }
    if step.op == .drag, !reviewed, window != nil { return dragArea(next, step: step) }
    return targetArea(next, step: step) ?? movementKey(next, step: step) ?? image(next)
  }
  /// The pixel comparison, which needs pixels on both sides.
  private func image(_ next: Frame) -> Recheck {
    guard pixelSource != .absent, next.pixelSource != .absent else { return .needsPixels }
    if sameImage(as: next) { return .same }
    let (old, new) = (withoutCaret ?? jpeg, next.withoutCaret ?? next.jpeg)
    // Ignore a blinking caret in the same focused field. Native focus rings
    // can extend three points past its bounds on a high-resolution display.
    // Only include that border when every control is unchanged.
    if let field = steadyField(next),
      !Pixels.differ(old, new, outside: imageArea(field.rect).insetBy(dx: -4, dy: -4))
        || (field.label.hasPrefix("AXTextField ") && sameControls(as: next)
          && !Pixels.differ(old, new, outside: imageArea(field.rect.insetBy(dx: -3, dy: -3))))
    {
      return .same
    }
    return Pixels.alike(old, new) ? .settling : .changed
  }
  /// The focused field, when it is focused in `next` too with the same text, selection and place.
  private func steadyField(_ next: Frame) -> Control? {
    guard let focus = keyboardFocus, let later = next.keyboardFocus, CFEqual(focus, later),
      let field = controls.first(where: { $0.focused && $0.editable && CFEqual($0.ref, focus) }),
      field.valueHash != nil,
      let now = next.controls.first(where: { CFEqual($0.ref, focus) }), field.same(as: now)
    else { return nil }
    return field
  }
  #if DEBUG
    /// Which part of a recheck differs, for the task eval’s trace.
    public func mismatch(_ next: Frame) -> String {
      let id = identity, other = next.identity
      var parts: [String] = []
      if id.bounds != other.bounds { parts.append("bounds \(id.bounds) → \(other.bounds)") }
      if !Self.same(id.window, other.window) { parts.append("window") }
      if !Self.same(id.tab, other.tab) { parts.append("tab") }
      if id.followedID != other.followedID { parts.append("followed") }
      if !Self.same(keyboardFocus, next.keyboardFocus) { parts.append("focus") }
      if !sameForm(as: next) { parts.append("form") }
      if controls.count != next.controls.count {
        parts.append("controls \(controls.count) → \(next.controls.count)")
      }
      let compared = pixelSource != .absent && next.pixelSource != .absent
      if !compared { parts.append("controls only") }
      if compared, jpeg != next.jpeg {
        parts.append("pixels")
        if let root = Target.diagnosticOptions["RAYSTEP_TEST_ROOT"] {
          let stamp = UUID().uuidString.prefix(6)
          let folder = URL(fileURLWithPath: root)
          try? jpeg.write(to: folder.appendingPathComponent("recheck-\(stamp)-a.jpg"))
          try? next.jpeg.write(to: folder.appendingPathComponent("recheck-\(stamp)-b.jpg"))
          try? withoutCaret?.write(to: folder.appendingPathComponent("recheck-\(stamp)-a-mask.jpg"))
          try? next.withoutCaret?.write(
            to: folder.appendingPathComponent("recheck-\(stamp)-b-mask.jpg"))
          parts.append("saved recheck-\(stamp)")
        }
      }
      if compared, !sameImage(as: next) {
        parts.append(withoutCaret == nil ? "pixels without caret (no caret)" : "pixels without caret")
      }
      if let field = controls.first(where: \.focused)
        ?? keyboardFocus.flatMap(Control.init).flatMap({ $0.focused ? $0 : nil })
      {
        var range = CFRange()
        let selected =
          field.selection.map { CFGetTypeID($0) == AXValueGetTypeID() && AXValueGetValue($0 as! AXValue, .cfRange, &range) } ?? false
        var bounds: CFTypeRef?
        let read = field.selection.map {
          AXUIElementCopyParameterizedAttributeValue(
            field.ref, kAXBoundsForRangeParameterizedAttribute as CFString, $0, &bounds).rawValue
        }
        parts.append(
          "focused \(field.label.prefix(40)) value \(field.valueHash != nil) selection \(selected) "
            + "\(range.location)+\(range.length) bounds \(read.map(String.init) ?? "-") "
            + "\(bounds.map { String(describing: $0) } ?? "-") rect \(field.rect) "
            + "caret \(field.caret.map { "\($0)" } ?? "none") frame \(self.bounds) image "
            + "\(NSBitmapImageRep(data: jpeg)?.pixelsWide ?? 0)")
      } else {
        parts.append("no focused control")
      }
      return parts.isEmpty ? "no difference" : parts.joined(separator: ", ")
    }
    private static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
      switch (a, b) {
      case (nil, nil): return true
      case (let a?, let b?): return CFEqual(a, b)
      default: return false
      }
    }
  #endif
  /// The same pixels apart from a blinking insertion point. A caret that appeared or
  /// disappeared still counts as a change.
  public func sameImage(as next: Frame) -> Bool {
    (withoutCaret ?? jpeg) == (next.withoutCaret ?? next.jpeg)
  }
  /// A stable button can still send a different message after a field edit.
  public func sameResult(as next: Frame) -> Bool {
    identity == next.identity && context == next.context && sameImage(as: next)
  }
  public func supportsProgress(after previous: Frame, step: Step) -> Bool {
    guard step.reviewReason == nil else { return false }
    if step.op == .open {
      guard let name = step.text, case .app(let app) = try? Destination(name),
        let expected = Destination.routineApps[app]
      else { return false }
      return application == expected
    }
    guard let target = previous.actionTarget(step),
      !RiskWords.risky(target.label)
    else { return false }
    if step.op == .type {
      return controls.contains {
        CFEqual(target.ref, $0.ref) && $0.editable && $0.hasText(step.text)
      }
    }
    return step.op == .click || step.op == .press
  }
  public func sameForm(as next: Frame) -> Bool { form(next) == .same }
  /// The same fields and choices. An editable field without a readable value is compared by
  /// its pixels.
  public func form(_ next: Frame) -> Recheck {
    guard identity == next.identity else { return .changed }
    let fields = formControls.filter { $0.editable || $0.choice != nil }
    let latest = next.formControls.filter { $0.editable || $0.choice != nil }
    let samePage = document != nil && document == next.document
      && documentTitle != nil && documentTitle == next.documentTitle
    guard fields.count == latest.count,
      zip(fields, latest).allSatisfy({ $0.same(as: $1, sameFormDocument: samePage) })
    else { return .changed }
    guard fields.contains(where: { $0.editable && $0.valueHash == nil }) else { return .same }
    guard pixelSource != .absent, next.pixelSource != .absent else { return .needsPixels }
    return jpeg == next.jpeg ? .same : .changed
  }
}

/// Bound synthetic holds to one approved sequence. Always post matching key-up events.
@_spi(Raystep) public final class HeldInput {
  public init() {}
  public var edits = FormEdits()
  var submitted: SearchSubmission?

  func checkSubmission(_ next: SearchSubmission?) throws {
    if let next, next == submitted { throw Issue.searchSubmitted }
  }
  /// Bind consecutive edits to the intended selection. A Return only
  /// establishes a new insertion point once the next view proves it.
  public enum TextAnchor {
    case range(Control)
    case cursor(Control)
    case lineBreak(Control, Int)

    var isCursor: Bool {
      if case .range = self { return false }
      return true
    }

    func target(_ current: Control?) -> Control? {
      switch self {
      case .range(let field), .cursor(let field): return field
      case .lineBreak(let field, let expected):
        guard let current, current.ref == field.ref, current.label == field.label,
          current.focused, current.rect == field.rect, current.valueHash == expected,
          let start = field.selectedRange, let end = current.selectedRange,
          end.length == 0, end.location == start.location + 1
        else { return nil }
        return current
      }
    }
  }
  public var selection: TextAnchor?
  public private(set) var revision = 0
  private var keys: [(name: String, up: CGEvent, pid: pid_t)] = []
  private var mouse: (button: CGMouseButton, anchor: CGPoint)?
  var mouseButton: CGMouseButton? { mouse?.button }
  var drag: CGEventType? { mouse.map { Self.events($0.button).drag } }
  private let modifiers: [String: CGEventFlags] = [
    "cmd": .maskCommand, "shift": .maskShift, "ctrl": .maskControl, "option": .maskAlternate,
  ]
  public var flags: CGEventFlags { keys.reduce(CGEventFlags()) { $0.union(modifiers[$1.name] ?? []) } }
  static func button(_ name: String?) -> CGMouseButton {
    name == "right" ? .right : name == "middle" ? .center : .left
  }
  static func events(_ b: CGMouseButton) -> (down: CGEventType, drag: CGEventType, up: CGEventType)
  {
    switch b {
    case .right: return (.rightMouseDown, .rightMouseDragged, .rightMouseUp)
    case .center: return (.otherMouseDown, .otherMouseDragged, .otherMouseUp)
    default: return (.leftMouseDown, .leftMouseDragged, .leftMouseUp)
    }
  }
  public var active: Bool { mouse != nil || !keys.isEmpty }
  private func liftMouse(at position: CGPoint, cancelling: Bool) {
    guard let mouse else { return }
    self.mouse = nil
    let events = Self.events(mouse.button)
    for type in cancelling ? [events.drag, events.up] : [events.up] {
      let event = CGEvent(
        mouseEventSource: nil, mouseType: type,
        mouseCursorPosition: position, mouseButton: mouse.button)
      event?.flags = flags
      event?.post(tap: .cghidEventTap)
    }
  }
  private func liftKey(at index: Int) {
    let key = keys.remove(at: index)
    key.up.flags.formUnion(flags)
    key.up.postToPid(key.pid)
  }
  @MainActor func change(_ step: Step, pid: pid_t, location: CGPoint) throws {
    let invalid = Issue("Use hold and release together in the same local sequence.")
    guard let name = step.text else { throw invalid }
    if step.op == .release {
      if name == "mouse", mouse != nil {
        liftMouse(at: location, cancelling: false)
      } else if let index = keys.firstIndex(where: { $0.name == name }) {
        liftKey(at: index)
      } else {
        throw invalid
      }
      return
    }
    if name == "mouse" {
      let button = Self.button(step.button)
      guard mouse == nil,
        let event = CGEvent(
          mouseEventSource: nil, mouseType: Self.events(button).down,
          mouseCursorPosition: location, mouseButton: button)
      else { throw invalid }
      mouse = (button, location)
      event.flags = flags
      event.post(tap: .cghidEventTap)
    } else {
      let stroke = try Keyboard.shortcut(name, flags: flags)
      guard !keys.contains(where: { $0.name == name }),
        let down = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: false)
      else { throw invalid }
      up.flags = stroke.flags.subtracting(flags)
      keys.append((name, up, pid))
      down.flags = flags.union(stroke.flags)
      down.postToPid(pid)
    }
  }
  public func reset() {
    revision &+= 1
    selection = nil
    edits = FormEdits()
    submitted = nil
    if let mouse { liftMouse(at: mouse.anchor, cancelling: true) }
    while !keys.isEmpty { liftKey(at: keys.count - 1) }
  }
}

extension Frame {
  public var pixels: CGSize {
    guard let rep = NSBitmapImageRep(data: jpeg) else { return bounds.size }
    return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
  }
  public func crop(_ step: Step) throws -> Data {
    let size = CGRect(origin: .zero, size: pixels)
    let a = step.location(in: size)
    let b = step.location(in: size, end: true)
    let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.integral
    guard r.width > 1, r.height > 1,
      let image = NSBitmapImageRep(data: jpeg)?.cgImage?.cropping(to: r),
      let data = NSBitmapImageRep(cgImage: image).representation(
        using: .jpeg, properties: [.compressionFactor: 0.86])
    else { throw Issue("Choose a larger detail.") }
    return data
  }
}
