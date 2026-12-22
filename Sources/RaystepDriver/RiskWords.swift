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
  /// Keys that can send, submit, delete or close something. Space presses a focused button.
  private static let harmfulKeyNames: Set<String> = [
    "return", "enter", "delete", "forwarddelete", "backspace", "space",
  ]
  private static let harmfulChords: Set<String> = [
    "cmd+w", "cmd+shift+w", "cmd+shift+d", "cmd+option+esc",
  ]
  /// What every level asks about: sending, deleting, paying, sharing or credentials by name, a
  /// step already flagged for review, and keys that submit, delete or close. Typed text can't
  /// hold a line break at all: step validation refuses it.
  public func harmful(control: String = "") -> Bool {
    if reviewReason != nil || RiskWords.risky(control + " " + (text ?? "")) { return true }
    guard op == .key, let chord = text?.lowercased() else { return false }
    let key = chord.split(separator: "+").last.map(String.init) ?? chord
    return Self.harmfulKeyNames.contains(key) || Self.harmfulChords.contains(chord)
  }
}
