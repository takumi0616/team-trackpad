import Foundation
import CoreBluetooth
import Crypto

/// 2 台を Bluetooth LE でつなぐ運び手（11/27 本人「Bluetooth を作る」。Wi-Fi の省電力の眠りで出る、かくつきを避けるため）。
///
/// - 画面役＝周辺機（CBPeripheralManager）。合言葉から作った印（サービスの UUID）を出して待つ。
/// - トラックパッド役＝中心（CBCentralManager）。同じ印を探してつなぐ。
/// - 印は合言葉の SHA-256 の頭（合言葉そのものは出さない）。合言葉を作り直すと印も変わる。
/// - 運ぶのはバイトだけ。暗号・合言葉の確かめは上の `PeerConnection` が Wi-Fi の時と同じにする。
/// - トラックパッド役→画面役は「返事なしの書き込み」、画面役→トラックパッド役は「知らせ（notify）」。
///   1 回で送れる長さに切り、詰まったら待って順に流す（BLE の線は順番どおり・落とさない）
public enum PeerBLE {
    /// 試しの記録へ 1 行（画面の側が Diag へつなぐ。住所・合言葉は書かない）
    nonisolated(unsafe) public static var log: ((String) -> Void)?
    /// トラックパッド役 → 画面役（返事なしの書き込み）
    public static let toScreenUUID = CBUUID(string: "8F1C2D3E-4A5B-4C6D-9E7F-10A2B3C4D5E1")
    /// 画面役 → トラックパッド役（notify）
    public static let toPadUUID = CBUUID(string: "8F1C2D3E-4A5B-4C6D-9E7F-10A2B3C4D5E2")

    /// 合言葉ごとのサービスの印（UUID v4 の形にした SHA-256 の頭 16 バイト）
    public static func serviceUUID(psk: Data) -> CBUUID {
        var h = SHA256()
        h.update(data: Data("control-ble-v1".utf8))
        h.update(data: psk)
        var b = Array(h.finalize().prefix(16))
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        return CBUUID(data: Data(b))
    }

    /// 送る塊を、1 回の長さ（max）ごとに切る
    static func chunks(_ d: Data, max: Int) -> [Data] {
        let m = Swift.max(20, max)
        var out: [Data] = []
        var i = d.startIndex
        while i < d.endIndex {
            let j = d.index(i, offsetBy: m, limitedBy: d.endIndex) ?? d.endIndex
            out.append(Data(d[i..<j]))
            i = j
        }
        return out
    }
}

// MARK: - 画面役（周辺機）

