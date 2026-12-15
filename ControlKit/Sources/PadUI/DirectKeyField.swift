#if os(iOS)
import SwiftUI
import UIKit
import ControlCore

/// 打った字をその場で相手へ送る入れ口（2026-12-03 本人「いったんアプリ側のテキストボックスに入れてから反映されるのをやめて」
/// 「入力を即時反映に」「デリートキーも使えるように」「iphoneの日本語のキーボードでも打てるように」）。
/// - 英字など変換の無い字は、1 打ちごとにすぐ onText で送り、欄は空のまま。
/// - iPhone の日本語のキーボードで変換している間だけ、欄に読みを出す（onCompose）。確定した時にまとめて送る。
/// - ⌫ は、変換中でなければいつでも相手の BackSpace。改行は Return。
public struct DirectKeyField: UIViewRepresentable {
    public var secure = false
    public var hint: String? = nil
    public let onText: (String) -> Void
    public let onKey: (UInt32) -> Void
    public var onCompose: (String) -> Void = { _ in }
    public var controller: DirectKeyController? = nil
    /// つないだキーボードの押す・離す（keysym・押したか）。欄が開いている間も、矢印・Esc・Tab・F キー・⌘⌃ の組み合わせを
    /// 相手へ流す（2026-12-04 点検の改善点 8）。nil の時は、組み合わせでないキーだけ onKey（押して離す）で送る
    public var onKeyEvent: ((UInt32, Bool) -> Void)? = nil

    public init(secure: Bool = false, hint: String? = nil, controller: DirectKeyController? = nil,
                onText: @escaping (String) -> Void, onKey: @escaping (UInt32) -> Void,
                onCompose: @escaping (String) -> Void = { _ in },
                onKeyEvent: ((UInt32, Bool) -> Void)? = nil) {
        self.secure = secure; self.hint = hint; self.controller = controller
        self.onText = onText; self.onKey = onKey; self.onCompose = onCompose; self.onKeyEvent = onKeyEvent
    }

    public func makeUIView(context: Context) -> DirectKeyTextField {
        let f = DirectKeyTextField()
        f.borderStyle = .roundedRect
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.spellCheckingType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.smartInsertDeleteType = .no
        f.returnKeyType = .default
        f.accessibilityIdentifier = "direct-keys"
        // ★幅を譲る（12/03 本人の SE で、案内の文の長さの幅を譲らず帯の全体が画面より広がり、両端のキーとボタンが切れた）
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.adjustsFontSizeToFitWidth = true
        f.minimumFontSize = 11
        f.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        f.delegate = context.coordinator
        apply(f, context)
        return f
    }

    public func updateUIView(_ f: DirectKeyTextField, context: Context) { apply(f, context) }

