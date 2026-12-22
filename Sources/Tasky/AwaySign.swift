import AppKit
import IOKit.pwr_mgt

// 자리 비움 표시(모든 모니터를 덮는 표시판)와 하던 일 메모.

/// 하던 일 메모: 마지막 하나만 둔다. 돌아오면 곰이 보여 준다
enum ResumeNote {
    static let key = "resumeNote"
    static var text: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set {
            let t = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            t.isEmpty ? UserDefaults.standard.removeObject(forKey: key) : UserDefaults.standard.set(t, forKey: key)
        }
    }
    static func field() -> FieldBox { FieldBox(text, placeholder: "예: 3쪽 표까지 고침", label: "하던 일 메모") }
    static var row: Card.Part { Card.item("note.text", text, "하던 일 메모", wrap: true, subFirst: true) }

    static func write() {
        let f = field()
        let save = { text = f.text; if text.isEmpty { Card.dismiss(.pick) } else { Card.show(.pick, "적어 뒀어요", [row]); Ticker.once("적어 뒀어요 닫기", 3) { _ in if Card.title(.pick) == "적어 뒀어요" { Card.dismiss(.pick) } } } }
        f.onEnter = save
        Card.show(.pick, "하던 일 메모", [Card.heading("어디까지 했나요?", first: true), Card.field(f), Card.text("자리를 비웠다 돌아오면 곰이 보여 줘요.", gap: 8), Card.end([PillButton("저장", primary: true, save)])], typing: f)
    }
    /// 화면 잠금이나 잠자기에서 돌아왔을 때
    static func back() {
        guard !text.isEmpty else { return }
        Card.show(.back, "여기까지 했어요", [row, buttons], key: false)
    }
    /// [확인]은 지우고, [나중에 다시 보기]와 닫기는 남긴다
    static var buttons: Card.Part {
        Card.end([PillButton("나중에 다시 보기", primary: false) { Card.dismiss(.back) }, PillButton("확인", primary: true) { text = ""; Card.dismiss(.back) }])
    }
}

final class AwaySign: NSObject {
    static let shared = AwaySign()
    private var panels: [FloatingPanel] = []
    private(set) var isOn = false
    private var status = "", until: Date?
    private var assertion: IOPMAssertionID = 0, held = false
    private var monitor: Any?
    /// 켜고 끌 때(App이 알림 미루기에 쓴다). 끌 때는 그동안 온 알림을 돌아온 창에 넣는다
    var onStart: () -> Void = {}, onEnd: () -> Void = {}
    /// 잠들기 1분 전 글(표시판 아래)
    var warning = "" { didSet { panels.forEach { $0.contentView?.needsDisplay = true } } }

    // MARK: 고르는 창

    private var minutes = 30
    func pick() {
        let memo = ResumeNote.field(), own = FieldBox("", placeholder: "직접 적기", label: "상태 직접 적기")
        own.onChange = { if own.text.count > 12 { own.text = String(own.text.prefix(12)) } }
        let start: (String) -> Void = { [weak self] s in
            guard let self else { return }
            let t = s.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { own.window?.makeFirstResponder(own.field); return }
            ResumeNote.text = memo.text
            Card.dismiss(.pick)
            self.start(t, minutes: self.minutes)
        }
        own.onEnter = { start(own.text) }
        let times = [(10, "10분 뒤"), (30, "30분 뒤"), (60, "1시간 뒤"), (0, "안 적기")]
        var chips: [PillButton] = []
        chips = times.map { m, t in PillButton(t, primary: false) { [weak self] in
            self?.minutes = m
            for (b, x) in zip(chips, times) { b.picked = x.0 == m }
        } }
        for (b, x) in zip(chips, times) { b.picked = x.0 == minutes }
        Card.show(.pick, "자리 비움 표시", [
            Card.heading("돌아올 시각", first: true), Card.chips(chips),
            Card.heading("하던 일 메모 (안 적어도 돼요)"), Card.field(memo),
            Card.heading("누르면 바로 켜져요"), Card.chips(["쉬는 중", "회의 중", "집중 중", "점심"].map { s in PillButton(s, primary: false) { start(s) } }),
            Card.field(own, PillButton("켜기", primary: false) { start(own.text) }),
            Card.text("화면을 가리기만 하고 잠그지는 않아요. 켜 둔 동안에는 화면이 꺼지거나 저절로 잠기지 않고, 누구나 Esc로 끌 수 있어요.", gap: 12),
        ])
    }

    // MARK: 켜고 끄기

    func start(_ status: String, minutes: Int) {
        guard !isOn else { return }
        self.status = status
        until = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
        isOn = true
        held = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Tasky away sign" as CFString, &assertion) == kIOReturnSuccess
        cover()
        NotificationCenter.default.addObserver(self, selector: #selector(cover), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(takeKey), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.panels.contains(where: { $0 === e.window }) else { return e }
            if e.keyCode == 53 { self.stop() }
            return nil
        }
        onStart()
    }

    func stop() {
        guard isOn else { return }
        isOn = false; warning = ""
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        if held { IOPMAssertionRelease(assertion); held = false }
        panels.forEach { $0.orderOut(nil) }; panels = []
        onEnd()
        SleepTimer.shared.showWarning()
    }

