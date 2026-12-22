import ApplicationServices
import Foundation

/// Raystep 2.0 experiment. One map per shared document. Learn reversible changes
/// to the available controls, never text, coordinates or authority to act.
public struct ControlMap {
  /// Normal sessions and the non-learning comparison routes must not pay
  /// for an extra Accessibility request per button.
  @TaskLocal public static var readsDisclosures = true

  /// A plain button can return false for AXExpanded even when the attribute
  /// isn't supported. Only advertised disclosures can verify a state change.
  public static func expansion(
    of element: AXUIElement, role: String, read: (String) -> CFTypeRef?
  ) -> Bool? {
    guard role == "AXButton", readsDisclosures, let expanded = read("AXExpanded") as? Bool,
      read("AXHasPopup") as? Bool != true
    else { return nil }
    var attributes: CFArray?
    guard AXUIElementCopyAttributeNames(element, &attributes) == .success,
      (attributes as NSArray?)?.contains("AXExpanded") == true
    else { return nil }
    return expanded
  }

  public struct Item: Equatable {
    fileprivate let name: Int?
    fileprivate let role: Int
    fileprivate let state: Bool?

    public init(
      _ label: String, editable: Bool = false, checked: Bool? = nil, expanded: Bool? = nil
    ) {
      let parts = label.split(separator: " ", maxSplits: 1)
      let kind = String(parts.first ?? "")
      state = kind == "AXCheckBox" ? checked : kind == "AXButton" ? expanded : nil
      let field = editable && ["AXTextField", "AXTextArea", "AXComboBox"].contains(kind)
      name = (state != nil || field) && parts.count == 2 ? ControlMap.key(String(parts[1])) : nil
      role = kind.hashValue
    }
  }

  private static func key(_ name: String) -> Int? {
    let value = name.trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty, value.count <= 128,
      value.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return value.lowercased().hashValue
  }

  private typealias View = [Int: Item]
  private struct Rule {
    let start: View
    let toggled: Item
    let added: View
    var reversed = false

    func applying(to current: View) -> View? {
      guard reversed, let source = toggled.name,
        start.allSatisfy({ current[$0.key] == $0.value }),
        added.keys.allSatisfy({ current[$0] == nil })
      else { return nil }
      var next = current
      next[source] = toggled
      next.merge(added) { old, _ in old }
      return next
    }
  }
  private var rules: [Int: Rule] = [:]
  public init() {}

  private func view(_ items: [Item]) -> View? {
    var result = View()
    for item in items {
      guard let name = item.name else { continue }
      guard result.updateValue(item, forKey: name) == nil else { return nil }
    }
    return result
  }

  /// Only call after a stable, identity-checked native toggle receipt.
  public mutating func verifiedToggle(at index: Int, from before: [Item], to after: [Item]) {
    guard before.indices.contains(index), let source = before[index].name,
      let was = before[index].state
    else { return }
    let prior = rules.removeValue(forKey: source)
    guard let start = view(before), let end = view(after),
      let toggled = end[source], start[source]?.role == toggled.role, toggled.state == !was,
      start.allSatisfy({ name, item in name == source || end[name] == nil || end[name] == item })
    else { return }
    let added = end.filter { start[$0.key] == nil }
    let removed = start.filter { end[$0.key] == nil }
    if !added.isEmpty && removed.isEmpty {
      // Retain a confirmed rule only when its entire prediction came true.
      // Already completed fields may remain visible throughout the change.
      if let prior, prior.applying(to: start) == end {
        rules[source] = prior
        return
      }
      if rules.count < 64 {
        rules[source] = Rule(start: start, toggled: toggled, added: added)
      }
    } else if added.isEmpty, var prior, prior.added == removed, prior.start == end {
      prior.reversed = true
      rules[source] = prior
    }
  }

  /// Only for a direct native press, after checking that the same element
  /// changed state. A small layout shift needs the exact learned outcome.
  public func confirmedReflow(
    at index: Int, from before: [Item], to after: [Item], original: CGRect, current: CGRect
  ) -> Bool {
    guard original.size == current.size, original.intersects(current),
      before.indices.contains(index), let source = before[index].name,
      let rule = rules[source], let start = view(before), rule.start == start,
      let end = view(after)
    else { return false }
    return rule.applying(to: start) == end
  }

  /// Work backwards through confirmed prerequisites. Return just the next
  /// index in this observation. The caller still has to request and review it.
  public func reveal(_ title: String, in items: [Item]) -> Int? {
    guard var goal = Self.key(title), let now = view(items), now[goal] == nil else { return nil }
    var seen = Set<Int>()
    var path = [Rule]()
    while seen.insert(goal).inserted {
      let candidates = rules.filter { _, rule in
        guard rule.reversed, let child = rule.added[goal] else { return false }
        return path.isEmpty ? child.state == nil : child.state != nil
      }
      guard candidates.count == 1, let (source, rule) = candidates.first else { return nil }
      path.append(rule)
      if now[source] != nil {
        // Check the whole predicted route before recommending even the first
        // step. An inner prerequisite may no longer be reachable.
        var predicted = now
        for step in path.reversed() {
          guard let next = step.applying(to: predicted) else { return nil }
          predicted = next
        }
        return items.firstIndex { $0.name == source }
      }
      goal = source
    }
    return nil
  }
}
