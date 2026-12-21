/// Give a delayed dialog, form rollback or button change time to appear
/// before rechecking the next action, even when it was quickly approved.
public enum Settle {
  public static let after: Duration = .milliseconds(450)
  /// How long a view whose pixels only faintly changed must then hold still before input. A
  /// fading highlight has finished by then; a popup fading in is still changing.
  public static let still: Duration = .milliseconds(150)

  /// Hidden Chromium pages can batch validation timers at whole uptime
  /// seconds. Allow for delivery after the first tick past the ordinary wait.
  public static func coveredDelay(uptime: Double, elapsed: Duration) -> Duration {
    let tick = (uptime + (after - elapsed) / .seconds(1)).rounded(.up)
    return .seconds(max(0, tick + 0.080 - uptime))
  }

  /// Input that can trigger or land on a delayed change: anything beyond looking around
  /// (scrolling, moving the pointer, paging), as `Risk` classifies it.
  public static func applies(to step: Step, continuingText: Bool = false) -> Bool {
    if continuingText, step.op == .type, step.element == nil { return false }
    return !step.isNavigation || step.reviewReason != nil || RiskWords.risky(step.text ?? "")
  }
}

extension Step {
  /// Keys that only scroll or move the caret.
  private static let movementKeys: Set<String> = ["pageup", "pagedown", "home", "end"]
  public var isNavigation: Bool {
    [.scroll, .move, .focus].contains(op) || navigationKey
      || (op == .key && Self.movementKeys.contains(text ?? ""))
  }
}
