import AppKit

extension CGRect {
  /// Browsers can flatten offscreen links to one-point strips at the edge
  /// of a scroll area. They still expose names, addresses and AXPress.
  var hasTargetArea: Bool { !isNull && width >= 2 && height >= 2 }

  /// A browser can report the full rectangle of a link below its window.
  /// The display can contain that rectangle even when the page doesn't.
  func targetableLink(in viewport: CGRect?) -> Bool {
    hasTargetArea && (viewport?.contains(self) ?? true)
  }
}

/// Let a visible container finish a short branch after the breadth-first
/// walk fills up. Forms and dialogs keep their own queue.
/// The time limit, redaction pass and final control count are unchanged.
enum WalkRegion {
  case ordinary, navigation, visible

  private static func allowance(for children: Int) -> Int {
    // A large group can consume all the spare slots before the walk
    // reaches a visible row with a single link. Keep a small reserve for
    // containers that can finish in one slot.
    children == 1 ? 128 : 96
  }

  var limit: Int { self == .navigation ? 500 + 64 : 500 }

  func canAppend(count: Int, extra: Int, children: Int) -> Bool {
    count - extra < limit || (self == .visible && extra < Self.allowance(for: children))
  }

  /// A bounds request crosses processes. Only make one if the children
  /// could actually use some of the visible allowance.
  static func needsBounds(count: Int, extra: Int, children: Int) -> Bool {
    children > 0 && extra < allowance(for: children) && count - extra + children > ordinary.limit
  }

  func entering(_ subrole: String?, available: Bool, visible: @autoclosure () -> Bool = false) -> Self {
    guard available else { return .ordinary }
    if self == .navigation
      || ["AXLandmarkNavigation", "AXLandmarkComplementary", "AXLandmarkBanner"].contains(subrole)
    {
      return .navigation
    }
    // Test each parent independently. A long list can span the whole
    // document while only its final row is on screen.
    return visible() ? .visible : .ordinary
  }
}

/// A section can have both a sidebar link and a card linking to a filtered view.
/// Keep the actual URLs local. A query on the card never becomes part of the press.
struct SectionLink {
  let destination: URL
  let navigation: Bool

  static func primary(_ links: [Self], on page: URL, preferred: Int = 0) -> Int? {
    guard links.count > 1, page.scheme == "https", let host = page.host,
      page.user == nil, page.password == nil, links.indices.contains(preferred)
    else { return nil }
    let index: Int
    if let first = links.firstIndex(where: \.navigation) {
      guard links.lastIndex(where: \.navigation) == first else { return nil }
      index = first
    } else {
      // A cover and a heading often have the very same link. Preserve
      // the exact control the caller selected when they are equivalent.
      let chosen = links[preferred].destination.absoluteString
      guard links.allSatisfy({ $0.destination.absoluteString == chosen }) else { return nil }
      index = preferred
    }
    guard links[index].destination.query == nil, links[index].destination != page,
      let path = URLComponents(url: links[index].destination, resolvingAgainstBaseURL: false)?.percentEncodedPath,
      let decoded = path.removingPercentEncoding, !decoded.contains("%")
    else { return nil }

    let words = decoded.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
      .joined(separator: " ")
    guard !RiskWords.risky(words),
      !words.contains(#/\b(?:log ?out|sign ?out|unsubscribe|check out|place order|revoke|reset|download)\b/#)
    else { return nil }
    for link in links {
      let url = link.destination
      guard url.scheme == "https", url.host == host, url.port == page.port,
        url.user == nil, url.password == nil, url.fragment == nil,
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath == path
      else { return nil }
    }
    return index
  }
}

extension Control {
  /// A link in a nested document or dialog cannot stand for the outer page.
  private func navigationLandmark(in document: AXUIElement) -> Bool? {
    var node = ref
    var navigation = false
    for _ in 0..<24 {
      guard let parent = elementAttribute(node, "AXParent") else { return nil }
      if parent == document { return navigation }
      guard let role = attribute(parent, "AXRole") as? String, role != "AXWebArea" else { return nil }
      switch attribute(parent, "AXSubrole") as? String {
      case "AXLandmarkNavigation": navigation = true
      case "AXApplicationDialog", "AXApplicationAlertDialog": return nil
      default: break
      }
      node = parent
    }
    return nil
  }

