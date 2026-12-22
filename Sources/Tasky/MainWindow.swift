import AppKit

// 합친 창: 투데이뷰 · 모든 할 일 · 집중. 보통 높이의 창이라 다른 앱을 누르면 뒤로 간다. 열 때 앱을 앞으로 부르지 않는다.

/// 합친 창의 자리(순수 계산, 자체 검사 대상)
enum MainPlace {
    /// 곰에서 띄우는 거리: 창이 뒤로 갔을 때 다시 뜨는 알약이 입력칸을 가리지 않게
    static let gap: CGFloat = 40

    static func clamp(_ f: CGRect, in v: CGRect) -> CGRect {
        CGRect(x: max(v.minX + 8, min(f.minX, v.maxX - f.width - 8)), y: max(v.minY + 8, min(f.minY, v.maxY - f.height - 8)), width: f.width, height: f.height)
    }
    /// 옮긴 자리가 있으면 그 자리(화면 안으로), 없으면 곰 옆
    static func frame(size: CGSize, spot: Spot, body: CGRect, in v: CGRect, saved: CGPoint?, screens: [CGRect]) -> (frame: CGRect, moved: Bool) {
        if let saved {
            let f = CGRect(origin: saved, size: size)
            if let s = screens.first(where: { $0.contains(CGPoint(x: f.midX, y: f.midY)) }) { return (clamp(f, in: s), true) }
        }
        let far = spot == .menuBar ? body : body.insetBy(dx: MenuPlace.gap - gap, dy: MenuPlace.gap - gap)
        return (MenuPlace.frame(spot: spot, body: far, size: size, in: v), false)
    }
    /// 탭이나 내용이 바뀌어 크기가 달라질 때: 곰 쪽 변과 가운데는 그대로
    static func resized(_ old: CGRect, to size: CGSize, pinTop: Bool, in v: CGRect) -> CGRect {
        clamp(CGRect(x: old.midX - size.width / 2, y: pinTop ? old.maxY - size.height : old.minY, width: size.width, height: size.height), in: v)
    }
}

final class MainWindow: NSObject {
    static let shared = MainWindow()
    enum Tab: String, CaseIterable {
        case today, all, focus
        var title: String { ["today": "투데이뷰", "all": "모든 할 일", "focus": "집중"][rawValue]! }
    }
    /// 여는 곳(곰 또는 메뉴 막대 아이콘)
    struct Host {
        var place: () -> (spot: Spot, body: CGRect, visible: CGRect)
        var mascot: NSImage?
        var openSettings: () -> Void
    }
    static let changed = Notification.Name("TaskyMainWindowChanged")
    static let narrowKey = "windowOrigin", wideKey = "boardOrigin"
    static let barHeight: CGFloat = 52

