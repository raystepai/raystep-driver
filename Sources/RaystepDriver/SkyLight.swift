import AppKit

/// Deliver input to a background window that requires key-window status.
///
/// Chromium gives its page keyboard focus only in a key window of an active app. Keys posted
/// to a background process with `CGEvent.postToPid` reach plain web text areas but not editors
/// that check for window focus. Measured 2026-12-18 on macOS 27.0.1: VS Code's editor took no
/// typing on the public route in 3 of 3 runs, and took the text and Command-S in 3 of 3 here,
/// with Finder in front throughout and the pointer still.
///
/// Three private WindowServer calls make that work. They're resolved at run time, and Raystep
/// keeps the public route whenever one is missing:
/// - an application-activated record, then the make-key record pair, sent to the target process
///   only, so it treats that window as key while the front app stays in front;
/// - an authentication message on each keyboard event, which WindowServer requires before
///   Chromium accepts synthetic keys;
/// - `SLEventPostToPid` in place of `CGEvent.postToPid`.
///
/// The technique comes from Cua Driver (trycua/cua, MIT licence). This is our own code.
@_spi(Raystep) public enum SkyLight {
  private typealias Post = @convention(c) (pid_t, CGEvent) -> Void
  private typealias Sign = @convention(c) (CGEvent, UnsafeMutableRawPointer) -> Void
  private typealias Deliver = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32
  private typealias Connection = @convention(c) () -> UInt32
  private typealias Owner = @convention(c) (UInt32, UInt32, UnsafeMutablePointer<UInt32>) -> Int32
  private typealias Serial = @convention(c) (UInt32, UnsafeMutableRawPointer) -> Int32
  private typealias Message =
    @convention(c) (
      UnsafeRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer, pid_t, UInt32
    ) -> UnsafeMutableRawPointer?

  private static let framework = dlopen(
    "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
  private static func symbol<T>(_ name: String, _: T.Type) -> T? {
    guard framework != nil, let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    else { return nil }
    return unsafeBitCast(address, to: T.self)
  }
  private static let post = symbol("SLEventPostToPid", Post.self)
  private static let sign = symbol("SLEventSetAuthenticationMessage", Sign.self)
  private static let deliver = symbol("SLPSPostEventRecordTo", Deliver.self)
  private static let connection = symbol("CGSMainConnectionID", Connection.self)
  private static let owner = symbol("SLSGetWindowOwner", Owner.self)
  private static let serial = symbol("SLSGetConnectionPSN", Serial.self)
  private static let message = symbol("objc_msgSend", Message.self)
  private static let messageClass: AnyClass? = NSClassFromString("SLSEventAuthenticationMessage")
  private static let messageSelector = NSSelectorFromString("messageWithEventRecord:pid:version:")

  public static let available: Bool = {
    #if DEBUG
      // A control run for the checks: every key goes the public way.
      if ProcessInfo.processInfo.environment["RAYSTEP_PUBLIC_KEYS"] == "1" { return false }
    #endif
    guard post != nil, sign != nil, deliver != nil, connection != nil, owner != nil,
      serial != nil, message != nil, let messageClass
    else { return false }
    return class_respondsToSelector(object_getClass(messageClass), messageSelector)
  }()

  struct Unavailable: Error {}

  /// The selected window can already be in front during a Background task.
  /// Faking a deactivation then can cost the user their next click.
  static func asKeyWindow<T>(
    _ window: CGWindowID, in app: NSRunningApplication, _ body: () async throws -> T
  ) async throws -> T {
    if app.isActive { return try await body() }
    guard available, record(.activated, window) else { throw Unavailable() }
    defer {
      if !app.isActive { _ = record(.deactivated, window) }
    }
    // The process drops the next record while it's still handling this one.
    try await Task.sleep(for: .milliseconds(25))
    guard record(.becameKey, window), record(.madeKey, window) else { throw Unavailable() }
    try await Task.sleep(for: .milliseconds(20))
    let result = try await body()
    // Let the last key arrive before the process hears it's inactive.
    try await Task.sleep(for: .milliseconds(20))
    return result
  }

  /// Posts a signed key down and up for `code` to `pid`.
  static func press(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) throws {
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      else { throw Unavailable() }
      event.flags = flags
      try send(event, to: pid)
    }
  }

