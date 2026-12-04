#if os(iOS)
import SwiftUI
import ControlCore

/// Team Trackpad（公開用）の根の画面（2026-11-29 本人「team trackpad としてアプリ化」「大勢で使う＋予備の両方」）。
/// トラックパッド役だけの画面。つなぎ・指の面・登録・履歴は PadUI の共有の部品（PadRoleView など）を使う。
///  - 予備：自分の Mac に登録しておけば、トラックパッドやキーボードが急に効かなくなっても、この iPhone で操作できる
///  - みんなで：Mac の「みんなで使う」の参加の QR を読めば、何人でも 1 台の Mac を操作できる（1 人 1 つの色の印）
/// 言葉は日本語と英語（tr。端末の言語で選ぶ）。はじめて開いた時は案内（TeamOnboardingView）を出す
public struct TeamRootView: View {
    @StateObject private var model = PadModel()
    @AppStorage("ttp_onboarded_v1") private var onboarded = false

    public init() {
        PadBrand.appName = "Team Trackpad"
        PadBrand.peerWord = "Mac"
        PadBrand.helloName = { TeamPrefs.displayName }
        // Team は Bluetooth だけ・Team の言葉・登録の名前も本人が決めた名前（2026-12-04 点検の改善点 2・10・13）
        PadBrand.isTeam = true
        PadBrand.registrationName = { TeamPrefs.displayName }
    }

    public var body: some View {
        NavigationStack { TeamHomeView() }
            .environmentObject(model)
            // 試しの起動（-KN_ROUTE）では案内を出さない（撮影の intro・intro:<番> の時だけ出す）
            .fullScreenCover(isPresented: Binding(get: { (!onboarded && PadLaunch.route.isEmpty) || PadLaunch.route.hasPrefix("intro") }, set: { if !$0 { onboarded = true } })) {
                TeamOnboardingView(done: $onboarded)
            }
    }
}

