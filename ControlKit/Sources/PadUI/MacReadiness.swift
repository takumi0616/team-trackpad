#if os(iOS)
import SwiftUI
import ControlCore

/// Mac の受け手が 1 秒ごとに送る「備えの状態」（macstatus:ax=1;login=1;lock=0;apps=1;ver=1.1）を読み、
/// 足りない所を iPhone に出す（2026-12-02 点検の改善点 1・2・3・6）。
/// 前の版の Mac（1.0）は ax・login・ver だけを送る。無い欄は「分からない」として何も出さない
struct MacReadiness: Equatable {
    var ax: Bool?
    /// 1＝入・2＝システム設定での許可待ち・0＝切
    var login: Int?
    var locked: Bool?
    var inApplications: Bool?

    init(_ d: [String: String]) {
        ax = d["ax"].map { $0 == "1" }
        login = d["login"].flatMap { Int($0) }
        locked = d["lock"].map { $0 == "1" }
        inApplications = d["apps"].map { $0 == "1" }
    }

    init(raw: String?) {
        var d: [String: String] = [:]
        for kv in (raw ?? "").split(separator: ";") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            if p.count == 2 { d[p[0]] = p[1] }
        }
        self.init(d)
    }

    var known: Bool { ax != nil }

    enum Level { case stop, warn, info }
    struct Issue: Identifiable, Equatable {
        enum Fix: Equatable { case none, turnOnLogin }
        var id: String
        var level: Level
        var text: String
        var fix: Fix = .none
        /// たたんだ時の 1 行（2026-12-04 点検の改善点 9）
        var short: String = ""
    }

    /// いまの線で出す注意（参加の人には、その Mac の持ち主が直す事は出さない）
    func issues(guest: Bool) -> [Issue] {
        let app = PadBrand.appName
        var out: [Issue] = []
        if ax == false {
            out.append(.init(id: "ax", level: .stop, text: tr(
                "Mac でアクセシビリティの許可が外れています。いまは指も文字も Mac に届きません。Mac の「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で \(app) を入にしてください（Mac 側で、ほかのマウスかキーボードが要ります）。",
                "Accessibility permission is off on the Mac, so your touches and typing can't reach it. On the Mac, turn on \(app) in System Settings › Privacy & Security › Accessibility (you'll need another mouse or keyboard on the Mac)."),
                short: tr("Mac でアクセシビリティの許可が外れています", "Accessibility permission is off on the Mac")))
        }
        if locked == true, ax != false {
            out.append(.init(id: "lock", level: .info, text: tr(
                "Mac に鍵がかかっています。パスワードは下の文字の欄で打てます（この iPhone でも隠します）。打ち終えたら「改行」を押します。",
                "The Mac is locked. Type its password in the text field below (it stays hidden on this iPhone too), then press Return."),
                short: tr("Mac に鍵：パスワードは下の欄で打てます", "Mac is locked: type the password below")))
        }
        guard !guest else { return out }
        if login == 0 {
            out.append(.init(id: "login", level: .warn, text: tr(
                "Mac の「ログインした時に開く」が切れています。Mac を再起動すると \(app) が動かず、急に効かなくなった時に使えません。",
                "\"Open at Login\" is off on the Mac. After a restart, \(app) won't be running, so it can't help if input suddenly stops working."), fix: .turnOnLogin,
                short: tr("Mac の「ログインした時に開く」が切れています", "\"Open at Login\" is off on the Mac")))
        } else if login == 2 {
            out.append(.init(id: "login", level: .warn, text: tr(
                "Mac の「ログインした時に開く」は、Mac の「システム設定 › 一般 › ログイン項目と機能拡張」で \(app) を入にすると効きます。",
                "To finish \"Open at Login\", turn on \(app) in the Mac's System Settings › General › Login Items & Extensions."),
                short: tr("Mac の「ログインした時に開く」が許可待ちです", "\"Open at Login\" needs approval on the Mac")))
        }
        if inApplications == false {
            out.append(.init(id: "apps", level: .warn, text: tr(
                "Mac の \(app) が、アプリケーションのフォルダの外（ダウンロードなど）で動いています。再起動の後に開けないことがあります。Mac のメニューの \(app) の印 →「はじめの設定・備えの点検」から移せます。",
                "\(app) on the Mac is running outside the Applications folder (e.g. Downloads), so it may not open after a restart. Move it from the \(app) menu-bar icon → \"Setup and Readiness Check\"."),
                short: tr("Mac の \(app) がアプリケーションのフォルダの外です", "\(app) on the Mac is outside Applications")))
        }
        return out
    }

    /// ホームの履歴の 1 行に添える一言（登録した Mac だけ）。nil は「まだ分からない」
    func homeLine(lastConnected: Date?) -> (text: String, ok: Bool)? {
        guard known else { return nil }
        var missing: [String] = []
        if ax == false { missing.append(tr("アクセシビリティの許可", "Accessibility")) }
        if login != nil, login != 1 { missing.append(tr("ログインした時に開く", "Open at Login")) }
        if inApplications == false { missing.append(tr("アプリケーションのフォルダ", "Applications folder")) }
        if !missing.isEmpty {
            return (tr("★備えが足りません：", "★Not ready: ") + missing.joined(separator: tr("・", ", ")), false)
        }
        if let t = lastConnected, Date().timeIntervalSince(t) > 30 * 86400 {
            return (tr("★30 日以上つないでいません。ときどき開いて、つながるか確かめると安心です", "★Not connected for over 30 days. Open it now and then to check it still connects."), false)
        }
        return (tr("備え：よし（最後につないだ時）", "Ready (as of last connection)"), true)
    }
}