  fileprivate func sectionLink(in document: AXUIElement) -> SectionLink? {
    guard let linkHash, let destination = attribute(ref, "AXURL") as? URL,
      destination.absoluteString.hashValue == linkHash,
      attribute(ref, "AXHasPopup") as? Bool != true, let navigation = navigationLandmark(in: document)
    else { return nil }
    return SectionLink(destination: destination, navigation: navigation)
  }
}

@_spi(Raystep) extension Frame {
  /// Only for an unqualified section name. Keep ordinals and explicit targets
  /// bound to their original control. Normal dispatch and rechecks still apply.
  @MainActor public func primaryNavigationLink(for item: Control) -> Control? {
    guard dialog == nil, item.linkHash != nil, !item.fieldName.isEmpty,
      item.label.count < "AXLink ".count + 100, !CaptureScope.sensitiveLabel(item.label),
      let document, let page = attribute(document, "AXURL") as? URL, showsPage(page),
      let app = Target.frontApplication(in: self), Browsers.all.contains(app.bundleIdentifier ?? "")
    else { return nil }
    let matches = group(item)
    guard matches.count > 1, let preferred = matches.firstIndex(where: { $0.same(as: item) })
    else { return nil }
    var links = [SectionLink]()
    for match in matches {
      guard canReference(match), let link = match.sectionLink(in: document) else { return nil }
      links.append(link)
    }
    guard let index = SectionLink.primary(links, on: page, preferred: preferred) else { return nil }
    let selected = matches[index]
    guard selected.rect.hasTargetArea,
      let current = Control(selected.ref), current.same(as: selected)
    else { return nil }
    return selected
  }
}

/// Snapshot the document at capture time. Reading the old AX object after a
/// client-side navigation can return the new location for both observations.
struct PageAddress: Equatable {
  private let address: Int
  private let origin: Int

  init?(_ url: URL?) {
    guard let url, url.scheme == "https", let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil else { return nil }
    address = url.absoluteString.hashValue
    var site = Hasher()
    site.combine(host.lowercased())
    site.combine(url.port)
    origin = site.finalize()
  }

  func sameOrigin(as url: URL) -> Bool { origin == Self(url)?.origin }

  func changed(from old: Self?) -> Bool {
    old != nil && old != self
  }

  func matches(link: Int?) -> Bool { address == link }

  func reached(_ destination: Int?, from old: Self?) -> Bool {
    changed(from: old) && matches(link: destination)
  }
}

@_spi(Raystep) extension Frame {
  /// The browser can recreate every control after a press. Keep an opaque
  /// comparison tied to the tab and the captured address, never the old AX tree.
  public struct PageIdentity: Equatable {
    fileprivate let view: ViewIdentity
    fileprivate let address: PageAddress

    public func matches(link: Int?) -> Bool { address.matches(link: link) }
  }

  public var pageIdentity: PageIdentity? {
    guard window != nil, document != nil, dialog == nil, let pageAddress else { return nil }
    return PageIdentity(view: identity, address: pageAddress)
  }

  /// A history button may change the page without exposing a destination
  /// of its own. This cannot establish that the desired page was reached.
  public func changedPage(in next: Frame) -> Bool {
    guard let before = pageIdentity, let after = next.pageIdentity, before.view == after.view
    else { return false }
    return after.address.changed(from: before.address)
  }

  /// A navigation receipt only verifies reaching a link's address. It says
  /// nothing about completion of the task or about a page still loading.
  public func followedLink(_ step: Step, in next: Frame) -> Bool {
    guard step.op == .press, let before = pageIdentity, let after = next.pageIdentity,
      before.view == after.view,
      let item = control(step), canReference(item), item.linkMenuOpen == nil
    else { return false }
    return after.address.reached(item.linkHash, from: before.address)
  }

  public func showsPage(_ url: URL) -> Bool {
    guard let pageAddress, document != nil else { return false }
    return pageAddress == PageAddress(url)
  }

  public func sameSite(as url: URL) -> Bool {
    document != nil && pageAddress?.sameOrigin(as: url) == true
  }

  /// Only the currently focused item in a web menu. A permanent sidebar of
  /// menu items, an editor and a dialog do not establish a dismissible menu.
  @MainActor public var focusedWebMenu: Bool {
    guard dialog == nil, let document, let keyboardFocus,
      let item = controls.first(where: { $0.ref == keyboardFocus }),
      item.label.hasPrefix("AXMenuItem "), canReference(item), item.webArea == document,
      let menu = elementAttribute(item.ref, "AXParent"),
      attribute(menu, "AXRole") as? String == "AXMenu",
      attribute(item.ref, "AXFocused") as? Bool == true,
      let current = Control(item.ref), current.same(as: item)
    else { return false }
    return true
  }
}
