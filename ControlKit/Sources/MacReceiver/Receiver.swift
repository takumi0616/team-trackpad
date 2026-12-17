#if os(macOS)
import AppKit
import ApplicationServices
import Carbon
import CoreImage
import QuartzCore
import ControlCore
import CoreBluetooth
import Network
import ServiceManagement
import SystemConfiguration
import UserNotifications

/// 印の色の名前（GroupCommand.colorNames の並びと同じ。日本語の端末は元の名前、ほかは英語）
private func colorWord(_ i: Int) -> String {
    let en = ["blue", "orange", "green", "red", "purple", "light blue", "yellow", "brown"]
    guard Lang.isJapanese == false, en.indices.contains(i) else { return GroupCommand.colorNames[i] }
    return en[i]
}

/// Mac の受け手。SE2（トラックパッド役）を Bluetooth で直接つなぎ、指とキーの知らせをこの Mac の入力にする。
/// 17e の画面役と同じ取り決め（合言葉の QR・暗号の枠・「使う」・ping・1 秒ごとの状態・Mac のトラックパッドの設定）で話すので、SE2 の側は変えずに使える。
/// 11/27 本人「SE2 を直接 MacBook に Bluetooth で繋いでトラックパッドの代わりに」
@MainActor
final class Receiver {
    var onChange: (() -> Void)?
    private(set) var status = tr("まだ待っていません", "Not listening yet")
    private(set) var bleStatus = ""
    /// アプリが足した働き（ReceiverPlugin）のメニューの行に出す状態
    private(set) var pluginStatus = ""
    private var plugin: ReceiverPlugin? { ReceiverConfig.plugin }
    private var pluginHost: ReceiverPluginHost {
        ReceiverPluginHost(name: name,
                           legacyKey: { [weak self] in self?.devices.legacyKey() },
                           trace: { [weak self] s in self?.trace.note(s) },
                           setStatus: { [weak self] s in self?.pluginStatus = s; self?.onChange?() })
    }
    var connected: Bool { !people.isEmpty }

    let injector = Injector()
    private var exposeStarted = false
    /// 登録した iPhone と鍵（Devices.swift）
    let devices = DeviceStore()
    /// BLE の線が来た時に読む鍵（別の糸から読むので、ここに写して持つ）
    private let keyBox = KeyBox()
    /// 線ごとの相手の名前（hello で届く）
    private var peerNames: [ObjectIdentifier: String] = [:]
    /// 本人の「登録する」待ちの線
    private var awaiting: Set<ObjectIdentifier> = []
    private var pairingTimer: Timer?
    /// 組の頼みが来た（名前・6 桁）。答えは approvePairing へ
    var onPairRequest: ((PeerConnection, String, String) -> Void)?
    /// 登録・取り消し・つながった時の知らせ
    var onNotice: ((String, String) -> Void)?
    private var lastSeenNotice: [String: Date] = [:]
    private var lastMacStatus = ""
    /// この Mac の名前（QR・直接の線の Bonjour の名前）。前の版で組んだ iPhone が残っている間は前と同じ名前（17e が前の名前で探すため）
    var name: String {
        if devices.device(DeviceStore.legacyID) != nil { return ReceiverConfig.current.legacyName }
        let n = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        return String(n.prefix(40))
    }
    private var ble: BLEListener?
    // ---- つながっている iPhone（Control は 1 台だけ。Team Trackpad は何台も＝1 人 1 つの色の印・2026-11-29）
    final class Participant {
        let key: String
        var conn: PeerConnection
        var name: String
        let color: Int
        /// 印の位置（順番を持っていない間）。持っている人は本物のポインタの位置
        var pos: CGPoint
        /// 参加の鍵で入ったか（2026-12-04 点検 9：同じ iPhone が線を替えた時に入り方も替わるので、見直せるよう var にした）
        var guest: Bool
        /// 最後に何か届いた時刻（2026-12-04 点検 1：返事の無い相手を外すため）
        var heard = Date()
        init(key: String, conn: PeerConnection, name: String, color: Int, pos: CGPoint, guest: Bool) {
            self.key = key; self.conn = conn; self.name = name; self.color = color; self.pos = pos; self.guest = guest
        }
    }
    private(set) var people: [String: Participant] = [:]
    /// 入った順（メニューに出す順）
    private(set) var joinOrder: [String] = []
    /// 線ごとの端末の印（"me:"。名前が同じ iPhone を見分ける）
    private var installIDs: [ObjectIdentifier: String] = [:]
    /// 本物のポインタを動かしている人（順番を持っている人）
    private(set) var holder: String?
    private var holderActive = Date.distantPast
    /// 外した参加者（「みんなで使う」を終えるまで入れない）
    private var blocked: Set<String> = []
    private var busyNoticeAt: [String: Date] = [:]
    private let overlay = PointerOverlay()
    private var current: PeerConnection? { holder.flatMap { people[$0]?.conn } }
    private var candidates: [PeerConnection] = []
    private var stateTimer: Timer?
    private var profile = TrackpadProfile()
    private var lastSentProfile: TrackpadProfile?
    private var profileReadAt = Date.distantPast
    /// 何も届かないと外すまでの秒（2026-12-04 点検 1）。iPhone は 0.2 秒ごとに ping を送り、自分は 6 秒届かないとつなぎ直すので、同じ 6 秒にした
    private static let silentLimit = 6.0
    private var lastTickAt = Date()
    /// アクセシビリティの許可の様子（2026-12-04 点検 12：外れた・入った時にすぐ印と見張りを替える）
    private var axTrusted = AXIsProcessTrusted()
    private var axCheckedAt = Date.distantPast
    /// Bluetooth の名乗りを止める・名乗り直す（2026-12-04 点検 1・14）
    private let gate = AdvertiseGate()
    /// 組の答えを待っている線が、時間切れ・切れたで無くなった（確かめの窓を閉じる。2026-12-04 点検 5）
    var onPairExpired: ((PeerConnection) -> Void)?

    // ---- 時刻つきの動きを均して流す（11/27 本人「本物のトラックパッドのようななめらかさ」）
    private let motion = MotionPlayback()
    private let scroll: MotionPlayback = {
        var c = MotionPlayback.Config()
        c.predict = 0.015
        return MotionPlayback(config: c)
    }()
    private var momentum = ScrollMomentum()
    private var momentumFresh = false
    private var scrollActive = false
    private var pendingEnd: (t: Double, vx: Double, vy: Double)?
    // ---- 2 本指の操作（拡大・回転）も、届いた時刻どおりに均して流す（先へは出さない＝止めた所で行き過ぎない）
    private let gesture: MotionPlayback = {
        var c = MotionPlayback.Config()
        c.predict = 0
        return MotionPlayback(config: c)
    }()
    private var magActive = false
    private var rotActive = false
    private var gestureEnd: [Int: (t: Double, phase: Int)] = [:]
    private var lastFrame = CACurrentMediaTime()
    private var frames: FrameDriver?
    let trace = TraceLog()

