#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation
import Combine
import GameController
import ControlCore

// MARK: - トラックパッド役

public struct PadRoleView: View {
    @StateObject private var role: PadRole
    @State private var scanning = false
    @State private var scanError: String?
    @State private var registering: MacRegistration?
    /// 「忘れる」の確かめ（2026-12-04 点検の改善点 1：押すとすぐ消えていた）
    @State private var confirmForget = false

    public init(role: PadRole) { _role = StateObject(wrappedValue: role) }

    public var body: some View {
        Group {
            if role.showsSurface {
                PadSurfaceScreen(role: role)
            } else {
                setup
            }
        }
        .onDisappear { role.disconnect() }
        // 11/27 本人「小さなパソコンにする時、はじめから Bluetooth 接続に」：組があれば、開いたらすぐ（Bluetooth から）つなぐ
        .onAppear {
            if PadLaunch.route == "pad" { role.showcase(); return }
            role.refreshMacPassword()
            if role.hasPairing, role.phase == .idle { role.connect() }
        }
        // ほかのアプリから戻った時は、線が生きているかすぐ確かめる（2026-12-04 点検の改善点 7）
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in role.cameForward() }
        .confirmationDialog(PadBrand.isTeam ? tr("この Mac を忘れますか？", "Forget this Mac?") : tr("組を忘れますか？", "Forget this pairing?"),
                            isPresented: $confirmForget, titleVisibility: .visible) {
            Button(PadBrand.isTeam ? tr("忘れる", "Forget") : tr("組を忘れる", "Forget pairing"), role: .destructive) { role.forget() }
        } message: {
            Text(PadBrand.isTeam
                 ? tr("この iPhone から鍵を消します。もう一度つなぐには、Mac での登録が要ります（Mac のメニューの「iPhone を登録する」の QR を読み直します）。",
                      "This removes the key from this iPhone. To connect again, you'll need to register on the Mac again (scan the QR code from \"Register iPhone\" in the Mac's menu).")
                 : tr("この iPhone から鍵を消します。もう一度つなぐには、\(PadBrand.peerWord)の QR を読み直します。",
                      "This removes the key from this iPhone. To connect again, scan the \(PadBrand.peerWord)'s QR code again."))
        }
        .sheet(isPresented: $scanning) {
            QRScanSheet { text in
                scanning = false
                if let p = PairingPayload.decode(text), p.isOneTime {
                    // Mac の受け手の QR：Mac で「登録する」を押してもらい、この iPhone だけの鍵を受け取る
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { registering = MacRegistration(payload: p) }
                } else if let p = PairingPayload.decode(text) {
                    role.remember(p)
                    role.connect()
                } else {
                    scanError = tr("この QR は \(PadBrand.appName) の QR ではありません", "This isn't a \(PadBrand.appName) QR code")
                }
            }
        }
        .sheet(item: $registering) { reg in
            MacRegistrationSheet(reg: reg) { saved in
                role.remember(saved)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { role.connect() }
            }
        }
        .alert(tr("読み取れません", "Can't read this code"), isPresented: Binding(get: { scanError != nil }, set: { if !$0 { scanError = nil } })) {
            Button(tr("閉じる", "Close"), role: .cancel) { scanError = nil }
        } message: { Text(scanError ?? "") }
    }

    private var setup: some View {
        List {
            Section {
                switch role.phase {
                case .idle:
                    // Team の時は Team の言葉（2026-12-04 点検の改善点 10）
                    Text(PadBrand.isTeam
                         ? (role.hasPairing ? tr("前につないだ Mac へつなげます", "Connect to the Mac you used before") : tr("まだ Mac を登録していません", "No Mac registered yet"))
                         : (role.hasPairing ? tr("前に組にした\(PadBrand.peerWord)へつなげます", "Connect to the \(PadBrand.peerWord) you paired with before") : tr("まだ\(PadBrand.peerWord)と組になっていません", "Not paired with a \(PadBrand.peerWord) yet"))).foregroundStyle(.secondary)
                case .connecting:
                    HStack { ProgressView(); Text(tr("\(role.peerName) へ Bluetooth でつないでいます…", "Connecting to \(role.peerName) over Bluetooth…")) }
                    if role.searchAttempt > 0 {
                        // 初めの 45 秒は自動で探し直す（2026-12-02 点検の改善点 4）
                        Text(tr("まだ見つかりません。探し続けています（\(role.searchAttempt + 1) 回目）。", "Not found yet. Still searching (attempt \(role.searchAttempt + 1)). ")
                             + (PadBrand.notFoundHint?() ?? tr("Mac の電源が入っていて、\(PadBrand.appName) が動いているか確かめてください。", "Check that the Mac is on and \(PadBrand.appName) is running.")))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                case .failed(let m):
                    Text(m).foregroundStyle(.red)
                    // iPhone の Bluetooth の許可が無い時は、設定を開くボタン（2026-12-04 点検の改善点 2）
                    if role.bleIssue == .unauthorized { OpenSettingsButton() }
                case .connected, .reconnecting: EmptyView()
                }
            }
            Section {
                if role.hasPairing {
                    Button { role.connect() } label: { Label(tr("つなぐ", "Connect"), systemImage: "link") }
                        .accessibilityIdentifier("pad-connect")
                }
                Button { scanning = true } label: { Label(tr("\(PadBrand.peerWord)の QR を読む", "Scan \(PadBrand.peerWord) QR code"), systemImage: "qrcode.viewfinder") }
                    .accessibilityIdentifier("pad-scan")
                if role.hasPairing {
                    Button(role: .destructive) { confirmForget = true } label: { Label(PadBrand.isTeam ? tr("この Mac を忘れる", "Forget this Mac") : tr("組を忘れる", "Forget pairing"), systemImage: "trash") }
                }
            }
            // Mac のパスワード（Face ID で送る。Team の登録した Mac だけ。2026-12-15）
            MacPasswordSection(role: role)
        }
        .navigationTitle(PadBrand.isTeam ? (role.peerName.isEmpty ? PadBrand.appName : role.peerName) : tr("トラックパッド役", "Trackpad"))
    }
}