    /// 大きさは並べる側が決める（文字の欄の自分の幅＝案内の文の長さを名乗らせない）
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: DirectKeyTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: proposal.height ?? 36)
    }

    private func apply(_ f: DirectKeyTextField, _ context: Context) {
        context.coordinator.parent = self
        f.onEmptyBackspace = { onKey(KeyMap.XK.BackSpace) }
        f.onHardwareKey = { k, down in
            if let e = onKeyEvent { e(k, down) } else if down { onKey(k) }
        }
        f.canSendChords = onKeyEvent != nil
        if let c = controller, c.field !== f { c.attach(f) }
        if f.isSecureTextEntry != secure { f.isSecureTextEntry = secure }
        let ph = secure ? tr("Mac のパスワードをここで打ちます（隠して送ります）", "Type the Mac's password here (hidden)")
                        : (hint ?? tr("打つとすぐ届きます（日本語は確定した時に届く）", "Keys are sent as you type (Japanese is sent when confirmed)"))
        if f.placeholder != ph { f.placeholder = ph }
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: DirectKeyField
        init(_ p: DirectKeyField) { parent = p }

        @objc func changed(_ f: UITextField) {
            if let r = f.markedTextRange {          // iPhone の日本語のキーボードで変換中：欄に読みを出したまま待つ
                parent.onCompose(f.text(in: r) ?? "")
                return
            }
            parent.onCompose("")
            let all = f.text ?? ""
            guard !all.isEmpty else { return }
            f.text = ""
            var buf = ""
            func flush() { if !buf.isEmpty { parent.onText(buf); buf = "" } }
            for ch in all {
                switch ch {
                case "\n", "\r", "\r\n": flush(); parent.onKey(KeyMap.XK.Return)
                case "\t": flush(); parent.onKey(KeyMap.XK.Tab)
                default: buf.append(ch)
                }
            }
            flush()
        }

        /// iPhone のキーボードが出ている・閉じたを controller に知らせる（帯の「キーボードを閉じる」を出し分ける。12/15 本人）
        public func textFieldDidBeginEditing(_ f: UITextField) { parent.controller?.setKeyboardShown(true) }
        public func textFieldDidEndEditing(_ f: UITextField) { parent.controller?.setKeyboardShown(false) }

        public func textFieldShouldReturn(_ f: UITextField) -> Bool {
            if f.markedTextRange == nil { parent.onKey(KeyMap.XK.Return) }
            return false
        }
    }
}

