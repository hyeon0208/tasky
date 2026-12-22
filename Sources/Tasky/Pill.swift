import AppKit

// 알약: 접힘 = 맨 위 할 일 · 오늘 N개 남음 · 다음 일정, 0.4초 머물면 펼침 = 오늘 할 일 목록 + 다음 일정.
// 바탕: 일정 임박이면 accent, 나머지는 유리.

/// 알약에 보일 내용(순수 계산, 자체 검사 대상)
struct PillInfo: Equatable {
    enum Tint: Equatable { case none, soon, done, focus, mac }
    struct Row: Equatable { var title: String; var note: String }
    var tint: Tint = .none
    /// 굵은 첫 글(맨 위 할 일 · "10분 뒤 회의" · "끝냈어요!")
    var title = ""
    /// 이어지는 글("오늘 9개 남음 · 다음 일정 14:00")
    var rest = ""
    /// 좌·우 짧은 알약의 개수
    var count = 0
    // 펼침
    var header = ""
    var next: Row?
    var rows: [Row] = []
    var more = 0
    /// 켜져 있는 Mac 잠자기·계속 켜 두기. 접힌 알약에 이 글이 나오거나 펼치면 [끄기]가 붙는다
    var mac = ""

    /// 완료 표시를 보여 주는 시간
    static let doneSeconds: TimeInterval = 3
    /// 일정 임박: 시작 10분 전부터 2분 뒤까지
    static let soonMinutes = 10, rowLimit = 8

    static func make(today t: TodayTasks, done: (title: String, at: Date)?, now: Date, calendar: Calendar = .current, focusEnd: Date? = nil, mac: (text: String, urgent: Bool) = ("", false)) -> PillInfo {
        var p = PillInfo()
        p.mac = mac.text
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "H:mm"
        let todos = t.todos
        p.count = todos.count
        /// 마감 '18:00까지'·'11:00 지남', 지난 날짜 '어제부터'
        func note(_ i: TaskItem) -> String {
            if let s = TodayTasks.sinceText(i, now: now, calendar: calendar) { return s }
            guard i.hasTime, let d = i.date else { return "" }
            return f.string(from: d) + (d < now ? " 지남" : "까지")
        }
        func join(_ a: [String]) -> String { a.filter { !$0.isEmpty }.joined(separator: " · ") }
        let next = t.next(now: now), nextTime = next.map { "다음 일정 " + f.string(from: $0.date!) } ?? ""
        p.header = todos.isEmpty ? "오늘 할 일이 없어요" : "오늘 할 일 \(todos.count)개"
        p.rows = todos.prefix(rowLimit).map { Row(title: $0.title, note: note($0)) }
        p.more = max(0, todos.count - rowLimit)
        p.next = next.map { Row(title: "다음 일정 · \($0.title)", note: f.string(from: $0.date!)) }

        if let d = done, now.timeIntervalSince(d.at) >= 0, now.timeIntervalSince(d.at) < doneSeconds {
            p.tint = .done; p.title = "끝냈어요!"; p.rest = join([d.title, todos.isEmpty ? "오늘 할 일 끝" : "오늘 \(todos.count)개 남음"])
            return p
        }
        if mac.urgent { p.tint = .mac; p.title = mac.text; return p }
        let focusLeft = focusEnd.flatMap { $0 > now ? "집중 \(Int(($0.timeIntervalSince(now) / 60).rounded(.up)))분 남음" : nil }
        if let n = next {
            let m = Int((n.date!.timeIntervalSince(now) / 60).rounded(.up))
            if m <= soonMinutes {
                p.tint = .soon; p.title = m > 0 ? "\(lead(m)) 뒤 \(n.title)" : "지금 \(n.title)"; p.rest = join([focusLeft ?? "", f.string(from: n.date!)])
                return p
            }
        }
        if let left = focusLeft { p.tint = .focus; p.title = left; p.rest = todos.first?.title ?? ""; return p }
        if !mac.text.isEmpty { p.tint = .mac; p.title = mac.text; return p }
        guard let top = todos.first else {
            p.title = "오늘 할 일이 없어요"; p.rest = nextTime.isEmpty ? "⌥⌘N으로 적기" : nextTime
            return p
        }
        p.title = top.title
        p.rest = join([t.list.isEmpty ? note(top) : "", "오늘 \(todos.count)개 남음", nextTime])
        return p
    }