    private(set) var tab = Tab.today
    /// 열려 있고 맨 앞(열기·누르기·단축키). 다른 앱의 창을 누르거나 다른 앱으로 바꾸면 거짓
    private(set) var isFront = false { didSet { if isFront != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) } } }
    var isOpen: Bool { panel.isVisible }

    private let panel = FloatingPanel(size: CGSize(width: 400, height: 300))
    private let root = MainRoot(frame: CGRect(x: 0, y: 0, width: 400, height: 300), cornerRadius: 16)
    private let bar = MainBar()
    private let scroll = NSScrollView()
    private let today = TodayView(), all = AllView(), focus = FocusTab()
    private let entry = EntryBox()
    private var toast: NSView?
    private var host: Host?
    private var monitors: [Any] = []
    private var moved = false, pinTop = false
    private var visible = CGRect.zero

    override init() {
        super.init()
        panel.keyable = true
        panel.level = .normal
        panel.isFloatingPanel = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = root
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        [scroll, focus, entry, bar].forEach(root.addSubview)
        bar.window_ = self
        entry.onChange = { [weak self] wasEmpty in
            guard let self else { return }
            if wasEmpty != self.entry.isEmpty { self.reload() } else { self.layout() }
        }
        entry.onSubmit = { [weak self] in self?.submit() }
        today.typing = { [weak self] in self?.entry.isEmpty == false }
        for c in [today, all] as [TaskCanvas] {
            c.onOpenSettings = { [weak self] in self?.host?.openSettings() }
            c.onResize = { [weak self] in self?.layout() }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: TaskStore.changedNote, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        nc.addObserver(forName: FocusSession.changed, object: nil, queue: .main) { [weak self] _ in
            self?.focus.sync()
            if self?.tab == .focus { self?.layout() }   // 집중 중에는 창이 낮다
        }
        nc.addObserver(forName: Theme.changedNote, object: nil, queue: .main) { [weak self] _ in self?.redraw() }
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] n in
            if let w = n.object as? NSWindow, w.delegate is SettingsWindow { self?.isFront = false }   // 설정 창이 위로 왔다
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.isFront = false }
        }
    }

    // MARK: 열고 닫기

    /// 맨 앞에서 같은 탭을 다시 부르면 닫는다. 뒤에 있으면 앞으로 가져온다
    func show(_ t: Tab, typing: Bool = false, host: Host) {
        if isOpen, isFront, tab == t, !typing { close(); return }
        self.host = host
        today.mascot = host.mascot
        if isOpen { select(t) } else {
            tab = t
            entry.problem = nil
            TaskStore.shared.reload()
            reload()
            let p = host.place()
            visible = p.visible
            let saved = UserDefaults.standard.string(forKey: t == .all ? Self.wideKey : Self.narrowKey).map(NSPointFromString)
            let at = MainPlace.frame(size: size(limit: p.visible.height - 16), spot: p.spot, body: p.body, in: p.visible, saved: saved, screens: NSScreen.screens.map(\.visibleFrame))
            moved = at.moved
            if moved { visible = screenArea(at.frame) }
            pinTop = !moved && at.frame.midY < p.body.midY && (p.spot == .menuBar || p.spot == .top || p.spot == .free)
            panel.setFrame(at.frame, display: false)
            layout()
            watch()
        }
        panel.orderFrontRegardless()   // 치던 글이 끊기지 않게 키 창으로 만들지는 않는다
        isFront = true
        if typing, entry.isEnabled {
            panel.makeKey()
            panel.makeFirstResponder(entry.textView)
        }
    }

    func close() {
        guard isOpen else { return }
        TaskEditor.shared.close()
        all.commitEditing()
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        toast?.removeFromSuperview(); toast = nil
        panel.orderOut(nil)
        focus.update()
        isFront = false
    }

    func select(_ t: Tab) {
        guard t != tab else { return }
        TaskEditor.shared.close()
        all.commitEditing()
        tab = t
        scroll.documentView = nil
        reload()
        panel.makeFirstResponder(nil)
    }

    private func watch() {
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.goBehind() },
            NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                if let self, e.window === self.panel { self.panel.orderFrontRegardless(); self.isFront = true }
                return e
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                return self.key(e) ? nil : e
            },
        ].compactMap { $0 }
    }

    /// 다른 앱의 보통 창을 누르면 그 창 바로 뒤로 간다(macOS가 저절로 보내지 않는 경우가 있다). Dock·메뉴 막대를 누른 것은 아니다
    private func goBehind() {
        let n = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard n > 0, n != panel.windowNumber,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(n)) as? [[String: Any]])?.first,
              info[kCGWindowLayer as String] as? Int == 0 else { return }
        panel.order(.below, relativeTo: n)
        isFront = false
    }

    private func key(_ e: NSEvent) -> Bool {
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if e.keyCode == 53 {   // Esc: 적던 글이 있으면 먼저 비운다
            if all.cancelEditing() { return true }
            if tab == .today, !entry.isEmpty { entry.text = ""; reload() } else { close() }
            return true
        }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad])
        if tab == .today, mods == .command, let k = e.charactersIgnoringModifiers.flatMap(Int.init), (1...8).contains(k) {
            let list = today.data.today.todos
            if k <= list.count { today.finish(list[k - 1]) } else { NSSound.beep() }
            return true
        }
        if tab == .focus, mods.isEmpty || mods == .function { return focus.key(e.keyCode) }
        return false
    }

    // MARK: 내용

    /// 누르거나 끄는 중이면 손을 뗀 뒤에 다시 그린다(누르는 중에 줄이 바뀌면 클릭이 엉뚱한 줄로 간다)
    private var waitingUp = false
    func reload() {
        guard isOpen || panel.contentView != nil else { return }
        if NSEvent.pressedMouseButtons & 1 != 0, isFront {
            guard !waitingUp else { return }
            waitingUp = true
            afterUp()
            return
        }
        let d = TaskSnapshot.load()
        today.data = d; all.data = d
        entry.isEnabled = d.access == .ok
        entry.placeholder = d.access == .ok ? "할 일 적기. “3시까지”는 마감, “3시”는 일정" : d.access == .off ? "켜면 적을 수 있어요" : "권한을 켜면 적을 수 있어요"
        entry.stackName = d.stackHome?.name
        focus.update()
        layout()
    }
    private func afterUp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            if NSEvent.pressedMouseButtons & 1 != 0 { self.afterUp(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.waitingUp = false; self.reload() }   // 손 뗌이 줄에 먼저 닿게
        }
    }
    private func redraw() { root.needsDisplay = true; for v in [bar, today, all, focus, entry] as [NSView] { v.needsDisplay = true }; focus.update() }

    private var canvas: TaskCanvas? { tab == .today ? today : tab == .all ? all : nil }

    private func size(limit: CGFloat) -> CGSize {
        let wide = visible == .zero ? NSScreen.main?.visibleFrame ?? .zero : visible
        switch tab {
        case .focus: return CGSize(width: min(400, wide.width - 24), height: FocusSession.shared.isOn ? 186 : 236)
        case .all: return CGSize(width: min(1180, wide.width - 24), height: min(690, limit))
        case .today:
            let w = min(400, wide.width - 24)
            entry.fit(width: w)
            return CGSize(width: w, height: min(limit, Self.barHeight + today.contentHeight(width: w) + entry.frame.height))
        }
    }

    /// 크기를 다시 재고 칸을 놓는다
    func layout() {
        let old = panel.frame
        let limit = max(320, pinTop ? old.maxY - visible.minY - 8 : visible.maxY - 8 - old.minY)
        let s = size(limit: tab == .all ? visible.height - 16 : limit)
        let f = MainPlace.resized(old, to: s, pinTop: pinTop, in: visible == .zero ? old.insetBy(dx: -2000, dy: -2000) : visible)
        if f != old { panel.setFrame(f, display: true) }
        root.frame = CGRect(origin: .zero, size: f.size)
        bar.frame = CGRect(x: 0, y: 0, width: s.width, height: Self.barHeight)
        bar.needsDisplay = true
        entry.isHidden = tab != .today
        focus.isHidden = tab != .focus
        scroll.isHidden = tab == .focus
        focus.frame = CGRect(x: 0, y: Self.barHeight, width: s.width, height: s.height - Self.barHeight)
        if let c = canvas {
            let foot = tab == .today ? entry.frame.height : 0
            if tab == .today { entry.fit(width: s.width); entry.setFrameOrigin(CGPoint(x: 0, y: s.height - foot)) }
            scroll.frame = CGRect(x: 0, y: Self.barHeight, width: s.width, height: max(0, s.height - Self.barHeight - foot))
            if scroll.documentView !== c { scroll.documentView = c }
            c.minHeight = scroll.frame.height
            c.setFrameSize(CGSize(width: s.width, height: max(scroll.frame.height, c.contentHeight(width: s.width))))
            c.needsDisplay = true
        }
        placeToast()
    }

    /// 줄마다 하나씩 넣는다. 실패한 줄은 남겨 둔다
    private func submit() {
        let store = TaskStore.shared
        var failed: [String] = []
        entry.problem = nil
        for line in entry.lines {
            let (r, kind) = entry.parsed(line)
            let err: String?
            switch kind {
            case .event: err = store.add(title: r.title, date: r.date, hasTime: r.hasTime, asEvent: store.canAddEvent)
            case .deadline: err = store.add(title: r.title, date: r.date, hasTime: r.hasTime, asEvent: false)
            case .today: err = store.add(title: r.title, date: Calendar.current.startOfDay(for: Date()), hasTime: false, asEvent: false)
            case .queue: err = store.add(title: r.title, date: nil, hasTime: false, asEvent: false, list: store.stackHome)
            }
            if let err { failed.append(line); entry.problem = entry.problem ?? err }
        }
        if !failed.isEmpty { NSSound.beep() }
        entry.text = failed.joined(separator: "\n")
        reload()
        panel.makeFirstResponder(entry.textView)
    }

    // MARK: 자리

    fileprivate var showsHome: Bool { moved }
    fileprivate var showsAdd: Bool { tab == .all && [.ok].contains(all.data.access) }
    fileprivate func addCategory() { host?.openSettings() }
    private func screenArea(_ f: CGRect) -> CGRect {
        (NSScreen.screens.first { $0.frame.contains(CGPoint(x: f.midX, y: f.midY)) } ?? panel.screen ?? NSScreen.main)?.visibleFrame ?? visible
    }

    fileprivate func dragged(to origin: CGPoint) { panel.setFrameOrigin(origin) }
    fileprivate func dragStart() -> CGPoint { TaskEditor.shared.close(); return panel.frame.origin }
    fileprivate func dragEnded() {
        visible = screenArea(panel.frame)
        let f = MainPlace.clamp(panel.frame, in: visible)
        panel.setFrame(f, display: true)
        moved = true; pinTop = false
        UserDefaults.standard.set(NSStringFromPoint(f.origin), forKey: tab == .all ? Self.wideKey : Self.narrowKey)
        layout()
    }
    /// '곰 옆으로': 옮긴 자리를 잊는다
    fileprivate func goHome() {
        guard let p = host?.place() else { return }
        UserDefaults.standard.removeObject(forKey: Self.narrowKey); UserDefaults.standard.removeObject(forKey: Self.wideKey)
        visible = p.visible; moved = false
        let f = MainPlace.frame(size: panel.frame.size, spot: p.spot, body: p.body, in: p.visible, saved: nil, screens: []).frame
        pinTop = f.midY < p.body.midY && (p.spot == .menuBar || p.spot == .top || p.spot == .free)
        panel.setFrame(f, display: true)
        layout()
    }

    // MARK: 짧은 안내

    /// 창 아래쪽에 4초. 창이 맨 앞이 아니면 거짓(화면 아래 안내가 대신한다)
    @discardableResult
    func say(_ text: String, undo: (() -> Void)? = nil) -> Bool {
        guard isOpen, isFront else { return false }
        toast?.removeFromSuperview()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13); label.textColor = Style.ink; label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var box: ToastBox?
        var views: [NSView] = [label]
        if let undo { views.append(PillButton("되돌리기", primary: false, size: 12) { [weak self] in undo(); box?.removeFromSuperview(); self?.toast = nil }) }
        let b = ToastBox(views)
        box = b; toast = b
        root.addSubview(b)
        placeToast()
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        Ticker.once("짧은 안내 닫기", DoneToast.duration) { [weak self] _ in if self?.toast === b { b.removeFromSuperview(); self?.toast = nil } }
        return true
    }
    private func placeToast() {
        guard let b = toast else { return }
        let w = min(b.fittingSize.width, root.bounds.width - 16)
        b.frame = CGRect(x: ((root.bounds.width - w) / 2).rounded(), y: root.bounds.height - 24 - 38, width: w, height: 38)
    }

    // 자체 검사·그림 확인용
    var content: NSView { root }
}

