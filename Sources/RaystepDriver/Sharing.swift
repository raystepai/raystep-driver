import AppKit

/// Bind the selected window to its document without retaining a file path or URL.
struct SharedDocument: Equatable {
  let window: AXUIElement?
  let tab: AXUIElement?
  let location: Int?
}

extension SharedDocument {
  init(_ frame: Frame) {
    let document = frame.window.flatMap { attribute($0, "AXDocument") as? String }
    let page = frame.controls.first(where: { $0.editable && $0.webField })?.webArea
    self.init(
      window: frame.window, tab: frame.identity.tab,
      location: document?.hashValue ?? page.flatMap { (attribute($0, "AXURL") as? URL)?.hashValue })
  }
}

/// A command is bound to the last observation of this session. Only a person
/// at the Mac may resume after an uncertain delivery.
struct Sharing {
  private enum Phase: Equatable {
    case ready
    case observed(UUID)
    case acting, uncertain, stopped
  }
  private var phase = Phase.ready
  private var document: SharedDocument?

  mutating func accept(_ current: SharedDocument) -> Bool {
    guard !stopped, document == nil || document == current else {
      stop()
      return false
    }
    document = current
    return true
  }

  var canSend: Bool { phase == .acting }
  var stopped: Bool { phase == .stopped }
  var uncertain: Bool { phase == .uncertain }

  mutating func observe() -> UUID {
    let view = UUID()
    switch phase {
    case .ready, .observed: phase = .observed(view)
    case .uncertain, .acting, .stopped: break
    }
    return view
  }

  mutating func begin(_ id: UUID) -> Bool {
    guard phase == .observed(id) else { return false }
    phase = .acting
    return true
  }

  mutating func finish(_ status: ActionResult.Status) {
    guard canSend else { return }
    phase = status == .unconfirmed ? .uncertain : .ready
  }

  mutating func resumeAfterReview() {
    if uncertain { phase = .ready }
  }

  mutating func stop() {
    phase = .stopped
    document = nil
  }
}

public struct DriverAction {
  let step: Step
  private var requiredView: UUID?

  // A direction inferred from observed state must not become a bare toggle
  // against a newer view, even if the caller supplies the new identifier.
  init(_ proposal: Step, on view: UUID) throws {
    step = try proposal.validate()
    requiredView = view
  }

  func applies(to view: UUID) -> Bool { requiredView == nil || requiredView == view }

  /// Exactly one command. A numbered type replaces that field. Untargeted
  /// typing inserts at the current selection in the observed editor.
  public init(_ command: String) throws {
    if command.prefix(5).lowercased() == "type " {
      // JSON and Swift already carry exact strings. Do not tokenize the text.
      let text = command.dropFirst(5)
      if text.first == "#", let space = text.firstIndex(of: " "),
        let field = Int(text[text.index(after: text.startIndex)..<space])
      {
        step = try Step.filling(String(text[text.index(after: space)...]), element: field)
      } else {
        step = try Step.filling(String(text), element: nil)
      }
      return
    }
    let step = try Command.read(command)
    guard
      [.click, .double, .right, .move, .drag, .type, .key, .press, .focus, .menu, .scroll]
        .contains(step.op)
    else { throw Issue("Choose one window action.") }
    self.step = step
  }
}

public struct ActionResult: Codable {
  public enum Status: String, Codable {
    case notSent = "not_sent"
    case unconfirmed = "sent_unconfirmed"
    case verified
  }
  public let status: Status
  public let reason: String
}

public struct Observation: Encodable {
  public struct Element: Encodable {
    public let id: Int
    public let label: String
    public let focused: Bool
    public let editable: Bool
    public let checked: Bool?
    public internal(set) var selected: Bool?
    public internal(set) var expanded: Bool?
    public let x: Int
    public let y: Int
  }

  public let view: UUID
  public let mode: String
  public let controls: [Element]
  public let jpeg: Data?
  public let needsReview: Bool
}
