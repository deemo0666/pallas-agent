import Foundation

/// Labels from the observed app are compared as data on both platforms.
enum ControlConfirmation {
    private static let sendIcons = ["↑", "⬆", "➤", "➢", "➔", "arrow.up", "paperplane", "paper plane"]

    /// Substrings in non-space-delimited scripts (zh-Hans, zh-Hant, ja, ko) that pay, send, delete or order.
    private static let seriousCJK = [
        // 简体中文
        "发送", "发消息", "回复", "转发", "发布", "发表", "删除", "移除", "清空", "注销",
        "支付", "付款", "结算", "结账", "转账", "购买", "下单", "提现", "充值", "订阅", "捐", "打赏", "发红包", "打车",
        "确认支付", "确认付款", "确认下单", "提交订单", "立即支付", "立即购买", "去支付", "去结算",
        // 繁體中文
        "傳送", "發送", "發佈", "發表", "刪除", "轉帳", "購買", "下單", "提領", "儲值", "訂閱", "結帳", "回覆", "轉發", "註銷",
        // 日本語
        "送信", "投稿", "削除", "購入", "支払", "注文", "振込", "送金", "決済", "登録解除", "退会", "返信", "転送",
        // 한국어
        "전송", "보내기", "게시", "삭제", "결제", "구매", "주문", "송금", "이체", "구독", "출금", "충전", "답장", "탈퇴",
    ]

    /// Additional CJK substrings that ask before pressing (confirmations, bookings, cancellations).
    private static let riskyCJK = [
        "提交", "确认", "预订", "预定", "叫车", "退订", "同意", "允许", "授权",
        "確認", "預訂", "退訂", "允許", "授權",
        "確定", "承認", "許可", "予約", "同意", "解約",
        "확인", "제출", "예약", "동의", "허용", "해지",
    ]

    /// Space-delimited words (en, es, fr, de, pt, it, ru) that pay, send, delete or order.
    private static let seriousWords: Set<String> = [
        // English
        "send", "reply", "forward", "post", "publish", "delete", "remove", "erase", "trash", "discard",
        "pay", "purchase", "buy", "checkout", "transfer", "withdraw", "subscribe", "donate", "tip",
        // Español
        "enviar", "publicar", "eliminar", "borrar", "pagar", "comprar", "transferir", "suscribirse",
        // Français
        "envoyer", "publier", "supprimer", "effacer", "payer", "acheter", "transférer", "abonner",
        // Deutsch
        "senden", "veröffentlichen", "löschen", "entfernen", "bezahlen", "zahlen", "kaufen", "überweisen", "abonnieren", "bestellen",
        // Português
        "enviar", "publicar", "excluir", "apagar", "pagar", "comprar", "transferir", "assinar",
        // Italiano
        "invia", "inviare", "pubblica", "elimina", "cancella", "paga", "pagare", "acquista", "compra", "trasferisci",
        // Русский
        "отправить", "опубликовать", "удалить", "очистить", "оплатить", "купить", "перевести", "подписаться", "заказать",
    ]

    /// Additional space-delimited words that ask before pressing.
    private static let riskyWords: Set<String> = [
        "submit", "confirm", "request", "reserve", "book", "unsubscribe", "agree", "accept", "redeem", "refill", "authorize", "allow",
        "confirmar", "reservar", "aceptar", "autorizar",
        "confirmer", "réserver", "accepter", "autoriser", "valider",
        "bestätigen", "reservieren", "buchen", "zustimmen", "akzeptieren", "abmelden",
        "conferma", "prenota", "accetta", "autorizza",
        "подтвердить", "забронировать", "принять", "разрешить", "отписаться",
    ]

    /// Steps that also require device owner authentication in that mode.
    static func serious(_ label: String) -> Bool {
        let lower = label.lowercased()
        if sendIcons.contains(where: lower.contains) { return true }
        if seriousCJK.contains(where: lower.contains) { return true }
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: seriousWords) { return true }
        if words.contains("check") && words.contains("out") { return true }
        if words.contains("sign") && words.contains("out") { return true }
        if words.contains("log") && words.contains("out") { return true }
        return words.contains("place") && words.contains("order") || lower.contains("order now")
    }

    /// Serious labels that only send or publish: they reach other people but spend nothing and delete nothing.
    private static let sendingCJK = ["发送", "发消息", "回复", "转发", "发布", "发表", "傳送", "發送", "發佈", "發表", "回覆", "轉發",
                                     "送信", "投稿", "返信", "転送", "전송", "보내기", "게시", "답장"]
    private static let sendingWords: Set<String> = [
        "send", "reply", "forward", "post", "publish", "enviar", "publicar", "envoyer", "publier", "senden", "veröffentlichen",
        "invia", "inviare", "pubblica", "отправить", "опубликовать",
    ]

    /// A serious label that pays, orders or deletes, rather than only sending (PermissionCenter's money level).
    static func money(_ label: String) -> Bool {
        guard serious(label) else { return false }
        let lower = label.lowercased()
        if sendIcons.contains(where: lower.contains) { return false }
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: sendingWords), words.isDisjoint(with: seriousWords.subtracting(sendingWords)) { return false }
        let cjk = seriousCJK.filter { lower.contains($0) }
        if !cjk.isEmpty, cjk.allSatisfy({ sendingCJK.contains($0) }) { return false }
        return true
    }

    /// Steps that ask before a press.
    static func risky(_ label: String) -> Bool {
        if serious(label) { return true }
        let lower = label.lowercased()
        if riskyCJK.contains(where: lower.contains) { return true }
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: riskyWords) { return true }
        if lower.contains("complete reservation") { return true }
        return words.contains("cancel") && !words.isDisjoint(with: ["subscription", "membership", "plan", "order", "ride", "trip",
                                                                     "reservation", "booking", "premium", "service", "line"])
    }
}
