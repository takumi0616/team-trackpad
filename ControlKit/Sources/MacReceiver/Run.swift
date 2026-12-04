#if os(macOS)
import AppKit
import ServiceManagement
import ControlCore

/// Mac の受け手の違い（Control＝本人専用・Team Trackpad＝公開用。2026-11-29 本人「Control はそのまま自分用」「team trackpad としてアプリ化」）
public struct ReceiverConfig: Sendable {
    /// メニュー・知らせに出す名前
    public var appName: String
    /// 鍵を置く Keychain の service（アプリごとに分ける＝登録した iPhone も別々）
    public var keychainService: String
    /// 記録の置き場（~/Library/Logs/<ここ>）
    public var logFolder: String
    /// 前の版で組んだ iPhone が残っている間の名前（Control だけ）
    public var legacyName: String
    /// 何台もの iPhone で使う（1 人 1 つの色の印・参加の QR）
    public var groupMode: Bool
    /// 同じ Mac でもう一方の受け手も動いている時の、Bluetooth の名乗りの番（PeerBLE の BLEListener.advertiseSlot）
    public var advertiseSlot: Int
    /// もう一方の受け手の Bundle ID（動いているかを見る）
    public var otherBundleID: String
    /// 指の動きの量を trace.csv に残すか（Control は残す＝模擬の元。Team は既定で残さない＝公開版のプライバシーの方針どおり。
    /// 開発で要る時だけ `defaults write <受け手の Bundle ID> TraceMovements -bool YES`）
    public var traceMovements: Bool

    public init(appName: String, keychainService: String, logFolder: String, legacyName: String, groupMode: Bool,
                advertiseSlot: Int, otherBundleID: String, traceMovements: Bool) {
        self.appName = appName; self.keychainService = keychainService; self.logFolder = logFolder; self.legacyName = legacyName
        self.groupMode = groupMode; self.advertiseSlot = advertiseSlot; self.otherBundleID = otherBundleID; self.traceMovements = traceMovements
    }

    public static let team = ReceiverConfig(appName: "Team Trackpad", keychainService: "net.personalcast.teamtrackpad.mac", logFolder: "TeamTrackpadMac",
                                            legacyName: "Team Trackpad", groupMode: true,
                                            advertiseSlot: 1, otherBundleID: "net.personalcast.control.mac",
                                            traceMovements: UserDefaults.standard.bool(forKey: "TraceMovements"))
    /// 起動した時に 1 回だけ決める
    nonisolated(unsafe) public static var current = ReceiverConfig.team
    /// アプリが足す受け手の働き（無ければ入れない）。main.swift が `runReceiver` の前に入れる
    nonisolated(unsafe) public static var plugin: ReceiverPlugin?
}

/// 受け手を動かす（各アプリの main.swift から呼ぶ。戻らない）
public func runReceiver(_ config: ReceiverConfig) -> Never {
    ReceiverConfig.current = config
    runSelfTests()
    // 外から「ログインした時に開く」を入れる・様子を見る（2026-12-03・本人「macbookにteamtrackpadを常駐させておいて」）。
    // `open <受け手>.app --args --login-item-on` で入れて、そのまま動き続ける。`--login-item-status` は様子を出して終わる
    if CommandLine.arguments.contains("--login-item-status") {
        let st = SMAppService.mainApp.status
        print("login item: \(st == .enabled ? "入" : st == .requiresApproval ? "システム設定での許可待ち" : st == .notFound ? "未登録" : "切")（\(st.rawValue)）")
        fflush(stdout); exit(0)
    }
    if CommandLine.arguments.contains("--login-item-on"), SMAppService.mainApp.status != .enabled {
        try? SMAppService.mainApp.register()
    }
    let app = NSApplication.shared
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
    exit(0)
}

private func runSelfTests() {
// 試し：作った「操作」の出来事を AppKit がどう読むか（出さない・画面は動かさない）。
// `<受け手>.app/Contents/MacOS/<受け手> --selftest` として流す
    if CommandLine.arguments.contains("--selftest") {
    let p = CGPoint(x: 100, y: 100)
    var cases: [(String, Int, Double, Int)] = [("smartZoom", GestureKind.smartZoom, 0, 0)]
    for ph in [1, 2, 4, 8] { cases += [("magnify", GestureKind.magnify, 0.05, ph), ("rotate", GestureKind.rotate, 7.5, ph)] }
    for (name, kind, v, ph) in cases {
        guard let cg = Injector.gestureEvent(kind: kind, value: v, phase: ph, at: p), let ns = NSEvent(cgEvent: cg) else { print("\(name): 作れない"); continue }
        var extra = ""
        if ns.type == .magnify { extra = String(format: " magnification=%.3f phase=%lu", ns.magnification, ns.phase.rawValue) }
        if ns.type == .rotate { extra = String(format: " rotation=%.2f phase=%lu", ns.rotation, ns.phase.rawValue) }
        print("\(name) 段階\(ph): NSEvent.type=\(ns.type.rawValue)\(extra)")
    }
    exit(0)
}

// アプリが足した試し（ReceiverPlugin.runSelfTests。終わったら exit する）
MainActor.assumeIsolated { ReceiverConfig.plugin?.runSelfTests() }
}
#endif
