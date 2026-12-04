#if os(iOS)
import SwiftUI
import UIKit
import ControlCore

/// トラックパッド役の画面が使う、アプリ全体の持ち物（秘密の入れ物）と、この iPhone の名前。
/// Team Trackpad の根の画面が持つ（もう 1 つのアプリも、同じ名前の関数を使う）。
@MainActor
public final class PadModel: ObservableObject {
    public let secrets: SecretStore

    public init(secrets: SecretStore? = nil) {
        self.secrets = secrets ?? KeychainSecretStore(service: Bundle.main.bundleIdentifier ?? "net.personalcast.teamtrackpad")
    }

    /// Mac に登録する時の名前（Mac のメニューに出る）
    public static func deviceDisplayName() -> String {
        var sys = utsname(); uname(&sys)
        let id = withUnsafeBytes(of: &sys.machine) { p in String(decoding: p.prefix(while: { $0 != 0 }), as: UTF8.self) }
        // 英語の端末では英語の書き方に（2026-12-04 点検の改善点 10）
        switch id {
        case "iPhone12,8": return tr("iPhone SE（第 2 世代）", "iPhone SE (2nd generation)")
        case "iPhone14,6": return tr("iPhone SE（第 3 世代）", "iPhone SE (3rd generation)")
        case "iPhone18,5": return "iPhone 17e"
        default: return id.hasPrefix("iPhone") ? tr("iPhone（\(id)）", "iPhone (\(id))") : UIDevice.current.model
        }
    }

    /// 機種の短い名（SE2・17e など。分からなければ iphone）
    public static func deviceShortName() -> String {
        var sys = utsname(); uname(&sys)
        let id = withUnsafeBytes(of: &sys.machine) { p in String(decoding: p.prefix(while: { $0 != 0 }), as: UTF8.self) }
        switch id {
        case "iPhone12,8": return "se2"
        case "iPhone18,5": return "17e"
        default: return id.hasPrefix("iPhone") ? id.replacingOccurrences(of: ",", with: "-").lowercased() : "sim"
        }
    }
}

/// 設定の名前（画面の @AppStorage で読む。端末に覚える）。トラックパッドの指の決まりに効く物
public enum PadPref {
    /// ポインタの速さの倍率（既定 1.0＝Mac の「軌跡の速さ」のまま）。11/27 から Mac の設定に掛ける倍率にした
    public static let padSpeedScale = "ctl_pad_speed_scale"
    public static let padAccel = "ctl_pad_accel"          // 加速（既定 1.0）
    public static let scrollSpeed = "ctl_scroll_speed"    // スクロールの速さ（既定 1.0）
    /// 指を止めて押し続けても押し込みにする（予備・既定 切。一気に押し込んだ揺れを拾えない時のため）
    public static let holdToPress = "ctl_hold_to_press"
    /// 押し込みでクリック（既定 切。11/27 本人「押し込みが過敏」「押し込みでクリックになる機能はやめて」）
    public static let pressClick = "ctl_press_click"
    /// 画面役のポインタの大きさ（Mac の比のままを 1 とした倍率。11/27 本人「17e の画面のマウスカーソルがデカくて使いづらい」）
    public static let cursorScale = "ctl_cursor_scale"
    /// ダブルクリックの間隔（秒・離してから 2 回目に触るまで。1 回のクリックはこの分遅れて効く）
    public static let doubleTapWindow = "ctl_double_tap_window"
    /// 2 台の線を Bluetooth で先に試す（既定 入。切ると Wi-Fi だけ。11/27 本人「Bluetooth を作る」）
    public static let preferBluetooth = "ctl_prefer_bluetooth"
    /// Windows のようなタップ（既定 入。Mac の「タップでクリック」「ドラッグ」が切でも、タップ・2 回・たたいてなぞるを効かせる）
    public static let windowsTaps = "ctl_windows_taps"
    // スクロールの向き・タップでクリック・3 本指などは、つないだ Mac の設定に合わせる（この iPhone では決めない）

    /// この iPhone だけで決める物（速さの倍率・加速・スクロールの速さ）を指の決まりに入れる
    public static func applyLocal(to s: inout TrackpadEngine.Settings, profile: TrackpadProfile) {
        let d = UserDefaults.standard
        s.pointerSpeed = profile.pointerSpeed * (d.object(forKey: padSpeedScale) as? Double ?? 1.0)
        s.acceleration = d.object(forKey: padAccel) as? Double ?? 1.0
        s.scrollSpeed = d.object(forKey: scrollSpeed) as? Double ?? 1.0
        s.pressClick = d.object(forKey: pressClick) as? Bool ?? false
        s.holdToPress = d.bool(forKey: holdToPress)
        s.windowsTaps = d.object(forKey: windowsTaps) as? Bool ?? true
        s.doubleTapWindow = d.object(forKey: doubleTapWindow) as? Double ?? TrackpadEngine.Settings().doubleTapWindow
    }
}

/// 起動の時の印（DEBUG の確かめ用。撮影の道具が -KN_MOCK 1 -KN_ROUTE <画面> を付ける）
public enum PadLaunch {
    /// 見本の時の印の名前を、アプリがさらに足せる（同じ見本の印を別の名前でも受けたいアプリ用）
    nonisolated(unsafe) public static var extraMockKeys: [String] = []
    /// -KN_MOCK 1：見本の内容で起動する（シミュレータ・撮影用）
    public static var mock: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "KN_MOCK") || extraMockKeys.contains { d.bool(forKey: $0) }
    }
    /// -KN_ROUTE <画面>：起動してすぐ開く画面（撮影用。見本の時だけ効く）
    public static var route: String { mock ? (UserDefaults.standard.string(forKey: "KN_ROUTE") ?? "") : "" }
    /// -KN_AUTOCONNECT 1：起動してすぐ、選んでいる Mac へつなぐ（検証用の SE での試し用。2026-12-02）
    public static var autoConnect: Bool { UserDefaults.standard.bool(forKey: "KN_AUTOCONNECT") }
}
#endif
