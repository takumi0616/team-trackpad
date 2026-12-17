#if os(iOS)
import SwiftUI
import UIKit
import ControlCore

/// 画面の下のキーの帯（2026-12-03 本人「横スライドメニューの使い勝手が悪い・勝手に左に戻る」「スライドできない。ちゃんと作り込んで」）。
/// 横に滑らせない。キーの幅は「帯の幅 ÷ 1 行の数」で決め、必ず幅に収める（iOS の .bordered の余白に任せると、
/// 新しい iOS ではボタンが太くなり、2 行にしてもはみ出して切れた）。1 キーが minKey より細くなる時だけ行を足し、行の数をそろえる。
public struct KeyCap: Identifiable {
    public enum Kind { case key, mod }
    public let id: String
    public let title: String
    public let symbol: String?
    public let keysym: UInt32
    public let kind: Kind
    public init(_ title: String, symbol: String? = nil, _ keysym: UInt32, kind: Kind = .key) {
        self.id = "\(keysym)-\(title)"; self.title = title; self.symbol = symbol; self.keysym = keysym; self.kind = kind
    }

    // よく使うキー（字は短く、印は SF Symbols）
    public static let esc = KeyCap("esc", KeyMap.XK.Escape)
    public static let tab = KeyCap("tab", symbol: "arrow.right.to.line", KeyMap.XK.Tab)
    public static let cmd = KeyCap("⌘", symbol: "command", KeyMap.XK.Super_L, kind: .mod)
    public static let opt = KeyCap("⌥", symbol: "option", KeyMap.XK.Alt_L, kind: .mod)
    public static let ctrl = KeyCap("⌃", symbol: "control", KeyMap.XK.Control_L, kind: .mod)
    public static let shift = KeyCap("⇧", symbol: "shift", KeyMap.XK.Shift_L, kind: .mod)
    public static let left = KeyCap("←", symbol: "arrow.left", KeyMap.XK.Left)
    public static let up = KeyCap("↑", symbol: "arrow.up", KeyMap.XK.Up)
    public static let down = KeyCap("↓", symbol: "arrow.down", KeyMap.XK.Down)
    public static let right = KeyCap("→", symbol: "arrow.right", KeyMap.XK.Right)
    public static let backspace = KeyCap("⌫", symbol: "delete.left", KeyMap.XK.BackSpace)
    public static let enter = KeyCap("⏎", symbol: "return", KeyMap.XK.Return)
    // 「もっと」の行（2026-12-04 点検・前回の 11：前へ消す・Home・End・PageUp/Down・F キーが画面に無かった）
    public static let forwardDelete = KeyCap("⌦", symbol: "delete.right", KeyMap.XK.Delete)
    public static let home = KeyCap("home", symbol: "arrow.up.to.line", KeyMap.XK.Home)
    public static let end = KeyCap("end", symbol: "arrow.down.to.line", KeyMap.XK.End)
    public static let pageUp = KeyCap("pg↑", symbol: "arrow.up.doc", KeyMap.XK.Prior)
    public static let pageDown = KeyCap("pg↓", symbol: "arrow.down.doc", KeyMap.XK.Next)
    public static let functionKeys: [KeyCap] = (0..<12).map { KeyCap("F\($0 + 1)", KeyMap.XK.F1 + UInt32($0)) }
}

/// 帯の幅に必ず収める並べ方（1 行に入る数を幅から決め、行の数をそろえて均等に置く）
public struct KeyGridLayout: Layout {
    public var minKey: CGFloat = 40
    public var spacing: CGFloat = 6
    public var keyHeight: CGFloat = 38

    public init(minKey: CGFloat = 40, spacing: CGFloat = 6, keyHeight: CGFloat = 38) {
        self.minKey = minKey; self.spacing = spacing; self.keyHeight = keyHeight
    }

