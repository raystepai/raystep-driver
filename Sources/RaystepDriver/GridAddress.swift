import Foundation

/// A single, unqualified spreadsheet address. The driver must still
/// confirm both visible axes and the actual cell under the point.
public struct GridAddress: Equatable, Hashable, CustomStringConvertible {
  public let column, row: Int
  public init?(column: Int, row: Int) {
    guard (0..<18_278).contains(column), (0..<9_999_999).contains(row) else { return nil }
    self.column = column
    self.row = row
  }
  public init?(_ label: String) {
    let value = label.trimmingCharacters(in: .whitespaces)
    guard let parts = value.wholeMatch(of: #/(?i)(?:cell )?([A-Za-z]{1,3})([1-9][0-9]{0,6})/#),
      let number = Int(parts.2), parts.1.utf8.allSatisfy({ $0 < 128 })
    else { return nil }
    let index = parts.1.uppercased().utf8.reduce(0) { $0 * 26 + Int($1) - 64 }
    self.init(column: index - 1, row: number - 1)
  }

  public var letters: String {
    var n = column + 1
    var result = ""
    while n > 0 {
      n -= 1
      result = String(UnicodeScalar(65 + n % 26)!) + result
      n /= 26
    }
    return result
  }
  public var description: String { letters + String(row + 1) }

  public static func mentions(in request: String) -> [GridAddress] {
    var result = [GridAddress]()
    for match in request.matches(of: #/\b([a-zA-Z]{1,3}|[a-zA-Z] )([1-9][0-9]{0,6})\b/#) {
      if let address = GridAddress(match.1.trimmingCharacters(in: .whitespaces) + match.2),
        !result.contains(address)
      { result.append(address) }
    }
    return result
  }

  /// A Delete key acts on the selection, regardless of the model's intent.
  /// Reject an explicit different address or range before offering a review.
  public func permitsSingleDelete(in request: String) -> Bool {
    Self.mentions(in: request).allSatisfy { $0 == self }
  }
}

/// Some grids only expose “value, table, …” in a cell's accessible title.
/// A commit has to change exactly the value, leaving the descriptor intact.
public struct GridValue: Equatable {
  public let content: Int
  private let title: Int
  private let descriptor: Int?

  private init(text: String, title: String, descriptor: String?) {
    self.title = title.hashValue
    content = text.hashValue
    self.descriptor = descriptor?.hashValue
  }

  public init?(value: String?, title: String, table: String) {
    if let value {
      self.init(text: value, title: title, descriptor: nil)
    } else {
      guard let parts = Self.parts(title: title, table: table) else { return nil }
      self.init(text: parts.text, title: title, descriptor: parts.descriptor)
    }
  }

  /// Some tables expose only text plus a header role in AXTitle. Require
  /// the corner to demonstrate the format and both axes to agree on the role.
  public static func compact(title: String?, corner: String, rowHeader: Bool, columnHeader: Bool)
    -> (value: Self, text: String)?
  {
    let row = "Row header cell", column = "Column header cell"
    let both = column + ", " + row
    guard let title, corner == both || corner.hasSuffix(", " + both) else { return nil }
    let role = columnHeader ? (rowHeader ? both : column) : (rowHeader ? row : "")
    let text: String
    if role.isEmpty { text = title }
    else if title == role { text = "" }
    else if title.hasSuffix(", " + role) { text = String(title.dropLast(role.count + 2)) }
    else { return nil }
    return (Self(text: text, title: title, descriptor: role), text)
  }

  public static func parts(title: String, table: String) -> (text: String, descriptor: String)? {
    guard let name = table.components(separatedBy: ", ").first, !name.isEmpty else { return nil }
    let fields = title.components(separatedBy: ", ")
    guard let index = fields.firstIndex(of: name), index + 1 < fields.count,
      fields.lastIndex(of: name) == index else { return nil }
    return (fields[..<index].joined(separator: ", "), fields[index...].joined(separator: ", "))
  }

  public func confirms(_ text: String, since old: Self) -> Bool {
    descriptor == old.descriptor && content == text.hashValue
  }

  public var isEmpty: Bool { content == "".hashValue }
}

/// Bound a model's proposed correction to the two real axes of a small
/// visible table. Unrelated cell contents stay out of decision requests.
public struct GridLabels: Equatable {
  public let row, column: String
  public let onlyColumn: Bool
  public let address: GridAddress

  public init?(address: GridAddress, rows: [String], columns: [String]) {
    guard rows.indices.contains(address.row), columns.indices.contains(address.column)
    else { return nil }
    // A heading being edited is the old value. Do not disclose it.
    let row = address.column == 0 || address.row == 0 ? "" : rows[address.row]
    let column = address.row == 0 ? "" : columns[address.column]
    for (name, all) in [(row, rows), (column, columns)] where !name.isEmpty {
      guard name.count <= 36, !name.hasPrefix("="),
        !CaptureScope.sensitiveLabel(name), !ControlLabel.protectedField(name),
        all.filter({ ControlLabel.normalized($0) == ControlLabel.normalized(name) }).count == 1
      else { return nil }
    }
    self.address = address
    self.row = row
    self.column = column
    onlyColumn = columns.dropFirst().filter { !$0.isEmpty }.count == 1
  }
}

/// Match an explicitly named correction before opening any editor. Even a
/// good vision model can count one row too few when a table has headings.
public struct GridHeaders {
  public let rows, columns: [String]
  public init(rows: [String], columns: [String]) {
    self.rows = rows
    self.columns = columns
  }

  public func labels(for address: GridAddress) -> GridLabels? {
    GridLabels(address: address, rows: rows, columns: columns)
  }
}

/// Report arithmetic on verified plain numbers with an explicit range.
/// Signs, precision and the end of the range are part of the evidence.
public struct GridNumbers {
  public let start, end: GridAddress
  public let sum: String
  public let text: String

  public static func numeric(_ text: String) -> Bool {
    text.wholeMatch(of: #/-?(?:0|[1-9][0-9]{0,11})(?:\.[0-9]{1,6})?/#) != nil
  }

  public init?(column: Int, from row: Int, values: [String]) {
    guard (1...64).contains(values.count),
      let start = GridAddress(column: column, row: row),
      let end = GridAddress(column: column, row: row + values.count - 1) else { return nil }
    var result = Decimal.zero
    for value in values {
      guard Self.numeric(value), let number = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
      else { return nil }
      result += number
    }
    self.start = start
    self.end = end
    sum = NSDecimalNumber(decimal: result).stringValue
    text = "Verified \(start):\(end) in order [\(values.joined(separator: ", "))]. Sum = \(sum)."
  }
}
