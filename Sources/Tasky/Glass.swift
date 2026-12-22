import AppKit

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

/// 화면 색: 어두운 / 밝은 / 시스템 따라가기. 앱 전체에 `NSApp.appearance`로 한 번에 적용한다.
enum Theme: String, CaseIterable {
    case dark, light, system
    static let key = "theme"
    static let changedNote = Notification.Name("TaskyThemeChanged")
    /// 사용자가 고른 값
    static var choice: Theme {
        get { Theme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .dark }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
        }
    }
    /// 지금 보이는 색(dark 아니면 light)
    static var current: Theme {
        choice == .system ? (Style.isDark(NSApplication.shared.effectiveAppearance) ? .dark : .light) : choice
    }
    /// 고른 값이 없을 때 처음 한 번 저장할 값: 이미 쓰던 사람은 지금까지의 기본값(어두운), 새 사용자는 시스템 따라가기
    static func initial(saved: String?, usedBefore: Bool) -> Theme? { saved == nil ? (usedBefore ? .dark : .system) : nil }
    private static func apply() {
        NSApp.appearance = choice.appearance
        NotificationCenter.default.post(name: changedNote, object: nil)
    }
    private static var watching: [Any] = []
    /// 앱을 켤 때 한 번: 화면 색을 적용하고, 시스템 색이나 접근성 설정이 바뀌면 열린 창에 알린다
    static func start() {
        apply()
        watching = [
            NSApp.observe(\.effectiveAppearance) { _, _ in
                DispatchQueue.main.async { if choice == .system { NotificationCenter.default.post(name: changedNote, object: nil) } }
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: changedNote, object: nil)
            },
        ]
    }
    var title: String { switch self { case .dark: "어두운"; case .light: "밝은"; case .system: "시스템 따라가기" } }
    var appearance: NSAppearance? { self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
    /// 시스템 유리 위 틴트 55%: 흰 배경 위 흰 글도 4.5:1을 넘는다(design.md '색 토큰')
    var tint: NSColor { NSColor(white: self == .dark ? 0 : 1, alpha: 0.55) }
    /// NSGlassEffectView style: 둘 다 clear(1). regular(0)는 어두운 바탕 위에서 회색 판으로 보였다(2026-12-04 캡처)
    var glassStyle: Int { 1 }
    var ink: NSColor { Style.solid ? Style.rgb(Style.hex(.ink)[(self == .dark ? 1 : 0) + (Style.moreContrast ? 2 : 0)]) : self == .dark ? .white : NSColor(white: 0.1, alpha: 1) }
    /// 스킬 B 림 라이트(inset 1px 1px)·반대쪽 옅은 림(inset -1px -1px)·135° 광택 시작 세기
    var rim: CGFloat { self == .dark ? 0.35 : 0.6 }
    var sheen: CGFloat { self == .dark ? 0.10 : 0.22 }
}

/// F34 리퀴드 글래스(liquid-glass 스킬 B를 AppKit으로): 시스템 유리(흐림·채도) + 135° 광택 + 림 라이트(왼쪽 위 밝게, 오른쪽 아래 옅게).
/// 굴절은 없다: 다른 앱 위에 뜬 창의 시스템 유리는 뒤를 흐리게만 한다(2026-12-04 시험, plan 5-6).
/// 그림자는 창(hasShadow)이 맡는다.
final class LiquidGlassView: NSView {
    private let base: NSView
    private let sheenLayer = CAGradientLayer()
    private let rimLight = CAShapeLayer(), rimDark = CAShapeLayer(), clip = CAShapeLayer()
    var cornerRadius: CGFloat { didSet { if cornerRadius != oldValue { needsLayout = true } } }
    var theme: Theme { didSet { if theme != oldValue { applyTheme() } } }
    /// '투명도 줄이기'·'대비 높이기'면 유리 대신 이 불투명 바탕
    private let solid = SolidView(frame: .zero, cornerRadius: 0)
    private var note: Any?

