import AppKit
import EventKit

// 할 일 데이터: 카테고리·우선순위·순서·오늘 할 일·쌓아 둔 일·입력 분류. 여기서는 읽기·쓰기와 순수 계산만.

/// 미리 알림 우선순위 3칸. EKReminder.priority 1~4 높음, 5(와 0 = 없음) 보통, 6~9 낮음
enum TaskPriority: Int, CaseIterable {
    case high, normal, low
    init(ek: Int) { self = (1...4).contains(ek) ? .high : (6...9).contains(ek) ? .low : .normal }
    /// 저장할 값(미리 알림 앱의 높음·보통·낮음과 같은 값)
    var ek: Int { [1, 5, 9][rawValue] }
    var title: String { ["높음", "보통", "낮음"][rawValue] }
}

/// 입력 한 줄의 종류(plan 3장): "~까지/마감" + 날짜 → 마감 할 일 / 날짜·시각만 → 일정 / 날짜 없음·시각 없는 오늘 → 오늘 할 일
/// (투데이뷰에 적은 것은 투데이뷰에 보이게, 사용자 결정 2026-12-21). 큐(작업 보드)는 Tab으로 고른다
enum EntryKind: Equatable {
    case deadline, event, today, queue
    /// 칩 Tab: 날짜 없음 = 오늘 ↔ 보드, 시각 없는 오늘 = 오늘 할 일 ↔ 종일 일정, 그 밖 = 할 일 ↔ 일정
    func toggled(dated: Bool) -> EntryKind {
        switch self {
        case .today: return dated ? .event : .queue
        case .queue: return .today
        case .deadline: return .event
        case .event: return .deadline
        }
    }
}

enum TaskQueue {
    /// 2.1.0까지 쓰던 메모 첫 줄 표시. 이제 쓰지 않고, 보이면 오늘 할 일로 옮긴다(ADR 0002)
    static let workingMark = "⚑ 작업 중"
    static let defaultCategories = ["일", "개발/프로젝트", "공부", "생활", "아이디어"]

    // MARK: 작업 중 표시 — 메모 첫 줄만 다룬다

    static func isWorking(_ notes: String?) -> Bool {
        notes.map { firstLine($0).trimmingCharacters(in: .whitespaces) == workingMark } ?? false
    }

    /// 표시를 뺀 메모. 다른 줄은 그대로 두고, 표시만 있던 메모면 nil(빈 메모)
    static func clearMark(_ notes: String?) -> String? {
        guard let notes, isWorking(notes) else { return notes }
        guard let nl = notes.firstIndex(of: "\n") else { return nil }
        let rest = String(notes[notes.index(after: nl)...])
        return rest.isEmpty ? nil : rest
    }

    private static func firstLine(_ s: String) -> Substring { s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }

    // MARK: 입력 분류

