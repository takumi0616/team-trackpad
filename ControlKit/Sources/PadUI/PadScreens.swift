#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation
import Combine
import ControlCore

// MARK: - トラックパッド役

public struct PadRoleView: View {
    @StateObject private var role: PadRole
    @State private var scanning = false
    @State private var scanError: String?
    @State private var registering: MacRegistration?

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
            if role.hasPairing, role.phase == .idle { role.connect() }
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
                case .idle: Text(role.hasPairing ? tr("前に組にした\(PadBrand.peerWord)へつなげます", "Connect to the \(PadBrand.peerWord) you paired with before") : tr("まだ\(PadBrand.peerWord)と組になっていません", "Not paired with a \(PadBrand.peerWord) yet")).foregroundStyle(.secondary)
                case .connecting:
                    HStack { ProgressView(); Text(tr("\(role.peerName) へ Bluetooth でつないでいます…", "Connecting to \(role.peerName) over Bluetooth…")) }
                    if role.searchAttempt > 0 {
                        // 初めの 45 秒は自動で探し直す（2026-12-02 点検の改善点 4）
                        Text(tr("まだ見つかりません。探し続けています（\(role.searchAttempt + 1) 回目）。Mac の電源が入っていて、\(PadBrand.appName) が動いているか確かめてください。",
                                "Not found yet. Still searching (attempt \(role.searchAttempt + 1)). Check that the Mac is on and \(PadBrand.appName) is running."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                case .failed(let m): Text(m).foregroundStyle(.red)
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
                    Button(role: .destructive) { role.forget() } label: { Label(tr("組を忘れる", "Forget pairing"), systemImage: "trash") }
                }
            }
        }
        .navigationTitle(tr("トラックパッド役", "Trackpad"))
    }
}

/// トラックパッドの面（全面）。下に文字の欄と修飾キーの帯
struct PadSurfaceScreen: View {
    @ObservedObject var role: PadRole
    @State private var sticky: Set<UInt32> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if case .reconnecting(let why) = role.phase {
                    // 切れた間も面は出したまま（指は届かない）。向こうへ自分でつなぎ直す
                    Circle().fill(.orange).frame(width: 8, height: 8)
                    Text(why).font(.footnote).foregroundStyle(.orange).lineLimit(2)
                } else {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Image(systemName: role.linkKind == "ble" ? "dot.radiowaves.left.and.right" : "wifi")
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityLabel(role.linkKind == "ble" ? tr("Bluetooth でつながっています", "Connected over Bluetooth") : tr("Wi-Fi でつながっています", "Connected over Wi-Fi"))
                    Text(role.remote.map { "\(role.peerName)・\($0.status == "open" ? tr("画面が出ています", "Screen is showing") : tr("画面：\($0.status)", "Screen: \($0.status)"))" } ?? role.peerName)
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
            PadSurface(role: role)
                .background(Color(white: 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 8)
            PadKeyBar(role: role, sticky: $sticky)
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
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

    var body: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    mod("⌘", KeyMap.XK.Super_L); mod("⌥", KeyMap.XK.Alt_L); mod("⌃", KeyMap.XK.Control_L); mod("⇧", KeyMap.XK.Shift_L)
                    key("esc", KeyMap.XK.Escape); key("tab", KeyMap.XK.Tab)
                    key("←", KeyMap.XK.Left); key("↑", KeyMap.XK.Up); key("↓", KeyMap.XK.Down); key("→", KeyMap.XK.Right)
                }
                .padding(.horizontal, 8)
            }
            // Mac に鍵がかかっている間は、打った字を iPhone の欄でも隠す（パスワードを打つため。2026-12-02 点検の改善点 2）
            ComposeField(secure: MacReadiness(role.macStatus).locked == true,
                         onCompose: { role.send([.composing($0)]) },
                         onCommit: { role.send([.text($0)]); releaseSticky() },
                         onKey: { k in role.send([.key(keysym: k, down: true), .key(keysym: k, down: false)]); releaseSticky() })
                .frame(height: 36)
                .padding(.horizontal, 8)
        }
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
    }

    private func key(_ l: String, _ k: UInt32) -> some View {
        Button { role.send([.key(keysym: k, down: true), .key(keysym: k, down: false)]); releaseSticky() } label: { Text(l).frame(minWidth: 30) }
            .buttonStyle(.bordered)
    }

    private func mod(_ l: String, _ k: UInt32) -> some View {
        let on = sticky.contains(k)
        return Button {
            if on { sticky.remove(k); role.send([.key(keysym: k, down: false)]) } else { sticky.insert(k); role.send([.key(keysym: k, down: true)]) }
        } label: { Text(l).frame(minWidth: 30) }
        .buttonStyle(.bordered).tint(on ? .accentColor : .primary)
    }

    private func releaseSticky() {
        guard !sticky.isEmpty else { return }
        role.send(sticky.sorted().reversed().map { .key(keysym: $0, down: false) })
        sticky = []
    }
}

