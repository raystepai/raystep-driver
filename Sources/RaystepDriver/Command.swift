import CoreGraphics
import Foundation

public enum Keyboard {
  public static let forbiddenWithCommand: Set<String> = ["q", "escape", "space"]
  public static let modifiers = ["cmd", "ctrl", "shift", "option"]
  public static let physicalKeys: [String: UInt16] = [
    "return": 36, "tab": 48, "space": 49, "delete": 51,
    "escape": 53, "cmd": 55, "shift": 56, "option": 58, "ctrl": 59, "f17": 64, "f18": 79, "f19": 80,
    "f20": 90, "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101,
    "f11": 103, "f13": 105, "f16": 106, "f14": 107, "f10": 109, "f12": 111, "f15": 113, "help": 114,
    "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120,
    "pagedown": 121, "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126,
  ]
  public static func character(_ key: String) -> String? {
    if key == "grave" { return "\u{60}" }
    if key == "plus" { return "+" }
    guard key.count == 1, "abcdefghijklmnopqrstuvwxyz0123456789=-[]';\\,/.".contains(key) else {
      return nil
    }
    return key
  }
  public static func supports(_ key: String) -> Bool {
    physicalKeys[key] != nil || character(key) != nil
  }
  public static func chord(_ value: String) -> String {
    let aliases = [
      "control": "ctrl", "command": "cmd", "alt": "option", "opt": "option", "enter": "return",
      "esc": "escape", "backspace": "delete", "⌘": "cmd", "⌥": "option", "⇧": "shift", "⌃": "ctrl",
      "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
      "backtick": "grave", "\u{60}": "grave", "minus": "-", "equals": "=", "spacebar": "space",
      "comma": ",", "period": ".", "slash": "/", "backslash": "\\", "quote": "'", "semicolon": ";",
      // Names computer-use models trained on other systems send for the same keys.
      "super": "cmd", "meta": "cmd", "win": "cmd", "page_down": "pagedown", "page_up": "pageup",
      "pgdn": "pagedown", "pgup": "pageup", "kp_enter": "return", "del": "forwarddelete",
    ]
    let keys = value == "+" || value.hasSuffix("++") ? String(value.dropLast()) + "plus" : value
    return keys.lowercased().components(separatedBy: "+").map { aliases[$0] ?? $0 }.joined(
      separator: "+")
  }
  public static func valid(_ value: String) -> Bool {
    let keys = value.components(separatedBy: "+")
    guard let last = keys.last, supports(last), !modifiers.contains(last),
      Set(keys).count == keys.count, keys.dropLast().allSatisfy(modifiers.contains)
    else { return false }
    return !(keys.contains("cmd") && forbiddenWithCommand.contains(last))
  }
}
public enum Destination {
  case app(String)
  case folder(String)
  case link(URL)
  public static let routineApps = [
    "Google Chrome": "com.google.Chrome", "Safari": "com.apple.Safari",
    "Calculator": "com.apple.calculator", "Calendar": "com.apple.iCal",
    "Notes": "com.apple.Notes", "Preview": "com.apple.Preview",
    "TextEdit": "com.apple.TextEdit", "Maps": "com.apple.Maps",
    "Reminders": "com.apple.reminders", "Mail": "com.apple.mail", "Finder": "com.apple.finder",
  ]
  /// The short name on the Mac can differ from the bundle's filename. Resolution
  /// and review must agree on which names identify the same installed app.
  public static func names(of url: URL) -> [String] {
    guard url.pathExtension.lowercased() == "app" else { return [] }
    let filename = url.deletingPathExtension().lastPathComponent
    guard let app = Bundle(url: url) else { return [filename] }
    return [filename] + ["CFBundleName", "CFBundleDisplayName"].compactMap {
      app.object(forInfoDictionaryKey: $0) as? String
    }
  }

