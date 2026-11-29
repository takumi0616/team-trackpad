#if os(iOS)
import SwiftUI
import CoreBluetooth
import ControlCore

/// Mac の受け手に、この iPhone を登録する（2026-11-28・製品向けのセキュリティ）。
///
/// Mac の QR には「一回きりの鍵」（5 分・1 回）しか入っていない。それでつなぎ、両方の画面に同じ 6 桁が出たら、
/// 本人が Mac で「登録する」を押す。すると Mac から、この iPhone だけの鍵が届く（Keychain に置く）。
/// QR を横から撮られても、Mac で押さなければ登録されない。1 台ずつ Mac から取り消せる。
@MainActor
public final class MacRegistration: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case connecting
        case confirm(String)
        case done
        case failed(String)
    }

    public let id = UUID()
    public let payload: PairingPayload
    @Published private(set) var phase: Phase = .connecting
    /// 登録できた時の中身（この iPhone だけの鍵・Bluetooth の印。アプリが足した付け足しの欄も）
    public private(set) var result: PairingPayload?
    private var pc: PeerConnection?
    private var newKey: (id: String, key: Data)?
    /// アプリが登録の途中で受けた付け足しの値（PadBrand.onRegistrationCommand が書く）
    private var extras: [String: String] = [:]
    private var started = false

    public init(payload: PairingPayload) { self.payload = payload }

    func start() {
        guard !started else { return }
        started = true
        guard payload.isOneTime, let key = payload.keyData, let svc = payload.svc else {
            phase = .failed(tr("この QR は登録に使えません。Mac のメニューから QR を出し直してください", "This QR code can't be used to register. Show a new QR code from the Mac's menu."))
            return
        }
        phase = .connecting
        Task {
            let c = await PeerDial.connectBLE(psk: key, label: PadModel.deviceDisplayName(), service: CBUUID(string: svc), timeout: 12)
            guard let c else {
                phase = .failed(tr("Mac が見つかりません。Mac の近くで、iPhone と Mac の Bluetooth が入になっているか、QR の時間（5 分）が過ぎていないか確かめてください", "Can't find your Mac. Stay close to it, make sure Bluetooth is on for both the iPhone and the Mac, and check that the QR code (valid for 5 minutes) hasn't expired."))
                return
            }
            pc = c
            phase = .confirm(c.confirmCode ?? "")
            Diag.log("mac register connected")
            c.onMessage = { [weak self] m in Task { @MainActor in self?.receive(m) } }
            c.onState = { [weak self] st in
                Task { @MainActor in
                    guard let self else { return }
                    switch st {
                    case .failed, .closed:
                        if case .confirm = self.phase { self.phase = .failed(tr("Mac との線が切れました。もう一度 QR を読んでください", "Lost connection to the Mac. Scan the QR code again.")) }
                    default: break
                    }
                }
            }
            // 2 分たっても答えが無ければやめる
            try? await Task.sleep(nanoseconds: 130_000_000_000)
            if case .confirm = phase { cancel(); phase = .failed(tr("Mac で答えが無かったので、やめました", "No answer from the Mac, so registration was cancelled.")) }
        }
    }

    private func receive(_ m: PeerMessage) {
        guard case .command(let c) = m else { return }
        if let ok = PairingCommand.parseOK(c) {
            newKey = ok
        } else if c == PairingCommand.done, let nk = newKey {
            finish(nk.key)
        } else if let nk = newKey, let hook = PadBrand.onRegistrationCommand, hook(c, &extras) {
            // アプリが登録の途中の知らせを受けて、これで終わりと答えた（前の形：知らせが 1 つ届いたら終わり）
            finish(nk.key)
        } else if c == PairingCommand.refused {
            phase = .failed(tr("Mac で「登録しない」が押されました", "\"Don't Register\" was chosen on the Mac."))
            cancel()
        }
    }

    /// 登録の終わり：この iPhone だけの鍵で組を作る
    private func finish(_ key: Data) {
        guard phase != .done else { return }
        result = PairingPayload(name: payload.name, key: key, addresses: [], port: payload.port)
            .with(service: payload.svc, extras: extras)
        Diag.log("mac register done")
        phase = .done
        cancel()
    }

    public func cancel() { pc?.cancel(); pc = nil }
}

/// 登録の画面（QR を読んだ後に出る）
public struct MacRegistrationSheet: View {
    @ObservedObject var reg: MacRegistration
    var onDone: (PairingPayload) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(reg: MacRegistration, onDone: @escaping (PairingPayload) -> Void) { self.reg = reg; self.onDone = onDone }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                switch reg.phase {
                case .connecting:
                    ProgressView()
                    Text(tr("「\(reg.payload.name)」に Bluetooth でつないでいます…", "Connecting to \(reg.payload.name) over Bluetooth…")).multilineTextAlignment(.center)
                case .confirm(let code):
                    Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(.tint)
                    Text(tr("Mac に出ている番号と同じか確かめてください", "Check that this matches the number on your Mac")).font(.headline).multilineTextAlignment(.center)
                    Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced)).accessibilityIdentifier("pair-code")
                    Text(tr("同じなら、Mac で「登録する」を押してください。違う時は Mac で「登録しない」を押し、この画面を閉じてください。", "If it matches, click \"Register\" on the Mac. If not, click \"Don't Register\" on the Mac and close this screen."))
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                case .done:
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                    Text(tr("登録しました", "Registered")).font(.headline)
                case .failed(let m):
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 44)).foregroundStyle(.orange)
                    Text(m).multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(tr("Mac に登録", "Register with Mac"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(reg.phase == .done ? tr("閉じる", "Close") : tr("やめる", "Cancel")) { reg.cancel(); dismiss() }
                }
            }
        }
        .onAppear { if reg.phase == .connecting { reg.start() } }
        .onChange(of: reg.phase) { _, p in
            if p == .done, let r = reg.result {
                onDone(r)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { dismiss() }
            }
        }
        .interactiveDismissDisabled(reg.phase == .connecting)
    }
}
#endif
