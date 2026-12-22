import AppKit

/// 새 기능들이 같이 쓰는 창(폭 380, 불투명): 곰 위에 뜨고 Esc나 ✕로 닫는다. 앱을 앞으로 부르지 않는다.
/// 같은 자리(slot)에는 하나만 있고, 다른 자리의 창과 겹치면 그 위로 비켜 선다.
final class Card: NSObject {
    static let width: CGFloat = 380, inner: CGFloat = 348
    /// 알림(due)은 고르는 창(pick)이 열려 있어도 따로 뜬다
    enum Slot { case pick, due, back, sleep }
    private(set) static var open: [Slot: Card] = [:]

    /// 칸 하나: 위 칸과의 간격과 높이
    struct Part { var view: NSView; var height: CGFloat; var gap: CGFloat = 0 }

    private let slot: Slot, title: String
    let panel: FloatingPanel
    private var monitor: Any?
    private let onClose: () -> Void

    /// `typing`: 열자마자 글을 받을 칸. nil이면 키를 받지 않고 띄운다(치던 글이 끊기지 않게)
    static func show(_ slot: Slot, _ title: String, _ parts: [Part], key: Bool = true, typing: FieldBox? = nil, onClose: @escaping () -> Void = {}) {
        let old = open[slot]
        let c = Card(slot, title, parts, near: old?.panel.frame, onClose: onClose)
        open[slot] = c
        old?.tearDown()
        c.panel.orderFrontRegardless()
        if key { c.panel.makeKey() }
        if let typing { c.panel.makeFirstResponder(typing.field) }
        NSAccessibility.post(element: c.panel, notification: .announcementRequested, userInfo: [.announcement: title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// 단추로 끝냈을 때. onClose는 부르지 않는다
    static func dismiss(_ slot: Slot) { open.removeValue(forKey: slot)?.tearDown() }
    static func isOpen(_ slot: Slot) -> Bool { open[slot] != nil }
    static func title(_ slot: Slot) -> String? { open[slot]?.title }

    static func content(_ title: String, _ parts: [Part], close: @escaping () -> Void) -> NSView {
        let h = 16 + 24 + 12 + parts.reduce(0) { $0 + $1.gap + $1.height } + 16
        let root = Root(frame: CGRect(x: 0, y: 0, width: width, height: h), cornerRadius: 16)
        let t = label(title, 17, Style.ink, .bold); t.frame = CGRect(x: 16, y: 16, width: inner - 34, height: 24)
        let x = CloseButton(close); x.frame = CGRect(x: width - 16 - 28, y: 14, width: 28, height: 28)
        root.addSubview(t); root.addSubview(x)
        var y: CGFloat = 52
        for p in parts { y += p.gap; p.view.frame = CGRect(x: 16, y: y, width: inner, height: p.height); root.addSubview(p.view); y += p.height }
        return root
    }

    private init(_ slot: Slot, _ title: String, _ parts: [Part], near old: CGRect?, onClose: @escaping () -> Void) {
        self.slot = slot; self.title = title; self.onClose = onClose
        panel = FloatingPanel(size: CGSize(width: Self.width, height: 100))
        super.init()
        panel.keyable = true; panel.hasShadow = true
        let v = Self.content(title, parts) { [weak self] in self?.close() }
        let size = v.frame.size   // 창에 넣으면 창 크기로 바뀌므로 먼저 재 둔다
        panel.setContentSize(size)
        panel.contentView = v
        let p = Actions.place()
        var f = MainPlace.frame(size: size, spot: p.spot, body: p.body, in: p.visible, saved: nil, screens: []).frame
        if let old { f = MainPlace.resized(old, to: size, pinTop: p.spot == .menuBar, in: p.visible) }
        else { for o in Self.open.values where o.panel.frame.intersects(f) { f.origin.y = o.panel.frame.maxY + 8 } }
        panel.setFrame(MainPlace.clamp(f, in: p.visible), display: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel, e.keyCode == 53, (self.panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return e }
            self.close(); return nil
        }
    }
    private func tearDown() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; panel.orderOut(nil) }
    private func close() { if Self.open[slot] === self { Self.open[slot] = nil }; tearDown(); onClose() }

    private final class Root: SolidView { override var isFlipped: Bool { true } }
    private final class CloseButton: Canvas {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func paint() {
            if hovering(bounds) { fill(bounds, 8, Style.hover) }
            let p = NSBezierPath(); p.lineWidth = 1.5; p.lineCapStyle = .round
            for s in [-1.0, 1.0] { p.move(to: CGPoint(x: bounds.midX - 4.5 * s, y: bounds.midY - 4.5)); p.line(to: CGPoint(x: bounds.midX + 4.5 * s, y: bounds.midY + 4.5)) }
            Style.ink2.setStroke(); p.stroke()
            hit(bounds, "닫기", run)
        }
    }

    // MARK: 칸

    static func label(_ s: String, _ size: CGFloat = 13, _ color: NSColor = Style.ink, _ weight: NSFont.Weight = .regular) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .monospacedDigitSystemFont(ofSize: size, weight: weight); l.textColor = color; l.isSelectable = false
        l.lineBreakStrategy = .hangulWordPriority
        return l
    }
    static func text(_ s: String, _ size: CGFloat = 12, _ color: NSColor = Style.ink2, _ weight: NSFont.Weight = .regular, gap: CGFloat = 0) -> Part {
        let l = label(s, size, color, weight)
        return Part(view: l, height: ceil(l.sizeThatFits(CGSize(width: inner, height: 1000)).height), gap: gap)
    }
    static func heading(_ s: String, first: Bool = false) -> Part { text(s, 12, Style.ink2, .semibold, gap: first ? 0 : 14) }
    static func field(_ f: FieldBox) -> Part { Part(view: f, height: 34, gap: 6) }
    /// 입력칸 옆에 단추
    static func field(_ f: FieldBox, _ b: PillButton) -> Part {
        let v = NSView(), w = b.intrinsicContentSize.width + 6
        f.frame = CGRect(x: 0, y: 0, width: inner - w - 6, height: 34); b.frame = CGRect(x: inner - w, y: 0, width: w, height: 34)
        v.addSubview(f); v.addSubview(b)
        return Part(view: v, height: 34, gap: 8)
    }
    /// 단추 여러 개(넘치면 다음 줄)
    static func chips(_ list: [PillButton]) -> Part {
        let v = Flip(); var x: CGFloat = 0, y: CGFloat = 0
        for b in list {
            let w = b.intrinsicContentSize.width + 6
            if x > 0, x + w > inner { x = 0; y += 38 }
            b.frame = CGRect(x: x, y: y, width: w, height: 32); v.addSubview(b); x += w + 6
        }
        return Part(view: v, height: y + 32, gap: 6)
    }
    /// 아래 오른쪽 단추 줄
    static func end(_ list: [PillButton], gap: CGFloat = 16) -> Part {
        let v = NSView(); var x = inner
        for b in list.reversed() { let w = b.intrinsicContentSize.width + 6; x -= w; b.frame = CGRect(x: x, y: 0, width: w, height: 32); v.addSubview(b); x -= 8 }
        return Part(view: v, height: 32, gap: gap)
    }
    private final class Flip: NSView { override var isFlipped: Bool { true } }

    /// 그림 · 이름 · 아랫줄 · 단추
    static func item(_ symbol: String, _ title: String, _ sub: String, bad: Bool = false, wrap: Bool = false, subFirst: Bool = false, button: (String, () -> Void)? = nil, gap: CGFloat = 0) -> Part {
        let r = Row(); r.symbol = symbol; r.title = title; r.sub = sub; r.bad = bad; r.subFirst = subFirst; r.action = button
        let t = Canvas.text(title, 13, Style.ink, .semibold, wrap: wrap)
        let h = wrap ? max(18, Canvas.height(t, inner - 24 - (symbol.isEmpty ? 0 : 30))) : 18
        r.wrapped = wrap ? h : nil
        return Part(view: r, height: 20 + h + (sub.isEmpty ? 0 : 17), gap: gap)
    }
    private final class Row: Canvas {
        var symbol = "", title = "", sub = "", bad = false, subFirst = false, wrapped: CGFloat?, action: (String, () -> Void)?
        override func paint() {
            fill(bounds, 10, Style.group)
            if Style.moreContrast { stroke(bounds, 10, Style.line) }
            var x: CGFloat = 12
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular).applying(.init(paletteColors: [Style.ink2]))) {
                img.draw(in: CGRect(x: 22 - img.size.width / 2, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x = 42
            }
            var right = bounds.width - 12
            if let a = action { right = button(a.0, x: right, mid: bounds.midY, right: true, .plain, a.1).minX - 10 }
            let th = wrapped ?? 18, top: CGFloat = subFirst && !sub.isEmpty ? 27 : 10
            let t = Self.text(title, 13, Style.ink, .semibold, wrap: wrapped != nil)
            if wrapped != nil { t.draw(with: CGRect(x: x, y: top, width: right - x, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
            else { line(t, x: x, mid: top + 9, max: right - x) }
            line(Self.text(sub, 12, bad ? Style.now : Style.ink2, bad ? .semibold : .regular), x: x, mid: subFirst ? 18 : top + th + 9, max: right - x)
        }
    }
}