    /// iPhone が読む QR の中身（一回きりの鍵＝5 分・1 回で消える。画面にだけ出す・保存しない）
    func beginPairing() -> String {
        trace.note("pairing begin")
        let k = devices.beginPairing()
        syncKeys()
        pairingTimer?.invalidate()
        pairingTimer = Timer.scheduledTimer(withTimeInterval: 301, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endPairing() }
        }
        return PairingPayload(name: name, key: k, addresses: [], port: Int(PeerNet.defaultPort)).with(service: devices.service.uuidString, once: true).encoded()
    }

    func endPairing() {
        pairingTimer?.invalidate(); pairingTimer = nil
        devices.endPairing()
        syncKeys()
        onChange?()
    }

    private func syncKeys() { keyBox.set(devices.keys()) }

    /// 本人の答え（登録する／やめる）
    func approvePairing(_ pc: PeerConnection, accept: Bool) {
        let oid = ObjectIdentifier(pc)
        // 2026-12-04 点検 5：時間切れ・切れた後に押された「登録する」では登録しない（まだ答えを待っている線の時だけ）
        guard awaiting.remove(oid) != nil, candidates.contains(where: { $0 === pc }) else {
            trace.note("pairing answer ignored (line ended)")
            return
        }
        guard accept, pc.keyID == DeviceStore.pairingID else {
            pc.send(.command(PairingCommand.refused))
            trace.note("pairing refused")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pc.cancel() }
            return
        }
        let d = devices.register(name: peerNames[oid] ?? "iPhone")
        pairingTimer?.invalidate(); pairingTimer = nil
        syncKeys()
        if let k = d.keyData { pc.send(.command(PairingCommand.ok(id: d.id, key: k))) }
        if let c = plugin?.commandForRegistered(host: pluginHost) { pc.send(.command(c)) }
        pc.send(.command(PairingCommand.done))
        trace.note("pairing registered id=\(d.id)")
        onNotice?(tr("iPhone を登録しました", "iPhone registered"), tr("「\(d.name)」でこの Mac を操作できます。取り消しはメニューの「登録した iPhone」から。", "You can now control this Mac with \(d.name). To remove it, use \"Registered iPhones\" in the menu."))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { pc.cancel() }
        onChange?()
    }

    /// 1 台の登録を取り消す（つながっていれば切る）
    func revoke(_ id: String) {
        let wasLegacy = id == DeviceStore.legacyID
        devices.remove(id)
        syncKeys()
        for p in Array(people.values) where p.conn.keyID == id { leave(p.key, why: tr("登録を取り消した iPhone を切りました", "Disconnected an iPhone whose registration was removed")); p.conn.cancel() }
        for c in candidates where c.keyID == id { c.cancel() }
        if wasLegacy { plugin?.restart(host: pluginHost) }
        trace.note("revoked id=\(id)")
        onChange?()
    }

    func revokeAll() {
        devices.removeAll()
        syncKeys()
        for p in Array(people.values) { leave(p.key, why: tr("登録をすべて消しました", "All registrations were removed")); p.conn.cancel() }
        candidates.forEach { $0.cancel() }; candidates = []
        plugin?.restart(host: pluginHost)
        trace.note("revoked all")
        onChange?()
    }

    /// iPhone の「備えの点検」に出す、この Mac の状態
    func macStatus() -> String {
        let ax = AXIsProcessTrusted() ? 1 : 0
        // 1＝入・2＝システム設定での許可待ち・0＝切（2026-12-02 点検の改善点 1・3）
        let st = SMAppService.mainApp.status
        let login = st == .enabled ? 1 : (st == .requiresApproval ? 2 : 0)
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        // 画面に鍵がかかっているか（iPhone に「パスワードは文字の欄から」と出すため。改善点 2）
        let lock = Self.screenLocked ? 1 : 0
        // アプリケーションのフォルダの外（ダウンロードなど）で動いているか（改善点 6）
        let place = AppPlace.isInApplications ? 1 : 0
        // パスワードの欄が開いているか（認証の小窓。iPhone に「Face ID で入れる」を出すため。2026-12-15）
        let auth = Self.authPrompt ? 1 : 0
        return PairingCommand.statusPrefix + "ax=\(ax);login=\(login);lock=\(lock);apps=\(place);auth=\(auth);ver=\(ver)"
    }

    /// 認証の小窓（管理者のパスワード・Touch ID の代わりのパスワード）が前に出ていて、入力を隠す印が入っているか。
    /// 12/15 の試し：管理者の小窓は前面が SecurityAgent・入力を隠す印が入で、受け手の打った字が届いた
    static let authApps: Set<String> = ["com.apple.SecurityAgent", "com.apple.coreautha", "com.apple.LocalAuthenticationRemoteService"]
    static var authPrompt: Bool {
        guard IsSecureEventInputEnabled(), let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return authApps.contains(id) || id.hasPrefix("com.apple.LocalAuthentication")
    }

    /// iPhone から来た Mac のパスワードを、開いているパスワードの欄に打って返す（中身は記録しない）
    private func secureType(_ pw: String, from me: Participant) {
        func reply(_ r: String) { trace.note("secure type \(r)"); me.conn.send(.command(PairingCommand.secureTypeResultPrefix + r)) }
        if me.guest { reply("guest"); return }
        guard !pw.isEmpty, pw.allSatisfy({ KeyMap.typingKeysym($0) != nil }) else { reply("ascii"); return }
        let go = { [weak self] in
            guard let self else { return }
            // 打つ直前にもう一度：パスワードの欄（入力を隠す印）が無ければ打たない＝ふつうの欄に字が見える形で入らない
            guard IsSecureEventInputEnabled(), Self.authPrompt || Self.screenLocked else { reply("nofield"); return }
            self.injector.type(pw)
            self.injector.key(KeyMap.XK.Return, down: true); self.injector.key(KeyMap.XK.Return, down: false)
            reply("ok")
        }
        if Self.screenLocked {
            // ロック画面では、空白で欄を出して消してから打つ（1 字目が欄を出すのに使われて落ちないように。12/02 のロック画面の試しと同じ）
            injector.key(0x20, down: true); injector.key(0x20, down: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.injector.key(KeyMap.XK.BackSpace, down: true); self?.injector.key(KeyMap.XK.BackSpace, down: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { go() }
            }
        } else { go() }
    }

    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// iPhone から「ログインした時に開く」を入にする頼み（登録した iPhone だけ。改善点 3）
    var onSetLogin: (() -> Void)?

    /// スリープから戻った時（改善点 2）：だれもつながっていなければ、Bluetooth の待ち受けを立て直す
    /// （眠る前の広告が戻らない時の保険。つながっている人がいる時は触らない）
    func didWake() {
        trace.note("wake people=\(people.count) ble=\(bleStatus)")
        for p in people.values { p.heard = Date() }
        guard people.isEmpty, candidates.isEmpty else {
            // 2026-12-04 点検 1：人がいても名乗り直す（眠る前の名乗りが戻らないと、ほかの人が見つけられない）。
            // 名乗りを少し止めて戻すだけなので、つながっている線は切れない
            gate.pause(0.8)
            return
        }
        startBLE()
    }

    /// ユーザーの切り替えで、この画面が裏へ回った・戻った（2026-12-04 点検 14：裏の間は名乗らない）
    func sessionActive(_ on: Bool) {
        trace.note("session \(on ? "active" : "inactive")")
        gate.setInactive(!on)
        if on { didWake() }
    }

    func start() {
        stop()
        syncKeys()
        startBLE()
        plugin?.restart(host: pluginHost)
        status = devices.devices.isEmpty ? tr("iPhone がまだ登録されていません（「iPhone を登録する」から）", "No iPhone registered yet (use \"Register iPhone\")") : tr("iPhone を待っています", "Waiting for an iPhone")
        readProfile()
        lastTickAt = Date()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // 画面の合図（FrameDriver）は、だれかがつながった時に回し始める（2026-12-04 点検 4：updateRunning）
        if !exposeStarted {
            exposeStarted = true
            injector.expose.log = { [weak self] s in self?.trace.note(s) }
            injector.expose.start()
        }
        onChange?()
    }

    private func startBLE() {
        ble?.stop(); ble = nil
        let b = BLEListener(service: devices.service, keys: { [keyBox] in keyBox.get() }, name: name)
        checkOtherReceiver()
        // 止める間（ユーザーの切り替えで裏の間・名乗り直しの間）は、ありえない番（2）を返す＝名乗らない（2026-12-04 点検 1・14）
        b.advertiseSlot = { [slotBox, gate] in gate.blocked ? 2 : slotBox.get() }
        b.onState = { [weak self] s in Task { @MainActor in
            if self?.bleStatus != s { self?.trace.note("ble status \(s)") }
            self?.bleStatus = s; self?.onChange?()
        } }
        // Bluetooth の段取り（電源・広告・つながり）を記録へ（11/29 Team Trackpad の初めての試しで、記録に何も残らず止まった所が分からなかった）
        if PeerBLE.log == nil { PeerBLE.log = { [weak self] s in Task { @MainActor in self?.trace.note(s) } } }
        b.onConnection = { [weak self] pc in Task { @MainActor in self?.adopt(pc) } }
        ble = b
        b.start()
    }

    func stop() {
        stateTimer?.invalidate(); stateTimer = nil
        frames?.stop(); frames = nil
        endScrollNow()
        people.values.forEach { $0.conn.cancel() }
        people = [:]; joinOrder = []; holder = nil
        overlay.update([])
        candidates.forEach { $0.cancel() }; candidates = []
        ble?.stop(); ble = nil
        plugin?.stop()
        injector.releaseAll()
    }

    private func adopt(_ pc: PeerConnection) {
        candidates.append(pc)
        trace.note("new link kind=\(pc.kind)")
        pc.onMessage = { [weak self, weak pc] m in
            Task { @MainActor in
                guard let self, let pc else { return }
                self.receive(m, from: pc)
            }
        }
        pc.onState = { [weak self, weak pc] st in
            Task { @MainActor in
                guard let self, let pc else { return }
                let why: String
                switch st {
                case .failed(let m): why = tr("登録されていない iPhone か、切れました（\(m)）", "Not a registered iPhone, or disconnected (\(m))")
                case .closed: why = tr("iPhone が離れました（iPhone がつなぎ直します）", "The iPhone went away (it will reconnect)")
                default: return
                }
                self.candidates.removeAll { $0 === pc }
                self.installIDs[ObjectIdentifier(pc)] = nil
                // 組の答えを待っている間に切れた：確かめの窓を閉じる（2026-12-04 点検 5）
                if self.awaiting.remove(ObjectIdentifier(pc)) != nil { self.trace.note("pairing line ended"); self.onPairExpired?(pc) }
                if let p = self.people.values.first(where: { $0.conn === pc }) { self.leave(p.key, why: why) }
            }
        }
        pc.start()
        Task { @MainActor [weak self, weak pc] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            // 組の答えを待っている線は、答えが出るまで（最長 2 分）残す
            var waited = 0
            while let s = self, let p = pc, s.awaiting.contains(ObjectIdentifier(p)), waited < 105 {
                try? await Task.sleep(nanoseconds: 1_000_000_000); waited += 1
            }
            guard let self, let pc, pc !== self.current, self.candidates.contains(where: { $0 === pc }) else { return }
            let wasAwaiting = self.awaiting.remove(ObjectIdentifier(pc)) != nil
            self.candidates.removeAll { $0 === pc }
            pc.cancel()
            // 時間切れ：まだ出ている確かめの窓を閉じる（後から「登録する」を押しても登録しない。2026-12-04 点検 5）
            if wasAwaiting { self.trace.note("pairing timed out"); self.onPairExpired?(pc) }
        }
    }

    /// 1 人が離れた
    private func leave(_ key: String, why: String) {
        guard people.removeValue(forKey: key) != nil else { return }
        joinOrder.removeAll { $0 == key }
        trace.note("lost \(why)")
        if holder == key {
            holder = nil
            endScrollNow()
            injector.releaseAll()
        }
        if people.isEmpty { status = why; overlay.update([]) } else { updateStatus() }
        broadcastFloor()
        updateRunning()
        onChange?()
    }

    /// 画面の合図と見張りの時計は、つながっている人がいる間だけ回す（2026-12-04 点検 4：だれもいない間に 120 回/秒で起きていた）
    private func updateRunning() {
        if connected {
            guard frames == nil else { return }
            lastFrame = CACurrentMediaTime()
            let f = FrameDriver { [weak self] in self?.frame() }
            f.onAttach = { [weak self] id, n in self?.trace.note("frames attach display=\(id) screens=\(n)") }
            frames = f
        } else if let f = frames {
            f.stop(); frames = nil
        }
    }

    /// 何も届かなくなった相手を外す（2026-12-04 点検 1：Bluetooth の線が黙って死ぬと、押したままのボタン・キーが残り、番も空かなかった）
    private func dropSilent(_ now: Date) {
        for p in Array(people.values) where now.timeIntervalSince(p.heard) > Self.silentLimit {
            trace.note("silent \(Int(now.timeIntervalSince(p.heard)))s kind=\(p.conn.kind)")
            let c = p.conn
            leave(p.key, why: tr("iPhone から返事が無いので切りました（iPhone がつなぎ直します）", "No response from the iPhone, so it was disconnected (it will reconnect)"))
            c.cancel()
        }
    }

    private func participantKey(_ pc: PeerConnection) -> String {
        if let i = installIDs[ObjectIdentifier(pc)] { return "i:" + i }
        return "k:" + (pc.keyID ?? "?")
    }

    private func updateStatus() {
        guard let first = joinOrder.first.flatMap({ people[$0] }) else { return }
        if people.count == 1 {
            status = first.conn.kind == "ble" ? tr("「\(first.name)」と Bluetooth でつながっています", "Connected to \(first.name) over Bluetooth") : tr("「\(first.name)」とつながっています（\(first.conn.kind)）", "Connected to \(first.name) (\(first.conn.kind))")
        } else {
            let h = holder.flatMap { people[$0]?.name } ?? tr("だれも", "no one")
            status = tr("\(people.count) 人がつながっています（いま操作しているのは \(h)）", "\(people.count) people connected (\(h) is in control)")
        }
    }

    // MARK: 順番（何人かで使う時。Mac のポインタは 1 つなので、クリック・ドラッグ・文字を打つ人に本物のポインタを渡す）

    /// 操作している人が手を止めて 1 秒たち、押している最中でもなければ、次の人が取れる
    private func canHandOver(_ now: Date) -> Bool {
        guard holder != nil else { return true }
        return now.timeIntervalSince(holderActive) >= GroupCommand.handoverIdle && !injector.anyPressed && !magActive && !rotActive
    }

    private func takeFloor(_ p: Participant) {
        if let h = holder, let old = people[h] { old.pos = injector.location }
        endScrollNow()
        injector.releaseAll()
        holder = p.key
        holderActive = Date()
        injector.jump(to: p.pos)
        trace.note("floor \(p.color)")
        updateStatus()
        broadcastFloor()
        onChange?()
    }

    private func tellBusy(_ p: Participant) {
        guard Date().timeIntervalSince(busyNoticeAt[p.key] ?? .distantPast) > 1.5, let h = holder.flatMap({ people[$0] }) else { return }
        busyNoticeAt[p.key] = Date()
        p.conn.send(.command(GroupCommand.busyPrefix + h.name))
    }

    private func broadcastFloor() {
        guard ReceiverConfig.current.groupMode else { return }
        let hn = holder.flatMap { people[$0]?.name } ?? "-"
        for p in people.values {
            let c = people.count < 2 ? GroupCommand.floorPrefix : (p.key == holder ? GroupCommand.floorYou : GroupCommand.floorPrefix + hn)
            p.conn.send(.command(c))
        }
    }

    /// 新しく入った人の印の置き場（画面の真ん中から少しずつずらす）
    private func spawnPoint(_ i: Int) -> CGPoint {
        let b = CGDisplayBounds(CGMainDisplayID())
        let a = Double(i) * 2.4
        return injector.clampPoint(CGPoint(x: b.midX + cos(a) * 120, y: b.midY + sin(a) * 90))
    }

    private func overlayMarks() -> [PointerOverlay.Mark] {
        guard people.count >= 2 else { return [] }
        let here = injector.location
        return joinOrder.compactMap { k in
            people[k].map { PointerOverlay.Mark(name: $0.name, color: GroupCommand.colors[$0.color], pos: k == holder ? here : $0.pos, holder: k == holder) }
        }
    }

    // MARK: みんなで使う（参加の QR）

    /// 参加の QR の中身（その場だけの鍵。「終わる」まで何人でも入れる）
    func beginGroup() -> String {
        let k = devices.beginGroup()
        syncKeys()
        trace.note("group begin")
        onChange?()
        return PairingPayload(name: name, key: k, addresses: [], port: Int(PeerNet.defaultPort)).with(service: devices.service.uuidString, group: true).encoded()
    }

    /// みんなで使うのを終わる：参加の鍵を消し、参加者を全員外す（登録した iPhone はそのまま）
    func endGroup() {
        devices.endGroup()
        syncKeys()
        // 参加の鍵の線は必ず切る（入り方の覚えが古くても、線の鍵で見る。2026-12-04 点検 9）
        // 切る前に「終わりました」を送る（送らずに切ると、参加の iPhone は鍵の無い Mac をいつまでも探し続けた・2026-12-04 点検）
        for p in Array(people.values) where p.guest || p.conn.keyID == DeviceStore.groupID {
            p.conn.send(.command(GroupCommand.refusedPrefix + tr("みんなで使うのが終わりました。続けるには、新しい参加の QR を読んでください", "Use Together has ended. To continue, scan a new join QR code")))
            leave(p.key, why: tr("みんなで使うのを終わりました", "Use together ended"))
            let c = p.conn
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { c.cancel() }   // 知らせが届く間を置いて切る
        }
        for c in candidates where c.keyID == DeviceStore.groupID { c.cancel() }
        blocked = []
        trace.note("group end")
        onChange?()
    }

    /// 1 人を外す（参加者は「終わる」まで入れない）
    func kick(_ key: String) {
        guard let p = people[key] else { return }
        if p.guest { blocked.insert(key) }
        p.conn.send(.command(GroupCommand.refusedPrefix + tr("この Mac から外されました", "You were removed from this Mac")))
        leave(key, why: tr("外しました", "Removed"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { p.conn.cancel() }
    }

    var groupActive: Bool { devices.groupActive }

    private func receive(_ m: PeerMessage, from pc: PeerConnection) {
        // 届いた時刻（ping も含む。2026-12-04 点検 1）
        if let p = people.values.first(where: { $0.conn === pc }) { p.heard = Date() }
        if case .hello(let n, _, _) = m {
            peerNames[ObjectIdentifier(pc)] = n
            if pc.keyID == DeviceStore.pairingID, !awaiting.contains(ObjectIdentifier(pc)) {
                awaiting.insert(ObjectIdentifier(pc))
                // 一回きり：頼みが 1 つ来たら、その場で鍵を使えなくする（同じ QR で 2 台目は来られない。断ったら QR を出し直す）
                devices.endPairing()
                pairingTimer?.invalidate(); pairingTimer = nil
                syncKeys()
                trace.note("pairing request")
                onPairRequest?(pc, n, pc.confirmCode ?? "")
            }
            return
        }
        // 組を作る途中の線（一回きりの鍵）からは、入力を一切受けない
        if pc.keyID == DeviceStore.pairingID {
            if case .ping(let id) = m { pc.send(.pong(id: id)) }
            return
        }
        if case .command(let c) = m, c.hasPrefix(GroupCommand.mePrefix) {
            let v = String(c.dropFirst(GroupCommand.mePrefix.count).prefix(64))
            if !v.isEmpty { installIDs[ObjectIdentifier(pc)] = v }
            return
        }
        if case .command(let c) = m, c == "use" {
            let guest = pc.keyID == DeviceStore.groupID
            if guest, !devices.groupActive { pc.cancel(); return }
            let key = participantKey(pc)
            // 外したのは参加の鍵での入り方だけ（その人が登録した iPhone なら、登録の鍵では入れる）
            if guest, blocked.contains(key) {
                pc.send(.command(GroupCommand.refusedPrefix + tr("この Mac から外されました", "You were removed from this Mac")))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pc.cancel() }
                return
            }
            candidates.removeAll { $0 === pc }
            let who = String((devices.device(pc.keyID)?.name ?? peerNames[ObjectIdentifier(pc)] ?? "iPhone").prefix(24))
            if let p = people[key] {
                // 同じ iPhone の新しい線（Bluetooth へ乗り換え・つなぎ直し）：線だけ替える
                if p.conn !== pc {
                    let old = p.conn
                    p.conn = pc
                    if holder == key { injector.releaseAll() }
                    old.cancel()
                }
                // 入り方（登録の鍵か参加の鍵か）が替わったら合わせる（2026-12-04 点検 9）
                if p.guest != guest { trace.note("rejoin guest=\(guest)"); p.guest = guest }
                p.heard = Date()
                p.name = who
            } else {
                if !ReceiverConfig.current.groupMode {
                    // Control：1 台だけ（前と同じ。新しく来た方を使う）
                    for o in Array(people.values) { people[o.key] = nil; o.conn.cancel() }
                    joinOrder = []
                    if holder != nil { holder = nil; endScrollNow(); injector.releaseAll() }
                }
                guard people.count < GroupCommand.maxParticipants else {
                    pc.send(.command(GroupCommand.refusedPrefix + tr("いっぱいです（\(GroupCommand.maxParticipants) 人まで）", "This Mac is full (up to \(GroupCommand.maxParticipants) people)")))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pc.cancel() }
                    return
                }
                let used = Set(people.values.map(\.color))
                let color = (0..<GroupCommand.colors.count).first { !used.contains($0) } ?? 0
                let start = holder == nil ? injector.location : spawnPoint(color)
                people[key] = Participant(key: key, conn: pc, name: who, color: color, pos: start, guest: guest)
                joinOrder.append(key)
                if holder == nil { holder = key; holderActive = .distantPast }
                if guest {
                    onNotice?(tr("「\(who)」が入りました", "\(who) joined"), tr("印の色は\(GroupCommand.colorNames[color])です。外す時はメニューの「参加している人」から。", "Their marker is \(colorWord(color)). To remove them, use \"People\" in the menu."))
                }
            }
            updateStatus()
            if let id = pc.keyID, !guest {
                devices.touch(id)
                // 知らない間に操作されないよう、しばらく（10 分）ぶりにつながった時は知らせる
                if Date().timeIntervalSince(lastSeenNotice[id] ?? .distantPast) > 600 {
                    onNotice?(tr("iPhone がつながりました", "iPhone connected"), tr("「\(who)」がこの Mac を操作できる状態です。覚えが無ければメニューの「登録した iPhone」から取り消してください。", "\(who) can now control this Mac. If you don't recognize it, remove it from \"Registered iPhones\" in the menu."))
                }
                lastSeenNotice[id] = Date()
            }
            if !guest, let c = plugin?.commandForRegistered(host: pluginHost) { pc.send(.command(c)) }
            lastMacStatus = macStatus()
            pc.send(.command(lastMacStatus))
            pc.send(.command(PeerCaps.command([PeerCaps.timed, PeerCaps.gesture])))
            if ReceiverConfig.current.groupMode, let p = people[key] { pc.send(.command(GroupCommand.colorPrefix + GroupCommand.colors[p.color])) }
            trace.note("use kind=\(pc.kind)" + (ReceiverConfig.current.groupMode ? " people=\(people.count)" : ""))
            updateRunning()
            // だれもいない間は設定を読まないので、古ければ読み直す（読めたら変わった分を送る。2026-12-04 点検 4）
            if Date().timeIntervalSince(profileReadAt) > 10 { readProfile() }
            sendProfile(force: true)
            broadcastFloor()
            onChange?()
            return
        }
        if case .ping(let id) = m { pc.send(.pong(id: id)); return }
        guard let me = people.values.first(where: { $0.conn === pc }) else { return }
        if case .command(let c) = m, let pw = PairingCommand.parseSecureType(c) {
            secureType(pw, from: me)
            return
        }
        if case .command(let c) = m, c == PairingCommand.setLogin {
            // 「ログインした時に開く」を iPhone から入にする（登録した iPhone だけ。参加の人からは受けない）
            if !me.guest { trace.note("set login from iphone"); onSetLogin?() }
            return
        }
        if me.key != holder {
            // 順番を持っていない人：動きは印だけ。クリック・スクロール・キーは、操作している人が手を止めていれば順番を取る
            let claims = holder == nil || GroupCommand.claimsFloor(m)
            if claims, canHandOver(Date()) {
                takeFloor(me)
            } else {
                switch m {
                case .moveT(let dx, let dy, _), .move(let dx, let dy):
                    me.pos = injector.clampPoint(CGPoint(x: me.pos.x + dx, y: me.pos.y + dy))
                default:
                    if claims { tellBusy(me) }
                }
                return
            }
        }
        holderActive = Date()
        let now = CACurrentMediaTime()
        switch m {
        case .moveT(let dx, let dy, let t):
            motion.push(dx: dx, dy: dy, t: t, arrival: now)
            trace.move(t: t, arrival: now, dx: dx, dy: dy)
        case .scrollT(let dx, let dy, let t, let phase):
            trace.scroll(t: t, arrival: now, dx: dx, dy: dy, phase: phase)
            switch phase {
            case ScrollPhase.began, ScrollPhase.changed:
                if momentum.active { stopMomentum() }
                scroll.push(dx: dx, dy: dy, t: t, arrival: now)
            case ScrollPhase.ended: pendingEnd = (t, dx, dy)
            case ScrollPhase.cancelled: pendingEnd = (t, 0, 0)
            case ScrollPhase.touched: if momentum.active { stopMomentum() }
            default: break
            }
        case .gestureT(let kind, let value, let t, let phase):
            trace.gesture(kind: kind, t: t, arrival: now, value: value, phase: phase)
            if kind == GestureKind.smartZoom { injector.gesture(kind: kind, value: 0, phase: 0); return }
            switch phase {
            case ScrollPhase.began:
                if momentum.active { stopMomentum() }
                closeGesture(kind)   // 前のが閉じていなければ閉じる
                gestureEnd[kind] = nil
                injector.gesture(kind: kind, value: 0, phase: ScrollPhase.began)
                if kind == GestureKind.magnify { magActive = true } else { rotActive = true }
            case ScrollPhase.changed:
                gesture.push(dx: kind == GestureKind.magnify ? value : 0, dy: kind == GestureKind.rotate ? value : 0, t: t, arrival: now)
            case ScrollPhase.ended, ScrollPhase.cancelled:
                gestureEnd[kind] = (t, phase)
            default: break
            }
        case .button:
            // 押す・放す前に、まだ流していない動きを全部出す（押す・放す位置を指の位置に揃える）
            let f = motion.flush()
            if f.dx != 0 || f.dy != 0 { injector.move(dx: f.dx, dy: f.dy) }
            trace.button(arrival: now, flushed: hypot(f.dx, f.dy), m: m)
            injector.apply(m)
        default:
            injector.apply(m)
        }
    }

    /// 画面の書き換えごと：届いた動きを時刻どおりに流し、慣性を進める
    private func frame() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrame, 0), 0.05)
        lastFrame = now
        let m = motion.pull(now: now)
        if m.dx != 0 || m.dy != 0 { injector.move(dx: m.dx, dy: m.dy) }
        let s = scroll.pull(now: now)
        if s.dx != 0 || s.dy != 0 {
            injector.scrollEvent(dx: s.dx, dy: s.dy, phase: scrollActive ? ScrollPhase.changed : ScrollPhase.began, momentum: 0)
            scrollActive = true
        }
        if let e = pendingEnd, scroll.isDrained, (scroll.playTime.map { $0 >= e.t } ?? true) {
            pendingEnd = nil
            if scrollActive {
                injector.scrollEvent(dx: 0, dy: 0, phase: ScrollPhase.ended, momentum: 0)
                scrollActive = false
                if profile.momentumScroll, e.vx != 0 || e.vy != 0 {
                    momentum.start(vx: e.vx, vy: e.vy)
                    momentumFresh = momentum.active
                }
            }
        }
        let g = gesture.pull(now: now)
        if g.dx != 0, magActive { injector.gesture(kind: GestureKind.magnify, value: g.dx, phase: ScrollPhase.changed) }
        if g.dy != 0, rotActive { injector.gesture(kind: GestureKind.rotate, value: g.dy, phase: ScrollPhase.changed) }
        for (kind, e) in gestureEnd where gesture.isDrained || (gesture.playTime.map { $0 >= e.t } ?? true) {
            gestureEnd[kind] = nil
            closeGesture(kind, phase: e.phase)
        }
        if momentum.active {
            let d = momentum.step(dt: dt)
            injector.scrollEvent(dx: d.dx, dy: d.dy, phase: 0, momentum: momentumFresh ? 1 : 2)
            momentumFresh = false
            if !momentum.active { injector.scrollEvent(dx: 0, dy: 0, phase: 0, momentum: 3) }
        }
        trace.frame(now: now, moved: m.dx != 0 || m.dy != 0, motion: motion, scroll: scroll)
        if ReceiverConfig.current.groupMode { overlay.update(overlayMarks()) }
    }

    private func closeGesture(_ kind: Int, phase: Int = ScrollPhase.ended) {
        if kind == GestureKind.magnify, magActive { injector.gesture(kind: kind, value: 0, phase: phase); magActive = false }
        if kind == GestureKind.rotate, rotActive { injector.gesture(kind: kind, value: 0, phase: phase); rotActive = false }
    }

    private func stopMomentum() {
        guard momentum.active else { return }
        momentum.stop()
        injector.scrollEvent(dx: 0, dy: 0, phase: 0, momentum: 3)
    }

    /// 線が切れた・止める時：開いているスクロールと慣性を閉じる
    private func endScrollNow() {
        stopMomentum()
        if scrollActive { injector.scrollEvent(dx: 0, dy: 0, phase: ScrollPhase.ended, momentum: 0); scrollActive = false }
        pendingEnd = nil
        closeGesture(GestureKind.magnify, phase: ScrollPhase.cancelled); closeGesture(GestureKind.rotate, phase: ScrollPhase.cancelled)
        gestureEnd = [:]
        motion.reset(); scroll.reset(); gesture.reset()
    }

    /// もう一方の受け手（Control／Team Trackpad）が動いているか（動いている間は Bluetooth の名乗りを交代にする）
    private let slotBox = SlotBox()
    private var otherCheckedAt = Date.distantPast
    private func checkOtherReceiver() {
        otherCheckedAt = Date()
        let other = !NSRunningApplication.runningApplications(withBundleIdentifier: ReceiverConfig.current.otherBundleID).isEmpty
        let v: Int? = other ? ReceiverConfig.current.advertiseSlot : nil
        if slotBox.get() != v { trace.note(other ? "ble share advertising slot=\(ReceiverConfig.current.advertiseSlot)" : "ble advertise alone") }
        slotBox.set(v)
    }

    private func tick() {
        let now = Date()
        // 主の糸が止まっていた・眠っていた後は、溜まった知らせを先に読ませる（その間を「返事が無い」と見ない。2026-12-04 点検 1）
        if now.timeIntervalSince(lastTickAt) > 3 { for p in people.values { p.heard = now } }
        lastTickAt = now
        if now.timeIntervalSince(otherCheckedAt) >= 3 { checkOtherReceiver() }
        checkAccessibility(now)
        // トラックパッドの設定は、つながっている間だけ読む（2026-12-04 点検 4）
        guard connected else { return }
        if now.timeIntervalSince(profileReadAt) > 10 { readProfile() }
        sendProfile()
        dropSilent(now)
        guard connected else { return }
        let ms = macStatus()
        let changed = ms != lastMacStatus
        lastMacStatus = ms
        let b = CGDisplayBounds(CGMainDisplayID())
        let here = injector.location
        // どの iPhone にも 1 秒ごとに送る（iPhone は 6 秒なにも届かないと切れたと見る）
        for p in people.values {
            let c = p.conn
            if let id = c.keyID { lastSeenNotice[id] = Date() }
            if changed { c.send(.command(ms)) }
            let at = p.key == holder ? here : p.pos
            c.send(.state(width: Int(b.width), height: Int(b.height), status: "open", x: at.x, y: at.y, scale: 1))
        }
    }

    /// 許可の様子を見る（つながっている間は 1 秒・いない間は 5 秒ごと）。変われば印を替え、Mission Control の見張りを付け直す（2026-12-04 点検 12）
    private func checkAccessibility(_ now: Date) {
        guard now.timeIntervalSince(axCheckedAt) >= (connected ? 0.9 : 4.9) else { return }
        axCheckedAt = now
        let t = AXIsProcessTrusted()
        guard t != axTrusted else { return }
        axTrusted = t
        trace.note("accessibility \(t ? "allowed" : "missing")")
        injector.expose.reattach()
        onChange?()
    }

    /// この Mac のトラックパッドの設定を読む（SE2 の指の決まりを Mac と同じにするため・スクロールの向き）
    /// 2026-12-04 点検 4：前は sh と defaults を 10 秒ごとに約 18 回起こしていた。いまは設定を直に読む（読む物と形は TrackpadProfile.readCommand と同じ）
    private func readProfile() {
        profileReadAt = Date()
        DispatchQueue.global(qos: .utility).async {
            let prof = TrackpadProfile.parse(trackpadDefaultsText())
            Task { @MainActor in
                self.profile = prof
                self.injector.naturalScroll = prof.naturalScroll
                self.sendProfile()
            }
        }
    }

    private func sendProfile(force: Bool = false) {
        guard connected else { return }
        guard force || profile != lastSentProfile else { return }
        lastSentProfile = profile
        for p in people.values { p.conn.send(.command(profile.command)) }
    }
}

