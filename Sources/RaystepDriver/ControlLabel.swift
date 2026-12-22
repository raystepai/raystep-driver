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
  public static func protectedField(_ field: String) -> Bool {
    let name = normalized(field).trimmingCharacters(in: .punctuationCharacters)
    return ["to", "cc", "bcc"].contains(name)
      || name.contains(#/\b(?:recipients?|amount|account|routing|iban|payment|billing|balance)\b/#)
  }
}
