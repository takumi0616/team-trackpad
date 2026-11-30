#if os(iOS)
import SwiftUI
import ControlCore

/// Team Trackpad をはじめて開いた人への案内（3 枚）。最後の枚で名前を決めて「はじめる」
struct TeamOnboardingView: View {
    @Binding var done: Bool
    @AppStorage(TeamPrefs.nameKey) private var name = ""
    @State private var page = PadLaunch.route.hasPrefix("intro:") ? (Int(PadLaunch.route.dropFirst(6)) ?? 0) : 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                card(icon: "rectangle.and.hand.point.up.left.fill", color: .blue,
                     title: tr("予備のトラックパッドとキーボード", "A spare trackpad and keyboard"),
                     lines: [tr("Mac のトラックパッドやキーボードが急に効かなくなっても、この iPhone で操作を続けられます。", "If your Mac's trackpad or keyboard suddenly stops working, keep going with this iPhone."),
                             tr("Bluetooth で直接つながるので、Wi-Fi が無くても使えます。", "It connects directly over Bluetooth, so no Wi-Fi is needed.")])
                    .tag(0)
                card(icon: "person.3.fill", color: .orange,
                     title: tr("みんなで 1 台の Mac", "One Mac, many people"),
                     lines: [tr("Mac の「みんなで使う」で出した QR を読めば、だれでもすぐ入れます（8 人まで）。", "Scan the QR code from \"Use together\" on the Mac and you're in (up to 8 people)."),
                             tr("画面に 1 人 1 つの色の印が出ます。クリックや文字を打った人に、本物のポインタが移ります。", "Everyone gets a colored marker on the screen. The real pointer goes to whoever clicks or types.")])
                    .tag(1)
                card(icon: "checklist", color: .green,
                     title: tr("使う前に、Mac で 1 回だけ", "Once, on your Mac"),
                     lines: [tr("Mac で下の頁を開き、Team Trackpad（Mac 用・無料）をダウンロードして開きます。Bluetooth とアクセシビリティを許可します。", "On your Mac, open the page below, download the free Team Trackpad for Mac and open it. Allow Bluetooth and Accessibility."),
                             tr("Mac の右上のメニューバーの印から「iPhone を登録する」を選び、出た QR をこの iPhone で読みます。", "Click the icon at the top right of the Mac's menu bar, choose \"Register iPhone\" and scan the QR code with this iPhone."),
                             tr("★効かなくなってからでは入れられません。今のうちに済ませてください。", "★You can't set this up after your trackpad fails, so do it now.")],
                     link: true)
                    .tag(2)
                VStack(spacing: 18) {
                    Spacer()
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 64)).foregroundStyle(.tint)
                    Text(tr("あなたの名前", "Your name")).font(.title2.bold())
                    Text(tr("みんなで使う時、Mac の画面のあなたの印の横に出ます。後で変えられます。", "Shown next to your marker on the Mac's screen when using it together. You can change it later."))
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 28)
                    TextField(PadModel.deviceDisplayName(), text: $name)
                        .textFieldStyle(.roundedBorder).padding(.horizontal, 40)
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("onboarding-name")
                    Spacer()
                }
                .tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            Button {
                if page < 3 { withAnimation { page += 1 } } else { done = true }
            } label: {
                Text(page < 3 ? tr("次へ", "Next") : tr("はじめる", "Get started")).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 24).padding(.bottom, 24)
            .accessibilityIdentifier("onboarding-next")
        }
        .interactiveDismissDisabled()
    }

    private func card(icon: String, color: Color, title: String, lines: [String], link: Bool = false) -> some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: icon).font(.system(size: 64)).foregroundStyle(color)
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 28)
            if link {
                // Mac で開く頁（使い方と Mac 用のダウンロード）。AirDrop で Mac へ送ると、そのまま Mac で開く
                VStack(spacing: 8) {
                    Text(TeamPrefs.siteLabel).font(.callout.monospaced()).textSelection(.enabled)
                    ShareLink(item: TeamPrefs.siteURL) {
                        Label(tr("Mac へ送る（AirDrop など）", "Send to Mac (AirDrop etc.)"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("onboarding-send-url")
                }
            }
            Spacer()
        }
    }
}
#endif