/// トラックパッドの面（全面）。下に文字の欄と修飾キーの帯
struct PadSurfaceScreen: View {
    @ObservedObject var role: PadRole
    @State private var sticky: Set<UInt32> = []
    /// 画面の明るさを保つかを見直す時計（2026-12-04 点検の改善点 5）
    private let awakeTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if case .reconnecting(let why) = role.phase {
                    // 切れた間も面は出したまま（指は届かない）。向こうへ自分でつなぎ直す
                    Circle().fill(.orange).frame(width: 8, height: 8)
                    Text(why).font(.footnote).foregroundStyle(.orange).lineLimit(3)
                } else {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Image(systemName: role.linkKind == "ble" ? "dot.radiowaves.left.and.right" : "wifi")
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityLabel(role.linkKind == "ble" ? tr("Bluetooth でつながっています", "Connected over Bluetooth") : tr("Wi-Fi でつながっています", "Connected over Wi-Fi"))
                    // Team は Mac の名前だけ（「画面が出ています」は Control の画面役の言葉。2026-12-04 点検の改善点 10）
                    Text(PadBrand.isTeam ? role.peerName : (role.remote.map { "\(role.peerName)・\($0.status == "open" ? tr("画面が出ています", "Screen is showing") : tr("画面：\($0.status)", "Screen: \($0.status)"))" } ?? role.peerName))
                        .font(.footnote).foregroundStyle(.secondary)
                    if role.peerCaps.contains(PeerCaps.timed) {
                        // Mac の受け手が時刻どおりに均して流している（効いているかを本人が見て分かるように）
                        Label(tr("なめらか", "Smooth"), systemImage: "waveform.path").font(.caption2).foregroundStyle(.teal)
                    }
                }
                Spacer()
                Menu {
                    combo("Mission Control", KeyMap.Combo.missionControl)
                    combo("Spotlight", KeyMap.Combo.spotlight)
                    combo(tr("アプリの切り替え", "App Switcher"), KeyMap.Combo.appSwitcher)
                    combo(tr("入力の切り替え（英・かな）", "Switch Input Source"), KeyMap.Combo.inputSource)
                    Button(role: .destructive) { role.disconnect() } label: { Label(tr("切る", "Disconnect"), systemImage: "xmark") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if role.floor != .alone || role.busyNote != nil { floorBar }
            MacReadinessBanner(role: role)
            // Mac がパスワードを求めている時：Face ID で入れる（2026-12-15）
            MacPasswordBar(role: role, onReleaseKeys: {
                guard !sticky.isEmpty else { return }
                role.send(sticky.sorted().reversed().map { .key(keysym: $0, down: false) })
                sticky = []
            })
            PadSurface(role: role)
                .background(Color(white: 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 8)
            PadKeyBar(role: role, sticky: $sticky)
        }
        // 面をさわっている間は、端から横に滑らせても前の画面へ戻らない（12/03 本人「これを team の方にも入れて」・PairScreen と同じ）
        .background(NoSwipeBack())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // 電池（2026-12-04 点検の改善点 5）：つながっていて数分さわらない時と、つなぎ直しが 1 分続いた時は、画面が消えるのを許す
        .onReceive(awakeTimer) { _ in
            let now = Date()
            let awake: Bool
            switch role.phase {
            case .connected: awake = now.timeIntervalSince(role.lastActivity) < 300
            case .reconnecting: awake = now.timeIntervalSince(role.reconnectingSince ?? now) < 60
            default: awake = false
            }
            if UIApplication.shared.isIdleTimerDisabled != awake { UIApplication.shared.isIdleTimerDisabled = awake }
        }
        // 押したままの ⌘⌥⌃⇧ の印：切れた時・番がほかの人へ移った時は消す（Mac は線が切れた・番が移った時に全部離している。改善点 6）
        .onChange(of: role.phase) { _, p in if p != .connected, !sticky.isEmpty { sticky = [] } }
        .onChange(of: role.floor) { _, f in if case .other = f, !sticky.isEmpty { sticky = [] } }
        // ほかのアプリへ移る時は、押したままのキーを Mac で離す（改善点 7）
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            guard !sticky.isEmpty else { return }
            role.send(sticky.sorted().reversed().map { .key(keysym: $0, down: false) })
            sticky = []
        }
    }