private final class MainRoot: SolidView { override var isFlipped: Bool { true } }

/// 누르는 곳은 단추뿐이고 나머지는 아래로 통과한다(되돌리기 띠가 끌어 놓기를 막지 않게)
private final class ToastBox: NSStackView {
    init(_ views: [NSView]) {
        super.init(frame: .zero)
        views.forEach(addArrangedSubview)
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 6, left: 13, bottom: 6, right: views.count > 1 ? 8 : 13)
        wantsLayer = true
        layer?.cornerRadius = 10; layer?.borderWidth = 1
        Style.paint(self, fill: Style.group, border: Style.ctl)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) as? NSButton }
}

// MARK: - 그리는 바탕

/// 그리면서 누를 자리를 함께 모으는 뷰. 커서를 올린 자리는 다시 그릴 때 본다
class Canvas: NSView {
    struct Hit { var rect: CGRect; var label: String; var role: NSAccessibility.Role; var run: () -> Void }
    private(set) var hits: [Hit] = []
    private(set) var mouse: CGPoint?
    /// 옆으로 넘기는 칸 안에서 그릴 때 보이는 부분
    var clip: CGRect?
    private var pressed: CGRect?

    override var isFlipped: Bool { true }
    func paint() {}
    override func draw(_ dirtyRect: NSRect) { hits = []; clip = nil; paint() }

