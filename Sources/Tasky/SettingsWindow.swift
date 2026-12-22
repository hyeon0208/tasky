import AppKit
import Carbon
import EventKit

// 설정 창(800×640 일반 창): 왼쪽 묶음 5개, 오른쪽 내용. 바깥을 눌러도, 시스템 설정에 다녀와도 닫히지 않는다.
// 저장 이름은 2.1.0 그대로다. 화면은 값이 바뀔 때마다 통째로 다시 그린다(글을 적는 중이거나 끄는 중에는 미룬다).

final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    static let size = CGSize(width: 800, height: 640), side: CGFloat = 196, inner: CGFloat = 564

    // MARK: 묶음

    /// id는 2.1.0의 탭 이름(settingsTab)을 이어 쓴다. 옛 탭 11개가 모두 어느 화면을 연다
    static let pages: [(id: String, title: String, symbol: String)] = [
        ("general", "일반", "slider.horizontal.3"), ("pet", "곰과 모양", "face.smiling"), ("tasks", "할 일과 집중", "checklist"),
        ("tool", "도구", "wrench.adjustable"), ("about", "정보와 권한", "info.circle"),
    ] + (Debug.isOn ? [("debug", "개발자", "hammer")] : [])
    static let tools: [(id: String, title: String, note: String, toggle: String)] = [
        ("keyboard", "한영 전환과 키 반복", "한 키로 한영을 바꾸고, 키가 반복되는 빠르기를 정해요", "한 키로 한영 바꾸기"),
        ("clipboard", "복사한 기록", "복사했던 글과 그림을 다시 붙여넣어요", "복사한 기록 켜기"),
        ("snap", "창 크기 맞추기", "창을 화면 반쪽이나 4분의 1 크기로 맞춰요", "창 크기 맞추기 켜기"),
        ("capture", "화면 캡처", "화면을 찍어 바로 복사하고 꾸며요", "화면 캡처 단축키 켜기"),
        ("awake", "Mac 잠자기", "스위치를 켜면 Mac이 잠들지 않아요", "Mac 계속 켜 두기"),
    ]
    static func resolve(_ id: String?) -> String { id.flatMap { i in (pages.map(\.id) + tools.map(\.id)).contains(i) ? i : nil } ?? "general" }
    static var page: String {
        get { resolve(UserDefaults.standard.string(forKey: "settingsTab")) }
        set { UserDefaults.standard.set(newValue, forKey: "settingsTab") }
    }

    // MARK: 창

    private var window: NSWindow?
    /// 크기를 바꿀 곰
    weak var pet: PetController?
    private let root = Flip(frame: CGRect(origin: .zero, size: size))
    private let scroll = NSScrollView()
    private var nav: [NavButton] = []
    private var stoppers: [() -> Void] = []
    private var debugTab: DebugTab?
    private var lidInstalled = false
    private var recorder: (monitor: Any, end: () -> Void)?

    /// 열거나 앞으로 가져온다. page를 주면 그 화면으로
    func open(_ id: String? = nil, pet: PetController?) {
        if let id { Self.page = id }
        self.pet = pet
        if window == nil { make() }
        checkLid()
        draw(top: true)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    private final class Window: NSWindow {
        override func performKeyEquivalent(with e: NSEvent) -> Bool {   // 메뉴가 없는 앱이라 ⌘W를 직접 받는다
            if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, e.keyCode == UInt16(kVK_ANSI_W) { performClose(nil); return true }
            return super.performKeyEquivalent(with: e)
        }
    }
    private func make() {
        let w = Window(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Tasky 설정"
        w.isReleasedWhenClosed = false
        w.backgroundColor = Style.win
        w.delegate = self
        w.contentView = content()
        w.center()
        window = w
        let nc = NotificationCenter.default, again: (Notification) -> Void = { [weak self] _ in self?.refresh() }
        for n in [Theme.changedNote, App.viewModeChanged, TaskStore.changedNote] { nc.addObserver(forName: n, object: nil, queue: .main, using: again) }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.cameBack() }   // 권한을 켜고 돌아옴
    }
    /// 그림 확인에도 쓴다
    func content() -> NSView {
        guard nav.isEmpty else { return root }
        let edge = Block(Style.line); edge.frame = CGRect(x: Self.side - 1, y: 0, width: 1, height: Self.size.height); root.addSubview(edge)
        for (i, p) in Self.pages.enumerated() {
            let b = NavButton(p.title, p.symbol) { [weak self] in self?.go(p.id) }
            b.frame = CGRect(x: 8, y: 10 + CGFloat(i) * 36, width: Self.side - 17, height: 34)
            root.addSubview(b); nav.append(b)
        }
        scroll.frame = CGRect(x: Self.side, y: 0, width: Self.size.width - Self.side, height: Self.size.height)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        root.addSubview(scroll)
        return root
    }
    private func go(_ id: String) { Self.page = id; if id == "awake" { checkLid() }; draw(top: true) }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
        stoppers.forEach { $0() }; stoppers = []
        debugTab?.stop(); debugTab = nil
        SnapController.shared.onChange = {}; Capture.shared.onChange = {}
        scroll.documentView = nil
    }

    private func cameBack() {
        guard window?.isVisible == true else { return }
        let ks = KeySwitcher.shared
        if ks.anyActive, ks.hasPermission, !ks.running { ks.apply() }
        if ks.running, !ks.hasPermission { ks.stop() }   // 권한을 거둔 뒤 Caps Lock이 먹통이 되지 않게
        if TaskStore.anyOn { TaskStore.shared.start() }
        window?.makeFirstResponder(nil)   // 적던 글은 다시 그릴 때 옮긴다
        refresh()
    }
    /// 단축키를 기다리다 다른 앱으로 가면 그만두고 단축키를 다시 건다
    func windowDidResignKey(_ notification: Notification) { stopRecording() }

    private var waiting = false
    private var busy: Bool {
        if NSEvent.pressedMouseButtons & 1 != 0 || RunLoop.main.currentMode == .eventTracking { return true }
        if let t = window?.firstResponder as? NSTextView { return t.hasMarkedText() || !t.string.isEmpty }
        return false
    }
    /// 값이 바깥에서 바뀌었을 때. 글을 적거나 누르는 중이면 끝난 뒤에 그린다
    func refresh() {
        guard let w = window, w.isVisible, recorder == nil, !waiting else { return }
        if busy { waiting = true; wait() } else { draw() }
    }
    private func wait() {
        Ticker.once("설정 화면 다시 그리기", 0.2) { [weak self] _ in
            guard let self else { return }
            if self.busy, self.window?.isVisible == true { self.wait(); return }
            self.waiting = false; self.refresh()
        }
    }
    private static func fields(_ v: NSView?) -> [FieldBox] { v.map { $0.subviews.flatMap { ($0 as? FieldBox).map { [$0] } ?? fields($0) } } ?? [] }
    func draw(top: Bool = false) {
        stoppers.forEach { $0() }; stoppers = []
        let id = Self.page, tool = Self.tools.first { $0.id == id }
        for (b, p) in zip(nav, Self.pages) { b.on = p.id == id || (tool != nil && p.id == "tool") }
        let doc = Flip(), y0: CGFloat = 16
        var x: CGFloat = 20
        if tool != nil {
            let back = PillButton("‹", primary: false, size: 17) { [weak self] in self?.go("tool") }
            back.setAccessibilityLabel("도구로 돌아가기"); back.frame = CGRect(x: x, y: y0, width: 28, height: 28); doc.addSubview(back); x += 36
        }
        let h = Card.label(tool?.title ?? Self.pages.first { $0.id == id }!.title, 17, Style.ink, .bold)
        h.frame = CGRect(x: x, y: y0 + 2, width: 400, height: 24); doc.addSubview(h)
        var y = y0 + 40
        for g in groups(id) { y = g.place(in: doc, y: y) }
        let old = scroll.contentView.bounds.origin, typed = top ? [] : Self.fields(scroll.documentView).filter { !$0.text.isEmpty }
        for f in Self.fields(doc) { if let t = typed.first(where: { $0.field.accessibilityLabel() == f.field.accessibilityLabel() }) { f.text = t.text } }   // 적던 글은 옮긴다
        doc.frame = CGRect(x: 0, y: 0, width: Self.size.width - Self.side, height: max(y + 8, Self.size.height))
        scroll.documentView = doc
        doc.scroll(top ? .zero : old)
    }

    // MARK: 줄과 묶음

    struct Row {
        var title: String, note = "", controls: [NSView] = [], dot: NSColor?, bad = false, open: (() -> Void)?
        init(_ title: String, _ controls: [NSView] = [], _ note: String = "", dot: NSColor? = nil, bad: Bool = false, open: (() -> Void)? = nil) {
            self.title = title; self.controls = controls; self.note = note; self.dot = dot; self.bad = bad; self.open = open
        }
    }
    struct Group {
        var title = "", rows: [Row] = [], help = "", view: NSView?
        init(_ title: String, _ rows: [Row]) { self.title = title; self.rows = rows }
        init(_ rows: [Row]) { self.rows = rows }
        init(help: String) { self.help = help }
        init(view: NSView) { self.view = view }

        func place(in doc: NSView, y top: CGFloat) -> CGFloat {
            var y = top
            if let view { let s = view.fittingSize; view.frame = CGRect(x: 0, y: y - 10, width: inner + 40, height: s.height); doc.addSubview(view); return y + s.height }
            func text(_ s: String, _ f: CGRect, _ size: CGFloat, _ c: NSColor, _ w: NSFont.Weight = .regular, in v: NSView) -> CGFloat {
                let l = Card.label(s, size, c, w), h = ceil(l.sizeThatFits(CGSize(width: f.width, height: 1000)).height)
                l.frame = CGRect(x: f.minX, y: f.minY, width: f.width, height: h); v.addSubview(l); return h
            }
            if !help.isEmpty { return y - 8 + text(help, CGRect(x: 24, y: y - 8, width: inner - 8, height: 0), 12, Style.ink2, in: doc) + 16 }
            if !title.isEmpty { y += text(title, CGRect(x: 24, y: y, width: inner - 8, height: 0), 12, Style.ink2, .semibold, in: doc) + 6 }
            let box = Block(Style.group, radius: 12, edge: true); doc.addSubview(box)
            var at: CGFloat = 0
            for (k, r) in rows.enumerated() {
                let line = RowView(r.open); box.addSubview(line)
                var right = inner - 14
                let sizes = r.controls.map { v -> CGSize in
                    let s = v is FieldBox || v is StyledSlider || v is ValueLabel || v is SettingSwitch || v is KeyRepeatDemo || v is KeyTestField ? v.frame.size : v is StyledPopup ? v.intrinsicContentSize : v is PillButton ? CGSize(width: max(v.intrinsicContentSize.width + 4, v.frame.width), height: 28) : v.fittingSize
                    return CGSize(width: v is NSPopUpButton ? min(s.width, 220) : s.width, height: s.height)
                }
                let left = right - sizes.reduce(0) { $0 + $1.width + 6 } - (r.controls.isEmpty ? 0 : 8)
                let x: CGFloat = r.dot == nil ? 14 : 31, w = max(120, left - x)
                let t = Card.label(r.title, r.bad ? 12 : 13, r.bad ? Style.now : Style.ink, r.bad || r.open != nil ? .semibold : .regular), n = Card.label(r.note, 12, Style.ink2)
                let th = ceil(t.sizeThatFits(CGSize(width: w, height: 1000)).height), nh = r.note.isEmpty ? 0 : ceil(n.sizeThatFits(CGSize(width: w, height: 1000)).height) + 1
                let h = max(44, th + nh + 18, (sizes.map(\.height).max() ?? 0) + 14), ty = (h - th - nh) / 2
                t.frame = CGRect(x: x, y: ty, width: w, height: th); line.addSubview(t)
                if nh > 0 { n.frame = CGRect(x: x, y: ty + th + 1, width: w, height: nh - 1); line.addSubview(n) }
                if let d = r.dot { let b = Block(d, radius: 4.5); b.frame = CGRect(x: 14, y: h / 2 - 4.5, width: 9, height: 9); line.addSubview(b) }
                for (v, s) in zip(r.controls, sizes).reversed() {
                    right -= s.width; v.translatesAutoresizingMaskIntoConstraints = true
                    v.frame = CGRect(x: right, y: (h - s.height) / 2, width: s.width, height: s.height); line.addSubview(v); right -= 6
                    if v.accessibilityLabel()?.isEmpty != false { v.setAccessibilityLabel(r.title) }
                }
                line.frame = CGRect(x: 0, y: at, width: inner, height: h)
                if k > 0 { let l = Block(Style.line); l.frame = CGRect(x: 0, y: at, width: inner, height: 1); box.addSubview(l) }
                at += h
            }
            box.frame = CGRect(x: 20, y: y, width: inner, height: at)
            return y + at + 16
        }
    }

    // MARK: 조각

    private func toggle(_ on: Bool, _ name: String = "", _ change: @escaping (Bool) -> Void) -> NSView {
        let s = SettingSwitch(on) { [weak self] v in change(v); self?.draw() }
        if !name.isEmpty { s.setAccessibilityLabel(name) }
        return s
    }
    private func choose(_ items: [String], _ at: Int?, _ name: String = "", redraw: Bool = false, _ pick: @escaping (Int) -> Void) -> NSPopUpButton {
        let p = StyledPopup()
        for (i, t) in items.enumerated() { p.menu?.addItem(ClosureMenuItem(t) { [weak self] in pick(i); if redraw { DispatchQueue.main.async { self?.draw() } } }) }
        p.selectItem(at: max(at ?? 0, 0))
        if !name.isEmpty { p.setAccessibilityLabel(name) }
        return p
    }
    private func button(_ t: String, primary: Bool = false, _ run: @escaping () -> Void) -> PillButton { PillButton(t, primary: primary, run) }
    private func slider(_ value: Double, _ range: ClosedRange<Double>, _ show: @escaping (Double) -> String, _ change: @escaping (Double) -> Void) -> [NSView] {
        let l = ValueLabel(labelWithString: show(value)); l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular); l.textColor = Style.ink; l.alignment = .right; l.frame.size = CGSize(width: 58, height: 17)
        let run = Runner(), s = StyledSlider(value, range, target: run, action: #selector(Runner.fire))
        s.frame.size = CGSize(width: 150, height: 24)
        run.run = { [weak s, weak l] in guard let s else { return }; let v = s.doubleValue.rounded(); if l?.stringValue != show(v) { l?.stringValue = show(v); change(v) } }
        stoppers.append { _ = run }   // 화면이 있는 동안 붙잡아 둔다
        return [s, l]
    }
    private func off(_ name: String, _ why: String, _ open: @escaping () -> Void) -> Group {
        Group([Row("\(name) 권한이 꺼져 있어요", [button("시스템 설정 열기", primary: true, open)], why + " 켜고 돌아오면 바로 이어져요.", bad: true)])
    }
    private static func privacy(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security" + (pane.isEmpty ? "" : "?Privacy_" + pane))!) }

    // MARK: 단축키

    enum Clash { case none, system, app, ours
        var text: String { switch self { case .none: ""; case .system: "Mac 단축키와 겹침"; case .app: "다른 앱과 겹침"; case .ours: "다른 Tasky 단축키와 겹침" } }
    }
    private static func clash(_ s: SnapController.Status?) -> Clash { switch s { case .system: .system; case .taken: .app; case .ours: .ours; default: .none } }
    typealias Key = (code: UInt32, mods: UInt32)
    private func key(_ name: String, _ now: Key?, _ standard: Key, clash: Clash, canClear: Bool = true, _ set: @escaping (Key?) -> Void) -> [NSView] {
        var out: [NSView] = []
        if clash != .none { let m = Card.label(clash.text, 12, Style.now, .semibold); m.maximumNumberOfLines = 1; out.append(m) }
        let title = now.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "없음"
        let b = PillButton(title, primary: false) {}
        b.frame.size.width = 76
        b.setAccessibilityLabel("\(name) 단축키 바꾸기, 지금 \(title)")
        b.handler = { [weak self, weak b] in
            guard let self, let b else { return }
            self.stopRecording()
            b.setTitle("키를 누르세요…"); b.picked = true; b.setAccessibilityLabel("\(name) 단축키, 새 키를 누르세요")
            let w = max(b.intrinsicContentSize.width + 4, 76); b.frame = CGRect(x: b.frame.maxX - w, y: b.frame.minY, width: w, height: b.frame.height)
            // 걸려 있는 키는 여기까지 오지 않으므로 잠깐 푼다
            HotKey.shared.unregister(); HotKey.shared.remove(id: QuickRun.hotKeyID); SnapController.shared.stop(); Capture.shared.stop()
            let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
                guard e.type == .keyDown else { self?.stopRecording(); return e }   // 다른 곳을 누르면 그만둔다
                let mods = e.modifierFlags.intersection([.command, .control, .option])
                if e.keyCode == 53 { self?.stopRecording(); return nil }
                if e.keyCode == 51, mods.isEmpty { if canClear { set(nil); self?.stopRecording() } else { NSSound.beep() }; return nil }
                guard !mods.isEmpty else { NSSound.beep(); return nil }   // ⌘·⌃·⌥ 중 하나는 있어야 한다
                set((UInt32(e.keyCode), HotKey.carbonModifiers(e.modifierFlags)))
                self?.stopRecording()
                return nil
            }
            self.recorder = m.map { ($0, { [weak b] in
                b?.setTitle(title); b?.picked = false; b?.setAccessibilityLabel("\(name) 단축키 바꾸기, 지금 \(title)")
                HotKey.shared.register(); QuickRun.register(); SnapController.shared.start(); Capture.shared.start()
            }) }
        }
        out.append(b)
        if now?.code != standard.code || now?.mods != standard.mods {
            let r = button("처음 값") { [weak self] in
                set(standard); HotKey.shared.register(); QuickRun.register(); SnapController.shared.start(); Capture.shared.start(); self?.draw()
            }
            r.setAccessibilityLabel("\(name) 단축키를 처음 값으로"); out.append(r)
        }
        return out
    }
    private func stopRecording() {
        guard let r = recorder else { return }
        recorder = nil
        NSEvent.removeMonitor(r.monitor); r.end()
        DispatchQueue.main.async { [weak self] in self?.refresh() }   // 다른 단추를 눌러 끝냈으면 그 클릭이 끝난 뒤에 그린다
    }
    private static let help = "단축키를 누르고 새 키를 누르세요. ⌫는 지우기, Esc는 취소예요."

    // MARK: 화면별 내용

    func groups(_ id: String) -> [Group] {
        switch id {
        case "pet": return look()
        case "tasks": return tasks()
        case "tool": return toolList()
        case "keyboard": return keyboard()
        case "clipboard": return clipboard()
        case "snap": return snap()
        case "capture": return capture()
        case "awake": return awake()
        case "about": return about()
        case "debug":
            let d = debugTab ?? DebugTab(); debugTab = d
            return [Group(view: d)]
        default: return general()
        }
    }

    private func general() -> [Group] {
        let clicks = ClickAction.choices
        return [Group([
            Row("로그인할 때 Tasky 열기", [toggle(LoginItem.isOn) { LoginItem.set($0) }]),
            Row("보이는 방식", [choose(["Dock의 곰", "메뉴 막대만(곰 들여보내기)"], App.petsHidden ? 1 : 0) { App.petsHidden = $0 == 1 }], "메뉴 막대만 고르면 곰을 숨기고 화면 맨 위에 할 일 수와 다음 일정을 보여 줘요"),
            Row("곰을 누르면", [choose(clicks.map(\.title), clicks.firstIndex { $0.id == ClickAction.current }) { ClickAction.current = clicks[$0].id }], "오른쪽 클릭은 늘 메뉴예요"),
        ])]
    }

    private func look() -> [Group] {
        [Group("곰", [
            Row("크기", [choose(["작게", "보통", "크게"], (pet?.size ?? 2) - 1) { [weak self] in self?.pet?.size = $0 + 1 }]),
            Row("곰 머리 위 정보", [choose(InfoMode.allCases.map(\.title), InfoMode.allCases.firstIndex(of: InfoMode.current)) { InfoMode.current = InfoMode.allCases[$0] }], "맨 위 할 일과 다음 일정을 보여 줘요"),
            Row("펼쳐지는 속도", [choose(["빠르게", "보통", "느리게"], PillHover.choices.firstIndex(of: PillHover.dwell)) { PillHover.dwell = PillHover.choices[$0] }], "커서를 올린 뒤 펼쳐질 때까지예요"),
        ]), Group("모양", [
            Row("화면 색", [choose([Theme.system, .light, .dark].map(\.title), [Theme.system, .light, .dark].firstIndex(of: Theme.choice)) { Theme.choice = [Theme.system, .light, .dark][$0] }], "모든 창이 함께 바뀌어요"),
        ])]
    }

    private func tasks() -> [Group] {
        let store = TaskStore.shared
        func lists(_ t: EKEntityType) -> [EKCalendar] { TaskStore.granted(t) && TaskStore.canAsk(t) ? store.store.calendars(for: t).filter(\.allowsContentModifications) : [] }
        func pick(_ cals: [EKCalendar], _ now: EKCalendar?, _ key: String) -> NSPopUpButton {
            let p = choose(cals.isEmpty ? ["고를 수 없음"] : cals.map(\.title), cals.firstIndex { $0.calendarIdentifier == now?.calendarIdentifier }) { if cals.indices.contains($0) { UserDefaults.standard.set(cals[$0].calendarIdentifier, forKey: key) } }
            p.isEnabled = !cals.isEmpty
            return p
        }
        var out: [Group] = []
        for (t, on, name, why) in [(EKEntityType.reminder, TaskStore.remindersOn, "미리 알림", "할 일을 읽고 적으려면 필요해요."), (.event, TaskStore.eventsOn, "캘린더", "일정을 읽고 적으려면 필요해요.")] where on && !TaskStore.granted(t) {
            out.append(TaskStore.canAsk(t) ? off(name, why) { TaskStore.openPermission(t) } : Group([Row("\(name) 권한을 물을 수 없어요", [], "앱으로 실행해야 해요(dist/Tasky.app)", bad: true)]))
        }
        let rem = lists(.reminder), ev = lists(.event), on = store.categoryIDs
        let name = FieldBox("", placeholder: "이름", label: "새 카테고리 이름"); name.frame.size = CGSize(width: 150, height: 28)
        let add = { [weak self, weak name] in
            guard let name else { return }
            let t = name.text.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { name.window?.makeFirstResponder(name.field); return }
            if let p = store.addCategories([t]) { NSSound.beep(); DoneToast.show(text: p); return }
            name.window?.makeFirstResponder(nil); name.text = ""
            self?.draw()
        }
        name.onEnter = add
        let nudges = [0, 15, 30, 60, 120]
        return out + [
            Group("할 일", [
                Row("할 일 쓰기", [toggle(TaskStore.remindersOn) { v in store.setEnabled(.reminder, v) { SettingsWindow.shared.refresh() } }], "Mac의 미리 알림 앱에 저장돼서 아이폰에도 보여요"),
                Row("새 할 일을 넣을 목록", [pick(rem, store.reminderCalendar(), "tasksReminderList")]),
            ]),
            Group("모든 할 일의 카테고리", (rem.isEmpty ? [Row("미리 알림 목록이 여기에 보여요", [], "위에서 할 일을 켜고 권한을 주세요")] : rem.map { c in
                let id = c.calendarIdentifier
                return Row(c.title, [toggle(on.contains(id), "카테고리 " + c.title) { v in store.categoryIDs = store.categoryIDs.filter { $0 != id } + (v ? [id] : []) }], dot: c.color ?? .systemGray)
            }) + [Row("새 카테고리", [name, button("추가", add)], "미리 알림에 목록이 새로 생겨요. 꺼도 할 일은 지워지지 않아요")]),
            Group("일정", [
                Row("일정 쓰기", [toggle(TaskStore.eventsOn) { v in store.setEnabled(.event, v) { SettingsWindow.shared.refresh() } }], "Mac의 캘린더 앱에서 읽고 저장해요"),
                Row("새 일정을 넣을 캘린더", [pick(ev, store.eventCalendar(), "tasksEventCalendar")]),
            ]),
            Group("알림", [
                Row("남은 할 일 알려 주기", [choose(nudges.map { $0 == 0 ? "끄기" : "\($0)분마다" }, nudges.firstIndex(of: TaskStore.nudgeMinutes)) { TaskStore.nudgeMinutes = nudges[$0] }], "macOS 집중 모드가 켜져 있으면 알리지 않아요"),
                Row("알릴 때 소리", [toggle(TaskStore.soundOn) { TaskStore.soundOn = $0 }]),
            ]),
            Group("집중 타이머", [
                Row("알려 줄 간격", slider(Double(FocusSession.chosen ?? 25), Double(FocusSession.range.lowerBound)...Double(FocusSession.range.upperBound), { "\(FocusSession.snap(Int($0)))분" }) {
                    FocusSession.chosen = FocusSession.snap(Int($0)); NotificationCenter.default.post(name: FocusSession.changed, object: nil)
                }, "⌥⌘F를 누르면 이 간격으로 바로 시작해요"),
                Row("알림음", [choose(FocusSound.allCases.map(\.title), FocusSound.allCases.firstIndex(of: .chosen), "집중 타이머 알림음") { FocusSound.chosen = FocusSound.allCases[$0]; FocusSound.chosen.play() }], "고르면 바로 들려줘요"),
            ]),
        ]
    }

    private func tool(_ id: String) -> (on: Bool, set: (Bool) -> Void) {
        switch id {
        case "keyboard": return (KeySwitcher.enabled, { KeySwitcher.enabled = $0; KeySwitcher.shared.apply(ask: $0) })
        case "clipboard": return (ClipWatcher.enabled, { ClipWatcher.enabled = $0; if $0 { HotKey.shared.register() } else { HotKey.shared.unregister() } })
        case "snap": return (SnapController.enabled, { SnapController.shared.setEnabled($0) })
        case "capture": return (Capture.enabled, { Capture.shared.setEnabled($0) })
        default: return (Awake.shared.isOn, { $0 ? Awake.shared.start(minutes: Awake.minutes) : Awake.shared.stop() })
        }
    }
    private func main(_ id: String) -> Group {
        let t = tool(id), name = Self.tools.first { $0.id == id }!.toggle
        return Group([Row(name, [toggle(t.on, "", t.set)])])
    }
    private func toolList() -> [Group] {
        let d = UserDefaults.standard, keys = PetController.drawerKeys
        return [Group("켜고 끄기", Self.tools.map { t in
            let s = tool(t.id), go = { [weak self] in self?.go(t.id) ?? () }
            let more = button("›", go); more.setAccessibilityLabel(t.title + " 자세히")
            return Row(t.title, [toggle(s.on, t.toggle, s.set), more], t.note, open: go)
        }), Group("바로 여는 키", [
            Row("기능 찾기", key("기능 찾기", QuickRun.key, QuickRun.standard, clash: QuickRun.status == .system ? .system : QuickRun.status == .taken ? .app : .none) { QuickRun.key = $0 }, "어느 앱에서든 기능과 할 일을 찾아요"),
            Row("폴더 서랍", [choose(keys.map(\.title), keys.firstIndex { $0.id == d.string(forKey: "drawerKey") }) { d.set(keys[$0].id, forKey: "drawerKey") }], "이 키를 누른 채 곰에 커서를 올리면 열려요"),
        ]), Group(help: Self.help)]
    }

    private func keyboard() -> [Group] {
        let ks = KeySwitcher.shared, active = ks.anyActive
        let apply = { KeySwitcher.shared.apply() }
        var out: [Group] = []
        if active, !ks.hasPermission { out.append(off("입력 모니터링", "어떤 키를 눌렀는지만 보고 저장하지 않아요.") { Self.privacy("ListenEvent") }) }
        else if active, !InputSources.available { out.append(Group([Row("한국어와 영문 입력 소스를 모두 켜 주세요", [], "시스템 설정의 키보드에서 켤 수 있어요", bad: true)])) }
        // 길게 누르기는 Caps Lock에만
        let long = toggle(SwitchOptions.longPressCaps) { SwitchOptions.longPressCaps = $0; apply() } as! SettingSwitch
        long.isEnabled = ks.activeKeys.contains(.capsLock) || (!active && KeySwitcher.key == .capsLock)
        let test = KeyTestField(); stoppers.append { test.stop() }
        out += [main("keyboard"), Group("한영 전환", [
            Row("쓸 키", [choose(SwitchKey.allCases.map(\.title), SwitchKey.allCases.firstIndex(of: KeySwitcher.key), redraw: true) { KeySwitcher.key = SwitchKey.allCases[$0]; apply() }]),
            Row("길게 눌러 대문자 고정", [long], "Caps Lock을 0.5초 누르면 대문자로 고정돼요"),
            Row("한영을 바꿔도 대문자 고정 유지", [toggle(SwitchOptions.keepCaps) { SwitchOptions.keepCaps = $0 }]),
            Row("여기서 쳐 보기", [test]),
        ])]
        // 키보드마다: 연결된 것 먼저, 기억한 것도
        let connected = Keyboards.connected()
        Keyboards.remember(connected)
        let isOn = { (id: String) in connected.contains { $0.id == id } }, label = { (id: String) in Keyboards.saved[id]?["name"] ?? id }
        let ids = Keyboards.saved.keys.sorted { isOn($0) != isOn($1) ? isOn($0) : label($0) < label($1) }
        let keys: [SwitchKey?] = [nil] + SwitchKey.allCases, uses = DeviceUse.allCases
        if !ids.isEmpty {
            out.append(Group("키보드마다 다르게", ids.map { id in
                var c: [NSView] = [
                    choose(keys.map { "쓸 키: " + ($0?.title ?? "위와 같게") }, keys.firstIndex(of: Keyboards.key(id)), label(id) + " 쓸 키", redraw: true) { Keyboards.set(id, key: keys[$0]); apply() },
                    choose(uses.map { "한영 전환: " + ($0 == .off ? "끄기" : $0 == .on ? "켜기" : "위와 같게") }, uses.firstIndex(of: Keyboards.use(id)), label(id) + " 쓰기", redraw: true) { Keyboards.set(id, use: uses[$0]); apply() },
                ]
                if !isOn(id) { c.append(button("지우기") { [weak self] in Keyboards.forget(id); self?.draw() }) }
                return Row(label(id), c, isOn(id) ? "연결됨" : "연결 안 됨")
            }))
        }
        let demo = KeyRepeatDemo(frame: CGRect(x: 0, y: 0, width: 300, height: 54))
        func rep(_ k: String) -> [NSView] {
            let r = KeyRepeat.range(k), v = min(max(KeyRepeat.read(k) ?? KeyRepeat.fallback(k), r.lowerBound), r.upperBound)
            return slider(Double(v), Double(r.lowerBound)...Double(r.upperBound), { "\(KeyRepeat.ms(Int($0)))ms" }) { KeyRepeat.set(k, Int($0)); demo.restart() }
        }
        let hidden = InternalKey.allCases, hot = SystemShortcut.all()
        let secret = choose(hidden.map(\.title), hidden.firstIndex(of: InternalKey.current), redraw: true) { InternalKey.current = hidden[$0]; InternalKey.chosen = true; apply() }
        secret.menu?.autoenablesItems = false
        for (i, k) in hidden.enumerated() where k != InternalKey.current && SystemShortcut.usedByOthers(k.keyCode, in: hot) { secret.menu?.item(at: i)?.isEnabled = false }
        return out + [Group("키 반복", [
            Row("꾹 누르고 반복이 시작될 때까지", rep(KeyRepeat.initial)),
            Row("반복 간격", rep(KeyRepeat.rate), "짧을수록 빨리 지우고 빨리 움직여요"),
            Row("미리보기", [demo]),
            Row("키 반복을 처음 값으로", [button("처음 값으로") { [weak self] in KeyRepeat.restore(); self?.draw() }]),
        ]), Group("고급", [Row("한영 전환에 쓰는 숨은 키", [secret], "다른 앱과 부딪힐 때만 바꾸세요. 흐린 키는 다른 단축키가 쓰는 중이에요")])]
    }

    private func clipboard() -> [Group] {
        let counts = [10, 20, 50, 100, 200], d = UserDefaults.standard
        return [main("clipboard"), Group([
            Row("기록 열기", key("기록 열기", (HotKey.keyCode, HotKey.modifiers), HotKey.standard, clash: ClipWatcher.enabled && !HotKey.shared.registered ? .app : .none, canClear: false) { k in
                if let k { HotKey.keyCode = k.code; HotKey.modifiers = k.mods }
            }),
            Row("최대 기록 수", [choose(counts.map { "\($0)개" }, counts.firstIndex(of: ClipStore.limit) ?? 2) { ClipStore.limit = counts[$0] }], "고정한 것은 세지 않아요"),
            Row("복사하면 곰이 받아 들기", [toggle(d.bool(forKey: "clipReact")) { d.set($0, forKey: "clipReact") }]),
        ]), Group([
            Row("기록 지우기", [button("고정 빼고 지우기") { ClipStore.shared.update { $0.items.removeAll { !$0.pinned } }; DoneToast.show(text: "기록을 지웠어요") }, button("모두 지우기") { ClipStore.shared.update { $0.items.removeAll() }; DoneToast.show(text: "기록을 모두 지웠어요") }],
                "비밀번호 앱이 숨긴 복사는 기록하지 않아요. 기록은 이 Mac에만 있어요"),
        ]), Group(help: "단축키를 누르고 새 키를 누르세요. Esc는 취소예요.")]
    }

    static let snapGroups: [(String, [SnapAction])] = [
        ("반으로", [.leftHalf, .rightHalf, .topHalf, .bottomHalf]), ("4분의 1로", [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        ("3분의 1·2로", [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds]),
        ("크기와 자리", [.maximize, .center, .restore, .smaller, .larger, .prevDisplay, .nextDisplay, .desktop]),
    ]
    private func snap() -> [Group] {
        let c = SnapController.shared, apps = SnapController.runningSnapApps()
        c.onChange = { [weak self] in DispatchQueue.main.async { self?.refresh() } }
        return (SnapController.enabled && !AXIsProcessTrusted() ? [off("손쉬운 사용", "다른 앱 창의 자리와 크기를 바꿔요.") { Self.privacy("Accessibility") }] : []) + [
            main("snap"),
            Group([Row("화면 끝으로 끌어 맞추기", [toggle(SnapController.dragOn) { SnapController.dragOn = $0 }], "창을 왼쪽·오른쪽·위 끝이나 모서리로 끌어요")]
                + (SnapController.enabled && !apps.isEmpty ? [Row("같은 일을 하는 앱이 켜져 있어요", [], "\(apps.joined(separator: ", "))와 단축키가 겹칠 수 있어요")] : [])),
            Group(help: Self.help),
        ] + Self.snapGroups.map { t, l in Group(t, l.map { a in Row(a.title, key(a.title, a.key, a.defaultKey, clash: SnapController.enabled ? Self.clash(c.status[a]) : .none) { a.key = $0 }) }) }
    }

    private func capture() -> [Group] {
        let c = Capture.shared
        c.onChange = { [weak self] in DispatchQueue.main.async { self?.refresh() } }
        return (Capture.enabled && !Capture.hasPermission ? [off("화면 기록", "화면을 찍으려면 필요해요.") { Capture.openPermission() }] : []) + [
            main("capture"),
            Group(CaptureMode.allCases.map { m in Row(m.title, key(m.title, m.key, m.defaultKey, clash: Capture.enabled ? Self.clash(c.status[m]) : .none) { m.key = $0 }) }),
            Group(help: Self.help),
            Group([Row("저장 폴더", [button(FileManager.default.displayName(atPath: Capture.folder.path)) { [weak self] in
                let p = NSOpenPanel()
                p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.directoryURL = Capture.folder
                if p.runModal() == .OK, let u = p.url { Capture.folder = u; self?.draw() }
            }], "편집 창에서 ⌘S를 누르면 여기에 저장해요")]),
        ]
    }

    private func awake() -> [Group] {
        [main("awake"), Group("계속 켜 두기", [
            Row("기본 시간", [choose(Awake.choices.map(\.title), Awake.choices.firstIndex { $0.minutes == Awake.minutes }) { Awake.minutes = Awake.choices[$0].minutes }], "메뉴 막대 아이콘을 오른쪽 클릭하면 이 시간만큼 켜져요"),
            Row(Awake.lidTitle, [toggle(Awake.lidAwake) { [weak self] in Awake.setLidAwake($0); self?.checkLid() }], "처음 켤 때 관리자 암호를 한 번 물어요. 닫은 채 가방에 넣으면 뜨거워질 수 있어요"),
            Row("배터리가 적으면 풀기", [choose(Awake.batteryChoices.map { "\($0)% 아래면" }, Awake.batteryChoices.firstIndex(of: Awake.lidBattery)) { Awake.lidBattery = Awake.batteryChoices[$0]; Awake.shared.syncLid(); Awake.shared.onChange?() }]),
        ] + (lidInstalled ? [Row("뚜껑 권한 지우기", [button("권한 지우기") { Awake.removePermission(); SettingsWindow.shared.checkLid() }], "뚜껑 기능을 켤 때 받은 관리자 권한을 지워요")] : []))]
    }
    /// sudo로 확인해서 느리다. 화면을 멈추지 않게 뒤에서
    private func checkLid() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = LidSleep.installed
            DispatchQueue.main.async { [weak self] in guard let self, self.lidInstalled != ok else { return }; self.lidInstalled = ok; self.refresh() }
        }
    }

    private func about() -> [Group] {
        func perm(_ name: String, _ why: String, _ on: Bool, _ open: @escaping () -> Void) -> Row {
            let l = Card.label(on ? "켜짐" : "꺼짐", 12, on ? Style.done : Style.now, .semibold); l.maximumNumberOfLines = 1
            return Row(name, on ? [l] : [l, button("켜기", open)], why)
        }
        func ask(_ t: EKEntityType) { EKEventStore.authorizationStatus(for: t) == .notDetermined && TaskStore.canAsk(t) ? TaskStore.shared.setEnabled(t, true) { SettingsWindow.shared.refresh() } : TaskStore.openPermission(t) }
        func value(_ s: String) -> [NSView] { let l = Card.label(s, 13, Style.ink); l.maximumNumberOfLines = 1; return [l] }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "개발 빌드", mail = "nextmade.studio@gmail.com"
        let caps = CaptureMode.allCases.compactMap { $0.key.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } }.joined(separator: " · ")
        return [Group("권한", [
            perm("입력 모니터링", "한 키로 한영 바꾸기", CGPreflightListenEventAccess()) { Self.privacy("ListenEvent") },
            perm("손쉬운 사용", "창 크기 맞추기", AXIsProcessTrusted()) { Self.privacy("Accessibility") },
            perm("화면 기록", "화면 캡처", CGPreflightScreenCaptureAccess()) { Capture.openPermission() },
            perm("미리 알림", "할 일", TaskStore.granted(.reminder)) { ask(.reminder) },
            perm("캘린더", "일정", TaskStore.granted(.event)) { ask(.event) },
            perm("집중 모드 상태", "집중 모드일 때 알림 멈추기", FocusState.available) { Self.privacy("Focus") },
            Row("Mac의 개인정보 보호 설정", [button("시스템 설정 열기") { Self.privacy("") }]),
        ]), Group("단축키 한눈에", AppShortcut.allCases.map { Row($0 == .focus ? "집중 시작" : $0.title, value($0.statusTitle)) } + [
            Row("기능 찾기", value(QuickRun.keyTitle.isEmpty ? "꺼짐" : QuickRun.keyTitle)),
            Row("복사한 기록", value(ClipWatcher.enabled ? HotKey.title() : "꺼짐")),
            Row("화면 캡처", value(Capture.enabled ? caps : "꺼짐")),
            Row("창 크기 맞추기", value(SnapController.enabled ? "⌃⌥를 누르고 있으면 도움말" : "꺼짐")),
            Row("곰", value("누르기 \(ClickAction.choices.first { $0.id == ClickAction.current }?.title ?? "투데이뷰") · 오른쪽 클릭 메뉴")),
            Row("메뉴 막대의 첫 설명", [button("다시 보기") { FirstUse.reset(); DoneToast.show(text: "메뉴 막대 메뉴를 열면 설명이 보여요") }]),
        ]), Group("Tasky", [Row("버전", value(version))] + (Updater.isAvailable ? [
            Row("업데이트", [button("지금 확인") { Updater.checkNow() }]),
            Row("자동으로 확인", [toggle(Updater.automatic) { Updater.automatic = $0 }], "새 버전이 나오면 알려 줘요"),
        ] : []) + [
            Row("문의", [button(mail) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(mail, forType: .string); DoneToast.show(text: "주소를 복사했어요") }], "누르면 주소가 복사돼요"),
            Row("저장 위치", value("이 Mac에만"), "설정과 복사한 기록은 어디로도 보내지 않아요. 할 일과 일정은 미리 알림·캘린더 앱에 있어요"),
        ])]
    }
}

