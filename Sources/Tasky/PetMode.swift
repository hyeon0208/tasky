import AppKit

// F34 12단계: 펫 모드(바탕화면 걷기)와 집중 25분(plan 1-5).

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

/// 집중 25분 고정(길이 설정 없음). 켜는 동안 캐릭터 알림 동작은 미루고, 알약에 남은 시간, 끝나면 알림 동작
final class FocusSession {
    static let shared = FocusSession()
    static let minutes = 25
    static let changed = Notification.Name("TaskyFocusChanged")
    private(set) var end: Date?
    private var timer: Timer?
    var isOn: Bool { end.map { $0 > Date() } ?? false }
    /// 끝까지 갔을 때(그만두기 아님)
    var onFinish: () -> Void = {}

    func toggle() { FirstUse.mark(.focus); isOn ? stop() : start() }

    func start() {
        end = Date().addingTimeInterval(Double(Self.minutes * 60))
        timer?.invalidate()
        timer = Ticker.once("집중 끝", Double(Self.minutes * 60)) { [weak self] _ in
            self?.finish(completed: true)
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func stop() { finish(completed: false) }

    private func finish(completed: Bool) {
        timer?.invalidate(); timer = nil
        guard end != nil else { return }
        end = nil
        NotificationCenter.default.post(name: Self.changed, object: nil)
        if completed { onFinish() }
    }
}
