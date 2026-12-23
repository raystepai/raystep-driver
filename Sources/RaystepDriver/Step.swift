import CoreGraphics
import Foundation

public struct Issue: LocalizedError, Equatable {
  public static let invalidPixelPoint = Issue("Raystep skipped this input because a point was incomplete or outside the shared view.")
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
}
public enum Mode: String, CaseIterable, Codable {
  case preview = "Preview"
  case guide = "Guide"
  case background = "Background"
  case drive = "Drive"
  public var canControl: Bool { self == .drive || self == .background }
}
public enum Gate { case show, confirm }
public enum Op: String, Codable {
  case done, point, circle, arrow, highlight, wait, press, focus, click, double, right, move, drag,
    type, key, scroll, open, menu, hold, release, inspect, say, note, task, clear, box, ellipse,
    line,
    stroke, pen, marker, erase, label, text, card, answer, step
  public var drawing: Bool {
    [
      Op.point, .circle, .arrow, .highlight, .clear, .box, .ellipse, .line, .stroke, .pen, .marker,
      .erase, .label, .text, .card, .answer, .step,
    ].contains(self)
  }
}
/// Dimensions of the exact image provided to a caller using pixel coordinates.
public struct PixelGrid {
  public let width, height: Int
  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }

  /// A pixel position in this screenshot as Raystep’s 0–999 grid.
  public func grid(_ x: Double, _ y: Double) -> (Int, Int)? {
    guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < Double(width), y < Double(height) else {
      return nil
    }
    return (min(999, Int(x * 1000 / Double(width))), min(999, Int(y * 1000 / Double(height))))
  }
}

public enum ControlIntent: String, Codable {
  case select, expand, collapse
}

public struct Step: Codable, Equatable {
  public static let controlLimit = 100
  public let op: Op
  public var x: Int?, y: Int?, x2: Int?, y2: Int?, element: Int?
  public var text: String?
  /// A checkbox's requested final state. Nil preserves a literal press.
  public var checked: Bool?
  public var intent: ControlIntent?
  public var hasOutcome: Bool { checked != nil || intent != nil }
  public var controlVerb: String? {
    checked.map { $0 ? "Check" : "Uncheck" } ?? intent?.rawValue.capitalized
  }
  public var reviewReason: String?
  public var button: String?, count: Int?, dx: Int?, dy: Int?, ink: Drawing?
  public var pages: Double?
  public init(
    op: Op, x: Int? = nil, y: Int? = nil, x2: Int? = nil, y2: Int? = nil,
    element: Int? = nil, text: String? = nil, checked: Bool? = nil, intent: ControlIntent? = nil,
    reviewReason: String? = nil,
    button: String? = nil, count: Int? = nil, dx: Int? = nil, dy: Int? = nil,
    ink: Drawing? = nil, pages: Double? = nil
  ) {
    self.op = op
    self.x = x
    self.y = y
    self.x2 = x2
    self.y2 = y2
    self.element = element
    self.text = text
    self.checked = checked
    self.intent = intent
    self.reviewReason = reviewReason
    self.button = button
    self.count = count
    self.dx = dx
    self.dy = dy
    self.ink = ink
    self.pages = pages
  }

