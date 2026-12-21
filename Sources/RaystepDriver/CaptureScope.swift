import Foundation

public struct CaptureScope: Equatable {
  private static let privateApps = [
    "app.raystep", "app.raystep.preview", "com.apple.passwords", "com.apple.keychainaccess",
    "com.apple.securityagent", "com.1password.1password", "com.agilebits.onepassword7",
    "com.bitwarden.desktop",
  ]
  private let excluded: Set<String>
  public static func customApps(_ saved: String) -> [String] {
    var seen = Set(privateApps)
    return saved.split { $0.isWhitespace || $0 == "," }
      .filter { seen.insert($0.lowercased()).inserted }.map(String.init)
  }
  public init(excluded: String, own: String) {
    self.excluded = Set(
      Self.customApps(excluded).map { $0.lowercased() }
        + [own.lowercased(), ""] + Self.privateApps)
  }
  public func visible(_ bundle: String) -> Bool { !excluded.contains(bundle.lowercased()) }

  // Some sites implement passwords, verification and payment details as plain text fields.
  public static func sensitiveLabel(_ label: String) -> Bool {
    let normal = label.replacing(#/([a-z])([A-Z])/#) { "\($0.1) \($0.2)" }.folding(
      options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive],
      locale: Locale(identifier: "en_US_POSIX"))
    if ["密码", "密碼", "验证码", "驗證碼", "パスワード", "認証コード", "비밀번호", "인증 코드"]
      .contains(where: { label.contains($0) })
    {
      return true
    }
    let words = " " + normal.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    return [
      "password", "passphrase", "passcode", "pin", "otp", "one time code", "two factor code",
      "verification code", "security code", "recovery code", "authentication code", "login code",
      "api key", "access token", "secret key", "client secret", "card number", "cvv", "cvc",
      "mot de passe", "code de verification", "cle api", "passwort", "bestatigungscode",
      "contrasena", "codigo de verificacion", "clave api", "senha", "codigo de verificacao",
      "chave api", "wachtwoord", "verificatiecode", "codice di verifica", "chiave api",
      "пароль", "код подтверждения",
    ].contains { words.contains(" " + $0 + " ") }
  }
}
