import AppKit

// F34 7단계 알약 바(design 100~104): 접힘 = 지금 할 일 · 경과 · 작업 중 N · 다음 일정, 0.4초 머물면 펼침 = 작업 중 목록(⌘1~N) + 다음 일정 + 단축키.
// 상태 틴트: 일정 임박(주황) · 완료 순간(초록) · 할 일 없음 · 집중(남은 시간, 12단계).

/// 알약에 보일 내용(순수 계산, 자체 검사 대상)
struct PillInfo: Equatable {
    enum Tint: Equatable { case none, soon, done, focus }
    struct Row: Equatable { var since: String; var title: String; var category: String }
    var tint: Tint = .none
    /// 굵은 첫 글(지금 할 일 · "10분 뒤 회의" · "완료! …")
    var title = ""
    /// 흐린 글(할 일 없음)
    var dim = false
    /// 뒤에 붙는 작은 글들("25분", "작업 중 5", "18:30")
    var subs: [String] = []
    /// 좌·우 짧은 알약의 개수(작업 중 N)
    var count = 0
    // 펼침
    var header = ""
    var next = ""
    var rows: [Row] = []

    /// 완료 표시를 보여 주는 시간
    static let doneSeconds: TimeInterval = 3
    /// 일정 임박(주황): 시작 10분 전부터 2분 뒤까지
    static let soonMinutes = 10

    static func make(items: [TaskItem], since: [String: Date], category: (String?) -> String?, done: (title: String, at: Date)?,
                     now: Date, calendar: Calendar = .current, focusEnd: Date? = nil) -> PillInfo {
        var p = PillInfo()
        let working = items.filter { $0.working && !$0.isEvent }
        p.count = working.count
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "H:mm"
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let next = items.filter { $0.isEvent && $0.hasTime && ($0.date ?? .distantPast) >= now.addingTimeInterval(-120) && $0.date! < todayEnd }
            .min { $0.date! < $1.date! }
        let mins = next.map { Int(($0.date!.timeIntervalSince(now) / 60).rounded(.up)) }
        if let n = next, let m = mins {
            p.next = "\(f.string(from: n.date!)) \(n.title)" + (m > 0 ? " · \(lead(m)) 뒤" : " · 지금")
        }
        p.header = working.isEmpty ? "작업 중인 일 없음" : "작업 중 \(working.count)"
        p.rows = working.prefix(TaskQueue.limit).map { Row(since: elapsed(since[$0.id], now: now, calendar: calendar), title: $0.title, category: category($0.listID) ?? "") }

        if let d = done, now.timeIntervalSince(d.at) >= 0, now.timeIntervalSince(d.at) < doneSeconds {
            p.tint = .done; p.title = "완료! \(d.title)"; p.subs = ["작업 중 \(working.count)"]
            return p
        }
        let focusLeft = focusEnd.flatMap { $0 > now ? "집중 \(Int(($0.timeIntervalSince(now) / 60).rounded(.up)))분" : nil }
        if let n = next, let m = mins, m <= soonMinutes {
            p.tint = .soon; p.title = m > 0 ? "\(lead(m)) 뒤 \(n.title)" : "지금 \(n.title)"; p.subs = (focusLeft.map { [$0] } ?? []) + [f.string(from: n.date!)]
            return p
        }
        let nextTime = next.map { [f.string(from: $0.date!)] } ?? []
        if let left = focusLeft {   // 집중 중: 남은 분을 맨 앞에
            p.tint = .focus
            p.title = working.first?.title ?? left
            p.subs = (working.isEmpty ? [] : [left]) + ["작업 중 \(working.count)"] + nextTime
            return p
        }
        if let w = working.first {
            p.title = w.title
            let e = elapsed(since[w.id], now: now, calendar: calendar)
            p.subs = (e.isEmpty ? [] : [e]) + ["작업 중 \(working.count)"] + nextTime
        } else {
            p.title = "작업 중인 일이 없어요"; p.dim = true
            p.subs = ["⌥⌘N 적기"] + nextTime
        }
        return p
    }

    static func lead(_ m: Int) -> String { m >= 60 ? "\(m / 60)시간" + (m % 60 == 0 ? "" : " \(m % 60)분") : "\(m)분" }

    /// 작업 중으로 꺼낸 뒤 지난 시간: 1시간 안 "25분", 오늘 "1:05", 어제 "어제~", 그 전 "3일째"
    static func elapsed(_ start: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let start, start <= now else { return "" }
        let today = calendar.startOfDay(for: now)
        if start < today {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: today).day ?? 1
            return days <= 1 ? "어제~" : "\(days + 1)일째"
        }
        let m = Int(now.timeIntervalSince(start) / 60)
        return m < 60 ? "\(m)분" : String(format: "%d:%02d", m / 60, m % 60)
    }
}

