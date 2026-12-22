import AppKit
import EventKit

// F24 할 일·일정

/// 한 줄 자연어 → 제목·날짜. 자체 한국어 규칙을 먼저 쓰고, 맞는 게 없으면 NSDataDetector.
enum QuickParse {
    struct Result: Equatable { var title: String; var date: Date?; var hasTime: Bool }

    /// "내일배움카드"처럼 한글 낱말 안에 붙은 매치인지
    private static func insideWord(_ text: String, _ r: Range<String.Index>) -> Bool {
        func hangul(_ c: Swift.Character?) -> Bool { c.map { ("가" as Swift.Character)..."힣" ~= $0 } ?? false }
        let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : nil
        let after = r.upperBound < text.endIndex ? text[r.upperBound] : nil
        return hangul(before) || hangul(after)
    }

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Result {
        var s = text
        var day: Date?
        var hour: Int?, minute = 0
        let today = calendar.startOfDay(for: now)
        let weekdays = ["일", "월", "화", "수", "목", "금", "토"]   // Calendar weekday 1...7

        /// 첫 매치를 찾아 지우고 묶음 문자열을 돌려준다.
        func take(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            let groups = (0..<m.numberOfRanges).map { i -> String in
                guard let r = Range(m.range(at: i), in: s) else { return "" }
                return String(s[r])
            }
            s.replaceSubrange(Range(m.range, in: s)!, with: " ")
            return groups
        }
        func add(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        func monthDay(_ m: Int, _ d: Int) -> Date? {
            var c = calendar.dateComponents([.year], from: today); c.month = m; c.day = d
            guard let date = calendar.date(from: c), calendar.component(.day, from: date) == d else { return nil }
            return date < today ? calendar.date(byAdding: .year, value: 1, to: date) : date
        }

        var invalid = false   // 없는 날을 쓴 경우 NSDataDetector가 엉뚱한 날로 읽지 않게
        // 날
        if let g = take("다음\\s*주\\s*([일월화수목금토])요일") {
            let w = weekdays.firstIndex(of: g[1])! + 1
            let cur = calendar.component(.weekday, from: today)
            let toMonday = (9 - cur) % 7 == 0 ? 7 : (9 - cur) % 7          // 다음 주 월요일까지
            day = add(toMonday + (w + 5) % 7)                                // 월=0 … 일=6
        } else if let before = Optional(s), let g = take("(\\d{1,2})월\\s*(\\d{1,2})일") {
            day = monthDay(Int(g[1])!, Int(g[2])!)
            if day == nil { s = before; invalid = true }                     // 없는 날(2/30 등)은 제목에 남긴다
        } else if let before = Optional(s), let g = take("(?<![\\d:])(\\d{1,2})/(\\d{1,2})(?![\\d])") {
            day = monthDay(Int(g[1])!, Int(g[2])!)
            if day == nil { s = before; invalid = true }
        } else if let g = take("(\\d{1,3})\\s*일\\s*(뒤|후)") {
            day = add(Int(g[1])!)
        } else if let g = take("(?<![가-힣])(오늘|내일|모레|글피)(?=까지|부터|에|은|는|도|[^가-힣]|$)") {
            day = add(["오늘": 0, "내일": 1, "모레": 2, "글피": 3][g[1]]!)
        } else if let g = take("([일월화수목금토])요일") {
            let w = weekdays.firstIndex(of: g[1])! + 1
            day = add((w - calendar.component(.weekday, from: today) + 7) % 7)
        }

        // 때
        var nextDay = false
        if let g = take("(오전|오후|아침|저녁|밤|새벽)?\\s*(?<!\\d)(\\d{1,2})시(?!간)(\\s*(\\d{1,2})분|\\s*반(?![가-힣]))?") {
            var h = Int(g[2])!
            switch g[1] {
            case "저녁" where h == 12, "밤" where h == 12: h = 0; nextDay = true
            case "오후", "저녁", "밤": if h < 12 { h += 12 }
            case "오전", "아침", "새벽": if h == 12 { h = 0 }
            default: if (1...6).contains(h) { h += 12 }                    // 사용자 결정 2026-11-03
            }
            if g[3].contains("반") { minute = 30 } else if let m = Int(g[4]) { minute = m }
            if h < 24 && minute < 60 { hour = h }
        } else if let g = take("(?<!\\d)(\\d{1,2}):(\\d{2})(?!\\d)") {
            let h = Int(g[1])!, m = Int(g[2])!
            if h < 24 && m < 60 { hour = h; minute = m }
        }

        let title = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if day != nil || hour != nil {
            var date = day ?? today
            if let hour {
                date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)!
                if nextDay || (day == nil && date < now) { date = calendar.date(byAdding: .day, value: 1, to: date)! }
            }
            return Result(title: title, date: date, hasTime: hour != nil)
        }

        // 대체: NSDataDetector (영어 등)
        if !invalid, let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let m = det.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let date = m.date, let r = Range(m.range, in: text), !insideWord(text, r) {
            let found = text[r].lowercased()
            let hasTime = found.range(of: "\\d:\\d|\\d\\s*(am|pm|a\\.m|p\\.m)|\\bat\\s+\\d|o'clock|noon|midnight|tonight", options: .regularExpression) != nil
            var rest = text; rest.replaceSubrange(r, with: " ")
            let t = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Result(title: t, date: hasTime ? date : calendar.startOfDay(for: date), hasTime: hasTime)
        }
        return Result(title: title, date: nil, hasTime: false)
    }
}

// MARK: - 항목과 순수 계산 (자체 검사 대상)

struct TaskItem {
    var id: String
    var title: String
    var date: Date?
    var hasTime: Bool
    var isEvent: Bool
    var ref: EKCalendarItem?
    /// 끝낸 할 일(빠른 실행 검색에서만 씀)
    var done = false
    /// F32: 끝낸 시각(오늘 끝낸 할 일 정렬·날짜 판정)
    var doneAt: Date? = nil
    /// 미리 알림 목록(카테고리) ID, 우선순위, 아직 옮기지 못한 '작업 중' 표시
    var listID: String? = nil
    var priority: TaskPriority = .normal
    var working = false
}

extension TaskItem {
    /// 미리 알림 → 항목(목록·우선순위·작업 중 포함)
    init(reminder r: EKReminder, done: Bool = false, doneAt: Date? = nil) {
        let c = r.dueDateComponents
        self.init(id: r.calendarItemIdentifier, title: r.title ?? "", date: c.flatMap { Calendar.current.date(from: $0) },
                  hasTime: c?.hour != nil, isEvent: false, ref: r, done: done, doneAt: doneAt,
                  listID: r.calendar?.calendarIdentifier, priority: TaskPriority(ek: r.priority), working: TaskQueue.isWorking(r.notes))
    }
}

enum TaskLogic {
    /// 오늘(지난 것 포함) / 다가오는 일 / 날짜 없음. 각 묶음은 시간 순.
    static func groups(_ items: [TaskItem], now: Date, calendar: Calendar = .current) -> (today: [TaskItem], upcoming: [TaskItem], undated: [TaskItem]) {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let dated = items.filter { $0.date != nil }.sorted { $0.date! < $1.date! }
        return (dated.filter { $0.date! < tomorrow }, dated.filter { $0.date! >= tomorrow }, items.filter { $0.date == nil })
    }