/// 画面役が Bluetooth で待つ。トラックパッド役が知らせを受け始めたら、その相手 1 台ごとに `PeerConnection` を作って渡す
public final class BLEListener: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    public var onConnection: ((PeerConnection) -> Void)?
    public var onState: ((String) -> Void)?

    private let keys: () -> [PeerKey]
    private let name: String
    private let service: CBUUID
    private let queue = DispatchQueue(label: "peer.ble.screen")
    private var pm: CBPeripheralManager?
    private var toPad: CBMutableCharacteristic?
    private var links: [UUID: BLEPeripheralLink] = [:]
    /// 相手の線を作る前に届いた書き込み（知らせの受け始めより先に来た時の取りこぼし防ぎ）
    private var early: [UUID: [Data]] = [:]
    private var stopped = false
    /// 同じ Mac で、ほかの受け手（Control と Team Trackpad）も Bluetooth で名乗っている時の、自分の番（0 か 1）。nil＝ずっと名乗る。
    /// 2026-11-29：2 つ同時に名乗ると、広告の枠（31 バイト）に 128 bit の印が 2 つ入らず、後から開いた方が SE から見つからなかった
    /// （Control の受け手を止めると、すぐ見つかって登録できた）。それで、両方が動いている間は 1.5 秒ずつ交代で名乗る。
    /// つながった線は名乗りを止めても切れない（名乗りは見つけてもらうためだけ）。
    public var advertiseSlot: (() -> Int?)?
    public static let slotLength = 1.5
    private var serviceReady = false
    private var advertising = false
    private var slotTimer: DispatchSourceTimer?

    public convenience init(psk: Data, name: String) {
        self.init(service: PeerBLE.serviceUUID(psk: psk), keys: { [PeerKey(id: "", key: psk)] }, name: name)
    }

    /// Mac の受け手：印は Mac ごとに固定（鍵を作り直しても変わらない）・鍵は登録した iPhone ごと（線が来るたびに読む）
    public init(service: CBUUID, keys: @escaping () -> [PeerKey], name: String) {
        self.keys = keys; self.name = name; self.service = service
        super.init()
    }

    public func start() {
        queue.async {
            self.stopped = false
            if self.pm == nil { self.pm = CBPeripheralManager(delegate: self, queue: self.queue, options: nil) }
            else { self.setUp() }
        }
    }

    public func stop() {
        queue.async {
            self.stopped = true
            self.slotTimer?.cancel(); self.slotTimer = nil
            self.serviceReady = false; self.advertising = false
            self.pm?.stopAdvertising()
            self.pm?.removeAllServices()
            let ls = Array(self.links.values)
            self.links = [:]; self.early = [:]
            ls.forEach { $0.remoteClosed() }
        }
    }

    private func setUp() {
        guard let pm, pm.state == .poweredOn, !stopped else { return }
        serviceReady = false; advertising = false
        pm.stopAdvertising()
        pm.removeAllServices()
        let toScreen = CBMutableCharacteristic(type: PeerBLE.toScreenUUID, properties: [.writeWithoutResponse],
                                               value: nil, permissions: [.writeable])
        let toPad = CBMutableCharacteristic(type: PeerBLE.toPadUUID, properties: [.notify], value: nil, permissions: [.readable])
        let s = CBMutableService(type: service, primary: true)
        s.characteristics = [toScreen, toPad]
        self.toPad = toPad
        pm.add(s)
    }

    public func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        PeerBLE.log?("ble screen state=\(p.state.rawValue)")
        switch p.state {
        case .poweredOn: setUp()
        #if os(macOS)
        // Mac の受け手（Control・Team Trackpad）は、iPhone の指を Bluetooth でだけ受ける（Wi-Fi では待たない）ので、入れてもらう文にする（2026-12-04 点検 6）
        case .poweredOff: onState?(tr("Bluetooth が切です。Bluetooth を入にしてください（システム設定 › Bluetooth）", "Bluetooth is off. Turn on Bluetooth (System Settings › Bluetooth)"))
        case .unauthorized: onState?(tr("Bluetooth の許可がありません。入にしてください（システム設定 › プライバシーとセキュリティ › Bluetooth）", "Bluetooth permission is missing. Turn it on (System Settings › Privacy & Security › Bluetooth)"))
        #else
        case .poweredOff: onState?(tr("Bluetooth が切です（Wi-Fi で待ちます）", "Bluetooth is off (waiting on Wi-Fi)"))
        case .unauthorized: onState?(tr("Bluetooth の許可がありません（設定 → このアプリ → Bluetooth。Wi-Fi で待ちます）", "Bluetooth permission is missing (Settings → this app → Bluetooth). Waiting on Wi-Fi"))
        #endif
        case .unsupported: onState?(tr("この端末は Bluetooth LE を使えません", "This device can't use Bluetooth LE"))
        default: break
        }
        if p.state != .poweredOn {
            serviceReady = false; advertising = false
            let ls = Array(links.values)
            links = [:]; early = [:]
            ls.forEach { $0.remoteClosed() }
        }
    }

    public func peripheralManager(_ p: CBPeripheralManager, didAdd s: CBService, error: Error?) {
        if let error { onState?(tr("Bluetooth の準備に失敗：\(error.localizedDescription)", "Bluetooth setup failed: \(error.localizedDescription)")); return }
        guard !stopped else { return }
        serviceReady = true
        advertising = false
        updateAdvertising()
        if advertiseSlot != nil, slotTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.updateAdvertising() }
            t.resume()
            slotTimer = t
        }
    }

    /// 自分の番なら名乗り、番でなければ名乗りを止める（queue の上で呼ぶ）
    private func updateAdvertising() {
        guard let pm, serviceReady, !stopped, pm.state == .poweredOn else { return }
        var want = true
        if let mine = advertiseSlot?() {
            let slot = Int(Date().timeIntervalSince1970 / Self.slotLength) % 2
            want = slot == mine
        }
        if want, !advertising {
            pm.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [service]])
            advertising = true
        } else if !want, advertising {
            pm.stopAdvertising()
            advertising = false
        }
    }

    public func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
        if let error { onState?(tr("Bluetooth で待てません：\(error.localizedDescription)", "Can't listen over Bluetooth: \(error.localizedDescription)")) }
        else { onState?(tr("Bluetooth でも待っています", "Also listening over Bluetooth")) }
    }

    public func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        guard c.uuid == PeerBLE.toPadUUID, let toPad, !stopped else { return }
        PeerBLE.log?("ble screen subscribed mtu=\(central.maximumUpdateValueLength)")
        links[central.identifier]?.remoteClosed()
        p.setDesiredConnectionLatency(.low, for: central)
        let link = BLEPeripheralLink(central: central, characteristic: toPad, manager: p, queue: queue)
        link.onCancel = { [weak self, weak link] in
            guard let self, let link, self.links[central.identifier] === link else { return }
            self.links[central.identifier] = nil
        }
        links[central.identifier] = link
        let pc = PeerConnection(transport: link, keys: keys, isInitiator: false, label: name)
        onConnection?(pc)
        if let pending = early.removeValue(forKey: central.identifier) { pending.forEach { link.deliver($0) } }
    }

    public func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        guard c.uuid == PeerBLE.toPadUUID else { return }
        links.removeValue(forKey: central.identifier)?.remoteClosed()
        early[central.identifier] = nil
    }

    public func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests where r.characteristic.uuid == PeerBLE.toScreenUUID {
            guard let v = r.value, !v.isEmpty else { continue }
            if let l = links[r.central.identifier] { l.deliver(v) }
            else if early[r.central.identifier, default: []].count < 64 { early[r.central.identifier, default: []].append(v) }
        }
    }

    public func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) {
        links.values.forEach { $0.flush() }
    }
}

