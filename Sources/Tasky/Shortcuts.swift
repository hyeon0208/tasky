import AppKit
import Carbon.HIToolbox

// F34 11단계: 전역 단축키 4개(plan 1-3). ⌥+글자는 특수 문자 입력이라 ⌥⌘로 둔다.
// 시스템 단축키와 겹치면 걸지 않고 설정·메뉴 막대에 '겹침'으로 보인다.

enum AppShortcut: String, CaseIterable {
    case today, board, write, focus

    var title: String {
        switch self {
        case .today: return "투데이뷰"
        case .board: return "작업 보드"
        case .write: return "할 일 적기"
        case .focus: return "집중 시작"
        }
    }
    /// 처음 쓸 때만 메뉴 막대에 보이는 한 줄 설명(design 91)
    var hint: String {
        switch self {
        case .today: return "지금 할 일·일정을 한눈에, 바로 적기"
        case .board: return "카테고리별로 쌓아 두고 꺼내 쓰기"
        case .write: return "어느 앱에서든 바로"
        case .focus: return "캐릭터가 조용해지고 타이머가 돕니다"
        }
    }
    var symbol: String {
        switch self {
        case .today: return "list.bullet"
        case .board: return "square.grid.3x2"
        case .write: return "plus"
        case .focus: return "timer"
        }
    }
    var key: (code: UInt32, mods: UInt32) {
        let c: Int
        switch self {
        case .today: c = kVK_ANSI_T
        case .board: c = kVK_ANSI_B
        case .write: c = kVK_ANSI_N
        case .focus: c = kVK_ANSI_F
        }
        return (UInt32(c), UInt32(optionKey | cmdKey))
    }
    var keyTitle: String { HotKey.title(keyCode: key.code, modifiers: key.mods) }
    /// 메뉴 항목 옆 표시용(NSMenuItem keyEquivalent)
    var menuKey: String { ["today": "t", "board": "b", "write": "n", "focus": "f"][rawValue]! }
    private var hotKeyID: UInt32 { 340 + UInt32(Self.allCases.firstIndex(of: self)!) }

    /// 기능이 있는 것만 건다(집중은 12단계에서). 앱이 정한다
    static var actions: [AppShortcut: () -> Void] = [:]
    private(set) static var status: [AppShortcut: QuickRun.KeyStatus] = [:]

    /// 시스템 단축키와 겹치는 것(순수 계산, selftest)
    static func conflicts(_ list: [AppShortcut], system: [(code: UInt32, mods: UInt32)]) -> [AppShortcut] {
        list.filter { SystemHotKeys.conflicts($0.key, in: system) }
    }

    static func register() {
        let system = SystemHotKeys.load()
        let clash = Set(conflicts(allCases, system: system))
        for s in allCases {
            HotKey.shared.remove(id: s.hotKeyID)
            guard let run = actions[s] else { status[s] = .off; continue }
            if clash.contains(s) { status[s] = .system; continue }
            status[s] = HotKey.shared.add(id: s.hotKeyID, keyCode: s.key.code, modifiers: s.key.mods) { FirstUse.mark(s); run() } ? .ok : .taken
        }
    }

    /// 설정·메뉴에 보일 글: "⌥⌘T", 겹치면 뒤에 이유
    var statusTitle: String {
        switch Self.status[self] {
        case .system?: return keyTitle + "  겹침(시스템)"
        case .taken?: return keyTitle + "  겹침(다른 앱)"
        case .off?, nil: return keyTitle + "  (준비 중)"
        case .ok?: return keyTitle
        }
    }
}

/// 기능을 한 번 쓰면 메뉴 막대 설명이 사라진다. 설정에서 '설명 다시 보기'로 되살린다
enum FirstUse {
    private static func key(_ s: AppShortcut) -> String { "used." + s.rawValue }
    static func mark(_ s: AppShortcut) { UserDefaults.standard.set(true, forKey: key(s)) }
    /// 개발 확인용: `TASKY_SAMPLE_FIRST=1`이면 처음 실행처럼 보인다(저장값은 그대로)
    static let sample = ProcessInfo.processInfo.environment["TASKY_SAMPLE_FIRST"] != nil
    static func isNew(_ s: AppShortcut) -> Bool { sample || !UserDefaults.standard.bool(forKey: key(s)) }
    static func reset() { AppShortcut.allCases.forEach { UserDefaults.standard.removeObject(forKey: key($0)) } }
}

/// 메뉴 막대 메뉴 맨 위 상태 한 줄(design 90): 캐릭터 머리 + "작업 중 N" + 다음 일정
final class StatusHeaderView: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "")
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 280, height: 52))
        icon.frame = CGRect(x: 14, y: 8, width: 36, height: 36)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.frame = CGRect(x: 60, y: 26, width: 210, height: 18)
        title.font = .systemFont(ofSize: 13, weight: .bold)
        sub.frame = CGRect(x: 60, y: 9, width: 210, height: 16)
        sub.font = .systemFont(ofSize: 11.5); sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        [icon, title, sub].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(head: NSImage?, items: [TaskItem], now: Date = Date()) {
        icon.image = head
        icon.wantsLayer = true
        icon.layer?.magnificationFilter = .nearest   // 픽셀 그림 흐리지 않게
        let working = items.filter(\.working).count
        title.stringValue = TaskStore.anyOn ? "작업 중 \(working)" : "할 일·일정 꺼짐"
        let next = items.filter { $0.isEvent && ($0.date ?? .distantPast) > now }.min { $0.date! < $1.date! }
        let f = DateFormatter(); f.dateFormat = "H:mm"
        sub.stringValue = next.map { "다음 일정 \(f.string(from: $0.date!)) \($0.title)" } ?? "다음 일정 없음"
    }
}
