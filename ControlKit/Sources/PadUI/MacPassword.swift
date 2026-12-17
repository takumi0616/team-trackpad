#if os(iOS)
import Foundation
import Security
import LocalAuthentication
import SwiftUI
import ControlCore

/// 登録した Mac のパスワードを、この iPhone の Keychain にだけ置く（2026-12-15 本人「パソコン側で生体認証が発生してもこのアプリで解決できるように」・
/// 答え「Face ID で送るまで」）。蓋を閉じた Mac は Touch ID が使えずパスワードを求めるので、Face ID を通した時だけ取り出して Mac へ送る。
/// - 置き方：この端末だけ・パスコードを設定している間だけ（WhenPasscodeSetThisDeviceOnly）・取り出すたびに本人の確認（userPresence＝Face ID か iPhone のパスコード）
/// - 中身は画面・記録・診断に出さない。Mac を忘れた時は一緒に消す
/// - Team だけで使う（Control のアプリは Face ID の説明を Info.plist に持たない）
enum MacPasswordVault {
    static let service = "net.personalcast.pad.macpassword"

    private static func base(_ macID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: macID]
    }

    /// 覚えているか（取り出さない＝Face ID を出さない）
    static func has(_ macID: String) -> Bool {
        var q = base(macID)
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = ctx
        q[kSecReturnAttributes as String] = true
        let st = SecItemCopyMatching(q as CFDictionary, nil)
        return st == errSecSuccess || st == errSecInteractionNotAllowed
    }

    @discardableResult
    static func save(_ password: String, for macID: String) -> Bool {
        remove(macID)
        var err: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, &err) else { return false }
        var q = base(macID)
        q[kSecAttrAccessControl as String] = ac
        q[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ macID: String) {
        SecItemDelete(base(macID) as CFDictionary)
    }

    /// Face ID（か iPhone のパスコード）を通して取り出す。やめた・通らない時は nil
    static func read(_ macID: String, reason: String) async -> String? {
        let ctx = LAContext()
        ctx.localizedCancelTitle = tr("やめる", "Cancel")
        do {
            guard try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return nil }
        } catch { return nil }
        return await Task.detached {
            var q = base(macID)
            q[kSecUseAuthenticationContext as String] = ctx
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }.value
    }

    /// Mac で打てる字だけか（英数字と記号。日本語などは Mac のパスワードの欄に打てない）
    static func typable(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { KeyMap.typingKeysym($0) != nil } }

    /// iPhone の生体認証の名前（Face ID／Touch ID／パスコード）
    static var biometryName: String {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch c.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return tr("パスコード", "passcode")
        }
    }
}

/// Mac のパスワードを覚えさせる画面（本人が打つ。Claude や記録には残らない）
struct MacPasswordSheet: View {
    let macName: String
    let onSave: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var pw = ""
    @State private var failed: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(tr("\(macName) のログインのパスワード", "Login password for \(macName)"), text: $pw)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("macpw-field")
                } footer: {
                    Text(tr("Mac の蓋を閉じている時など、Mac がパスワードを求めた時に、\(MacPasswordVault.biometryName) を通してボタン 1 つで Mac へ送ります。\nパスワードはこの iPhone の Keychain にだけ置き、取り出すのは \(MacPasswordVault.biometryName) を通した時だけです。iCloud にも、Mac にも、ほかの所にも残しません。Mac で開いているのがパスワードの欄の時だけ打ちます。",
                            "When your Mac asks for its password (for example with the lid closed), send it with one button after \(MacPasswordVault.biometryName).\nThe password stays only in this iPhone's Keychain and is read only after \(MacPasswordVault.biometryName). It is not stored in iCloud, on the Mac, or anywhere else. It is typed only when the Mac is showing a password field."))
                }
                if let f = failed { Section { Text(f).foregroundStyle(.red) } }
            }
            .navigationTitle(tr("Mac のパスワード", "Mac Password"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("やめる", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("覚える", "Save"), action: save).disabled(pw.isEmpty) }
            }
        }
    }

    private func save() {
        guard MacPasswordVault.typable(pw) else {
            failed = tr("英数字と記号だけのパスワードにだけ使えます（日本語などの字は Mac の欄へ打てません）。", "Only passwords made of letters, numbers, and symbols are supported.")
            return
        }
        if onSave(pw) { pw = ""; dismiss() }
        else { failed = tr("覚えられませんでした。iPhone にパスコードを設定しているか確かめてください。", "Couldn't save. Make sure this iPhone has a passcode set.") }
    }
}

