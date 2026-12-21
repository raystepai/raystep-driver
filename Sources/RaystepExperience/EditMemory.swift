/// Decide which observation to request first, never whether input is safe.
/// A verified edit is evidence for a role on the same kind of surface.
/// A failed readback withdraws that prediction.
public struct EditMemory {
  public struct Editor: Hashable {
    let role: String
    let web: Bool
    public init?(_ label: String, web: Bool) {
      let role = String(label.prefix { $0 != " " })
      guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else { return nil }
      self.role = role
      self.web = web
    }
  }
  private var confirmed = Set<Editor>()
  public init() {}
  public func predicts(_ editor: Editor) -> Bool { confirmed.contains(editor) }
  public mutating func record(_ editor: Editor, verified: Bool) {
    if verified { confirmed.insert(editor) } else { confirmed.remove(editor) }
  }
}