/// 文字の欄（変換の途中は composing で画面役に見せ、確定したら text で送って欄を空にする）
struct ComposeField: UIViewRepresentable {
    var secure = false
    let onCompose: (String) -> Void
    let onCommit: (String) -> Void
    let onKey: (UInt32) -> Void

    func makeUIView(context: Context) -> ComposeTextField {
        let f = ComposeTextField()
        f.borderStyle = .roundedRect
        f.placeholder = tr("ここで打つと相手に届きます", "Type here to send it to the other device")
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.spellCheckingType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.returnKeyType = .default
        f.accessibilityIdentifier = "pad-text"
        f.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        f.delegate = context.coordinator
        f.onEmptyBackspace = { onKey(KeyMap.XK.BackSpace) }
        return f
    }

    func updateUIView(_ f: ComposeTextField, context: Context) {
        context.coordinator.parent = self
        f.onEmptyBackspace = { onKey(KeyMap.XK.BackSpace) }
        if f.isSecureTextEntry != secure {
            f.isSecureTextEntry = secure
            f.placeholder = secure ? tr("Mac のパスワードをここで打ちます（隠して送ります）", "Type the Mac's password here (hidden)") : tr("ここで打つと相手に届きます", "Type here to send it to the other device")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: ComposeField
        init(_ p: ComposeField) { parent = p }

        @objc func changed(_ f: UITextField) {
            let all = f.text ?? ""
            if let r = f.markedTextRange {
                parent.onCompose(f.text(in: r) ?? "")
                return
            }
            parent.onCompose("")
            guard !all.isEmpty else { return }
            parent.onCommit(all)
            f.text = ""
        }

        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            if f.markedTextRange == nil { parent.onKey(KeyMap.XK.Return) }
            return false
        }
    }
}

final class ComposeTextField: UITextField {
    var onEmptyBackspace: (() -> Void)?
    override func deleteBackward() {
        if (text ?? "").isEmpty && markedTextRange == nil { onEmptyBackspace?() }
        super.deleteBackward()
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
            jolts.start()
            DispatchQueue.main.async { _ = self.becomeFirstResponder() }
        } else if window == nil {
            link?.invalidate(); link = nil
            jolts.stop()
            send(CACurrentMediaTime(), engine.cancel())
            TouchRecorder.shared.event(CACurrentMediaTime(), "close", "pad")
        }
    }

    @objc private func tick() {
        var out: [PeerMessage] = []
        if let t = tracker.refresh(in: self) { out += engine.update(touches: t, time: CACurrentMediaTime()) }
        out += engine.tick(time: CACurrentMediaTime())
        if !out.isEmpty { diagButtons("pad", out); send(CACurrentMediaTime(), out) }
    }

    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { feed(e) }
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
                    ContentUnavailableView(tr("カメラが使えません", "Camera unavailable"), systemImage: "camera",
                                           description: Text(tr("設定 → \(PadBrand.appName) → カメラ を入れてください。", "Turn on Camera in Settings → \(PadBrand.appName).")))
                case .none: ProgressView(tr("カメラの許可を待っています", "Waiting for camera permission"))
                }
            }
            .navigationTitle(tr("画面役の QR を写す", "Scan the QR code"))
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