    init(frame: CGRect, cornerRadius: CGFloat, theme: Theme) {
        self.cornerRadius = cornerRadius
        self.theme = theme
        if let cls = systemGlass {
            base = cls.init(frame: CGRect(origin: .zero, size: frame.size))
        } else {   // macOS 26 아래: 뒤 흐림
            let v = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
            v.blendingMode = .behindWindow
            v.state = .active
            v.wantsLayer = true
            v.layer?.masksToBounds = true
            base = v
        }
        super.init(frame: frame)
        wantsLayer = true
        base.autoresizingMask = [.width, .height]
        addSubview(base)
        solid.frame = bounds
        addSubview(solid)
        let over = NSView(frame: bounds)   // 광택·림은 유리 위 층
        over.autoresizingMask = [.width, .height]
        over.wantsLayer = true
        sheenLayer.startPoint = CGPoint(x: 0, y: 1)   // 왼쪽 위 → 오른쪽 아래(135°)
        sheenLayer.endPoint = CGPoint(x: 1, y: 0)
        sheenLayer.locations = [0, 0.6]
        sheenLayer.mask = clip
        over.layer?.addSublayer(sheenLayer)
        for l in [rimLight, rimDark] {
            l.fillRule = .evenOdd
            over.layer?.addSublayer(l)
        }
        addSubview(over)
        applyTheme()
        note = NotificationCenter.default.addObserver(forName: Theme.changedNote, object: nil, queue: .main) { [weak self] _ in
            self?.theme = .current
            self?.applyTheme()   // 색이 같아도 접근성 설정이 바뀌었을 수 있다
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let note { NotificationCenter.default.removeObserver(note) } }

    private func applyTheme() {
        appearance = theme.appearance
        base.isHidden = Style.solid
        solid.isHidden = !Style.solid
        [sheenLayer, rimLight, rimDark].forEach { $0.isHidden = Style.solid }
        if systemGlass != nil {
            base.setValue(theme.glassStyle, forKey: "style")
            base.setValue(theme.tint, forKey: "tintColor")
        } else if let v = base as? NSVisualEffectView {
            v.material = theme == .dark ? .hudWindow : .popover
            v.layer?.backgroundColor = theme.tint.cgColor
        }
        sheenLayer.colors = [NSColor(white: 1, alpha: theme.sheen).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        rimLight.fillColor = NSColor(white: 1, alpha: theme.rim).cgColor
        rimDark.fillColor = NSColor(white: 1, alpha: 0.12).cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds, r = min(cornerRadius, b.width / 2, b.height / 2)
        if systemGlass != nil { base.setValue(r, forKey: "cornerRadius") } else { base.layer?.cornerRadius = r }
        solid.layer?.cornerRadius = r
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let shape = CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil)
        sheenLayer.frame = b
        clip.path = shape
        // inset 그림자처럼: 모양을 (dx, dy) 옮긴 구멍 밖 = 1px 띠, 원래 모양으로 자른다
        for (l, dx, dy) in [(rimLight, 1.0, -1.0), (rimDark, -1.0, 1.0)] {
            let m = CGMutablePath()
            m.addRect(b.insetBy(dx: -4, dy: -4))
            m.addRoundedRect(in: b.offsetBy(dx: dx, dy: dy), cornerWidth: r, cornerHeight: r)
            l.frame = b
            l.path = m
            let c = CAShapeLayer(); c.path = shape
            l.mask = c
        }
        CATransaction.commit()
    }
}

/// 유리 바탕. `theme`을 주면 리퀴드 글래스(LiquidGlassView), 없으면 예전 그대로 시스템 유리/뒤 흐림만
func makeGlass(cornerRadius: CGFloat, frame: CGRect, theme: Theme? = nil) -> NSView {
    if let theme { return LiquidGlassView(frame: frame, cornerRadius: cornerRadius, theme: theme) }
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

/// F34 펫 창 바탕: 알약일 때만 PetView 뒤에 유리를 깐다(PetView는 그림을 자기 층에 그려서 유리를 뒤에 따로 둔다)
final class PetRoot: NSView {
    let petView: PetView
    private let glass: LiquidGlassView
    init(petView: PetView) {
        self.petView = petView
        glass = LiquidGlassView(frame: petView.bounds, cornerRadius: 0, theme: .current)
        super.init(frame: petView.frame)
        petView.autoresizingMask = [.width, .height]
        glass.isHidden = true
        addSubview(glass)
        addSubview(petView)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        arrange()
    }
    override func layout() {
        super.layout()
        arrange()
    }
    /// PetView.drawIsland의 알약 모양과 같게
    func arrange() {
        let on = petView.island != nil
        glass.isHidden = !on
        if window?.hasShadow != on { window?.hasShadow = on }   // 알약만 그림자(스킬 B: 아래로 퍼지는 그림자)
        guard on else { return }
        let r = bounds.insetBy(dx: 1, dy: 1)
        glass.frame = r
        glass.cornerRadius = min(r.width, r.height, 44) / 2
        glass.theme = .current
        window?.invalidateShadow()
    }
}

/// 앱 리소스 묶음. Bundle.module은 묶음을 못 찾으면 앱을 멈추므로 직접 찾는다(.build 밖으로 옮겨도 안전)
enum Resources {
    static let bundle = [Bundle.main.resourceURL, Bundle.main.bundleURL].compactMap { $0?.appendingPathComponent("Tasky_Tasky.bundle") }
        .compactMap(Bundle.init(url:)).first
}
