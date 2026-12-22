import AppKit
import Carbon
import EventKit

// 메뉴 막대 글(칩)과 합친 창의 투데이뷰

/// 칩에 보일 것: 남은 할 일 수, 다음 일정, 작업 상태 점. 순수 계산(자체 검사 대상).
struct Glance: Equatable {
    var tasks = 0
    var tasksOn = false
    /// "2:00 치과" (오늘 남은 시간 있는 일정 중 가장 가까운 것)
    var next = ""
    var isEmpty: Bool { !showsTasks && next.isEmpty }   // 작업 상태는 칩이 아니라 곰의 유리 배지로(F26 5차)
    /// F26 H2: 0개면 ✓ 칩을 숨긴다(볼 게 없는 칩이 원형 메뉴 칸을 덮지 않게)
    var showsTasks: Bool { tasks > 0 }
    /// F26 메뉴 막대만: "3 · 2:00 치과" (작업 점은 따로 색으로)
    var menuTitle: String { ((showsTasks ? ["\(tasks)"] : []) + (next.isEmpty ? [] : [next])).joined(separator: " · ") }

    static func make(items: [TaskItem], count: Int, tasksOn: Bool = false, now: Date, calendar: Calendar = .current) -> Glance {
        var g = Glance()
        g.tasksOn = tasksOn
        g.tasks = count
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let from = now.addingTimeInterval(-300)
        var best: TaskItem?
        for i in items where i.isEvent && i.hasTime {
            guard let d = i.date, d >= from, d < end else { continue }
            if best == nil || d < best!.date! { best = i }
        }
        if let e = best, let d = e.date {
            let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "h:mm"
            g.next = "\(f.string(from: d)) \(e.title)"
        }
        return g
    }
}

enum TodayList {
    /// 입력 한 줄의 칩 글: "할 일 · 오후 3시까지" · "일정 · 오늘 오후 5시" · "오늘 할 일"
    static func chip(_ r: QuickParse.Result, _ kind: EntryKind, stack: String?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "ko_KR")
        var when = "", day = ""
        if let d = r.date {
            day = calendar.isDate(d, inSameDayAs: now) ? "오늘" : calendar.isDate(d, inSameDayAs: now.addingTimeInterval(86400)) ? "내일" : { f.dateFormat = "M월 d일"; return f.string(from: d) }()
            if r.hasTime { f.dateFormat = calendar.component(.minute, from: d) == 0 ? "a h시" : "a h시 m분"; when = f.string(from: d) }
        }
        switch kind {
        case .deadline: return "할 일 · " + [day == "오늘" && r.hasTime ? "" : day, when].filter { !$0.isEmpty }.joined(separator: " ") + "까지"
        case .event: return "일정 · " + [day, when].filter { !$0.isEmpty }.joined(separator: " ")
        case .today: return "오늘 할 일"
        case .queue: return "쌓아 둘 일" + (stack.map { " · " + $0 } ?? "")
        }
    }

    /// 줄 오른쪽 글: 지난 날짜 '어제부터', 마감 '마감'·'지남', 한 시간 안 일정 '10분 뒤'
    static func note(_ i: TaskItem, now: Date, calendar: Calendar = .current) -> (text: String, late: Bool, soon: Bool) {
        if let s = TodayTasks.sinceText(i, now: now, calendar: calendar) { return (s, false, false) }
        guard i.hasTime, let d = i.date, calendar.isDate(d, inSameDayAs: now) else { return ("", false, false) }
        if !i.isEvent { return d < now ? ("지남", true, false) : ("마감", false, false) }
        let m = Int((d.timeIntervalSince(now) / 60).rounded(.up))
        return m > 60 || m <= -2 ? ("", false, false) : (m > 0 ? "\(PillInfo.lead(m)) 뒤" : "지금", false, true)
    }
}

/// 합친 창이 그리는 내용 한 벌(할 일을 읽을 때마다 새로)
struct TaskSnapshot {
    var access = TaskStore.Access.ok
    var loading = false
    var now = Date()
    var cats: [BoardCategory] = []
    var today = TodayTasks()
    /// cats와 같은 순서의 '쌓아 둔 일'
    var stacks: [[TaskItem]] = []
    var newItems: [TaskItem] = []
    var done = 0
    /// 업데이트 뒤 옮긴 '작업 중' 할 일 수(안내를 확인하면 0)
    var moved = 0
    var missing: [String] = []
    var later: [LaterItem] = []
    var canStack: Bool { !cats.isEmpty }
    var stackHome: BoardCategory? { cats.first { $0.name == "아이디어" } ?? cats.first }

    func cat(_ i: TaskItem) -> BoardCategory? { i.isEvent ? nil : cats.first { $0.id == i.listID } }

    static func load() -> TaskSnapshot {
        if let s = TaskSample.shared { return s }
        let store = TaskStore.shared
        var d = TaskSnapshot()
        d.later = LaterStore.shared.items
        d.access = store.reminderAccess
        if d.access == .off, TaskStore.eventsOn { d.access = .ok }   // 일정만 켠 경우: 일정은 보여 준다
        guard d.access == .ok else { return d }
        d.loading = !store.loaded
        d.cats = store.categories.map { BoardCategory(id: $0.calendarIdentifier, name: $0.title, color: $0.color ?? .systemGray) }
        d.today = store.today
        d.stacks = d.cats.map { TaskQueue.stack(store.items, category: $0.id, order: store.order(of: $0.id), now: d.now) }
        d.newItems = d.cats.isEmpty ? [] : store.newItems
        d.done = TaskLogic.doneToday(store.doneItems, now: d.now).count
        d.moved = store.movedCount
        d.missing = store.missingDefaultCategories
        return d
    }
}