/// TrackpadProfile.readCommand と同じ値を、外のコマンドを起こさずに読む（「名前=値」の行。無い値は空。2026-12-04 点検 4）
private func trackpadDefaultsText() -> String {
    let tp = "com.apple.AppleMultitouchTrackpad", dock = "com.apple.dock"
    let global = kCFPreferencesAnyApplication as String
    for app in [tp, dock, global] { CFPreferencesAppSynchronize(app as CFString) }
    func read(_ key: String, _ app: String) -> String {
        guard let v = CFPreferencesCopyAppValue(key as CFString, app as CFString) else { return "" }
        if let n = v as? NSNumber { return n.stringValue }
        if let s = v as? String { return s }
        return ""
    }
    var lines: [String] = []
    for k in ["Clicking", "Dragging", "TrackpadThreeFingerDrag", "TrackpadThreeFingerHorizSwipeGesture", "TrackpadThreeFingerVertSwipeGesture",
              "TrackpadThreeFingerTapGesture", "TrackpadRightClick", "TrackpadPinch", "TrackpadRotate", "TrackpadTwoFingerDoubleTapGesture",
              "TrackpadMomentumScroll", "FirstClickThreshold", "ForceSuppressed", "ActuationStrength"] {
        lines.append("\(k)=\(read(k, tp))")
    }
    lines.append("scaling=\(read("com.apple.trackpad.scaling", global))")
    lines.append("natural=\(read("com.apple.swipescrolldirection", global))")
    lines.append("appexpose=\(read("showAppExposeGestureEnabled", dock))")
    lines.append("forceclick=\(read("com.apple.trackpad.forceClick", global))")
    return lines.joined(separator: "\n")
}