  /// Types `text` one character at a time: Return and Tab as their keys, the rest as Unicode.
  static func type(
    _ text: String, to pid: pid_t, singleEvent: Bool = false,
    beforeRelease: (() throws -> Bool)? = nil, check: () throws -> Void
  ) async throws {
    func sendText(_ part: String) async throws {
      try Task.checkCancellation()
      try check()
      switch part {
      case "\n", "\r\n": try press(36, flags: [], to: pid)
      case "\t": try press(48, flags: [], to: pid)
      default:
        let units = Array(part.utf16)
        for down in [true, false] {
          if !down, let beforeRelease {
            // Give a synchronous input handler time to move focus before keyup.
            try await Task.sleep(for: .milliseconds(25))
            guard try beforeRelease() else { return }
          }
          guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
          else { throw Unavailable() }
          event.flags = []
          event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
          try send(event, to: pid)
        }
      }
      try await Task.sleep(for: .milliseconds(6))
    }
    // A transient editor can disappear on the first input. Send its plain
    // text in one event, preserving real Return and Tab keys for other input.
    if singleEvent, text.rangeOfCharacter(from: .controlCharacters) == nil {
      try await sendText(text)
    } else {
      for character in text { try await sendText(String(character)) }
    }
  }

  /// Signed through SkyLight when it's available, otherwise the public post: an app in front
  /// takes either.
  private static func send(_ event: CGEvent, to pid: pid_t) throws {
    guard available else {
      event.postToPid(pid)
      return
    }
    guard let post, let sign, let message, let messageClass,
      // A CGEvent holds its event record after the CFRuntimeBase header and one 32-bit field.
      let record = Unmanaged.passUnretained(event).toOpaque().load(
        fromByteOffset: 24, as: UnsafeMutableRawPointer?.self),
      let signature = message(
        Unmanaged.passUnretained(messageClass as AnyObject).toOpaque(),
        unsafeBitCast(messageSelector, to: UnsafeRawPointer.self), record, pid, 0)
    else { throw Unavailable() }
    sign(event, signature)
    post(pid, event)
  }

  /// AppKit event records delivered to one process. The layout is WindowServer's: 0xF8 bytes,
  /// the length at 0x04, the kind at 0x08 and the window number at 0x3C.
  private enum Record {
    case activated, deactivated, becameKey, madeKey

    func bytes(_ window: CGWindowID) -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: 0xF8)
      bytes[0x04] = 0xF8
      withUnsafeBytes(of: window.littleEndian) { bytes.replaceSubrange(0x3C..<0x40, with: $0) }
      switch self {
      case .activated, .deactivated:
        bytes[0x08] = 0x0D  // AppKit-defined
        bytes[0x8A] = self == .activated ? 1 : 2
      case .becameKey, .madeKey:
        bytes[0x08] = self == .becameKey ? 1 : 2
        bytes[0x3A] = 0x10
        for index in 0x20..<0x30 { bytes[index] = 0xFF }
      }
      return bytes
    }
  }

  private static func record(_ kind: Record, _ window: CGWindowID) -> Bool {
    guard let deliver, let connection, let owner, let serial else { return false }
    var process: UInt32 = 0
    guard owner(connection(), window, &process) == 0, process != 0 else { return false }
    var number: (UInt32, UInt32) = (0, 0)
    guard withUnsafeMutableBytes(of: &number, { serial(process, $0.baseAddress!) }) == 0 else {
      return false
    }
    let bytes = kind.bytes(window)
    return withUnsafeBytes(of: &number) { target in
      bytes.withUnsafeBytes { deliver(target.baseAddress!, $0.baseAddress!) }
    } == 0
  }
}