/// 0.4초 머물렀을 때만 펼친다(지나가기만 하면 안 펼침)
enum PillHover {
    /// 펼침 지연(설정 '캐릭터', design 53). 기본 0.4초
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

/// 정보 보기(설정 '캐릭터', design 53): Dock 자리 곰 머리 위 알약을 언제 띄울지. 위·좌·우 자리는 알약이 곧 캐릭터라 늘 보인다
enum InfoMode: String, CaseIterable {
    case always, hover, never
    var title: String {
        switch self {
        case .always: return "항상"
        case .hover: return "갖다대면"
        case .never: return "안 봄"
        }
    }
    static let changed = Notification.Name("TaskyInfoModeChanged")
    static var current: InfoMode {
        get { UserDefaults.standard.string(forKey: "infoMode").flatMap(InfoMode.init) ?? .hover }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "infoMode"); NotificationCenter.default.post(name: changed, object: nil) }
    }
    func shows(hovered: Bool, focus: Bool = false) -> Bool { self == .always || (self == .hover && (hovered || focus)) }
}

/// 알약 그리기(PetView가 부른다). 유리는 뒤 PetRoot가 깔고, 여기서는 틴트·글자만
enum PillDraw {
    static let rowHeight: CGFloat = 30, headerHeight: CGFloat = 44, footerHeight: CGFloat = 28, expandedWidth: CGFloat = 320
    static let iconSlot: CGFloat = 26
    private static func title(_ dim: Bool) -> NSFont { .systemFont(ofSize: 13, weight: dim ? .medium : .semibold) }
    private static let small = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let tiny = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    /// 접힌 알약 글 너비(아이콘 칸 제외). `short` = 좌·우 짧은 알약(지금 할 일 줄임 + 개수)
    static func contentWidth(_ p: PillInfo, short: Bool) -> CGFloat {
        let t = (p.title as NSString).size(withAttributes: [.font: title(p.dim)]).width
        if short { return min(t, 86) + (p.count > 0 ? 18 : 0) }
        return min(t, 220) + p.subs.reduce(0) { $0 + 17 + ($1 as NSString).size(withAttributes: [.font: small]).width }
    }

    static func expandedHeight(_ p: PillInfo) -> CGFloat { headerHeight + CGFloat(max(1, p.rows.count)) * rowHeight + footerHeight }

