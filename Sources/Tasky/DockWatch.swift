import AppKit

/// F34 독 지켜보기(권한 없음). 독 설정(자동 가리기·위치·아이콘 크기)과, 자동 가리기일 때 독이 지금 올라와 있는지.
/// 독이 올라오면 Dock 프로세스의 레벨 20 창이 화면 창 목록에 나타나고 숨으면 사라진다(1단계 시험, plan 5-1).
enum DockWatch {
    static let changed = Notification.Name("TaskyDockChanged")
    private(set) static var info = DockInfo.read()
    private static var timer: Timer?

    /// 독 자리에 펫이 있을 때만 켠다(아니면 타이머 없음)
    static func setNeeded(_ on: Bool) {
        guard on != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard on else { return }
        refresh()
        timer = Ticker.every("독 올라옴 보기", 0.25) { _ in refresh() }
    }

    static func refresh() {
        var i = DockInfo.read()
        i.shown = !i.autohide || dockWindowOnScreen()
        guard i != info else { return }
        info = i
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static func dockWindowOnScreen() -> Bool {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerName as String] as? String) == "Dock" && ($0[kCGWindowLayer as String] as? Int) == level }
    }

    /// 펫 창을 독 바로 아래 층에 둔다(독이 위를 덮음)
    static let behindLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)

    /// 독 윗선 y. 자동 가리기가 아니면 쓸 수 있는 영역 아래 끝(정확), 자동 가리기면 아이콘 크기로 어림.
    static func top(of screen: NSScreen) -> CGFloat {
        let full = screen.frame, v = screen.visibleFrame
        if !info.autohide, v.minY > full.minY { return v.minY }
        return full.minY + info.height
    }
}