/// 개발 확인용 예시(시안과 같은 내용). TASKY_SAMPLE=base|moved|new|done|empty|deny|load|nocat. 실제 미리 알림은 읽거나 쓰지 않는다
enum TaskSample {
    static let shared = ProcessInfo.processInfo.environment["TASKY_SAMPLE"].map { make($0) }
    static func make(_ mode: String) -> TaskSnapshot {
        let cal = Calendar.current, day = cal.startOfDay(for: Date()), now = day.addingTimeInterval(13 * 3600 + 50 * 60)
        var d = TaskSnapshot(); d.now = now
        if mode == "deny" { d.access = .denied; return d }
        d.missing = TaskQueue.defaultCategories
        if mode == "nocat" { return d }
        d.cats = [("일", 0x3B82F6), ("개발/프로젝트", 0xA855F7), ("공부", 0x06B6D4), ("생활", 0x22C55E), ("아이디어", 0x94A3B8)].map { BoardCategory(id: $0.0, name: $0.0, color: Style.rgb($0.1)) }
        func t(_ n: String, _ c: String?, _ p: TaskPriority = .normal, day off: Int? = nil, h: Double? = nil) -> TaskItem {
            TaskItem(id: n, title: n, date: off.map { cal.date(byAdding: .day, value: $0, to: day)!.addingTimeInterval((h ?? 0) * 3600) }, hasTime: h != nil, isEvent: false, listID: c, priority: p)
        }
        func e(_ n: String, _ h: Double) -> TaskItem { TaskItem(id: n, title: n, date: day.addingTimeInterval(h * 3600), hasTime: true, isEvent: true) }
        var items = [e("아침 회의", 9), e("디자인 리뷰", 14), e("운동", 19.5),
                     t("거래처 회신", "일", .high), t("월간 보고서", "일"), t("독 빼꼼 목업 다듬기", "개발/프로젝트", .high), t("리팩터링 메모", "개발/프로젝트"), t("다크 모드 실험", "개발/프로젝트", .low),
                     t("영어 단어 30개", "공부"), t("세금 신고 서류 모으기", "생활", .high, day: 6), t("우유 사기", "생활"), t("책장 정리", "생활", .low), t("캐릭터 날씨 반응", "아이디어"), t("명령어 팔레트", "아이디어")]
        let todo = [t("디자인 시안 정리", "개발/프로젝트", .high, day: 0), t("견적서 작성", "일", .high, day: 0), t("월말 정산 자료", "일", .high, day: -1, h: 18), t("SwiftUI 강의 3강", "공부", day: 0),
                    t("블로그 글 초안", "개발/프로젝트", day: -4), t("이사 업체 알아보기", "생활", day: 0), t("은행 들르기", "생활", .low, day: 0), t("회고 메모 보내기", "일", day: 0, h: 18), t("택배 반품 접수", "생활", day: 0, h: 11),
                    t("겨울 옷 정리", "생활", .low, day: -12), t("옛 사진 백업", "생활", .low, day: -20)]
        if mode != "done", mode != "empty" { items += todo }
        d.today = .make(items: items, order: [], categories: d.cats.map(\.id), now: now)
        d.stacks = d.cats.map { TaskQueue.stack(items, category: $0.id, order: [], now: now) }
        d.done = mode == "empty" ? 0 : 3
        d.loading = mode == "load"
        if mode == "moved" { d.moved = 5 }
        if mode == "new" { d.newItems = [t("우유 사기", nil), t("견적서 회신", nil)] }
        return d
    }
}

// MARK: - 두 탭이 같이 쓰는 그리기·끌기

class TaskCanvas: Canvas {
    var data = TaskSnapshot() { didSet { rebuild() } }
    var onOpenSettings: () -> Void = {}, onResize: () -> Void = {}
    var minHeight: CGFloat = 0

    /// 끌어 놓을 수 있는 칸
    struct Zone { var rect: CGRect; var target: TaskDrop.Target; var sideways: Bool; var cells: [(rect: CGRect, item: TaskItem)]; var all: [TaskItem]; var filter: TaskPriority? }
    var zones: [Zone] = []
    /// 끌 수 있는 줄
    var grabs: [(rect: CGRect, item: TaskItem)] = []
    private var press: (item: TaskItem, at: CGPoint)?
    private var dragAt: CGPoint?
    var dragging: TaskItem? { dragAt == nil ? nil : press?.item }
    /// 네모를 막 누른 줄(0.38초 뒤 끝냄)
    private var checked: Set<String> = []

    func rebuild() { checked = []; needsDisplay = true }
    func contentHeight(width: CGFloat) -> CGFloat { 0 }
    override func draw(_ dirtyRect: NSRect) { zones = []; grabs = []; super.draw(dirtyRect); paintDrag() }

    // MARK: 하는 일

