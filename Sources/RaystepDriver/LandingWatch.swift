import AppKit
import ScreenCaptureKit

extension Frame {
  // A link can expose a URL and still expand a menu on the first press.
  // Ask the planner to see the choices before performing another step.
  public static let linkMenuNotice =
    "A link opened a menu. Navigation is unconfirmed. Check the new choices before continuing. Don't press the same control again."

  public func openedLinkMenu(in next: Frame) -> Bool {
    guard identity == next.identity else { return false }
    return next.controls.contains { now in
      now.linkMenuOpen == true && controls.contains {
        $0.linkMenuOpen == false && $0.ref == now.ref && $0.linkHash == now.linkHash
      }
    }
  }

  /// What a click or press aimed at. Only a plain click or an Accessibility press is judged:
  /// right clicks, middle clicks and menus can open windows this view doesn’t show.
  public func aim(_ step: Step) -> Landing.Aim? {
    switch step.op {
    case .click where step.plainClick:
      guard let x = step.x, let y = step.y else { return nil }
      return .click(x: x, y: y)
    case .press:
      guard let element = step.element, control(step) != nil else { return nil }
      return .press(element: element)
    default: return nil
    }
  }

  /// The spot an input should visibly change, in view points: 80 points around a click, or a
  /// pressed control with a margin.
  public func spot(_ step: Step) -> CGRect? {
    let area: CGRect
    if step.op == .press {
      guard let item = control(step) else { return nil }
      area = item.rect.insetBy(dx: -8, dy: -8)
    } else {
      let point = step.location(in: bounds)
      area = CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80)
    }
    let inside = area.intersection(bounds)
    return inside.isEmpty ? nil : inside
  }

  /// An area in view points as pixels of this frame’s image, from its top left.
  public func imageArea(_ area: CGRect) -> CGRect {
    let size = pixels
    let sx = size.width / bounds.width
    let sy = size.height / bounds.height
    return CGRect(
      x: (area.minX - bounds.minX) * sx, y: (area.minY - bounds.minY) * sy,
      width: area.width * sx, height: area.height * sy)
  }
}

extension Target {
  /// The view at `scale` pixels per point, through the same masked capture as every frame.
  /// Only a close-up uses it; planning uses the usual smaller frame.
  public func sharp(scale: CGFloat) async throws -> Frame {
    let (filter, selection, configuration) = try await source()
    let area = selection.bounds
    let fit = min(scale, 4096 / max(area.width, area.height))
    configuration.width = max(1, Int(area.width * fit))
    configuration.height = max(1, Int(area.height * fit))
    return try await snapshot((filter, selection, configuration))
  }
}

/// Whether a click or press visibly did anything where it landed.
@_spi(Raystep) @MainActor public enum LandingWatch {
  /// How long a spot may take to change after the input, as `Feed.afterInput` waits for a view.
  static let window = Duration.milliseconds(650)
  /// The close-up’s width and height in view points.
  static let closeUpSide = 200.0

  /// The view once the spot settled, and what the input did there. Nil for input that isn’t judged.
  public static func settle(
    _ step: Step, before: Frame, after: Frame, in target: Target, since sent: ContinuousClock.Instant,
    includeCloseUp: Bool
  ) async throws -> (Frame, Landing?) {
    guard let aim = before.aim(step), let spot = before.spot(step) else { return (after, nil) }
    let area = before.imageArea(spot)
    let point = step.location(in: before.bounds)
    let reached = step.op == .press || before.controls.contains { $0.rect.contains(point) }
    let verdict = { (frame: Frame) -> Landing.Verdict in
      .judge(
        near: Pixels.differ(
          before.withoutCaret ?? before.jpeg, frame.withoutCaret ?? frame.jpeg, in: area),
        controls: before.identity != frame.identity || before.context != frame.context,
        pixels: !before.sameImage(as: frame), reached: reached)
    }
    var latest = after
    var seen = verdict(after)
    // Something else moved before this spot painted. Watch until it changes or time is up.
    if seen == .nothing, !before.sameImage(as: after), ContinuousClock.now < sent + window {
      (latest, seen) = try await watch(target, from: after, until: sent + window, verdict)
    }
    guard seen == .nothing else {
      // A browser names its tab after the page and adds readings such as memory use, which
      // change on their own. The page’s own controls say what the input did.
      let names = { (frame: Frame) in frame.controls.filter { !$0.selectedTab }.map(\.displayName) }
      let effect = Effect.summary(before: names(before), after: names(latest))
      return (latest, Landing(aim: aim, missed: false, effect: effect))
    }
    var miss = Landing(aim: aim, missed: true, elsewhere: !before.sameImage(as: latest))
    guard includeCloseUp else { return (latest, miss) }
    // The sharpest view of the spot, unless the view changed in the meantime.
    let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
    let sharp = try? await target.sharp(scale: scale)
    try Task.checkCancellation()
    let source = sharp.flatMap { $0.identity == latest.identity ? $0 : nil } ?? latest
    let mark: (Int, Int)
    switch aim {
    case .click(let x, let y): mark = (x, y)
    case .press: mark = before.control(step).map(before.center) ?? (500, 500)
    }
    let span = (
      Int(closeUpSide * 1000 / before.bounds.width), Int(closeUpSide * 1000 / before.bounds.height)
    )
    miss.closeUp = try? CloseUp(source.jpeg, x: mark.0, y: mark.1, span: span)
    return (latest, miss)
  }

  /// Looks again until the spot changes or `deadline` passes. Screenshots rather than a
  /// stream: macOS marks a window in its title bar while a stream records it, and a planner frame
  /// with that mark no longer matches the recheck once the stream stops.
  private static func watch(
    _ target: Target, from start: Frame, until deadline: ContinuousClock.Instant,
    _ verdict: (Frame) -> Landing.Verdict
  ) async throws -> (Frame, Landing.Verdict) {
    var last = (start, Landing.Verdict.nothing)
    while ContinuousClock.now + look < deadline {
      try await Task.sleep(for: look)
      let frame = try await target.capture()
      last = (frame, verdict(frame))
      if last.1 != .nothing { break }
    }
    return last
  }
  /// The pause between looks while a spot settles.
  static let look = Duration.milliseconds(60)
}
