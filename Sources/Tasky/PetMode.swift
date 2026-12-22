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

/// 집중 타이머가 울릴 때 나는 소리. rawValue는 저장값이자 소리 파일 이름이라 바꾸지 않는다
enum FocusSound: String, CaseIterable {
    case ting, tok, dudung, totong, kungting
    static let key = "focusSound"
    private static var playing: NSSound?
    static var chosen: FocusSound {
        get { UserDefaults.standard.string(forKey: key).flatMap(FocusSound.init) ?? .ting }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
    var title: String {
        switch self {
        case .ting: "띠링"
        case .tok: "똑"
        case .dudung: "두둥"
        case .totong: "토도통"
        case .kungting: "쿵띵"
        }
    }
    var sound: NSSound? { Resources.bundle?.url(forResource: "alarm-" + rawValue, withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: true) } }
    func play() { Self.playing?.stop(); Self.playing = sound; Self.playing?.play() }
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
