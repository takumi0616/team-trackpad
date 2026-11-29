#if os(macOS)
import Foundation

/// アプリが受け手に足す働き（Control の「直接の線」など）。共有の受け手（Team Trackpad と分け合う）はこの窓口だけを知る。
/// `ReceiverConfig.plugin` に入れた物があれば、受け手の起動・鍵の取り消し・登録・メニューの行から呼ばれる。入れなければ何も起きない。
@MainActor
public protocol ReceiverPlugin: AnyObject {
    /// 受け手が起動した・登録の取り消しの後などに、働きを（再）開始する
    func restart(host: ReceiverPluginHost)
    /// 受け手が止まる
    func stop()
    /// 前の版の合言葉の iPhone を取り消した・登録を全部消した（鍵を作り直す時）
    func devicesReset()
    /// 登録した iPhone へ、登録の直後とつながるたびに渡す知らせ（無ければ nil）。参加の人には渡さない
    func commandForRegistered(host: ReceiverPluginHost) -> String?
    /// メニューに出す 1 行（status は restart で host.setStatus が渡した最後の文字）
    func menuTitle(status: String) -> String
    /// 起動の引数に試しが付いていれば、それをして exit する（無ければ何もしない）
    func runSelfTests()
}

/// 受け手がプラグインへ渡す窓口
public struct ReceiverPluginHost {
    /// Bluetooth・Bonjour での名乗り
    public var name: String
    /// 前の版の合言葉（その iPhone が残っている間だけ。無ければ nil）
    public var legacyKey: () -> Data?
    /// 記録（trace）へ 1 行
    public var trace: (String) -> Void
    /// メニューの行に出す状態の文字を渡す
    public var setStatus: (String) -> Void
}
#endif