    /// 2분 전부터 1분 뒤 사이에 시각이 오는 항목(잠자기·타이머 지연으로 놓치지 않게)(시간 있는 것만, 이미 알린 것 제외). `snoozed`: 10분 뒤로 미룬 시각.
    static func due(_ items: [TaskItem], now: Date, alerted: Set<String>, snoozed: [String: Date] = [:]) -> [TaskItem] {
        items.filter { item in
            guard item.hasTime, let t = snoozed[item.id] ?? item.date, let key = alertKey(item, at: t) else { return false }
            return t >= now.addingTimeInterval(-120) && t < now.addingTimeInterval(60) && !alerted.contains(key)
        }
    }

    /// F32: 오늘(자정 이후) 끝낸 할 일, 최근에 끝낸 것부터
    static func doneToday(_ items: [TaskItem], now: Date, calendar: Calendar = .current) -> [TaskItem] {
        let start = calendar.startOfDay(for: now)
        return items.filter { ($0.doneAt ?? .distantPast) >= start }.sorted { $0.doneAt! > $1.doneAt! }
    }

    /// 남은 할 일: 오늘(지난 것 포함)·날짜 없는 할 일(일정 제외), 오늘 것 먼저
    static func pending(_ items: [TaskItem], now: Date, calendar: Calendar = .current) -> [TaskItem] {
        let g = groups(items.filter { !$0.isEvent }, now: now, calendar: calendar)
        return g.today + g.undated
    }

    /// F27 일정 알림 단계(분 전)
    /// F28: 30분 전은 뺐다 — 사용자가 1시간 전 알림에서 '다시 알려 줘요'로 직접 정한다(사용자 결정 2026-11-06)
    static let eventStages = [60, 0]

    /// F27: 지금 띄울 일정 알림. 시작 1시간 전부터 시작 2분 뒤까지, 지난 단계 중 가장 최근 것 하나만.
    /// `keys`는 이번에 지난 모든 단계(늦게 켜져도 앞 단계를 다시 띄우지 않게).
    static func eventAlerts(_ items: [TaskItem], now: Date, sent: Set<String>) -> [(item: TaskItem, minutes: Int, keys: [String])] {
        items.compactMap { item in
            guard item.isEvent, item.hasTime, let d = item.date,
                  now >= d.addingTimeInterval(-Double(eventStages[0]) * 60), now < d.addingTimeInterval(120) else { return nil }
            let fired = eventStages.filter { d.addingTimeInterval(-Double($0) * 60) <= now }
            guard let latest = fired.min() else { return nil }
            let key = { (m: Int) in "\(item.id)@\(Int(d.timeIntervalSince1970))#\(m)" }
            guard !sent.contains(key(latest)) else { return nil }
            return (item, latest, fired.map(key))
        }
    }

    /// F27: N분마다 남은 할 일 알림(0 = 끄기, 남은 게 없으면 안 띄움)
    static func nudgeDue(remaining: Int, last: Date, now: Date, minutes: Int) -> Bool {
        minutes > 0 && remaining > 0 && now.timeIntervalSince(last) >= Double(minutes) * 60
    }

    /// 알림 패널 윗줄: "1시간 뒤 일정" · "30분 뒤 일정" · "지금 시작해요"
    static func eventLead(start: Date, now: Date) -> String {
        let m = Int((start.timeIntervalSince(now) / 60).rounded())
        if m <= 0 { return "지금 시작해요" }
        return m >= 60 ? "\(m / 60)시간\(m % 60 == 0 ? "" : " \(m % 60)분") 뒤 일정" : "\(m)분 뒤 일정"
    }

    /// 일정의 끝. 시간 일정은 길이를, 종일 일정은 며칠짜리인지를 지킨다(새 일정·종일 → 시간은 1시간).
    /// 종일의 끝은 마지막 날 안의 시각이다(EventKit이 그날 23:59:59로 맞춘다). 하루를 더하면 이틀짜리가 된다.
    static func eventEnd(start: Date, hasTime: Bool, old: (start: Date, end: Date, allDay: Bool)? = nil, calendar: Calendar = .current) -> Date {
        guard hasTime else {
            let days = old.map { $0.allDay ? calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.start), to: $0.end).day ?? 0 : 0 } ?? 0
            return calendar.date(byAdding: .day, value: days, to: start)!
        }
        let length = old.map { $0.allDay ? 0 : $0.end.timeIntervalSince($0.start) } ?? 0
        return start.addingTimeInterval(max(length, 3600))
    }

    static func alertKey(_ item: TaskItem, at date: Date?) -> String? {
        date.map { "\(item.id)@\(Int($0.timeIntervalSince1970))" }
    }
}

// MARK: - EventKit 저장소

final class TaskStore {
    static let shared = TaskStore()
    let store = EKEventStore()
    private(set) var items: [TaskItem] = []
    /// F32: 오늘 끝낸 미리 알림(취소선 줄). 알림·남은 수 계산이 쓰는 `items`와 섞지 않는다
    private(set) var doneItems: [TaskItem] = []
    /// 미리 알림을 한 번이라도 읽었는지(그 전에는 불러오는 중)
    private(set) var loaded = false
    private var observing = false