/// 画面役から見た、トラックパッド役 1 台との線（知らせで送る・書き込みで受ける）
final class BLEPeripheralLink: PeerTransport, @unchecked Sendable {
    var stateHandler: ((PeerTransportState) -> Void)?
    var dataHandler: ((Data) -> Void)?
    let kind = "ble"
    var onCancel: (() -> Void)?

    private let central: CBCentral
    private let characteristic: CBMutableCharacteristic
    private weak var manager: CBPeripheralManager?
    private let queue: DispatchQueue   // 周辺機の待ち行列（CoreBluetooth はここからだけ触る）
    private var pending: [Data] = []
    private var started = false
    private var closed = false
    private var inbox: [Data] = []

    init(central: CBCentral, characteristic: CBMutableCharacteristic, manager: CBPeripheralManager, queue: DispatchQueue) {
        self.central = central; self.characteristic = characteristic; self.manager = manager; self.queue = queue
    }

    func start(queue _: DispatchQueue) {
        queue.async {
            guard !self.closed else { return }
            self.started = true
            self.stateHandler?(.ready)
            let early = self.inbox; self.inbox = []
            early.forEach { self.dataHandler?($0) }
        }
    }

    /// 周辺機の待ち行列から呼ぶ
    func deliver(_ d: Data) {
        guard !closed else { return }
        if started { dataHandler?(d) } else if inbox.count < 64 { inbox.append(d) }
    }

    func send(_ d: Data) {
        queue.async {
            guard !self.closed else { return }
            self.pending += PeerBLE.chunks(d, max: self.central.maximumUpdateValueLength)
            self.flush()
        }
    }

    /// 周辺機の待ち行列から呼ぶ。送れるだけ送り、詰まったら `peripheralManagerIsReady` を待つ
    func flush() {
        guard let m = manager, !closed else { return }
        while let first = pending.first {
            guard m.updateValue(first, for: characteristic, onSubscribedCentrals: [central]) else { return }
            pending.removeFirst()
        }
    }

    /// 相手が離れた・Bluetooth が切れた
    func remoteClosed() {
        guard !closed else { return }
        closed = true
        pending = []
        stateHandler?(.closed)
    }

    /// こちらから閉じる（周辺機からは相手を切れないので、捨てるだけ。相手は返事が来ないのを見てつなぎ直す）
    func cancel() {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.pending = []
            self.onCancel?()
        }
    }
}

// MARK: - トラックパッド役（中心）

/// iPhone の Bluetooth が使えない理由（2026-12-04 点検の改善点 2：切・許可なしが画面で分からなかった）
public enum BLEUnavailable: String, Sendable { case off, unauthorized, unsupported }

