#if os(iOS)
import SwiftUI
import UIKit
import Network
import CoreBluetooth
import ControlCore

/// 2 台の組（小さなパソコン）の合言葉と、つなぎの状態。
/// 合言葉（32 バイト）は Keychain だけに置く。画面役が作って QR で見せ、トラックパッド役が読む
@MainActor
public final class PairStore {
    static let padPairingAccount = "pair.pad.payload"      // トラックパッド役が覚えた相手（QR の中身）

    public let secrets: SecretStore
    public init(secrets: SecretStore) { self.secrets = secrets }

    /// いま選んでいる相手（「トラックパッド役になる」で開くとつなぐ相手）。入れると履歴にも足す
    public var savedPairing: PairingPayload? {
        get { secrets.getString(account: Self.padPairingAccount).flatMap(PairingPayload.decode) }
        set {
            if let p = newValue {
                secrets.setString(p.encoded(), account: Self.padPairingAccount)
                addToHistory(p)
            } else { secrets.delete(account: Self.padPairingAccount) }
        }
    }

    // MARK: つないだことのある相手（11/28 本人「これまでつなげたことあるのは履歴で出せて、そこからパッと繋げる」）

    static let padHistoryAccount = "pair.pad.history.v1"

    /// 履歴の 1 件。鍵を含むので、丸ごと Keychain に置く（画面には名前と日時だけ出す）
    public struct SavedPeer: Codable, Identifiable, Equatable {
        /// 相手の Bluetooth の印（同じ Mac なら、登録し直しても同じ）
        public var id: String
        var payload: String
        var added: Date
        public var lastConnected: Date?
        public var lastKind: String?
        /// 最後につないだ時の Mac の備えの状態（"ax=1;login=1;…"。2026-12-02 点検の改善点 1。前の版の履歴には無い）
        public var lastStatus: String?
        var pairing: PairingPayload? { PairingPayload.decode(payload) }
        public var name: String { pairing?.name ?? "（読めません）" }
        /// この iPhone だけの鍵で登録した相手か（前の版の QR で組んだ相手は false）
        public var registered: Bool { pairing?.svc != nil && pairing?.isGroup != true }
        /// 参加の QR で入った相手（Mac で「終わる」と使えなくなる）
        public var guest: Bool { pairing?.isGroup == true }
    }

    static func peerID(_ p: PairingPayload) -> String? {
        // 参加の QR（その場だけ）は、同じ Mac の登録とは別の 1 件にする
        if let s = p.svc { return s.uppercased() + (p.isGroup ? ":group" : "") }
        return p.keyData.map { PeerBLE.serviceUUID(psk: $0).uuidString.uppercased() }
    }

    /// 新しい順（最後につないだ・足した時刻）
    public var history: [SavedPeer] {
        var list = secrets.getString(account: Self.padHistoryAccount).flatMap { try? JSONDecoder().decode([SavedPeer].self, from: Data($0.utf8)) } ?? []
        // 前の版から：履歴が無くて、いまの相手だけある時は、それを 1 件目にする
        if list.isEmpty, let cur = secrets.getString(account: Self.padPairingAccount), let p = PairingPayload.decode(cur), let id = Self.peerID(p) {
            list = [SavedPeer(id: id, payload: cur, added: Date(), lastConnected: nil, lastKind: nil, lastStatus: nil)]
            saveHistory(list)
        }
        return list.sorted { ($0.lastConnected ?? $0.added) > ($1.lastConnected ?? $1.added) }
    }

    private func saveHistory(_ list: [SavedPeer]) {
        if let d = try? JSONEncoder().encode(list), let s = String(data: d, encoding: .utf8) { secrets.setString(s, account: Self.padHistoryAccount) }
    }

    /// 同じ相手（同じ印）は 1 件にまとめ、新しい鍵で上書きする
    private func addToHistory(_ p: PairingPayload) {
        guard let id = Self.peerID(p) else { return }
        var list = history
        if let i = list.firstIndex(where: { $0.id == id }) {
            list[i].payload = p.encoded()
        } else {
            list.append(SavedPeer(id: id, payload: p.encoded(), added: Date(), lastConnected: nil, lastKind: nil, lastStatus: nil))
        }
        saveHistory(list)
    }

    /// 履歴から選ぶ（次に開いた時、この相手につなぐ）
    public func select(_ id: String) {
        guard let e = history.first(where: { $0.id == id }) else { return }
        secrets.setString(e.payload, account: Self.padPairingAccount)
    }