  public var menuPath: [String]? {
    guard op == .menu, let text else { return nil }
    let path = text.components(separatedBy: CharacterSet(charactersIn: ">→"))
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard (2...6).contains(path.count), path.allSatisfy({ (1...96).contains($0.count) })
    else { return nil }
    return path
  }
  public var openApplication: String? {
    guard op == .open, let text, case .app(let name) = try? Destination(text) else { return nil }
    return name
  }
  /// A tool shortcut can target the document itself when no child owns keyboard focus.
  public var documentToolKey: Bool {
    guard op == .key, let text, text.count == 1, let key = text.first else { return false }
    return key.isASCII && key.isLowercase
  }
  /// Background selects a field's range directly. Drive posts the shortcut.
  public func selectsFieldText(in mode: Mode) -> Bool {
    mode == .background && op == .key && text == "cmd+a"
  }
  public var plainClick: Bool {
    op == .click && (button ?? "left") == "left" && (count ?? 1) == 1
  }
  public var namedClick: String? {
    guard plainClick, let text, !text.isEmpty else { return nil }
    return text
  }
  public static func filling(_ text: String, element: Int?) throws -> Step {
    try Step(op: .type, element: element, text: text).validate()
  }
  public static let returnKey = Step(op: .key, text: "return")
  public var navigationKey: Bool {
    op == .key
      && ["cmd+t", "cmd+l", "cmd+f", "cmd+=", "cmd+-", "ctrl+tab", "ctrl+shift+tab"].contains(text)
  }
  public func isSearchEntry(in control: String) -> Bool {
    op == .type
      && [
        "axtextfield search", "axtextfield find", "axtextarea search", "axtextarea find",
        "axcombobox search", "axtextfield address and search bar",
      ].contains(control.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "….")))
  }
  public static func parse(_ line: String) throws -> Step {
    try parse(line, pixels: nil)
  }
  public static func parse(_ line: String, pixels: PixelGrid?) throws -> Step {
    guard var step = try? JSONDecoder().decode(Step.self, from: Data(line.utf8)),
      step.reviewReason == nil
    else {
      throw Issue(
        "The model returned an invalid step. Try a vision model that follows JSON instructions.")
    }
    if step.op == .key || step.op == .hold || step.op == .release {
      step.text = step.text.map(Keyboard.chord)
    }
    // Only convert when the request explicitly asked for image pixels. An
    // out-of-bounds proposal must never be clamped onto another control.
    if let pixels {
      func grid(_ x: Int?, _ y: Int?) throws -> (Int?, Int?) {
        if x == nil && y == nil { return (nil, nil) }
        guard let x, let y, let point = pixels.grid(Double(x), Double(y)) else {
          throw Issue.invalidPixelPoint
        }
        return point
      }
      (step.x, step.y) = try grid(step.x, step.y)
      (step.x2, step.y2) = try grid(step.x2, step.y2)
    }
    return try step.validate()
  }
  public func validate() throws -> Self {
    let invalid = Issue("The proposed step was incomplete or outside the permitted range.")
    let value = text ?? ""
    guard !hasOutcome || (op == .press && element != nil && text == nil && (checked == nil || intent == nil)),
      pages == nil || op == .scroll, value.count <= (op == .answer ? 4000 : 1000),
      !value.unicodeScalars.contains(where: {
        CharacterSet.controlCharacters.union(.newlines).contains($0)
          && !([Op.card, .answer].contains(op) && $0 == "\n")
      }),
      [x, y, x2, y2].compactMap({ $0 }).allSatisfy({ (0...999).contains($0) }),
      (x == nil) == (y == nil), (x2 == nil) == (y2 == nil), x2 == nil || x != nil,
      element.map({ (1...Self.controlLimit).contains($0) && x == nil }) ?? true
    else { throw invalid }
    if op.drawing {
      guard button == nil, dx == nil, dy == nil else { throw invalid }
      try (ink ?? Drawing()).validate(self)
      return self
    }
    guard ink == nil, element == nil || [.press, .focus, .type].contains(op),
      x == nil || [.click, .double, .right, .move, .drag, .inspect, .scroll].contains(op),
      x2 == nil || [.drag, .inspect].contains(op),
      button == nil
        || (["left", "middle", "right"].contains(button)
          && [.click, .hold, .release, .drag].contains(op)),
      count == nil || [.click, .wait, .task].contains(op),
      (dx == nil && dy == nil) || op == .scroll
    else { throw invalid }
    switch op {
    case .done, .say, .note, .type: guard !value.isEmpty else { throw invalid }
    case .menu:
      guard let menuPath else { throw Issue("Give a full menu path like View → Zoom In.") }
      return Step(op: .menu, text: menuPath.joined(separator: " > "))
    case .task:
      guard
        (count == nil && !value.isEmpty)
          || ((1...24).contains(count ?? 0) && ["activate", "done"].contains(value))
      else { throw invalid }
    case .open: _ = try Destination(value)
    case .key: guard Keyboard.valid(value) else { throw invalid }
    case .hold, .release:
      guard
        value == "mouse"
          || (button == nil && Keyboard.supports(value))
      else { throw invalid }
    case .press, .focus: guard element != nil else { throw invalid }
    case .scroll:
      if let pages {
        guard dx == nil, dy == nil, value.isEmpty, (0.01...10).contains(abs(pages)) else {
          throw invalid
        }
      } else if let dx, let dy {
        guard (-2400...2400).contains(dx), (-3600...3600).contains(dy), dx != 0 || dy != 0 else {
          throw invalid
        }
      } else {
        guard x == nil, dx == nil, dy == nil, ["up", "down"].contains(value) else { throw invalid }
      }
    case .drag, .inspect: guard x != nil, x2 != nil else { throw invalid }
    case .click, .double, .right, .move:
      guard x != nil, (1...4).contains(count ?? 1) else { throw invalid }
    case .wait: guard (1...10000).contains(count ?? 1) else { throw invalid }
    default: throw invalid
    }
    return self
  }
  public func gate(_ mode: Mode, pointer: Bool = false) throws -> Gate {
    _ = try validate()
    if op.drawing || [.done, .wait, .inspect, .say, .task, .note].contains(op) { return .show }
    switch mode {
    case .preview: return .show
    case .guide: throw Issue("Guide can only point, draw and explain.")
    case .background:
      guard
        [.press, .type, .focus, .menu].contains(op)
          || (pointer && [.click, .double, .right, .scroll, .key, .move, .drag].contains(op))
      else { throw Issue("Choose an accessible control or enable background pointer actions.") }
    case .drive: break
    }
    return .confirm
  }
  public func location(in rect: CGRect, end: Bool = false) -> CGPoint {
    CGPoint(
      x: rect.minX + CGFloat((end ? x2 : x) ?? 500) * rect.width / 1000,
      y: rect.minY + CGFloat((end ? y2 : y) ?? 500) * rect.height / 1000)
  }
  public var label: String {
    switch op {
    case .done: return text ?? ""
    case .menu: return "Choose " + (menuPath ?? []).joined(separator: " → ")
    case .press, .focus:
      let verb = controlVerb ?? op.rawValue.capitalized
      return "\(verb) control #\(element ?? 0)"
    case .task, .note, .say, .hold, .release:
      return "\(op.rawValue.capitalized) \(text ?? "") \(button ?? "")"
    case .scroll where pages != nil:
      let n = pages ?? 0
      return
        "Scroll \(n < 0 ? "down" : "up") \(abs(n).formatted()) \(abs(n) == 1 ? "page" : "pages")"
    case .scroll where dy != nil: return "Scroll \(dx ?? 0), \(dy ?? 0)"
    case .click where button != nil || count != nil:
      return "Click \(button ?? "left") ×\(count ?? 1) at \(x ?? 0), \(y ?? 0)"
    case .type, .key, .scroll, .open: return "\(op.rawValue.capitalized) “\(text ?? "")”"
    case .wait: return count.map { "Wait \($0) ms" } ?? "Wait for the screen to change"
    default:
      let dest = x2 == nil ? "" : " → \(x2 ?? 0), \(y2 ?? 0)"
      let caption =
        [Op.point, .circle, .highlight, .arrow].contains(op)
        ? (text.map { " · " + $0 } ?? "") : ""
      return "\(op.rawValue.capitalized) at \(x ?? 0), \(y ?? 0)" + dest + caption
    }
  }
}
