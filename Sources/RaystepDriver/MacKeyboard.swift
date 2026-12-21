import Carbon
import CoreGraphics
import Foundation

extension Keyboard {
  /// Letter shortcuts are logical, while arrows, Return and modifiers are physical.
  /// Resolve at dispatch so changing input sources never leaves a stale layout.
  @MainActor public static func shortcut(
    _ key: String, flags: CGEventFlags, layout: TISInputSource? = nil
  ) throws -> (code: UInt16, flags: CGEventFlags) {
    let command = flags.contains(.maskCommand)
    guard !command || !forbiddenWithCommand.contains(key) else {
      throw Issue("This shortcut is unavailable.")
    }
    if let code = physicalKeys[key] { return (code, flags) }
    let unsupported = Issue(
      "Couldn’t map this key on the active keyboard. Ask for a named control.")
    guard let symbol = character(key),
      let source = layout ?? TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { throw unsupported }
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
    guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
      let bytes = CFDataGetBytePtr(data)
    else { throw unsupported }
    defer { withExtendedLifetime(data) {} }
    let map = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    let keyboard = UInt32(LMGetKbdType())
    // Command can change the alphabet. Only add Shift/Option to reach symbols,
    // never to turn a missing letter into a different shortcut.
    let layers: [(Int, CGEventFlags)] = [
      (0, []), (shiftKey, .maskShift), (optionKey, .maskAlternate),
      (shiftKey | optionKey, [.maskShift, .maskAlternate]),
    ]
    let letter = symbol.first?.isLetter == true
    // Some Command tables omit shifted symbols (US plus, German equals).
    // Only look those up on the same input source's ordinary layer.
    let bases = command && !letter ? [cmdKey, 0] : [command ? cmdKey : 0]
    let positions: [UInt16] = Array(0...50) + [93, 94]
    for base in bases {
      for (extra, layer) in layers {
        let state = UInt32(base | extra) >> 8
        for code in positions {
          var dead: UInt32 = 0
          var length = 0
          var character: UniChar = 0
          let status = UCKeyTranslate(
            map, code, UInt16(kUCKeyActionDown), state, keyboard,
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 1, &length, &character)
          if status == noErr, length == 1, let scalar = UnicodeScalar(character),
            String(scalar).lowercased() == symbol
          {
            return (code, flags.union(layer))
          }
        }
        if letter { break }
      }
    }
    throw unsupported
  }
}