    /// QuickParse 결과에 종류를 붙인다. 마감이면 제목에서 "까지"·"마감" 말을 뺀다(\"마감\"만 쓴 제목은 남김)
    static func classify(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> (QuickParse.Result, EntryKind) {
        var r = QuickParse.parse(text, now: now, calendar: calendar)
        guard let date = r.date else { return (r, .today) }
        let words = r.title.split(separator: " ").map(String.init)
        let deadline = words.contains { $0 == "마감" || $0 == "까지" || $0.hasPrefix("까지") } || text.contains("까지")
        guard deadline else { return (r, !r.hasTime && calendar.isDate(date, inSameDayAs: now) ? .today : .event) }
        let kept = words.filter { $0 != "까지" && $0 != "마감" && !$0.hasPrefix("까지") }
        if !kept.isEmpty { r.title = kept.joined(separator: " ") }
        return (r, .deadline)
    }

    // MARK: 묶기

    /// 큐: 날짜 없는 미완료 할 일. 새 할 일: 그중 카테고리 목록이 아닌 곳(아이폰·Siri 기본 목록)에 있는 것
    static func split(_ items: [TaskItem], categories: [String]) -> (queue: [String: [TaskItem]], new: [TaskItem]) {
        var queue: [String: [TaskItem]] = [:], new: [TaskItem] = []
        for i in items where !i.isEvent && !i.done && i.date == nil {
            if let c = i.listID, categories.contains(c) { queue[c, default: []].append(i) } else { new.append(i) }
        }
        return (queue, new)
    }

    /// 한 카테고리 열: 우선순위 칸(높음 → 낮음), 칸 안은 저장한 순서(없는 것은 기본 순서대로 끼움, 못 찾는 ID는 버림)
    static func column(_ items: [TaskItem], order saved: [String]) -> [TaskItem] {
        let ids = RingOrder.apply(saved: saved, ids: items.map(\.id))
        let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return items.sorted { a, b in
            a.priority != b.priority ? a.priority.rawValue < b.priority.rawValue : rank[a.id, default: 0] < rank[b.id, default: 0]
        }
    }

    /// 작업 보드 끌어 놓기: 놓은 자리(움직인 항목을 뺀 열에서 i번째 앞)의 우선순위 = 바로 위 항목, 맨 위면 바로 아래, 빈 열이면 그대로
    static func dropPriority(_ list: [TaskItem], at i: Int, keep: TaskPriority) -> TaskPriority {
        if i > 0, i - 1 < list.count { return list[i - 1].priority }
        return list.first?.priority ?? keep
    }

    /// 끌어 놓은 뒤 열 안 순서(ID): 움직인 항목을 빼고 i번째에 끼운다
    static func dropOrder(_ ids: [String], moving id: String, at i: Int) -> [String] {
        var out = ids.filter { $0 != id }
        out.insert(id, at: min(max(i, 0), out.count))
        return out
    }

    /// 목록 이름 → 카테고리 연결 기본값: 기본 5개 이름과 같은 목록(\"개발\"·\"프로젝트\"도 개발/프로젝트로)
    static func defaultMatch(_ lists: [(id: String, title: String)]) -> [String] {
        defaultCategories.compactMap { name in
            let names = name == "개발/프로젝트" ? [name, "개발", "프로젝트"] : [name]
            return lists.first { l in names.contains { $0 == l.title.trimmingCharacters(in: .whitespaces) } }?.id
        }
    }
}

/// 오늘 할 일의 순서와 개수. 투데이뷰·모든 할 일·알약·메뉴 막대·⌘1~8·'남은 할 일' 알림이 모두 이 결과를 읽는다(순수 계산)
struct TodayTasks {
    /// 시간 없는 오늘 할 일(지난 날짜의 것 포함): 우선순위 → 끌어 정한 순서 → 카테고리 순서
    var list: [TaskItem] = []
    /// 시간이 정해진 일: 오늘 일정과 오늘 마감, 시각순
    var timed: [TaskItem] = []
    /// 7일 넘게 지난 할 일. 개수와 ⌘ 숫자에 넣지 않는다
    var old: [TaskItem] = []
    /// 오늘 할 일이 없을 때 권할 하나: 날짜 없는 일 가운데 우선순위가 가장 높은 것, 같으면 앞 카테고리 것
    var suggestion: TaskItem?

    /// 다음 일정(오늘 남은 것, 시작하고 2분까지)
    func next(now: Date) -> TaskItem? { timed.first { $0.isEvent && $0.hasTime && $0.date! >= now.addingTimeInterval(-120) } }
    /// 끝낼 수 있는 오늘 할 일 전부, 위에서부터. 시간 없는 일이 없으면 가장 이른 마감이 맨 위가 된다
    var todos: [TaskItem] { list + timed.filter { !$0.isEvent } }
    var top: TaskItem? { todos.first }
    var count: Int { todos.count }

    static let orderKey = "todayOrder"
    static let oldDays = 7