/// キーの帯とキーボードを「しまう」包み（12/03 本人「キーボードやコマンドボタン等をしまえるようにして」）。
/// しまうと右下に小さな「キー」のボタンだけ残る。しまったかは覚えておく（次に開いた時も同じ）
public struct FoldableKeyBar<Content: View>: View {
    @AppStorage("keyBarFolded") private var folded = false
    let controller: DirectKeyController
    let content: (_ fold: @escaping () -> Void) -> Content
    public init(controller: DirectKeyController, @ViewBuilder content: @escaping (_ fold: @escaping () -> Void) -> Content) {
        self.controller = controller; self.content = content
    }
    public var body: some View {
        if folded {
            HStack {
                Spacer()
                Button { folded = false } label: {
                    Label(tr("キー", "Keys"), systemImage: "keyboard.chevron.compact.up")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(tr("キーの帯とキーボードを出す", "Show the keys and keyboard"))
                .accessibilityIdentifier("keys-unfold")
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
        } else {
            content { controller.dismiss(); folded = true }
        }
    }
}

/// Mac の画面を開いている間は、端から横に滑らせても前の画面へ戻らない（12/03 本人「左方向にスライドしようとすると画面が1つ前に戻る」）
public struct NoSwipeBack: UIViewControllerRepresentable {
    public init() {}
    public func makeUIViewController(context: Context) -> Holder { Holder() }
    public func updateUIViewController(_ c: Holder, context: Context) {}
    public final class Holder: UIViewController {
        private weak var nav: UINavigationController?
        public override func viewDidAppear(_ a: Bool) {
            super.viewDidAppear(a)
            nav = navigationController ?? parent?.navigationController
            nav?.interactivePopGestureRecognizer?.isEnabled = false
        }
        public override func viewWillDisappear(_ a: Bool) {
            super.viewWillDisappear(a)
            nav?.interactivePopGestureRecognizer?.isEnabled = true
        }
    }
}

/// 「しまう」のボタン（入力欄の右に置く）
public struct FoldButton: View {
    let action: () -> Void
    var icon = "keyboard.chevron.compact.down"
    public init(icon: String = "keyboard.chevron.compact.down", action: @escaping () -> Void) { self.icon = icon; self.action = action }
    public var body: some View {
        Button(action: action) { Image(systemName: icon).frame(minWidth: 30) }
            .buttonStyle(.bordered)
            .fixedSize()
            .accessibilityLabel(tr("キーの帯とキーボードをしまう", "Hide the keys and keyboard"))
            .accessibilityIdentifier("keys-fold")
    }
}

/// iPhone のキーボードだけを閉じるボタン（帯は残す。12/15 本人「ボタンをつけたり、下にスライドすることでしまえるように」）。
/// キーボードが出ている間だけ、「しまう」のボタンの代わりに出す
public struct KeyboardCloseButton: View {
    @ObservedObject var controller: DirectKeyController
    public init(controller: DirectKeyController) { self.controller = controller }
    public var body: some View {
        Button { controller.dismiss() } label: {
            Image(systemName: "keyboard.chevron.compact.down").frame(minWidth: 30)
        }
        .buttonStyle(.borderedProminent)
        .fixedSize()
        .accessibilityLabel(tr("キーボードを閉じる", "Hide the keyboard"))
        .accessibilityIdentifier("keyboard-close")
    }
}

/// iPhone のキーボードの「かな ⇄ 英数」をアプリのボタンで替える（12/03 本人「かなと英数を切り替えるボタンを作成して」）。
/// Mac 側の英数・かなのキーは標準の画面共有で効かないので、替えるのは iPhone のキーボード（設定で入れてある日本語・英語）。
@MainActor
public final class DirectKeyController: ObservableObject {
    @Published public private(set) var japanese = false
    /// iPhone のキーボードが出ているか（12/15 本人「キーボードを立ち上げた時しまえなくなります」）
    @Published public private(set) var keyboardShown = false
    weak var field: DirectKeyTextField?
    public init() {}

    /// iPhone に日本語のキーボードが入っているか（無ければ「かな／英数」のボタンは出さない。2026-12-04 点検の改善点 12）
    public static var hasJapaneseKeyboard: Bool {
        UITextInputMode.activeInputModes.contains { ($0.primaryLanguage ?? "").hasPrefix("ja") }
    }

    func attach(_ f: DirectKeyTextField) {
        field = f
        f.onModeChange = { [weak self] j in if self?.japanese != j { self?.japanese = j } }
        DispatchQueue.main.async { [weak self, weak f] in if let f { self?.japanese = f.actualJapanese } }
    }

    /// iPhone のキーボードを閉じる
    public func dismiss() { _ = field?.resignFirstResponder() }

    func setKeyboardShown(_ v: Bool) {
        // かな／英数の切り替えは閉じてすぐ開き直す＝閉じた知らせは一拍おいて、まだ閉じていれば出す（ボタンがちらつかない）
        if v { if !keyboardShown { keyboardShown = true }; return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.field?.isFirstResponder != true, self.keyboardShown else { return }
            self.keyboardShown = false
        }
    }

    /// 押すたびに かな ⇄ 英数。キーボードが閉じていれば開く
    public func toggle() {
        let j = !japanese
        japanese = j
        field?.switchKeyboard(japanese: j)
    }
}

/// 帯に置く「かな／英数」のボタン（今の側を色で見せる）
public struct InputModeToggle: View {
    @ObservedObject var controller: DirectKeyController
    public init(controller: DirectKeyController) { self.controller = controller }
    public var body: some View {
        Button { controller.toggle() } label: {
            Text(controller.japanese ? tr("かな", "Kana") : tr("英数", "ABC"))
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .frame(minWidth: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(controller.japanese ? .orange : .blue)
        .accessibilityLabel(controller.japanese ? tr("今はかな。押すと英数に", "Now Kana. Tap for ABC") : tr("今は英数。押すとかなに", "Now ABC. Tap for Kana"))
        .accessibilityIdentifier("input-mode")
        .fixedSize()           // 入力欄に押されて潰れない様に（12/03 本人「ボタンがどこにもありません」）
        .layoutPriority(1)
    }
}

public final class DirectKeyTextField: UITextField {
    var onEmptyBackspace: (() -> Void)?
    var onModeChange: ((Bool) -> Void)?
    /// つないだキーボードの、欄では受けないキー（押す・離す）
    var onHardwareKey: ((UInt32, Bool) -> Void)?
    /// 押す・離すを別々に送れる（⌘ の組み合わせを送れる）か
    var canSendChords = false
    /// 欄が受けずに相手へ流した押下（離す時に同じ物を離す）
    private var forwarded: [Int: [UInt32]] = [:]
    /// ⌘V などを、キーの組み合わせとして直前に送った時刻（UIKit の貼り付けの道と、押下の道の両方から来た時に 2 回送らない）
    private var lastChord: (keysym: UInt32, at: CFTimeInterval)?
    /// アプリのボタンで選んだ側（nil＝iPhone に任せる）
    private var preferJapanese: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(modeChanged), name: UITextInputMode.currentInputModeDidChangeNotification, object: nil)
        // ほかのアプリへ移る時は、流した押下を相手で離す（2026-12-04 点検の改善点 7）
        NotificationCenter.default.addObserver(self, selector: #selector(appResigning), name: UIApplication.willResignActiveNotification, object: nil)
    }

    @objc private func appResigning() { releaseForwarded() }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private static func mode(japanese: Bool) -> UITextInputMode? {
        UITextInputMode.activeInputModes.first { ($0.primaryLanguage ?? "").hasPrefix(japanese ? "ja" : "en") }
    }

    public override var textInputMode: UITextInputMode? {
        if let p = preferJapanese, !isSecureTextEntry, let m = Self.mode(japanese: p) { return m }
        return super.textInputMode
    }

    /// 今の iPhone のキーボードが日本語か
    var actualJapanese: Bool { (super.textInputMode?.primaryLanguage ?? "").hasPrefix("ja") }

    func switchKeyboard(japanese: Bool) {
        preferJapanese = japanese
        // textInputMode は、入力の役を受け取る時に読まれる。開いている時は一度閉じて開き直す
        if isFirstResponder { _ = resignFirstResponder() }
        _ = becomeFirstResponder()
    }

    /// 地球儀のキーなどで iPhone 側が替わった時は、そちらに合わせる（ボタンの色がずれない様に）
    @objc private func modeChanged() {
        guard isFirstResponder else { return }
        let j = actualJapanese
        preferJapanese = j
        onModeChange?(j)
    }
    // MARK: つないだキーボード（2026-12-04 点検の改善点 8）
    // 欄が開いている間も、矢印・Esc・Tab・F キー・Home など・⌘⌃ の組み合わせは相手（Mac）へ流す。
    // ふつうの字・⇧・⌥ の字・改行・⌫ は今までどおり欄が受ける（日本語の変換中は、矢印なども変換に使うので欄に任せる）

    private static let passThroughUsages: Set<Int> = [
        KeyMap.HID.escape, KeyMap.HID.tab, KeyMap.HID.up, KeyMap.HID.down, KeyMap.HID.left, KeyMap.HID.right,
        KeyMap.HID.home, KeyMap.HID.end, KeyMap.HID.pageUp, KeyMap.HID.pageDown, KeyMap.HID.deleteForward,
    ]

    /// この押下を欄で受けずに相手へ流す時の keysym の並び（修飾＋キー。nil は欄に任せる）
    private func forwardKeys(_ k: UIKey) -> [UInt32]? {
        let u = k.keyCode.rawValue
        if KeyMap.isModifier(usage: u) { return nil }
        let chord = k.modifierFlags.contains(.command) || k.modifierFlags.contains(.control)
        let special = Self.passThroughUsages.contains(u) || (KeyMap.HID.f1...KeyMap.HID.f12).contains(u) || (KeyMap.HID.f13...KeyMap.HID.f24).contains(u)
        guard chord || special else { return nil }
        if markedTextRange != nil, !chord { return nil }
        guard let key = KeyMap.keysym(usage: u, characters: k.characters, charactersIgnoringModifiers: k.charactersIgnoringModifiers,
                                      modifiers: chord ? [.command] : []) else { return nil }
        var mods: [UInt32] = []
        if k.modifierFlags.contains(.control) { mods.append(KeyMap.XK.Control_L) }
        if k.modifierFlags.contains(.alternate) { mods.append(KeyMap.XK.Alt_L) }
        if k.modifierFlags.contains(.shift) { mods.append(KeyMap.XK.Shift_L) }
        if k.modifierFlags.contains(.command) { mods.append(KeyMap.XK.Super_L) }
        // 押す・離すを別々に送れない相手（onKey だけ）には、修飾つきは送れないので欄に任せる
        if !mods.isEmpty, !canSendChords { return nil }
        return mods + [key]
    }

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let seq = forwardKeys(k) else { rest.insert(p); continue }
            if seq.count > 1, let last = seq.last {
                if let c = lastChord, c.keysym == last, CACurrentMediaTime() - c.at < 0.2 { continue }
                lastChord = (last, CACurrentMediaTime())
            }
            forwarded[k.keyCode.rawValue] = seq
            for s in seq { onHardwareKey?(s, true) }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { pressesUp(presses, event, cancelled: false) }
    public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { pressesUp(presses, event, cancelled: true) }

    private func pressesUp(_ presses: Set<UIPress>, _ event: UIPressesEvent?, cancelled: Bool) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let seq = forwarded.removeValue(forKey: k.keyCode.rawValue) else { rest.insert(p); continue }
            if canSendChords { for s in seq.reversed() { onHardwareKey?(s, false) } }
        }
        guard !rest.isEmpty else { return }
        if cancelled { super.pressesCancelled(rest, with: event) } else { super.pressesEnded(rest, with: event) }
    }

    /// 押したまま欄を離れた時（しまう・ほかのアプリへ移る）は、流した押下を離す
    public override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        releaseForwarded()
        return r
    }