    /// つながった時に、いまの相手の日時と線の種類を残す
    func noteConnected(kind: String) {
        guard let p = savedPairing, let id = Self.peerID(p) else { return }
        var list = history
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].lastConnected = Date(); list[i].lastKind = kind
        saveHistory(list)
    }

    /// Mac から届いた備えの状態を、いまの相手の履歴に残す（ホームの「備え」の行に出す）
    func noteStatus(_ raw: String) {
        guard let p = savedPairing, let id = Self.peerID(p) else { return }
        var list = history
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].lastStatus != raw else { return }
        list[i].lastStatus = raw
        saveHistory(list)
    }

    /// 履歴から消す（鍵もこの iPhone から消える。いまの相手なら、いまの相手も外す）
    public func removeFromHistory(_ id: String) {
        saveHistory(history.filter { $0.id != id })
        if let p = savedPairing, Self.peerID(p) == id { secrets.delete(account: Self.padPairingAccount) }
    }
}

/// 2 台の間の取り決めの言葉（`PeerMessage.command`）
public enum PeerCommand {
    /// トラックパッド役が「この線を使う」と画面役に言う（勝った 1 本にだけ送る）
    public static let use = "use"
}

/// アプリごとの呼び名（各アプリが起動の時に決める）
public enum PadBrand {
    /// 画面に出すアプリの名前
    nonisolated(unsafe) public static var appName = "Team Trackpad"
    /// つなぐ相手の呼び名
    nonisolated(unsafe) public static var peerWord = "Mac"
    /// 相手に名乗る名前（Team Trackpad は本人が決めた名前＝ほかの人の画面の印に出る）
    nonisolated(unsafe) public static var helloName: @MainActor () -> String = { PadModel.deviceShortName() }
    /// つないだ相手から、このアプリの知らない知らせ（PeerMessage.command）が来た時に呼ばれる（アプリが足した知らせを受けるため。
    /// 2 つ目の引数は、いま覚えている相手の置き場）
    nonisolated(unsafe) public static var onPeerCommand: (@MainActor (String, PairStore) -> Void)?
    /// Mac に登録している途中で、知らない知らせが来た時に呼ばれる。付け足しの値を書き込める（組の「付け足しの欄」になる）。
    /// true を返すと、その知らせで登録を終える（false なら、続きの知らせ pair-end を待つ）
    nonisolated(unsafe) public static var onRegistrationCommand: (@MainActor (String, inout [String: String]) -> Bool)?
    /// この iPhone の印（入れ直すまで同じ。同じ名前の iPhone を Mac が見分けるため。鍵ではない）
    @MainActor public static var installID: String {
        let k = "pad_install_id"
        if let v = UserDefaults.standard.string(forKey: k) { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: k)
        return v
    }
}

/// 何人かで 1 台の Mac を使う時の、自分の番（Team Trackpad の受け手が知らせる）
enum PadFloor: Equatable {
    /// 自分だけ（印は出ない）
    case alone
    /// 自分が本物のポインタを動かしている
    case you
    /// ほかの人が動かしている（自分の指は印だけを動かす。クリックか文字で番をもらう）
    case other(String)
}

/// トラックパッド役：画面役へつなぎ、指とキーの知らせを送る。切れたら、自分で止めるまでつなぎ直し続ける
@MainActor
public final class PadRole: ObservableObject {
    @Published private(set) var floor: PadFloor = .alone
    /// 自分の印の色（"#RRGGBB"。何人かで使う時だけ届く）
    @Published private(set) var myColor: String?
    /// 番をもらえなかった・外された時の一言（数秒で消す）
    @Published private(set) var busyNote: String?
    private var busyToken = 0
    /// 外された時の一言（線が切れた時に、こちらを出す）
    private var kickedNote: String?
    enum Phase: Equatable { case idle, connecting, connected, reconnecting(String), failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var remote: (status: String, width: Int, height: Int)? = nil
    @Published private(set) var peerName = ""
    /// Mac の受け手の備えの状態（"ax=1;login=1;ver=0.2.0"。Mac の時だけ）
    @Published private(set) var macStatus: [String: String] = [:]
    /// いまの線の運び手（"wifi"・"ble"）
    @Published private(set) var linkKind = ""
    /// 相手ができること（Mac の受け手は "timed1"＝時刻つきの動きを均して流し、慣性も出す）。17e の画面役は何も言わない
    @Published private(set) var peerCaps: Set<String> = []
    /// 画面役から届いた、つないだ Mac のトラックパッドの設定（前に届いた物を覚えておく）
    @Published private(set) var profile: TrackpadProfile = {
        guard let d = UserDefaults.standard.data(forKey: PadRole.profileKey),
              let p = try? JSONDecoder().decode(TrackpadProfile.self, from: d) else { return TrackpadProfile() }
        return p
    }()
    nonisolated static let profileKey = "ctl_pad_trackpad"

