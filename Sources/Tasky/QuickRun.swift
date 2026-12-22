import AppKit
import Carbon.HIToolbox

// 기능 찾기(⌘⇧P). 아무것도 안 치면 모든 기능, 치면 기능·할 일·복사한 기록을 찾거나 새로 적는다. ↩ 고른 것, ⌘↩ 두 번째.

struct QuickCandidate: Equatable {
    enum Kind: Equatable {
        case add(title: String, date: Date?, hasTime: Bool, event: Bool)
        case command(String)      // Actions의 id
        case task(String, isEvent: Bool)   // TaskItem.id
        case clip(Int)            // 클립보드 기록 순서
    }
    var kind: Kind
    var title: String
    var detail: String
    var symbol: String
    /// 오른쪽 글(단축키)
    var key = ""
}

enum QuickRun {
    private static func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "") }

    /// 후보 계산(순수, 자체 검사 대상)
    static func candidates(_ text: String, tasks: [TaskItem], clips: [String], now: Date = Date(), calendar: Calendar = .current) -> [QuickCandidate] {
        let q = norm(text)
        func cmd(_ f: Feature) -> QuickCandidate { QuickCandidate(kind: .command(f.id), title: f.title, detail: f.sub, symbol: f.symbol, key: Actions.key(f.id)) }
        guard !q.isEmpty else { return Actions.all.map(cmd) }
        var out: [QuickCandidate] = []
        let (parsed, kind) = TaskQueue.classify(text, now: now, calendar: calendar)
        if let d = parsed.date {
            out.append(QuickCandidate(kind: .add(title: parsed.title, date: d, hasTime: parsed.hasTime, event: parsed.hasTime && kind == .event), title: parsed.title, detail: "", symbol: "calendar.badge.plus"))
        }
        // 이름이 맞으면 앞에, 그다음 세부 목록, 찾을 말만 맞으면 뒤에. 세부 목록을 펼치면 그 기능 자신은 뺀다
        let list = Actions.all.filter { $0.list.map(norm) != q }
        let named = list.filter { norm($0.title).contains(q) }
        let worded = list.filter { f in !named.contains { $0.id == f.id } && f.words.contains { norm($0).contains(q) } }
        let subs = Actions.subs.filter { norm($0.title).contains(q) }
        out += (list.count < Actions.all.count ? subs + named + worded : named + subs + worded).map(cmd)
        // 지금과 가까운 순(날짜 없는 것은 뒤), 지났는지·앞으로인지 함께
        let found = tasks.filter { norm($0.title).contains(q) }.sorted {
            abs(($0.date ?? .distantFuture).timeIntervalSince(now)) < abs(($1.date ?? .distantFuture).timeIntervalSince(now))
        }
        out += found.prefix(6).map { t in
            let w = when(t, now: now, calendar: calendar)
            return QuickCandidate(kind: .task(t.id, isEvent: t.isEvent), title: t.title, detail: w.text, symbol: w.symbol)
        }
        out += clips.enumerated().filter { norm($0.element).contains(q) }.prefix(4).map {
            QuickCandidate(kind: .clip($0.offset), title: $0.element.replacingOccurrences(of: "\n", with: " "), detail: "다시 복사하기", symbol: "doc.on.clipboard")
        }
        if parsed.date == nil {   // 날짜가 없으면 오늘 할 일로
            let t = text.trimmingCharacters(in: .whitespaces)
            out.append(QuickCandidate(kind: .add(title: t, date: nil, hasTime: false, event: false), title: t, detail: "오늘 할 일로 적기", symbol: "plus"))
        }
        return out
    }

    /// 검색 결과 옆 글: "지난 일정 · 3일 전", "놓친 할 일 · 10/28(화)", "끝낸 할 일", "오늘 오후 3:00 · 2시간 뒤", "5일 뒤 · 11/9(월)"
    static func when(_ t: TaskItem, now: Date, calendar: Calendar = .current) -> (text: String, symbol: String) {
        let kind = t.isEvent ? "일정" : "할 일"
        if t.done { return ("끝낸 할 일" + (t.date.map { " · " + dayText($0, calendar: calendar) } ?? ""), "checkmark.circle") }
        guard let d = t.date else { return ("할 일 · 날짜 없음", "circle") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "a h:mm"
        let time = t.hasTime ? " " + f.string(from: d) : ""
        if days == 0 {
            if t.hasTime && d < now { return (t.isEvent ? "오늘\(time) · 지났어요" : "놓친 할 일 · 오늘\(time)", t.isEvent ? "clock.arrow.circlepath" : "exclamationmark.circle") }
            let mins = Int(d.timeIntervalSince(now) / 60)
            let left = !t.hasTime ? "" : mins < 60 ? " · \(max(mins, 1))분 뒤" : " · \(mins / 60)시간 뒤"
            return ("오늘\(time)\(left)", t.isEvent ? "calendar" : "circle")
        }
        if days < 0 {
            let ago = days == -1 ? "어제" : "\(-days)일 전"
            return (t.isEvent ? "지난 일정 · \(ago)" : "놓친 할 일 · \(ago)", t.isEvent ? "clock.arrow.circlepath" : "exclamationmark.circle")
        }
        let later = days == 1 ? "내일" : "\(days)일 뒤"
        return ("\(later) · \(dayText(d, calendar: calendar))\(time) \(kind)", t.isEvent ? "calendar" : "circle")
    }
    private static func dayText(_ d: Date, calendar: Calendar) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "M/d(E)"
        return f.string(from: d)
    }

    // 단축키(id 300): 기본 ⌘⇧P
    static let hotKeyID: UInt32 = 300
    /// 결과 묶음 제목(아무것도 안 쳤으면 기능 묶음)
    static func section(_ c: QuickCandidate, browsing: Bool) -> String {
        switch c.kind {
        case .add: return "새로 적기"
        case let .command(id): return browsing ? Actions.groups.first { $0.items.contains { $0.id == id } }?.title ?? "" : "기능"
        case .task: return "할 일과 일정"
        case .clip: return "복사한 기록"
        }
    }

    /// 메뉴에 보일 단축키 글("⌘⇧P"), 꺼져 있으면 ""
    static var keyTitle: String { key.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "" }
    static let standard: (code: UInt32, mods: UInt32) = (UInt32(kVK_ANSI_P), UInt32(cmdKey | shiftKey))
    static var key: (code: UInt32, mods: UInt32)? {
        get {
            guard let a = UserDefaults.standard.array(forKey: "quickRunKey") as? [Int] else { return standard }
            return a.count == 2 ? (UInt32(a[0]), UInt32(a[1])) : nil
        }
        set { UserDefaults.standard.set(newValue.map { [Int($0.code), Int($0.mods)] } ?? [], forKey: "quickRunKey") }
    }
    enum KeyStatus { case ok, off, system, taken }
    private(set) static var status: KeyStatus = .off
    static var onPress: () -> Void = {}
    static func register() {
        HotKey.shared.remove(id: hotKeyID)
        guard let k = key else { status = .off; return }
        if SystemHotKeys.conflicts(k, in: SystemHotKeys.load()) { status = .system; return }
        status = HotKey.shared.add(id: hotKeyID, keyCode: k.code, modifiers: k.mods) { onPress() } ? .ok : .taken
    }
}