// MARK: - 부품

private final class Flip: NSView { override var isFlipped: Bool { true } }
private final class Runner: NSObject { var run: () -> Void = {}; @objc func fire() { run() } }
private final class ValueLabel: NSTextField {}

/// 한 가지 색으로 칠한 칸(화면 색이 바뀌면 다시)
private final class Block: NSView {
    private let color: NSColor, radius: CGFloat, edge: Bool
    init(_ color: NSColor, radius: CGFloat = 0, edge: Bool = false) { self.color = color; self.radius = radius; self.edge = edge; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ d: NSRect) {
        color.setFill(); NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        if edge, Style.moreContrast { Style.line.setStroke(); NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke() }
    }
}
/// 줄 바탕. 누르면 자세한 설정으로 가는 줄은 커서를 올리면 밝아진다
private final class RowView: NSView {
    private let open: (() -> Void)?
    private var over = false { didSet { needsDisplay = true } }
    init(_ open: (() -> Void)?) { self.open = open; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        if open != nil { addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    }
    override func mouseEntered(with event: NSEvent) { over = true }
    override func mouseExited(with event: NSEvent) { over = false }
    override func draw(_ d: NSRect) { if over { Style.hover.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 9, yRadius: 9).fill() } }
    override func mouseUp(with event: NSEvent) { if let open, bounds.contains(convert(event.locationInWindow, from: nil)) { open() } else { super.mouseUp(with: event) } }
}

