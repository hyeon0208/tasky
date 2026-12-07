import AppKit
import Carbon
import EventKit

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

/// F34 투데이뷰 v3(design 78~83) '오늘' 칸 한 줄. 순수 계산(자체 검사 대상)
struct TodayRow: Equatable {
    enum Kind: Equatable { case task, event }
    var id: String
    /// 시각 칸: "18:30" · 시각 없는 오늘 할 일 "오늘" · 하루 종일 일정 "종일"
    var time: String
    var kind: Kind
    var title: String
    var category = ""
    /// 오른쪽 작은 글: 일정 "10분 뒤"·"지금", 시각 있는 할 일 "마감"
    var note = ""
}

enum TodayList {
    /// 오늘 칸: 작업 중이 아닌 오늘 할 일·오늘 일정. 시각 없는 것이 맨 위, 그다음 시각순.
    /// `nowIndex` = "지금" 선이 들어갈 자리(그 앞은 지난 것). 어제까지 못 끝낸 할 일은 `overdue`로 따로.
    static func make(items: [TaskItem], category: (String?) -> String?, now: Date, calendar: Calendar = .current) -> (rows: [TodayRow], nowIndex: Int) {
        let start = calendar.startOfDay(for: now), end = calendar.date(byAdding: .day, value: 1, to: start)!
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "H:mm"
        let today = items.filter { i in
            guard let d = i.date, !i.done, !i.working, d < end else { return false }
            return i.isEvent ? d >= start || (!i.hasTime && d >= start) : d >= start
        }
        let untimed = today.filter { !$0.hasTime }.sorted { a, b in a.isEvent != b.isEvent ? !a.isEvent : a.title < b.title }
        let timed = today.filter(\.hasTime).sorted { $0.date! < $1.date! }
        func row(_ i: TaskItem) -> TodayRow {
            var r = TodayRow(id: i.id, time: i.hasTime ? f.string(from: i.date!) : (i.isEvent ? "종일" : "오늘"),
                             kind: i.isEvent ? .event : .task, title: i.title, category: i.isEvent ? "" : category(i.listID) ?? "")
            if i.hasTime, let d = i.date {
                if i.isEvent {
                    let m = Int((d.timeIntervalSince(now) / 60).rounded(.up))
                    r.note = m > 60 ? "" : m > 0 ? "\(PillInfo.lead(m)) 뒤" : m > -2 ? "지금" : ""
                } else { r.note = "마감" }
            }
            return r
        }
        let rows = untimed.map(row) + timed.map(row)
        let past = timed.filter { $0.date! < now.addingTimeInterval(-120) }.count
        return (rows, untimed.count + past)
    }

    /// 어제까지 못 끝낸 할 일(날짜가 오늘 전, 작업 중 아님) — 빈 상태의 "가져오기"
    static func overdue(_ items: [TaskItem], now: Date, calendar: Calendar = .current) -> [TaskItem] {
        let start = calendar.startOfDay(for: now)
        return items.filter { !$0.isEvent && !$0.done && !$0.working && ($0.date ?? .distantFuture) < start }
    }

    /// 입력 한 줄의 칩 글: "할 일 · 마감 12/5 15:00" · "일정 · 12/5 15:00" · "생활 · 큐"
    static func chip(_ r: QuickParse.Result, _ kind: EntryKind, queueCategory: String?, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = r.hasTime ? "M/d H:mm" : "M/d"
        let when = r.date.map { f.string(from: $0) } ?? ""
        switch kind {
        case .deadline: return "할 일 · 마감 \(when)"
        case .event: return "일정 · \(when)"
        case .queue: return (queueCategory ?? "할 일") + " · 큐"
        }
    }
}

/// 투데이뷰(design 78~83, 옛 이름 오늘 카드): 머리줄(날짜·끝낸 일·새 할 일 배지) / 작업 중 줄(⌘1~N 완료) / 오늘 시간순("지금" 선) / 입력 한 칸(여러 줄, 줄 끝 분류 칩).
/// 상태: 적는 중 · 새 할 일 · 빈 상태 · 다 끝냄 · 권한 없음. 입력칸은 열려 있는 동안 그대로 두고 위 칸만 다시 만든다(한글 조합이 끊기지 않게).
final class TodayCard: NSObject {
    static let shared = TodayCard()
    private var panel: FloatingPanel?
    private var monitors: [Any] = []
    private let entry = EntryBox()
    private var stack = NSStackView()
    /// 지금 펫 몸 위치(펫을 옮기면 카드도 자식 창으로 따라가고, 다시 그릴 때 이 값으로 자리를 잡는다)
    private var anchor: () -> CGRect = { .zero }
    private var visible: CGRect = .zero
    /// 꺼내 둔 곰: 아래에(메뉴 막대와 겹치지 않게). 붙은 알약: 화면 안쪽 방향
    private var below = false
    private var problem: String?
    /// '새 할 일' 배지를 눌러 펼쳤는지
    private var triageOpen = false
    var onOpenSettings: () -> Void = {}
    /// 다 끝냄 상태에 보일 캐릭터 그림(여는 펫이 정한다)
    var mascot: NSImage?
    var isOpen: Bool { panel != nil }
    static let width: CGFloat = 400
    static let inner: CGFloat = width - 32