    private func combo(_ t: String, _ k: [UInt32]) -> some View {
        Button(t) { role.send([.combo(keysyms: k)]) }
    }

    /// 何人かで使う時の、自分の番の帯（自分の印の色・だれが動かしているか）
    private var floorBar: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(hex: role.myColor ?? "") ?? .blue).frame(width: 14, height: 14)
                .overlay(Circle().stroke(.white, lineWidth: 1.5))
            switch role.floor {
            case .you: Text(tr("あなたが操作中", "You're in control")).font(.footnote.weight(.semibold))
            case .other(let n): Text(tr("\(n) が操作中・あなたの指は画面の印を動かします（クリックか文字で代われます）", "\(n) is in control. Your finger moves your marker on screen (click or type to take over).")).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            case .alone: EmptyView()
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
        .overlay(alignment: .bottom) {
            if let b = role.busyNote {
                Text(b).font(.caption).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.orange.opacity(0.9), in: Capsule()).foregroundStyle(.white)
                    .offset(y: 26).transition(.opacity)
            }
        }
        .zIndex(1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pad-floor")
    }
}

extension Color {
    /// "#RRGGBB" から
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

struct PadKeyBar: View {
    @ObservedObject var role: PadRole
    @Binding var sticky: Set<UInt32>
    @StateObject private var keys = DirectKeyController()
    /// 「もっと」のキーの行（⌦・Home・End・PageUp/Down・F1〜F12。2026-12-04 点検・前回の 11）
    @AppStorage("keyBarMore") private var more = false
    static let moreKeys: [KeyCap] = [.forwardDelete, .home, .end, .pageUp, .pageDown] + KeyCap.functionKeys