    func finish(_ i: TaskItem) {
        guard !checked.contains(i.id) else { return }
        checked.insert(i.id); needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
            TaskStore.shared.complete(i)
            self?.checked.remove(i.id); self?.needsDisplay = true
        }
    }
    func edit(_ i: TaskItem, _ r: CGRect) {
        guard TaskSample.shared != nil || i.ref?.calendar.allowsContentModifications == true else { NSSound.beep(); DoneToast.show(text: "이 항목은 고칠 수 없어요."); return }
        guard let w = window else { return }
        TaskEditor.shared.edit(i, near: w.convertToScreen(convert(r, to: nil)), of: w, below: self is AllView)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rows.last(where: { $0.rect.contains(p) })?.item, !i.isEvent, i.ref?.calendar.allowsContentModifications == true else { return nil }
        let m = NSMenu(), store = TaskStore.shared
        m.addItem(ClosureMenuItem("끝내기") { [weak self] in self?.finish(i) })
        if i.date == nil { m.addItem(ClosureMenuItem("오늘 하기") { store.setToday(i) }) }
        else if canClear(i) { m.addItem(ClosureMenuItem("오늘에서 빼기") { store.clearToday(i) }) }
        m.addItem(.separator())
        for v in TaskPriority.allCases {
            let e = ClosureMenuItem("우선순위 " + v.title) { store.edit(i, say: "우선순위를 \(TaskDrop.ro(v.title)) 바꿨어요") { $0.priority = v.ek } }
            e.state = i.priority == v ? .on : .off
            m.addItem(e)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("지우기") { store.deleteLater(i) })
        return m
    }
    var rows: [(rect: CGRect, item: TaskItem)] = []

    /// '오늘에서 빼기'를 보일 수 있는지
    func canClear(_ i: TaskItem) -> Bool {
        guard !i.isEvent, let d = i.date, d < Calendar.current.startOfDay(for: data.now).addingTimeInterval(86400) else { return false }
        return TodayTasks.clearBlock(hasTime: i.hasTime, repeats: TaskStore.shared.repeats(i)) == nil
    }

    // MARK: 조각

    func check(_ i: TaskItem, _ r: CGRect, big: Bool = false) {
        checkbox(r, on: checked.contains(i.id), border: big ? Style.onAccent : Style.ctl, fill: big ? Style.onAccent : Style.ink, tick: big ? Style.accent : Style.win, "\(i.title) 끝내기") { [weak self] in self?.finish(i) }
    }
    func isChecked(_ i: TaskItem) -> Bool { checked.contains(i.id) }
    static func catWidth(_ c: BoardCategory) -> CGFloat { 12 + ceil(text(c.name, 12, .black).size().width) }
    @discardableResult
    func category(_ c: BoardCategory, x: CGFloat, mid: CGFloat, max: CGFloat = .infinity, ink: NSColor? = nil) -> CGFloat {
        (ink ?? c.color).setFill(); NSBezierPath(ovalIn: CGRect(x: x, y: mid - 3.5, width: 7, height: 7)).fill()
        return 12 + line(Self.text(c.name, 12, ink ?? Style.ink2), x: x + 12, mid: mid, max: max - 12)
    }

    /// 안내 상자(권한 없음·카테고리 없음)의 높이와 그리기
    typealias Block = (height: CGFloat, draw: (CGRect) -> Void)
    func box(_ title: String, _ body: String, _ buttons: [(String, () -> Void)], width: CGFloat) -> Block {
        let b = Self.text(body, 13, Style.ink2, wrap: true), h = Self.height(b, width - 36)
        return (18 + 20 + 4 + h + 12 + 28 + 18, { [weak self] r in
            guard let self else { return }
            self.fill(r, 12, Style.group)
            if Style.moreContrast { self.stroke(r, 12, Style.line) }
            self.line(Self.text(title, 15, Style.ink, .semibold), x: r.minX + 18, mid: r.minY + 28)
            b.draw(with: CGRect(x: r.minX + 18, y: r.minY + 42, width: r.width - 36, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            var x = r.minX + 18
            for (k, e) in buttons.enumerated() { x = self.button(e.0, x: x, mid: r.maxY - 32, k == 0 ? .go : .plain, e.1).maxX + 8 }
        })
    }
    func accessBox(width: CGFloat) -> Block? {
        switch data.access {
        case .ok: return nil
        case .off: return box("할 일이 꺼져 있어요", "설정에서 켜면 Mac의 미리 알림에 적은 할 일을 바로 보여 줘요.", [("설정 열기", { [weak self] in self?.onOpenSettings() })], width: width)
        case .notAsked, .denied:
            let ask: (String, () -> Void) = data.access == .notAsked ? ("권한 허용", { TaskStore.shared.setEnabled(.reminder, true) { MainWindow.shared.reload() } }) : ("시스템 설정 열기", { TaskStore.openPermission(.reminder) })
            return box("미리 알림을 읽을 수 없어요", "Tasky의 할 일은 Mac의 미리 알림 앱에 저장돼요. 권한을 켜면 바로 보여요.", [ask, ("다시 확인", { TaskStore.shared.start(); MainWindow.shared.reload() })], width: width)
        }
    }
    /// 추천 하나 + [오늘 하기]
    func suggestion(width: CGFloat) -> Block {
        guard let i = data.today.suggestion else {
            return (30, { [weak self] r in self?.line(Self.text("쌓아 둔 일도 없어요. 떠오르는 일을 적어 보세요", 13, Style.ink2), x: r.minX + 8, mid: r.midY, max: r.width - 16) })
        }
        let bw = Self.buttonWidth("오늘 하기", small: false)
        let t = Self.text(i.title, 15, Style.ink, .semibold, wrap: true), h = Self.height(t, width - 28 - 12 - bw)
        return (12 + 16 + 1 + h + 2 + 17 + 12, { [weak self] r in
            guard let self else { return }
            self.fill(r, 13, Style.group); self.stroke(r, 13, Style.accentText, 1.5, dash: true)
            self.line(Self.text("쌓아 둔 일에서 추천해요", 12, Style.ink2), x: r.minX + 14, mid: r.minY + 20)
            t.draw(with: CGRect(x: r.minX + 14, y: r.minY + 29, width: r.width - 40 - bw, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            var x = r.minX + 14
            if let c = self.data.cat(i) { x += self.category(c, x: x, mid: r.maxY - 20) + 14 }
            self.line(Self.text(i.priority.title, 12, Style.ink2), x: x, mid: r.maxY - 20)
            self.button("오늘 하기", x: r.maxX - 14, mid: r.midY, right: true, .go) { TaskStore.shared.setToday(i) }
        })
    }

    // MARK: 끌기

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        window?.makeFirstResponder(nil)
        let p = convert(event.locationInWindow, from: nil)
        press = grabs.last { $0.rect.contains(p) }.map { ($0.item, p) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let s = press else { return }
        let p = convert(event.locationInWindow, from: nil)
        if dragAt == nil, hypot(p.x - s.at.x, p.y - s.at.y) < 4 { return }
        if dragAt == nil { TaskEditor.shared.close() }
        dragAt = p
        autoscroll(with: event)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        defer { press = nil; dragAt = nil; needsDisplay = true }
        guard let i = dragging else { super.mouseUp(with: event); return }
        let p = convert(event.locationInWindow, from: nil)
        guard let z = zones.last(where: { $0.rect.contains(p) }) else { return }
        let d = Self.drop(z, i, at: p)
        let cats = data.cats
        switch TaskDrop.plan(i, to: z.target, at: d.index, in: z.all.filter { $0.id != i.id }, repeats: TaskStore.shared.repeats(i), name: { id in cats.first { $0.id == id }?.name ?? "" }, filter: z.filter, now: data.now) {
        case .refuse(let why): DoneToast.show(text: why)
        case .apply(let plan): TaskStore.shared.apply(plan, to: i, target: z.target)
        }
    }
    /// 놓을 자리: 보이는 줄 사이의 자리(v)와, 움직인 것을 뺀 전체 줄에서의 자리(index)
    static func drop(_ z: Zone, _ moving: TaskItem, at p: CGPoint) -> (v: Int, index: Int) {
        let v = z.cells.firstIndex { z.sideways ? p.x < $0.rect.midX : p.y < $0.rect.midY } ?? z.cells.count
        let all = z.all.filter { $0.id != moving.id }
        if let next = z.cells[v...].first(where: { $0.item.id != moving.id }) { return (v, all.firstIndex { $0.id == next.item.id } ?? all.count) }
        if let last = z.cells.last(where: { $0.item.id != moving.id }) { return (v, (all.firstIndex { $0.id == last.item.id } ?? all.count - 1) + 1) }
        return (v, all.count)
    }
    private func paintDrag() {
        guard let i = dragging, let p = dragAt else { return }
        if let z = zones.last(where: { $0.rect.contains(p) }) {
            let v = Self.drop(z, i, at: p).v
            Style.ring.setFill()
            if let c = v < z.cells.count ? z.cells[v].rect : z.cells.last?.rect {
                let end = v == z.cells.count
                (z.sideways ? CGRect(x: (end ? c.maxX + 4 : c.minX - 6), y: c.minY, width: 2, height: c.height) : CGRect(x: c.minX, y: (end ? c.maxY : c.minY) - 1, width: c.width, height: 2)).fill()
            } else { stroke(z.rect, 12, Style.ring, 2, dash: true) }
        }
        let t = Self.text(i.title, 13, Style.ink, .medium), w = min(240, ceil(t.size().width) + 24)
        let g = CGRect(x: p.x - 20, y: p.y - 16, width: w, height: 32)
        fill(g, 9, Style.group); stroke(g, 9, Style.ctl)
        line(t, x: g.minX + 12, mid: g.midY, max: w - 24)
    }
}

// MARK: - 투데이뷰

final class TodayView: TaskCanvas {
    var typing: () -> Bool = { false }
    var mascot: NSImage?
    private var showOld = false, showNew = false
    private var built: (width: CGFloat, typing: Bool, blocks: [Block])?

    override func rebuild() { built = nil; super.rebuild() }
    override func contentHeight(width: CGFloat) -> CGFloat { blocks(width).reduce(2) { $0 + $1.height } }

    private func blocks(_ width: CGFloat) -> [Block] {
        if let b = built, b.width == width, b.typing == typing() { return b.blocks }
        let b = make(width - 32)
        built = (width, typing(), b)
        return b
    }
    override func paint() {
        rows = []
        var y: CGFloat = 2
        for b in blocks(bounds.width) { b.draw(CGRect(x: 16, y: y, width: bounds.width - 32, height: b.height)); y += b.height }
    }

    private func make(_ w: CGFloat) -> [Block] {
        var out: [Block] = []
        let d = data, t = d.today, todos = t.todos
        out.append((4 + 23 + 12, { [weak self] r in self?.head(r) }))
        if let b = accessBox(width: w) { out.append((6, { _ in })); out.append(b); out.append((14, { _ in })); laterRows(&out); return out }
        if d.moved > 0 {
            out.append((74, { [weak self] r in
                guard let self else { return }
                self.fill(r, 13, Style.group); self.stroke(r, 13, Style.line)
                self.line(Self.text("작업 중이던 \(d.moved)개를 오늘 할 일로 옮겼어요", 13, Style.ink, .semibold), x: r.minX + 14, mid: r.minY + 20, max: r.width - 90)
                self.line(Self.text("맨 위부터 하나씩 끝내면 돼요.", 12, Style.ink2), x: r.minX + 14, mid: r.minY + 38)
                self.line(Self.text("못 끝낸 일은 내일도 남아 있어요.", 12, Style.ink2), x: r.minX + 14, mid: r.minY + 54)
                self.button("확인", x: r.maxX - 14, mid: r.midY, right: true, small: true) { TaskStore.shared.clearMoved() }
            }))
            out.append((14, { _ in }))
        }
        if d.loading { out.append((26, { [weak self] r in self?.line(Self.text("미리 알림에서 불러오는 중… 지난 내용을 먼저 보여 줘요", 12, Style.ink2), x: r.minX + 8, mid: r.minY + 8) })) }
        let start = out.count
        if showNew, !d.newItems.isEmpty {
            out.append(section("아이폰이나 Siri로 적은 일", "어디에 넣을까요?", first: true))
            for i in d.newItems.prefix(6) { out.append((34, { [weak self] r in self?.newRow(i, r) })) }
        }
        let key = Dictionary(uniqueKeysWithValues: todos.prefix(8).enumerated().map { ($1.id, "⌘\($0 + 1)") })
        if !todos.isEmpty {
            out.append(section("오늘 할 일 \(todos.count)개", "⌘1\(todos.count > 1 ? "~\(min(8, todos.count))" : "")로 끝내기", first: out.count == start))
            let from = out.count
            var last: TaskPriority?
            for (k, i) in t.list.enumerated() {
                if k == 0 { out.append(big(i, key[i.id] ?? "", w)) }
                else { out.append(row(i, gut: k == 1 || last != i.priority ? i.priority.title : "", key[i.id] ?? "", drag: true)) }
                last = i.priority
            }
            if !t.list.isEmpty {   // 끌어 놓을 칸: 이 줄들이 차지한 곳
                let h = out[from...].reduce(0) { $0 + $1.height }
                let cells = out[from...].map(\.height)
                out.insert((0, { [weak self] r in
                    var y = r.minY
                    let rects = cells.map { c -> CGRect in defer { y += c }; return CGRect(x: r.minX, y: y, width: r.width, height: c) }
                    self?.zones.append(Zone(rect: CGRect(x: r.minX, y: r.minY, width: r.width, height: h), target: .today, sideways: false, cells: Array(zip(rects, t.list)).map { ($0, $1) }, all: t.list, filter: nil))
                }), at: from)
            }
        } else if d.loading == false {
            if d.done > 0 { out.append((14 + 96 + 6 + 22 + 10, { [weak self] r in self?.yay(r) })) }
            else { out.append((36, { [weak self] r in self?.line(Self.text("오늘 할 일이 없어요", 15, Style.ink, .semibold), x: r.minX + 8, mid: r.minY + 19) })) }
            let s = suggestion(width: w)
            out.append((6 + s.height + 4, { r in s.draw(CGRect(x: r.minX, y: r.minY + 6, width: r.width, height: s.height)) }))
        }
        if !typing() {
            if !t.timed.isEmpty {
                if !t.list.isEmpty || todos.isEmpty { out.append(section("시간이 정해진 일", "")) }
                var shown = false
                let f = DateFormatter(); f.dateFormat = "H:mm"
                let nowLine: Block = (20, { [weak self] r in
                    guard let self else { return }
                    let x = r.minX + 8 + self.line(Self.text("지금 \(f.string(from: d.now))", 12, Style.now, .semibold), x: r.minX + 8, mid: r.midY) + 8
                    Style.now.setFill(); CGRect(x: x, y: r.midY - 0.75, width: r.maxX - 8 - x, height: 1.5).fill()
                })
                for i in t.timed {
                    if !shown, i.hasTime, i.date! > d.now { shown = true; out.append(nowLine) }
                    out.append(i.id == todos.first?.id ? big(i, "⌘1", w) : row(i, gut: i.hasTime ? f.string(from: i.date!) : "종일", key[i.id] ?? "", drag: false))
                }
                if !shown { out.append(nowLine) }
            }
            laterRows(&out)
            if !t.old.isEmpty {
                out.append((44, { [weak self] r in self?.fold(CGRect(x: r.minX, y: r.minY + 10, width: r.width, height: 34), t.old.count) }))
                if showOld { for i in t.old { out.append(row(i, gut: "", "", drag: false)) } }
            }
        }
        out.append((6, { _ in }))
        guard d.loading else { return out }
        return out.enumerated().map { k, b in k < start ? b : (b.height, { r in   // 지난 내용은 흐리게
            let g = NSGraphicsContext.current?.cgContext; g?.saveGState(); g?.setAlpha(0.55); b.draw(r); g?.restoreGState()
        }) }
    }

    /// 알림 예약: 시각 · 종 · 이름 · 언제. 커서를 올리면 열기·지우기
    private func laterRows(_ out: inout [Block]) {
        guard !data.later.isEmpty else { return }
        out.append(section("알림 예약 \(data.later.count)개", ""))
        let cal = Calendar.current, f = DateFormatter(); f.dateFormat = "H:mm"
        for i in data.later {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: data.now), to: cal.startOfDay(for: i.at)).day ?? 0
            let note = i.shown ? "확인 안 함" : days == 1 ? "내일" : ""
            out.append((34, { [weak self] r in
                guard let self else { return }
                let over = self.hovering(r) && self.dragging == nil, mid = r.midY
                if over { self.fill(r, 9, Style.hover) }
                self.line(Self.text(f.string(from: i.at), 12, Style.ink2), x: r.minX + 8, mid: mid, max: 42)
                if let img = NSImage(systemSymbolName: "bell", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [Style.ink2]))) {
                    img.draw(in: CGRect(x: r.minX + 67.5 - img.size.width / 2, y: mid - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                var right = r.maxX - 8
                if over {
                    let b = self.button("지우기", x: right, mid: mid, right: true, .onGroup, small: true, label: "\(i.title) 예약 지우기") { LaterStore.shared.remove(i.id) }
                    right = self.button(i.kind == .text ? "복사" : "열기", x: b.minX - 4, mid: mid, right: true, .onGroup, small: true, label: "\(i.title) \(i.kind == .text ? "복사" : "열기")") { if !LaterCard.open(i) { LaterCard.lost(i) } }.minX - 9
                } else { right -= self.line(Self.text(note, 12, i.shown ? Style.accentText : Style.ink2, i.shown ? .semibold : .regular), x: right, mid: mid, right: true) + 9 }
                self.line(Self.text(i.title, 13, Style.ink), x: r.minX + 85, mid: mid, max: right - r.minX - 85)
            }))
        }
    }

    private func head(_ r: CGRect) {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 EEEE"
        let mid = r.minY + 4 + 11.5
        let x = r.minX + line(Self.text(f.string(from: data.now), 17, Style.ink, .bold), x: r.minX, mid: mid)
        if data.access == .ok, data.done > 0 { line(Self.text("오늘 \(data.done)개 끝냄", 13, Style.ink2), x: x + 10, mid: mid + 1) }
        if !data.newItems.isEmpty { button("새 할 일 \(data.newItems.count)개", x: r.maxX, mid: mid, right: true, .go, small: true) { [weak self] in self?.showNew.toggle(); self?.refresh() } }
    }
    private func refresh() { rebuild(); onResize() }

    private func section(_ l: String, _ s: String, first: Bool = false) -> Block {
        (first ? 20 : 34, { [weak self] r in
            guard let self else { return }
            let mid = r.maxY - 12
            self.line(Self.text(l, 12, Style.ink2, .semibold), x: r.minX + 8, mid: mid)
            self.line(Self.text(s, 12, Style.ink2), x: r.maxX - 8, mid: mid, right: true)
        })
    }

    /// 맨 위 할 일: 주황 바탕에 크게
    private func big(_ i: TaskItem, _ key: String, _ w: CGFloat) -> Block {
        let cal = Calendar.current, n = TodayList.note(i, now: data.now)
        let f = DateFormatter(); f.dateFormat = "H:mm"
        let timed = i.hasTime && i.date.map { cal.isDate($0, inSameDayAs: data.now) } == true
        let sub = (timed ? ["\(f.string(from: i.date!)) \(n.text)", data.cat(i)?.name ?? ""] : [i.priority.title, data.cat(i)?.name ?? "", n.text]).filter { !$0.isEmpty }.joined(separator: " · ")
        let t = Self.text(i.title, 18, Style.onAccent, .bold, wrap: true), h = Self.height(t, w - 28 - 34 - 44)
        return (12 + 16 + h + 12 + 6, { [weak self] full in
            guard let self else { return }
            let r = CGRect(x: full.minX, y: full.minY, width: full.width, height: full.height - 6)
            self.fade(i) {
                self.fill(r, 13, Style.accent)
                self.hit(r, "\(i.title), 고치기") { [weak self] in self?.edit(i, r) }
                self.rows.append((r, i))
                if !timed { self.grabs.append((r, i)) }
                self.check(i, CGRect(x: r.minX + 14, y: r.midY - 11, width: 22, height: 22), big: true)
                self.line(Self.text(sub, 12, Style.onAccent), x: r.minX + 48, mid: r.minY + 20, max: r.width - 110)
                t.draw(with: CGRect(x: r.minX + 48, y: r.minY + 28, width: w - 28 - 34 - 44, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
                if self.hovering(r), self.dragging == nil { self.actions(i, r.maxX - 14, r.midY, .onAccent) }
                else { self.line(Self.text(key, 12, Style.onAccent), x: r.maxX - 14, mid: r.midY, right: true) }
            }
        })
    }
    /// 커서를 올리면 나오는 단추: 오늘에서 빼기 · 지우기
    private func actions(_ i: TaskItem, _ right: CGFloat, _ mid: CGFloat, _ kind: Kind) {
        let b = button("지우기", x: right, mid: mid, right: true, kind, small: true, label: "\(i.title) 지우기") { TaskStore.shared.deleteLater(i) }
        if canClear(i) { button("오늘에서 빼기", x: b.minX - 4, mid: mid, right: true, kind, small: true, label: "\(i.title) 오늘에서 빼기") { TaskStore.shared.clearToday(i) } }
    }
    private func fade(_ i: TaskItem, _ body: () -> Void) {
        let g = NSGraphicsContext.current?.cgContext
        g?.saveGState(); if dragging?.id == i.id { g?.setAlpha(0.4) }
        body(); g?.restoreGState()
    }

    private func row(_ i: TaskItem, gut: String, _ key: String, drag: Bool) -> Block {
        (34, { [weak self] r in
            guard let self else { return }
            self.fade(i) {
                let over = self.hovering(r) && self.dragging == nil, mid = r.midY
                if over { self.fill(r, 9, Style.hover) }
                self.hit(r, "\(gut) \(i.title), 고치기") { [weak self] in self?.edit(i, r) }
                self.rows.append((r, i))
                if drag { self.grabs.append((r, i)) }
                self.line(Self.text(gut, 12, Style.ink2), x: r.minX + 8, mid: mid, max: 42)
                if i.isEvent { Style.event.setFill(); NSBezierPath(ovalIn: CGRect(x: r.minX + 62, y: mid - 5.5, width: 11, height: 11)).fill() }
                else { self.check(i, CGRect(x: r.minX + 59, y: mid - 8.5, width: 17, height: 17)) }
                var right = r.maxX - 8
                if over, i.ref?.calendar.allowsContentModifications ?? true {
                    self.actions(i, right, mid, .onGroup)
                    right -= Self.buttonWidth("지우기", small: true) + (self.canClear(i) ? Self.buttonWidth("오늘에서 빼기", small: true) + 4 : 0) + 9
                } else {
                    self.line(Self.text(key, 12, Style.ink2), x: right, mid: mid, right: true)
                    let n = TodayList.note(i, now: self.data.now)
                    right -= 24 + 9
                    let nw = self.line(Self.text(n.text, 12, n.late ? Style.now : n.soon ? Style.accentText : Style.ink2, n.late || n.soon ? .semibold : .regular), x: right, mid: mid, right: true)
                    right -= nw + (nw > 0 ? 9 : 0)
                }
                let c = over ? nil : self.data.cat(i), x = r.minX + 85
                let room = right - x - (c.map { Self.catWidth($0) + 9 } ?? 0)
                let w = self.line(Self.text(i.title, 13, self.isChecked(i) ? Style.ink2 : Style.ink, strike: self.isChecked(i)), x: x, mid: mid, max: room)
                if let c { self.category(c, x: x + w + 9, mid: mid) }
            }
        })
    }

    private func newRow(_ i: TaskItem, _ r: CGRect) {
        if hovering(r) { fill(r, 9, Style.hover) }
        var right = r.maxX - 8
        let more = CGRect(x: right - Self.buttonWidth("다른 곳 ▾", small: true), y: r.midY - 11, width: 0, height: 22)
        button("다른 곳 ▾", x: right, mid: r.midY, right: true, small: true) { [weak self] in
            guard let self else { return }
            let m = NSMenu()
            for c in self.data.cats { m.addItem(ClosureMenuItem(c.name) { [weak self] in self?.put(i, c) }) }
            m.popUp(positioning: nil, at: CGPoint(x: more.minX, y: more.maxY), in: self)
        }
        right = more.minX - 4
        if let c = data.stackHome { right = button(c.name, x: right, mid: r.midY, right: true, .go, small: true) { [weak self] in self?.put(i, c) }.minX - 9 }
        line(Self.text(i.title, 13, Style.ink), x: r.minX + 8, mid: r.midY, max: right - r.minX - 8)
    }
    private func put(_ i: TaskItem, _ c: BoardCategory) {
        guard let list = TaskStore.shared.categories.first(where: { $0.calendarIdentifier == c.id }) else { return }
        TaskStore.shared.edit(i, say: "\(TaskDrop.ro(c.name)) 옮겼어요") { $0.calendar = list }
    }

    private func yay(_ r: CGRect) {
        NSGraphicsContext.current?.imageInterpolation = .none
        (mascot ?? Resources.bundle?.image(forResource: "bear-happy"))?.draw(in: CGRect(x: r.midX - 48, y: r.minY + 14, width: 96, height: 96), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
        let t = Self.text("오늘 할 일을 다 끝냈어요", 16, Style.ink, .bold)
        line(t, x: r.midX - t.size().width / 2, mid: r.maxY - 21)
    }
    private func fold(_ r: CGRect, _ n: Int) {
        if hovering(r) { fill(r, 9, Style.hover) }
        let c = CGPoint(x: r.minX + 67, y: r.midY), p = NSBezierPath()
        if showOld { p.move(to: CGPoint(x: c.x - 4, y: c.y - 2)); p.line(to: CGPoint(x: c.x, y: c.y + 2)); p.line(to: CGPoint(x: c.x + 4, y: c.y - 2)) }
        else { p.move(to: CGPoint(x: c.x - 2, y: c.y - 4)); p.line(to: CGPoint(x: c.x + 2, y: c.y)); p.line(to: CGPoint(x: c.x - 2, y: c.y + 4)) }
        p.lineWidth = 1.7; p.lineCapStyle = .round; p.lineJoinStyle = .round; Style.ink2.setStroke(); p.stroke()
        line(Self.text("오래된 할 일 \(n)개", 13, Style.ink2), x: r.minX + 85, mid: r.midY)
        hit(r, "오래된 할 일 \(n)개 \(showOld ? "접기" : "보기")") { [weak self] in
            guard let self else { return }
            self.showOld.toggle(); self.refresh()
            if self.showOld { self.scroll(CGPoint(x: 0, y: self.bounds.height)) }   // 펼친 줄이 보이게
        }
    }
}

// MARK: - 입력칸

/// 할 일 적기(여러 줄): 줄마다 하나. 오른쪽에 분류 칩(Tab = 지금 줄의 종류 바꾸기), ⌘↩ 저장
final class EntryBox: NSView, NSTextViewDelegate {
    let textView = EntryTextView()
    var onChange: (_ wasEmpty: Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    /// 쌓아 둘 때 들어가는 카테고리 이름
    var stackName: String?
    /// 저장하지 못한 이유
    var problem: String? { didSet { needsDisplay = true } }
    /// Tab으로 바꾼 줄(줄 글 → 종류)
    private var overrides: [String: EntryKind] = [:]
    private var chips: [(text: String, mid: CGFloat)] = []
    private var chipWidth: CGFloat = 0
    private var lastEmpty = true
    var placeholder = "" { didSet { needsDisplay = true; textView.setAccessibilityPlaceholderValue(placeholder) } }
    var isEnabled = true { didSet { textView.isEditable = isEnabled; textView.isSelectable = isEnabled; needsDisplay = true } }
    override var isFlipped: Bool { true }

    var text: String {
        get { textView.string }
        set { textView.string = newValue; overrides = overrides.filter { newValue.contains($0.key) }; measure() }
    }
    var isEmpty: Bool { textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var lines: [String] { textView.string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    func parsed(_ line: String) -> (QuickParse.Result, EntryKind) {
        let (r, k) = TaskQueue.classify(line)
        return (r, overrides[line] ?? k)
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 62))
        textView.drawsBackground = false
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = false
        textView.delegate = self
        textView.owner = self
        textView.setAccessibilityLabel("할 일 적기")
        let p = NSMutableParagraphStyle(); p.minimumLineHeight = 19; p.maximumLineHeight = 19
        textView.defaultParagraphStyle = p
        textView.typingAttributes = [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: p, .foregroundColor: Style.ink]
        addSubview(textView)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var box: CGRect { CGRect(x: 16, y: 10, width: bounds.width - 32, height: textView.frame.height + 19) }
    /// 폭에 맞춰 높이를 다시 잰다(위 여백 10, 아래 14 포함)
    func fit(width: CGFloat) { setFrameSize(CGSize(width: width, height: frame.height)); measure() }

    private func measure() {
        lastEmpty = isEmpty
        let shown = lines.map { l -> String in let (r, k) = parsed(l); return TodayList.chip(r, k, stack: stackName) }
        chipWidth = shown.map { ceil(Canvas.text($0, 12, .black, .semibold).size().width) }.max() ?? 0
        let w = bounds.width - 32 - 23 - (chipWidth > 0 ? chipWidth + 8 : 0)
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        tc.widthTracksTextView = false
        tc.size = CGSize(width: w, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = max(19, ceil(lm.usedRect(for: tc).height))
        textView.frame = CGRect(x: 16 + 11.5, y: 10 + 9.5, width: w, height: h)
        chips = []
        let ns = textView.string as NSString
        var at = 0, k = 0
        while at < ns.length {
            let lr = ns.lineRange(for: NSRange(location: at, length: 0))
            if !ns.substring(with: lr).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, k < shown.count {
                let g = lm.glyphIndexForCharacter(at: lr.location)
                chips.append((shown[k], lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).midY)); k += 1
            }
            at = NSMaxRange(lr)
        }
        let foot: CGFloat = (isEmpty ? 0 : 23) + (problem == nil ? 0 : 20)
        setFrameSize(CGSize(width: bounds.width, height: 10 + h + 19 + foot + 14))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = box, focused = window?.firstResponder === textView && window?.isKeyWindow == true
        let p = NSBezierPath(roundedRect: b.insetBy(dx: 0.75, dy: 0.75), xRadius: 11, yRadius: 11)
        Style.group.setFill(); p.fill()
        (focused ? Style.ring : Style.ctl).setStroke(); p.lineWidth = 1.5; p.stroke()
        textView.textColor = Style.ink; textView.insertionPointColor = Style.ink
        if textView.string.isEmpty, !textView.hasMarkedText() {
            Canvas.text(placeholder, 13, Style.ink2).draw(with: CGRect(x: textView.frame.minX, y: textView.frame.minY + 1, width: b.maxX - 12 - textView.frame.minX, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        for c in chips {
            let t = Canvas.text(c.text, 12, Style.accentText, .semibold), z = t.size()
            t.draw(at: CGPoint(x: b.maxX - 11.5 - z.width, y: textView.frame.minY + c.mid - z.height / 2))
        }
        var y = b.maxY + 7
        if !isEmpty {
            Canvas.text("Tab: 할 일·일정 바꾸기", 12, Style.ink2).draw(at: CGPoint(x: 20, y: y))
            let r = Canvas.text("⌘↩ 저장 · Esc 비우기", 12, Style.ink2)
            r.draw(at: CGPoint(x: bounds.width - 20 - r.size().width, y: y)); y += 20
        }
        if let problem { Canvas.text(problem, 12, Style.now).draw(with: CGRect(x: 20, y: y, width: bounds.width - 40, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
    }
    override func mouseDown(with event: NSEvent) { if isEnabled { window?.makeFirstResponder(textView) } }

    func textDidChange(_ notification: Notification) {
        let was = lastEmpty
        problem = nil
        measure()
        onChange(was)
    }
    /// Tab = 지금 줄 오늘 ↔ 쌓아 두기, 할 일 ↔ 일정
    private func toggleCurrentLine() {
        let ns = textView.string as NSString
        let lr = ns.lineRange(for: NSRange(location: min(textView.selectedRange().location, ns.length), length: 0))
        let line = ns.substring(with: lr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let (r, k) = parsed(line)
        overrides[line] = k.toggled(dated: r.date != nil)
        measure(); onChange(false)
    }
    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertTab(_:)) { toggleCurrentLine(); return true }
        return false
    }
}

final class EntryTextView: NSTextView {
    weak var owner: EntryBox?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command), !hasMarkedText() { owner?.onSubmit(); return }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool { defer { owner?.needsDisplay = true }; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { defer { owner?.needsDisplay = true }; return super.resignFirstResponder() }
}