/// Bluetooth の名乗りを止める札（2026-12-04 点検 1・14）。Bluetooth の糸から読むので鍵つき
final class AdvertiseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inactive = false
    private var pauseUntil = Date.distantPast
    /// ユーザーの切り替えで、この画面が裏にある間
    func setInactive(_ v: Bool) { lock.lock(); inactive = v; lock.unlock() }
    /// 少しの間だけ止める（止めて戻す＝名乗り直し）
    func pause(_ s: Double) { lock.lock(); pauseUntil = Date().addingTimeInterval(s); lock.unlock() }
    var blocked: Bool { lock.lock(); defer { lock.unlock() }; return inactive || Date() < pauseUntil }
}

/// Bluetooth の許可と入・切を見る（はじめの設定の窓の段。2026-12-04 点検 6）。名乗りはしない（BLEListener とは別の、見るだけの窓口）
final class BluetoothWatch: NSObject, CBPeripheralManagerDelegate {
    private var pm: CBPeripheralManager?
    private(set) var state: CBManagerState = .unknown
    var onChange: (() -> Void)?
    var ready: Bool { state == .poweredOn }

    func start() {
        guard pm == nil else { return }
        pm = CBPeripheralManager(delegate: self, queue: .main, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
    }

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        state = p.state
        onChange?()
    }