    /// 모니터마다 하나씩 덮는다. 모니터를 꽂거나 빼면 다시 맞춘다
    @objc private func cover() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map { s in
            let p = FloatingPanel(size: s.frame.size)
            p.keyable = true
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = true
            let v = SignView(frame: CGRect(origin: .zero, size: s.frame.size))
            v.status = status; v.until = until; v.awake = held
            p.contentView = v
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
            return p
        }
        takeKey()
    }
    /// Esc를 듣는다(포커스 규칙의 예외). 다른 앱이 앞에 와도 다시 잡아, 친 글자가 가려진 앱으로 가지 않게
    @objc private func takeKey() { (panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first)?.makeKey() }

    // MARK: 돌아왔을 때

    static func back(_ notices: [TaskNotice], _ later: [LaterItem]) {
        let count = notices.count + later.count
        guard count > 0 || !ResumeNote.text.isEmpty else { Card.dismiss(.back); return }
        var parts: [Card.Part] = ResumeNote.text.isEmpty ? [] : [ResumeNote.row]
        if count > 0 {
            parts.append(Card.heading("그동안 온 알림 \(count)개", first: parts.isEmpty))
            let rows = later.map { i in LaterCard.row(i, gap: 6) { back(notices, later.filter { $0.id != i.id }) } } + notices.map(row)
            parts += rows.prefix(6)
            if rows.count > 6 { parts.append(Card.text("\(rows.count - 6)개가 더 있어요. 투데이뷰에서 볼 수 있어요.", gap: 8)) }
        }
        parts.append(ResumeNote.text.isEmpty ? Card.end([PillButton("확인", primary: true) { Card.dismiss(.back) }]) : ResumeNote.buttons)
        Card.show(.back, "다시 오셨네요", parts)
    }
    private static func row(_ n: TaskNotice) -> Card.Part {
        let f = DateFormatter(); f.dateFormat = "H:mm"
        switch n {
        case .event(let i, _): return Card.item("calendar", i.title, "일정 · " + (i.date.map { f.string(from: $0) + " 시작" } ?? ""), gap: 6)
        case .todo(let i): return Card.item("circle", i.title, "할 일" + (i.date.map { " · " + f.string(from: $0) } ?? ""), gap: 6)
        case .nudge(let l): return Card.item("list.bullet", "남은 할 일 \(l.count)개", l.first?.title ?? "", gap: 6)
        }
    }

    /// 표시판. 색은 곰 그림처럼 화면 색과 상관없이 같다
    final class SignView: Canvas {
        var status = "", until: Date?, awake = true
        private static let bear = NSImage(contentsOf: Resources.bundle?.url(forResource: "bear-peek", withExtension: "png") ?? URL(fileURLWithPath: "/"))
        override func paint() {
            Style.rgb(0x0D0D10).setFill(); bounds.fill()
            let ink = Style.rgb(0x2B1A05), f = DateFormatter(); f.dateFormat = "HH:mm"
            let t = Self.text(status, 64, ink, .bold), s = until.map { Self.text(f.string(from: $0) + "에 돌아와요", 28, ink, .semibold) }
            let tw = ceil(t.size().width), w = min(bounds.width * 0.9, max(420, max(tw, s.map { ceil($0.size().width) } ?? 0) + 100)), h: CGFloat = 56 + 74 + (s == nil ? 0 : 39)
            let warn = AwaySign.shared.warning
            let top = (bounds.midY - (98 + h + 42) / 2).rounded()
            let sign = CGRect(x: (bounds.midX - w / 2).rounded(), y: top + 98, width: w, height: h)
            let r = CGRect(x: sign.midX - 78, y: top, width: 156, height: 116)   // 그림 1픽셀 = 4pt, 앞발이 판에 걸친다
            fill(sign, 18, Style.rgb(0x8A5A24)); fill(sign.insetBy(dx: 6, dy: 6), 12, Style.rgb(0xF6E3BD))
            line(t, x: sign.midX - min(tw, w - 60) / 2, mid: sign.minY + 28 + 37, max: w - 60)
            if let s { line(s, x: sign.midX - s.size().width / 2, mid: sign.minY + 28 + 74 + 19) }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r).addClip(); NSGraphicsContext.current?.imageInterpolation = .none
            Self.bear?.draw(in: CGRect(x: r.minX - 96, y: r.minY - 208, width: 384, height: 384), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            hit(r, "곰: 표시 끄기") { AwaySign.shared.stop() }
            var y = sign.maxY + 32
            func below(_ x: String, _ size: CGFloat, _ c: UInt32, _ k: NSFont.Weight = .regular) { let a = Self.text(x, size, Style.rgb(c), k); line(a, x: bounds.midX - a.size().width / 2, mid: y); y += size + 14 }
            if !warn.isEmpty { below(warn, 17, 0xFFFFFF, .semibold) }
            below("곰을 누르거나 Esc를 누르면 꺼져요", 14, 0xC9C9D1)
            if !awake { below("화면이 저절로 꺼질 수 있어요", 14, 0xC9C9D1) }
        }
    }
}