    /// `queueOrder`: 카테고리마다 끌어 정한 순서(taskOrder.*), 추천에만 쓴다
    static func make(items: [TaskItem], order: [String], categories: [String], queueOrder: [String: [String]] = [:], now: Date, calendar: Calendar = .current) -> TodayTasks {
        let start = calendar.startOfDay(for: now), end = calendar.date(byAdding: .day, value: 1, to: start)!
        let oldest = calendar.date(byAdding: .day, value: -oldDays, to: start)!
        func rank(_ i: TaskItem) -> Int { i.listID.flatMap(categories.firstIndex) ?? categories.count }
        func sorted(_ a: [TaskItem], by saved: (TaskItem) -> Int) -> [TaskItem] {
            a.enumerated().map { (k: [$1.priority.rawValue, saved($1), rank($1), $0], i: $1) }
                .sorted { $0.k.lexicographicallyPrecedes($1.k) }.map(\.i)
        }
        var t = TodayTasks(), list: [TaskItem] = [], undated: [TaskItem] = []
        for i in items where !i.done {
            guard let d = i.date else { if !i.isEvent { undated.append(i) }; continue }
            if d >= end { continue }
            if i.isEvent || (i.hasTime && d >= start) { t.timed.append(i) } else if d < oldest { t.old.append(i) } else { list.append(i) }
        }
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        t.list = sorted(list) { place[$0.id] ?? order.count }
        t.timed.sort { $0.date! != $1.date! ? $0.date! < $1.date! : !$0.hasTime && $1.hasTime }
        t.old.sort { $0.date! < $1.date! }
        t.suggestion = sorted(undated) { rank($0) }.first.map { best in
            let same = undated.filter { $0.priority == best.priority && rank($0) == rank(best) }
            return TaskQueue.column(same, order: best.listID.flatMap { queueOrder[$0] } ?? []).first ?? best
        }
        return t
    }

    /// 지난 날짜의 꼬리말: '어제부터', 이틀 넘으면 '12/18부터'
    static func sinceText(_ item: TaskItem, now: Date, calendar: Calendar = .current) -> String? {
        guard !item.isEvent, let d = item.date, d < calendar.startOfDay(for: now) else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        let c = calendar.dateComponents([.month, .day], from: d)
        return days == 1 ? "어제부터" : "\(c.month!)/\(c.day!)부터"
    }

    /// '오늘에서 빼기'를 할 수 없는 까닭(할 수 있으면 nil)
    static func clearBlock(hasTime: Bool, repeats: Bool) -> String? {
        hasTime ? "마감 시각이 있는 일이에요. 줄을 눌러 날짜를 바꿔 주세요" : repeats ? "되풀이하는 일이라 날짜를 뺄 수 없어요" : nil
    }
}

/// 끌어 놓은 결과(순수 계산). 오늘 할 일의 순서·우선순위, 오늘에 넣고 빼기, 카테고리 옮기기
enum TaskDrop {
    enum Target: Equatable { case today, stack(String) }
    struct Plan: Equatable {
        /// 참 = 오늘 날짜 넣기, 거짓 = 날짜 빼기, nil = 그대로
        var today: Bool?
        var list: String?
        var priority: TaskPriority?
        /// 놓은 뒤 그 칸의 순서(ID)
        var order: [String]
        var text: String?
    }
    enum Result: Equatable { case refuse(String), apply(Plan) }

    /// `rest`: 놓은 칸의 줄(움직인 것은 뺀 것), `at`: 그 안의 자리. `filter`: 우선순위 하나만 보고 있으면 그 값
    static func plan(_ item: TaskItem, to target: Target, at: Int, in rest: [TaskItem], repeats: Bool = false, name: (String) -> String,
                     filter: TaskPriority? = nil, now: Date, calendar: Calendar = .current) -> Result {
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let isToday = item.date.map { $0 < end } ?? false
        var p = Plan(order: TaskQueue.dropOrder(rest.map(\.id), moving: item.id, at: at))
        let pri = filter ?? TaskQueue.dropPriority(rest, at: at, keep: item.priority)
        if pri != item.priority { p.priority = pri; p.text = "우선순위를 \(ro(pri.title)) 바꿨어요" }
        switch target {
        case .today:
            if isToday { break }
            if item.date != nil { return .refuse("날짜가 정해진 일이에요. 줄을 눌러 날짜를 바꿔 주세요") }
            p.today = true; p.text = "오늘 할 일에 넣었어요"
        case .stack(let c):
            if c != item.listID { p.list = c; p.text = "\(ro(name(c))) 옮겼어요" }
            guard isToday else { break }
            if let why = TodayTasks.clearBlock(hasTime: item.hasTime, repeats: repeats) { return .refuse(why) }
            p.today = false; p.text = p.list == nil ? "오늘에서 뺐어요" : "오늘에서 빼고 \(ro(name(c))) 옮겼어요"
        }
        return .apply(p)
    }