    /// 許可が無い時はプライバシーの Bluetooth、切の時は Bluetooth の設定を開く
    func openSettings() {
        let auth = CBManager.authorization
        let denied = auth == .denied || auth == .restricted || state == .unauthorized
        let urls = denied ? ["x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"]
                          : ["x-apple.systempreferences:com.apple.BluetoothSettings", "x-apple.systempreferences:com.apple.preferences.Bluetooth"]
        for u in urls { if let url = URL(string: u), NSWorkspace.shared.open(url) { return } }
    }
}

/// 画面の書き換えごとに呼ぶ（Mac の画面の 60 回/秒に合わせると、ポインタが 1 枠に 1 回だけ、等しい間で動く）。
/// ★11/27 本人「MacBook を閉じて他のモニターにつないでいる時、SE2 でマウスが動かない」：前は起動した時の主の画面
/// （内蔵の画面）の合図だけを使っていて、蓋を閉じるとその画面が消えて合図が止まり、届いた動きが流されずに溜まっていた
/// （20:54:37 から frame が 0 回・動きは 20:56 まで届いていた）。いまは：
/// ① 画面がつながる・外れる・主が替わるたびに、今の主の画面（無ければポインタの居る画面）へ付け替える
/// ② 見張りの時計（120 回/秒）が、合図が 0.1 秒来なければ自分で呼ぶ（付け替えの間・画面が眠った時も止まらない）
@MainActor
final class FrameDriver: NSObject {
    private let body: () -> Void
    private var link: CADisplayLink?
    private var linkScreen: CGDirectDisplayID?
    private var watchdog: Timer?
    private var lastFire = 0.0
    private var observer: NSObjectProtocol?
    /// 見張りが代わりに呼んだ回数（記録用）
    private(set) var fallbackFires = 0

