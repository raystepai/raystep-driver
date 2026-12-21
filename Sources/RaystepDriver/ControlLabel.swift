import Foundation

public enum ControlLabel {
  public static func normalized(_ value: String) -> String {
    value.lowercased().replacingOccurrences(of: "‑", with: "-")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: "….:"))
  }
  public static func field(_ role: String) -> Bool {
    ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)
  }
}