    static func lead(_ m: Int) -> String { m >= 60 ? "\(m / 60)시간" + (m % 60 == 0 ? "" : " \(m % 60)분") : "\(m)분" }
}

/// 0.4초 머물렀을 때만 펼친다(지나가기만 하면 안 펼침)
enum PillHover {
    /// 펼쳐지는 속도(설정 '곰과 모양'). 기본 0.4초
    static let choices: [TimeInterval] = [0.2, 0.4, 0.8]
    static var dwell: TimeInterval {
        get { choices.first { $0 == UserDefaults.standard.double(forKey: "pillDwell") } ?? 0.4 }
        set { UserDefaults.standard.set(newValue, forKey: "pillDwell") }
    }
    static func shouldExpand(enteredAt: Date?, now: Date, inside: Bool, dwell: TimeInterval = 0.4) -> Bool {
        guard inside, let enteredAt else { return false }
        return now.timeIntervalSince(enteredAt) >= dwell - 0.001   // 소수 오차
    }
}

/// 곰 머리 위 정보(설정 '곰과 모양'): Dock 자리 곰 머리 위 알약을 언제 띄울지. 위·좌·우 자리는 알약이 곧 캐릭터라 늘 보인다
enum InfoMode: String, CaseIterable {
    case always, hover, never
    var title: String {
        switch self {
        case .always: return "항상 보기"
        case .hover: return "커서를 올리면"
        case .never: return "안 보기"
        }
    }
    static let changed = Notification.Name("TaskyInfoModeChanged")
    static var current: InfoMode {
        get { UserDefaults.standard.string(forKey: "infoMode").flatMap(InfoMode.init) ?? .hover }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "infoMode"); NotificationCenter.default.post(name: changed, object: nil) }
    }
    func shows(hovered: Bool, focus: Bool = false) -> Bool { self == .always || (self == .hover && (hovered || focus)) }
}