    static var remindersOn: Bool {
        get { UserDefaults.standard.bool(forKey: "tasksReminders") }
        set { UserDefaults.standard.set(newValue, forKey: "tasksReminders") }
    }
    static var eventsOn: Bool {
        get { UserDefaults.standard.bool(forKey: "tasksEvents") }
        set { UserDefaults.standard.set(newValue, forKey: "tasksEvents") }
    }
    static var soundOn: Bool {
        get { UserDefaults.standard.object(forKey: "tasksSound") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "tasksSound") }
    }
    static var anyOn: Bool { remindersOn || eventsOn }
    /// F27: 남은 할 일을 몇 분마다 알릴지(0 = 끄기, 기본 60)
    static var nudgeMinutes: Int {
        get { UserDefaults.standard.object(forKey: "nudgeMinutes") as? Int ?? 60 }
        set { UserDefaults.standard.set(max(0, newValue), forKey: "nudgeMinutes") }
    }

    /// 번들로 실행했고 권한 설명 키가 있어야 요청할 수 있다(없으면 요청 시 앱이 죽을 수 있음).
    static func canAsk(_ type: EKEntityType) -> Bool {
        let key = type == .reminder ? "NSRemindersFullAccessUsageDescription" : "NSCalendarsFullAccessUsageDescription"
        return Bundle.main.bundleIdentifier != nil && Bundle.main.object(forInfoDictionaryKey: key) != nil
    }
    static func granted(_ type: EKEntityType) -> Bool { EKEventStore.authorizationStatus(for: type) == .fullAccess }
    static func openPermission(_ type: EKEntityType) {
        let pane = type == .reminder ? "Privacy_Reminders" : "Privacy_Calendars"
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    /// 설정에서 켤 때만 부른다.
    func setEnabled(_ type: EKEntityType, _ on: Bool, done: @escaping () -> Void) {
        if type == .reminder { Self.remindersOn = on } else { Self.eventsOn = on }
        guard on, Self.canAsk(type), !Self.granted(type) else { start(); done(); return }
        let finish: (Bool, Error?) -> Void = { [weak self] _, _ in DispatchQueue.main.async { self?.start(); done() } }
        if type == .reminder { store.requestFullAccessToReminders(completion: finish) }
        else { store.requestFullAccessToEvents(completion: finish) }
    }

    /// 켜져 있고 권한이 있으면 읽고 바깥 변경을 감시한다. 앱 시작 때도 부른다(권한 창은 띄우지 않음).
    private var asking: Set<EKEntityType> = []

    func start() {
        // 켜 둔 채인데 권한이 아직 정해지지 않았으면(권한 초기화·앱 서명 변경 뒤) 다시 묻는다
        for (type, on) in [(EKEntityType.reminder, Self.remindersOn), (.event, Self.eventsOn)]
            where on && Self.canAsk(type) && EKEventStore.authorizationStatus(for: type) == .notDetermined && !asking.contains(type) {
            asking.insert(type)
            setEnabled(type, true) { [weak self] in self?.asking.remove(type); self?.reload() }
        }
        if !observing, Self.anyOn {
            observing = true
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.reload() }
            // F32: 자정이 지나면 어제 끝낸 것·진행률을 바로 바꾼다
            NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        }
        TaskAlerts.shared.apply()
        reload()
    }

    private var useReminders: Bool { Self.remindersOn && Self.granted(.reminder) }
    private var useEvents: Bool { Self.eventsOn && Self.granted(.event) }
    var canAddEvent: Bool { useEvents }
    var canAddReminder: Bool { useReminders }

    func reminderCalendar() -> EKCalendar? {
        UserDefaults.standard.string(forKey: "tasksReminderList").flatMap { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewReminders()
    }
    func eventCalendar() -> EKCalendar? {
        UserDefaults.standard.string(forKey: "tasksEventCalendar").flatMap { store.calendar(withIdentifier: $0) } ?? store.defaultCalendarForNewEvents
    }

    func reload() {
        var events: [TaskItem] = []
        if useEvents {
            let start = Calendar.current.startOfDay(for: Date())
            let end = Calendar.current.date(byAdding: .day, value: 8, to: start)!
            events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
                .map { TaskItem(id: "\($0.eventIdentifier ?? "")@\(Int($0.startDate.timeIntervalSince1970))", title: $0.title ?? "",
                                date: $0.startDate, hasTime: !$0.isAllDay, isEvent: true, ref: $0) }
        }
        guard useReminders else { items = events.filter { !deleting.contains($0.id) }; doneItems = []; changed(); return }
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { [weak self] rs in
            guard let self else { return }
            let start = Calendar.current.startOfDay(for: Date())
            self.store.fetchReminders(matching: self.store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: Date(), calendars: nil)) { done in
                let doneList = (done ?? []).map { TaskItem(reminder: $0, done: true, doneAt: $0.completionDate) }
                DispatchQueue.main.async {
                    if let rs { _ = self.moveWorking(rs) }   // 읽지 못했으면(nil) 끝난 것으로 보지 않는다
                    let list = (rs ?? []).map { TaskItem(reminder: $0) }
                    self.loaded = true
                    self.items = (events + list).filter { !self.deleting.contains($0.id) }
                    self.doneItems = doneList.filter { !self.deleting.contains($0.id) }
                    self.changed()
                }
            }
        }
    }

    /// 빠른 실행 검색용: 앞뒤 1년 일정 + 모든 미리 알림(끝낸 것 포함). 반복 일정은 지금과 가장 가까운 한 번만.
    /// 캘린더 앞뒤 1년 + 미리 알림 전부(끝낸 것 포함). 캘린더는 반복 일정이 많으면 느려서 뒤에서 읽고, 결과는 메인에서 돌려준다.
    func searchIndex(_ done: @escaping ([TaskItem]) -> Void) {
        let useEvents = useEvents, useReminders = useReminders, store = store
        DispatchQueue.global(qos: .userInitiated).async {
            var events: [TaskItem] = []
            if useEvents {
                let now = Date(), year: TimeInterval = 365 * 86400
                var nearest: [String: TaskItem] = [:]
                for e in store.events(matching: store.predicateForEvents(withStart: now - year, end: now + year, calendars: nil)) {
                    let key = e.calendarItemIdentifier
                    let item = TaskItem(id: "\(e.eventIdentifier ?? "")@\(Int(e.startDate.timeIntervalSince1970))", title: e.title ?? "",
                                        date: e.startDate, hasTime: !e.isAllDay, isEvent: true, ref: e)
                    if let old = nearest[key], let od = old.date, abs(od.timeIntervalSince(now)) <= abs(e.startDate.timeIntervalSince(now)) { continue }
                    nearest[key] = item
                }
                events = Array(nearest.values)
            }
            guard useReminders else { DispatchQueue.main.async { done(events) }; return }
            store.fetchReminders(matching: store.predicateForReminders(in: nil)) { rs in
                let list = (rs ?? []).map { TaskItem(reminder: $0, done: $0.isCompleted) }
                DispatchQueue.main.async { done(events + list) }
            }
        }
    }

    /// 시간이 있고 `asEvent`면 일정(1시간), 날짜만 있고 `asEvent`면 하루 종일 일정(F34 입력 분류), 아니면 할 일.
    /// 시각이 있으면 그 시각 알람을 붙인다. `list`: 할 일을 넣을 목록(F34 카테고리, 없으면 설정한 목록).
    /// 저장하지 못하면 사용자에게 보여 줄 이유를 돌려준다.
    func add(title: String, date: Date?, hasTime: Bool, asEvent: Bool, list: EKCalendar? = nil) -> String? {
        let name = title.isEmpty ? "새 할 일" : title
        do {
            if asEvent, let date, useEvents, let cal = eventCalendar() {
                let e = EKEvent(eventStore: store)
                e.title = name; e.calendar = cal
                e.isAllDay = !hasTime
                let start = hasTime ? date : Calendar.current.startOfDay(for: date)
                e.startDate = start; e.endDate = TaskLogic.eventEnd(start: start, hasTime: hasTime)
                if hasTime { e.addAlarm(EKAlarm(relativeOffset: 0)) }
                try store.save(e, span: .thisEvent)
            } else if useReminders, let cal = list ?? reminderCalendar() {
                let r = EKReminder(eventStore: store)
                r.title = name; r.calendar = cal
                if let date {
                    r.dueDateComponents = Calendar.current.dateComponents(hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: date)
                    if hasTime { r.addAlarm(EKAlarm(absoluteDate: date)) }
                }
                try store.save(r, commit: true)
            } else if useEvents {
                return "일정에는 시간이 필요해요. 시간 없는 일은 설정에서 '할 일'을 켜면 저장할 수 있어요."
            } else { return "설정 '할 일·일정'에서 켜고 권한을 주세요." }
        } catch { NSLog("Tasky 할 일 저장 실패: \(error)"); return "저장하지 못했어요: \(error.localizedDescription)" }
        reload()
        return nil
    }

    static let changedNote = Notification.Name("TaskyTasksChanged")
    static let completedNote = Notification.Name("TaskyTaskCompleted")
    private func changed() {
        NotificationCenter.default.post(name: Self.changedNote, object: nil)
    }

    /// 이름·날짜·우선순위 고치기. 바뀐 것만 건드린다(이름만 고쳤을 때 알람이 지워지지 않게). 일정은 길이를 유지한 채 시작 시각을 바꾼다.
    func update(_ item: TaskItem, title: String, date: Date?, hasTime: Bool, priority: TaskPriority? = nil) -> String? {
        guard let ref = item.ref, ref.calendar.allowsContentModifications else { return "이 항목은 고칠 수 없어요." }
        let name = title.isEmpty ? item.title : title, moved = date != item.date || hasTime != item.hasTime
        if ref is EKReminder {
            if date == nil, moved, repeats(item) { return "되풀이하는 일이라 날짜를 뺄 수 없어요" }
            guard moved || name != item.title || (priority ?? item.priority) != item.priority else { return nil }
            let (error, undo) = edit(item) { r in
                r.title = name
                if let priority, priority != item.priority { r.priority = priority.ek }
                guard moved else { return }
                r.dueDateComponents = date.map { Calendar.current.dateComponents(hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: $0) }
                r.alarms = hasTime ? date.map { [EKAlarm(absoluteDate: $0)] } : nil
            }
            if error == nil { DoneToast.show(text: "‘\(name)’ 고쳤어요", undo: undo) }
            return error
        }
        guard let e = ref as? EKEvent else { return nil }
        guard let date else { return "일정에는 날짜가 필요해요." }
        e.title = name
        if moved {
            let start = hasTime ? date : Calendar.current.startOfDay(for: date)
            let end = TaskLogic.eventEnd(start: start, hasTime: hasTime, old: (e.startDate, e.endDate, e.isAllDay))
            e.isAllDay = !hasTime
            e.startDate = start; e.endDate = end
        }
        do { try store.save(e, span: .thisEvent) }
        catch { NSLog("Tasky 고치기 실패: \(error)"); store.reset(); reload(); return "고치지 못했어요: \(error.localizedDescription)" }
        reload()
        DoneToast.show(text: "‘\(name)’ 고쳤어요")
        return nil
    }

    func complete(_ item: TaskItem) {
        guard let r = item.ref as? EKReminder else { return }
        r.isCompleted = true
        try? store.save(r, commit: true)
        reload()
        NotificationCenter.default.post(name: Self.completedNote, object: nil, userInfo: ["title": item.title])   // F34 알약 완료 틴트
        DoneToast.show(item.title) { [weak self] in   // F26: 4초 동안 되돌리기
            guard let self else { return }
            r.isCompleted = false
            try? self.store.save(r, commit: true)
            self.reload()
        }
    }

    /// 지우는 중(4초 되돌리기 동안 목록에서 숨김)
    private var deleting: Set<String> = []

    /// F28: 오늘 카드의 휴지통. 바로 목록에서 빼고 4초 동안 되돌리기, 지나면 실제로 지운다
    func deleteLater(_ item: TaskItem) {
        guard item.ref?.calendar.allowsContentModifications == true else { return }
        deleting.insert(item.id)
        items.removeAll { $0.id == item.id }
        changed()
        var undone = false
        DoneToast.show(text: "‘\(item.title)’ 지웠어요", symbol: "trash", underCursor: true) { [weak self] in
            undone = true
            self?.deleting.remove(item.id)
            self?.reload()
        }
        Ticker.once("지우기 되돌리기 대기", DoneToast.duration) { [weak self] _ in
            guard let self, !undone else { return }
            self.deleting.remove(item.id)
            self.delete(item)
        }
    }

    func delete(_ item: TaskItem) {
        guard item.ref?.calendar.allowsContentModifications == true else { return }
        if let r = item.ref as? EKReminder { try? store.remove(r, commit: true) }
        else if let e = item.ref as? EKEvent { try? store.remove(e, span: .thisEvent) }
        reload()
    }

    /// 10분 뒤: 미리 알림은 알람을 그 시각 하나로 바꿔 macOS 알림도 다시 오게 한다(쌓이지 않게 교체).
    /// 일정은 사용자·공유 캘린더 항목이라 바꾸지 않고 펫 반응만 미룬다.
    func snooze(_ item: TaskItem, until date: Date) {
        guard let r = item.ref as? EKReminder, r.calendar.allowsContentModifications else { return }
        r.alarms = [EKAlarm(absoluteDate: date)]
        do { try store.save(r, commit: true) } catch { NSLog("Tasky 10분 뒤 저장 실패: \(error)") }
    }
}