/// 기능 찾기 창(폭 560, 불투명): 화면 위쪽 4분의 1, 입력 + 후보 목록
final class QuickRunWindow: NSObject, NSTextFieldDelegate {
    static let shared = QuickRunWindow()
    private var panel: FloatingPanel?
    private let input = NSTextField()
    private let root = QuickRoot(frame: CGRect(x: 0, y: 0, width: 560, height: 120), cornerRadius: 16)
    private let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) ?? NSImage())
    private let scroll = NSScrollView()
    private let list = QuickList(frame: .zero)
    private let footer = NSTextField(labelWithString: "")
    /// 찾을 할 일·일정(열 때 앞뒤 1년을 읽어 둔다)
    private var index: [TaskItem] = []
    /// 지난번에 읽은 검색 목록(캘린더 2년치는 느려서, 새로 읽는 동안 먼저 쓴다)
    private var cached: [TaskItem]?
    private var items: [QuickCandidate] = []
    private var selected = 0
    private var previousApp: NSRunningApplication?
    private var monitors: [Any] = []
    /// Tab으로 바꾼 종류(일정 카드): nil이면 읽은 대로
    private var asEvent: Bool?
    static let width: CGFloat = 560, inputH: CGFloat = 56, footH: CGFloat = 33, maxList: CGFloat = 584

    override init() {
        super.init()
        input.font = .systemFont(ofSize: 18); input.textColor = Style.ink
        input.placeholderAttributedString = NSAttributedString(string: "기능을 찾거나 할 일을 적어 보세요", attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: Style.ink2])
        input.isBordered = false; input.drawsBackground = false; input.focusRingType = .none
        input.setAccessibilityLabel("기능 찾기")
        input.delegate = self
        icon.contentTintColor = Style.ink2
        footer.font = .systemFont(ofSize: 12); footer.textColor = Style.ink2
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        scroll.documentView = list
        list.onPick = { [weak self] in self?.run($0) }
        [icon, input, scroll, footer].forEach(root.addSubview)
    }

    func toggle() { panel == nil ? open() : close(restore: true) }

    func open() {
        guard panel == nil else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        let p = FloatingPanel(size: root.frame.size)
        p.keyable = true
        p.level = .popUpMenu
        p.hasShadow = true
        p.contentView = root
        panel = p
        asEvent = nil; selected = 0
        input.stringValue = ""
        index = TaskStore.anyOn ? cached ?? TaskLogic.pending(TaskStore.shared.items, now: Date()) : []
        if TaskStore.anyOn {
            TaskStore.shared.searchIndex { [weak self] all in
                guard let self else { return }
                self.cached = all
                guard self.panel != nil else { return }
                self.index = all
                if !self.input.stringValue.isEmpty { self.refresh() }
            }
        }
        refresh()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close(restore: false) },
            // ⌘↩는 입력칸의 insertNewline:으로 오지 않으므로 여기서 받는다
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return e }
                if e.keyCode == 36 || e.keyCode == 76 { self.run(1); return nil }
                // ⌘1~9: 그 줄 바로 실행(키 코드로 봐서 한글 자판에서도)
                let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
                if let n = digits.firstIndex(of: Int(e.keyCode)) { self.run(n); return nil }
                return e
            },
        ].compactMap { $0 }
        NSApp.activate(ignoringOtherApps: true)   // 사용자가 직접 연 창이라 바로 입력
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(input)
    }

    func close(restore: Bool) {
        guard panel != nil else { return }
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        panel?.orderOut(nil); panel = nil
        if restore { previousApp?.activate() }
    }

    /// 첫 결과가 날짜 있는 새로 적기면 카드로 보인다
    private func card(_ c: QuickCandidate) -> QuickList.Card? {
        guard case let .add(title, date?, hasTime, event) = c.kind else { return nil }
        let can = hasTime && TaskStore.shared.canAddEvent, ev = can && (asEvent ?? event)
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = hasTime ? "M월 d일 EEEE H:mm" : "M월 d일 EEEE"
        let when = f.string(from: date)
        let place = ev ? TaskStore.shared.eventCalendar().map { " · 캘린더 ‘\($0.title)’" } ?? "" : (hasTime ? "까지" : "") + " · 미리 알림"
        return .init(kind: ev ? "일정으로 적기" : "할 일로 적기", title: title.isEmpty ? (ev ? "새 일정" : "새 할 일") : title, when: when + place, hint: can ? "Tab: \(ev ? "할 일" : "일정")로 바꾸기" : "", event: ev)
    }

    /// 입력칸은 그대로 두고 크기·목록만 바꾼다(창을 다시 만들면 입력 포커스·한글 조합이 끊긴다)
    private func refresh() {
        guard let p = panel else { return }
        fill(text: input.stringValue, tasks: index, clips: ClipStore.shared.history.items.compactMap(\.text))
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame, h = root.frame.height
        let top = p.isVisible ? p.frame.maxY : v.maxY - v.height / 4
        let x = p.isVisible ? p.frame.minX : v.midX - Self.width / 2
        p.setFrame(CGRect(x: x, y: max(v.minY + 8, min(top - h, v.maxY - h - 8)), width: Self.width, height: h), display: true)
    }
    /// 후보를 다시 계산하고 칸을 놓는다(그림 확인에도 쓴다)
    func fill(text: String, tasks: [TaskItem], clips: [String]) {
        if input.stringValue != text { input.stringValue = text }
        items = QuickRun.candidates(text, tasks: tasks, clips: clips)
        selected = max(0, min(selected, items.count - 1))
        list.items = items; list.browsing = text.trimmingCharacters(in: .whitespaces).isEmpty; list.selected = selected
        list.card = items.first.flatMap(card)
        footer.stringValue = "↑↓ 고르기 · ↩ 실행 · ⌘1~9 그 줄 바로 · Esc \(text.isEmpty ? "닫기" : "지우기")"
        let full = list.contentHeight, listH = min(full, Self.maxList, (NSScreen.main?.visibleFrame.height ?? 900) - 110)
        let w = Self.width, h = Self.inputH + listH + Self.footH
        root.setFrameSize(CGSize(width: w, height: h))
        icon.frame = CGRect(x: 18, y: (Self.inputH - 20) / 2, width: 20, height: 20)
        input.frame = CGRect(x: 50, y: (Self.inputH - 24) / 2, width: w - 68, height: 24)
        scroll.frame = CGRect(x: 0, y: Self.inputH, width: w, height: listH)
        footer.frame = CGRect(x: 18, y: h - Self.footH + 8, width: w - 36, height: 17)
        root.lines = [Self.inputH - 1, h - Self.footH]
        list.setFrameSize(CGSize(width: w, height: full)); list.needsDisplay = true
        list.scrollToVisible(selected == 0 ? CGRect(x: 0, y: 0, width: 1, height: 1) : list.rect(of: selected))
    }
    var content: NSView { root }

    func controlTextDidChange(_ obj: Notification) { selected = 0; asEvent = nil; refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let n = max(items.count, 1)
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): run(selected)
        case #selector(NSResponder.cancelOperation(_:)):   // 친 글이 있으면 먼저 지운다
            if input.stringValue.isEmpty { close(restore: true) } else { input.stringValue = ""; selected = 0; asEvent = nil; refresh() }
        case #selector(NSResponder.moveDown(_:)): selected = (selected + 1) % n; refresh()
        case #selector(NSResponder.moveUp(_:)): selected = (selected + n - 1) % n; refresh()
        case #selector(NSResponder.insertTab(_:)):
            guard let c = list.card, !c.hint.isEmpty else { return true }
            asEvent = !c.event; refresh()
        default: return false
        }
        return true
    }

    private func run(_ index: Int) {
        guard items.indices.contains(index) else { NSSound.beep(); return }
        let c = items[index]
        switch c.kind {
        case let .add(title, date, hasTime, _):
            let event = index == 0 && list.card?.event == true
            // 날짜가 없으면 오늘 할 일로 넣는다
            if let problem = TaskStore.shared.add(title: title, date: date ?? Calendar.current.startOfDay(for: Date()), hasTime: hasTime, asEvent: event) {
                NSSound.beep(); footer.stringValue = problem; return
            }
            close(restore: true)
            DoneToast.show(text: "‘\(title)’ 적었어요")
        case let .task(_, isEvent):
            // 지난 일·끝낸 일도 볼 수 있게 캘린더·미리 알림 앱을 연다
            close(restore: false)
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: isEvent ? "com.apple.iCal" : "com.apple.reminders") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        case let .clip(i):
            let all = ClipStore.shared.history.items.filter { $0.text != nil }
            if all.indices.contains(i) { ClipWatcher.shared.put(all[i]) }
            close(restore: true)
        case let .command(id):
            if let more = Actions.all.first(where: { $0.id == id })?.list {   // 세부 목록은 같은 창에서
                input.stringValue = more; selected = 0; refresh()
                input.currentEditor()?.selectedRange = NSRange(location: (more as NSString).length, length: 0)
                return
            }
            close(restore: id != "clip" && id != "settings")
            // 앞 앱으로 돌아간 뒤 창 맞추기·캡처가 그 창을 대상으로 하도록 조금 뒤에
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Actions.perform(id, nil) }
        }
    }
}

