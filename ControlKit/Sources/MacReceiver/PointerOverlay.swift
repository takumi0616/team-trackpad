#if os(macOS)
import AppKit
import ControlCore

/// 何人かで使う時の、1 人 1 つの色の印（Team Trackpad・2026-11-29 本人「大人数で同じモニターで作業」）。
/// 画面ごとに、透明で押しても素通りする窓を一番上に置き、印と名前を描く。本物のポインタを持っている人は、ポインタの横に名前の札だけ出す。
/// 画面の写し・画面共有には出す（みんなで見る物なので）。
@MainActor
final class PointerOverlay {
    struct Mark: Equatable {
        var name: String
        var color: String
        /// 画面の座標（CG：主の画面の左上が原点・下へ増える）
        var pos: CGPoint
        var holder: Bool
    }

    private var windows: [NSWindow] = []
    private var last: [Mark] = []
    private var screensKey = ""
    private var screenObserver: NSObjectProtocol?

    init() {
        // 画面をつなぐ・外す・並びを替えた時は、窓を作り直す（2026-12-04 点検 13：前は印が動くまで古い画面の大きさのままだった）
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    func update(_ marks: [Mark]) {
        guard marks != last else { return }
        last = marks
        if marks.isEmpty {
            windows.forEach { $0.orderOut(nil); ($0.contentView as? MarkView)?.show([]) }
            return
        }
        rebuildIfNeeded()
        // 2026-12-04 点検 13：その画面の印が変わった窓の、変わった所だけ描き直す（前は動くたびに全部の画面の窓を丸ごと描き直していた）
        for w in windows {
            (w.contentView as? MarkView)?.show(marks)
            if !w.isVisible { w.orderFrontRegardless() }
        }
    }

    private func screensChanged() {
        screensKey = ""
        if last.isEmpty {
            windows.forEach { $0.orderOut(nil) }
            windows = []
            return
        }
        let m = last
        last = []
        update(m)
    }

    private func rebuildIfNeeded() {
        let key = NSScreen.screens.map { "\($0.frame)" }.joined(separator: "|")
        guard key != screensKey else { return }
        screensKey = key
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { s in
            let w = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let v = MarkView(frame: NSRect(origin: .zero, size: s.frame.size))
            v.screenFrame = s.frame
            w.contentView = v
            w.setFrame(s.frame, display: false)
            v.needsDisplay = true
            return w
        }
    }

    final class MarkView: NSView {
        private(set) var marks: [Mark] = []
        var screenFrame: NSRect = .zero
        override var isFlipped: Bool { false }

        /// CG（主の画面の左上が原点）→ AppKit（主の画面の左下が原点）→ この画面の中
        private func local(_ pos: CGPoint) -> NSPoint {
            let mainH = NSScreen.screens.first?.frame.height ?? 0
            return NSPoint(x: pos.x - screenFrame.minX, y: (mainH - pos.y) - screenFrame.minY)
        }

        /// 1 つの印が描く範囲（丸と名前の札が収まる広さ。名前は 24 字まで）
        private func area(_ m: Mark) -> NSRect {
            let p = local(m.pos)
            return NSRect(x: p.x - 14, y: p.y - 32, width: 460, height: 48)
        }

        /// この画面にかかる印だけを持ち、変わった印の所だけ描き直す
        func show(_ all: [Mark]) {
            let mine = all.filter { bounds.insetBy(dx: -40, dy: -40).contains(local($0.pos)) }
            guard mine != marks else { return }
            let changed = marks.filter { !mine.contains($0) } + mine.filter { !marks.contains($0) }
            marks = mine
            for m in changed { setNeedsDisplay(area(m)) }
        }

        override func draw(_ dirty: NSRect) {
            // 描き直す所を透明に戻してから描く（一部だけ描き直すので、前の印の跡を残さない）
            NSColor.clear.set()
            dirty.fill(using: .copy)
            for m in marks {
                let p = local(m.pos)
                let color = NSColor(hex: m.color) ?? .systemBlue
                if !m.holder {
                    // 印：色の丸（白いふち）＋真ん中の白い点＝どこを指しているか分かる
                    let r: CGFloat = 9
                    let circle = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                    color.withAlphaComponent(0.92).setFill(); circle.fill()
                    NSColor.white.setStroke(); circle.lineWidth = 2; circle.stroke()
                    let dot = NSBezierPath(ovalIn: NSRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4))
                    NSColor.white.setFill(); dot.fill()
                }
                // 名前の札（操作中の人は「操作中」と付ける）
                let text = m.holder ? tr("\(m.name)（操作中）", "\(m.name) (in control)") : m.name
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ]
                let size = (text as NSString).size(withAttributes: attrs)
                let box = NSRect(x: p.x + 14, y: p.y - 26, width: size.width + 12, height: size.height + 4)
                let pill = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
                color.withAlphaComponent(0.9).setFill(); pill.fill()
                (text as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + 2), withAttributes: attrs)
            }
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
#endif