// MARK: - 펫 반응 (macOS 알림은 미리 알림·캘린더 앱이 보낸다, 사용자 결정 2026-11-03)

/// F27 알림 패널에 띄울 것
enum TaskNotice {
    case event(TaskItem, minutes: Int)   // 60·30·0분 전
    case todo(TaskItem)                  // 시각을 정한 할 일
    case nudge([TaskItem])               // N분마다 남은 할 일
    var eventID: String? { if case .event(let i, _) = self { return i.id }; return nil }
}

final class TaskAlerts {
    static let shared = TaskAlerts()
    /// 보이는 첫 펫이 받는다(App이 연결).
    var onDue: (TaskNotice) -> Void = { _ in }
    private var timer: Timer?
    /// 이미 띄운 알림·끈 일정. 앱을 다시 켜도 같은 알림을 또 띄우지 않게 저장한다(F28: 다시 켤 때마다 다시 왔다)
    private var alerted: Set<String> = TaskAlerts.load("taskAlerted") { didSet { TaskAlerts.save(alerted, "taskAlerted") } }
    private var snoozed: [String: Date] = [:]
    private var lastNudge = Date()
    /// 일정 '다시 알려 줘요': 다시 띄울 시각
    private var again: [(at: Date, item: TaskItem)] = []
    /// '알겠어요(알림 끄기)'를 누른 일정(id@시작) — 시작 알림도 오지 않는다
    private var muted: Set<String> = TaskAlerts.load("taskMuted") { didSet { TaskAlerts.save(muted, "taskMuted") } }

    /// 키 끝의 시각(…@초 또는 …@초#단계)이 이틀 넘게 지난 것은 버린다
    static func pruned(_ keys: Set<String>, now: Date) -> Set<String> {
        keys.filter { k in
            let tail = k.split(separator: "@").last.map { $0.split(separator: "#").first.map(String.init) ?? "" } ?? ""
            guard let t = Double(tail) else { return true }
            return t > now.timeIntervalSince1970 - 2 * 86400
        }
    }
    private static func load(_ key: String) -> Set<String> { pruned(Set(UserDefaults.standard.stringArray(forKey: key) ?? []), now: Date()) }
    private static func save(_ set: Set<String>, _ key: String) { UserDefaults.standard.set(Array(set), forKey: key) }
    static func muteKey(_ i: TaskItem) -> String { "\(i.id)@\(Int(i.date?.timeIntervalSince1970 ?? 0))" }