/// Mac がパスワードを求めている時の帯（指の面の上）。覚えていれば「Face ID で入れる」、無ければ「覚えさせる」
struct MacPasswordBar: View {
    @ObservedObject var role: PadRole
    var onReleaseKeys: () -> Void = {}
    @State private var asking = false
    @State private var busy = false

    var body: some View {
        if let id = role.macPasswordID, role.macAsksPassword {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
                Text(role.macLocked ? tr("Mac はロック中です", "The Mac is locked") : tr("Mac がパスワードを求めています", "The Mac is asking for its password"))
                    .font(.footnote.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 4)
                if role.macPasswordSaved {
                    Button {
                        busy = true
                        onReleaseKeys()
                        Task { await role.sendMacPassword(); busy = false }
                    } label: {
                        Label(tr("\(MacPasswordVault.biometryName) で入れる", "Enter with \(MacPasswordVault.biometryName)"),
                              systemImage: MacPasswordVault.biometryName == "Touch ID" ? "touchid" : "faceid")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent).tint(.orange)
                    .disabled(busy)
                    .accessibilityIdentifier("macpw-send")
                } else {
                    Button(tr("覚えさせる", "Set up")) { asking = true }
                        .buttonStyle(.bordered).font(.footnote)
                        .accessibilityIdentifier("macpw-setup")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.orange.opacity(0.12))
            .sheet(isPresented: $asking) {
                MacPasswordSheet(macName: role.peerName) { pw in role.saveMacPassword(pw, id: id) }
            }
        }
        if let r = role.macPasswordNote {
            Text(r.text).font(.caption).foregroundStyle(r.ok ? .green : .red)
                .padding(.horizontal, 12).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("macpw-note")
        }
    }
}

/// Mac の頁の「Mac のパスワード」の欄（登録した Mac だけ・Team だけ）
struct MacPasswordSection: View {
    @ObservedObject var role: PadRole
    @State private var asking = false

    var body: some View {
        if PadBrand.isTeam, !role.isGuest, let id = role.macPasswordID {
            Section {
                if role.macPasswordSaved {
                    Label(tr("覚えています（\(MacPasswordVault.biometryName) で送ります）", "Saved (sent with \(MacPasswordVault.biometryName))"), systemImage: "checkmark.shield")
                    Button(tr("覚え直す", "Change")) { asking = true }
                    Button(tr("パスワードを忘れる", "Forget password"), role: .destructive) { role.forgetMacPassword(id: id) }
                } else {
                    Button { asking = true } label: { Label(tr("Mac のパスワードを覚えさせる", "Save the Mac's password"), systemImage: "key") }
                        .accessibilityIdentifier("macpw-open")
                }
            } header: {
                Text(tr("Mac のパスワード", "Mac Password"))
            } footer: {
                Text(tr("Mac の蓋を閉じていると Touch ID が使えず、Mac はパスワードを求めます。覚えさせておくと、その時に \(MacPasswordVault.biometryName) を通してこの iPhone から入れられます。",
                        "With the lid closed, the Mac can't use Touch ID and asks for its password. Save it here to enter it from this iPhone with \(MacPasswordVault.biometryName)."))
            }
            .sheet(isPresented: $asking) {
                MacPasswordSheet(macName: role.peerName) { pw in role.saveMacPassword(pw, id: id) }
            }
        }
    }
}
#endif