    let store: PairStore
    private var conn: PeerConnection?
    private var browser: PeerBrowser?
    private var bonjour: [NWEndpoint] = []
    private var pingTimer: Timer?
    private var pingID = 0
    /// 往復の時間を測る（送った時刻・測った値）。10 秒ごとに記録へまとめる
    private var pingSent: [Int: CFTimeInterval] = [:]
    private var useTicks = 0
    private var rtts: [Double] = []
    private var rttReported = CACurrentMediaTime()
    /// 本人が「つなぐ」を押してから、「切る」か画面を閉じるまで true（その間は切れてもつなぎ直す）
    private var wantConnected = false
    private var dialToken = 0
    private var retries = 0
    /// 一度でもつながった（その後に見つからない時は、あきらめずに探し続ける＝画面役を後から起こしてもつながる）
    private var everConnected = false
    /// 「つなぐ」を押した時刻。初めの 45 秒は、見つからなくても自動で探し直す（2026-12-02 点検の改善点 4：
    /// Mac の起動の直後など、受け手がまだ待っていない時に、1 回で赤い文を出して止まっていた）
    private var connectStarted = Date()
    static let firstSearchWindow: TimeInterval = 45
    /// 初めの探しの何回目か（画面に出す。0 は 1 回目）
    @Published private(set) var searchAttempt = 0
    /// 画面役から最後に何か届いた時刻（画面役は 1 秒ごとに状態を送る）
    private var lastHeard = Date()

    public init(store: PairStore) { self.store = store }

    var hasPairing: Bool { store.savedPairing != nil }
    /// 指の面を出しておく間（つながっている・つなぎ直している）
    /// 撮影用の見本（-KN_MOCK 1 -KN_ROUTE pad の時だけ）：つながって、自分の番の状態にする。どこにもつながない
    func showcase() {
        peerName = tr("会議室の Mac", "Meeting Room Mac")
        linkKind = "ble"
        myColor = GroupCommand.colors.first
        floor = .you
        phase = .connected
        // -KN_MOCK_MACSTATUS "ax=1;login=0;lock=1;apps=1"：Mac の備えの注意の帯の見本
        if let raw = UserDefaults.standard.string(forKey: "KN_MOCK_MACSTATUS") {
            var d: [String: String] = [:]
            for kv in raw.split(separator: ";") {
                let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                if p.count == 2 { d[p[0]] = p[1] }
            }
            macStatus = d
        }
    }

    var showsSurface: Bool {
        switch phase { case .connected, .reconnecting: return true; default: return false }
    }

    func remember(_ p: PairingPayload) { store.savedPairing = p }
    func forget() {
        disconnect()
        if let p = store.savedPairing, let id = PairStore.peerID(p) { store.removeFromHistory(id) } else { store.savedPairing = nil }
    }

    func connect() {
        Diag.opened("pad-connect")
        wantConnected = true
        retries = 0
        searchAttempt = 0
        connectStarted = Date()
        kickedNote = nil
        dial()
    }