    /// '일로', '높음으로'
    static func ro(_ s: String) -> String {
        guard let v = s.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(v) else { return s + "로" }
        let tail = (v - 0xAC00) % 28
        return s + (tail == 0 || tail == 8 ? "로" : "으로")
    }
}

extension TaskQueue {
    /// '쌓아 둔 일' 한 칸: 날짜 없는 일과 앞날 날짜가 있는 일
    static func stack(_ items: [TaskItem], category: String, order: [String], now: Date, calendar: Calendar = .current) -> [TaskItem] {
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return column(items.filter { !$0.isEvent && !$0.done && $0.listID == category && ($0.date ?? end) >= end }, order: order)
    }
}

// MARK: - 저장소 쪽

extension TaskStore {
    /// 미리 알림 권한 상태(오늘 카드·작업 보드 '권한 없음' 화면용)
    enum Access { case off, notAsked, denied, ok }
    var reminderAccess: Access {
        guard Self.remindersOn else { return .off }
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .ok
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    /// 카테고리 = 미리 알림 목록 ID 순서(카테고리 순서 포함, 맥에만). 저장한 것이 없으면 기본 이름과 같은 목록
    static let categoryKey = "taskCategories"
    var categoryIDs: [String] {
        get {
            let lists = store.calendars(for: .reminder)
            if let saved = UserDefaults.standard.stringArray(forKey: Self.categoryKey) {
                return saved.filter { id in lists.contains { $0.calendarIdentifier == id } }
            }
            return TaskQueue.defaultMatch(lists.map { ($0.calendarIdentifier, $0.title) })
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.categoryKey); reloadSoon() }
    }
    var categories: [EKCalendar] { categoryIDs.compactMap { store.calendar(withIdentifier: $0) } }

    /// 기본 5개 중 없는 목록 이름(작업 보드를 처음 열 때 사용자에게 물을 것)
    var missingDefaultCategories: [String] {
        let have = Set(categories.map(\.title))
        return TaskQueue.defaultCategories.filter { name in
            !have.contains(name) && !(name == "개발/프로젝트" && (have.contains("개발") || have.contains("프로젝트")))
        }
    }

    /// 없는 기본 목록을 기본 계정(새 미리 알림이 가는 곳)에 만들고 카테고리로 잇는다. **사용자 확인 뒤에만 부른다**(아이폰에도 생김)
    func createDefaultCategories() -> String? { addCategories(missingDefaultCategories) }

    /// 이름마다 목록을 카테고리로 잇는다. 같은 이름 목록이 있으면 그것을, 없으면 새로 만든다. **사용자가 고르거나 적었을 때만 부른다**
    func addCategories(_ names: [String]) -> String? {
        guard canAddReminder, let source = store.defaultCalendarForNewReminders()?.source else { return "미리 알림 권한이 필요해요." }
        var ids = categoryIDs
        defer { categoryIDs = ids }   // 중간에 실패해도 만든 목록은 잇는다
        for name in names {
            if let have = store.calendars(for: .reminder).first(where: { $0.title == name && $0.allowsContentModifications }) {
                if !ids.contains(have.calendarIdentifier) { ids.append(have.calendarIdentifier) }
                continue
            }
            let c = EKCalendar(for: .reminder, eventStore: store)
            c.title = name; c.source = source
            do { try store.saveCalendar(c, commit: true); ids.append(c.calendarIdentifier) }
            catch { NSLog("Tasky 목록 만들기 실패: \(error)"); return "목록을 만들지 못했어요: \(error.localizedDescription)" }
        }
        return nil
    }

