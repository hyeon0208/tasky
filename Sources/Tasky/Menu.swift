import AppKit
import Carbon

/// F34 세로 메뉴 자리(순수 계산, 자체 검사 대상). 여는 방향: Dock↑ · 메뉴 막대↓ · 위↓ · 왼쪽→ · 오른쪽← · 바탕화면 펫은 위(모자라면 아래)
enum MenuPlace {
    static let gap: CGFloat = 6
    static func frame(spot: Spot, body: CGRect, size: CGSize, in v: CGRect) -> CGRect {
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, v.minX + 8), v.maxX - size.width - 8) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, v.minY + 8), v.maxY - size.height - 8) }
        let above = CGRect(x: clampX(body.midX - size.width / 2), y: clampY(body.maxY + gap), width: size.width, height: size.height)
        let below = CGRect(x: clampX(body.midX - size.width / 2), y: clampY(body.minY - gap - size.height), width: size.width, height: size.height)
        switch spot {
        case .dock: return above
        case .menuBar, .top: return below
        case .left: return CGRect(x: clampX(body.maxX + gap), y: clampY(body.maxY - size.height), width: size.width, height: size.height)
        case .right: return CGRect(x: clampX(body.minX - gap - size.width), y: clampY(body.maxY - size.height), width: size.width, height: size.height)
        case .free: return body.maxY + gap + size.height <= v.maxY - 8 ? above : below
        }
    }
}

/// F34 곰 왼쪽 클릭 동작(설정 '일반', 모든 펫 공통). id는 저장값이라 바꾸지 않는다(할 일은 `Actions.clicks`), "menu" = 메뉴 열기
enum ClickAction {
    static let key = "clickAction"
    static let menu = "menu"
    static let choices: [(id: String, title: String)] = [
        ("today", "투데이뷰"), (menu, "메뉴 열기"), ("write", "할 일 적기"), ("quickrun", "기능 찾기"),
        ("drawer", "폴더 서랍"), ("capture", "오늘 찍은 캡처"), ("awake", "계속 켜 두기 켜고 끄기"), ("settings", "설정"),
    ]
    static var current: String {
        get { UserDefaults.standard.string(forKey: key).flatMap { k in choices.contains { $0.id == k } ? k : nil } ?? "today" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// F34 세로 메뉴(design 60): 캐릭터를 누르면. 리퀴드 글래스, 구분선으로 2묶음, 오른쪽 숫자 키(1~9, 0 = 10번째).
/// 앱 전체에서 하나만 열린다(다른 펫에서 열면 앞의 것이 닫힘). Esc·바깥 클릭으로 닫힘, 줄을 끌어 같은 묶음 안에서 순서 바꾸기(F21 `RingOrder`).
final class MenuList: NSObject {
    static let shared = MenuList()
    struct Item {
        let id: String
        let title: String
        let symbol: String
        /// 아직 없는 기능(뒤 단계)이면 nil = 흐리게
        let action: (() -> Void)?
    }

    private var panel: FloatingPanel?
    private var monitors: [Any] = []
    private var groups: [[Item]] = []
    private(set) weak var owner: AnyObject?
    private weak var ownerWindow: NSWindow?
    var isOpen: Bool { panel != nil }
    var onClose: () -> Void = {}

    static let width: CGFloat = 240, rowHeight: CGFloat = 32, pad: CGFloat = 6, sepHeight: CGFloat = 9

    /// 같은 펫에서 다시 누르면 닫고, 다른 펫이면 그쪽에서 다시 연다
    func toggle(owner: AnyObject, window: NSWindow, groups: [[Item]], place: (CGSize) -> CGRect) {
        if isOpen, self.owner === owner { close(); return }
        open(owner: owner, window: window, groups: groups, place: place)
    }

    func open(owner: AnyObject, window: NSWindow, groups: [[Item]], place: (CGSize) -> CGRect) {
        close()
        self.owner = owner; ownerWindow = window
        self.groups = Self.ordered(groups)
        let size = Self.size(self.groups)
        let p = FloatingPanel(size: size)
        p.keyable = true   // 숫자 키·Esc를 받으려고 키 창이 된다(앱을 앞으로 가져오지는 않음)
        p.level = .popUpMenu   // Dock 곰의 창(독 바로 아래 층)보다 위여야 한다. 아래면 겹친 줄의 클릭을 곰의 투명한 창이 가져간다
        p.hasShadow = true
        p.appearance = Theme.current.appearance
        p.contentView = MenuListView(groups: self.groups, size: size) { [weak self] item in self?.pick(item) } onReorder: { [weak self] g in
            self?.saveOrder(g)
        }
        p.setFrame(place(size), display: true)
        panel = p
        p.orderFrontRegardless()
        p.makeKey()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            // 우리 앱의 다른 창(알약·다른 펫)을 눌러도 닫는다. 연 펫은 petClicked에서 토글
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let self, e.window !== self.panel, e.window !== self.ownerWindow { self.close() }
                return e
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                if e.keyCode == 53 { self.close(); return nil }   // Esc
                if let n = Self.digit(Int(e.keyCode)) {
                    let all = self.groups.flatMap { $0 }
                    if n < all.count { self.pick(all[n]) }
                    return nil
                }
                return e
            },
        ].compactMap { $0 }
    }

    func close() {
        guard panel != nil else { return }
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        panel?.orderOut(nil); panel = nil
        owner = nil
        let c = onClose; onClose = {}
        c()
    }

    private func pick(_ item: Item) {
        guard let action = item.action else { NSSound.beep(); return }
        close()
        action()
    }

    /// 숫자 키 → 칸 번호(0부터). 1~9, 0 = 10번째
    static func digit(_ keyCode: Int) -> Int? {
        let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0]
        return codes.firstIndex(of: keyCode)
    }
    static func keyLabel(_ n: Int) -> String { n < 9 ? "\(n + 1)" : n == 9 ? "0" : "" }

