import AppKit
import EventKit

// F34 6단계 작업 큐(task-queue) 데이터: 카테고리·우선순위·작업 중·큐·새 할 일·순서, 입력 분류.
// 화면(작업 보드·오늘 카드 v3)은 9·10단계. 여기서는 읽기·쓰기와 순수 계산만.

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
    /// 작업 중 최대 개수(디자인 결정, 바꿀 수 없음)
    static let limit = 8
    /// 메모 첫 줄 표시(ADR 0001)
    static let workingMark = "⚑ 작업 중"
    static let defaultCategories = ["일", "개발/프로젝트", "공부", "생활", "아이디어"]

    // MARK: 작업 중 표시 — 메모 첫 줄만 다룬다

    static func isWorking(_ notes: String?) -> Bool {
        notes.map { firstLine($0).trimmingCharacters(in: .whitespaces) == workingMark } ?? false
    }

    /// 표시를 넣거나 뺀 메모. 다른 줄은 그대로 두고, 표시만 있던 메모를 빼면 nil(빈 메모)
    static func setWorking(_ notes: String?, _ on: Bool) -> String? {
        let had = isWorking(notes)
        if on == had { return notes }
        if on { return (notes ?? "").isEmpty ? workingMark : workingMark + "\n" + notes! }
        guard let notes, let nl = notes.firstIndex(of: "\n") else { return nil }
        let rest = String(notes[notes.index(after: nl)...])
        return rest.isEmpty ? nil : rest
    }

    private static func firstLine(_ s: String) -> Substring { s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }

    /// 지금 작업 중 수. 저장 뒤 다시 읽기는 조금 늦게 오므로 읽어 둔 값이 아니라 메모를 센다(연달아 꺼내면 한도를 넘겼다)
    static func workingCount(_ items: [TaskItem]) -> Int {
        items.filter { i in (i.ref as? EKReminder).map { isWorking($0.notes) } ?? i.working }.count
    }

    /// 작업 중으로 하나 더 꺼낼 수 있는지
    static func canStart(working: Int) -> Bool { working < limit }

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

    /// 추천: 작업 중이 없는(자리가 빈) 카테고리의 맨 위 큐 항목, 카테고리 순서대로. 다 차 있으면 아무 카테고리나 맨 위
    static func recommend(columns: [(category: String, items: [TaskItem])], working: [TaskItem]) -> TaskItem? {
        let busy = Set(working.compactMap(\.listID))
        let waiting = columns.filter { $0.items.contains { !$0.working } }
        let pick = waiting.first { !busy.contains($0.category) } ?? waiting.first
        return pick?.items.first { !$0.working }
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

    var working: [TaskItem] { items.filter(\.working) }

    /// 작업 중 켜기·끄기. 8개가 차면 켜지 않고 이유를 돌려준다
    func setWorking(_ item: TaskItem, _ on: Bool) -> String? {
        guard let r = item.ref as? EKReminder, r.calendar.allowsContentModifications else { return "이 할 일은 고칠 수 없어요." }
        if on, !item.working, !TaskQueue.canStart(working: TaskQueue.workingCount(items)) { return "작업 중은 \(TaskQueue.limit)개까지예요. 하나를 끝내거나 내려놓아 주세요." }
        r.notes = TaskQueue.setWorking(r.notes, on)
        return save(r)
    }

    func setPriority(_ item: TaskItem, _ p: TaskPriority) -> String? {
        guard let r = item.ref as? EKReminder, r.calendar.allowsContentModifications else { return "이 할 일은 고칠 수 없어요." }
        r.priority = p.ek
        return save(r)
    }

    /// 다른 카테고리(목록)로 옮기기. '새 할 일' 칩으로 고를 때도 쓴다
    func move(_ item: TaskItem, to list: EKCalendar) -> String? {
        guard let r = item.ref as? EKReminder, r.calendar.allowsContentModifications, list.allowsContentModifications else { return "옮길 수 없어요." }
        r.calendar = list
        return save(r)
    }

    /// 열 안 순서(맥에만, 목록마다 ID 배열)
    static func orderKey(_ listID: String) -> String { "taskOrder." + listID }
    func order(of listID: String) -> [String] { UserDefaults.standard.stringArray(forKey: Self.orderKey(listID)) ?? [] }
    func setOrder(_ ids: [String], of listID: String) { UserDefaults.standard.set(ids, forKey: Self.orderKey(listID)); reloadSoon() }

    /// 작업 보드 열들: 카테고리 순서대로, 열 안은 우선순위·저장한 순서
    func columns() -> [(category: String, items: [TaskItem])] {
        let ids = categoryIDs
        let s = TaskQueue.split(items, categories: ids)
        return ids.map { ($0, TaskQueue.column(s.queue[$0] ?? [], order: order(of: $0))) }
    }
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