  /// Only after exact filenames and running apps have been checked. A version can be
  /// omitted, but a partial product name must never pick an app for the user.
  public static func installed(_ name: String, among apps: [URL: [String]]) throws -> URL? {
    let exact = apps.filter {
      $0.value.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
    let matches =
      exact.isEmpty
      ? apps.filter { app in
        app.value.contains { title in
          guard let space = title.lastIndex(of: " ") else { return false }
          let version = title[title.index(after: space)...]
          return !version.isEmpty && version.allSatisfy(\.isNumber)
            && title[..<space].caseInsensitiveCompare(name) == .orderedSame
        }
      } : exact
    guard matches.count <= 1 else {
      throw Issue("Several installed apps match. Give the full name, including the version.")
    }
    return matches.keys.first
  }

  // Only disambiguate bundle IDs and folder names in an explicit application request.
  private static let folderApps = ["Home.app", "Music.app"]
  public static func explicitApp(_ value: String) -> String {
    if let named = routineApps.first(where: {
      $0.value.caseInsensitiveCompare(value) == .orderedSame
    }) {
      return named.key
    }
    return folderApps.first { $0.caseInsensitiveCompare(value + ".app") == .orderedSame } ?? value
  }
  public init(_ value: String) throws {
    let invalid = Issue("Choose an application, plain folder, HTTPS link or mail draft.")
    guard !value.isEmpty, !value.hasPrefix("."), !value.contains("\\"), !value.contains("\n") else {
      throw invalid
    }
    if value.hasPrefix("/") || value.hasPrefix("~/") || value == "~" {
      guard !value.hasPrefix("//"), !value.split(separator: "/").contains(".."),
        !value.lowercased().split(separator: "/").contains(where: { $0.hasSuffix(".app") })
      else { throw invalid }
      self = .folder(value)
      return
    }
    if let folder = [
      "Home", "Applications", "Downloads", "Documents", "Pictures", "Movies", "Music", "Desktop",
      "Public",
    ]
    .first(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
      self = .folder(folder)
      return
    }
    if let name = Self.folderApps.first(where: {
      $0.caseInsensitiveCompare(value) == .orderedSame
    }) {
      self = .app(name)
      return
    }
    if ["mail", "mail.app", "apple mail", "mail app"].contains(value.lowercased()) {
      self = .app("Mail")
      return
    }
    // A purpose rather than an app: which one depends on the person, their rules and memory,
    // so the model decides instead of a rule here.
    if ["email", "e-mail", "my mail", "my email", "my e-mail", "my inbox", "inbox", "email app"]
      .contains(value.lowercased())
    {
      throw invalid
    }
    let bare = value.lowercased().hasSuffix(".app") ? String(value.dropLast(4)) : value
    let name = bare.lowercased() == "chrome" ? "Google Chrome" : bare
    if let app = Self.routineApps.keys.first(where: {
      $0.caseInsensitiveCompare(name) == .orderedSame
    }) {
      self = .app(app)
      return
    }
    if value.hasPrefix("mailto:") {
      guard let components = URLComponents(string: value), components.host == nil,
        components.path.contains("@"), components.fragment == nil,
        components.queryItems?.allSatisfy({
          ($0.name == "body"
            || ($0.name == "subject" && $0.value?.contains(where: \.isNewline) != true))
        }) ?? true,
        !components.path.contains(where: \.isNewline), let url = components.url
      else { throw invalid }
      self = .link(url)
      return
    }
    if value.contains(".") || value.contains(":") || value.contains("/") {
      let address = value.contains("://") ? value : "https://" + value
      guard let u = URL(string: address), u.scheme == "https", let host = u.host,
        host.contains("."), !host.hasPrefix("."), u.user == nil, u.password == nil
      else { throw invalid }
      self = .link(u)
      return
    }
    guard value.count < 80 else { throw invalid }
    self = .app(value)
  }
}
public struct Drawing: Codable, Equatable {
  public var points = [Int]()
  public var id: String?, color: String?, icon: String?, width: Int?, speed: Int?
  public var keep = false, straight = false
  static let colors =
    "red orange yellow green mint teal cyan blue indigo purple pink brown gray white black"
    .components(separatedBy: " ")
  mutating func option(_ word: String) throws {
    let invalid = Issue("Unknown drawing option.")
    let pair = word.components(separatedBy: "=")
    let value = pair.last ?? ""
    switch pair[0] {
    case "keep": keep = true
    case "straight": straight = true
    case "icon": icon = value
    case "width":
      guard let n = Int(value) else { throw invalid }
      width = n
    case "speed":
      guard let n = ["slow": 180, "normal": 550, "fast": 1350][value] ?? Int(value) else {
        throw invalid
      }
      speed = n
    default:
      if word.hasPrefix("@") {
        id = String(word.dropFirst())
      } else if pair[0] == "color" || Self.colors.contains(value) {
        color = value
      } else {
        throw invalid
      }
    }
  }
  func validate(_ step: Step) throws {
    let invalid = Issue("Invalid drawing dimensions, text or style.")
    guard (1...24).contains(width ?? 3), (50...4000).contains(speed ?? 500),
      id.map({ $0.range(of: "^[A-Za-z0-9_-]{1,24}$", options: .regularExpression) != nil }) ?? true,
      color.map({
        Self.colors.contains($0)
          || $0.range(of: "^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$", options: .regularExpression) != nil
      }) ?? true,
      (icon?.count ?? 0) <= 64, step.count == nil || [.step, .circle].contains(step.op),
      step.x2 == nil || [.box, .ellipse, .line, .arrow, .highlight, .erase].contains(step.op),
      points.isEmpty || [.marker, .pen, .stroke].contains(step.op)
    else { throw invalid }
    let n = step.text?.count ?? 0
    switch step.op {
    case .clear: return
    case .erase where id != nil: return
    case .answer where n > 0: return
    case .stroke, .pen, .marker:
      guard (4...(step.op == .stroke ? 96 : 130)).contains(points.count), points.count % 2 == 0,
        points.allSatisfy({ (0...999).contains($0) })
      else { throw invalid }
      return
    case .step: guard (1...99).contains(step.count ?? 0) else { throw invalid }
    case .circle: guard (1...999).contains(step.count ?? 40) else { throw invalid }
    case .label, .text, .card, .answer:
      guard (1...(step.op == .card ? 600 : 120)).contains(n) else { throw invalid }
    case .line, .arrow, .highlight, .box, .ellipse, .erase:
      guard step.x2 != nil || step.element != nil else { throw invalid }
    default: break
    }
    guard step.x != nil || step.element != nil else { throw invalid }
  }
}

public enum Command {
  public static func read(_ line: String, size: CGSize = CGSize(width: 1000, height: 1000)) throws
    -> Step
  {
    let invalid = Issue("Check the command arguments and coordinates.")
    guard !line.contains(where: \.isNewline), line.count <= 5000, size.width > 0, size.height > 0
    else { throw invalid }
    var words = line.split(separator: " ", maxSplits: 1).map(String.init)
    guard let verb = words.first?.lowercased() else { throw invalid }
    let intent = ControlIntent(rawValue: verb)
    if intent != nil || verb == "check" || verb == "uncheck" {
      guard words.count == 2, words[1].first == "#", let id = Int(words[1].dropFirst())
      else { throw invalid }
      return try Step(op: .press, element: id, checked: intent == nil ? verb == "check" : nil,
                      intent: intent).validate()
    }
    guard let op = Op(rawValue: verb) else { throw invalid }
    let tail = words.count > 1 ? words[1] : ""
    var caption: String?
    words = []
    var token = ""
    var quoted = false
    var escape = false
    for c in tail + " " {
      if escape {
        token.append(c == "n" ? "\n" : c)
        escape = false
      } else if quoted && c == "\\" {
        escape = true
      } else if c == "\"" {
        if quoted {
          guard caption == nil else { throw invalid }
          caption = token
          token = ""
        } else if !token.isEmpty {
          throw invalid
        }
        quoted.toggle()
      } else if c == " " && !quoted {
        if !token.isEmpty {
          words.append(token)
          token = ""
        }
      } else {
        token.append(c)
      }
    }
    guard !quoted else { throw invalid }
    func take() throws -> String {
      guard !words.isEmpty else { throw invalid }
      return words.removeFirst()
    }
    func number() throws -> Int {
      guard let n = Int(try take()), (-100000...100000).contains(n) else { throw invalid }
      return n
    }
    func scaled(_ n: Int, _ length: CGFloat) throws -> Int {
      guard n >= 0, CGFloat(n) < length else { throw invalid }
      return Int(CGFloat(n) * 1000 / length)
    }
    func text() throws -> String {
      if let value = caption {
        caption = nil
        return value
      }
      let value = words.joined(separator: " ")
      words = []
      return value
    }
    var step = Step(op: op)
    if op == .step { step.count = try number() }
    if let first = words.first, first.hasPrefix("#"), let id = Int(first.dropFirst()) {
      step.element = id
      words.removeFirst()
    }
    func point() throws {
      step.x = try scaled(number(), size.width)
      step.y = try scaled(number(), size.height)
    }
    func rectangle(_ relative: Bool) throws {
      let x = try number()
      let y = try number()
      let u = try number()
      let v = try number()
      step.x = try scaled(x, size.width)
      step.y = try scaled(y, size.height)
      if relative && (u <= 0 || v <= 0) { throw invalid }
      step.x2 = try scaled(relative ? x + u - 1 : u, size.width)
      step.y2 = try scaled(relative ? y + v - 1 : v, size.height)
    }
    switch op {
    case .task:
      let action = try take()
      if action == "add" {
        step.text = try text()
      } else {
        step.text = action
        step.count = try number()
      }
    case .hold, .release:
      step.text = try Keyboard.chord(take())
      if !words.isEmpty { step.button = try take() }
    case .press where step.element == nil, .key:
      step = Step(op: .key, text: try Keyboard.chord(take()))
    case .type, .open, .menu, .say, .note, .done: step.text = try text()
    case .press, .focus, .clear: break
    case .wait: if !words.isEmpty { step.count = try number() }
    case .scroll:
      try point()
      step.dx = try number()
      step.dy = try number()
    case .click, .move, .right, .double:
      try point()
      if let w = words.first, ["left", "right", "middle"].contains(w) { step.button = try take() }
      if let w = words.first, w.hasPrefix("x"), let n = Int(w.dropFirst()) {
        step.count = n
        words.removeFirst()
      }
    case .drag, .inspect: try rectangle(op == .inspect)
    default:
      var style = Drawing()
      if step.element == nil {
        switch op {
        case .box, .ellipse, .highlight: try rectangle(true)
        case .erase: if words.first?.hasPrefix("@") != true { try rectangle(true) }
        case .arrow, .line: try rectangle(false)
        case .pen, .stroke, .marker:
          var x = 0
          var y = 0
          while let first = words.first, Int(first) != nil {
            let relative = op != .stroke && !style.points.isEmpty
            x = try (relative ? x : 0) + number()
            y = try (relative ? y : 0) + number()
            style.points += [try scaled(x, size.width), try scaled(y, size.height)]
          }
          step.x = style.points.first
          step.y = style.points.dropFirst().first
        case .circle:
          try point()
          step.count = try scaled(number(), size.width)
        case .answer where Int(words.first ?? "") == nil: break
        default: try point()
        }
      }
      if caption != nil {
        step.text = caption
        caption = nil
      } else if [.label, .card, .text, .answer].contains(op) {
        step.text = try text()
      }
      for option in words { try style.option(option) }
      words = []
      step.ink = style
    }
    guard words.isEmpty, caption == nil else { throw invalid }
    return try step.validate()
  }
}