    func hit(_ r: CGRect, _ label: String, role: NSAccessibility.Role = .button, _ run: @escaping () -> Void) {
        let v = clip.map(r.intersection) ?? r
        if !v.isNull, !v.isEmpty { hits.append(Hit(rect: v, label: label, role: role, run: run)) }
    }
    func hovering(_ r: CGRect) -> Bool { mouse.map { r.contains($0) && clip?.contains($0) != false } ?? false }
    func top(_ p: CGPoint) -> Hit? { hits.last { $0.rect.contains(p) } }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    private func move(_ p: CGPoint?) { mouse = p; needsDisplay = true }
    override func mouseMoved(with event: NSEvent) { move(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { move(nil) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = top(convert(event.locationInWindow, from: nil))?.rect }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { pressed = nil }
        if let h = top(p), h.rect == pressed { h.run() }
    }

    // 화면 읽기(VoiceOver)
    private final class Element: NSAccessibilityElement {
        var run: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { run(); return true }
    }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        hits.map { h in
            let e = Element()
            e.setAccessibilityRole(h.role); e.setAccessibilityLabel(h.label); e.setAccessibilityParent(self)
            e.setAccessibilityFrame(window?.convertToScreen(convert(h.rect, to: nil)) ?? .zero)
            e.run = h.run
            return e
        } + (subviews as [Any])
    }