private final class QuickRoot: SolidView {
    /// 입력칸 아래·안내 줄 위의 선
    var lines: [CGFloat] = [] { didSet { overlay.lines = lines; overlay.frame = bounds; overlay.needsDisplay = true } }
    private final class Lines: NSView {
        var lines: [CGFloat] = []
        override var isFlipped: Bool { true }
        override func draw(_ d: NSRect) { Style.line.setFill(); lines.forEach { CGRect(x: 0, y: $0, width: bounds.width, height: 1).fill() } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let overlay = Lines()
    override var isFlipped: Bool { true }
    override init(frame: CGRect, cornerRadius: CGFloat) { super.init(frame: frame, cornerRadius: cornerRadius); overlay.autoresizingMask = [.width, .height]; addSubview(overlay) }
    required init?(coder: NSCoder) { fatalError() }
}

/// 후보 목록: 묶음 제목 + 줄(36), 첫 결과가 날짜 있는 새로 적기면 카드
private final class QuickList: Canvas {
    struct Card { var kind: String, title: String, when: String, hint: String, event: Bool }
    var items: [QuickCandidate] = [], browsing = true, selected = 0, card: Card?
    var onPick: (Int) -> Void = { _ in }
    private static let head: CGFloat = 27, row: CGFloat = 36
    private var cardHeight: CGFloat { card?.hint.isEmpty == true ? 78 : 95 }