    var body: some View {
        FoldableKeyBar(controller: keys) { fold in
        VStack(spacing: 6) {
            // 横に滑らせる帯はやめ、幅に収める（12/03 本人「横スライドメニューの使い勝手が悪い・勝手に左に戻る」）。
            // キーの幅は帯の幅から決め、必ず収める（12/03 本人「スライドできない。ちゃんと作り込んで」・PadUI/KeyCaps.swift）
            if more {
                KeyCapStrip(Self.moreKeys, sticky: sticky, oneRow: true,
                            onKey: { k in role.send([.key(keysym: k, down: true), .key(keysym: k, down: false)]); releaseSticky() },
                            onMod: { k in toggleMod(k) })
                .padding(.horizontal, 8)
                .accessibilityIdentifier("pad-more-keys")
            }
            KeyCapStrip([.esc, .tab, .cmd, .opt, .ctrl, .shift, .left, .up, .down, .right, .backspace, .enter], sticky: sticky, oneRow: true,
                        onKey: { k in role.send([.key(keysym: k, down: true), .key(keysym: k, down: false)]); releaseSticky() },
                        onMod: { k in toggleMod(k) })
            .padding(.horizontal, 8)
            HStack(spacing: 8) {
                // かな／英数は、iPhone に日本語のキーボードが入っている時だけ（英語の端末で出さない。2026-12-04 点検の改善点 12）
                if DirectKeyController.hasJapaneseKeyboard { InputModeToggle(controller: keys) }
                // Mac に鍵がかかっている間は、打った字を iPhone の欄でも隠す（パスワードを打つため。2026-12-02 点検の改善点 2）
                // 打った字は欄に溜めず、その場で送る（12/03 本人「即時反映に」「デリートキーも」）
                // Mac がパスワードを求めている時（ロック・認証の小窓）も、打った字を隠す（2026-12-15）
                DirectKeyField(secure: MacReadiness(role.macStatus).locked == true || role.macStatus["auth"] == "1", controller: keys,
                               onText: { role.send([.text($0)]); releaseSticky() },
                               onKey: { k in role.send([.key(keysym: k, down: true), .key(keysym: k, down: false)]); releaseSticky() },
                               onCompose: { role.send([.composing($0)]) },
                               // つないだキーボードの矢印・Esc・Tab・⌘ の組み合わせは、欄が開いていても Mac へ（改善点 8）
                               onKeyEvent: { k, down in role.send([.key(keysym: k, down: down)]) })
                Button { more.toggle() } label: { Image(systemName: more ? "chevron.down" : "ellipsis").frame(minWidth: 26) }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .accessibilityLabel(more ? tr("ほかのキーをしまう", "Hide more keys") : tr("ほかのキー（⌦・Home・End・F キー）", "More keys (Delete, Home, End, F keys)"))
                    .accessibilityIdentifier("keys-more")
                // キーボードが出ている間は「キーボードを閉じる」（帯は残す）。閉じている間は帯ごとしまう（12/15 本人）
                if keys.keyboardShown {
                    KeyboardCloseButton(controller: keys)
                } else {
                    // しまう時は、押したままの修飾キーも Mac で離してから印を消す（改善点 6）
                    FoldButton(icon: "chevron.down.circle", action: { releaseSticky(); fold() })
                }
            }
            .frame(height: 36)
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 6)
        // 帯を下へ滑らせる：キーボードが出ていれば閉じる。閉じていれば帯をしまう（12/15 本人「下にスライドすることでしまえるように」）
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { v in
            let dy = v.translation.height, dx = v.translation.width
            guard dy > 40, dy > abs(dx) * 1.5 else { return }
            if keys.keyboardShown { keys.dismiss() } else { releaseSticky(); fold() }
        })
        }
        .background(.ultraThinMaterial)
    }

    private func toggleMod(_ k: UInt32) {
        if sticky.contains(k) { sticky.remove(k); role.send([.key(keysym: k, down: false)]) } else { sticky.insert(k); role.send([.key(keysym: k, down: true)]) }
    }

    private func releaseSticky() {
        guard !sticky.isEmpty else { return }
        role.send(sticky.sorted().reversed().map { .key(keysym: $0, down: false) })
        sticky = []
    }
}

/// 指の面：TrackpadEngine に流して、出た知らせを画面役へ送る。つないだキーボードの押し・離しも送る
struct PadSurface: UIViewRepresentable {
    let role: PadRole
    func makeUIView(context: Context) -> PadSurfaceView {
        let v = PadSurfaceView()
        v.sink = { [weak role] ms in role?.send(ms) }
        v.observe(role)
        return v
    }
    func updateUIView(_ v: PadSurfaceView, context: Context) {
        v.applySettings(profile: role.profile)
        v.setCaps(role.peerCaps)
    }
}