    private func dial() {
        guard let p = store.savedPairing, let key = p.keyData else { wantConnected = false; phase = .failed(tr("先に\(PadBrand.peerWord)の QR を読んでください", "Scan the \(PadBrand.peerWord) QR code first")); return }
        tearDown()
        if case .reconnecting = phase {} else { phase = .connecting }
        peerName = p.name
        dialToken += 1
        let token = dialToken
        // Bonjour で見つかった相手を少し待ってから、住所＋番号と一緒に競争させる
        let b = PeerBrowser()
        b.onResults = { [weak self] list in
            let eps = list.filter { $0.name == p.name }.map(\.endpoint)
            Task { @MainActor in self?.bonjour = eps }
        }
        browser = b
        b.start()
        Task {
            // Bluetooth を先に試す（設定で切れる）。Wi-Fi の省電力の眠りが無いので、指の知らせの遅れのばらつきが小さい見込み
            if UserDefaults.standard.object(forKey: PadPref.preferBluetooth) as? Bool ?? true {
                let t0 = CACurrentMediaTime()
                // 11/27 本人「はじめから Bluetooth 接続に」：4 秒では、起こしたばかりの画面役の広告が見える前に Wi-Fi へ流れた。8 秒待つ
                let bpc = await PeerDial.connectBLE(psk: key, label: p.name, service: p.svc.map { CBUUID(string: $0) }, timeout: 8)
                Diag.log(String(format: "pad ble dial %@ in %.2fs", bpc == nil ? "failed" : "ok", CACurrentMediaTime() - t0))
                guard token == self.dialToken, self.wantConnected else { bpc?.cancel(); return }
                if let bpc { self.browser?.stop(); self.browser = nil; self.adopt(bpc); return }
            } else {
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            guard token == self.dialToken, self.wantConnected else { return }
            var eps = self.bonjour
            for a in p.addresses {
                if let port = NWEndpoint.Port(rawValue: UInt16(clamping: p.port)) { eps.append(.hostPort(host: NWEndpoint.Host(a), port: port)) }
            }
            let pc = await PeerDial.connect(psk: key, label: p.name, endpoints: eps)
            guard token == self.dialToken, self.wantConnected else { pc?.cancel(); return }
            self.browser?.stop(); self.browser = nil
            guard let pc else {
                let w = PadBrand.peerWord
                let notFound = tr("\(w)が見つかりません", "\(w) not found")
                if case .reconnecting = self.phase { self.scheduleRetry(notFound) }
                else if self.everConnected { self.phase = .reconnecting(notFound); self.scheduleRetry(notFound) }
                else if Date().timeIntervalSince(self.connectStarted) < Self.firstSearchWindow {
                    // 初めの 45 秒は、赤い文を出さずに探し直す
                    self.searchAttempt += 1
                    Diag.log("pad first search retry \(self.searchAttempt)")
                    let token = self.dialToken
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard self.wantConnected, token == self.dialToken else { return }
                        self.dial()
                    }
                }
                else if p.isGroup { self.wantConnected = false; self.phase = .failed(tr("Mac が見つかりません。Mac のそばで、Bluetooth が入か確かめてください。Mac で「みんなで使う」を終えた後は、新しい参加の QR を読んでください", "Can't find your Mac. Stay close to it and check that Bluetooth is on. If \"Use together\" has ended on the Mac, scan a new join QR code.")) }
                else { self.wantConnected = false; self.phase = .failed(tr("\(w)が見つかりません。\(w)で \(PadBrand.appName) が動いているか、Bluetooth が入か、同じ Wi-Fi（または Tailscale）か確かめてください。初めての時は「ローカルネットワーク」の許可の後に、もう一度「つなぐ」を押してください", "\(w) not found. Check that \(PadBrand.appName) is running on \(w), that Bluetooth is on, and that you're on the same Wi-Fi (or Tailscale). The first time, allow \"Local Network\", then tap \"Connect\" again.")) }
                return
            }
            self.adopt(pc)
        }
    }