    func toggle(near anchor: @escaping () -> CGRect, in v: CGRect, below: Bool, parent: NSWindow?) {
        isOpen ? close() : open(near: anchor, in: v, below: below, parent: parent)
    }
    var onClose: () -> Void = {}

    /// F34: 자리마다 여는 자리를 정하는 계산(nil이면 예전 규칙)
    private var placer: ((CGSize) -> CGRect?)?

    func open(near anchor: @escaping () -> CGRect, in v: CGRect, below: Bool, parent: NSWindow?, growFrom: CGRect? = nil,
              placer: ((CGSize) -> CGRect?)? = nil) {
        close()
        self.placer = placer
        self.anchor = anchor; visible = v; self.below = below; problem = nil; triageOpen = false
        let p = FloatingPanel(size: CGSize(width: Self.width, height: 200))
        p.appearance = Theme.current.appearance   // F34: 어두운·밝은 테마
        p.keyable = true   // 입력칸을 누르면 바로 칠 수 있게(앱을 앞으로 가져오지는 않음)
        p.hasShadow = true
        panel = p
        entry.text = ""
        entry.onChange = { [weak self] wasEmpty in
            guard let self else { return }
            if wasEmpty != self.entry.isEmpty { self.rebuild() } else { self.relayout() }
        }
        entry.onSubmit = { [weak self] in self?.submit() }
        rebuild()
        p.orderFrontRegardless()   // 열기만 해서는 키 창이 되지 않는다(다른 앱에서 치던 글을 가로채지 않게). ⌘1~N은 단축키로
        parent?.addChildWindow(p, ordered: .above)   // 펫을 들고 옮기면 같이 움직인다
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                if e.keyCode == 53 {   // Esc: 적던 글이 있으면 비우기, 없으면 닫기
                    if !self.entry.isEmpty { self.entry.text = ""; self.rebuild() } else { self.close() }
                    return nil
                }
                return e
            },
        ].compactMap { $0 }
        setDoneKeys(true)
        TaskStore.shared.reload()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changedNote, object: nil)
    }

    func close() {
        defer { if panel == nil, closing { closing = false; onClose(); onClose = {} } }
        closing = panel != nil
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        if panel != nil { setDoneKeys(false) }
        NotificationCenter.default.removeObserver(self, name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.removeObserver(self, name: Theme.changedNote, object: nil)
        panel?.orderOut(nil); panel = nil
    }

    /// 열려 있는 동안만 ⌘1~8 = 작업 중 N번째 끝내기(권한 없는 Carbon 단축키, 닫으면 바로 푼다. 알약 펼침과 같은 방식)
    private func setDoneKeys(_ on: Bool) {
        for k in 0..<TaskQueue.limit { HotKey.shared.remove(id: 320 + UInt32(k)) }
        guard on else { return }
        let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8]
        for k in 0..<codes.count {
            _ = HotKey.shared.add(id: 320 + UInt32(k), keyCode: UInt32(codes[k]), modifiers: UInt32(cmdKey)) {
                let w = TaskStore.shared.working
                if k < w.count { TaskStore.shared.complete(w[k]) } else { NSSound.beep() }
            }
        }
    }

    /// F34 할 일 적기: 열린 카드의 입력에 바로 커서(키 창이 되지만 앱을 앞으로 가져오지는 않음)
    func focusInput() {
        guard let panel, entry.isEnabled else { return }
        panel.makeKey()
        panel.makeFirstResponder(entry.textView)
    }

    @objc private func changed() { if panel != nil { rebuild() } }
    @objc private func themeChanged() {
        guard let panel else { return }
        panel.appearance = Theme.current.appearance
        glass?.theme = .current
        rebuild()
    }

    // MARK: 그리기

    private func rebuild() {
        guard let p = panel else { return }
        let now = Date()
        let store = TaskStore.shared
        store.syncWorkingSince(now: now)
        var top: [NSView] = []
        let typing = !entry.isEmpty

        // 머리줄
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 E"
        let sample = Self.sample(now: now)   // 개발 확인용(TASKY_SAMPLE_TODAY=1)
        let items = sample?.items ?? store.items
        let doneCount = sample?.done ?? TaskLogic.doneToday(store.doneItems, now: now).count
        let access = sample == nil ? store.reminderAccess : .ok
        let newItems = sample?.new ?? (access == .ok && !store.categoryIDs.isEmpty ? store.newItems : [])
        let head = CardHeader(date: f.string(from: now), done: access == .ok ? doneCount : nil, badge: newItems.isEmpty ? nil : newItems.count) { [weak self] in
            guard let self else { return }
            self.triageOpen.toggle(); self.rebuild()
        }
        top.append(head)

        // 권한 없음·꺼짐(83)
        if !TaskStore.anyOn, sample == nil {
            top.append(NoticeBox(title: "할 일·일정이 꺼져 있어요", body: "설정에서 켜면 미리 알림·캘린더를 바로 불러와요.",
                                 buttons: [("설정 열기", true, { [weak self] in self?.close(); self?.onOpenSettings() })]))
            entry.isEnabled = false; entry.placeholder = "켜면 적을 수 있어요"
            return finish(p, top, hint: nil)
        }
        if sample == nil, TaskStore.remindersOn, access == .denied || access == .notAsked {
            let ask: (String, Bool, () -> Void) = access == .notAsked
                ? ("권한 허용", true, { [weak self] in TaskStore.shared.setEnabled(.reminder, true) { self?.rebuild() } })
                : ("시스템 설정 열기", true, { TaskStore.openPermission(.reminder) })
            top.append(NoticeBox(title: "미리 알림에 접근할 수 없어요", body: "권한을 켜면 할 일을 바로 불러옵니다.",
                                 buttons: [ask, ("다시 시도", false, { [weak self] in TaskStore.shared.start(); self?.rebuild() })]))
            entry.isEnabled = false; entry.placeholder = "권한을 켜면 적을 수 있어요"
            return finish(p, top, hint: nil)
        }
        entry.isEnabled = true
        entry.placeholder = "할 일 적기… \"3시까지\"는 마감, \"3시\"는 일정"

        // 새 할 일(80): 배지를 누르면 맨 위에 펼침
        if triageOpen, !newItems.isEmpty, !typing {
            top.append(SectionHead("아이폰·Siri로 추가됨 · 카테고리를 골라 주세요", ""))
            let cats = store.categories
            let pick = cats.first { $0.title == "아이디어" } ?? cats.first
            for item in newItems.prefix(6) {
                top.append(TriageRow(item: item, recommended: pick, all: cats, width: Self.inner))
            }
        }

        // 작업 중
        let working = items.filter(\.working)
        let since = sample.map { s in Dictionary(uniqueKeysWithValues: working.enumerated().map { ($1.id, now.addingTimeInterval(Double(-25 - $0 * 40) * 60)) }) } ?? store.workingSince
        let overdue = TodayList.overdue(items, now: now)
        top.append(SectionHead("작업 중 \(working.count)", working.isEmpty ? "" : working.count == 1 ? "⌘1 완료" : "⌘1~\(min(working.count, 9)) 완료"))
        for (k, w) in working.prefix(TaskQueue.limit).enumerated() {
            var r = TodayRow(id: w.id, time: PillInfo.elapsed(since[w.id], now: now), kind: .task, title: w.title, category: (sample == nil ? store.categoryName(w.listID) : w.listID) ?? "")
            r.note = "⌘\(k + 1)"
            top.append(TaskRowView(r, item: w, working: true, width: Self.inner))
        }
        if !overdue.isEmpty {   // 81: 어제 못 끝낸 일 가져오기 = 작업 중으로
            top.append(ActionLine(text: "어제 못 끝낸 일 \(overdue.count)개 있어요", button: "가져오기", width: Self.inner) {
                var err: String?
                for i in overdue where err == nil { err = TaskStore.shared.setWorking(i, true) }
                if let err { TodayCard.shared.problem = err; NSSound.beep(); TodayCard.shared.rebuild() }
            })
        } else if working.isEmpty, !typing {
            top.append(ActionLine(text: "작업 중인 일이 없어요. 오늘 할 일을 오른쪽 클릭해 꺼내요", button: nil, width: Self.inner, action: {}))
        }

        // 다 끝냄(82)
        let list = TodayList.make(items: items, category: { sample == nil ? store.categoryName($0) : $0 }, now: now)
        let tasksLeft = list.rows.contains { $0.kind == .task }
        if !typing, working.isEmpty, overdue.isEmpty, !tasksLeft, doneCount > 0 {
            top.removeLast()   // "작업 중인 일이 없어요" 대신
            top.append(DoneBanner(image: mascot ?? Bundle.module.image(forResource: "bear-happy"), title: "오늘 할 일을 다 끝냈어요", sub: "끝낸 일 \(doneCount)", width: Self.inner))
        }

        // 오늘 시간순(적는 동안은 접음)
        if !typing {
            top.append(SectionHead("오늘", "시간순"))
            if list.rows.isEmpty {
                top.append(ActionLine(text: TaskStore.eventsOn ? "오늘 남은 일정·할 일이 없어요" : "오늘 할 일이 없어요", button: nil, width: Self.inner, action: {}))
            }
            let tf = DateFormatter(); tf.dateFormat = "H:mm"
            for (k, r) in list.rows.enumerated() {
                if k == list.nowIndex { top.append(NowLine(time: tf.string(from: now), width: Self.inner)) }
                guard let item = items.first(where: { $0.id == r.id }) else { continue }
                top.append(TaskRowView(r, item: item, working: false, width: Self.inner))
            }
            if list.nowIndex >= list.rows.count, !list.rows.isEmpty { top.append(NowLine(time: tf.string(from: now), width: Self.inner)) }
        }
        finish(p, top, hint: typing ? ("칩 Tab = 할 일 ↔ 일정", "⌘↩ 넣기 · Esc 비우기") : nil)
    }

    /// 개발 확인용 예시(디자인 78과 같은 내용). `TASKY_SAMPLE_TODAY=1`일 때만, 실제 미리 알림은 읽거나 쓰지 않는다
    private static func sample(now: Date) -> (items: [TaskItem], new: [TaskItem], done: Int)? {
        guard let mode = ProcessInfo.processInfo.environment["TASKY_SAMPLE_TODAY"] else { return nil }
        let day = Calendar.current.startOfDay(for: now)
        func t(_ id: String, _ list: String?, h: Double? = nil, timed: Bool = true, w: Bool = false) -> TaskItem {
            TaskItem(id: id, title: id, date: h.map { day.addingTimeInterval($0 * 3600) }, hasTime: timed, isEvent: false, listID: list, working: w)
        }
        func e(_ id: String, _ m: Double) -> TaskItem { TaskItem(id: id, title: id, date: now.addingTimeInterval(m * 60), hasTime: true, isEvent: true) }
        if mode == "done" { return ([e("디자인 리뷰", 10)], [], 6) }
        if mode == "empty" { return ([e("디자인 리뷰", 10), t("어제 보고서", "일", h: -10), t("어제 메일", "일", h: -20)], [], 0) }
        let working = [t("디자인 시안 정리", "개발", w: true), t("견적서 작성", "일", w: true), t("SwiftUI 강의 3강", "공부", w: true),
                       t("블로그 글 초안", "개발", w: true), t("이사 업체 알아보기", "생활", w: true)]
        let today = [t("은행 들르기", "생활", h: 0, timed: false), e("아침 회의", -300), e("디자인 리뷰", 10), t("회고 메모 보내기", "일", h: 20), e("운동", 160)]
        return (working + today, mode == "new" ? [t("우유 사기", nil), t("견적서 회신", nil)] : [], 3)
    }

    private func finish(_ p: FloatingPanel, _ top: [NSView], hint: (String, String)?) {
        if p.contentView !== root { buildRoot(in: p) }
        topStack.setViews(top, in: .leading)
        entry.queueCategory = { () -> String? in
            let cats = TaskStore.shared.categories
            return (cats.first { $0.title == "아이디어" } ?? cats.first)?.title
        }()
        entry.refresh()
        var bottom: [NSView] = []
        if let hint { bottom.append(SectionHead(hint.0, hint.1)) }
        if let problem {
            let l = NSTextField(wrappingLabelWithString: problem)
            l.font = .systemFont(ofSize: 12); l.textColor = .systemRed; l.preferredMaxLayoutWidth = Self.inner
            bottom.append(l)
        }
        bottomStack.setViews(bottom, in: .leading)
        bottomStack.isHidden = bottom.isEmpty
        relayout()
    }

    private func relayout() {
        guard let p = panel else { return }
        let size = CGSize(width: Self.width, height: ceil(stack.fittingSize.height))
        p.setFrame(place(size), display: true)
    }

    private let root = NSView()
    private var glass: LiquidGlassView?
    private let topStack = NSStackView(), bottomStack = NSStackView()

    /// 창마다 한 번: 유리 배경 + [위 칸, 입력, 아래 줄]
    private func buildRoot(in p: FloatingPanel) {
        root.subviews.forEach { $0.removeFromSuperview() }
        root.frame = CGRect(origin: .zero, size: p.frame.size)
        for s in [topStack, bottomStack] { s.orientation = .vertical; s.alignment = .leading; s.spacing = 2 }
        bottomStack.spacing = 6
        stack = NSStackView(views: [topStack, entry, bottomStack])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let g = LiquidGlassView(frame: root.bounds, cornerRadius: 26, theme: .current)
        g.autoresizingMask = [.width, .height]
        glass = g
        stack.autoresizingMask = [.width, .height]
        stack.frame = root.bounds
        root.addSubview(g)
        root.addSubview(stack)
        p.contentView = root
    }

    /// 펫 옆(화면 안쪽 방향), 화면 밖으로 나가지 않게
    private var closing = false

    private func place(_ size: CGSize) -> CGRect {
        if let r = placer?(size) { return r }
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

    /// ⌘↩: 줄마다 하나씩 넣는다. 실패한 줄은 남겨 둔다
    private func submit() {
        guard panel != nil else { return }
        let store = TaskStore.shared
        let cats = store.categories
        let queueList = cats.first { $0.title == "아이디어" } ?? cats.first
        var failed: [String] = []
        problem = nil
        for line in entry.lines {
            let (r, kind) = entry.parsed(line)
            let err: String?
            switch kind {
            case .event: err = store.add(title: r.title, date: r.date, hasTime: r.hasTime, asEvent: store.canAddEvent)
            case .deadline: err = store.add(title: r.title, date: r.date, hasTime: r.hasTime, asEvent: false)
            case .queue: err = store.add(title: r.title, date: nil, hasTime: false, asEvent: false, list: queueList)
            }
            if let err { failed.append(line); problem = problem ?? err }
        }
        if !failed.isEmpty { NSSound.beep() }
        entry.text = failed.joined(separator: "\n")
        rebuild()
        panel?.makeFirstResponder(entry.textView)
    }
}