    func releaseForwarded() {
        guard !forwarded.isEmpty else { return }
        let all = forwarded.values
        forwarded = [:]
        if canSendChords { for seq in all { for s in seq.reversed() { onHardwareKey?(s, false) } } }
    }

    /// つないだキーボードの ⌘V・⌘C・⌘X・⌘A・⌘Z は、iPhone の貼り付けなどでなく Mac の同じ操作として送る
    /// （⌘V で iPhone のクリップボードの字を送らない）。長押しのメニューの「ペースト」は今までどおり iPhone の字を送る
    private func sendChord(_ letter: Character, shift: Bool = false) -> Bool {
        guard canSendChords, let s = letter.unicodeScalars.first else { return false }
        let key = KeyMap.keysym(for: s)
        // 押下の道で同じ組み合わせを送ったばかりなら、送らない
        if let c = lastChord, c.keysym == key, CACurrentMediaTime() - c.at < 0.2 { return true }
        lastChord = (key, CACurrentMediaTime())
        let seq = (shift ? [KeyMap.XK.Shift_L] : []) + [KeyMap.XK.Super_L, key]
        for k in seq { onHardwareKey?(k, true) }
        for k in seq.reversed() { onHardwareKey?(k, false) }
        return true
    }

    public override func paste(_ sender: Any?) { if sender is UIKeyCommand, sendChord("v") { return }; super.paste(sender) }
    public override func copy(_ sender: Any?) { if sender is UIKeyCommand, sendChord("c") { return }; super.copy(sender) }
    public override func cut(_ sender: Any?) { if sender is UIKeyCommand, sendChord("x") { return }; super.cut(sender) }
    public override func selectAll(_ sender: Any?) { if sender is UIKeyCommand, sendChord("a") { return }; super.selectAll(sender) }

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // キーボードからの ⌘ の操作は、欄が空でも受ける（相手へ送るため）
        if sender is UIKeyCommand, canSendChords,
           [#selector(paste(_:)), #selector(copy(_:)), #selector(cut(_:)), #selector(selectAll(_:))].contains(action) { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    public override func deleteBackward() {
        // 欄は変換中の時しか字を持たない＝変換中でなければ、⌫ は相手の字を消す
        if (text ?? "").isEmpty && markedTextRange == nil { onEmptyBackspace?() }
        super.deleteBackward()
    }
}
#endif
