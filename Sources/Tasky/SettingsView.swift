import AppKit
import Carbon

/// 설정 '한영 전환과 키 반복'의 '바로 테스트' 칸: 지금 입력 소스(가/A)와 대문자 고정(⇪)을 보여 주고, 설정을 바꾸면 여기서 바로 쳐 본다.
/// 칸의 글자는 저장하지 않는다.
final class KeyTestField: NSView {
    private let badge = Badge()
    private let box = FieldBox("", placeholder: "한영 전환 키를 눌러 보세요", label: "여기서 쳐 보기")
    private var observer: Any?
    private var flagsMonitor: Any?
    private final class Badge: NSView {
        var text = "" { didSet { needsDisplay = true; setAccessibilityLabel("지금 입력 소스 " + text) } }
        override func draw(_ d: NSRect) {
            Style.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
            let t = Canvas.text(text, 14, Style.ink, .semibold), s = t.size()
            t.draw(at: CGPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2))
        }
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 280, height: 28))
        badge.frame = CGRect(x: 0, y: 0, width: 48, height: 28); badge.setAccessibilityElement(true)
        box.frame = CGRect(x: 54, y: 0, width: 226, height: 28)
        addSubview(badge); addSubview(box)
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.refresh()
            return e
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 설정 창을 닫을 때 감시를 푼다
    func stop() {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        observer = nil
        flagsMonitor = nil
    }

    private func refresh() {
        let korean = InputSources.currentIsKorean
        let caps = NSEvent.modifierFlags.contains(.capsLock)
        badge.text = (korean ? "가" : "A") + (caps ? "⇪" : "")
    }
}

final class CardButton: NSView {
    var onClick: () -> Void = {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}