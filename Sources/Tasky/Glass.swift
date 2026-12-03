import AppKit

struct Slot {
    let title: String
    let symbol: String
    /// 숫자 배지(기다리는 작업 수 등)
    var badge: Int? = nil
    /// 칸 순서 저장용 이름(F21). 빈 문자열이면 옮길 수 없는 칸
    var id = ""
    /// F26: 아이콘 색(없으면 기본 글자색)
    var color: NSColor? = nil
    let action: () -> Void
}

/// F21 칸 순서(세로 메뉴가 이어받음)(순수 계산, 자체 검사 대상)
enum RingOrder {
    static let key = "ringOrder"
    /// 저장한 순서대로 정렬. 저장에 없는 칸은 기본 순서에서 바로 앞 칸 뒤에 끼우고, 없어진 칸은 무시한다.
    static func apply(saved: [String], ids: [String]) -> [String] {
        var out = saved.filter(ids.contains)
        for (i, id) in ids.enumerated() where !out.contains(id) {
            let prev = ids[..<i].last(where: out.contains)
            out.insert(id, at: prev.map { out.firstIndex(of: $0)! + 1 } ?? 0)
        }
        return out
    }
    static func move<T>(_ a: [T], from: Int, to: Int) -> [T] {
        var a = a
        a.insert(a.remove(at: from), at: to)
        return a
    }
}

/// macOS 26 이상에만 있는 시스템 유리. 지금 SDK(15)에는 없어 이름으로 찾는다.
let systemGlass = NSClassFromString("NSGlassEffectView") as? NSView.Type

/// 유리 바탕: 시스템 유리가 있으면 그것, 없으면 뒤 흐림
func makeGlass(cornerRadius: CGFloat, frame: CGRect) -> NSView {
    if let cls = systemGlass {
        let g = cls.init(frame: frame)
        g.setValue(cornerRadius, forKey: "cornerRadius")
        return g
    }
    let v = NSVisualEffectView(frame: frame)
    v.material = .popover
    v.blendingMode = .behindWindow
    v.state = .active
    v.wantsLayer = true
    v.layer?.cornerRadius = cornerRadius
    v.layer?.masksToBounds = true
    return v
}

/// 앱 리소스 묶음. Bundle.module은 묶음을 못 찾으면 앱을 멈추므로 직접 찾는다(.build 밖으로 옮겨도 안전)
enum Resources {
    static let bundle = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0?.appendingPathComponent("Tasky_Tasky.bundle") }
        .compactMap(Bundle.init(url:)).first
}