    // MARK: 그리기 도구

    static func text(_ s: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular, wrap: Bool = false, strike: Bool = false) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        if wrap { p.lineBreakStrategy = .hangulWordPriority }
        var a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p]
        if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: s, attributes: a)
    }
    static func height(_ s: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(s.boundingRect(with: CGSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }
    /// 가운데 높이에 한 줄. 그린 폭을 돌려준다
    @discardableResult
    func line(_ s: NSAttributedString, x: CGFloat, mid: CGFloat, max: CGFloat = .infinity, right: Bool = false) -> CGFloat {
        let z = s.size(), w = min(ceil(z.width), Swift.max(0, max))
        s.draw(with: CGRect(x: right ? x - w : x, y: mid - z.height / 2, width: w, height: z.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return w
    }
    func fill(_ r: CGRect, _ radius: CGFloat, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
    func stroke(_ r: CGRect, _ radius: CGFloat, _ c: NSColor, _ w: CGFloat = 1, dash: Bool = false) {
        c.setStroke()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), xRadius: radius, yRadius: radius)
        b.lineWidth = w
        if dash { b.setLineDash([4, 3], count: 2, phase: 0) }
        b.stroke()
    }

    enum Kind { case go, plain, onGroup, onAccent }
    static func buttonWidth(_ title: String, small: Bool) -> CGFloat { ceil(text(title, small ? 12 : 13, .black, .semibold).size().width) + (small ? 18 : 24) }
    /// 단추 하나. 왼쪽 끝(x) 또는 오른쪽 끝(right)에 맞춘다
    @discardableResult
    func button(_ title: String, x: CGFloat, mid: CGFloat, right: Bool = false, _ kind: Kind = .plain, small: Bool = false, label: String? = nil, _ run: @escaping () -> Void) -> CGRect {
        let w = Self.buttonWidth(title, small: small), h: CGFloat = small ? 22 : 28
        let r = CGRect(x: right ? x - w : x, y: mid - h / 2, width: w, height: h)
        let (bg, fg): (NSColor, NSColor) = switch kind {
        case .go: (Style.accent, Style.onAccent)
        case .plain: (Style.hover, Style.ink)
        case .onGroup: (Style.group, Style.ink)
        case .onAccent: (Style.onAccent, Style.accent)
        }
        fill(r, small ? 6 : 8, bg)
        if hovering(r) { fill(r, small ? 6 : 8, fg.withAlphaComponent(0.08)) }
        if Style.moreContrast { stroke(r, small ? 6 : 8, Style.line) }
        let t = Self.text(title, small ? 12 : 13, fg, kind == .go ? .semibold : .medium)
        line(t, x: r.midX - t.size().width / 2, mid: r.midY)
        hit(r, label ?? title, run)
        return r
    }
    func checkbox(_ r: CGRect, on: Bool, border: NSColor, fill bg: NSColor, tick: NSColor, _ label: String, _ run: @escaping () -> Void) {
        let radius = r.width * 0.3
        if on {
            fill(r, radius, bg)
            let k = r.width / 17, t = NSBezierPath()
            t.move(to: CGPoint(x: r.minX + 4 * k, y: r.minY + 8.5 * k)); t.line(to: CGPoint(x: r.minX + 7.2 * k, y: r.minY + 12 * k)); t.line(to: CGPoint(x: r.minX + 13 * k, y: r.minY + 5 * k))
            t.lineWidth = 2; t.lineCapStyle = .round; t.lineJoinStyle = .round; tick.setStroke(); t.stroke()
        } else { stroke(r, radius, hovering(r.insetBy(dx: -9, dy: -9)) && border == Style.ctl ? Style.ink : border, r.width > 20 ? 2 : 1.5) }
        hit(r.insetBy(dx: -9, dy: -9), label, role: .checkBox, run)
    }
}

/// 창 위쪽: 닫기 · 탭 · 곰 옆으로 · 카테고리 추가. 빈 곳을 끌면 창이 움직인다
private final class MainBar: Canvas {
    weak var window_: MainWindow?
    private var grab: (mouse: CGPoint, origin: CGPoint)?, didDrag = false

    override func paint() {
        guard let w = window_ else { return }
        let mid = bounds.midY
        let x = CGRect(x: 12, y: mid - 13, width: 26, height: 26)
        if hovering(x) { fill(x, 8, Style.hover) }
        let cross = NSBezierPath()
        for (a, b) in [(-1.0, 1.0), (1.0, 1.0)] { cross.move(to: CGPoint(x: x.midX - 4.5 * a, y: x.midY - 4.5 * b)); cross.line(to: CGPoint(x: x.midX + 4.5 * a, y: x.midY + 4.5 * b)) }
        cross.lineWidth = 1.5; cross.lineCapStyle = .round
        (hovering(x) ? Style.ink : Style.ink2).setStroke(); cross.stroke()
        hit(x, "닫기") { w.close() }

        let widths = MainWindow.Tab.allCases.map { ceil(Self.text($0.title, 13, .black, .semibold).size().width) + 26 }
        let total = widths.reduce(0, +) + 6
        let box = CGRect(x: ((bounds.width - total) / 2).rounded(), y: mid - 16, width: total, height: 32)
        fill(box, 10, Style.hover)
        var tx = box.minX + 3
        for (t, tw) in zip(MainWindow.Tab.allCases, widths) {
            let r = CGRect(x: tx, y: box.minY + 3, width: tw, height: 26), on = w.tab == t
            if on { fill(r, 7, DS.raise); if Style.moreContrast { stroke(r, 7, Style.ink, 1.5) } }
            let s = Self.text(t.title, 13, on ? Style.ink : Style.ink2, on ? .semibold : .regular)
            line(s, x: r.midX - s.size().width / 2, mid: r.midY)
            hit(r, t.title + (on ? ", 고름" : ""), role: .radioButton) { w.select(t) }
            tx += tw
        }
        var rx = bounds.width - 12
        if w.showsAdd { rx = button("카테고리 추가", x: rx, mid: mid, right: true, small: true) { w.addCategory() }.minX - 6 }
        if w.showsHome { button("곰 옆으로", x: rx, mid: mid, right: true, small: true) { w.goHome() } }
    }
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        didDrag = false
        grab = top(convert(event.locationInWindow, from: nil)) == nil ? window_.map { (NSEvent.mouseLocation, $0.dragStart()) } : nil
    }
    override func mouseDragged(with event: NSEvent) {
        guard let g = grab else { return }
        didDrag = true
        window_?.dragged(to: CGPoint(x: g.origin.x + NSEvent.mouseLocation.x - g.mouse.x, y: g.origin.y + NSEvent.mouseLocation.y - g.mouse.y))
    }
    override func mouseUp(with event: NSEvent) {
        if grab != nil, didDrag { window_?.dragEnded() } else { super.mouseUp(with: event) }
        grab = nil
    }
}

// MARK: - 집중 탭

/// 막대(시안: 굵기 6, 흰 손잡이 22). 켜진 쪽은 on, 나머지는 off
final class StyledSlider: NSSlider {
    private final class Cell: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) {
            let r = CGRect(x: rect.minX, y: rect.midY - 3, width: rect.width, height: 6)
            Style.off.setFill(); NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            let k = maxValue > minValue ? CGFloat((doubleValue - minValue) / (maxValue - minValue)) : 0
            Style.on.setFill(); NSBezierPath(roundedRect: CGRect(x: r.minX, y: r.minY, width: max(6, r.width * k), height: 6), xRadius: 3, yRadius: 3).fill()
        }
        override func drawKnob(_ knobRect: NSRect) {
            let r = CGRect(x: knobRect.midX - 10, y: knobRect.midY - 10, width: 20, height: 20)
            NSColor.white.setFill(); let p = NSBezierPath(ovalIn: r); p.fill()
            Style.ctl.setStroke(); p.lineWidth = 1.5; p.stroke()
        }
    }
    init(_ value: Double, _ range: ClosedRange<Double>, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        cell = Cell()
        minValue = range.lowerBound; maxValue = range.upperBound; doubleValue = value
        isContinuous = true
        self.target = target; self.action = action
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class FocusTab: NSView {
    override var isFlipped: Bool { true }
    private let label = NSTextField(labelWithString: ""), ends = ["5분", "그만둘 때까지 되풀이해요", "2시간"].map { NSTextField(labelWithString: $0) }
    private lazy var slider = StyledSlider(Double(FocusSession.chosen ?? 25), Double(FocusSession.range.lowerBound)...Double(FocusSession.range.upperBound), target: self, action: #selector(moved))
    private lazy var start = PillButton("집중 시작", primary: true, size: 14) { [weak self] in self?.begin() }
    private lazy var stop = PillButton(FocusSign.stopTitle, primary: false, size: 14) { FocusSession.shared.stop() }
    private var timer: Timer?

    init() {
        super.init(frame: .zero)
        slider.setAccessibilityLabel("몇 분마다 알릴지")
        ([label, slider, start, stop] + ends).forEach(addSubview)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var minutes: Int { FocusSession.snap(slider.integerValue) }
    @objc private func moved() { slider.integerValue = minutes; update() }
    private func begin() { FocusSession.chosen = minutes; FocusSession.shared.start(minutes: minutes) }

    /// ↩ 시작, ←→ 5분씩
    func key(_ code: UInt16) -> Bool {
        guard !FocusSession.shared.isOn else { return false }
        switch code {
        case 36, 76: begin()
        case 123: slider.integerValue = minutes - FocusSession.step; moved()
        case 124: slider.integerValue = minutes + FocusSession.step; moved()
        default: return false
        }
        return true
    }

    static func clock(_ left: TimeInterval) -> String {
        let s = max(0, Int(left.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    func update() {
        let end = FocusSession.shared.end, on = end != nil
        ([slider, start] + ends as [NSView]).forEach { $0.isHidden = on }
        stop.isHidden = !on
        label.textColor = Style.ink
        label.font = .monospacedDigitSystemFont(ofSize: on ? 40 : 20, weight: .bold)
        label.stringValue = end.map { Self.clock($0.timeIntervalSinceNow) } ?? "\(minutes)분마다 알려 줘요"
        ends.forEach { $0.font = .systemFont(ofSize: 12); $0.textColor = Style.ink2 }
        let ticking = on && window?.isVisible == true && !isHidden
        if ticking, timer == nil { timer = Ticker.every("집중 남은 시간", 1) { [weak self] _ in self?.update() } }
        if !ticking { timer?.invalidate(); timer = nil }
        needsLayout = true
    }
    /// 설정의 '알려 줄 간격'과 같은 값을 보인다
    func sync() { if let m = FocusSession.chosen { slider.doubleValue = Double(m) }; update() }
    override func viewDidUnhide() { update() }
    override func layout() {
        super.layout()
        func center(_ v: NSView, y: CGFloat, _ s: CGSize) { v.frame = CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: y, width: s.width, height: s.height) }
        let l = label.fittingSize
        if stop.isHidden {
            center(label, y: 12, l)
            slider.frame = CGRect(x: 22, y: 46, width: bounds.width - 44, height: 28)
            let e = ends.map(\.fittingSize)
            ends[0].setFrameOrigin(CGPoint(x: 22, y: 76)); ends[0].setFrameSize(e[0])
            center(ends[1], y: 76, e[1])
            ends[2].frame = CGRect(x: bounds.width - 22 - e[2].width, y: 76, width: e[2].width, height: e[2].height)
            center(start, y: 112, CGSize(width: start.intrinsicContentSize.width + 24, height: 34))
        } else {
            center(label, y: 18, l)
            center(stop, y: 18 + l.height + 14, CGSize(width: stop.intrinsicContentSize.width + 24, height: 34))
        }
    }
}
