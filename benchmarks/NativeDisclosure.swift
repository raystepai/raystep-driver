import AppKit

// A disposable AppKit form. The test reads our controls directly, independently
// of the driver's Accessibility observations.
final class Details: NSObject {
  let panel = NSButton(checkboxWithTitle: "Delivery options", target: nil, action: nil)
  let other = NSButton(checkboxWithTitle: "Billing options", target: nil, action: nil)
  let field = NSTextField()
  var changes = 0

  init(_ content: NSView) {
    super.init()
    for (i, box) in [panel, other].enumerated() {
      box.frame = NSRect(x: 30 + 225 * i, y: 166, width: 190, height: 32)
      box.target = self
      box.action = #selector(changed)
      content.addSubview(box)
    }
    field.setAccessibilityLabel("Postal code")
    field.frame = NSRect(x: 32, y: 96, width: 190, height: 36)
    field.isHidden = true
    content.addSubview(field)
  }

  @objc func changed() {
    changes += 1
    field.isHidden = panel.state != .on
  }
}

let app = NSApplication.shared
let window = NSWindow(
  contentRect: NSRect(x: 60, y: 300, width: 520, height: 260),
  styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = CommandLine.arguments[1]
let form = Details(window.contentView!)
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
app.setActivationPolicy(.regular)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
var moved = false
var last = ""
let until = Date().addingTimeInterval(90)
Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
  if Date() > until || !window.isVisible { app.terminate(nil) }
  if !moved && FileManager.default.fileExists(atPath: folder.appendingPathComponent("shift").path) {
    let left = form.panel.frame.origin
    form.panel.setFrameOrigin(form.other.frame.origin)
    form.other.setFrameOrigin(left)
    moved = true
  }
  let state =
    "\(form.changes) \(form.other.state.rawValue) \(form.field.isHidden) \(moved) \(form.field.stringValue)"
  if state != last {
    try! state.write(
      to: folder.appendingPathComponent("observation"), atomically: true, encoding: .utf8)
    last = state
  }
}
app.run()
