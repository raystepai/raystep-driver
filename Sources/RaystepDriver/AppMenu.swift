import AppKit

/// A menu acts on an app's key window, even when a different document was shared.
/// Bind the exact path and item to that window on both sides of the approval.
@_spi(Raystep) public struct AppMenu: Equatable {
  /// A natural-language menu may belong to the page instead. Only report
  /// this after reading the menu bar for the right, active window.
  public static let absent = Issue("That menu is not in the app’s menu bar.")
  public let application: String
  let window: AXUIElement
  let item: AXUIElement
  let mark: String?

  public init(_ path: [String], frame: Frame, mode: Mode) throws {
    let unavailable = Issue(
      "That menu is unavailable in the shared window. Check its name and the active document.")
    guard let window = frame.window, let bundle = frame.application, mode.canControl,
      Target.scope.visible(bundle), !Target.blocked.contains(bundle),
      attribute(window, "AXRole") as? String == "AXWindow",
      (attribute(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty
    else { throw unavailable }
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success,
      let running = NSRunningApplication(processIdentifier: pid),
      running.bundleIdentifier == bundle, mode == .background || running.isActive
    else { throw ViewChanged() }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard let focus = attribute(app, "AXFocusedWindow"), CFEqual(focus, window),
      let bar = attribute(app, "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { throw unavailable }
    var parent = bar as! AXUIElement
    let deadline = ContinuousClock.now + .milliseconds(500)
    for (index, name) in path.enumerated() {
      guard let children = attribute(parent, "AXChildren") as? [AXUIElement] else {
        throw unavailable
      }
      var match: AXUIElement?
      // The first system menu belongs to macOS. Only address app menus.
      for child in children.dropFirst(index == 0 ? 1 : 0) {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw unavailable }
        AXUIElementSetMessagingTimeout(child, 0.15)
        guard let title = attribute(child, "AXTitle") as? String else {
          if index == 0 { throw unavailable }
          continue
        }
        guard name.caseInsensitiveCompare(title) == .orderedSame else { continue }
        guard attribute(child, "AXRole") as? String == (index == 0 ? "AXMenuBarItem" : "AXMenuItem"),
          attribute(child, "AXHidden") as? Bool != true
        else { throw unavailable }
        guard match == nil else { throw Issue("Several menu items have that exact name.") }
        match = child
      }
      if index == 0, match == nil, children.count > 1 { throw Self.absent }
      guard let match, attribute(match, "AXEnabled") as? Bool == true else { throw unavailable }
      let submenus = (attribute(match, "AXChildren") as? [AXUIElement] ?? []).filter {
        attribute($0, "AXRole") as? String == "AXMenu"
      }
      if index == path.count - 1 {
        guard submenus.isEmpty else { throw Issue("Include the item inside the submenu.") }
        parent = match
      } else {
        guard submenus.count == 1 else { throw unavailable }
        parent = submenus[0]
      }
    }
    application = running.localizedName ?? bundle
    self.window = window
    item = parent
    mark = attribute(item, "AXMenuItemMarkChar") as? String
  }

  func choose(_ path: [String], frame: Frame, mode: Mode) throws {
    guard try AppMenu(path, frame: frame, mode: mode) == self else { throw ViewChanged() }
    try Task.checkCancellation()
    var pid: pid_t = 0
    guard AXUIElementGetPid(item, &pid) == .success,
      mode == .background || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let focus = attribute(AXUIElementCreateApplication(pid), "AXFocusedWindow"),
      CFEqual(focus, window), attribute(item, "AXEnabled") as? Bool == true
    else { throw ViewChanged() }
    guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
      throw Issue("Couldn’t confirm the menu command. Check the app before trying again.")
    }
  }
}