    // MARK: '작업 중'이던 할 일 옮기기

    /// 옮긴 할 일의 ID. 안내에서 [확인]을 누르면 비운다
    static let movedKey = "movedTasks"
    /// 옮기고 안내를 아직 확인하지 않은 수(저장하지 못해 표시가 남은 것은 세지 않는다)
    var movedCount: Int {
        let left = Set(items.filter(\.working).map(\.id))
        return (UserDefaults.standard.stringArray(forKey: Self.movedKey) ?? []).filter { !left.contains($0) }.count
    }
    func clearMoved() { UserDefaults.standard.removeObject(forKey: Self.movedKey); reload() }

    /// 미리 알림을 읽을 때마다: 표시가 있는 할 일을 오늘 할 일로 옮긴다. 옮긴 수를 돌려준다
    func moveWorking(_ list: [EKReminder]) -> Int {
        let r = Self.moveMarked(list, today: Self.todayComponents, canEdit: { $0.calendar?.allowsContentModifications == true },
                                note: { ids in
            var saved = UserDefaults.standard.stringArray(forKey: Self.movedKey) ?? []
            saved += ids.filter { !saved.contains($0) }
            UserDefaults.standard.set(saved, forKey: Self.movedKey)
        }, save: { try store.save($0, commit: true) })
        // 고칠 수 있는 표시가 하나도 남지 않았을 때만 옛 값을 지운다
        if !list.contains(where: { !$0.isCompleted && TaskQueue.isWorking($0.notes) && $0.calendar?.allowsContentModifications == true }) { UserDefaults.standard.removeObject(forKey: "workingSince") }
        return r.moved
    }
    /// 먼저 ID를 적고(중간에 앱이 꺼져도 수가 맞게), 날짜와 메모를 한 번에 저장한다. 실패하면 되돌려 두고 다음에 읽을 때 다시 한다
    static func moveMarked(_ list: [EKReminder], today: DateComponents, canEdit: (EKReminder) -> Bool, note: ([String]) -> Void, save: (EKReminder) throws -> Void) -> (moved: Int, left: Int) {
        let marked = list.filter { !$0.isCompleted && TaskQueue.isWorking($0.notes) && canEdit($0) }
        guard !marked.isEmpty else { return (0, 0) }
        note(marked.map(\.calendarItemIdentifier))
        var moved = 0
        for r in marked {
            let old = (r.dueDateComponents, r.notes)
            if r.dueDateComponents == nil { r.dueDateComponents = today }
            r.notes = TaskQueue.clearMark(r.notes)
            do { try save(r); moved += 1 } catch {
                NSLog("Tasky 옮기기 실패: \(error)")
                r.dueDateComponents = old.0; r.notes = old.1
            }
        }
        return (moved, marked.count - moved)
    }

    /// 오늘 할 일(모든 화면이 이것을 읽는다)
    var today: TodayTasks {
        let ids = categoryIDs
        return .make(items: items, order: UserDefaults.standard.stringArray(forKey: TodayTasks.orderKey) ?? [], categories: ids,
                     queueOrder: Dictionary(uniqueKeysWithValues: ids.map { ($0, order(of: $0)) }), now: Date())
    }

    /// 여러 값을 한 번에 저장한다. 되돌리는 함수도 함께 준다
    func edit(_ item: TaskItem, _ change: (EKReminder) -> Void) -> (error: String?, undo: () -> Void) {
        guard let r = item.ref as? EKReminder, r.calendar.allowsContentModifications else { return ("이 할 일은 고칠 수 없어요.", {}) }
        let old = (r.title, r.dueDateComponents, r.priority, r.calendar, r.alarms)
        change(r)
        if let e = save(r) { return (e, {}) }
        return (nil, { [weak self] in
            r.title = old.0; r.dueDateComponents = old.1; r.priority = old.2; r.calendar = old.3; r.alarms = old.4
            if let e = self?.save(r) { DoneToast.show(text: e) }
        })
    }