    func apply() {
        timer?.invalidate(); timer = nil
        guard TaskStore.anyOn else { return }
        lastNudge = Date()
        timer = Ticker.every("할 일 알림", 30) { [weak self] _ in self?.check() }
        check()
    }

    private var lastReload = Date()

    private func check() {
        let now = Date()
        if now.timeIntervalSince(lastReload) > 900 || !Calendar.current.isDate(now, inSameDayAs: lastReload) {
            lastReload = now
            TaskStore.shared.reload()   // 결과는 비동기로 오므로 다음 확인부터 반영
        }
        let items = TaskStore.shared.items
        for a in TaskLogic.eventAlerts(items, now: now, sent: alerted) {
            alerted.formUnion(a.keys)
            if !muted.contains(Self.muteKey(a.item)) { post(.event(a.item, minutes: a.minutes)) }
        }
        for (i, a) in again.enumerated().reversed() where a.at <= now {
            again.remove(at: i)
            if !muted.contains(Self.muteKey(a.item)) { post(.event(a.item, minutes: max(0, Int((a.item.date ?? now).timeIntervalSince(now) / 60)))) }
        }
        for item in TaskLogic.due(items.filter { !$0.isEvent }, now: now, alerted: alerted, snoozed: snoozed) {
            if let key = TaskLogic.alertKey(item, at: snoozed[item.id] ?? item.date) { alerted.insert(key) }
            post(.todo(item))
        }
        let pending = TaskStore.shared.today.todos   // 오늘 할 일만 센다
        if TaskLogic.nudgeDue(remaining: pending.count, last: lastNudge, now: now, minutes: TaskStore.nudgeMinutes) {
            lastNudge = now
            post(.nudge(pending))
        }
    }

    /// 집중 모드면 띄우지 않는다(F27). 집중(F34) 중이면 모아 두었다 울릴 때마다 보낸다.
    /// 일정이 시작하는 알림만은 집중 중에도 바로 띄운다(사용자 결정 2026-12-21)
    private func post(_ n: TaskNotice) {
        if AwaySign.shared.isOn { held = Self.hold(held, n); return }   // 자리 비움 표시가 끝난 뒤 한 번만
        guard !FocusState.isOn else { return }
        if FocusSession.shared.isOn {
            held = Self.hold(held, n)
            guard Self.isStart(n) else { return }
            held.removeLast()   // 바로 띄우므로 모으지 않는다(같은 일정의 앞 단계는 위에서 빠졌다)
        }
        onDue(n)
    }

    private var held: [TaskNotice] = []

    static func isStart(_ n: TaskNotice) -> Bool { if case .event(_, let m) = n { return m <= 0 }; return false }

    /// 같은 일정의 앞 단계와 앞선 '남은 할 일'은 새것으로 바꾼다(끝났을 때 겹쳐 뜨지 않게)
    static func hold(_ held: [TaskNotice], _ n: TaskNotice) -> [TaskNotice] {
        held.filter { h in
            if case .nudge = h, case .nudge = n { return false }
            return h.eventID == nil || h.eventID != n.eventID
        } + [n]
    }

    /// 보내기 전에: 그 사이 끝내거나 지운 것은 뺀다. 남은 것이 없으면 nil
    static func fresh(_ n: TaskNotice, ids: Set<String>) -> TaskNotice? {
        switch n {
        case .event(let i, _), .todo(let i): return ids.contains(i.id) ? n : nil
        case .nudge(let list):
            let left = list.filter { ids.contains($0.id) }
            return left.isEmpty ? nil : .nudge(left)
        }
    }

    /// 집중 알림이 울리거나 그만둠: 모아 둔 알림을 보낸다(집중이 켜져 있어도 다시 모으지 않게 바로)
    func releaseHeld() {
        guard !AwaySign.shared.isOn else { return }
        let all = takeHeld()
        guard !FocusState.isOn else { return }
        all.forEach { onDue($0) }
    }
    /// 모아 둔 알림을 꺼내고 비운다
    func takeHeld() -> [TaskNotice] {
        let ids = Set(TaskStore.shared.items.map(\.id)), all = held
        held = []
        return all.compactMap { Self.fresh($0, ids: ids) }
    }

    /// 알겠어요(알림 끄기): 이 일정의 남은 알림(시작할 때 포함)을 보내지 않는다
    func mute(_ item: TaskItem) { muted.insert(Self.muteKey(item)); again.removeAll { $0.item.id == item.id } }

    func snooze(_ item: TaskItem, minutes: Int = 10) {
        let t = Date().addingTimeInterval(Double(minutes) * 60)
        if item.isEvent { again.append((t, item)); return }
        snoozed[item.id] = t
        TaskStore.shared.snooze(item, until: t)
    }

    /// '나중에': 다음 알림까지 처음부터 다시 센다
    func nudgeLater() { lastNudge = Date() }
}

/// F27 알림 패널 C '지금 하나에 집중': 펫 옆, 포커스를 뺏지 않음. 한 번에 하나, 나머지는 줄을 선다.
final class TaskAlertPanel {
    private static var current: TaskAlertPanel?
    private static var queue: [(TaskNotice, CGRect, CGRect)] = []
    private let panel: FloatingPanel
    private let notice: TaskNotice

    static func show(_ n: TaskNotice, nextTo petFrame: CGRect, in v: CGRect) {
        if let c = current {
            // 같은 일정의 다음 단계면 바꿔 끼운다(쌓지 않음)
            if let id = n.eventID, c.notice.eventID == id { c.close(next: false) } else {
                queue.removeAll { q in n.eventID != nil && q.0.eventID == n.eventID }
                queue.append((n, petFrame, v)); return
            }
        }
        current = TaskAlertPanel(n, petFrame, v)
    }

    /// 윗줄·제목·아랫줄·주 버튼
    static func texts(_ n: TaskNotice, now: Date) -> (lead: String, title: String, sub: String, main: String) {
        switch n {
        case .event(let i, _):
            let start = (i.date ?? now).timeIntervalSince(now) < 60
            return (TaskLogic.eventLead(start: i.date ?? now, now: now), i.title, i.date.map { TaskEditor.timeText($0, hasTime: true) } ?? "", start ? "알겠어요" : "알겠어요 (알림 끄기)")
        case .todo(let i):
            return ("지금 할 일", i.title, i.date.map { TaskEditor.timeText($0, hasTime: true) } ?? "", "끝냈어요")
        case .nudge(let list):
            return ("남은 할 일 \(list.count)개", list.first?.title ?? "", list.first.flatMap { $0.date.map { TaskEditor.timeText($0, hasTime: $0 != Calendar.current.startOfDay(for: $0)) } } ?? "날짜 없음", "끝냈어요")
        }
    }

    /// '다시 알려 줘요' 칩(분)과 굴리는 고르기 값
    static let chips = [5, 10, 30, 60]
    static let wheelValues = [1, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120]
    static func minutesText(_ m: Int) -> String { m >= 60 ? (m % 60 == 0 ? "\(m / 60)시간" : "\(m / 60)시간 \(m % 60)분") : "\(m)분" }

