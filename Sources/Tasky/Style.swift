import AppKit

/// 색은 여기서만 정한다(값: design.md '색 토큰'). 화면 색과 '대비 높이기'에 따라 바뀐다.
/// 예외: 곰 그림, 카테고리 색, 캡처 편집의 그리는 색, 싱잉볼.
enum Style {
    enum Token: CaseIterable { case win, group, hover, line, ink, ink2, ctl, accent, onAccent, accentText, event, now, done, ring, on, knob, off }

    /// 밝은 · 어두운 · 밝은 + 대비 높이기 · 어두운 + 대비 높이기
    static func hex(_ t: Token) -> [UInt32] {
        switch t {
        case .win: [0xF5F5F7, 0x202024, 0xFFFFFF, 0x101012]
        case .group: [0xFFFFFF, 0x2C2C31, 0xFFFFFF, 0x1C1C20]
        case .hover: [0xE9E9ED, 0x38383F, 0xE3E3E8, 0x34343B]
        case .line: [0xDADAE0, 0x3C3C44, 0x6B6B75, 0x9A9AA5]
        case .ink: [0x1B1B1F, 0xF2F2F4, 0x000000, 0xFFFFFF]
        case .ink2: [0x55555E, 0xB4B4BC, 0x38383F, 0xDEDEE4]
        case .ctl: [0x777782, 0x8E8E99, 0x44444C, 0xD0D0D8]
        case .accent: [0xF59E0B, 0xF59E0B, 0xF59E0B, 0xFFB02E]
        case .onAccent: [0x1C1300, 0x1C1300, 0x000000, 0x000000]
        case .accentText: [0x8A4F00, 0xFFB84D, 0x6B3C00, 0xFFC869]
        case .event: [0xB86E00, 0xF59E0B, 0x8A4F00, 0xFFB02E]
        case .now: [0xC22318, 0xFF8A80, 0x9B1209, 0xFFA39B]
        case .done: [0x13703A, 0x62D08E, 0x0B5429, 0x86E5AB]
        case .ring: [0x0A5FD9, 0x6BA4FF, 0x0046AD, 0x9CC3FF]
        case .on: [0xB86E00, 0xF59E0B, 0x8A4F00, 0xFFB02E]
        case .knob: [0xFFFFFF, 0x1C1300, 0xFFFFFF, 0x000000]
        case .off: [0x7E7E88, 0x85858F, 0x5C5C66, 0xA2A2AD]
        }
    }
    static let win = color(.win), group = color(.group), hover = color(.hover), line = color(.line)
    static let ink = color(.ink), ink2 = color(.ink2), ctl = color(.ctl)
    static let accent = color(.accent), onAccent = color(.onAccent), accentText = color(.accentText)
    static let event = color(.event), now = color(.now), done = color(.done), ring = color(.ring)
    static let on = color(.on), knob = color(.knob), off = color(.off)

    /// 나무 팻말(집중). 자리 비움 표시의 나무판과 같은 색이고 화면 색을 따르지 않는다
    static let signEdge = rgb(0x8A5A24), signFace = rgb(0xF6E3BD), signInk = rgb(0x2B1A05)

    static var moreContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    /// 유리 대신 창 바탕색으로 채울 때
    static var solid: Bool { moreContrast || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }

    private static func color(_ t: Token) -> NSColor {
        let v = hex(t).map(rgb)
        return NSColor(name: nil) { v[(isDark($0) ? 1 : 0) + (moreContrast ? 2 : 0)] }
    }
    static func rgb(_ h: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
    }
    static func isDark(_ a: NSAppearance) -> Bool { a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// 층 색은 그때 화면 색으로 굳는다. 앱의 화면 색으로 칠한다
    static func paint(_ v: NSView, fill: NSColor? = nil, border: NSColor? = nil) {
        NSApplication.shared.effectiveAppearance.performAsCurrentDrawingAppearance {
            v.wantsLayer = true
            v.layer?.backgroundColor = fill?.cgColor
            if let border { v.layer?.borderColor = border.cgColor }
        }
    }

    /// 글자 대비(WCAG)
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func lum(_ h: UInt32) -> Double {
            let c = [h >> 16 & 255, h >> 8 & 255, h & 255].map { v -> Double in let s = Double(v) / 255; return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

/// 불투명 창 바탕(win + 경계선). 화면 색이나 '대비 높이기'가 바뀌면 다시 칠한다.
class SolidView: NSView {
    var fill = Style.win, edge = Style.line
    private var note: Any?
    init(frame: CGRect, cornerRadius: CGFloat) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        autoresizingMask = [.width, .height]
        note = NotificationCenter.default.addObserver(forName: Theme.changedNote, object: nil, queue: .main) { [weak self] _ in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let note { NotificationCenter.default.removeObserver(note) } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = edge.cgColor
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
/// 고른 줄을 accent로 칠하고, 그 위 글과 그림은 onAccent로 바꾼다
final class AccentRow: NSTableRowView {
    private let saved = NSMapTable<NSView, NSColor>.weakToStrongObjects()
    override var isSelected: Bool { didSet { recolor(self) } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func didAddSubview(_ subview: NSView) { super.didAddSubview(subview); recolor(subview) }
    override func drawSelection(in dirtyRect: NSRect) {
        Style.accent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
    private func recolor(_ v: NSView) {
        func swap(_ now: NSColor?, _ set: (NSColor?) -> Void) {
            if isSelected {
                if saved.object(forKey: v) == nil, let now { saved.setObject(now, forKey: v) }
                set(Style.onAccent)
            } else if let old = saved.object(forKey: v) { set(old); saved.removeObject(forKey: v) }
        }
        switch v {
        case let f as NSTextField: swap(f.textColor) { f.textColor = $0 }
        case let i as NSImageView: swap(i.contentTintColor) { i.contentTintColor = $0 }
        case let b as NSButton: swap(b.contentTintColor) { b.contentTintColor = $0 }
        default: break
        }
        v.subviews.forEach(recolor)
    }
}