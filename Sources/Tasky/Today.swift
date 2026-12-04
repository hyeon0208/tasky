import AppKit

// F26 3단계: 한눈에 보기(칩 내용)와 오늘 카드

/// 칩에 보일 것: 남은 할 일 수, 다음 일정, 작업 상태 점. 순수 계산(자체 검사 대상).
struct Glance: Equatable {
    var tasks = 0
    var tasksOn = false
    /// F26 H1: 머리 위 시계를 칩 줄 끝에 합친다("13:15:51"). 비어 있는지에는 넣지 않는다
    var clock = ""
    /// "2:00 치과" (오늘 남은 시간 있는 일정 중 가장 가까운 것)
    var next = ""
    /// F28: 오늘 남은 일정 중 `next` 다음 것 개수(받침대 '외 N')
    var moreEvents = 0
    var isEmpty: Bool { !showsTasks && next.isEmpty }   // 작업 상태는 칩이 아니라 곰의 유리 배지로(F26 5차)
    /// F26 H2: 0개면 ✓ 칩을 숨긴다(볼 게 없는 칩이 원형 메뉴 칸을 덮지 않게)
    var showsTasks: Bool { tasks > 0 }
    /// F26 메뉴 막대만: "3 · 2:00 치과" (작업 점은 따로 색으로)
    var menuTitle: String { ((showsTasks ? ["\(tasks)"] : []) + (next.isEmpty ? [] : [next])).joined(separator: " · ") }

    static func make(items: [TaskItem], tasksOn: Bool = false, now: Date, calendar: Calendar = .current) -> Glance {
        var g = Glance()
        g.tasksOn = tasksOn
        g.tasks = TaskLogic.pending(items, now: now, calendar: calendar).count
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let from = now.addingTimeInterval(-300)
        var best: TaskItem?
        var count = 0
        for i in items where i.isEvent && i.hasTime {
            guard let d = i.date, d >= from, d < end else { continue }
            count += 1
            if best == nil || d < best!.date! { best = i }
        }
        g.moreEvents = max(0, count - 1)
        if let e = best, let d = e.date {
            let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "h:mm"
            g.next = "\(f.string(from: d)) \(e.title)"
        }
        return g
    }
}

/// 칩 줄 그리기(알약 안·머리 위 공용)
enum GlanceChips {
    static let height: CGFloat = 22
    private static let clockFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static func font(bold: Bool) -> NSFont { .systemFont(ofSize: 12, weight: bold ? .bold : .semibold) }

    static func width(_ g: Glance) -> CGFloat {
        var w: CGFloat = 0
        if g.showsTasks { w += chipWidth("\(g.tasks)", icon: true) + 4 }
        if !g.next.isEmpty { w += chipWidth(g.next, icon: true) + 4 }
        if !g.clock.isEmpty { w += 10 + (g.clock as NSString).size(withAttributes: [.font: clockFont]).width + 8 }
        return max(0, w - 4)
    }

    private static func chipWidth(_ text: String, icon: Bool) -> CGFloat {
        let t = min((text as NSString).size(withAttributes: [.font: font(bold: true)]).width, 120)
        return t + (icon ? 18 : 0) + 14
    }

    /// `origin`의 왼쪽 아래부터 가로로. dark: 어두운 바탕 위인지
    static func draw(_ g: Glance, at origin: CGPoint, dark: Bool) {
        var x = origin.x
        let y = origin.y
        let chipBG = dark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.06)
        let text = dark ? NSColor.white : NSColor(white: 0.1, alpha: 1)
        let accent = dark ? NSColor(red: 0.45, green: 0.68, blue: 1, alpha: 1) : NSColor(red: 0.12, green: 0.39, blue: 0.92, alpha: 1)
        func chip(_ s: String, symbol: String, color: NSColor, bold: Bool) {
            let w = chipWidth(s, icon: true)
            let r = CGRect(x: x, y: y, width: w, height: height)
            chipBG.setFill()
            NSBezierPath(roundedRect: r, xRadius: height / 2, yRadius: height / 2).fill()
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .bold).applying(.init(paletteColors: [color]))) {
                img.draw(in: CGRect(x: x + 7, y: y + (height - 13) / 2, width: 13, height: 13))
            }
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: s, attributes: [.font: font(bold: bold), .foregroundColor: color == text ? text : color, .paragraphStyle: para])
                .draw(in: CGRect(x: x + 24, y: y + 3, width: w - 30, height: height - 4))
            x += w + 4
        }
        if g.showsTasks { chip("\(g.tasks)", symbol: "checkmark.square", color: accent, bold: true) }
        if !g.next.isEmpty { chip(g.next, symbol: "calendar", color: text, bold: false) }
        if !g.clock.isEmpty {
            x += 2
            text.withAlphaComponent(0.3).setFill()
            NSBezierPath(rect: CGRect(x: x, y: y + 5, width: 1, height: height - 10)).fill()
            NSAttributedString(string: g.clock, attributes: [.font: clockFont, .foregroundColor: text])
                .draw(at: CGPoint(x: x + 8, y: y + 3))
        }
    }
}