    private init(_ n: TaskNotice, _ petFrame: CGRect, _ v: CGRect, expanded: Bool = false) {
        notice = n
        let t = Self.texts(n, now: Date())
        let next: [TaskItem] = { if case .nudge(let l) = n { return Array(l.dropFirst().prefix(2)) }; return [] }()
        let isEvent = n.eventID != nil
        // 시작 시각에 온 일정 알림은 미룰 필요가 없다(버튼 하나)
        let atStart: Bool = { if case .event(let i, _) = n, let d = i.date { return d.timeIntervalSinceNow < 60 }; return false }()
        let w: CGFloat = 320
        let base: CGFloat = atStart ? 140 : 215 + (isEvent ? 21 : 0)
        let h: CGFloat = base + (expanded ? 190 : 0) + (next.isEmpty ? 0 : 30 + CGFloat(next.count) * 20)
        let size = CGSize(width: w, height: h)
        let shown = petFrame.intersection(v).isNull ? petFrame : petFrame.intersection(v)
        var x = shown.midX > v.midX ? shown.minX - w - 8 : shown.maxX + 8
        x = min(max(x, v.minX + 8), v.maxX - w - 8)
        let y = min(max(shown.midY - h / 2, v.minY + 8), v.maxY - h - 8)
        panel = FloatingPanel(size: size)
        panel.setFrame(CGRect(x: x, y: y, width: w, height: h), display: false)
        let root = SolidView(frame: CGRect(origin: .zero, size: size), cornerRadius: 16)

        func label(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSTextField {
            let f = NSTextField(labelWithString: s)
            f.font = .systemFont(ofSize: size, weight: weight); f.textColor = color
            f.lineBreakMode = .byTruncatingTail; f.maximumNumberOfLines = 1
            return f
        }
        let item: TaskItem? = { switch n { case .event(let i, _), .todo(let i): return i; case .nudge: return nil } }()
        let snooze: (Int) -> Void = { [weak self] m in
            if let item { TaskAlerts.shared.snooze(item, minutes: m) } else { TaskAlerts.shared.nudgeLater() }
            self?.close(next: true)
        }
        let main = PillButton(t.main, primary: true) { [weak self] in
            guard let self else { return }
            switch n {
            case .todo(let i): TaskStore.shared.complete(i)
            case .nudge(let l): if let f = l.first { TaskStore.shared.complete(f) }
            case .event(let i, _): TaskAlerts.shared.mute(i)
            }
            self.close(next: true)
        }
        var views: [NSView] = [label(t.lead, 12, .regular, Style.ink2), label(t.title, 20, .bold, Style.ink), label(t.sub, 12, .regular, Style.ink2), main]
        if !atStart { views.append(label(item == nil ? "나중에 다시" : "다시 알려 줘요", 12, .regular, Style.ink2)) }
        let chipViews: [NSView] = Self.chips.map { m in PillButton(Self.minutesText(m), primary: false, size: 12) { snooze(m) } } + [
            PillButton(expanded ? "접기" : "직접 고르기", primary: false, size: 12) { [weak self] in
                guard let self else { return }
                self.panel.orderOut(nil)
                Self.current = TaskAlertPanel(n, petFrame, v, expanded: !expanded)
            }]
        let chipRow = NSStackView(views: chipViews); chipRow.spacing = 6; chipRow.distribution = .fillProportionally
        if !atStart { views.append(chipRow) }
        if expanded && !atStart {
            let wheel = WheelPicker(values: Self.wheelValues.map(Self.minutesText), selected: 3)
            let confirm = PillButton("\(Self.minutesText(Self.wheelValues[3])) 뒤 알림", primary: true) { snooze(Self.wheelValues[wheel.selected]) }
            wheel.onChange = { [weak confirm] i in confirm?.setTitle("\(Self.minutesText(Self.wheelValues[i])) 뒤 알림") }
            wheel.translatesAutoresizingMaskIntoConstraints = false
            wheel.widthAnchor.constraint(equalToConstant: w - 40).isActive = true
            wheel.heightAnchor.constraint(equalToConstant: 130).isActive = true
            confirm.heightAnchor.constraint(equalToConstant: 34).isActive = true
            confirm.widthAnchor.constraint(equalToConstant: w - 40).isActive = true
            views += [wheel, confirm]
        }
        if isEvent && !atStart { views.append(label("알림을 끄지 않으면 시작할 때 한 번 더 알려 줘요", 12, .regular, Style.ink2)) }
        if !next.isEmpty {
            let sep = NSBox(); sep.boxType = .separator
            views.append(sep)
            views.append(label("다음", 12, .regular, Style.ink2))
            views += next.map { label($0.title, 13, .medium, Style.ink) }
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.setCustomSpacing(14, after: views[2])
        stack.setCustomSpacing(12, after: main)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        stack.frame = root.bounds; stack.autoresizingMask = [.width, .height]
        for v in views { v.widthAnchor.constraint(lessThanOrEqualToConstant: w - 40).isActive = true }
        main.widthAnchor.constraint(equalToConstant: w - 40).isActive = true
        main.heightAnchor.constraint(equalToConstant: 36).isActive = true
        chipRow.widthAnchor.constraint(equalToConstant: w - 40).isActive = true
        chipViews.forEach { $0.heightAnchor.constraint(equalToConstant: 28).isActive = true }
        root.addSubview(stack)
        panel.contentView = root
        panel.orderFrontRegardless()
        // 고르는 중(펼침)에는 저절로 닫지 않는다
        if !expanded { Ticker.once("할 일 알림 닫기", 60) { [weak self] _ in self?.close(next: true) } }
    }

    private func close(next: Bool) {
        panel.orderOut(nil)
        guard Self.current === self else { return }
        Self.current = nil
        if next, !Self.queue.isEmpty {
            let (n, f, v) = Self.queue.removeFirst()
            Self.current = TaskAlertPanel(n, f, v)
        }
    }
}

/// F27 둥근 버튼(강조색 = 주 동작, 옅은 바탕 = 보조). 포커스를 받지 않는다.
final class PillButton: NSButton {
    var handler: () -> Void
    private let primary: Bool, size: CGFloat
    init(_ title: String, primary: Bool, size: CGFloat = 13, _ handler: @escaping () -> Void) {
        self.handler = handler; self.primary = primary; self.size = size
        super.init(frame: .zero)
        isBordered = false; wantsLayer = true
        layer?.cornerRadius = 8
        setTitle(title); recolor()
        refusesFirstResponder = true
        target = self; action = #selector(run)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
    func setTitle(_ t: String) {
        attributedTitle = NSAttributedString(string: t, attributes: [.foregroundColor: primary ? Style.onAccent : Style.ink, .font: NSFont.systemFont(ofSize: size, weight: primary ? .semibold : .medium)])
    }
    override var intrinsicContentSize: NSSize { let s = super.intrinsicContentSize; return NSSize(width: s.width + 20, height: s.height) }
    override func viewDidChangeEffectiveAppearance() { recolor() }
    /// 여러 개 가운데 고른 것
    var picked = false { didSet { recolor(); setAccessibilityLabel(title + (picked ? ", 고름" : "")) } }
    private func recolor() {
        Style.paint(self, fill: primary ? Style.accent : Style.hover, border: picked ? Style.accentText : Style.ctl)
        layer?.borderWidth = picked ? 2 : Style.moreContrast ? 1 : 0
    }
}

/// F28 굴리는 고르기(아이폰 휠처럼): 스크롤·끌기·누르기로 고르고, 가운데 줄이 고른 값
final class WheelPicker: NSView {
    let values: [String]
    private(set) var selected: Int { didSet { if selected != oldValue { needsDisplay = true; onChange(selected) } } }
    var onChange: (Int) -> Void = { _ in }
    private var acc: CGFloat = 0, dragY: CGFloat?
    private let rowH: CGFloat = 26
    init(values: [String], selected: Int) { self.values = values; self.selected = selected; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with e: NSEvent) {
        acc += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 10)
        while abs(acc) >= rowH { step(acc > 0 ? -1 : 1); acc -= acc > 0 ? rowH : -rowH }
    }
    override func mouseDown(with e: NSEvent) { dragY = convert(e.locationInWindow, from: nil).y }
    override func mouseDragged(with e: NSEvent) {
        let y = convert(e.locationInWindow, from: nil).y
        guard let d = dragY, abs(y - d) >= rowH else { return }
        step(y > d ? 1 : -1); dragY = y
    }
    override func mouseUp(with e: NSEvent) {
        defer { dragY = nil }
        let y = convert(e.locationInWindow, from: nil).y
        guard let d = dragY, abs(y - d) < 3 else { return }
        step(Int(((bounds.midY - y) / rowH).rounded()))   // 누른 줄로
    }
    private func step(_ k: Int) { selected = min(max(selected + k, 0), values.count - 1) }
    override func draw(_ dirtyRect: NSRect) {
        let band = CGRect(x: 0, y: bounds.midY - rowH / 2, width: bounds.width, height: rowH)
        Style.hover.setFill()
        NSBezierPath(roundedRect: band, xRadius: 9, yRadius: 9).fill()
        let para = NSMutableParagraphStyle(); para.alignment = .center
        for k in -2...2 {
            let i = selected + k
            guard values.indices.contains(i) else { continue }
            let on = k == 0
            let s = NSAttributedString(string: values[i], attributes: [.font: NSFont.systemFont(ofSize: on ? 17 : 13, weight: on ? .heavy : .medium),
                                                                       .foregroundColor: on ? Style.ink : Style.ink2, .paragraphStyle: para])
            let hgt = s.size().height
            s.draw(in: CGRect(x: 0, y: bounds.midY - CGFloat(k) * rowH - hgt / 2, width: bounds.width, height: hgt))
        }
    }
}

// MARK: - 고치기

/// 할 일·일정 고치기: 줄 옆에 뜨는 작은 창(이름 · 날짜 · 시간 · 우선순위). Esc·바깥 누르기로 닫힌다
final class TaskEditor {
    static let shared = TaskEditor()
    private var panel: FloatingPanel?
    private var monitors: [Any] = []

    static func timeText(_ d: Date, hasTime: Bool) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR")
        let cal = Calendar.current
        let day = cal.isDateInToday(d) ? "오늘" : cal.isDateInTomorrow(d) ? "내일" : { f.dateFormat = "M/d(E)"; return f.string(from: d) }()
        guard hasTime else { return day }
        f.dateFormat = "a h:mm"
        return "\(day) \(f.string(from: d))"
    }

    /// 날짜 칸 글: "12월 22일"(다른 해면 연도까지)
    static func dateField(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? "M월 d일" : "yyyy년 M월 d일"
        return f.string(from: d)
    }
    enum Parsed: Equatable { case none, date(Date, hasTime: Bool), bad(String) }
    /// 날짜·시간 칸을 읽는다(순수 계산). 시간만 적으면 오늘로 본다
    static func read(date: String, time: String, now: Date, calendar: Calendar = .current) -> Parsed {
        let ds = date.trimmingCharacters(in: .whitespaces), ts = time.trimmingCharacters(in: .whitespaces)
        if ds.isEmpty, ts.isEmpty { return .none }
        var day = calendar.startOfDay(for: now)
        if !ds.isEmpty {
            let n = ds.split { !$0.isNumber }.compactMap { Int($0) }
            if ds.contains("년"), n.count == 3 {
                var c = DateComponents(); c.year = n[0]; c.month = n[1]; c.day = n[2]
                guard let d = calendar.date(from: c), calendar.component(.day, from: d) == n[2], calendar.component(.month, from: d) == n[1] else { return .bad("없는 날짜예요") }
                day = d
            } else if let d = QuickParse.parse(ds, now: now, calendar: calendar).date { day = calendar.startOfDay(for: d) }
            else { return .bad("날짜를 “12월 28일”이나 “내일”처럼 적어 주세요") }
        }
        guard !ts.isEmpty else { return .date(day, hasTime: false) }
        let n = ts.split(separator: ":").compactMap { Int($0) }
        if ts.contains(":"), n.count == 2, ts.allSatisfy({ $0.isNumber || $0 == ":" }) {
            guard (0..<24).contains(n[0]), (0..<60).contains(n[1]) else { return .bad("없는 시각이에요") }
            return .date(calendar.date(bySettingHour: n[0], minute: n[1], second: 0, of: day)!, hasTime: true)
        }
        let r = QuickParse.parse(ts, now: now, calendar: calendar)
        guard r.hasTime, let d = r.date else { return .bad("시간을 “15:00”이나 “3시”처럼 적어 주세요") }
        let c = calendar.dateComponents([.hour, .minute], from: d)
        return .date(calendar.date(bySettingHour: c.hour!, minute: c.minute!, second: 0, of: day)!, hasTime: true)
    }

    /// `row`: 줄의 화면 자리. 투데이뷰는 창 오른쪽, 모든 할 일은 줄 아래
    func edit(_ item: TaskItem, near row: CGRect, of parent: NSWindow, below: Bool) {
        close()
        let f = DateFormatter(); f.dateFormat = "H:mm"
        let dateText = item.date.map { Self.dateField($0) } ?? "", timeText = item.hasTime ? item.date.map(f.string) ?? "" : ""
        let name = FieldBox(item.title, label: "이름"), date = FieldBox(dateText, placeholder: "날짜 없음", label: "날짜"), time = FieldBox(timeText, placeholder: "시간 없음", label: "시간")
        let pri = SegmentBar(TaskPriority.allCases.map(\.title), selected: item.priority.rawValue, label: "우선순위")
        let problem = NSTextField(wrappingLabelWithString: "")
        problem.font = .systemFont(ofSize: 12); problem.textColor = Style.now; problem.isHidden = true
        problem.preferredMaxLayoutWidth = 248
        func line(_ s: String, _ v: NSView, _ h: CGFloat = 30) -> NSView {
            let l = NSTextField(labelWithString: s); l.font = .systemFont(ofSize: 13); l.textColor = Style.ink2
            l.widthAnchor.constraint(equalToConstant: 48).isActive = true
            v.widthAnchor.constraint(equalToConstant: 190).isActive = true
            v.heightAnchor.constraint(equalToConstant: h).isActive = true
            let s = NSStackView(views: [l, v]); s.spacing = 10
            return s
        }
        let save = { [weak self] in
            guard let self else { return }
            var to: (Date?, Bool) = (item.date, item.hasTime)
            if date.text != dateText || time.text != timeText {
                switch Self.read(date: date.text, time: time.text, now: Date()) {
                case .none: to = (nil, false)
                case .date(let d, let h): to = (d, h)
                case .bad(let why): problem.stringValue = why; problem.isHidden = false; self.fit(); NSSound.beep(); return
                }
            }
            let title = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let e = TaskStore.shared.update(item, title: title, date: to.0, hasTime: to.1, priority: TaskPriority(rawValue: pri.selected)) {
                problem.stringValue = e; problem.isHidden = false; self.fit(); NSSound.beep()
            } else { self.close() }
        }
        [name, date, time].forEach { $0.onEnter = save }
        let del = PillButton("지우기", primary: false, size: 12) { [weak self] in self?.close(); TaskStore.shared.deleteLater(item) }
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [del, gap, PillButton("취소", primary: false, size: 12) { [weak self] in self?.close() }, PillButton("저장", primary: true, size: 12, save)])
        buttons.spacing = 6
        buttons.widthAnchor.constraint(equalToConstant: 248).isActive = true
        buttons.arrangedSubviews.filter { $0 !== gap }.forEach { $0.heightAnchor.constraint(equalToConstant: 22).isActive = true }
        let box = NSStackView(views: [line("이름", name), line("날짜", date), line("시간", time)] + (item.isEvent ? [] : [line("우선순위", pri)]) + [problem, buttons])
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 10
        box.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        let p = FloatingPanel(size: box.fittingSize)
        p.keyable = true; p.level = .normal; p.isFloatingPanel = false; p.hasShadow = true
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let root = SolidView(frame: CGRect(origin: .zero, size: box.fittingSize), cornerRadius: 12)
        root.fill = Style.group; root.edge = Style.ctl
        box.frame = root.bounds; box.autoresizingMask = [.width, .height]
        root.addSubview(box)
        p.contentView = root
        let v = (parent.screen ?? NSScreen.main)?.visibleFrame ?? row, s = box.fittingSize
        var x = below ? row.minX + 20 : parent.frame.maxX + 8, top = below ? row.minY - 4 : row.maxY + 8
        if x + s.width > v.maxX - 8 { x = below ? v.maxX - s.width - 8 : parent.frame.minX - s.width - 8 }
        if x < v.minX + 8 { x = min(row.minX + 60, v.maxX - s.width - 8); top = row.minY - 4 }
        top = max(top, v.minY + s.height + 8)
        p.setFrame(CGRect(x: x, y: min(top, v.maxY - 8) - s.height, width: s.width, height: s.height), display: true)
        parent.addChildWindow(p, ordered: .above)
        panel = p; content = box
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(name.field); name.field.selectText(nil)
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel, e.keyCode == 53, (self.panel?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return e }
                self.close(); return nil
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let self, e.window !== self.panel { self.close() }
                return e
            },
        ].compactMap { $0 }
    }
    private weak var content: NSStackView?
    private func fit() {
        guard let p = panel, let c = content else { return }
        let s = c.fittingSize
        p.setFrame(CGRect(x: p.frame.minX, y: p.frame.maxY - s.height, width: s.width, height: s.height), display: true)
    }
    func close() {
        guard let p = panel else { return }
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        let parent = p.parent
        panel = nil
        p.orderOut(nil)
        parent?.makeKey()
    }
}