    /// 바꾸고 "‘이름’ …" 안내와 되돌리기를 띄운다. 실패하면 이유를 띄운다
    @discardableResult
    func edit(_ item: TaskItem, say text: String?, _ change: (EKReminder) -> Void) -> Bool {
        let (error, undo) = edit(item, change)
        if let error { NSSound.beep(); DoneToast.show(text: error); return false }
        if let text { DoneToast.show(text: "‘\(item.title)’ \(text)", undo: undo) }
        return true
    }

    /// 오늘 날짜(시각 없음) 붙이기. 날짜만 고치고 알람은 둔다
    func setToday(_ item: TaskItem) {
        edit(item, say: "오늘 할 일에 넣었어요") { $0.dueDateComponents = Self.todayComponents }
    }
    private static var todayComponents: DateComponents { Calendar.current.dateComponents([.year, .month, .day], from: Date()) }
    func repeats(_ item: TaskItem) -> Bool { (item.ref as? EKReminder)?.hasRecurrenceRules ?? false }

    /// 끌어 놓은 대로 저장한다. 되돌리면 순서까지 돌아온다
    func apply(_ p: TaskDrop.Plan, to item: TaskItem, target: TaskDrop.Target) {
        let key: String = switch target { case .today: TodayTasks.orderKey; case .stack(let c): Self.orderKey(c) }
        let before = UserDefaults.standard.stringArray(forKey: key)
        let list = p.list.flatMap { id in categories.first { $0.calendarIdentifier == id } }
        if p.list != nil, list?.allowsContentModifications != true { NSSound.beep(); DoneToast.show(text: "이 목록으로는 옮길 수 없어요."); return }
        UserDefaults.standard.set(p.order, forKey: key)
        guard p.today != nil || p.priority != nil || list != nil else { reload(); return }
        let (error, undo) = edit(item) { r in
            if let on = p.today { r.dueDateComponents = on ? Self.todayComponents : nil }
            if let v = p.priority { r.priority = v.ek }
            if let list { r.calendar = list }
        }
        if let error { UserDefaults.standard.set(before, forKey: key); reload(); NSSound.beep(); DoneToast.show(text: error); return }
        DoneToast.show(text: "‘\(item.title)’ \(p.text ?? "옮겼어요")") { UserDefaults.standard.set(before, forKey: key); undo() }
    }

    /// 새로 쌓아 둘 일이 들어갈 목록: '아이디어', 없으면 첫 카테고리
    var stackHome: EKCalendar? { let c = categories; return c.first { $0.title == "아이디어" } ?? c.first }

    /// 오늘에서 빼기: 날짜만 지운다. 시각이 있거나 되풀이하는 일은 거절한다
    func clearToday(_ item: TaskItem) {
        if let why = TodayTasks.clearBlock(hasTime: item.hasTime, repeats: repeats(item)) { DoneToast.show(text: why); return }
        edit(item, say: "오늘에서 뺐어요") { $0.dueDateComponents = nil }
    }

    /// 열 안 순서(맥에만, 목록마다 ID 배열)
    static func orderKey(_ listID: String) -> String { "taskOrder." + listID }
    func order(of listID: String) -> [String] { UserDefaults.standard.stringArray(forKey: Self.orderKey(listID)) ?? [] }

    var newItems: [TaskItem] { TaskQueue.split(items, categories: categoryIDs).new }

    private func save(_ r: EKReminder) -> String? {
        do { try store.save(r, commit: true) } catch {
            NSLog("Tasky 할 일 저장 실패: \(error)"); store.reset(); reload()
            return "저장하지 못했어요: \(error.localizedDescription)"
        }
        reload()
        return nil
    }
    private func reloadSoon() { DispatchQueue.main.async { self.reload() } }
}