/// 오늘 카드: 곰을 한 번 누르면 옆에 뜬다. 할 일·입력·다음 일정. (작업 알림은 원형 메뉴 '작업 목록'에서)
final class TodayCard: NSObject, NSTextFieldDelegate {
    static let shared = TodayCard()
    private var panel: FloatingPanel?
    private var monitors: [Any] = []
    private let input = NSTextField()
    private var stack = NSStackView()
    /// 지금 펫 몸 위치(펫을 옮기면 카드도 자식 창으로 따라가고, 다시 그릴 때 이 값으로 자리를 잡는다)
    private var anchor: () -> CGRect = { .zero }
    private var visible: CGRect = .zero
    /// 꺼내 둔 곰: 아래에(메뉴 막대와 겹치지 않게). 붙은 알약: 화면 안쪽 방향
    private var below = false
    private var problem: String?
    var onOpenSettings: () -> Void = {}
    /// 카드 맨 아래 버튼(설정·메뉴). 여는 쪽(펫/메뉴 막대)이 정한다
    var footer: [(String, () -> Void)] = []
    var isOpen: Bool { panel != nil }
    private static let width: CGFloat = 360

    func toggle(near anchor: @escaping () -> CGRect, in v: CGRect, below: Bool, parent: NSWindow?, growFrom: CGRect? = nil) {
        isOpen ? close() : open(near: anchor, in: v, below: below, parent: parent, growFrom: growFrom)
    }
    /// F27 10차 A+F: 받침대 자리에서 자라나 열린다(받침대 윗변에 붙은 채 아래로). 닫히면 알린다
    private var growFrom: CGRect?
    private var growTop: CGRect?
    var onClose: () -> Void = {}

    /// F34: 자리마다 여는 자리를 정하는 계산(nil이면 예전 규칙)
    private var placer: ((CGSize) -> CGRect?)?