/// 여럿 중 하나 고르기(고른 칸 accent)
final class SegmentBar: Canvas {
    let titles: [String]
    var selected: Int { didSet { needsDisplay = true } }
    var onChange: (Int) -> Void = { _ in }
    init(_ titles: [String], selected: Int, label: String) {
        self.titles = titles; self.selected = selected
        super.init(frame: .zero)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func paint() {
        fill(bounds, 8, Style.hover); if Style.moreContrast { stroke(bounds, 8, Style.line) }
        let w = (bounds.width - 4) / CGFloat(titles.count)
        for (k, s) in titles.enumerated() {
            let r = CGRect(x: 2 + CGFloat(k) * w, y: 2, width: w, height: bounds.height - 4), on = k == selected
            if on { fill(r, 6, Style.accent) }
            let t = Self.text(s, 13, on ? Style.onAccent : Style.ink2, on ? .semibold : .regular)
            line(t, x: r.midX - min(t.size().width, w - 4) / 2, mid: r.midY, max: w - 4)
            hit(r, s + (on ? ", 고름" : ""), role: .radioButton) { [weak self] in self?.selected = k; self?.onChange(k) }
        }
    }
}

/// F26: 할 일을 끝내면 화면 아래 가운데에 4초 동안 "끝냈어요 · 되돌리기"
final class DoneToast {
    private static var current: FloatingPanel?
    static func text(_ title: String) -> String { "‘\(title)’ 끝냈어요" }

