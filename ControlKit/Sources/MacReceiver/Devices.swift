#if os(macOS)
import Foundation
import CoreBluetooth
import ControlCore

/// この Mac に登録した iPhone（2026-11-28・製品向けのセキュリティ。本人「セキュリティはちゃんと今からでもガチガチに」）。
///
/// - iPhone ごとに別の鍵（32 バイト）を持つ。1 台だけ取り消せる（ほかの iPhone はそのまま）。
/// - QR に入れるのは「一回きりの鍵」だけ（5 分・1 回で消える・窓を閉じても消える）。QR を読んだ iPhone がつなぐと、
///   この Mac に「登録しますか（番号 123 456）」が出て、本人が押した時だけ、その iPhone だけの鍵を渡す。
///   QR を写真に撮られても、5 分を過ぎるか 1 回使えば役に立たない。押さなければ登録されない。
/// - Bluetooth の印（サービスの UUID）は Mac ごとに固定（鍵を作り直しても変わらない。秘密ではない）。
/// - 前の版で組んだ iPhone（QR の合言葉＝この Mac の元の鍵）は「前からつないでいる iPhone」として残す（取り消せる）。
/// - 鍵は Keychain（この Mac だけ・ロック解除の後）。記録・画面には出さない。
/// 鍵の一覧の写し（BLE の糸から読む）
final class KeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [PeerKey] = []
    func set(_ k: [PeerKey]) { lock.lock(); keys = k; lock.unlock() }
    func get() -> [PeerKey] { lock.lock(); defer { lock.unlock() }; return keys }
}

/// Bluetooth の名乗りの番（ほかの受け手が動いている間だけ値が入る。名乗りの queue から読む）
final class SlotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Int?
    func set(_ x: Int?) { lock.lock(); v = x; lock.unlock() }
    func get() -> Int? { lock.lock(); defer { lock.unlock() }; return v }
}

@MainActor
final class DeviceStore {
    struct Device: Codable, Equatable {
        var id: String
        var name: String
        var key: String          // base64
        var added: Date
        var lastSeen: Date?
        var keyData: Data? { Data(base64Encoded: key) }
    }

    static let legacyID = "legacy"
    static let pairingID = "pairing"
    /// 「みんなで使う」の参加の鍵（Team Trackpad。メモリにだけ持つ・終わると消える・受け手を閉じても消える）
    static let groupID = "group"
    private(set) var groupKey: Data?
    var groupActive: Bool { groupKey != nil }
    func beginGroup() -> Data { if let k = groupKey { return k }; let k = Self.random32(); groupKey = k; return k }
    func endGroup() { groupKey = nil }
    private static let devicesAccount = "pair.devices.v1"
    private static let legacyAccount = "pair.screen.psk"
    private static let serviceDefault = "ble.service.v1"
    private static let pairingLifetime: TimeInterval = 300

    private let secrets = KeychainSecretStore(service: ReceiverConfig.current.keychainService)
    private(set) var devices: [Device] = []
    /// Bluetooth の印（Mac ごとに固定）
    let service: CBUUID
    /// 組を作る途中の一回きりの鍵（メモリにだけ持つ）
    private(set) var pairingKey: Data?
    private(set) var pairingExpires: Date?

    init() {
        let legacy = secrets.getString(account: Self.legacyAccount).flatMap { Data(base64Encoded: $0) }.flatMap { $0.count == 32 ? $0 : nil }
        // 印：前の版と同じ（元の鍵から作る）＝前に組んだ iPhone がそのまま見つけられる。新しく入れた Mac は乱数
        if let s = UserDefaults.standard.string(forKey: Self.serviceDefault) {
            service = CBUUID(string: s)
        } else {
            let u = legacy.map { PeerBLE.serviceUUID(psk: $0) } ?? CBUUID(nsuuid: UUID())
            UserDefaults.standard.set(u.uuidString, forKey: Self.serviceDefault)
            service = u
        }
        if let d = secrets.get(account: Self.devicesAccount), let list = try? JSONDecoder().decode([Device].self, from: d) {
            devices = list
        } else if let legacy {
            // 前の版から：元の鍵で組んだ iPhone を 1 台として残す
            devices = [Device(id: Self.legacyID, name: "前からつないでいる iPhone", key: legacy.base64EncodedString(), added: Date(), lastSeen: nil)]
            save()
        }
    }

    /// 線が来るたびに読む鍵の一覧（登録した iPhone ＋ 有効な一回きりの鍵）
    func keys() -> [PeerKey] {
        var out = devices.compactMap { d in d.keyData.map { PeerKey(id: d.id, key: $0) } }
        if let k = pairingKey, let e = pairingExpires, e > Date() { out.append(PeerKey(id: Self.pairingID, key: k)) }
        if let g = groupKey { out.append(PeerKey(id: Self.groupID, key: g)) }
        return out
    }

    func device(_ id: String?) -> Device? { devices.first { $0.id == id } }

    /// QR を出す時：新しい一回きりの鍵を作る（前のは使えなくなる）
    func beginPairing() -> Data {
        let k = Self.random32()
        pairingKey = k
        pairingExpires = Date().addingTimeInterval(Self.pairingLifetime)
        return k
    }

    func endPairing() { pairingKey = nil; pairingExpires = nil }

    var pairingActive: Bool { pairingKey != nil && (pairingExpires ?? .distantPast) > Date() }

    /// 本人が「登録する」を押した：この iPhone だけの鍵を作る（一回きりの鍵は消す）
    func register(name: String) -> Device {
        endPairing()
        let clean = String(name.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        let d = Device(id: UUID().uuidString.lowercased().prefix(12).description, name: clean.isEmpty ? "iPhone" : clean,
                       key: Self.random32().base64EncodedString(), added: Date(), lastSeen: Date())
        devices.append(d)
        save()
        return d
    }

    func remove(_ id: String) {
        devices.removeAll { $0.id == id }
        save()
        if id == Self.legacyID {
            // 前の版の合言葉は QR に入っていた。取り消したら消す（直接の線の鍵も作り直す）
            secrets.delete(account: Self.legacyAccount)
            ReceiverConfig.plugin?.devicesReset()
        }
    }

    func removeAll() {
        devices = []
        save()
        secrets.delete(account: Self.legacyAccount)
        endPairing()
        ReceiverConfig.plugin?.devicesReset()
    }

    func touch(_ id: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[i].lastSeen = Date()
        save()
    }

    /// 前の版の合言葉（その iPhone が残っている間だけ）。プラグインが鍵を決める時に使う
    func legacyKey() -> Data? {
        guard devices.contains(where: { $0.id == Self.legacyID }),
              let l = secrets.getString(account: Self.legacyAccount).flatMap({ Data(base64Encoded: $0) }), l.count == 32 else { return nil }
        return l
    }

    private func save() {
        if let d = try? JSONEncoder().encode(devices) { secrets.set(d, account: Self.devicesAccount) }
    }

    static func random32() -> Data {
        var d = Data(count: 32)
        let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        precondition(ok == errSecSuccess, "乱数を作れません")
        return d
    }
}
#endif
