import AppKit
import RaystepDriver

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
  do {
    let session = try await DriverSession.selectWindow()
    defer { session.stop() }
    let view = try await session.observe()
    let action = try DriverAction("type A small step from Raystep.")
    let receipt = await session.act(action, on: view.view)
    print(receipt.status.rawValue, receipt.reason)
  } catch {
    print(error.localizedDescription)
  }
  exit(0)
}
app.run()
