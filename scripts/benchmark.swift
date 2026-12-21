// Run from the repository root. The scorer reads TextEdit directly and
// never asks the driver what the document contains.
import AppKit

func require(_ ok: Bool, _ message: String) {
  if !ok {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
  }
}

func textArea(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
  var value: CFTypeRef?
  AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
  if value as? String == "AXTextArea" { return element }
  guard depth < 8 else { return nil }
  AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
  for child in value as? [AXUIElement] ?? [] {
    if let match = textArea(child, depth: depth + 1) { return match }
  }
  return nil
}

func contents(_ editor: AXUIElement) -> String? {
  var value: CFTypeRef?
  AXUIElementCopyAttributeValue(editor, kAXValueAttribute as CFString, &value)
  return value as? String
}

let binary = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/release/raystep-driver")
require(FileManager.default.isExecutableFile(atPath: binary.path), "Run swift build -c release first.")
require(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "Check permissions with raystep-driver doctor.")
let name = "Raystep-" + UUID().uuidString.prefix(8)
let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".txt")
try Data().write(to: file, options: .withoutOverwriting)
let open = Process()
open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
open.arguments = ["-ng", "-a", "TextEdit", file.path, "--args", "-ApplePersistenceIgnoreState", "YES"]
try open.run()
open.waitUntilExit()
require(open.terminationStatus == 0, "Could not open the disposable document.")

func fixture() -> AXUIElement? {
  for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit") {
    var list: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                  kAXWindowsAttribute as CFString, &list)
    for window in list as? [AXUIElement] ?? [] {
      var title: CFTypeRef?
      AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
      if (title as? String)?.contains(name) == true { return textArea(window) }
    }
  }
  return nil
}

var editor: AXUIElement?
for _ in 0..<50 {
  if let match = fixture() { editor = match; break }
  Thread.sleep(forTimeInterval: 0.1)
}
guard let editor, contents(editor) == "" else {
  print("Could not verify a blank TextEdit fixture.")
  exit(1)
}
print("Select \(name).txt in Background, then allow the insertion. Leave the document open.")
fflush(stdout)
let demo = Process()
let pipe = Pipe()
demo.executableURL = binary
demo.arguments = ["demo"]
demo.standardOutput = pipe
try demo.run()
demo.waitUntilExit()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
let receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any]
let expected = "A small step from Raystep."
let immediate = contents(editor)
Thread.sleep(forTimeInterval: 0.6)
let matches = immediate == expected && contents(editor) == expected
let verified = receipt?["status"] as? String == "verified"
print("Exact text on both reads = \(matches) · verified receipt = \(verified)")
print("Close the disposable TextEdit document when finished.")
require(verified && matches && demo.terminationStatus == 0, "The trial did not pass.")