    /// 行の数と 1 行の数
    func shape(width w: CGFloat, count n: Int) -> (rows: Int, perRow: Int) {
        guard n > 0 else { return (0, 0) }
        let fit = max(1, Int(((w + spacing) / (minKey + spacing)).rounded(.down)))
        let rows = Int((Double(n) / Double(fit)).rounded(.up))
        let perRow = Int((Double(n) / Double(rows)).rounded(.up))
        return (rows, perRow)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? CGFloat(subviews.count) * (minKey + spacing)
        let s = shape(width: w, count: subviews.count)
        return CGSize(width: w, height: CGFloat(s.rows) * keyHeight + CGFloat(max(0, s.rows - 1)) * spacing)
    }

    public func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let s = shape(width: b.width, count: subviews.count)
        guard s.perRow > 0 else { return }
        let keyW = (b.width - CGFloat(s.perRow - 1) * spacing) / CGFloat(s.perRow)
        for (i, v) in subviews.enumerated() {
            let r = i / s.perRow, c = i % s.perRow
            let p = CGPoint(x: b.minX + CGFloat(c) * (keyW + spacing), y: b.minY + CGFloat(r) * (keyHeight + spacing))
            v.place(at: p, anchor: .topLeading, proposal: ProposedViewSize(width: keyW, height: keyHeight))
        }
    }
}

/// キーの帯。押すと onKey（ふつうのキー）か onMod（⌘⌥⌃⇧：押すと次のキーまで押したまま・もう一度で離す）
public struct KeyCapStrip: View {
    let keys: [KeyCap]
    let sticky: Set<UInt32>
    let onKey: (UInt32) -> Void
    let onMod: (UInt32) -> Void
    var dark = false
    /// 1 行に並べ、入りきらない時は横に滑らせる（12/15 本人「2行になっているコマンドボタンのやつは横スライドになっていいので1行にして」）。
    /// 入りきる時は幅いっぱいに均等に広げる（滑らない）
    var oneRow = false
    static let rowKey: CGFloat = 44
    static let rowSpacing: CGFloat = 6
    static let rowHeight: CGFloat = 38

    public init(_ keys: [KeyCap], sticky: Set<UInt32>, dark: Bool = false, oneRow: Bool = false,
                onKey: @escaping (UInt32) -> Void, onMod: @escaping (UInt32) -> Void) {
        self.keys = keys; self.sticky = sticky; self.dark = dark; self.oneRow = oneRow; self.onKey = onKey; self.onMod = onMod
    }

    public var body: some View {
        if oneRow {
            GeometryReader { g in
                // 並びの名前（id）は変えない＝押したままの印が替わっても、滑らせた位置は左へ戻らない
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.rowSpacing) {
                        ForEach(keys) { k in cap(k).frame(minWidth: Self.rowKey, maxWidth: .infinity) }
                    }
                    .frame(minWidth: g.size.width, minHeight: Self.rowHeight, maxHeight: Self.rowHeight)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
            .frame(height: Self.rowHeight)
        } else {
            KeyGridLayout {
                ForEach(keys) { k in cap(k) }
            }
        }
    }

    private func cap(_ k: KeyCap) -> some View {
        let on = k.kind == .mod && sticky.contains(k.keysym)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if k.kind == .mod { onMod(k.keysym) } else { onKey(k.keysym) }
        } label: {
            Group {
                if let s = k.symbol { Image(systemName: s).font(.system(size: 16, weight: .semibold)) }
                else { Text(k.title).font(.system(size: 15, weight: .semibold, design: .rounded)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(KeyCapStyle(on: on, dark: dark))
        .accessibilityLabel(k.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// キーの見た目：角の丸い板。押している間は濃く、押したままの修飾キーは色で塗る
struct KeyCapStyle: ButtonStyle {
    let on: Bool
    let dark: Bool
    func makeBody(configuration c: Configuration) -> some View {
        let base: Color = dark ? .white.opacity(0.14) : Color(uiColor: .secondarySystemFill)
        let pressed: Color = dark ? .white.opacity(0.32) : Color(uiColor: .systemGray3)
        c.label
            .foregroundStyle(on ? Color.white : (dark ? Color.white : Color.primary))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(on ? Color.accentColor : (c.isPressed ? pressed : base)))
            .scaleEffect(c.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: c.isPressed)
    }
}
#endif