/// 알약 그리기(PetView가 부른다). 유리는 뒤에 깔려 있고, 여기서는 임박 바탕과 글자만
enum PillDraw {
    static let rowHeight: CGFloat = 27, headerHeight: CGFloat = 38, expandedWidth: CGFloat = 300, maxWidth: CGFloat = 440
    static let iconSlot: CGFloat = 26
    private static func font(_ size: CGFloat, _ bold: Bool = false) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .regular) }
    private static func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
    private static let dot: CGFloat = 17

    /// 접힌 알약 글 너비(아이콘 칸 제외). `short` = 좌·우 짧은 알약(맨 위 할 일 줄임 + 개수)
    static func contentWidth(_ p: PillInfo, short: Bool) -> CGFloat {
        let t = width(p.title, font(13, true))
        if short { return min(t, 86) + (p.count > 0 ? 20 : 0) }
        return (p.tint == .focus ? dot : 0) + min(t, 220) + (p.rest.isEmpty ? 0 : 5 + width(p.rest, font(13))) + (p.tint == .mac ? 48 : 0)
    }
    static func expandedHeight(_ p: PillInfo) -> CGFloat {
        headerHeight + CGFloat(p.rows.count + (p.more > 0 ? 1 : 0) + (p.rows.isEmpty ? 1 : 0)) * rowHeight + (p.next == nil ? 0 : 12 + rowHeight) + (p.mac.isEmpty ? 0 : rowHeight) + 12
    }
    /// [끄기] 자리(펼치면 맨 아래 줄, 접히면 오른쪽 끝). 좌·우 짧은 알약에는 없다
    static func offRect(_ p: PillInfo, in b: CGRect, expanded: Bool, short: Bool) -> CGRect? {
        guard !p.mac.isEmpty, expanded || !short && p.tint == .mac else { return nil }
        return CGRect(x: b.maxX - (expanded ? 16 : 7) - 42, y: (expanded ? b.minY + 6 + rowHeight / 2 : b.midY) - 11, width: 42, height: 22)
    }

    /// `icon`: 캐릭터 머리 칸(그림은 PetView 층이 그림)
    static func draw(_ p: PillInfo, in b: CGRect, icon: CGRect, expanded: Bool, short: Bool, mirrored: Bool, dark: Bool) {
        let soon = p.tint == .soon && !expanded
        let ink: NSColor = soon ? Style.onAccent : Style.solid ? Style.ink : dark ? .white : NSColor(white: 0.1, alpha: 1)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        @discardableResult
        func text(_ s: String, _ f: NSFont, x: CGFloat, midY: CGFloat, maxW: CGFloat, right: Bool = false) -> CGFloat {
            let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: ink, .paragraphStyle: para])
            let sz = a.size(), w = min(ceil(sz.width), max(0, maxW))
            a.draw(in: CGRect(x: right ? x - w : x, y: midY - sz.height / 2, width: w, height: sz.height))
            return w
        }
        if soon {
            let r = b.insetBy(dx: 1, dy: 1), radius = min(r.width, r.height) / 2
            Style.accent.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        }
        if let r = offRect(p, in: b, expanded: expanded, short: short) {
            ink.withAlphaComponent(0.16).setFill(); NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11).fill()
            text("끄기", font(12, true), x: r.minX + 10, midY: r.midY, maxW: 30)
            if expanded { text(p.mac, font(12), x: 16, midY: r.midY, maxW: b.width - 84) }
        }
        if expanded {
            var y = b.maxY - headerHeight / 2 - 3
            text(p.header, font(12), x: max(16, icon.width > 0 ? icon.maxX + 10 : 0), midY: y, maxW: b.width - 32)
            y = b.maxY - headerHeight - rowHeight / 2
            func row(_ r: PillInfo.Row, bold: Bool) {
                let w = r.note.isEmpty ? 0 : text(r.note, font(12), x: b.maxX - 16, midY: y, maxW: 110, right: true) + 10
                text(r.title, font(13, bold), x: 16, midY: y, maxW: b.width - 32 - w)
                y -= rowHeight
            }
            for (k, r) in p.rows.enumerated() { row(r, bold: k == 0) }
            if p.rows.isEmpty { text("⌥⌘N으로 할 일을 적어 보세요", font(12), x: 16, midY: y, maxW: b.width - 32); y -= rowHeight }
            if p.more > 0 { text("\(p.more)개 더 있어요", font(12), x: 16, midY: y, maxW: b.width - 32); y -= rowHeight }
            if let n = p.next {
                ink.withAlphaComponent(0.25).setFill(); CGRect(x: 16, y: y + rowHeight / 2 - 6, width: b.width - 32, height: 1).fill()
                y -= 12
                row(n, bold: false)
            }
            return
        }
        let mid = b.midY
        if short {   // 좌·우: 캐릭터 + 맨 위 할 일 줄임 + 개수(캐릭터는 화면 끝 쪽)
            let n = p.count > 0 ? "\(p.count)" : ""
            if mirrored {
                let x = icon.minX - 8
                let w = text(p.title, font(13, true), x: x, midY: mid, maxW: 86, right: true)
                text(n, font(12), x: x - w - 8, midY: mid, maxW: 24, right: true)
            } else {
                let x = icon.maxX + 8
                let w = text(p.title, font(13, true), x: x, midY: mid, maxW: 86)
                text(n, font(12), x: x + w + 8, midY: mid, maxW: 24)
            }
            return
        }
        var x = icon.width > 0 ? icon.maxX + 8 : icon.maxX + 11
        if p.tint == .focus { ink.setFill(); NSBezierPath(ovalIn: CGRect(x: x, y: mid - 4, width: 8, height: 8)).fill(); x += dot }
        x += text(p.title, font(13, true), x: x, midY: mid, maxW: min(220, b.maxX - x - (p.tint == .mac ? 56 : 12))) + 5
        text(p.rest, font(13), x: x, midY: mid, maxW: b.maxX - x - 12)
    }
}