    static func size(_ groups: [[Item]]) -> CGSize {
        let rows = groups.reduce(0) { $0 + $1.count }
        return CGSize(width: width, height: pad * 2 + CGFloat(rows) * rowHeight + CGFloat(max(0, groups.count - 1)) * sepHeight)
    }

    /// 저장한 순서(F21 `ringOrder`)를 묶음마다 따로 적용(묶음을 넘어가지 않음)
    static func ordered(_ groups: [[Item]]) -> [[Item]] {
        let saved = UserDefaults.standard.stringArray(forKey: RingOrder.key) ?? []
        return groups.map { g in RingOrder.apply(saved: saved, ids: g.map(\.id)).compactMap { id in g.first { $0.id == id } } }
    }
    private func saveOrder(_ g: [[Item]]) {
        groups = g
        UserDefaults.standard.set(g.flatMap { $0.map(\.id) }, forKey: RingOrder.key)
    }
}

/// 메뉴 줄 그리기·누르기·끌기
private final class MenuListView: NSView {
    private var groups: [[MenuList.Item]]
    private let glass: LiquidGlassView
    private let content = Content()
    private let onPick: (MenuList.Item) -> Void
    private let onReorder: ([[MenuList.Item]]) -> Void
    private var hover: (g: Int, r: Int)?
    private var drag: (g: Int, r: Int, startY: CGFloat, moved: Bool)?