    private func adopt(_ pc: PeerConnection) {
        conn = pc
        linkKind = pc.kind
        peerCaps = []
        Diag.log("pad link adopt kind=\(pc.kind)")
        phase = .connected
        store.noteConnected(kind: pc.kind)
        everConnected = true
        retries = 0
        lastHeard = Date()
        pc.onMessage = { [weak self] m in
            Task { @MainActor in
                guard let self else { return }
                self.lastHeard = Date()
                if case .pong(let id) = m, let t = self.pingSent.removeValue(forKey: id) { self.noteRTT(CACurrentMediaTime() - t) }
                if case let .state(w, h, s, _, _, _) = m { self.remote = (s, w, h) }
                if case .command(let c) = m, let caps = PeerCaps.parse(c), caps != self.peerCaps {
                    self.peerCaps = caps
                    Diag.log("pad peer caps \(caps.sorted().joined(separator: ","))")
                }
                if case .command(let c) = m, c.hasPrefix(PairingCommand.statusPrefix) {
                    var d: [String: String] = [:]
                    for kv in c.dropFirst(PairingCommand.statusPrefix.count).split(separator: ";") {
                        let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                        if p.count == 2 { d[p[0]] = p[1] }
                    }
                    if d != self.macStatus {
                        let raw = String(c.dropFirst(PairingCommand.statusPrefix.count))
                        self.store.noteStatus(raw)
                        // 備えの状態と、画面に出す注意（欄の名前だけ。中身の文は書かない）
                        Diag.log("pad macstatus \(raw) issues=\(MacReadiness(d).issues(guest: self.isGuest).map(\.id).joined(separator: ","))")
                    }
                    self.macStatus = d
                }
                // アプリが足した知らせ（Control の直接の線の鍵が作り直された時など）は、アプリの受け口へ渡す
                if case .command(let c) = m { PadBrand.onPeerCommand?(c, self.store) }
                if case .command(let c) = m { self.groupCommand(c) }
                if case .command(let c) = m, let p = TrackpadProfile.fromCommand(c), p != self.profile {
                    self.profile = p
                    if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: Self.profileKey) }
                }
            }
        }
        pc.onState = { [weak self, weak pc] st in
            Task { @MainActor in
                guard let self, let pc, pc === self.conn else { return }
                switch st {
                case .closed: self.lost(tr("\(PadBrand.peerWord)との線が切れました", "Lost connection to \(PadBrand.peerWord)"))
                case .failed(let m): self.lost(tr("切れました（\(m)）", "Disconnected (\(m))"))
                case .waiting(let m): self.phase = .reconnecting(tr("経路を待っています（\(m)）", "Waiting for a network path (\(m))"))
                default: break
                }
            }
        }
        pc.send(.hello(name: PadBrand.helloName(), role: "pad", version: 2))
        // 「使う」の前に、この iPhone の印を名乗る（何人かで使う時、つなぎ直しても同じ人＝同じ色のまま）
        pc.send(.command(GroupCommand.mePrefix + PadBrand.installID))
        pc.send(.command(PeerCommand.use))
        useTicks = 0
        if pc.kind != "ble" { scheduleBLEUpgrade() }
        pingTimer?.invalidate()
        // 0.2 秒ごとに小さな確かめを送る。往復の時間を測るのと、iPhone の Wi-Fi が省電力で眠って指の知らせを溜めるのを防ぐため
        // （眠った Wi-Fi は、次に起きるまで 0.1〜0.3 秒ほど届かない＝動き始めがかくつく。11/27 本人「かくつき」）
        pingTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let c = self.conn else { return }
                // 6 秒なにも届かなければ、線が死んでいると見てつなぎ直す（Wi-Fi の切り替わりなど）
                if Date().timeIntervalSince(self.lastHeard) > 6 { self.lost(tr("\(PadBrand.peerWord)から返事がありません", "No response from \(PadBrand.peerWord)")); return }
                // 「使う」が届かなかった時の取り直し（11/27 15:12 の 3 回目のつなぎで、Air が「使う」を受けておらず、
                // なめらか・ズームが効かない古い形のまま動いた）。相手ができることが 1 秒来なければ、1 秒ごとに 5 回まで送り直す
                self.useTicks += 1
                if self.peerCaps.isEmpty, self.useTicks % 5 == 0, self.useTicks <= 25 {
                    Diag.log("pad resend use (no caps yet)")
                    c.send(.command(PeerCommand.use))
                }
                self.pingID += 1
                self.pingSent[self.pingID] = CACurrentMediaTime()
                if self.pingSent.count > 100 { self.pingSent = self.pingSent.filter { $0.key > self.pingID - 50 } }
                c.send(.ping(id: self.pingID))
            }
        }
    }

    /// Wi-Fi でつながった時、裏で Bluetooth を 8 秒ごとに試し、つながったら乗り換える
    /// （初めての許可の間に 4 秒を過ぎて Wi-Fi になった時など。11/27 05:1x の記録で SE が Wi-Fi のままだった）
    private func scheduleBLEUpgrade() {
        guard UserDefaults.standard.object(forKey: PadPref.preferBluetooth) as? Bool ?? true else { return }
        let token = dialToken
        Task {
            // 回数の上限なし（Wi-Fi のままの間はずっと、8 秒ごとに Bluetooth を試す）
            while true {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard token == self.dialToken, self.wantConnected, let old = self.conn, old.kind != "ble",
                      let saved = self.store.savedPairing, let key = saved.keyData else { return }
                let bpc = await PeerDial.connectBLE(psk: key, label: self.peerName, service: saved.svc.map { CBUUID(string: $0) }, timeout: 6)
                Diag.log("pad ble upgrade \(bpc == nil ? "failed" : "ok")")
                guard let bpc else { continue }
                guard token == self.dialToken, self.wantConnected, self.conn === old else { bpc.cancel(); return }
                self.adopt(bpc)   // 「使う」を送る＝画面役が乗り換える
                old.cancel()
                return
            }
        }
    }

    /// 何人かで使う時の知らせ（番・色・断り）
    private func groupCommand(_ c: String) {
        if c == GroupCommand.floorYou { floor = .you; return }
        if c.hasPrefix(GroupCommand.floorPrefix) {
            let n = String(c.dropFirst(GroupCommand.floorPrefix.count))
            floor = n.isEmpty ? .alone : .other(n == "-" ? tr("だれか", "Someone") : n)
            return
        }
        if c.hasPrefix(GroupCommand.colorPrefix) { myColor = String(c.dropFirst(GroupCommand.colorPrefix.count)); return }
        if c.hasPrefix(GroupCommand.refusedPrefix) {
            // 外された・いっぱい：一言を出し、つなぎ直さない
            let n = String(c.dropFirst(GroupCommand.refusedPrefix.count))
            showBusy(n)
            wantConnected = false
            kickedNote = n
            return
        }
        if c.hasPrefix(GroupCommand.busyPrefix) {
            let n = String(c.dropFirst(GroupCommand.busyPrefix.count))
            showBusy(tr("いまは \(n) が操作中です。手を止めるとクリックで代われます", "\(n) is in control right now. Click when they pause to take over."))
        }
    }

    private func showBusy(_ text: String) {
        busyNote = text
        busyToken += 1
        let t = busyToken
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); if t == self.busyToken { self.busyNote = nil } }
    }

    private func lost(_ why: String) {
        let why = kickedNote ?? why
        kickedNote = nil
        tearDown()
        if wantConnected { phase = .reconnecting(why); scheduleRetry(why) } else { phase = .failed(why) }
    }

    private func noteRTT(_ v: Double) {
        rtts.append(v * 1000)
        let now = CACurrentMediaTime()
        guard now - rttReported >= 10, !rtts.isEmpty else { return }
        let r = rtts.sorted()
        func q(_ f: Double) -> Double { r[min(r.count - 1, Int(Double(r.count) * f))] }
        Diag.log(String(format: "link rtt kind=\(linkKind) n=%d min=%.0f med=%.0f p90=%.0f max=%.0f ms", r.count, r.first!, q(0.5), q(0.9), r.last!))
        rtts = []; rttReported = now
    }

    private func scheduleRetry(_ why: String) {
        retries += 1
        phase = .reconnecting(tr("\(why)・つなぎ直しています（\(retries) 回目）", "\(why) · Reconnecting (attempt \(retries))"))
        let delay = min(5.0, 0.5 * Double(retries))
        let token = dialToken
        Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard self.wantConnected, token == self.dialToken else { return }
            self.dial()
        }
    }

    /// Mac の「ログインした時に開く」を入にしてもらう（登録した Mac だけ。Mac が入にすると、状態が 1 秒以内に届き直す）
    func askMacLoginOn() {
        Diag.log("pad ask mac login on")
        conn?.send(.command(PairingCommand.setLogin))
    }

    /// 参加の QR で入った相手か（その Mac の備えは、持ち主の物なので口を出さない）
    var isGuest: Bool { store.savedPairing?.isGroup == true }

    func send(_ ms: [PeerMessage]) {
        guard let c = conn else { return }
        for m in ms { c.send(m) }
    }

    private func tearDown() {
        pingTimer?.invalidate(); pingTimer = nil
        browser?.stop(); browser = nil
        let c = conn
        conn = nil
        c?.cancel()
        remote = nil
        floor = .alone
    }

    /// 本人が切る・画面を閉じる（つなぎ直さない）
    func disconnect() {
        wantConnected = false
        dialToken += 1
        tearDown()
        phase = .idle
    }
}

extension PairStore.SavedPeer {
    /// 履歴の 1 行に出す「最後につないだ日時・線の種類」（まだつないでいなければ、足した日時）
    public var whenText: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M/d HH:mm"
        let kind = lastKind == "ble" ? "Bluetooth" : (lastKind == nil ? "" : "Wi-Fi")
        if let t = lastConnected { return tr("最後につないだ \(f.string(from: t))", "Last connected \(f.string(from: t))") + (kind.isEmpty ? "" : "・\(kind)") }
        return tr("まだつないでいません（足した \(f.string(from: added))）", "Not connected yet (added \(f.string(from: added)))")
    }
}
#endif