/// F34 Dock 자리 알약(design 103): 캐릭터는 독 뒤에서 빼꼼, 곰에 커서를 올리면 머리 위에 작은 알약(캐릭터 그림 없이 글만).
/// 0.4초 머물면 위로 펼침(오늘 할 일 목록), 누르면 투데이뷰.
final class DockPill: NSView {
    let panel = FloatingPanel(size: CGSize(width: 160, height: 30))
    private let glass: LiquidGlassView
    /// 글 층(유리 위). 부모 draw는 자식 뷰 아래에 그려져 유리에 가려지므로 따로 둔다
    private final class Content: NSView {
        var paint: (CGRect) -> Void = { _ in }
        override func draw(_ dirtyRect: NSRect) { paint(bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let content = Content()
    var info = PillInfo() { didSet { if info != oldValue { content.needsDisplay = true } } }
    private(set) var expanded = false
    var onClick: () -> Void = {}
    /// 독 위 가운데 기준점(알약 아래 끝 가운데)
    private var anchor = CGPoint.zero
    /// 피할 곳(빼꼼 캐릭터). 겹치면 캐릭터 반대쪽 옆으로 비킨다
    private var avoid = CGRect.null
    private var hoverWork: DispatchWorkItem?
    private(set) var hovered = false

    init() {
        glass = LiquidGlassView(frame: CGRect(x: 0, y: 0, width: 160, height: 30), cornerRadius: 15, theme: .current)
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: 30))
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        content.paint = { [weak self] b in self?.paint(b) }
        addSubview(content)
        panel.contentView = self
        panel.hasShadow = true
        // 독 뒤 곰 창(독 − 1)보다 위여야 커서·그림이 곰 창에 가리지 않는다
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func paint(_ b: CGRect) {
        let icon = CGRect(x: 4, y: b.maxY - (expanded ? PillDraw.headerHeight : b.height) / 2, width: 0, height: 0)
        PillDraw.draw(info, in: b, icon: icon, expanded: expanded, short: false, mirrored: false, dark: Theme.current == .dark)
    }

    /// 접힌 크기(글만큼, 최대 360)
    private var collapsedSize: CGSize { CGSize(width: min(PillDraw.maxWidth, max(120, ceil(PillDraw.contentWidth(info, short: false) + 32))), height: 32) }
    private var expandedSize: CGSize { CGSize(width: PillDraw.expandedWidth, height: PillDraw.expandedHeight(info)) }

    /// `bottomCenter`: 알약 아래 끝 가운데(독 윗선 위). 화면 안으로 맞춘다
    func show(at bottomCenter: CGPoint, avoiding: CGRect, in screen: CGRect) {
        anchor = bottomCenter
        avoid = avoiding
        glass.theme = .current
        appearance = Theme.current.appearance
        layoutPanel(in: screen, animated: panel.isVisible)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        hoverWork?.cancel()
        hovered = false
        if expanded { expanded = false }
        panel.orderOut(nil)
    }

    private var screenFrame = CGRect.zero
    private func layoutPanel(in screen: CGRect, animated: Bool) {
        screenFrame = screen
        let s = expanded ? expandedSize : collapsedSize
        var x = anchor.x - s.width / 2
        if !avoid.isNull, x < avoid.maxX + 8, x + s.width > avoid.minX - 8 {   // 캐릭터와 겹치면 옆으로
            x = avoid.midX >= anchor.x ? avoid.minX - 8 - s.width : avoid.maxX + 8
        }
        x = min(max(x, screen.minX + 8), screen.maxX - s.width - 8)
        let f = panel.backingAlignedRect(CGRect(x: x, y: anchor.y, width: s.width, height: s.height), options: .alignAllEdgesNearest)
        glass.cornerRadius = expanded ? 20 : s.height / 2
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().setFrame(f, display: true) }
        } else { panel.setFrame(f, display: true) }
        content.needsDisplay = true
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if PillDraw.offRect(info, in: bounds, expanded: expanded, short: false)?.insetBy(dx: -4, dy: -4).contains(p) == true { SleepTimer.off(); return }
        onClick()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setExpanded(true) }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PillHover.dwell, execute: work)
    }
    override func mouseExited(with event: NSEvent) {
        hoverWork?.cancel()
        collapseWhenOutside()
    }
    /// 펼치며 창이 커질 때 나갔다 들어온 신호가 올 수 있어, 커서가 정말 밖일 때만 접는다
    private func collapseWhenOutside() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.panel.frame.contains(NSEvent.mouseLocation) { self.collapseWhenOutside(); return }
            self.hovered = false
            self.setExpanded(false)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
    private func setExpanded(_ on: Bool) {
        guard on != expanded, panel.isVisible else { return }
        expanded = on
        layoutPanel(in: screenFrame, animated: true)
    }
}