    private final class Content: NSView {
        var paint: () -> Void = {}
        override func draw(_ dirtyRect: NSRect) { paint() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(groups: [[MenuList.Item]], size: CGSize, onPick: @escaping (MenuList.Item) -> Void, onReorder: @escaping ([[MenuList.Item]]) -> Void) {
        self.groups = groups; self.onPick = onPick; self.onReorder = onReorder
        glass = LiquidGlassView(frame: CGRect(origin: .zero, size: size), cornerRadius: 16, theme: .current)
        super.init(frame: CGRect(origin: .zero, size: size))
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        content.paint = { [weak self] in self?.paint() }
        addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 줄 자리(위에서부터)
    private func rowRect(_ g: Int, _ r: Int) -> CGRect {
        var y = bounds.maxY - MenuList.pad
        for i in 0..<g { y -= CGFloat(groups[i].count) * MenuList.rowHeight + MenuList.sepHeight }
        y -= CGFloat(r + 1) * MenuList.rowHeight
        return CGRect(x: MenuList.pad, y: y, width: bounds.width - MenuList.pad * 2, height: MenuList.rowHeight)
    }
    private func hit(_ p: CGPoint) -> (g: Int, r: Int)? {
        for g in groups.indices { for r in groups[g].indices where rowRect(g, r).contains(p) { return (g, r) } }
        return nil
    }

    private func paint() {
        let ink = Theme.current.ink
        var n = 0
        for g in groups.indices {
            if g > 0 {   // 구분선
                let y = rowRect(g - 1, groups[g - 1].count - 1).minY - MenuList.sepHeight / 2
                ink.withAlphaComponent(0.25).setFill()
                CGRect(x: MenuList.pad + 8, y: y, width: bounds.width - (MenuList.pad + 8) * 2, height: 1).fill()
            }
            for r in groups[g].indices {
                let item = groups[g][r], rect = rowRect(g, r)
                let on = item.action != nil
                let picked = on && hover.map { $0 == (g, r) } == true
                if picked {
                    Style.accent.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
                }
                let color = picked ? Style.onAccent : on ? ink : ink.withAlphaComponent(0.35)
                if let img = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 13, weight: .medium).applying(.init(paletteColors: [color]))) {
                    let s = img.size
                    img.draw(in: CGRect(x: rect.minX + 10 + (18 - s.width) / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
                }
                let title = NSAttributedString(string: item.title + (on ? "" : "  (준비 중)"), attributes: [.font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: color])
                let ts = title.size()
                title.draw(at: CGPoint(x: rect.minX + 38, y: rect.midY - ts.height / 2))
                let key = NSAttributedString(string: MenuList.keyLabel(n), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: color])
                let ks = key.size()
                key.draw(at: CGPoint(x: rect.maxX - 12 - ks.width, y: rect.midY - ks.height / 2))
                n += 1
            }
        }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { setHover(hit(convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }
    private func setHover(_ h: (g: Int, r: Int)?) {
        if h?.g != hover?.g || h?.r != hover?.r { hover = h; content.needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let h = hit(p) { drag = (h.g, h.r, p.y, false) }
    }
    /// 줄을 위아래로 끌면 같은 묶음 안에서 자리를 바꾼다(한 줄 높이를 다 넘어야 한 칸. 누르다 조금 미끄러진 것은 클릭)
    override func mouseDragged(with event: NSEvent) {
        guard var d = drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        let steps = Int((d.startY - p.y) / MenuList.rowHeight)
        guard steps != 0 else { return }
        let to = min(max(d.r + steps, 0), groups[d.g].count - 1)
        if to != d.r {
            d.moved = true
            groups[d.g] = RingOrder.move(groups[d.g], from: d.r, to: to)
            d.startY -= CGFloat(to - d.r) * MenuList.rowHeight
            d.r = to
            hover = (d.g, d.r)
            content.needsDisplay = true
        }
        drag = d
    }
    override func mouseUp(with event: NSEvent) {
        defer { drag = nil }
        guard let d = drag else { return }
        if d.moved { onReorder(groups); return }
        let p = convert(event.locationInWindow, from: nil)
        // 같은 줄에서 떼거나, 옆 줄로 조금(반 줄) 미끄러졌으면 누른 줄을 실행한다. 더 멀리 옮겨 떼면 취소
        let same = hit(p).map { $0 == (d.g, d.r) } ?? false
        if same || (bounds.contains(p) && abs(p.y - d.startY) < MenuList.rowHeight / 2) { onPick(groups[d.g][d.r]) }
    }
}