/// 켜고 끄기(시안: 38×22, 켜지면 on)
final class SettingSwitch: NSButton {
    private let change: (Bool) -> Void
    init(_ on: Bool, _ change: @escaping (Bool) -> Void) {
        self.change = change
        super.init(frame: CGRect(x: 0, y: 0, width: 38, height: 22))
        setButtonType(.pushOnPushOff); isBordered = false; title = ""
        state = on ? .on : .off
        target = self; action = #selector(flip)
        setAccessibilityRole(.checkBox); setAccessibilitySubrole(.switch)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func flip() { change(state == .on) }
    override var isFlipped: Bool { true }
    override func draw(_ d: NSRect) {
        let on = state == .on
        NSGraphicsContext.current?.cgContext.setAlpha(isEnabled ? 1 : 0.4)
        (on ? Style.on : Style.off).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        (on ? Style.knob : NSColor.white).setFill(); NSBezierPath(ovalIn: CGRect(x: on ? 18 : 2, y: 2, width: 18, height: 18)).fill()
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// 고르기(시안: 높이 28, ctl 테두리)
private final class StyledPopup: NSPopUpButton {
    init() { super.init(frame: .zero, pullsDown: false); isBordered = false }
    required init?(coder: NSCoder) { fatalError() }
    private func text(_ s: String) -> NSAttributedString { Canvas.text(s, 13, Style.ink) }
    override var intrinsicContentSize: NSSize { NSSize(width: min(220, (itemTitles.map { ceil(text($0).size().width) }.max() ?? 0) + 40), height: 28) }
    override var isFlipped: Bool { true }
    override func draw(_ d: NSRect) {
        NSGraphicsContext.current?.cgContext.setAlpha(isEnabled ? 1 : 0.5)
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 8, yRadius: 8)
        Style.win.setFill(); p.fill(); Style.ctl.setStroke(); p.lineWidth = 1.5; p.stroke()
        let t = text(titleOfSelectedItem ?? "")
        t.draw(in: CGRect(x: 10, y: bounds.midY - t.size().height / 2, width: bounds.width - 34, height: t.size().height))
        let c = NSBezierPath(), x = bounds.maxX - 15; c.lineWidth = 1.5; c.lineCapStyle = .round; c.lineJoinStyle = .round
        for s in [-1.0, 1.0] { c.move(to: CGPoint(x: x - 3.5, y: bounds.midY + 3 * s)); c.line(to: CGPoint(x: x, y: bounds.midY + 6.5 * s)); c.line(to: CGPoint(x: x + 3.5, y: bounds.midY + 3 * s)) }
        Style.ink2.setStroke(); c.stroke()
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// 왼쪽 묶음 단추
private final class NavButton: NSButton {
    var on = false { didSet { needsDisplay = true; setAccessibilityValue(on ? "고름" : "") } }
    private let symbol: String, run: () -> Void
    private var over = false { didSet { needsDisplay = true } }
    init(_ t: String, _ symbol: String, _ run: @escaping () -> Void) {
        self.symbol = symbol; self.run = run
        super.init(frame: .zero)
        title = t; isBordered = false; target = self; action = #selector(go)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { run() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { over = true }
    override func mouseExited(with event: NSEvent) { over = false }
    override func draw(_ d: NSRect) {
        if on || over { (on ? Style.accent : Style.hover).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
        let ink = on ? Style.onAccent : Style.ink
        if let i = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(hierarchicalColor: ink))) {
            i.draw(in: CGRect(x: 19 - i.size.width / 2, y: bounds.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let t = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: on ? .semibold : .regular), .foregroundColor: ink])
        t.draw(at: CGPoint(x: 37, y: bounds.midY - t.size().height / 2))
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}