/// 집중 중 곰 머리 위의 작은 나무 팻말(사용자가 고른 시안 C, 2026-12-22). 평소에는 남은 시간만, 커서를 올리면 '여기까지'가 붙는다
final class FocusSign: NSView {
    static let stopTitle = "여기까지", height: CGFloat = 26
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .heavy), small = NSFont.systemFont(ofSize: 12, weight: .bold)
    let panel = FloatingPanel(size: CGSize(width: 66, height: height))
    var onClick: () -> Void = {}
    private var anchor = CGPoint.zero, screenFrame = CGRect.zero
    private var hovered = false
    private var timer: Timer?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 66, height: Self.height))
        panel.contentView = self
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))   // 알약과 같은 층
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
    private static var stopWidth: CGFloat { width(stopTitle, small) + 14 }
    static func size(_ time: String, hovered: Bool) -> CGSize { CGSize(width: width(time, font) + 20 + (hovered ? stopWidth + 2 : 0), height: height) }
    private var time: String { FocusTab.clock(FocusSession.shared.end?.timeIntervalSinceNow ?? 0) }
    private var stopRect: CGRect { CGRect(x: bounds.maxX - Self.stopWidth - 5, y: bounds.midY - 9, width: Self.stopWidth, height: 18) }

    func show(at bottomCenter: CGPoint, in screen: CGRect) {
        anchor = bottomCenter; screenFrame = screen
        fit()
        if !panel.isVisible { panel.orderFrontRegardless() }
        if timer == nil { timer = Ticker.every("집중 팻말", 1) { [weak self] _ in self?.fit() } }
    }
    func hide() {
        timer?.invalidate(); timer = nil
        hovered = false
        panel.orderOut(nil)
    }
    private func fit() {
        if hovered, !panel.frame.contains(NSEvent.mouseLocation) { hovered = false }   // 나간 신호를 놓쳐도 접는다
        let s = Self.size(time, hovered: hovered)
        let x = min(max(anchor.x - s.width / 2, screenFrame.minX + 8), screenFrame.maxX - s.width - 8)
        let f = panel.backingAlignedRect(CGRect(x: x, y: anchor.y, width: s.width, height: s.height), options: .alignAllEdgesNearest)
        if f != panel.frame { panel.setFrame(f, display: true); panel.invalidateShadow() }
        setAccessibilityLabel("집중 \(time) 남음, \(Self.stopTitle)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Style.signEdge.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        Style.signFace.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4).fill()
        func text(_ s: String, _ f: NSFont, _ c: NSColor, x: CGFloat) {
            let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c])
            a.draw(at: CGPoint(x: x, y: bounds.midY - a.size().height / 2))
        }
        text(time, Self.font, Style.signInk, x: 10)
        guard hovered else { return }
        let r = stopRect
        Style.signEdge.setFill(); NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
        text(Self.stopTitle, Self.small, Style.signFace, x: r.minX + 7)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true; fit() }
    override func mouseExited(with event: NSEvent) { fit() }
    override func mouseUp(with event: NSEvent) {
        if hovered, stopRect.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) { FocusSession.shared.stop() } else { onClick() }
    }
    override func accessibilityPerformPress() -> Bool { FocusSession.shared.stop(); return true }
}

extension TaskStore {
    /// 목록 ID → 카테고리 이름(알약·보드의 칩)
    func categoryName(_ listID: String?) -> String? {
        guard let listID, categoryIDs.contains(listID) else { return nil }
        return store.calendar(withIdentifier: listID)?.title
    }
}