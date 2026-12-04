#if os(macOS)
import AppKit
import ApplicationServices
import ServiceManagement
import ControlCore

/// 受け手がどこに置かれているか（2026-12-02 点検の改善点 6）
enum AppPlace {
    /// アプリケーションのフォルダ（/Applications か ~/Applications）にあるか。
    /// ダウンロードのフォルダから開いた時は、macOS が読むだけの仮の場所（AppTranslocation）で動かすことがあり、
    /// 「ログインした時に開く」が次の起動で効かないことがある
    static var isInApplications: Bool {
        let p = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p.hasPrefix("/Applications/") || p.hasPrefix(home + "/Applications/")
    }

    /// 版の文字（「1.2（34）」の形）
    static func versionText(_ d: [String: Any]?) -> String {
        let short = d?["CFBundleShortVersionString"] as? String ?? "?"
        let build = d?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }

    private static var installedURL: URL {
        URL(fileURLWithPath: "/Applications").appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
    }

    /// /Applications に同じアプリの、同じか新しい版があれば、その版の文字（無い・古い・別のアプリなら nil）。
    /// 2026-12-04 点検 10：前は、そこにある物が新しい版でもごみ箱へ入れて、いま開いている古い版で置き換えていた
    static func installedSameOrNewer() -> String? {
        let dest = installedURL
        guard dest.resolvingSymlinksInPath().path != Bundle.main.bundleURL.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: dest.path),
              let theirs = NSDictionary(contentsOf: dest.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let mine = Bundle.main.infoDictionary,
              theirs["CFBundleIdentifier"] as? String == mine["CFBundleIdentifier"] as? String else { return nil }
        func v(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "0" }
        let short = v(theirs, "CFBundleShortVersionString").compare(v(mine, "CFBundleShortVersionString"), options: .numeric)
        let build = v(theirs, "CFBundleVersion").compare(v(mine, "CFBundleVersion"), options: .numeric)
        let sameOrNewer = short == .orderedDescending || (short == .orderedSame && build != .orderedAscending)
        return sameOrNewer ? versionText(theirs) : nil
    }

    /// /Applications にある方を開き、いま開いている方を閉じる（installedSameOrNewer が版を返した時）
    @MainActor static func openInstalled(log: (String) -> Void) {
        let dest = installedURL
        log("open installed \(dest.path)")
        // 開いた方で「ログインした時に開く」を登録し直す（前の場所を指したままにしない）
        UserDefaults.standard.set(true, forKey: "reRegisterLogin.v1")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: cfg) { _, err in
            // 開けなかった時は、いまの方を閉じない（何も動いていない状態にしない）
            Task { @MainActor in if err == nil { NSApp.terminate(nil) } else { UserDefaults.standard.set(false, forKey: "reRegisterLogin.v1") } }
        }
    }

    /// /Applications へ写して、写した方を開き直す（失敗した時は理由を返す）。元の場所の物は消さない（本人が消す）
    @MainActor static func moveToApplications(log: (String) -> Void) -> String? {
        let src = Bundle.main.bundleURL
        let name = src.lastPathComponent
        let dest = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }
            try fm.copyItem(at: src, to: dest)
        } catch {
            log("move to applications failed: \(error.localizedDescription)")
            return error.localizedDescription
        }
        log("moved to \(dest.path)")
        // 開き直した方で「ログインした時に開く」を登録し直す（前の場所を指したままにしない）
        UserDefaults.standard.set(true, forKey: "reRegisterLogin.v1")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: cfg) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
        return nil
    }
}