    func open(near anchor: @escaping () -> CGRect, in v: CGRect, below: Bool, parent: NSWindow?, growFrom: CGRect? = nil,
              placer: ((CGSize) -> CGRect?)? = nil) {
        close()
        self.placer = placer
        self.growFrom = growFrom
        growTop = growFrom
        self.anchor = anchor; visible = v; self.below = below; problem = nil
        let p = FloatingPanel(size: CGSize(width: Self.width, height: 200))
        p.appearance = Theme.current.appearance   // F34: 어두운·밝은 테마
        p.keyable = true   // 입력칸을 누르면 바로 칠 수 있게(앱을 앞으로 가져오지는 않음)
        panel = p
        rebuild()
        p.orderFrontRegardless()
        parent?.addChildWindow(p, ordered: .above)   // 펫을 들고 옮기면 같이 움직인다
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { self?.close(); return nil }   // Esc
                return e
            },
        ].compactMap { $0 }
        TaskStore.shared.reload()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changedNote, object: nil)
    }

    func close() {
        defer { if panel == nil, closing { closing = false; onClose(); onClose = {} } }
        closing = panel != nil
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        NotificationCenter.default.removeObserver(self, name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.removeObserver(self, name: Theme.changedNote, object: nil)
        panel?.orderOut(nil); panel = nil
    }

    /// F34 할 일 적기: 열린 카드의 입력에 바로 커서(키 창이 되지만 앱을 앞으로 가져오지는 않음)
    func focusInput() {
        guard let panel, !input.isHidden else { return }
        panel.makeKey()
        panel.makeFirstResponder(input)
    }

    @objc private func changed() { if panel != nil { rebuild() } }
    @objc private func themeChanged() {
        guard let panel else { return }
        panel.appearance = Theme.current.appearance
        rebuild()
    }

    private func label(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = .systemFont(ofSize: size, weight: weight); f.textColor = color
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    private func box(_ views: [NSView], spacing: CGFloat = 2) -> NSView {
        let s = NSStackView(views: views)
        s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing
        s.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        s.wantsLayer = true
        s.layer?.cornerRadius = 14
        s.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        s.translatesAutoresizingMaskIntoConstraints = false
        s.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        return s
    }

    /// F28: 줄에 커서를 올리면 오른쪽 끝에 휴지통(바꿀 수 없는 캘린더는 없음). 누르면 4초 되돌리기 뒤 지움
    private func trashRow(_ content: NSView, _ item: TaskItem) -> NSView {
        guard item.ref?.calendar.allowsContentModifications == true else { return content }
        return TrashRow(content, width: Self.width - 28 - 24) { TaskStore.shared.deleteLater(item) }
    }

    /// 색 제목 + 줄들을 담은 덩어리(F27 4번 B)
    private func block(_ title: String, _ color: NSColor, _ rows: [NSView], onClick: (() -> Void)? = nil) -> NSView {
        let head = label(title, size: 12, weight: .bold, color: color)
        let b = box([head] + rows, spacing: 6)
        if let onClick {
            b.addGestureRecognizer(BlockClick(onClick))
        }
        return b
    }

    /// 입력칸은 창이 열려 있는 동안 그대로 두고, 위·아래 줄만 바꾼다(입력 중 contentView를 다시 만들면 포커스·한글 조합이 끊긴다).
    private func rebuild() {
        guard let p = panel else { return }
        let now = Date()
        let store = TaskStore.shared
        let pending = TaskLogic.pending(store.items, now: now)
        var top: [NSView] = [], bottom: [NSView] = []

        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 EEEE"
        top.append(label("오늘 · " + f.string(from: now), size: 15, weight: .bold))

        if TaskStore.anyOn {
            // 할 일
            var todos: [NSView] = pending.prefix(4).map { item in
                let b = ClosureButton(item.title) { TaskStore.shared.complete(item) }
                b.setButtonType(.switch)
                b.font = .systemFont(ofSize: 13)
                return trashRow(b, item)
            }
            if pending.count > 4 { todos.append(label("외 \(pending.count - 4)개", size: 11, color: .secondaryLabelColor)) }
            if todos.isEmpty { todos = [label(TaskStore.remindersOn ? "남은 할 일이 없어요" : "설정에서 미리 알림을 켜면 보여요", size: 12, color: .secondaryLabelColor)] }
            // F32: 오늘 끝낸 할 일은 맨 아래에 흐린 취소선(최대 3줄). 체크를 풀면 완료를 푼다
            let done = TaskLogic.doneToday(store.doneItems, now: now)
            todos += done.prefix(3).map { item in
                let b = ClosureButton("") { TaskStore.shared.uncomplete(item) }
                b.setButtonType(.switch)
                b.state = .on
                b.attributedTitle = NSAttributedString(string: item.title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
                                                                                         .strikethroughStyle: NSUnderlineStyle.single.rawValue])
                return b
            }
            if done.count > 3 { todos.append(label("끝낸 것 외 \(done.count - 3)개", size: 11, color: .secondaryLabelColor)) }
            top.append(block(pending.isEmpty ? "할 일" : "할 일 \(pending.count)", Theme.current == .dark ? NSColor(red: 0.54, green: 0.71, blue: 1, alpha: 1) : NSColor(red: 0.12, green: 0.39, blue: 0.92, alpha: 1), todos))
            // 일정(설정한 기간까지)
            let events = TaskLogic.upcomingEvents(store.items, now: now, days: TaskStore.eventDays)
            var evRows: [NSView] = events.prefix(4).map { e in
                let d = e.date ?? now
                let mins = Int(d.timeIntervalSince(now) / 60)
                let when = mins >= 0 && mins < 60 ? " · \(mins)분 뒤" : ""
                let l = label(TaskWindow.timeText(d, hasTime: e.hasTime) + "  " + e.title + when, size: 13, weight: .semibold)
                // F28: 일정을 누르면 그 자리에서 고치기(이름·날짜·시간). 바꿀 수 없는 캘린더(공휴일 등)는 안내만
                let row = ClickRow(views: [l])
                row.toolTip = e.ref?.calendar.allowsContentModifications == true ? "눌러서 고치기" : "이 캘린더는 고칠 수 없어요"
                row.onClick = { [weak row] in
                    guard let row, e.ref?.calendar.allowsContentModifications == true else { NSSound.beep(); return }
                    TaskWindow.shared.edit(e, from: row)
                }
                return trashRow(row, e)
            }
            if events.count > 4 { evRows.append(label("외 \(events.count - 4)개", size: 11, color: .secondaryLabelColor)) }
            if evRows.isEmpty { evRows = [label(TaskStore.eventsOn ? "\(TaskStore.eventDays)일 안에 일정이 없어요" : "설정에서 캘린더를 켜면 보여요", size: 12, color: .secondaryLabelColor)] }
            top.append(block("일정", Theme.current == .dark ? NSColor(red: 1, green: 0.82, blue: 0.54, alpha: 1) : NSColor(red: 0.75, green: 0.42, blue: 0, alpha: 1), evRows))
            if let problem { let l = label(problem, size: 12, color: .systemRed); l.lineBreakMode = .byWordWrapping; l.preferredMaxLayoutWidth = Self.width - 28; bottom.append(l) }
        } else {
            top.append(box([label("할 일·일정을 켜면 여기에 보여요", size: 13, color: .secondaryLabelColor),
                            ClosureButton("설정 열기") { [weak self] in self?.close(); self?.onOpenSettings() }]))
        }
        input.isHidden = !TaskStore.anyOn
        if !footer.isEmpty {
            let buttons: [NSView] = footer.map { f in
                let b = ClosureButton(f.0) { [weak self] in self?.close(); f.1() }
                b.bezelStyle = .inline; b.font = .systemFont(ofSize: 12)
                return b
            }
            let row = NSStackView(views: buttons); row.spacing = 8
            bottom.append(row)
        }

        if p.contentView !== root { buildRoot(in: p) }
        topStack.setViews(top, in: .leading)
        bottomStack.setViews(bottom, in: .leading)
        bottomStack.isHidden = bottom.isEmpty
        let size = CGSize(width: Self.width, height: stack.fittingSize.height)
        let target = place(size)
        if let g = growFrom, !p.isVisible || p.frame.size == CGSize(width: Self.width, height: 200) {
            // 처음 열 때만: 받침대 크기에서 시작해 카드로 늘어난다
            growFrom = nil
            p.setFrame(g, display: true)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { p.setFrame(target, display: true) }
            else { NSAnimationContext.runAnimationGroup { $0.duration = 0.25; $0.timingFunction = CAMediaTimingFunction(name: .easeOut); p.animator().setFrame(target, display: true) } }
        } else {
            p.setFrame(target, display: true)
        }
    }

    private let root = NSView()
    private let topStack = NSStackView(), bottomStack = NSStackView()

    /// 창마다 한 번: 유리 배경 + [위 줄, 입력칸, 아래 줄]
    private func buildRoot(in p: FloatingPanel) {
        root.subviews.forEach { $0.removeFromSuperview() }
        root.frame = CGRect(origin: .zero, size: p.frame.size)
        root.wantsLayer = true
        root.layer?.cornerRadius = 22
        root.layer?.masksToBounds = true
        for s in [topStack, bottomStack] { s.orientation = .vertical; s.alignment = .leading; s.spacing = 10 }
        if input.target == nil {
            input.placeholderString = "할 일 또는 일정 추가"
            input.font = .systemFont(ofSize: 14)
            input.bezelStyle = .roundedBezel
            input.delegate = self
            input.target = self; input.action = #selector(submit)
            input.cell?.sendsActionOnEndEditing = false   // 칸을 떠날 때는 추가하지 않는다
            input.translatesAutoresizingMaskIntoConstraints = false
            input.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        }
        stack = NSStackView(views: [topStack, input, bottomStack])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 14, bottom: 14, right: 14)
        let glass = makeGlass(cornerRadius: 22, frame: root.bounds, theme: .current)
        glass.autoresizingMask = [.width, .height]
        stack.autoresizingMask = [.width, .height]
        stack.frame = root.bounds
        root.addSubview(glass)
        root.addSubview(stack)
        p.contentView = root
    }

    /// 펫 옆(화면 안쪽 방향), 화면 밖으로 나가지 않게
    private var closing = false

    private func place(_ size: CGSize) -> CGRect {
        if let r = placer?(size) { return r }
        if let g = growTop {   // 받침대 윗변에 붙여 아래로(A+F)
            let v = visible
            let x = min(max(g.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8)
            var y = g.maxY - size.height
            if y < v.minY + 8 { y = v.minY + 8 }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let near = anchor()
        let v = visible, shown = near.intersection(v).isNull ? near : near.intersection(v)
        if below {   // 몸 아래 가운데, 아래 자리가 모자라면 위로
            let x = min(max(shown.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8)
            var y = shown.minY - size.height - 12
            if y < v.minY + 8 { y = min(shown.maxY + 12, v.maxY - size.height - 8) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        var x = shown.midX > v.midX ? shown.minX - size.width - 10 : shown.maxX + 10
        x = min(max(x, v.minX + 8), v.maxX - size.width - 8)
        var y = shown.midY - size.height / 2
        if shown.maxY > v.maxY - 60 { y = shown.minY - size.height - 8; x = min(max(shown.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8) }
        y = min(max(y, v.minY + 8), v.maxY - size.height - 8)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// ↩(텍스트 칸 동작). 한글 조합 중 ↩도 조합이 끝난 뒤 여기로 온다.
    @objc private func submit() {
        let text = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard panel != nil, !text.isEmpty else { return }
        let r = QuickParse.parse(text)
        let store = TaskStore.shared
        problem = store.add(title: r.title, date: r.date, hasTime: r.hasTime, asEvent: r.hasTime && store.canAddEvent)
        if problem == nil { input.stringValue = "" } else { NSSound.beep() }
        rebuild()
        panel?.makeFirstResponder(input)
    }
}

/// 덩어리 누르기: 동작을 인식기가 직접 들고 있어 뷰와 함께 사라진다(공유 표에 남던 누수 없앰)
final class BlockClick: NSClickGestureRecognizer {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

/// 받침대 목록의 할 일 동그라미: 누르면 ✓, 1초 뒤 완료. 그 사이 다시 누르면 되돌림
final class CheckCircle: NSView {
    private let color: NSColor, onToggle: (Bool) -> Void, commit: () -> Void
    private var done = false, work: DispatchWorkItem?
    init(color: NSColor, onToggle: @escaping (Bool) -> Void, commit: @escaping () -> Void) {
        self.color = color; self.onToggle = onToggle; self.commit = commit
        super.init(frame: .zero)
        toolTip = "눌러서 완료"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 4, dy: 4)
        let circle = NSBezierPath(ovalIn: r)
        if done {
            color.setFill(); circle.fill()
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: r.minX + r.width * 0.26, y: r.midY))
            tick.line(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.3))
            tick.line(to: CGPoint(x: r.minX + r.width * 0.76, y: r.minY + r.height * 0.7))
            tick.lineWidth = 1.8; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(0.75).setStroke(); tick.stroke()
        } else {
            circle.lineWidth = 1.6; color.setStroke(); circle.stroke()
        }
    }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        done.toggle(); needsDisplay = true; onToggle(done)
        work?.cancel(); work = nil
        guard done else { return }
        let w = DispatchWorkItem { [weak self] in self?.commit() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// F28 시안 C: 커서를 올린 줄에만 회색 휴지통(13pt), 휴지통 위에선 빨간색
final class TrashRow: NSStackView {
    private let trash: TrashButton
    init(_ content: NSView, width: CGFloat, onDelete: @escaping () -> Void) {
        trash = TrashButton(onDelete)
        super.init(frame: .zero)
        orientation = .horizontal; spacing = 6
        content.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (content as? NSButton)?.cell?.lineBreakMode = .byTruncatingTail
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        setViews([content, spacer, trash], in: .leading)
        trash.alphaValue = 0
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { trash.alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { trash.alphaValue = 0 }
}

final class TrashButton: NSButton {
    private let onDelete: () -> Void
    init(_ onDelete: @escaping () -> Void) {
        self.onDelete = onDelete
        super.init(frame: .zero)
        isBordered = false; imagePosition = .imageOnly; toolTip = "지우기(4초 안에 되돌릴 수 있어요)"
        image = NSImage(systemSymbolName: "trash", accessibilityDescription: "지우기")?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        contentTintColor = .secondaryLabelColor
        target = self; action = #selector(fire)
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { onDelete() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { contentTintColor = .systemRed }
    override func mouseExited(with event: NSEvent) { contentTintColor = .secondaryLabelColor }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// 누르면 동작하는 줄(손가락 커서)
final class ClickRow: NSStackView {
    var onClick: () -> Void = {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
