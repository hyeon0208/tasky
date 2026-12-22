import AppKit

// 기능 목록 하나. 오른쪽 클릭 메뉴 · 메뉴 막대 · 기능 찾기 · 곰 누르기가 모두 여기서 이름과 동작을 찾는다.

struct Feature {
    let id: String, title: String, sub: String, symbol: String
    /// 찾을 말(옛 이름 포함). 화면에는 보이지 않는다
    var words: [String] = []
    /// 고르면 기능 찾기에 넣을 말(세부 목록이 있는 것)
    var list: String?
}

enum Actions {
    /// 기능 찾기 첫 화면의 순서
    static let groups: [(title: String, items: [Feature])] = [
        ("할 일", [
            Feature(id: "today", title: "투데이뷰", sub: "오늘 할 일과 일정 보기", symbol: "list.bullet", words: ["오늘", "할일", "일정", "todo"]),
            Feature(id: "board", title: "모든 할 일", sub: "카테고리별로 쌓아 둔 일", symbol: "square.grid.2x2", words: ["작업 보드", "카테고리", "board"]),
            Feature(id: "write", title: "할 일 적기", sub: "어느 앱에서든 바로", symbol: "plus", words: ["추가"]),
            Feature(id: "focus", title: "집중 타이머", sub: "정한 간격마다 알려 주기", symbol: "timer", words: ["타이머", "focus"]),
        ]),
        ("도구", [
            Feature(id: "clip", title: "복사한 기록", sub: "복사했던 것 다시 붙여넣기", symbol: "doc.on.clipboard", words: ["클립보드", "붙여넣기", "clipboard"]),
            Feature(id: "capture", title: "화면 캡처", sub: "영역·창·전체 화면 찍기", symbol: "camera.viewfinder", words: ["스크린샷", "찍기"], list: "캡처"),
            Feature(id: "captures", title: "오늘 찍은 캡처", sub: "다시 보고 복사하기", symbol: "photo.on.rectangle", words: ["스크린샷"]),
            Feature(id: "snap", title: "창 크기 맞추기", sub: "반, 4분의 1, 3분의 1로", symbol: "rectangle.split.2x1", words: ["창 정리", "snap"], list: "창 "),
            Feature(id: "drawer", title: "폴더 서랍", sub: "자주 쓰는 폴더 열기", symbol: "folder", words: ["파일"]),
        ]),
        ("자리와 Mac", [
            Feature(id: "away", title: "자리 비움 표시", sub: "쉬는 중이라고 화면에 띄우기", symbol: "signpost.right", words: ["팻말", "쉬는 중"]),
            Feature(id: "memo", title: "하던 일 메모", sub: "어디까지 했는지 한 줄 남기기", symbol: "note.text", words: ["기억"]),
            Feature(id: "sleep", title: "Mac 잠자기", sub: "계속 켜 두거나 시간 뒤 재우기", symbol: "cup.and.saucer", words: ["잠 안 자기", "커피", "카페인"]),
            Feature(id: "settings", title: "설정", sub: "", symbol: "gearshape", words: ["환경", "settings"]),
        ]),
    ]
    static let all = groups.flatMap(\.items)
    /// 세부 목록: 화면 캡처 3개와 창 크기 맞추기 21개
    static let subs: [Feature] =
        SnapAction.allCases.map { Feature(id: "snap." + $0.rawValue, title: "창 " + $0.title, sub: "", symbol: "rectangle.split.2x1") }
        + CaptureMode.allCases.map { Feature(id: "capture." + $0.rawValue, title: $0.title, sub: "", symbol: "camera.viewfinder") }

    /// 기능 찾기 오른쪽에 보일 단축키. 꺼져 있으면 '단축키 꺼짐'(여기서는 그대로 실행된다)
    static func key(_ id: String) -> String {
        let off = "단축키 꺼짐"
        func title(_ k: (code: UInt32, mods: UInt32)?) -> String { k.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "" }
        if let s = AppShortcut(rawValue: id) { return s.keyTitle }
        if id.hasPrefix("capture."), let m = CaptureMode(rawValue: String(id.dropFirst(8))) { return Capture.enabled ? title(m.key) : off }
        if id.hasPrefix("snap."), let a = SnapAction(rawValue: String(id.dropFirst(5))) { return SnapController.enabled ? title(a.key) : off }
        switch id {
        case "clip": return ClipWatcher.enabled ? title((HotKey.keyCode, HotKey.modifiers)) : off
        case "capture": return Capture.enabled ? title(CaptureMode.area.key) : off
        case "snap": return SnapController.enabled ? "⌃⌥" : off
        case "drawer": return PetController.drawerKeyTitle + " + 곰"
        default: return ""
        }
    }

    /// 오른쪽 클릭 메뉴 두 묶음. id는 순서 저장 이름(ringOrder)이라 바꾸지 않는다
    static let menu = [["today", "board", "write", "focus"], ["quickrun", "away", "awake", "pet", "settings"]]
    static func menuGroups(petTitle: String, _ run: @escaping (String) -> Void) -> [[MenuList.Item]] {
        menu.map { $0.map { id in
            let (title, symbol): (String, String) = switch id {
            case "quickrun": ("기능 찾기", "magnifyingglass")
            case "awake": (Awake.shared.isOn ? "계속 켜 두기 끄기" : "Mac 잠자기", "cup.and.saucer")
            case "pet": (petTitle, "pawprint")
            case "settings": ("설정…", "gearshape")
            case "focus": (FocusSession.shared.isOn ? "집중 그만두기" : "집중 타이머", "timer")
            default: all.first { $0.id == id }.map { ($0.title, $0.symbol) } ?? (id, "")
            }
            return MenuList.Item(id: id, title: title, symbol: symbol) { run(id == "awake" ? (Awake.shared.isOn ? "keep" : "sleep") : id) }
        } }
    }

    /// 곰 누르기(clickAction)의 저장값 → 할 일. 메뉴 칸과 따로 둔다(메뉴에서 뺀 기능도 열린다)
    static let clicks = ["today": "today", "write": "write", "quickrun": "quickrun", "drawer": "drawer", "capture": "captures", "awake": "keep", "settings": "settings"]

    /// 실제 동작(App이 연결). 두 번째 값은 누른 곰
    static var perform: (String, PetController?) -> Void = { _, _ in }
    /// App.perform이 아는 이름(자체 검사용)
    static let known = Set(all.map(\.id) + ["quickrun", "pet", "keep"])

    /// 곰(숨었으면 메뉴 막대 아이콘)의 자리. 새로 뜨는 창이 그 옆에 놓인다
    static var place: () -> (spot: Spot, body: CGRect, visible: CGRect) = {
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return (.menuBar, CGRect(x: v.maxX - 40, y: v.maxY, width: 24, height: 24), v)
    }
}