// MARK: - 투데이뷰 조각

private enum Ink {
    static var main: NSColor { Theme.current.ink }
    static var muted: NSColor { Theme.current.ink.withAlphaComponent(0.6) }
    static var faint: NSColor { Theme.current.ink.withAlphaComponent(0.1) }
    static var raised: NSColor { Theme.current == .dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 1, alpha: 0.38) }
    static let event = NSColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1)
    static let now = NSColor(srgbRed: 0xEF / 255.0, green: 0x44 / 255.0, blue: 0x44 / 255.0, alpha: 1)
    static func text(_ s: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        let font: NSFont = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }
}

/// 고정 크기로 직접 그리는 조각
private class Piece: NSView {
    init(width: CGFloat, height: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { false }
}

private final class CardHeader: Piece {
    let date: String, done: Int?, badge: Int?, onBadge: () -> Void
    private var badgeRect = CGRect.null
    init(date: String, done: Int?, badge: Int?, onBadge: @escaping () -> Void) {
        self.date = date; self.done = done; self.badge = badge; self.onBadge = onBadge
        super.init(width: TodayCard.inner, height: 26)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let t = Ink.text("오늘", 15, Ink.main, .bold), ts = t.size()
        t.draw(at: CGPoint(x: 4, y: (bounds.height - ts.height) / 2))
        let d = Ink.text(date, 13, Ink.muted), ds = d.size()
        d.draw(at: CGPoint(x: 4 + ts.width + 8, y: (bounds.height - ds.height) / 2))
        var x = bounds.maxX - 4
        if let done {
            let s = Ink.text("끝낸 일 \(done)", 13, Ink.muted), sz = s.size()
            x -= sz.width
            s.draw(at: CGPoint(x: x, y: (bounds.height - sz.height) / 2))
            x -= 10
        }
        if let badge {   // "새 할 일 N" 검은 알약(밝은 테마) / 흰 알약(어두운 테마)
            let fg: NSColor = Theme.current == .dark ? .black : .white
            let s = Ink.text("새 할 일 \(badge)", 11, fg, .bold), sz = s.size()
            badgeRect = CGRect(x: x - sz.width - 16, y: (bounds.height - 20) / 2, width: sz.width + 16, height: 20)
            Ink.main.setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 10, yRadius: 10).fill()
            s.draw(at: CGPoint(x: badgeRect.minX + 8, y: badgeRect.midY - sz.height / 2))
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        if badgeRect.contains(convert(event.locationInWindow, from: nil)) { onBadge() }
    }
    override func resetCursorRects() { if !badgeRect.isNull { addCursorRect(badgeRect, cursor: .pointingHand) } }
}

private final class SectionHead: Piece {
    let left: String, right: String
    init(_ left: String, _ right: String) {
        self.left = left; self.right = right
        super.init(width: TodayCard.inner, height: 24)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let l = Ink.text(left, 11, Ink.muted), r = Ink.text(right, 11, Ink.muted)
        l.draw(in: CGRect(x: 6, y: 2, width: bounds.width - r.size().width - 20, height: 16))
        r.draw(at: CGPoint(x: bounds.maxX - 6 - r.size().width, y: 2))
    }
}

/// "18:20 지금" 빨간 선
private final class NowLine: Piece {
    let time: String
    init(time: String, width: CGFloat) { self.time = time; super.init(width: width, height: 16) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let s = Ink.text("\(time) 지금", 11, Ink.now, .semibold), sz = s.size()
        s.draw(at: CGPoint(x: 8, y: (bounds.height - sz.height) / 2))
        Ink.now.setFill()
        NSBezierPath(roundedRect: CGRect(x: 8 + sz.width + 6, y: bounds.midY - 0.75, width: bounds.width - sz.width - 22, height: 1.5), xRadius: 0.75, yRadius: 0.75).fill()
    }
}

/// 할 일·일정 한 줄: 시각 칸 + 표시(네모 = 할 일, 주황 원 = 일정) + 제목 + 카테고리 + 오른쪽 글.
/// 네모를 누르면 완료, 일정을 누르면 고치기, 커서를 올리면 휴지통, 오른쪽 클릭 = 작업 중 꺼내기·내려놓기·지우기
private final class TaskRowView: Piece {
    let row: TodayRow, item: TaskItem, working: Bool
    private var hover = false, checked = false, onTrash = false
    private var canEdit: Bool { item.ref?.calendar.allowsContentModifications == true }
    init(_ row: TodayRow, item: TaskItem, working: Bool, width: CGFloat) {
        self.row = row; self.item = item; self.working = working
        super.init(width: width, height: 30)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var markRect: CGRect { CGRect(x: 58, y: bounds.midY - 7, width: 14, height: 14) }
    private var trashRect: CGRect { CGRect(x: bounds.maxX - 28, y: bounds.midY - 9, width: 20, height: 18) }

    override func draw(_ dirtyRect: NSRect) {
        if working || hover {
            (working ? Ink.raised : Ink.faint).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
        let tm = Ink.text(row.time, 12, Ink.muted, mono: true)
        tm.draw(in: CGRect(x: 8, y: bounds.midY - 8, width: 46, height: 16))
        let m = markRect
        if row.kind == .event {
            Ink.event.setFill(); NSBezierPath(ovalIn: m).fill()
        } else if checked {
            Ink.main.setFill(); NSBezierPath(roundedRect: m, xRadius: 4, yRadius: 4).fill()
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: m.minX + 3.5, y: m.midY)); tick.line(to: CGPoint(x: m.minX + 6, y: m.minY + 4)); tick.line(to: CGPoint(x: m.maxX - 3, y: m.maxY - 3.5))
            tick.lineWidth = 1.8; tick.lineCapStyle = .round
            (Theme.current == .dark ? NSColor.black : .white).setStroke(); tick.stroke()
        } else {
            let p = NSBezierPath(roundedRect: m.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
            p.lineWidth = 1.5; Ink.main.withAlphaComponent(0.4).setStroke(); p.stroke()
        }
        let rightText = hover && canEdit ? "" : row.note
        let note = Ink.text(rightText, 11, Ink.muted), ns = note.size()
        let rightEdge = bounds.maxX - 10 - (hover && canEdit ? 24 : ns.width + (ns.width > 0 ? 8 : 0))
        var x: CGFloat = 86
        let catW: CGFloat = row.category.isEmpty ? 0 : Ink.text(row.category, 10, Ink.muted).size().width + 12 + 6
        let title = Ink.text(row.title, 13, Ink.main.withAlphaComponent(checked ? 0.4 : 1))
        let tw = min(title.size().width, rightEdge - x - catW)
        title.draw(in: CGRect(x: x, y: bounds.midY - 9, width: max(0, tw), height: 18))
        x += tw + 6
        if !row.category.isEmpty {
            let c = Ink.text(row.category, 10, Ink.muted), cs = c.size()
            let r = CGRect(x: x, y: bounds.midY - 8, width: cs.width + 12, height: 16)
            Ink.faint.setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            c.draw(at: CGPoint(x: r.minX + 6, y: r.midY - cs.height / 2))
        }
        if hover && canEdit {
            if let img = NSImage(systemSymbolName: "trash", accessibilityDescription: "지우기")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [onTrash ? .systemRed : Ink.muted]))) {
                let s = img.size
                img.draw(in: CGRect(x: trashRect.midX - s.width / 2, y: trashRect.midY - s.height / 2, width: s.width, height: s.height))
            }
        } else {
            note.draw(at: CGPoint(x: bounds.maxX - 10 - ns.width, y: bounds.midY - ns.height / 2))
        }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; onTrash = false; needsDisplay = true }
    override func mouseMoved(with event: NSEvent) {
        let t = trashRect.contains(convert(event.locationInWindow, from: nil))
        if t != onTrash { onTrash = t; needsDisplay = true }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        if hover, canEdit, trashRect.contains(p) { TaskStore.shared.deleteLater(item); return }
        if row.kind == .task, p.x < markRect.maxX + 8, p.x > markRect.minX - 10 {
            guard !checked else { return }
            checked = true; needsDisplay = true
            let item = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { TaskStore.shared.complete(item) }
            return
        }
        if row.kind == .event {
            guard canEdit else { NSSound.beep(); return }
            TaskWindow.shared.edit(item, from: self)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard row.kind == .task, canEdit else { return nil }
        let m = NSMenu()
        let item = item
        m.addItem(ClosureMenuItem(working ? "작업 중 내려놓기" : "작업 중으로 꺼내기") {
            if let e = TaskStore.shared.setWorking(item, !item.working) { DoneToast.show(text: e) }
        })
        m.addItem(ClosureMenuItem("지우기") { TaskStore.shared.deleteLater(item) })
        return m
    }
    override func resetCursorRects() { if row.kind == .task { addCursorRect(markRect.insetBy(dx: -8, dy: -6), cursor: .pointingHand) } }
}