/// Bluetooth の中心（CBCentralManager）は 1 つだけ作って使い回す（2026-12-04 点検の改善点 2・4：試すたびに作っていたので、
/// Bluetooth が切の時はシステムの知らせが何度も出て、つながらなかった試しの部品も残っていた）。
/// 線（BLEDialLink）ごとの知らせは、ここが周辺機の印で振り分ける。中の物は全部 queue の上で触る
final class BLECentralHub: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    static let shared = BLECentralHub()
    let queue = DispatchQueue(label: "peer.ble.central")
    private struct Weak { weak var link: BLEDialLink? }
    private var cm: CBCentralManager?
    private var links: [ObjectIdentifier: Weak] = [:]
    /// 周辺機（Mac）ごとの、いま使っている線（同じ周辺機を 2 本の線が取り合わない）
    private var owner: [UUID: Weak] = [:]
    /// 切ったが、切れた知らせがまだ来ていない周辺機（来るまでほかの線に渡さない）
    private var releasing: Set<UUID> = []
    /// 状態（許可の答え）が分かるのを待っている人
    private var waiters: [() -> Void] = []
    private var scanning: Set<CBUUID> = []

    private var live: [BLEDialLink] { links.values.compactMap(\.link) }

    func attach(_ l: BLEDialLink) {
        links = links.filter { $0.value.link != nil }
        links[ObjectIdentifier(l)] = Weak(link: l)
        if let cm { l.centralState(cm.state) }
        // システムの「Bluetooth を入に」の知らせは出さない（アプリの画面で理由と直し方を出す）
        else { cm = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
    }

    func detach(_ l: BLEDialLink) {
        links[ObjectIdentifier(l)] = nil
        rescan()
    }

    /// 状態が分かったら呼ぶ（初めての許可の画面に答えている間は、つなぐ時間を数えない）
    func whenKnown(_ f: @escaping () -> Void) {
        if let s = cm?.state, s != .unknown, s != .resetting { f() } else { waiters.append(f) }
    }

    /// 探している線の印をまとめて探す（変わった時だけ探し直す）
    func rescan() {
        guard let cm, cm.state == .poweredOn else { scanning = []; return }
        let want = Set(live.filter(\.wantsScan).map(\.service))
        guard want != scanning else { return }
        if cm.isScanning { cm.stopScan() }
        scanning = want
        if !want.isEmpty { cm.scanForPeripherals(withServices: Array(want), options: nil) }
    }

    /// 探しを始め直す（前の探しで知らせ済みの周辺機も、新しい線にもう一度知らせてもらう）
    func restartScan() { scanning = []; rescan() }

    func connect(_ p: CBPeripheral, for l: BLEDialLink) {
        owner[p.identifier] = Weak(link: l)
        cm?.connect(p, options: nil)
        rescan()
    }

    /// 線が終わった時の周辺機の後始末（つないでいたら切る）
    func release(_ p: CBPeripheral, from l: BLEDialLink?) {
        if let cur = owner[p.identifier]?.link, cur !== l { return }   // もう別の線の物
        owner[p.identifier] = nil
        guard let cm, p.state == .connected || p.state == .connecting else { return }
        let id = p.identifier
        releasing.insert(id)
        cm.cancelPeripheralConnection(p)
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.releasing.remove(id) != nil else { return }
            self.restartScan()
        }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        PeerBLE.log?("ble pad state=\(c.state.rawValue)")
        if c.state != .unknown, c.state != .resetting { let w = waiters; waiters = []; w.forEach { $0() } }
        if c.state != .poweredOn { scanning = []; releasing = [] }
        for l in live { l.centralState(c.state) }
        rescan()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        guard owner[p.identifier]?.link == nil, !releasing.contains(p.identifier) else { return }
        let adv = Set((ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) + (ad[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []))
        let waiting = live.filter(\.wantsScan)
        let pick = waiting.first { adv.contains($0.service) } ?? (adv.isEmpty && Set(waiting.map(\.service)).count == 1 ? waiting.first : nil)
        guard let l = pick else { return }
        PeerBLE.log?("ble pad found rssi=\(rssi)")
        l.found(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        owner[p.identifier]?.link?.didConnect(p)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        owner.removeValue(forKey: p.identifier)?.link?.didFailToConnect(error)
        rescan()
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if releasing.remove(p.identifier) != nil { restartScan(); return }
        owner.removeValue(forKey: p.identifier)?.link?.didDisconnect(error)
        rescan()
    }
}

/// トラックパッド役から画面役への Bluetooth の線 1 本。印（サービスの UUID）を探してつなぎ、知らせを受け始めたら ready。
/// 中心は BLECentralHub の 1 つを分け合う（2026-12-04）
public final class BLEDialLink: NSObject, PeerTransport, CBPeripheralDelegate, @unchecked Sendable {
    public var stateHandler: ((PeerTransportState) -> Void)?
    public var dataHandler: ((Data) -> Void)?
    public let kind = "ble"

    let service: CBUUID
    private let hub = BLECentralHub.shared
    private var peripheral: CBPeripheral?
    private var toScreen: CBCharacteristic?
    private var pending: [Data] = []
    private var started = false
    private var ready = false
    private var done = false
    /// Bluetooth が使えなくて終わった時に、理由を知らせる（hub の queue の上）
    var onUnavailable: ((BLEUnavailable) -> Void)?

    public init(psk: Data, service: CBUUID? = nil) {
        self.service = service ?? PeerBLE.serviceUUID(psk: psk)
        super.init()
    }

    deinit {
        // 後始末をせずに捨てられた時も、つないだままにしない（別の線の物になっていれば触らない）
        if let p = peripheral { let hub = self.hub; hub.queue.async { hub.release(p, from: nil) } }
    }

    /// 探している途中か（hub が探す印を決める）
    var wantsScan: Bool { started && !done && peripheral == nil }

    public func start(queue _: DispatchQueue) {
        hub.queue.async {
            guard !self.done else { return }
            self.started = true
            self.hub.attach(self)
        }
    }

    private func fail(_ why: String) {
        guard !done else { return }
        PeerBLE.log?("ble pad fail \(why)")
        done = true
        stateHandler?(.failed(why))
        tearDown()
    }

    private func tearDown() {
        if let p = peripheral { hub.release(p, from: self) }
        peripheral = nil; toScreen = nil; pending = []
        hub.detach(self)
    }

    private func unavailable(_ r: BLEUnavailable, _ why: String) {
        guard !done else { return }
        onUnavailable?(r)
        fail(why)
    }

    // ---- hub から（hub の queue の上）
    func centralState(_ s: CBManagerState) {
        guard !done else { return }
        switch s {
        case .poweredOn: if peripheral == nil { hub.restartScan() }
        case .poweredOff: unavailable(.off, tr("Bluetooth が切です", "Bluetooth is off"))
        case .unauthorized: unavailable(.unauthorized, tr("Bluetooth の許可がありません", "Bluetooth permission is missing"))
        case .unsupported: unavailable(.unsupported, tr("Bluetooth LE を使えません", "Bluetooth LE isn't available"))
        default: break
        }
    }

    func found(_ p: CBPeripheral) {
        guard !done, peripheral == nil else { return }
        peripheral = p
        p.delegate = self
        hub.connect(p, for: self)
    }

    func didConnect(_ p: CBPeripheral) {
        guard !done else { return }
        PeerBLE.log?("ble pad connected")
        p.discoverServices([service])
    }

    func didFailToConnect(_ error: Error?) {
        peripheral = nil   // hub はもう手放している
        fail(tr("Bluetooth でつなげません（\(error?.localizedDescription ?? "?")）", "Can't connect over Bluetooth (\(error?.localizedDescription ?? "?"))"))
    }

    func didDisconnect(_ error: Error?) {
        guard !done else { return }
        PeerBLE.log?("ble pad disconnected \(error?.localizedDescription ?? "")")
        done = true
        peripheral = nil; toScreen = nil; pending = []
        stateHandler?(.closed)
        hub.detach(self)
    }

    // ---- 周辺機の知らせ（hub の queue の上）
    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard !done else { return }
        guard let s = p.services?.first(where: { $0.uuid == service }) else { fail(tr("画面役の Bluetooth の口がありません", "The other device has no Bluetooth service")); return }
        p.discoverCharacteristics([PeerBLE.toScreenUUID, PeerBLE.toPadUUID], for: s)
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard !done else { return }
        let cs = s.characteristics ?? []
        guard let w = cs.first(where: { $0.uuid == PeerBLE.toScreenUUID }),
              let n = cs.first(where: { $0.uuid == PeerBLE.toPadUUID }) else { fail(tr("画面役の Bluetooth の口がありません", "The other device has no Bluetooth service")); return }
        toScreen = w
        p.setNotifyValue(true, for: n)
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard !done, c.uuid == PeerBLE.toPadUUID else { return }
        if let error { fail(tr("Bluetooth の知らせを受けられません（\(error.localizedDescription)）", "Can't receive Bluetooth updates (\(error.localizedDescription))")); return }
        guard c.isNotifying, !ready else { return }
        ready = true
        PeerBLE.log?("ble pad notify on mtu=\(p.maximumWriteValueLength(for: .withoutResponse))")
        stateHandler?(.ready)
        flush()
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard !done, c.uuid == PeerBLE.toPadUUID, let v = c.value, !v.isEmpty else { return }
        dataHandler?(v)
    }

    public func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { flush() }

    /// PeerConnection の待ち行列から呼ばれる（中の物は hub の queue で触る）
    public func send(_ d: Data) {
        hub.queue.async {
            guard !self.done, let p = self.peripheral else { return }
            self.pending += PeerBLE.chunks(d, max: p.maximumWriteValueLength(for: .withoutResponse))
            self.flush()
        }
    }

    private func flush() {
        guard ready, !done, let p = peripheral, let w = toScreen else { return }
        while let first = pending.first, p.canSendWriteWithoutResponse {
            p.writeValue(first, for: w, type: .withoutResponse)
            pending.removeFirst()
        }
    }

    public func cancel() {
        hub.queue.async {
            guard !self.done else { return }
            self.done = true
            self.tearDown()
        }
    }
}