    /// 묶음 제목과 줄의 자리(위에서부터)
    private func layout() -> [(rect: CGRect, title: String?, index: Int)] {
        var y: CGFloat = 4, out: [(CGRect, String?, Int)] = [], last = ""
        for (i, c) in items.enumerated() {
            if i == 0, card != nil { out.append((CGRect(x: 12, y: y + 8, width: QuickRunWindow.width - 24, height: cardHeight), nil, 0)); y += cardHeight + 12; continue }
            let s = QuickRun.section(c, browsing: browsing)
            if s != last { last = s; out.append((CGRect(x: 20, y: y, width: 300, height: Self.head), s, -1)); y += Self.head }
            out.append((CGRect(x: 8, y: y, width: QuickRunWindow.width - 16, height: Self.row), nil, i)); y += Self.row
        }
        return out
    }
    var contentHeight: CGFloat { (layout().last?.rect.maxY ?? 0) + 8 }
    func rect(of i: Int) -> CGRect { layout().first { $0.index == i }?.rect ?? .zero }

    override func paint() {
        for (r, title, i) in layout() {
            if let title { line(Self.text(title, 12, Style.ink2, .semibold), x: r.minX, mid: r.minY + 16); continue }
            let on = i == selected, c = items[i]
            if i == 0, let k = card {
                fill(r, 12, Style.group); stroke(r, 12, on ? Style.accentText : Style.line, 1.5)
                line(Self.text(k.kind, 12, Style.accentText, .semibold), x: r.minX + 14, mid: r.minY + 20)
                line(Self.text(k.title, 17, Style.ink, .bold), x: r.minX + 14, mid: r.minY + 39, max: r.width - 28)
                line(Self.text(k.when, 12, Style.ink2), x: r.minX + 14, mid: r.minY + 60, max: r.width - 28)
                line(Self.text(k.hint, 12, Style.ink2), x: r.minX + 14, mid: r.minY + 77)
                hit(r, "\(k.title), \(k.kind), \(k.when)") { [weak self] in self?.onPick(0) }
                continue
            }
            if on { fill(r, 9, Style.accent) } else if hovering(r) { fill(r, 9, Style.hover) }
            let ink = on ? Style.onAccent : Style.ink, soft = on ? Style.onAccent : Style.ink2
            if let img = NSImage(systemSymbolName: c.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular).applying(.init(paletteColors: [soft]))) {
                img.draw(in: CGRect(x: r.minX + 21 - img.size.width / 2, y: r.midY - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let kw = c.key.isEmpty ? 0 : line(Self.text(c.key, 12, soft), x: r.maxX - 12, mid: r.midY, right: true) + 12
            let room = r.width - 42 - 12 - kw
            let tw = line(Self.text(c.title, 14, ink, on ? .semibold : .medium), x: r.minX + 42, mid: r.midY, max: room)
            line(Self.text(c.detail, 12, soft), x: r.minX + 42 + tw + 12, mid: r.midY, max: room - tw - 12)
            hit(r, [c.title, c.detail, c.key].filter { !$0.isEmpty }.joined(separator: ", ")) { [weak self] in self?.onPick(i) }
        }
    }
}