import AppKit

// F34 12단계: 펫 모드(바탕화면 걷기)와 집중(plan 1-5, 5-23).

/// 바탕화면 펫이 걸어갈 곳(순수 계산, 자체 검사 대상)
enum Walk {
    /// 걷기 한 번의 거리(pt)
    static let range: ClosedRange<CGFloat> = 60...240
    /// 지금 x에서 roll(0~1)로 고른 목표 x. 화면 안(창 왼쪽 끝 기준)으로 묶고, 막혀 30pt도 못 가면 반대쪽으로
    static func target(x: CGFloat, width: CGFloat, in v: CGRect, roll: Double) -> CGFloat {
        let lo = v.minX, hi = max(v.minX, v.maxX - width)
        let dist = range.lowerBound + CGFloat(roll.truncatingRemainder(dividingBy: 0.5) * 2) * (range.upperBound - range.lowerBound)
        let right = roll >= 0.5
        var t = min(max(x + (right ? dist : -dist), lo), hi)
        if abs(t - x) < 30 { t = min(max(x + (right ? -dist : dist), lo), hi) }
        return t
    }
}

/// 집중: 고른 시간마다 알리고, 그만둘 때까지 되풀이한다(사용자 결정 2026-12-22, 25분 고정을 바꿈).
/// 켜는 동안 캐릭터 알림 동작은 미루고 알약에 남은 시간. 모아 둔 알림은 울릴 때마다 보낸다
final class FocusSession {
    enum Event { case started, rang, stopped }
    static let shared = FocusSession()
    static let changed = Notification.Name("TaskyFocusChanged")
    static let range = 5...120, step = 5
    private static let key = "focusMinutes"
    /// 마지막에 고른 시간. 고른 적 없으면 nil
    static var chosen: Int? {
        get { (UserDefaults.standard.object(forKey: key) as? Int).map(snap) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    /// 5분 단위로 붙이고 범위 안으로
    static func snap(_ m: Int) -> Int { min(max(Int((Double(m) / Double(step)).rounded()) * step, range.lowerBound), range.upperBound) }

    private(set) var end: Date?
    private(set) var minutes = 25
    private var timer: Timer?
    var isOn: Bool { end != nil }
    var onEvent: (Event) -> Void = { _ in }

    func start(minutes: Int) {
        self.minutes = minutes
        next()
        onEvent(.started)
    }

    func stop() {
        guard isOn else { return }
        timer?.invalidate(); timer = nil
        end = nil
        NotificationCenter.default.post(name: Self.changed, object: nil)
        onEvent(.stopped)
    }

    /// 잠자는 동안 타이머는 멈춘다. 깨어나면 지난 것은 한 번만 울리고, 남은 것은 시각에 다시 맞춘다
    func resync(now: Date = Date()) {
        guard let end else { return }
        if end <= now { ring(); return }
        arm(end.timeIntervalSince(now))
        NotificationCenter.default.post(name: Self.changed, object: nil)   // 알약의 남은 시간을 바로 고친다
    }

    private func ring() { next(); onEvent(.rang) }

    /// 지금부터 다시 센다
    private func next() {
        let seconds = Double(minutes * 60)
        end = Date().addingTimeInterval(seconds)
        arm(seconds)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func arm(_ seconds: TimeInterval) {
        timer?.invalidate()
        timer = Ticker.once("집중 알림", seconds) { [weak self] _ in self?.ring() }
    }
}

/// 집중 시간 고르기: 막대를 끌어 고르고 시작(↩). ←→ 5분씩, Esc·바깥 클릭으로 닫힘
final class FocusPicker: NSObject {
    static let shared = FocusPicker()
    static let size = CGSize(width: 260, height: 118)
    private var panel: FloatingPanel?
    private var monitors: [Any] = []
    private var slider = NSSlider()
    private var label = NSTextField(labelWithString: "")
    private var onClose: () -> Void = {}
    var isOpen: Bool { panel != nil }

    func open(at frame: CGRect, onClose: @escaping () -> Void = {}) {
        close()
        self.onClose = onClose
        let p = FloatingPanel(size: Self.size)
        p.keyable = true
        p.level = .popUpMenu   // 세로 메뉴와 같은 이유(Dock 곰의 투명한 창보다 위)
        p.hasShadow = true
        p.appearance = Theme.current.appearance
        p.contentView = content()
        p.setFrame(frame, display: true)
        panel = p
        p.orderFrontRegardless()
        p.makeKey()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let self, e.window !== self.panel { self.close() }
                return e
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel else { return e }
                switch e.keyCode {
                case 53: self.close()                       // Esc
                case 36, 76: self.start()                   // ↩
                case 123: self.set(self.value - FocusSession.step)   // ←
                case 124: self.set(self.value + FocusSession.step)   // →
                default: return e
                }
                return nil
            },
        ].compactMap { $0 }
        // 키 창을 빼앗기면(다른 창에 입력 등) 닫힌다
        NotificationCenter.default.addObserver(self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: p)
    }

    func close() {
        guard let p = panel else { return }
        NotificationCenter.default.removeObserver(self)
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        panel = nil
        p.orderOut(nil)
        let c = onClose; onClose = {}
        c()
    }
    @objc private func resigned() { close() }

    /// 창 내용(자체 검사에서도 만든다)
    func content() -> NSView {
        let root = NSView(frame: CGRect(origin: .zero, size: Self.size))
        root.addSubview(LiquidGlassView(frame: root.bounds, cornerRadius: 16, theme: .current))
        label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .bold)
        label.frame = CGRect(x: 16, y: 82, width: 228, height: 22)
        slider = NSSlider(value: 25, minValue: Double(FocusSession.range.lowerBound), maxValue: Double(FocusSession.range.upperBound),
                          target: self, action: #selector(dragged))
        slider.isContinuous = true
        slider.setAccessibilityLabel("알림 간격(분)")
        slider.frame = CGRect(x: 14, y: 50, width: 232, height: 24)
        let hint = NSTextField(labelWithString: "그만둘 때까지 되풀이해요")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.frame = CGRect(x: 16, y: 18, width: 160, height: 15)
        let go = ClosureButton("시작") { [weak self] in self?.start() }
        go.controlSize = .regular; go.keyEquivalent = "\r"
        go.sizeToFit()
        go.setFrameOrigin(CGPoint(x: 246 - go.frame.width, y: 10))
        [label, slider, hint, go].forEach(root.addSubview)
        set(FocusSession.chosen ?? 25)
        return root
    }

    private var value: Int { FocusSession.snap(slider.integerValue) }
    private func set(_ m: Int) {
        slider.integerValue = FocusSession.snap(m)
        label.stringValue = "\(value)분마다 알림"
    }
    @objc private func dragged() { set(value) }

    private func start() {
        let m = value
        FocusSession.chosen = m
        close()
        FocusSession.shared.start(minutes: m)
    }
}