    init(_ body: @escaping () -> Void) {
        self.body = body
        super.init()
        attach()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if CACurrentMediaTime() - self.lastFire > 0.1 {
                    self.fallbackFires += 1
                    self.lastFire = CACurrentMediaTime() - 0.1 + 1.0 / 120   // 合図が戻るまで 120 回/秒で呼び続ける
                    self.body()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    /// 今の主の画面（無ければポインタの居る画面・それも無ければ最初の画面）の合図へ付け替える
    private func attach() {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        let target = NSScreen.main ?? screens.first { $0.frame.contains(mouse) } ?? screens.first
        let id = target.flatMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }.map { CGDirectDisplayID($0.uint32Value) }
        if link != nil, id == linkScreen { return }
        link?.invalidate(); link = nil
        linkScreen = id
        if let target {
            let l = target.displayLink(target: self, selector: #selector(fire))
            l.add(to: .main, forMode: .common)
            link = l
        }
        onAttach?(id.map { "\($0)" } ?? "none", screens.count)
    }

    /// 付け替えた時の記録（画面の番号・数）
    var onAttach: ((String, Int) -> Void)?

    @objc private func fire() { lastFire = CACurrentMediaTime(); body() }
    func stop() {
        link?.invalidate(); link = nil; watchdog?.invalidate(); watchdog = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

/// 試しの記録（~/Library/Logs/<受け手の名前>/）。指の動きの量と時刻・届いた時刻だけ（画面の中身・字・住所は書かない）。
/// trace.csv は SE2 の指の動きを後から模擬で流し直すため（30MB で 1 世代だけ回す）。summary.log は 10 秒ごとのまとめ
@MainActor
final class TraceLog {
    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/" + ReceiverConfig.current.logFolder)
    private var csv: LogFile?
    private var summary: LogFile?
    private var n = (moves: 0, scrolls: 0, frames: 0, movedFrames: 0, stallFrames: 0)
    private var lastArrival = 0.0
    private var maxGap = 0.0
    private var lags: [Double] = []
    private var periodStart = CACurrentMediaTime()
    private var lastMovedFrame = false

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if ReceiverConfig.current.traceMovements {
            csv = open("trace.csv", header: "kind,t,arrival,dx,dy,phase\n", rotateAt: 30_000_000)
        }
        summary = open("summary.log", header: "", rotateAt: 5_000_000)
    }

    private func open(_ name: String, header: String, rotateAt: Int) -> LogFile? {
        LogFile(url: dir.appendingPathComponent(name), header: header, rotateAt: rotateAt)
    }

    /// 1 つの記録のファイル。決めた大きさを超えたら、動いている間でも 1 世代（.1）へ回す（2026-12-04 点検 8：前は起動の時だけ回していた）
    final class LogFile {
        private let url: URL
        private let header: String
        private let rotateAt: Int
        private var handle: FileHandle?
        private var size = 0

        init(url: URL, header: String, rotateAt: Int) {
            self.url = url; self.header = header; self.rotateAt = rotateAt
            reopen()
        }

        private func reopen() {
            try? handle?.close(); handle = nil
            let fm = FileManager.default
            if let a = try? fm.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > rotateAt {
                let old = URL(fileURLWithPath: url.path + ".1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: Data(header.utf8)) }
            handle = try? FileHandle(forWritingTo: url)
            size = Int((try? handle?.seekToEnd()) ?? 0)
        }

        func write(_ d: Data) {
            guard let handle else { return }
            handle.write(d)
            size += d.count
            if size > rotateAt { reopen() }
        }
    }

    private func write(_ h: LogFile?, _ s: String) { h?.write(Data(s.utf8)) }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "MM/dd HH:mm:ss"; f.timeZone = .current
        write(summary, "\(f.string(from: Date())) \(s)\n")
    }

    /// ボタン（押す・放す）と、その前にまとめて出した動きの大きさ（記録用）
    func button(arrival: Double, flushed: Double, m: PeerMessage) {
        guard case let .button(b, down) = m else { return }
        write(csv, String(format: "b,0,%.4f,%.3f,%d,%d\n", arrival, flushed, b, down ? 1 : 0))
    }

    func move(t: Double, arrival: Double, dx: Double, dy: Double) {
        write(csv, String(format: "m,%.4f,%.4f,%.3f,%.3f,0\n", t, arrival, dx, dy))
        n.moves += 1; arrived(t: t, arrival: arrival)
    }

    func scroll(t: Double, arrival: Double, dx: Double, dy: Double, phase: Int) {
        write(csv, String(format: "s,%.4f,%.4f,%.3f,%.3f,%d\n", t, arrival, dx, dy, phase))
        n.scrolls += 1; arrived(t: t, arrival: arrival)
    }

    func gesture(kind: Int, t: Double, arrival: Double, value: Double, phase: Int) {
        write(csv, String(format: "g%d,%.4f,%.4f,%.5f,0,%d\n", kind, t, arrival, value, phase))
    }

    private func arrived(t: Double, arrival: Double) {
        if lastArrival > 0, arrival - lastArrival < 0.5 { maxGap = max(maxGap, arrival - lastArrival) }
        lastArrival = arrival
        lags.append(arrival - t)
    }

    func frame(now: Double, moved: Bool, motion: MotionPlayback, scroll: MotionPlayback) {
        n.frames += 1
        if moved { n.movedFrames += 1 }
        // 動いている最中（前の枠は動いた・まだ流す物がある）なのに、この枠は動かなかった
        if !moved, lastMovedFrame, !motion.isDrained { n.stallFrames += 1 }
        lastMovedFrame = moved
        guard now - periodStart >= 10 else { return }
        if n.moves + n.scrolls > 0, !lags.isEmpty {
            let off = lags.min()!
            let l = lags.map { ($0 - off) * 1000 }.sorted()
            func q(_ f: Double) -> Double { l[min(l.count - 1, Int(Double(l.count) * f))] }
            note(String(format: "10s moves=%d scrolls=%d movedFrames=%d stalls=%d late=%d delay=%.1fms jitter p50=%.1f p90=%.1f p99=%.1f max=%.1f ms maxGap=%.1fms",
                        n.moves, n.scrolls, n.movedFrames, n.stallFrames, motion.lateCount, motion.delay * 1000, q(0.5), q(0.9), q(0.99), l.last!, maxGap * 1000))
        }
        n = (0, 0, 0, 0, 0); lags = []; maxGap = 0; periodStart = now
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let receiver = Receiver()
    private var item: NSStatusItem!
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let bleLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pluginLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let axLine = NSMenuItem(title: "", action: #selector(openAccessibility), keyEquivalent: "")
    private let invertItem = NSMenuItem(title: tr("スクロールの向きを逆にする", "Reverse Scroll Direction"), action: #selector(toggleInvert), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: tr("ログインした時に開く（急に効かなくなった時の備え）", "Open at Login (a backup if input suddenly stops working)"), action: #selector(toggleLogin), keyEquivalent: "")
    /// 「ログインした時に開く」が切れている時だけ出す注意の行（2026-12-02 点検の改善点 3）
    private let loginWarnLine = NSMenuItem(title: "", action: #selector(fixLogin), keyEquivalent: "")
    private let setup = SetupWindow()
    private let devicesItem = NSMenuItem(title: tr("登録した iPhone", "Registered iPhones"), action: nil, keyEquivalent: "")
    private var qrTimer: Timer?
    private var qrLabel: NSTextField?
    private var qrExpires = Date()
    private var speedItems: [NSMenuItem] = []
    private var qrWindow: NSWindow?
    private var groupWindow: NSWindow?
    private let groupItem = NSMenuItem(title: tr("みんなで使う（参加の QR を出す）…", "Use Together (show join QR code)…"), action: nil, keyEquivalent: "")
    private let peopleItem = NSMenuItem(title: tr("参加している人", "People"), action: nil, keyEquivalent: "")
    private let endGroupItem = NSMenuItem(title: tr("みんなで使うのを終わる（参加した人を全員外す）", "End Use Together (remove everyone who joined)"), action: nil, keyEquivalent: "")
    private let defaults = UserDefaults.standard
    /// Bluetooth の許可と入・切（はじめの設定の窓の段。2026-12-04 点検 6）
    private let bluetooth = BluetoothWatch()
    /// いま出している組の確かめの窓の線（時間切れ・切れた時に窓を閉じる。2026-12-04 点検 5）
    private weak var pairingAsk: PeerConnection?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        bleLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(bleLine)
        pluginLine.isEnabled = false
        if ReceiverConfig.plugin != nil { menu.addItem(pluginLine) }
        axLine.target = self
        menu.addItem(axLine)
        loginWarnLine.target = self
        menu.addItem(loginWarnLine)
        let setupItem = NSMenuItem(title: tr("はじめの設定・備えの点検…", "Setup and Readiness Check…"), action: #selector(showSetup), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)
        menu.addItem(.separator())
        let pair = NSMenuItem(title: tr("iPhone を登録する（QR を出す）…", "Register iPhone (show QR code)…"), action: #selector(showQR), keyEquivalent: "")
        pair.target = self
        menu.addItem(pair)
        devicesItem.submenu = NSMenu()
        menu.addItem(devicesItem)
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        if ReceiverConfig.current.groupMode {
            groupItem.action = #selector(showGroupQR); groupItem.target = self
            menu.addItem(groupItem)
            peopleItem.submenu = NSMenu()
            menu.addItem(peopleItem)
            endGroupItem.action = #selector(endGroupAsk); endGroupItem.target = self
            menu.addItem(endGroupItem)
            menu.addItem(.separator())
        }
        let speed = NSMenuItem(title: tr("スクロールの速さ", "Scroll Speed"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for g in [0.5, 0.75, 1.0, 1.5, 2.0, 3.0] {
            let it = NSMenuItem(title: String(format: tr("%g 倍", "%g×"), g), action: #selector(setSpeed(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = g
            sub.addItem(it)
            speedItems.append(it)
        }
        speed.submenu = sub
        menu.addItem(speed)
        invertItem.target = self
        menu.addItem(invertItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: tr("\(ReceiverConfig.current.appName) の受け手を終わる", "Quit \(ReceiverConfig.current.appName)"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu

        receiver.injector.scrollGain = defaults.object(forKey: "scrollGain.v2") as? Double ?? 1.0   // 11/27 本人「速すぎる」（2 倍の時）→ 既定 1 倍。前の既定が残らないよう名前を替えた
        receiver.injector.invertScroll = defaults.bool(forKey: "invertScroll")
        receiver.onChange = { [weak self] in self?.refresh() }
        receiver.onPairRequest = { [weak self] pc, name, code in self?.askPairing(pc, name: name, code: code) }
        receiver.onNotice = { title, body in
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
        receiver.onSetLogin = { [weak self] in self?.setLogin(true, fromPhone: true) }
        receiver.onPairExpired = { [weak self] pc in self?.closePairingAsk(pc) }
        bluetooth.onChange = { [weak self] in self?.setup.refresh() }
        bluetooth.start()
        // ユーザーの切り替え（2026-12-04 点検 14）：この画面が裏にある間は Bluetooth で名乗らない
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.receiver.sessionActive(false) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.receiver.sessionActive(true) }
        }
        // スリープから戻った時（改善点 2）
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.receiver.didWake()
            }
        }
        // アプリケーションのフォルダへ移して開き直した後：「ログインした時に開く」を新しい場所で登録し直す
        if defaults.bool(forKey: "reRegisterLogin.v1"), AppPlace.isInApplications {
            defaults.set(false, forKey: "reRegisterLogin.v1")
            if SMAppService.mainApp.status == .enabled {
                try? SMAppService.mainApp.unregister()
                setLogin(true)
            }
        }
        receiver.start()
        setupSteps()
        refresh()
        // 許可の画面を一度に重ねて出さない（2026-12-02 点検の改善点 6）。はじめての時・許可が無い時・アプリの場所が仮の時は、
        // はじめの設定の窓を出し、許可はそこから 1 つずつ求める。通知の許可は窓を閉じた後に聞く
        if !defaults.bool(forKey: "setupShown.v1") || !AXIsProcessTrusted() || !AppPlace.isInApplications {
            defaults.set(true, forKey: "setupShown.v1")
            setup.onClose = { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
            showSetup()
        } else {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// アプリをもう一度開いた時（メニューバーの印が見えない人の逃げ道）：はじめの設定の窓を出す
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return false
    }

    private var menuSymbol: String { ReceiverConfig.current.groupMode ? "person.2" : "hand.point.up.left" }

    private func setupSteps() {
        let app = ReceiverConfig.current.appName
        setup.steps = [
            .init(title: tr("アプリケーションのフォルダに入れる", "Move to the Applications folder"),
                  detail: tr("ダウンロードのフォルダのままだと、ログインした時に開けないことがあります。押すと移して開き直します（ダウンロードにある方は、後で消してかまいません）。",
                             "If it stays in Downloads, it may not open at login. Click to move it and reopen (you can delete the copy in Downloads afterward)."),
                  button: tr("移して開き直す", "Move and Reopen"),
                  done: { AppPlace.isInApplications },
                  action: { [weak self] in self?.moveToApplications() }),
            .init(title: tr("アクセシビリティを許可する", "Allow Accessibility"),
                  detail: tr("許可が無いと、iPhone の指が Mac に届きません。押すと許可を求める画面か「システム設定」が出るので、\(app) を入にしてください。",
                             "Without this, your iPhone can't move the pointer or type. Click to see the permission prompt or System Settings, then turn on \(app)."),
                  button: tr("設定を開く", "Open Settings"),
                  done: { AXIsProcessTrusted() },
                  action: { [weak self] in
                      // 2026-12-04 点検 6：許可を求める画面とシステム設定を同時に開かない。初めの 1 回は求める画面だけ
                      // （これで設定の一覧にこのアプリが載る）、次からはシステム設定だけを開く
                      guard let self else { return }
                      if !self.defaults.bool(forKey: "axPrompted.v1") {
                          self.defaults.set(true, forKey: "axPrompted.v1")
                          let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                          _ = AXIsProcessTrustedWithOptions(opts)
                      } else {
                          self.openAccessibility()
                      }
                  }),
            .init(title: tr("Bluetooth を使えるようにする", "Turn on Bluetooth"),
                  detail: tr("iPhone とは Bluetooth でつながります。押すと、許可が無い時は「プライバシーとセキュリティ › Bluetooth」、切の時は「システム設定 › Bluetooth」が開くので、入にしてください。",
                             "Your iPhone connects over Bluetooth. Click to open Privacy & Security › Bluetooth if permission is missing, or System Settings › Bluetooth if it's off, then turn it on."),
                  button: tr("設定を開く", "Open Settings"),
                  done: { [weak self] in self?.bluetooth.ready ?? false },
                  action: { [weak self] in self?.bluetooth.openSettings() }),
            .init(title: tr("ログインした時に開く", "Open at login"),
                  detail: tr("再起動の後も \(app) が動いているように。動いていないと、トラックパッドが効かない時に使えません。",
                             "So \(app) is running after a restart. If it isn't running, you can't use it when your trackpad stops working."),
                  button: tr("入にする", "Turn On"),
                  done: { SMAppService.mainApp.status == .enabled },
                  action: { [weak self] in self?.setLogin(true) }),
            .init(title: tr("iPhone を登録する", "Register your iPhone"),
                  detail: tr("iPhone の \(app)（App Store・無料）で QR を読み、両方に出る 6 桁が同じなら Mac で「登録する」を押します。",
                             "In \(app) on your iPhone (free on the App Store), scan the QR code. If the 6 digits match on both, click \"Register\" on the Mac."),
                  button: tr("QR を出す", "Show QR Code"),
                  done: { [weak self] in !(self?.receiver.devices.devices.isEmpty ?? true) },
                  action: { [weak self] in self?.showQR() }),
        ]
    }

    @objc private func showSetup() { setup.show(symbol: menuSymbol) }

    private func moveToApplications() {
        // 2026-12-04 点検 10：アプリケーションのフォルダに同じか新しい版があれば、移さず（ごみ箱へ入れず）そちらを開く
        if let there = AppPlace.installedSameOrNewer() {
            let a = NSAlert()
            a.messageText = tr("アプリケーションのフォルダに、同じか新しい版があります", "The Applications folder already has the same or a newer version")
            a.informativeText = tr("アプリケーションのフォルダの \(ReceiverConfig.current.appName)（版 \(there)）を開き、いま開いている方（版 \(AppPlace.versionText(Bundle.main.infoDictionary))）は閉じます。ダウンロードにある方は、後で消してかまいません。",
                                   "This opens \(ReceiverConfig.current.appName) in the Applications folder (version \(there)) and quits the one running now (version \(AppPlace.versionText(Bundle.main.infoDictionary))). You can delete the copy in Downloads afterward.")
            a.addButton(withTitle: tr("そちらを開く", "Open That One"))
            a.addButton(withTitle: tr("やめる", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn { AppPlace.openInstalled(log: { [weak self] in self?.receiver.trace.note($0) }) }
            return
        }
        if let err = AppPlace.moveToApplications(log: { [weak self] in self?.receiver.trace.note($0) }) {
            let a = NSAlert()
            a.messageText = tr("アプリケーションのフォルダへ移せませんでした", "Couldn't move to the Applications folder")
            a.informativeText = tr("Finder で「\(Bundle.main.bundleURL.lastPathComponent)」を「アプリケーション」へドラッグしてから、開き直してください。\n\n（理由：\(err)）",
                                   "In Finder, drag \"\(Bundle.main.bundleURL.lastPathComponent)\" to Applications, then open it again.\n\n(Reason: \(err))")
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    private func setLogin(_ on: Bool, fromPhone: Bool = false) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            receiver.trace.note("login item \(on ? "register" : "unregister") ok status=\(SMAppService.mainApp.status.rawValue)")
        } catch {
            receiver.trace.note("login item \(on ? "register" : "unregister") failed: \(error.localizedDescription)")
            // 黙って失敗しない（2026-12-02 点検の改善点 3）。iPhone からの頼みの時は、窓を出さず状態だけ iPhone へ返す
            if on, !fromPhone {
                let a = NSAlert()
                a.messageText = tr("「ログインした時に開く」を入にできませんでした", "Couldn't turn on Open at Login")
                a.informativeText = tr("「システム設定」→「一般」→「ログイン項目と機能拡張」で \(ReceiverConfig.current.appName) を足すか、入にしてください。\n\n（理由：\(error.localizedDescription)）",
                                       "In System Settings → General → Login Items & Extensions, add or turn on \(ReceiverConfig.current.appName).\n\n(Reason: \(error.localizedDescription))")
                a.addButton(withTitle: tr("設定を開く", "Open Settings"))
                a.addButton(withTitle: tr("閉じる", "Close"))
                NSApp.activate(ignoringOtherApps: true)
                if a.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
            }
        }
        if on, SMAppService.mainApp.status == .requiresApproval, !fromPhone { SMAppService.openSystemSettingsLoginItems() }
        refresh()
        setup.refresh()
    }

    @objc private func fixLogin() {
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() } else { setLogin(true) }
    }

    @objc private func toggleLogin() { setLogin(SMAppService.mainApp.status != .enabled) }

    /// 組の頼み：本人が番号を見比べて押した時だけ登録する
    private func askPairing(_ pc: PeerConnection, name: String, code: String) {
        let a = NSAlert()
        a.messageText = tr("iPhone「\(name)」を登録しますか？", "Register the iPhone \"\(name)\"?")
        a.informativeText = tr("iPhone に出ている番号が、次と同じか確かめてください。\n\n\(code)\n\n登録すると、この iPhone からこの Mac のポインタとキーを操作できます。覚えの無い頼みなら「登録しない」を押してください。", "Check that the number on the iPhone matches this one.\n\n\(code)\n\nOnce registered, this iPhone can control this Mac's pointer and keys. If you don't recognize this request, click \"Don't Register\".")
        a.addButton(withTitle: tr("登録する", "Register"))
        a.addButton(withTitle: tr("登録しない", "Don't Register"))
        a.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        pairingAsk = pc
        let resp = a.runModal()
        pairingAsk = nil
        a.window.orderOut(nil)
        qrWindow?.close()   // 頼みが来た時点で QR の鍵は使い切った（断った時は出し直す）
        if resp == .abort {
            // 時間切れ・線が切れて窓を閉じた（2026-12-04 点検 5）
            receiver.onNotice?(tr("登録しませんでした", "Not registered"), tr("時間が過ぎたか、iPhone との線が切れました。メニューの「iPhone を登録する」から、もう一度 QR を出してください。", "The time ran out or the iPhone disconnected. Choose \"Register iPhone\" in the menu to show a new QR code."))
            return
        }
        receiver.approvePairing(pc, accept: resp == .alertFirstButtonReturn)
    }

    /// 組の答えを待っていた線が無くなった：出ている確かめの窓を閉じる（2026-12-04 点検 5）
    private func closePairingAsk(_ pc: PeerConnection) {
        guard let cur = pairingAsk, cur === pc else { return }
        pairingAsk = nil
        NSApp.stopModal(withCode: .abort)
        // 窓の待ちは次の出来事が来るまで抜けないので、空の出来事を 1 つ入れて起こす
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refresh() {
        let trusted = AXIsProcessTrusted()
        // メニューバーの印：Control は手・Team Trackpad は人（2 つ同時に動いても見分けられるように。11/29）
        // 許可が無い時は注意の印にする（つながっていても指が届かない。2026-12-02 点検の改善点 1）
        let sym = menuSymbol
        item.button?.image = NSImage(systemSymbolName: !trusted ? "exclamationmark.triangle" : (receiver.connected ? sym + ".fill" : sym),
                                     accessibilityDescription: ReceiverConfig.current.appName)
        statusLine.title = receiver.status
        if ReceiverConfig.current.groupMode {
            groupItem.title = receiver.groupActive ? tr("参加の QR をもう一度出す…", "Show Join QR Code Again…") : tr("みんなで使う（参加の QR を出す）…", "Use Together (show join QR code)…")
            endGroupItem.isHidden = !receiver.groupActive
            let pm = NSMenu()
            for k in receiver.joinOrder {
                guard let p = receiver.people[k] else { continue }
                let mark = colorWord(p.color)
                let it = NSMenuItem(title: tr("● \(p.name)（\(mark)）", "● \(p.name) (\(mark))") + (k == receiver.holder ? tr("・操作中", " · in control") : "") + (p.guest ? "" : tr("・登録済み", " · registered")), action: nil, keyEquivalent: "")
                it.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: mark)?
                    .withSymbolConfiguration(.init(paletteColors: [NSColor(hex: GroupCommand.colors[p.color]) ?? .systemBlue]))
                let m = NSMenu()
                let kick = NSMenuItem(title: p.guest ? tr("この人を外す（終わるまで入れない）", "Remove This Person (can't rejoin until it ends)") : tr("この iPhone を切る", "Disconnect This iPhone"), action: #selector(kickOne(_:)), keyEquivalent: "")
                kick.target = self; kick.representedObject = k
                m.addItem(kick)
                it.submenu = m
                pm.addItem(it)
            }
            if pm.items.isEmpty { let it = NSMenuItem(title: tr("（まだだれもいません）", "(No one yet)"), action: nil, keyEquivalent: ""); it.isEnabled = false; pm.addItem(it) }
            peopleItem.submenu = pm
            peopleItem.title = tr("参加している人（\(receiver.people.count) 人）", "People (\(receiver.people.count))")
        }
        bleLine.title = receiver.bleStatus.isEmpty ? tr("Bluetooth：準備中", "Bluetooth: getting ready") : receiver.bleStatus
        if let p = ReceiverConfig.plugin { pluginLine.title = p.menuTitle(status: receiver.pluginStatus) }
        axLine.title = trusted ? tr("アクセシビリティ：許可あり", "Accessibility: allowed") : tr("★アクセシビリティの許可がありません（押すと設定を開きます）", "★Accessibility permission is missing (click to open Settings)")
        axLine.isEnabled = !trusted
        invertItem.state = receiver.injector.invertScroll ? .on : .off
        let loginStatus = SMAppService.mainApp.status
        loginItem.state = loginStatus == .enabled ? .on : .off
        loginWarnLine.isHidden = loginStatus == .enabled
        loginWarnLine.title = loginStatus == .requiresApproval
            ? tr("★ログインした時に開く：システム設定での許可が要ります（押すと設定を開きます）", "★Open at Login needs approval in System Settings (click to open)")
            : tr("★ログインした時に開く：切（再起動の後は使えません。押すと入にします）", "★Open at Login is off (won't work after a restart; click to turn on)")
        let sub = NSMenu()
        let fmt = DateFormatter(); fmt.dateFormat = "M/d HH:mm"
        if receiver.devices.devices.isEmpty {
            let it = NSMenuItem(title: tr("（まだありません）", "(None yet)"), action: nil, keyEquivalent: ""); it.isEnabled = false; sub.addItem(it)
        }
        for d in receiver.devices.devices {
            let it = NSMenuItem(title: "\(d.name)" + (d.lastSeen.map { tr("（最後 \(fmt.string(from: $0))）", " (last seen \(fmt.string(from: $0)))") } ?? ""), action: nil, keyEquivalent: "")
            let m = NSMenu()
            let rv = NSMenuItem(title: tr("この iPhone の登録を取り消す…", "Remove This iPhone's Registration…"), action: #selector(revokeOne(_:)), keyEquivalent: "")
            rv.target = self; rv.representedObject = d.id
            m.addItem(rv)
            it.submenu = m
            sub.addItem(it)
        }
        if !receiver.devices.devices.isEmpty {
            sub.addItem(.separator())
            let all = NSMenuItem(title: tr("すべての登録を消す…", "Remove All Registrations…"), action: #selector(revokeAllAsk), keyEquivalent: "")
            all.target = self
            sub.addItem(all)
        }
        devicesItem.submenu = sub
        devicesItem.title = tr("登録した iPhone（\(receiver.devices.devices.count) 台）", "Registered iPhones (\(receiver.devices.devices.count))")
        for it in speedItems { it.state = (it.representedObject as? Double) == receiver.injector.scrollGain ? .on : .off }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func setSpeed(_ sender: NSMenuItem) {
        guard let g = sender.representedObject as? Double else { return }
        receiver.injector.scrollGain = g
        defaults.set(g, forKey: "scrollGain.v2")
        refresh()
    }

    @objc private func toggleInvert() {
        receiver.injector.invertScroll.toggle()
        defaults.set(receiver.injector.invertScroll, forKey: "invertScroll")
        refresh()
    }

    @objc private func revokeOne(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let d = receiver.devices.device(id) else { return }
        let a = NSAlert()
        a.messageText = tr("「\(d.name)」の登録を取り消しますか？", "Remove the registration for \"\(d.name)\"?")
        a.informativeText = tr("この iPhone からは操作できなくなります。もう一度使う時は、登録し直してください。", "This iPhone will no longer be able to control this Mac. To use it again, register it again.")
        a.addButton(withTitle: tr("取り消す", "Remove")); a.addButton(withTitle: tr("やめる", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { receiver.revoke(id) }
    }

    @objc private func revokeAllAsk() {
        let a = NSAlert()
        a.messageText = tr("登録したすべての iPhone を消しますか？", "Remove all registered iPhones?")
        a.informativeText = tr("どの iPhone からも操作できなくなります。★トラックパッドやキーボードが効かない時に消すと、元に戻せません。", "No iPhone will be able to control this Mac. ★If you do this while your trackpad or keyboard isn't working, you won't be able to undo it.")
        a.addButton(withTitle: tr("すべて消す", "Remove All")); a.addButton(withTitle: tr("やめる", "Cancel"))
        a.alertStyle = .critical
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { receiver.revokeAll() }
    }

    func windowWillClose(_ n: Notification) {
        guard (n.object as? NSWindow) === qrWindow else { return }
        qrTimer?.invalidate(); qrTimer = nil
        receiver.endPairing()
    }

    @objc private func quit() {
        receiver.stop()
        NSApp.terminate(nil)
    }

    @objc private func kickOne(_ sender: NSMenuItem) {
        guard let k = sender.representedObject as? String else { return }
        receiver.kick(k)
    }

    @objc private func endGroupAsk() {
        let a = NSAlert()
        a.messageText = tr("みんなで使うのを終わりますか？", "End Use Together?")
        a.informativeText = tr("参加の QR は使えなくなり、参加した人の iPhone は全員切れます。登録した iPhone はそのまま使えます。", "The join QR code will stop working and everyone who joined will be disconnected. Registered iPhones keep working.")
        a.addButton(withTitle: tr("終わる", "End")); a.addButton(withTitle: tr("やめる", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { receiver.endGroup(); groupWindow?.close() }
    }

    /// 参加の QR（「終わる」まで、何人でも読める。読んだ人はすぐ入れる＝見せる相手だけに見せる）
    @objc private func showGroupQR() {
        let text = receiver.beginGroup()
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 320 / out.extent.width, y: 320 / out.extent.width))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return }
        let image = NSImageView(image: NSImage(cgImage: cg, size: NSSize(width: 320, height: 320)))
        image.frame = NSRect(x: 20, y: 120, width: 320, height: 320)
        let label = NSTextField(wrappingLabelWithString: tr("参加する人は、iPhone の \(ReceiverConfig.current.appName) で「QR を読む」を押して、この QR を読んでください。読むとすぐ入れます（この Mac で押す事はありません）。\n入った人の名前と色はメニューの「参加している人」に出ます。終える時はメニューの「みんなで使うのを終わる」。", "To join, open \(ReceiverConfig.current.appName) on your iPhone, tap \"Scan QR code\", and scan this QR code. You join right away (there's nothing to click on this Mac).\nEach person's name and color appear under \"People\" in the menu. To finish, choose \"End Use Together\" in the menu."))
        label.frame = NSRect(x: 20, y: 10, width: 320, height: 100)
        let w = groupWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 450), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = tr("\(ReceiverConfig.current.appName)：みんなで使う", "\(ReceiverConfig.current.appName): Use Together")
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 450))
        v.addSubview(image); v.addSubview(label)
        w.contentView = v
        w.center()
        w.level = .floating
        groupWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func updateQRLabel() {
        let left = Int(qrExpires.timeIntervalSinceNow)
        if left <= 0 {
            qrLabel?.stringValue = tr("時間が過ぎたので、この QR は使えなくなりました。メニューの「iPhone を登録する」からもう一度出してください。", "This QR code has expired. Choose \"Register iPhone\" in the menu to show a new one.")
            qrTimer?.invalidate(); qrTimer = nil
            return
        }
        qrLabel?.stringValue = tr("iPhone の \(ReceiverConfig.current.appName) で「\(ReceiverConfig.current.groupMode ? "QR を読む" : "Mac を登録する（QR を読む）")」を押してこの QR を読み、この Mac に出る番号が iPhone と同じなら「登録する」を押してください。\nこの QR は 1 回だけ・あと \(left / 60) 分 \(left % 60) 秒使えます（窓を閉じると使えなくなります）。", "Open \(ReceiverConfig.current.appName) on your iPhone, tap \"\(ReceiverConfig.current.groupMode ? "Scan QR code" : "Register a Mac (Scan QR Code)")\", and scan this QR code. If the number shown on this Mac matches the one on the iPhone, click \"Register\".\nThis QR code works once, for \(left / 60) min \(left % 60) sec more (it stops working if you close this window).")
    }

    /// QR を出す窓（中身は合言葉を含むので、写真や画面の写しに残さない）
    @objc private func showQR() {
        let text = receiver.beginPairing()
        qrExpires = Date().addingTimeInterval(300)
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 320 / out.extent.width, y: 320 / out.extent.width))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return }
        let image = NSImageView(image: NSImage(cgImage: cg, size: NSSize(width: 320, height: 320)))
        image.frame = NSRect(x: 20, y: 120, width: 320, height: 320)
        let label = NSTextField(wrappingLabelWithString: "")
        label.frame = NSRect(x: 20, y: 10, width: 320, height: 100)
        qrLabel = label
        updateQRLabel()
        qrTimer?.invalidate()
        qrTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateQRLabel() }
        }
        let w = qrWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 450), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = tr("\(ReceiverConfig.current.appName)：iPhone を登録する", "\(ReceiverConfig.current.appName): Register iPhone")
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.sharingType = .none   // 画面共有・画面の写しに QR を出さない
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 450))
        v.addSubview(image); v.addSubview(label)
        w.contentView = v
        w.center()
        w.level = .floating
        qrWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

#endif