enum TeamPrefs {
    static let nameKey = "ttp_display_name"
    /// 使い方と Mac 用のダウンロードの頁（Mac で開いてもらう）
    static let siteURL = URL(string: "https://teamtrackpad.personalcast.net/")!
    static let siteLabel = "teamtrackpad.personalcast.net"
    /// ほかの人の画面の印に出る名前（決めていなければ機種の名前）
    @MainActor static var displayName: String {
        let v = String((UserDefaults.standard.string(forKey: nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        if v.isEmpty { return PadModel.deviceDisplayName() }
        // Mac の番の知らせ（"floor:you"＝自分・"floor:-"＝だれか）と同じ名前だと、ほかの人が「あなたが操作中」と取り違える
        // （2026-12-04 点検の改善点 12。取り決めは名前で送るので、ここで避ける）
        if v == "you" { return "You" }
        if v == "-" { return "－" }
        return v
    }

    /// 本人が名前を決めたか（登録の前に名前を聞くかを決める）
    @MainActor static var hasChosenName: Bool {
        !(UserDefaults.standard.string(forKey: nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct TeamHomeView: View {
    @EnvironmentObject private var model: PadModel
    @State private var history: [PairStore.SavedPeer] = []
    @State private var scanning = false
    @State private var registering: MacRegistration?
    @State private var scanError: String?
    @State private var openPad = PadLaunch.route == "pad" || PadLaunch.autoConnect
    @State private var forgetting: PairStore.SavedPeer?
    @State private var introAgain = false
    @AppStorage(TeamPrefs.nameKey) private var name = ""

    private var store: PairStore { PairStore(secrets: model.secrets) }

    /// 撮影用の見本の履歴（-KN_MOCK 1 の時だけ。鍵は中身の無い 32 バイト）
    static var sampleHistory: [PairStore.SavedPeer] {
        let key = Data(count: 32)
        func entry(_ name: String, group: Bool, ago: Double) -> PairStore.SavedPeer {
            let p = PairingPayload(name: name, key: key, addresses: [], port: 0).with(service: UUID().uuidString, group: group ? true : nil)
            return PairStore.SavedPeer(id: UUID().uuidString, payload: p.encoded(), added: Date(timeIntervalSinceNow: -ago - 86400),
                                       lastConnected: Date(timeIntervalSinceNow: -ago), lastKind: "ble", lastStatus: group ? nil : "ax=1;login=1;lock=0;apps=1;ver=1.1")
        }
        return [entry(tr("自分の MacBook", "My MacBook"), group: false, ago: 600),
                entry(tr("会議室の Mac", "Meeting Room Mac"), group: true, ago: 7200)]
    }

    var body: some View {
        List {
            if !history.isEmpty {
                Section {
                    ForEach(history) { e in
                        Button {
                            store.select(e.id)
                            openPad = true
                        } label: {
                            HStack {
                                Image(systemName: e.guest ? "person.3" : "laptopcomputer").frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.name).foregroundStyle(.primary)
                                    Text((e.guest ? tr("参加（その場だけ）・", "Joined (this session only) · ") : tr("登録済み・", "Registered · ")) + e.whenText)
                                        .font(.footnote).foregroundStyle(.secondary)
                                    // 登録した Mac の備え（最後につないだ時の Mac の状態。2026-12-02 点検の改善点 1）
                                    if !e.guest, let r = MacReadiness(raw: e.lastStatus).homeLine(lastConnected: e.lastConnected) {
                                        Label(r.text, systemImage: r.ok ? "checkmark.shield" : "exclamationmark.triangle.fill")
                                            .font(.footnote).foregroundStyle(r.ok ? Color.green : Color.orange)
                                            .accessibilityIdentifier("team-ready-\(e.name)")
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                            }
                        }
                        .accessibilityIdentifier("team-history-\(e.name)")
                        .swipeActions {
                            Button(role: .destructive) { forgetting = e } label: { Label(tr("忘れる", "Forget"), systemImage: "trash") }
                        }
                    }
                } header: { Text(tr("つないだことのある Mac", "Your Macs")) } footer: {
                    Text(tr("押すとすぐつなぎます。左へなぞると忘れます。", "Tap to connect. Swipe left to forget."))
                }
            }
            Section {
                Button { scanning = true } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(tr("QR を読む", "Scan QR code"))
                            Text(tr("Mac の Team Trackpad のメニューに出した QR（登録・みんなで使う のどちらでも）",
                                    "The QR code shown from Team Trackpad's menu on the Mac (Register iPhone or Use together)"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "qrcode.viewfinder") }
                }
                .accessibilityIdentifier("team-scan")
            } footer: {
                Text(tr("自分の Mac は「iPhone を登録する」の QR で登録しておくと、トラックパッドやキーボードが急に効かなくなっても、この iPhone で操作できます。\n人の Mac に入る時は、その Mac の「みんなで使う」の QR を読みます（その場だけ・Mac の人が終えると使えなくなります）。",
                        "Register your own Mac with its \"Register iPhone\" QR code, so you can control it from this iPhone if its trackpad or keyboard stops working.\nTo join someone else's Mac, scan its \"Use together\" QR code (this session only; it stops working when they end the session)."))
            }
            Section {
                TextField(tr("名前（ほかの人の画面の印に出る）", "Name (shown next to your marker)"), text: $name)
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("team-name")
            } header: { Text(tr("あなたの名前", "Your name")) } footer: {
                Text(tr("みんなで使う時、Mac の画面のあなたの印の横に出ます。空のままなら「\(PadModel.deviceDisplayName())」。",
                        "Shown next to your marker on the Mac's screen when using it together. If left empty: \"\(PadModel.deviceDisplayName())\"."))
            }
            Section {
                // URL を打つのが主・AirDrop は補助（2026-12-04 点検・前回の 20：壊れた Mac では AirDrop を受け取れない）
                VStack(alignment: .leading, spacing: 6) {
                    Label(tr("Mac には Team Trackpad（Mac 用・無料）を入れておきます。Mac のブラウザで次の住所を打って開き、ダウンロードのボタンを押します", "Install the free Team Trackpad for Mac. On your Mac, type this address into a browser, open it and click the download button"), systemImage: "laptopcomputer.and.arrow.down")
                    Text(TeamPrefs.siteLabel).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled).padding(.leading, 34)
                        .accessibilityIdentifier("team-site-url")
                }
                ShareLink(item: TeamPrefs.siteURL) {
                    Label(tr("Mac がふだんどおり使える時は、AirDrop などで送れます", "If your Mac works normally, you can also send it with AirDrop"), systemImage: "square.and.arrow.up")
                        .font(.footnote)
                }
                .accessibilityIdentifier("team-send-url")
                Label(tr("つなぐのは Bluetooth（Wi-Fi が無くても使えます）", "Connects over Bluetooth (works without Wi-Fi)"), systemImage: "dot.radiowaves.left.and.right")
                Label(tr("鍵はこの iPhone の Keychain だけに置きます", "Keys stay in this iPhone's Keychain"), systemImage: "lock")
                Button { introAgain = true } label: { Label(tr("はじめの案内をもう一度見る", "Show the introduction again"), systemImage: "questionmark.circle") }
                    .accessibilityIdentifier("team-intro")
            } header: { Text(tr("使う前に", "Before you start")) }
        }
        .navigationTitle("Team Trackpad")
        .onAppear { Diag.opened("team-home"); history = PadLaunch.mock ? Self.sampleHistory : store.history }
        .onChange(of: openPad) { _, v in if !v { history = store.history } }
        .navigationDestination(isPresented: $openPad) { PadRoleView(role: PadRole(store: PairStore(secrets: model.secrets))) }
        .fullScreenCover(isPresented: $introAgain) {
            TeamOnboardingView(done: Binding(get: { !introAgain }, set: { if $0 { introAgain = false } }))
        }
        .confirmationDialog(tr("「\(forgetting?.name ?? "")」を忘れますか？", "Forget \"\(forgetting?.name ?? "")\"?"),
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
            Button(tr("忘れる", "Forget"), role: .destructive) {
                if let e = forgetting { store.removeFromHistory(e.id) }
                forgetting = nil
                history = store.history
            }
        } message: { Text(tr("もう一度つなぐ時は、Mac の QR を読み直します。", "To connect again, scan the Mac's QR code again.")) }
        .sheet(isPresented: $scanning) {
            QRScanSheet { text in
                scanning = false
                guard let p = PairingPayload.decode(text), p.svc != nil else {
                    scanError = tr("この QR は Team Trackpad の QR ではありません。Mac の Team Trackpad のメニューから出してください",
                                   "This isn't a Team Trackpad QR code. Show one from Team Trackpad's menu on the Mac.")
                    return
                }
                if p.isOneTime {
                    // 自分の Mac の登録：Mac で「登録する」を押してもらい、この iPhone だけの鍵を受け取る
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { registering = MacRegistration(payload: p) }
                } else if p.isGroup {
                    // みんなで使う：読めばすぐ入れる
                    store.savedPairing = p
                    history = store.history
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { openPad = true }
                } else {
                    scanError = tr("この QR は Team Trackpad の QR ではありません", "This isn't a Team Trackpad QR code.")
                }
            }
        }
        .sheet(item: $registering) { reg in
            MacRegistrationSheet(reg: reg) { saved in
                store.savedPairing = saved
                history = store.history
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { openPad = true }
            }
        }
        .alert(tr("読み取れません", "Can't read this code"), isPresented: Binding(get: { scanError != nil }, set: { if !$0 { scanError = nil } })) {
            Button(tr("閉じる", "Close"), role: .cancel) { scanError = nil }
        } message: { Text(scanError ?? "") }
    }
}
#endif