/// 指の面の上に出す、Mac の備えの注意の帯。
/// ふだんは 1 行にたたみ、押すと開く（2026-12-04 点検の改善点 9：SE では帯が指の面を大きく削り、たためなかった）
struct MacReadinessBanner: View {
    @ObservedObject var role: PadRole
    @State private var asked = false
    @State private var expanded = false

    var body: some View {
        let issues = MacReadiness(role.macStatus).issues(guest: role.isGuest)
        if let top = issues.first {
            VStack(spacing: 6) {
                if expanded {
                    ForEach(issues) { i in row(i) }
                    Button { withAnimation(.easeOut(duration: 0.15)) { expanded = false } } label: {
                        Label(tr("たたむ", "Collapse"), systemImage: "chevron.up").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("pad-ready-collapse")
                } else {
                    Button { withAnimation(.easeOut(duration: 0.15)) { expanded = true } } label: {
                        HStack(spacing: 8) {
                            icon(top.level)
                            Text(top.short.isEmpty ? top.text : top.short).font(.footnote).lineLimit(1).foregroundStyle(.primary)
                            if issues.count > 1 {
                                Text(tr("ほか \(issues.count - 1) 件", "+\(issues.count - 1) more")).font(.caption2).foregroundStyle(.secondary).fixedSize()
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(color(top.level).opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(top.text)
                    .accessibilityHint(tr("押すと注意を開きます", "Tap to show details"))
                    .accessibilityIdentifier("pad-ready-\(top.id)")
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 4)
        }
    }

    private func icon(_ l: MacReadiness.Level) -> some View {
        Image(systemName: l == .stop ? "exclamationmark.octagon.fill" : (l == .warn ? "exclamationmark.triangle.fill" : "lock.fill"))
            .foregroundStyle(color(l))
    }

    private func row(_ i: MacReadiness.Issue) -> some View {
        HStack(alignment: .top, spacing: 8) {
            icon(i.level)
            VStack(alignment: .leading, spacing: 4) {
                Text(i.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                if i.fix == .turnOnLogin {
                    Button(asked ? tr("Mac に頼みました…", "Asked the Mac…") : tr("Mac で入にする", "Turn On on the Mac")) {
                        asked = true
                        role.askMacLoginOn()
                        // 入にできなかった時（Mac で断られた等）は、少しして押し直せるようにする
                        Task { try? await Task.sleep(nanoseconds: 6_000_000_000); asked = false }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    .disabled(asked)
                    .accessibilityIdentifier("pad-fix-login")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(color(i.level).opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pad-ready-\(i.id)")
    }

    private func color(_ l: MacReadiness.Level) -> Color {
        switch l { case .stop: return .red; case .warn: return .orange; case .info: return .blue }
    }
}
#endif
