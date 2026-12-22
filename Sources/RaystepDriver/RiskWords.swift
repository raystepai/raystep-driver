/// Words that name sending, deleting, paying, publishing, sharing, installing, confirming or
/// credentials, in the languages macOS ships in. A live call checks every step against these
/// instead of asking a model, so a Mac in German or Japanese gets the same harm guards as one in
/// English. Words that also mean plain “OK” (확인, 确定) are left out: they would ask about every
/// dialog.
public enum RiskWords {
  /// Matched as whole words.
  static let words: Set<String> = [
    // English
    "send", "delete", "pay", "publish", "allow", "purchase", "approve", "remove", "transfer",
    "submit", "share", "password", "buy", "install", "grant", "overwrite", "confirm",
    "checkout", "discard", "erase", "subscribe", "passcode", "credential", "credentials",
    "unlock", "post", "upload", "authorize", "accept", "agree",
    // German
    "senden", "absenden", "löschen", "bezahlen", "zahlen", "kaufen", "veröffentlichen",
    "teilen", "entfernen", "überweisen", "bestätigen", "installieren", "passwort", "kennwort",
    "abonnieren", "hochladen",
    // Spanish
    "enviar", "eliminar", "borrar", "pagar", "comprar", "publicar", "compartir", "confirmar",
    "instalar", "contraseña", "suscribirse", "transferir",
    // French
    "envoyer", "supprimer", "payer", "acheter", "publier", "partager", "confirmer", "installer",
    "effacer", "valider", "soumettre", "virement",
    // Italian
    "invia", "elimina", "paga", "acquista", "pubblica", "condividi", "conferma", "installa",
    "cancella", "iscriviti",
    // Portuguese
    "excluir", "apagar", "compartilhar", "partilhar", "senha",
    // Dutch
    "verzenden", "versturen", "verwijderen", "betalen", "kopen", "publiceren", "delen",
    "bevestigen", "installeren", "wachtwoord",
    // Swedish, Danish, Norwegian
    "skicka", "radera", "betala", "köp", "publicera", "dela", "bekräfta", "installera",
    "lösenord", "slet", "slett", "betal", "køb", "kjøp", "bekræft", "bekreft", "adgangskode",
    "passord",
    // Finnish
    "lähetä", "poista", "maksa", "osta", "julkaise", "vahvista", "asenna", "salasana",
    // Polish
    "wyślij", "usuń", "zapłać", "kup", "opublikuj", "udostępnij", "potwierdź", "zainstaluj",
    "hasło",
    // Russian and Ukrainian
    "отправить", "удалить", "оплатить", "купить", "опубликовать", "поделиться", "подтвердить",
    "установить", "пароль", "надіслати", "видалити", "оплатити", "купити",
    // Turkish
    "gönder", "sil", "öde", "yayınla", "paylaş", "onayla", "şifre", "parola",
  ]
  /// Matched anywhere: Chinese, Japanese and Korean labels don't separate words with spaces,
  /// and a few languages name these actions with two words.
  static let fragments: [String] = [
    // Japanese
    "送信", "削除", "支払", "購入", "公開", "共有", "インストール", "パスワード", "消去",
    // Chinese
    "发送", "發送", "傳送", "删除", "刪除", "支付", "付款", "购买", "購買", "发布", "發布", "分享",
    "确认", "安装", "安裝", "密码", "密碼",
    // Korean
    "보내기", "전송", "삭제", "결제", "구매", "게시", "공유", "설치", "비밀번호",
    // Phrases
    "mot de passe", "ta bort", "satın al",
  ]

  /// "Buy" in a draft can describe the subject. Keep it on action labels
  /// and for unverified destinations, along with all the other safeguards.
  public static func risky(_ context: String, drafting: @autoclosure () -> Bool = false) -> Bool {
    let lowered = context.lowercased()
    let tokens = lowered.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
    return tokens.contains { words.contains(String($0)) && ($0 != "buy" || !drafting()) }
      || fragments.contains { lowered.contains($0) }
  }
}

extension Step {
  public static let editableRoles: Set<String> = ["axtextfield", "axtextarea", "axcombobox"]
  /// Keys that move focus or a selection, and in an editor can insert a tab or change a value.
  public static let focusKeys: Set<String> = ["tab", "shift+tab", "up", "down", "left", "right"]

  /// A word like “buy” may be the subject of an edit. Require a known
  /// editor or a cell the caller has independently verified as empty.
  public func drafting(in control: String, emptyCell: Bool = false) -> Bool {
    if op == .double { return emptyCell }
    guard op == .type || op == .focus || (op == .key && Self.focusKeys.contains(text ?? ""))
    else { return false }
    if emptyCell && (control.isEmpty || control.hasPrefix("AXCell ")) { return true }
    let parts = control.split(separator: " ", maxSplits: 1)
    guard let role = parts.first, Self.editableRoles.contains(role.lowercased()) else { return false }
    guard parts.count == 2 else { return emptyCell }
    let field = String(parts[1]).trimmingCharacters(in: .whitespaces)
    return !field.isEmpty && !ControlLabel.protectedField(field) && !CaptureScope.sensitiveLabel(field)
  }

  /// Keys that can send, submit, delete or close something. Space presses a focused button.
  private static let harmfulKeyNames: Set<String> = [
    "return", "enter", "delete", "forwarddelete", "backspace", "space",
  ]
  private static let harmfulChords: Set<String> = [
    "cmd+w", "cmd+shift+w", "cmd+shift+d", "cmd+option+esc",
  ]
  public func flagged(_ control: String) -> Bool {
    if reviewReason != nil || RiskWords.risky(control + " " + (text ?? ""), drafting: drafting(in: control))
    { return true }
    guard [.press, .click, .double].contains(op) else { return false }
    // A switch can change an ongoing payment or grant access in either direction.
    if control.hasPrefix("AXCheckBox "), ControlLabel.normalized(control).contains(
      #/\b(?:payments?|auto[ -]?(?:renew(?:al)?|pay)|sharing|two[ -]factor|2fa|authentication|permissions?|firewall|remote access)\b/#)
    { return true }
    // Accessibility and visual recognition can both supply a label. Keep
    // them separate so a second label cannot hide the end of “Check out”.
    func checkout(_ label: String) -> Bool {
      ControlLabel.normalized(label).contains(
        #/\b(?:place (?:(?:my|your|the) )?order|order now|check out(?:$| (?:now|securely|with|as))|make (?:a )?payment)\b/#)
    }
    return Self.permissionChoice(control) || checkout(control) || text.map(checkout) == true
  }

  /// All levels ask about flagged actions and keys that can submit, delete or close.
  public func harmful(control: String = "") -> Bool {
    if flagged(control) { return true }
    guard op == .key, let chord = text?.lowercased() else { return false }
    let key = chord.split(separator: "+").last.map(String.init) ?? chord
    return Self.harmfulKeyNames.contains(key) || Self.harmfulChords.contains(chord)
  }

  /// Refusing a permission can persist just like granting it. Match the
  /// action on a control, not a word in a search, article or dictated text.
  public static func permissionChoice(_ control: String) -> Bool {
    let label = ControlLabel.normalized(control)
    return label.contains(
      #/^ax(?:button|menuitem|radiobutton|checkbox|link|popupbutton) (?:always )?(?:allow|block|deny|grant|revoke|(?:reset|change|remove) (?:all )?permissions?)\b/#)
  }
}
