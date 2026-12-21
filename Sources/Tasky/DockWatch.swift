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
        timer = Ticker.every("독 올라옴 보기", 0.25) { _ in refresh() }
        refresh()   // 타이머를 먼저 둔다: 여기서 알림을 받은 펫이 다시 setNeeded를 부르면 타이머가 둘이 된다
    }

    static func refresh() {
        var i = DockInfo.read()
        i.shownOn = i.autohide ? dockWindowScreen() : nil
        guard i != info else { return }
        info = i
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// 올라온 독 창의 자리(창 크기 = 그 모니터 전체). 창 목록은 왼쪽 위 기준이라 AppKit 좌표로 바꾼다
    private static func dockWindowScreen() -> CGRect? {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Dock" && ($0[kCGWindowLayer as String] as? Int) == level }),
              let bounds = w[kCGWindowBounds as String], let b = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { return nil }
        return CGRect(x: b.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - b.maxY, width: b.width, height: b.height)
    }

    /// 펫 창을 독 바로 아래 층에 둔다(독이 위를 덮음)
    static let behindLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)

    static func absent(on screen: NSScreen) -> Bool { info.absent(full: screen.frame, visible: screen.visibleFrame) }

    /// 독 윗선 y. 자동 가리기가 아니면 쓸 수 있는 영역 아래 끝(정확), 자동 가리기면 아이콘 크기로 어림.
    static func top(of screen: NSScreen) -> CGFloat {
        let full = screen.frame, v = screen.visibleFrame
        if !info.autohide, v.minY > full.minY { return v.minY }
        return full.minY + info.height
    }
}