/// 새 할 일 한 줄: 네모 + 제목 + 추천 카테고리 칩(검정, 누르면 그 목록으로) + "다른 목록 ▾"
private final class TriageRow: Piece {
    let item: TaskItem, recommended: EKCalendar?, all: [EKCalendar]
    private var pickRect = CGRect.null, moreRect = CGRect.null
    init(item: TaskItem, recommended: EKCalendar?, all: [EKCalendar], width: CGFloat) {
        self.item = item; self.recommended = recommended; self.all = all
        super.init(width: width, height: 30)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Ink.raised.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let m = CGRect(x: 58, y: bounds.midY - 7, width: 14, height: 14)
        let p = NSBezierPath(roundedRect: m.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
        p.lineWidth = 1.5; Ink.main.withAlphaComponent(0.4).setStroke(); p.stroke()
        var x = bounds.maxX - 8
        let more = Ink.text("다른 목록 ▾", 11, Ink.muted), ms = more.size()
        moreRect = CGRect(x: x - ms.width - 14, y: bounds.midY - 9, width: ms.width + 14, height: 18)
        Ink.faint.setFill(); NSBezierPath(roundedRect: moreRect, xRadius: 9, yRadius: 9).fill()
        more.draw(at: CGPoint(x: moreRect.minX + 7, y: moreRect.midY - ms.height / 2))
        x = moreRect.minX - 6
        if let r = recommended {
            let fg: NSColor = Theme.current == .dark ? .black : .white
            let s = Ink.text(r.title, 11, fg, .bold), sz = s.size()
            pickRect = CGRect(x: x - sz.width - 14, y: bounds.midY - 9, width: sz.width + 14, height: 18)
            Ink.main.setFill(); NSBezierPath(roundedRect: pickRect, xRadius: 9, yRadius: 9).fill()
            s.draw(at: CGPoint(x: pickRect.minX + 7, y: pickRect.midY - sz.height / 2))
            x = pickRect.minX - 8
        }
        Ink.text(item.title, 13, Ink.main).draw(in: CGRect(x: 86, y: bounds.midY - 9, width: max(0, x - 86), height: 18))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if pickRect.contains(p), let r = recommended { move(r); return }
        if moreRect.contains(p) {
            let m = NSMenu()
            for c in all { m.addItem(ClosureMenuItem(c.title) { [weak self] in self?.move(c) }) }
            m.popUp(positioning: nil, at: CGPoint(x: moreRect.minX, y: moreRect.minY), in: self)
            return
        }
        if p.x > 48, p.x < 80 { TaskStore.shared.complete(item) }
    }
    private func move(_ c: EKCalendar) { if let e = TaskStore.shared.move(item, to: c) { DoneToast.show(text: e) } }
}

/// 흐린 한 줄 + (있으면) 오른쪽 검은 단추. 빈 상태 "어제 못 끝낸 일 N개 · 가져오기"
private final class ActionLine: Piece {
    let text: String, button: String?, action: () -> Void
    private var buttonRect = CGRect.null
    init(text: String, button: String?, width: CGFloat, action: @escaping () -> Void) {
        self.text = text; self.button = button; self.action = action
        super.init(width: width, height: 34)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        var right = bounds.maxX - 8
        if let button {
            let fg: NSColor = Theme.current == .dark ? .black : .white
            let s = Ink.text(button, 12, fg, .semibold), sz = s.size()
            buttonRect = CGRect(x: right - sz.width - 20, y: bounds.midY - 12, width: sz.width + 20, height: 24)
            Ink.main.setFill(); NSBezierPath(roundedRect: buttonRect, xRadius: 8, yRadius: 8).fill()
            s.draw(at: CGPoint(x: buttonRect.minX + 10, y: buttonRect.midY - sz.height / 2))
            right = buttonRect.minX - 8
        }
        Ink.text(text, 13, Ink.muted).draw(in: CGRect(x: 8, y: bounds.midY - 9, width: right - 8, height: 18))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { if buttonRect.contains(convert(event.locationInWindow, from: nil)) { action() } }
    override func resetCursorRects() { if !buttonRect.isNull { addCursorRect(buttonRect, cursor: .pointingHand) } }
}

/// 다 끝냄(82): 캐릭터 + "오늘 할 일을 다 끝냈어요" + 한 줄
private final class DoneBanner: Piece {
    let image: NSImage?, title: String, sub: String
    init(image: NSImage?, title: String, sub: String, width: CGFloat) {
        self.image = image; self.title = title; self.sub = sub
        super.init(width: width, height: 64)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .none   // 픽셀 그림은 뭉개지 않게
        image?.draw(in: CGRect(x: 14, y: 4, width: 56, height: 56))
        Ink.text(title, 14, Ink.main, .bold).draw(at: CGPoint(x: 86, y: 33))
        Ink.text(sub, 12, Ink.muted).draw(at: CGPoint(x: 86, y: 14))
    }
}

/// 권한 없음·꺼짐(83): 제목 + 설명 + 단추들(첫 단추 검정)
private final class NoticeBox: NSView {
    init(title: String, body: String, buttons: [(String, Bool, () -> Void)]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = Ink.raised.cgColor
        let t = NSTextField(labelWithAttributedString: Ink.text(title, 13, Ink.main, .bold))
        let b = NSTextField(wrappingLabelWithString: body); b.font = .systemFont(ofSize: 12); b.textColor = Ink.muted
        let row = NSStackView(views: buttons.map { name, primary, run in
            let btn = ClosureButton(name) { run() }
            btn.bezelStyle = .rounded
            if primary { btn.keyEquivalent = "\r" }
            return btn
        })
        row.spacing = 8
        let s = NSStackView(views: [t, b, row])
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 6
        s.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor), s.trailingAnchor.constraint(equalTo: trailingAnchor),
            s.topAnchor.constraint(equalTo: topAnchor), s.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: TodayCard.inner),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// 입력 한 칸(여러 줄): 줄마다 할 일 하나. 줄 끝에 분류 칩(Tab = 지금 줄 할 일 ↔ 일정), ⌘↩ 넣기
final class EntryBox: NSView, NSTextViewDelegate {
    let textView = EntryTextView()
    private var chips: [NSTextField] = []
    var onChange: (_ wasEmpty: Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    var queueCategory: String?
    /// Tab으로 바꾼 줄(줄 글 → 종류)
    private var overrides: [String: EntryKind] = [:]
    private var height: NSLayoutConstraint!
    var placeholder = "" { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { textView.isEditable = isEnabled; needsDisplay = true } }

    var text: String {
        get { textView.string }
        set { textView.string = newValue; overrides = overrides.filter { newValue.contains($0.key) }; refresh() }
    }
    var isEmpty: Bool { textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var lines: [String] { textView.string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    func parsed(_ line: String) -> (QuickParse.Result, EntryKind) {
        let (r, k) = TaskQueue.classify(line)
        return (r, overrides[line] ?? k)
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: TodayCard.inner, height: 44))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: TodayCard.inner).isActive = true
        height = heightAnchor.constraint(equalToConstant: 44)
        height.isActive = true
        wantsLayer = true
        layer?.cornerRadius = 14
        textView.drawsBackground = false
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 8, height: 12)
        textView.textContainer?.lineFragmentPadding = 4
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.delegate = self
        textView.owner = self
        textView.frame = bounds
        textView.autoresizingMask = [.width, .height]
        addSubview(textView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        layer?.backgroundColor = (Theme.current == .dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 1, alpha: 0.38)).cgColor
        textView.textColor = Theme.current.ink
        textView.insertionPointColor = Theme.current.ink
        if textView.string.isEmpty, !textView.hasMarkedText() {
            Ink.text(placeholder, 14, Theme.current.ink.withAlphaComponent(isEnabled ? 0.4 : 0.3)).draw(at: CGPoint(x: 12, y: bounds.maxY - 12 - 17))
        }
    }