    static func tintColors(_ t: PillInfo.Tint, dark: Bool) -> [NSColor]? {
        switch t {
        case .none: nil
        case .soon: [NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: dark ? 0.55 : 0.6), NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 0.05)]
        case .done: [NSColor(red: 0.13, green: 0.77, blue: 0.37, alpha: dark ? 0.5 : 0.45), NSColor(red: 0.13, green: 0.77, blue: 0.37, alpha: 0.05)]
        case .focus: [NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: dark ? 0.5 : 0.4), NSColor(red: 0.39, green: 0.40, blue: 0.95, alpha: 0.05)]
        }
    }

    /// `icon`: 캐릭터 머리 칸(그림은 PetView 층이 그림)
    static func draw(_ p: PillInfo, in b: CGRect, icon: CGRect, expanded: Bool, short: Bool, mirrored: Bool, dark: Bool) {
        let ink = dark ? NSColor.white : NSColor(white: 0.08, alpha: 1)
        let soft = ink.withAlphaComponent(0.62)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        func text(_ s: String, _ font: NSFont, _ color: NSColor, x: CGFloat, midY: CGFloat, maxW: CGFloat, right: Bool = false) -> CGFloat {
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
            let sz = a.size(), w = min(ceil(sz.width), max(0, maxW))
            a.draw(in: CGRect(x: right ? x - w : x, y: midY - sz.height / 2, width: w, height: sz.height))
            return w
        }
        // 틴트(왼쪽 → 오른쪽으로 옅어짐)
        if let colors = tintColors(p.tint, dark: dark), !expanded {
            let r = b.insetBy(dx: 1, dy: 1), radius = min(r.width, r.height) / 2
            let shape = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
            NSGradient(colors: mirrored ? colors.reversed() : colors)?.draw(in: shape, angle: 0)
        }
        if expanded {
            let top = b.maxY - headerHeight / 2
            var x = icon.maxX + 10
            x += text(p.header, .systemFont(ofSize: 14, weight: .bold), ink, x: x, midY: top, maxW: 120)
            if !p.next.isEmpty { _ = text("◷ " + p.next, small, p.tint == .soon ? .systemOrange : soft, x: b.maxX - 14, midY: top, maxW: b.maxX - 14 - x - 12, right: true) }
            var y = b.maxY - headerHeight - rowHeight / 2
            if p.rows.isEmpty { _ = text("작업 보드에서 할 일을 시작해 보세요", small, soft, x: 16, midY: y, maxW: b.width - 32) }
            for (k, row) in p.rows.enumerated() {
                _ = text(row.since, tiny, soft, x: 14, midY: y, maxW: 40)
                let box = CGRect(x: 58, y: y - 6, width: 12, height: 12)
                let bp = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3); bp.lineWidth = 1.2
                soft.setStroke(); bp.stroke()
                let keyW = text("⌘\(k + 1)", tiny, soft, x: b.maxX - 14, midY: y, maxW: 30, right: true)
                var tx = box.maxX + 10
                let catW = row.category.isEmpty ? 0 : (row.category as NSString).size(withAttributes: [.font: tiny]).width + 12
                tx += text(row.title, title(false), ink, x: tx, midY: y, maxW: b.maxX - 14 - keyW - 10 - catW - 6 - tx)
                if catW > 0 {
                    let chip = CGRect(x: tx + 6, y: y - 8, width: catW, height: 16)
                    ink.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: chip, xRadius: 8, yRadius: 8).fill()
                    _ = text(row.category, tiny, soft, x: chip.minX + 6, midY: y, maxW: catW - 12)
                }
                y -= rowHeight
            }
            let fy = b.minY + footerHeight / 2
            _ = text("투데이뷰 ⌥⌘T", tiny, soft, x: 14, midY: fy, maxW: 140)
            _ = text("작업 보드 ⌥⌘B", tiny, soft, x: b.maxX - 14, midY: fy, maxW: 140, right: true)
            return
        }
        let mid = b.midY
        let titleColor = p.dim ? soft : ink
        if short {   // 좌·우: 캐릭터 + 지금 할 일 줄임 + 개수(캐릭터는 화면 끝 쪽)
            let countText = p.count > 0 ? "\(p.count)" : ""
            if mirrored {
                var x = icon.minX - 8
                x -= text(p.title, title(p.dim), titleColor, x: x, midY: mid, maxW: 86, right: true)
                if !countText.isEmpty { _ = text(countText, small, soft, x: x - 8, midY: mid, maxW: 20, right: true) }
            } else {
                var x = icon.maxX + 8
                x += text(p.title, title(p.dim), titleColor, x: x, midY: mid, maxW: 86)
                if !countText.isEmpty { _ = text(countText, small, soft, x: x + 8, midY: mid, maxW: 20) }
            }
            return
        }
        var x = icon.maxX + 8
        x += text(p.title, title(p.dim), titleColor, x: x, midY: mid, maxW: min(220, b.maxX - x - 12))
        for s in p.subs {
            guard x < b.maxX - 24 else { break }
            ink.withAlphaComponent(0.18).setFill()
            NSBezierPath(rect: CGRect(x: x + 8, y: mid - 6, width: 1, height: 12)).fill()
            x += 17
            x += text(s, small, soft, x: x, midY: mid, maxW: b.maxX - x - 12)
        }
    }
}

/// F34 Dock 자리 알약(design 103): 캐릭터는 독 뒤에서 빼꼼, 곰에 커서를 올리면 머리 위에 작은 알약(캐릭터 그림 없이 글만).
/// 0.4초 머물면 위로 펼침(같은 작업 중 목록), 누르면 오늘 카드.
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
    /// 펼침·접힘이 바뀔 때(⌘1~N 단축키를 걸고 풀기)
    var onExpand: (Bool) -> Void = { _ in }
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
    private var collapsedSize: CGSize { CGSize(width: min(360, max(120, ceil(PillDraw.contentWidth(info, short: false) + 26))), height: 30) }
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
        if expanded { expanded = false; onExpand(false) }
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
    override func mouseUp(with event: NSEvent) { onClick() }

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
        onExpand(on)
    }
}

extension TaskStore {
    /// 작업 중으로 꺼낸 시각(맥에만). 아이폰에서 표시한 것은 처음 본 때부터 잰다
    static let sinceKey = "workingSince"
    var workingSince: [String: Date] {
        (UserDefaults.standard.dictionary(forKey: Self.sinceKey) as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
    }
    /// 작업 중 목록에 맞춰 시각을 더하고 뺀다(읽을 때마다)
    func syncWorkingSince(now: Date = Date()) {
        let old = UserDefaults.standard.dictionary(forKey: Self.sinceKey) as? [String: Double] ?? [:]
        var new: [String: Double] = [:]
        for i in items where i.working { new[i.id] = old[i.id] ?? now.timeIntervalSince1970 }
        if new != old { UserDefaults.standard.set(new, forKey: Self.sinceKey) }
    }
    /// 목록 ID → 카테고리 이름(알약·보드의 칩)
    func categoryName(_ listID: String?) -> String? {
        guard let listID, categoryIDs.contains(listID) else { return nil }
        return store.calendar(withIdentifier: listID)?.title
    }
}