    static let duration: TimeInterval = 4

    static func show(_ title: String, undo: @escaping () -> Void) { show(text: "✓ " + text(title), undo: undo) }

    /// `symbol`이 있으면 글 앞에 SF Symbol 아이콘. `underCursor`면 커서 바로 아래(큰 화면에서 맨 아래 가운데는 눈에 안 띈다)
    /// `above`: 이 자리(집중 알약)와 겹치지 않게 그 위에
    static func show(text message: String, symbol: String? = nil, underCursor: Bool = false, above: CGRect? = nil, undo: (() -> Void)? = nil) {
        if above == nil, !message.isEmpty, MainWindow.shared.say(message, undo: undo) { return }   // 합친 창이 맨 앞이면 그 안에
        current?.orderOut(nil)
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium); label.textColor = Style.ink; label.lineBreakMode = .byTruncatingTail
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        var panel: FloatingPanel?
        var views: [NSView] = [label]
        if let undo {
            let back = PillButton("되돌리기", primary: false, size: 12) { undo(); panel?.orderOut(nil) }
            back.layer?.cornerRadius = 13
            back.heightAnchor.constraint(equalToConstant: 26).isActive = true
            views.append(back)
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) { let v = NSImageView(image: img); v.contentTintColor = Style.ink; views.insert(v, at: 0) }
        let stack = NSStackView(views: views); stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 8)
        let size = CGSize(width: stack.fittingSize.width, height: 38)
        let p = FloatingPanel(size: size)
        let root = SolidView(frame: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
        stack.frame = root.bounds; root.addSubview(stack)
        p.contentView = root
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let m = NSEvent.mouseLocation
        p.setFrameOrigin(underCursor
            ? CGPoint(x: min(max(m.x - size.width / 2, v.minX + 8), v.maxX - size.width - 8), y: max(m.y - size.height - 24, v.minY + 8))
            : CGPoint(x: v.midX - size.width / 2, y: max(v.minY + 40, above.map { screen.frame.intersects($0) ? $0.maxY + 12 : 0 } ?? 0)))
        p.orderFrontRegardless()
        panel = p; current = p
        Ticker.once("완료 토스트 닫기", duration) { _ in if current === p { p.orderOut(nil); current = nil } }
    }
}