/// はじめの設定と備えの点検の窓（2026-12-02 点検の改善点 6）。
/// 受け手は Dock にも窓にも出ず、メニューバーの印だけ。初めての人が「入れたのに何も出ない」と迷わないよう、
/// 初めて開いた時・許可が無い時・アプリをもう一度開いた時に、やる事を 1 つずつ並べて出す
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    struct Step {
        var title: String
        var detail: String
        var button: String
        var done: () -> Bool
        var action: () -> Void
    }

    private var window: NSWindow?
    private var timer: Timer?
    private var rows: [(step: Step, mark: NSImageView, button: NSButton)] = []
    private var summary = NSTextField(labelWithString: "")
    var onClose: (() -> Void)?
    var steps: [Step] = []
    var isShowing: Bool { window?.isVisible == true }

    func show(symbol: String) {
        if let w = window { refresh(); NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); return }
        let app = ReceiverConfig.current.appName
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = tr("\(app)：はじめの設定と備えの点検", "\(app): Setup and Readiness Check")
        w.isReleasedWhenClosed = false
        w.delegate = self

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)

        // メニューバーの印の場所
        let head = NSStackView()
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = 10
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: app) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        head.addArrangedSubview(icon)
        let headText = NSTextField(wrappingLabelWithString: tr(
            "\(app) は、画面のいちばん上のメニューバー（右上）のこの印から使います。Dock には出ません。\n印が見えない時（ノッチの陰など）は、アプリケーションのフォルダから \(app) をもう一度開くと、この窓が出ます。",
            "\(app) lives in the menu bar at the top right of your screen (this icon). It doesn't appear in the Dock.\nIf you can't see the icon (for example, hidden behind the notch), open \(app) again from the Applications folder to bring up this window."))
        headText.preferredMaxLayoutWidth = 470
        head.addArrangedSubview(headText)
        stack.addArrangedSubview(head)

        let line = NSBox(); line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalToConstant: 516).isActive = true

        rows = []
        for (i, s) in steps.enumerated() {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            let mark = NSImageView()
            mark.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
            mark.widthAnchor.constraint(equalToConstant: 24).isActive = true
            row.addArrangedSubview(mark)
            let texts = NSStackView()
            texts.orientation = .vertical
            texts.alignment = .leading
            texts.spacing = 2
            let t = NSTextField(labelWithString: "\(i + 1). \(s.title)")
            t.font = .boldSystemFont(ofSize: 13)
            texts.addArrangedSubview(t)
            let d = NSTextField(wrappingLabelWithString: s.detail)
            d.font = .systemFont(ofSize: 11)
            d.textColor = .secondaryLabelColor
            d.preferredMaxLayoutWidth = 330
            texts.addArrangedSubview(d)
            texts.widthAnchor.constraint(equalToConstant: 340).isActive = true
            row.addArrangedSubview(texts)
            let b = NSButton(title: s.button, target: self, action: #selector(tap(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            row.addArrangedSubview(b)
            stack.addArrangedSubview(row)
            rows.append((s, mark, b))
        }

        let line2 = NSBox(); line2.boxType = .separator
        stack.addArrangedSubview(line2)
        line2.widthAnchor.constraint(equalToConstant: 516).isActive = true
        let foot = NSStackView()
        foot.orientation = .horizontal
        foot.alignment = .centerY
        summary.preferredMaxLayoutWidth = 400
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 3
        summary.widthAnchor.constraint(equalToConstant: 420).isActive = true
        foot.addArrangedSubview(summary)
        let close = NSButton(title: tr("閉じる", "Close"), target: self, action: #selector(closeTap))
        close.keyEquivalent = "\r"
        foot.addArrangedSubview(close)
        stack.addArrangedSubview(foot)

        w.contentView = stack
        w.setContentSize(stack.fittingSize)
        w.center()
        window = w
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        var left = 0
        for r in rows {
            let ok = r.step.done()
            if !ok { left += 1 }
            r.mark.image = NSImage(systemSymbolName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill", accessibilityDescription: ok ? tr("済み", "Done") : tr("まだ", "Not yet"))
            r.mark.contentTintColor = ok ? .systemGreen : .systemOrange
            r.button.isEnabled = !ok
            r.button.title = ok ? tr("済み", "Done") : r.step.button
        }
        summary.stringValue = left == 0
            ? tr("備えはそろっています。トラックパッドやキーボードが急に効かなくなっても、登録した iPhone で操作できます。",
                 "You're all set. If your trackpad or keyboard suddenly stops working, you can control this Mac from your registered iPhone.")
            : tr("あと \(left) つです。そろうと、急に効かなくなった時も iPhone で操作できます。",
                 "\(left) step(s) left. Once done, you can control this Mac from your iPhone if input suddenly stops working.")
    }

    @objc private func tap(_ b: NSButton) {
        guard rows.indices.contains(b.tag) else { return }
        rows[b.tag].step.action()
        refresh()
    }

    @objc private func closeTap() { window?.close() }

    func windowWillClose(_ n: Notification) {
        timer?.invalidate(); timer = nil
        window = nil
        rows = []
        onClose?()
    }
}
#endif