/// Bluetooth でつないだ結果（2026-12-04 点検の改善点 2・10・3：つながらなかった理由を画面まで返す）
public enum BLEDialResult: Sendable {
    case connected(PeerConnection)
    /// iPhone の Bluetooth が使えない（切・許可なし・この端末では使えない）
    case unavailable(BLEUnavailable)
    /// 相手の印が見つからない・時間切れ
    case notFound
    /// 相手は最初の段に答えたが、鍵が合わなかった（Mac で取り消された・みんなで使うが終わった・一回きりの鍵が切れた）
    case rejected

    public var connection: PeerConnection? { if case .connected(let c) = self { return c }; return nil }
}

extension PeerDial {
    /// Bluetooth でつなぐ（合言葉が合って ready になったら返す。Bluetooth が切・許可なし・時間切れは nil）
    public static func connectBLE(psk: Data, label: String, service: CBUUID? = nil, timeout: TimeInterval = 3) async -> PeerConnection? {
        await dialBLE(psk: psk, label: label, service: service, timeout: timeout).connection
    }

    /// Bluetooth でつなぎ、つながらなければ理由も返す。時間は Bluetooth の状態が分かってから数える
    /// （初めての許可の画面に答えている間は数えない。2026-12-04 点検の改善点 12）
    public static func dialBLE(psk: Data, label: String, service: CBUUID? = nil, timeout: TimeInterval = 3) async -> BLEDialResult {
        let race = DialRace(count: 1)
        let hub = BLECentralHub.shared
        return await withCheckedContinuation { cont in
            race.onDecide = { [unowned race] pc in
                if let pc { cont.resume(returning: .connected(pc)) }
                else if let r = race.unavailable { cont.resume(returning: .unavailable(r)) }
                else if race.rejected { cont.resume(returning: .rejected) }
                else { cont.resume(returning: .notFound) }
            }
            let link = BLEDialLink(psk: psk, service: service)
            link.onUnavailable = { [weak race] r in race?.noteUnavailable(r) }
            let pc = PeerConnection(transport: link, psk: psk, isInitiator: true, label: label)
            race.conns = [pc]
            pc.onPeerNonce = { [weak race] in
                // 相手が最初の段（乱数）に答えた。鍵が合えばすぐ ready になる。3 秒たっても ready でなければ、鍵を断られたと見る
                guard let race else { return }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { race.noteRejected(); race.timedOut() }
            }
            pc.onState = { [weak pc, weak race] st in
                guard let pc, let race else { return }
                switch st {
                case .ready: race.won(pc)
                case .failed, .closed: race.lost(pc)
                case .connecting, .waiting: break
                }
            }
            pc.start()
            hub.queue.async {
                hub.whenKnown { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { race.timedOut() } }
            }
            // 許可の画面が出たままでも、いつかは終える
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 60) { [weak race] in race?.timedOut() }
        }
    }
}
