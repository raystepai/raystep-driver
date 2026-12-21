import Foundation

/// Browsers by bundle ID, for keyboard shortcuts and accessibility quirks.
public enum Browsers {
  /// Chromium builds read web pages to assistive apps fully only once asked to.
  public static let chromium: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac",
    "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera",
    "com.vivaldi.Vivaldi", "org.chromium.Chromium",
  ]
  public static let all =
    chromium.union([
      "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox",
      "org.mozilla.nightly",
    ])

  /// Only for a new Background launch. A fully covered window can otherwise stop
  /// presenting frames, even after accepting a drag or a wheel event.
  public static func backgroundArguments(for bundle: String) -> [String] {
    chromium.contains(bundle) ? ["--disable-backgrounding-occluded-windows"] : []
  }
}

extension Step {
  public func positioned(at cursor: CGPoint?, in bounds: CGRect) throws -> Step {
    guard [.click, .double, .right, .scroll].contains(op) else { return self }
    var step = self
    if op == .scroll, dy == nil, pages == nil {
      step.dx = 0
      step.dy = verticalScroll(height: bounds.height)
      step.text = nil
    }
    if let cursor, bounds.contains(cursor) {
      step.x = min(999, Int((cursor.x - bounds.minX) * 1000 / bounds.width))
      step.y = min(999, Int((cursor.y - bounds.minY) * 1000 / bounds.height))
    } else {
      guard op == .scroll else { throw Issue("Place your pointer in the selected window.") }
      step.x = nil
      step.y = nil
    }
    return try step.validate()
  }

  public func verticalScroll(height: CGFloat) -> Int {
    if let pages { return Int((pages * height * 0.85).rounded()) }
    return dy ?? (text == "down" ? -400 : 400)
  }
}