    func textDidChange(_ notification: Notification) {
        let was = lastEmpty
        refresh()
        onChange(was)
    }
    private var lastEmpty = true

    /// 높이·칩 다시 맞추기
    func refresh() {
        lastEmpty = isEmpty
        needsDisplay = true
        chips.forEach { $0.removeFromSuperview() }; chips = []
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let h = max(44, ceil(used.height) + 24)
        if height.constant != h { height.constant = h }
        let ns = textView.string as NSString
        var start = 0
        while start <= ns.length {
            let lr = ns.lineRange(for: NSRange(location: min(start, ns.length), length: 0))
            let raw = ns.substring(with: lr).trimmingCharacters(in: .newlines)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty {
                let (r, k) = parsed(line)
                let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: lr.location, length: (raw as NSString).length), actualCharacterRange: nil)
                let last = lm.boundingRect(forGlyphRange: NSRange(location: max(glyphs.location, NSMaxRange(glyphs) - 1), length: 1), in: tc)
                let chip = NSTextField(labelWithAttributedString: Ink.text(TodayList.chip(r, k, queueCategory: queueCategory), 11,
                                                                           k == .queue ? Theme.current.ink.withAlphaComponent(0.7) : (Theme.current == .dark ? .black : .white), .semibold))
                chip.wantsLayer = true
                chip.layer?.cornerRadius = 8
                chip.layer?.backgroundColor = (k == .queue ? Theme.current.ink.withAlphaComponent(0.12) : Theme.current.ink).cgColor
                chip.alignment = .center
                let w = ceil(chip.fittingSize.width) + 14
                let origin = textView.textContainerOrigin
                // 텍스트 뷰는 뒤집힌 좌표: 줄 끝 오른쪽, 넘치면 오른쪽 끝
                let x = min(origin.x + last.maxX + 8, bounds.width - w - 6)
                let yFlipped = origin.y + last.midY
                chip.frame = CGRect(x: x, y: bounds.height - yFlipped - 9, width: w, height: 18)
                addSubview(chip)
                chips.append(chip)
            }
            if NSMaxRange(lr) >= ns.length { break }
            start = NSMaxRange(lr)
        }
    }

    /// Tab = 지금 줄 할 일 ↔ 일정
    func toggleCurrentLine() {
        let ns = textView.string as NSString
        let lr = ns.lineRange(for: NSRange(location: min(textView.selectedRange().location, ns.length), length: 0))
        let line = ns.substring(with: lr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let (_, k) = parsed(line)
        guard k != .queue else { NSSound.beep(); return }
        overrides[line] = k.toggled
        refresh()
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertTab(_:)) { toggleCurrentLine(); return true }
        return false
    }
}

final class EntryTextView: NSTextView {
    weak var owner: EntryBox?
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.command), !hasMarkedText() { owner?.onSubmit(); return }
        super.keyDown(with: event)
    }
}