final class PadSurfaceView: UIView {
    var sink: (([PeerMessage]) -> Void)?
    private var engine = TrackpadEngine()
    private let tracker = TouchTracker(tag: "pad")
    private let jolts = JoltSensor(tag: "pad")
    private var link: CADisplayLink?
    private var held: [Int: UInt32] = [:]
    private lazy var haptics = PadHaptics(view: self)
    private var profile = TrackpadProfile()
    private var lastTouching: TimeInterval = -10
    /// 最後に指が触れていた時刻（画面の合図と揺れの測りを止めてよいかを決める。2026-12-04 点検の改善点 5）
    private var lastActive: TimeInterval = 0
    /// 指を離してから、画面の合図を続ける長さ（1 回のクリックの待ち・慣性・3 本指の続きが済むまで）
    static let linkLinger: TimeInterval = 4

    /// 送る（触った記録にも残す）
    private func send(_ t: TimeInterval, _ out: [PeerMessage]) {
        TouchRecorder.shared.output(t, out)
        sink?(out)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = tr("トラックパッド", "Trackpad")
        accessibilityIdentifier = "pad-surface"
        applySettings(profile: profile)
        // クリック・押し込み・離す・3 本指の操作のたびに震える（本人「実際のマウスパッドのように振動」）。
        // SE2・17e は押す力を測れないので、押し込みは「強く押して指の当たる面が広がった」で決める（TrackpadEngine）
        let h = haptics
        engine.onFeedback = { f in h.play(f); TouchRecorder.shared.feedback(CACurrentMediaTime(), f) }
        Diag.opened("pad")
        TouchRecorder.shared.refreshEnabled()
        tracker.record = TouchRecorder.shared.enabled
        TouchRecorder.shared.event(CACurrentMediaTime(), "open", "pad")
        // 一気に押し込んだ時の本体の揺れ → 押し込み・力を抜く
        jolts.touching = { [weak self] in self?.tracker.isTouching ?? false }
        // ほかのアプリへ移る時は、押したままのボタン・キーを Mac で離す（2026-12-04 点検の改善点 7）
        NotificationCenter.default.addObserver(self, selector: #selector(resignActive), name: UIApplication.willResignActiveNotification, object: nil)
        // 文字の欄を閉じた時は、つないだキーボードを受ける役を指の面へ戻す（改善点 8）
        NotificationCenter.default.addObserver(self, selector: #selector(textEnded(_:)), name: UITextField.textDidEndEditingNotification, object: nil)
        jolts.onJolt = { [weak self] g, t in
            guard let self else { return }
            // 揺れは触っている間と、離して 0.5 秒まで全部残す（押し込みの強さを合わせるため）
            if self.tracker.isTouching { self.lastTouching = t }
            if t - self.lastTouching <= 0.5 { TouchRecorder.shared.jolt(t, g: g, z: self.jolts.lastZ) }
            let out = self.engine.jolt(g, time: t)
            if !out.isEmpty { diagButtons("pad", out); self.send(t, out) }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 画面役から届いた Mac の設定（タップでクリック・3 本指など）と、この iPhone の速さの倍率を入れる
    /// 相手が時刻つきの動きを受けられる（Mac の受け手）。慣性も相手が出す
    private var timed = false
    private var subs: Set<AnyCancellable> = []
    /// 相手ができること・Mac の設定が後から届いても、ここで直に受ける（SwiftUI の updateUIView は、面の引数が同じだと呼ばれない
    /// ことがあり、つないだ直後に届く「時刻つきを受けられる」を取りこぼした。11/27 06:4x の Air の記録で時刻つきが 1 つも無かった）
    func observe(_ role: PadRole) {
        subs = []
        role.$peerCaps.receive(on: RunLoop.main).sink { [weak self] c in self?.setCaps(c) }.store(in: &subs)
        role.$profile.receive(on: RunLoop.main).sink { [weak self] p in self?.applySettings(profile: p) }.store(in: &subs)
    }
    private var gestures = false
    func setCaps(_ caps: Set<String>) {
        let on = caps.contains(PeerCaps.timed), g = caps.contains(PeerCaps.gesture)
        guard on != timed || g != gestures else { return }
        timed = on; gestures = g
        engine.settings.timedOutput = on
        engine.settings.gestureOutput = g
        Diag.log("pad timed output \(on ? "on" : "off") gestures \(g ? "on" : "off")")
        TouchRecorder.shared.event(CACurrentMediaTime(), "settings", "\(engine.settings)")
    }

    func applySettings(profile p: TrackpadProfile) {
        profile = p
        engine.apply(profile: p)
        PadPref.applyLocal(to: &engine.settings, profile: p)
        engine.settings.timedOutput = timed
        engine.settings.gestureOutput = gestures
        haptics.silent = p.silentClicking
        TouchRecorder.shared.event(CACurrentMediaTime(), "settings", "\(engine.settings)")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)   // 慣性のスクロール・押し込みの見直しをなめらかに
            l.add(to: .main, forMode: .common)
            link = l
            // 開いた時だけ少し測る（指の決まりが「揺れを測れる端末」と知るため）。あとは触っている間だけ（改善点 5）
            jolts.start()
            lastActive = CACurrentMediaTime()
            DispatchQueue.main.async { _ = self.becomeFirstResponder() }
        } else if window == nil {
            link?.invalidate(); link = nil
            jolts.stop()
            send(CACurrentMediaTime(), engine.cancel())
            TouchRecorder.shared.event(CACurrentMediaTime(), "close", "pad")
        }
    }

    /// 触り始めた：画面の合図と揺れの測りを動かす（2026-12-04 点検の改善点 5：前は面を開いている間ずっと 60 回/秒と 100 回/秒で動いていた）
    private func wake() {
        lastActive = CACurrentMediaTime()
        if link?.isPaused == true { link?.isPaused = false }
        // 揺れは押し込みでクリックが入の時か、触った記録を取っている時だけ使う
        if engine.settings.pressClick || TouchRecorder.shared.enabled { jolts.start() }
        // つないだキーボードがある時は、指の面に触れたらキーを受ける役を面へ戻す（画面のキーボードは閉じない。改善点 8）
        if !isFirstResponder, GCKeyboard.coalesced != nil { _ = becomeFirstResponder() }
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        var out: [PeerMessage] = []
        if let t = tracker.refresh(in: self) { out += engine.update(touches: t, time: now) }
        out += engine.tick(time: now)
        if !out.isEmpty { diagButtons("pad", out); send(now, out) }
        // 触っている間と、慣性などで送る物がある間は動かし続ける
        if tracker.isTouching || !out.isEmpty { lastActive = now }
        else if now - lastActive > Self.linkLinger {
            // さわっていない間は止める（次に触った時に wake で動かす）
            link?.isPaused = true
            jolts.stop()
        }
    }

    @objc private func resignActive() {
        tracker.reset()
        send(CACurrentMediaTime(), engine.cancel())
        let keys = held.values
        held = [:]
        if !keys.isEmpty { send(CACurrentMediaTime(), keys.map { .key(keysym: $0, down: false) }) }
    }

    @objc private func textEnded(_ n: Notification) {
        guard window != nil else { return }
        let f = n.object as? UITextField
        DispatchQueue.main.async { [weak self] in
            // かな／英数の切り替えでは、閉じてすぐ開き直す＝その時は取り返さない
            guard let self, self.window != nil, f?.isFirstResponder != true, !self.isFirstResponder else { return }
            _ = self.becomeFirstResponder()
        }
    }

    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { wake(); feed(e) }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { feed(e) }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { feed(e) }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) {
        tracker.reset()
        TouchRecorder.shared.event(CACurrentMediaTime(), "cancelled", "touches")
        send(CACurrentMediaTime(), engine.cancel())
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        TouchRecorder.shared.event(CACurrentMediaTime(), "size", String(format: "%.1fx%.1f", bounds.width, bounds.height))
    }

    private func feed(_ e: UIEvent?) {
        // 指を取った時刻で、間の歩みも全部流す（速さの見積もりが揺れない・受けた側が時刻どおりに均せる）
        var out: [PeerMessage] = []
        var last = CACurrentMediaTime()
        for s in tracker.samples(e, in: self) { out += engine.update(touches: s.touches, time: s.time); last = s.time }
        if !out.isEmpty { diagButtons("pad", out); send(last, out) }
    }

    // つないだキーボード（文字の欄に入っていない時）
    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let s = Self.keysym(k) else { rest.insert(p); continue }
            held[k.keyCode.rawValue] = s
            send(CACurrentMediaTime(), [.key(keysym: s, down: true)])
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { up(presses, event) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { up(presses, event) }
    private func up(_ presses: Set<UIPress>, _ event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let s = held.removeValue(forKey: k.keyCode.rawValue) else { rest.insert(p); continue }
            send(CACurrentMediaTime(), [.key(keysym: s, down: false)])
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    static func keysym(_ k: UIKey) -> UInt32? {
        var m: KeyMap.Modifiers = []
        if k.modifierFlags.contains(.shift) { m.insert(.shift) }
        if k.modifierFlags.contains(.control) { m.insert(.control) }
        if k.modifierFlags.contains(.alternate) { m.insert(.option) }
        if k.modifierFlags.contains(.command) { m.insert(.command) }
        return KeyMap.keysym(usage: k.keyCode.rawValue, characters: k.characters,
                             charactersIgnoringModifiers: k.charactersIgnoringModifiers, modifiers: m)
    }
}

/// このアプリの設定を開く（Bluetooth・カメラの許可を直す。2026-12-04 点検の改善点 2・12）
struct OpenSettingsButton: View {
    var body: some View {
        Button {
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        } label: { Label(tr("設定を開く", "Open Settings"), systemImage: "gearshape") }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("open-settings")
    }
}

// MARK: - QR の読み取り（カメラ。写した絵は残さない）

public struct QRScanSheet: View {
    let onFound: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    /// nil＝許可の答えを待っている。カメラは許可が出てから始める（許可の前に始めると、黒いまま映らないことがある）
    @State private var allowed: Bool?

    public init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

    public var body: some View {
        NavigationStack {
            Group {
                switch allowed {
                case .some(true): QRScannerView(onFound: onFound).ignoresSafeArea()
                case .some(false):
                    // 設定を開くボタンも出す（2026-12-04 点検の改善点 12）
                    ContentUnavailableView {
                        Label(tr("カメラが使えません", "Camera unavailable"), systemImage: "camera")
                    } description: {
                        Text(tr("設定 → \(PadBrand.appName) → カメラ を入れてください。", "Turn on Camera in Settings → \(PadBrand.appName)."))
                    } actions: { OpenSettingsButton() }
                case .none: ProgressView(tr("カメラの許可を待っています", "Waiting for camera permission"))
                }
            }
            .navigationTitle(PadBrand.isTeam ? tr("Mac の QR を読む", "Scan the QR code") : tr("画面役の QR を写す", "Scan the QR code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("やめる", "Cancel")) { dismiss() } } }
        }
        .task {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: allowed = true
            case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
            default: allowed = false
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let onFound: (String) -> Void
    func makeUIViewController(context: Context) -> QRScannerController { QRScannerController(onFound: onFound) }
    func updateUIViewController(_ c: QRScannerController, context: Context) {}
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onFound: (String) -> Void
    private let captureSession = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var done = false

    init(onFound: @escaping (String) -> Void) { self.onFound = onFound; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let dev = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: dev),
              captureSession.canAddInput(input) else { return }
        captureSession.addInput(input)
        let out = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(out) else { return }
        captureSession.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let p = AVCaptureVideoPreviewLayer(session: captureSession)
        p.videoGravity = .resizeAspectFill
        view.layer.addSublayer(p)
        preview = p
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let s = captureSession
        DispatchQueue.global(qos: .userInitiated).async { if !s.isRunning { s.startRunning() } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let s = captureSession
        DispatchQueue.global(qos: .userInitiated).async { if s.isRunning { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objs: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done, let o = objs.first as? AVMetadataMachineReadableCodeObject, let s = o.stringValue else { return }
        done = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onFound(s)
    }
}
#endif
