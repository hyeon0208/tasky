import AppKit

/// 포커스를 가져가지 않는 투명 패널. 화면 밖으로 일부 나가 있을 수 있어야 해서 위치 보정을 끈다.
final class FloatingPanel: NSPanel {
    var keyable = false
    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
    }
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }
    /// 펫을 따라다니던 창은 닫힐 때 떼어 낸다(붙어 있으면 펫이 앞으로 올 때 다시 나타난다)
    override func orderOut(_ sender: Any?) {
        parent?.removeChildWindow(self)
        super.orderOut(sender)
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

protocol PetViewDelegate: AnyObject {
    func petClicked()
    /// F26: 두 번 누르기 → 빠른 실행
    func petDoubleClicked()
    /// delta: 누른 곳부터 지금 커서까지(누적)
    func petDragged(by delta: CGVector)
    func petDragEnded()
    func petHover(_ inside: Bool)
    func petFilesEntered(_ urls: [URL])
    func petFilesDroppedOnBody()
    func petRubbed()
}

/// 2D 깍지. 그리기만 맡고, 상태 판단은 AppController가 한다(나중에 3D로 바꿀 때 이 파일만 교체).
final class PetView: NSView {
    weak var delegate: PetViewDelegate?
    /// 정사각 창(캐릭터 그림·3D)인지, 120×84 콩깍지인지
    var isSquare: Bool { character?.resolve(.idle) != nil }
    var mirrored = false { didSet { needsDisplay = true } }
    /// F34 Dock 자리: 쉬는 동안 빼꼼 그림(머리와 앞발만)을 쓴다
    var peeking = false { didSet { if peeking != oldValue { show() } } }
    /// F34 Dock 자리: 창 아래에서 이만큼(pt)은 그리지 않는다. 독은 반투명이라 뒤에 두기만 하면 몸이 비쳐 보여서, 독 윗선 아래를 잘라 낸다
    var clipBelow: CGFloat = 0 {
        didSet {
            guard clipBelow != oldValue, let layer else { return }
            guard clipBelow > 0 else { layer.mask = nil; return }
            let m = layer.mask ?? CALayer()
            m.backgroundColor = NSColor.black.cgColor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            m.frame = CGRect(x: 0, y: clipBelow, width: bounds.width, height: max(0, bounds.height - clipBelow))
            CATransaction.commit()
            layer.mask = m
        }
    }

    /// F20 빼꼼 아일랜드: 붙었을 때 펫 창이 되는 알약의 내용. nil이면 보통 펫.
    struct Island: Equatable {
        var vertical: Bool, expanded: Bool
        var dots: [NSColor] = [], extra = 0
        var clock = "", line = "", lineColor: NSColor = .white
        var border: NSColor?
        /// F26: 접힌 가로 알약에 칩, 라이트·다크
        var glance = Glance()
        var dark = true
        /// F27 펼친 '미니 오늘' 줄(최대 3): 할 일·다음 일정
        var rows: [String] = []
    }
    var island: Island? {
        didSet {
            guard island != oldValue else { return }
            (superview as? PetRoot)?.arrange()   // F34: 알약 뒤 유리 켜기·끄기
            effectLayer.isHidden = island != nil
            if (island == nil) != (oldValue == nil) { show() }   // F34: 알약 ↔ 몸 그림 바꾸기
            needsLayout = true
            needsDisplay = true
        }
    }
    /// 캐릭터가 그려지는 자리: 보통은 창 전체, 알약이면 작은 얼굴 칸
    private var iconRect: CGRect {
        guard let i = island else { return bounds }
        // F34: 머리 그림을 칸 안에서 정수 배율로(흐림 방지)
        let backing = window?.backingScaleFactor ?? 2
        func fit(_ slot: CGFloat) -> CGFloat { character?.head.map { Sprite.headPoints(cropPx: $0.size.width, slot: slot, backing: backing) } ?? slot }
        if i.vertical && !i.expanded { let s = fit(26); return CGRect(x: (bounds.width - s) / 2, y: bounds.height - 4 - s, width: s, height: s) }
        let s = fit(i.expanded ? (i.vertical ? 52 : 48) : 26)
        return CGRect(x: max(4, min(8, (bounds.height - s) / 2)), y: bounds.midY - s / 2, width: s, height: s)
    }


    /// 내 차례 구슬 쪽으로 몸을 살짝 기울인다(-1 왼쪽 … 1 오른쪽, 0 똑바로). 동작 줄이기면 기울이지 않는다.
    func lean(_ toward: CGFloat) {
        let angle = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : -toward * 6 * .pi / 180
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        bodyLayer.setValue(angle, forKeyPath: "transform.rotation.z")
        CATransaction.commit()
    }
    /// 싱잉볼 쉼(F6): 호흡 애니메이션과 몸에 겹쳐 그린 작은 그릇
    var breathing = false { didSet { if breathing != oldValue { updateBreathing() } } }
    var holdingBowl = false { didSet { needsDisplay = true } }

    /// 10초 주기: 4초 들숨(1.08배) · 6초 날숨. 동작 줄이기면 크기 대신 밝기만.
    private func updateBreathing() {
        guard let layer else { return }
        layer.removeAnimation(forKey: "breath")
        guard breathing, character == nil else { return }   // 캐릭터는 바탕 상황(.rest)의 숨쉬기를 쓴다
        let a: CAKeyframeAnimation
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [1, 0.8, 1]
        } else {
            // 기준점을 바꾸지 않고 가운데를 중심으로 키운다(펫 위치가 움직이지 않게)
            let c = CGPoint(x: bounds.midX, y: bounds.midY)
            func scaled(_ s: CGFloat) -> CATransform3D {
                CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(c.x, c.y, 0), s, s, 1), -c.x, -c.y, 0)
            }
            a = CAKeyframeAnimation(keyPath: "transform")
            a.values = [scaled(1), scaled(1.08), scaled(1)].map { NSValue(caTransform3D: $0) }
        }
        a.keyTimes = [0, 0.4, 1]
        a.duration = 10
        a.repeatCount = .infinity
        layer.add(a, forKey: "breath")
    }

    /// 몸 안의 콩알(작업 상태 색). 최대 5개.
    var beans: [NSColor] = [] { didSet { needsDisplay = true } }
    /// F26 5차: AI 작업 유리 배지(곰 오른쪽 아래 발치). nil이면 숨김. 알약일 때는 알약이 점으로 보여 준다
    /// 펫마다 다른 몸 색: 민트·살구·라일락·크림
    var bodyColor = PetView.defaultColors[0] { didSet { needsDisplay = true } }
    static let defaultColors: [NSColor] = [
        NSColor(red: 0.80, green: 0.90, blue: 0.78, alpha: 1),
        NSColor(red: 0.98, green: 0.84, blue: 0.72, alpha: 1),
        NSColor(red: 0.86, green: 0.81, blue: 0.95, alpha: 1),
        NSColor(red: 0.97, green: 0.93, blue: 0.80, alpha: 1),
    ]

    private var downPoint: CGPoint?
    private var dragging = false
    private var lastRubX: CGFloat?
    private var rubDirection: CGFloat = 0
    private var rubTurns: [Date] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)   // 창 아래(발바닥)를 축으로 눌리고 뛴다
        faceLayer.contentsGravity = .resizeAspect
        faceLayer.magnificationFilter = .nearest   // F34: 픽셀 그림을 흐리지 않게
        effectLayer.contentsGravity = .resizeAspect
        bodyLayer.addSublayer(faceLayer)
        layer?.addSublayer(bodyLayer)
        layer?.addSublayer(effectLayer)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = iconRect
        bodyLayer.bounds = CGRect(origin: .zero, size: r.size)
        bodyLayer.position = CGPoint(x: r.midX, y: r.minY)
        faceLayer.bounds = bodyLayer.bounds   // 뒤집힌 상태에서도 맞도록 frame 대신 bounds·position
        // 그림의 바닥선(아래 12%)이 창 아래에 오도록 내린다
        let backing = window?.backingScaleFactor ?? 2   // F34: 화면 픽셀에 맞춰 흐림 방지
        faceLayer.position = CGPoint(x: Sprite.snap(r.width / 2, backing: backing), y: Sprite.snap(r.height / 2 - (island == nil ? r.height * Self.floor : 0), backing: backing))
        faceLayer.contentsScale = backing
        let e = bounds.width * 0.26
        effectLayer.frame = CGRect(x: bounds.width * 0.7, y: bounds.height * 0.72, width: e, height: e)
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 파일 받기

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return [] }
        delegate?.petFilesEntered(urls)
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        delegate?.petFilesDroppedOnBody()
        return true
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let island { drawIsland(island) }
        // F28: 콩깍지 그림은 지웠다(캐릭터는 테디 하나)
    }

    /// 유리 알약(유리는 뒤 PetRoot가 깐다) + (접힘) 칩 / (펼침) 시계·작업 한 줄
    private func drawIsland(_ i: Island) {
        let r = bounds.insetBy(dx: 1, dy: 1), radius = min(r.width, r.height, 44) / 2
        let pill = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if !(superview is PetRoot) {   // 유리가 없을 때만 칠한다
            (i.dark ? NSColor(white: 0.08, alpha: 0.94) : NSColor(white: 1, alpha: 0.97)).setFill()
            pill.fill()
        }
        let ink = i.dark ? NSColor.white : NSColor(white: 0.1, alpha: 1)
        if let b = i.border { b.setStroke(); pill.lineWidth = 2; pill.stroke() }
        let icon = iconRect
        if i.expanded {
            // F27 미니 오늘: 시계 · 요약 한 줄 · 할 일/일정 최대 3줄
            let x = icon.maxX + 10, w = bounds.width - x - 14
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            var y = bounds.maxY - 14 - 20
            NSAttributedString(string: i.clock, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .bold),
                                                            .foregroundColor: ink])
                .draw(in: CGRect(x: x, y: y, width: w, height: 20))
            y -= 17
            NSAttributedString(string: i.line, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                           .foregroundColor: i.lineColor, .paragraphStyle: para])
                .draw(in: CGRect(x: x, y: y, width: w, height: 15))
            for row in i.rows {
                y -= 19
                guard y > 6 else { break }
                ink.withAlphaComponent(0.35).setStroke()
                let c = NSBezierPath(ovalIn: CGRect(x: x, y: y + 3, width: 9, height: 9)); c.lineWidth = 1.2; c.stroke()
                NSAttributedString(string: row, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                            .foregroundColor: ink.withAlphaComponent(0.85), .paragraphStyle: para])
                    .draw(in: CGRect(x: x + 16, y: y, width: w - 16, height: 16))
            }
            return
        }
        // F26: 가로 알약은 칩 줄(할 일 수·다음 일정·상태 점)
        if !i.vertical {
            GlanceChips.draw(i.glance, at: CGPoint(x: icon.maxX + 6, y: bounds.midY - GlanceChips.height / 2), dark: i.dark)
            return
        }
        // F28: 옆 세로 알약도 할 일 수·다음 일정 시각을 위에서 아래로(위 알약의 칩과 같은 내용)
        if i.vertical {
            var y = icon.minY - 6
            let accent = i.dark ? NSColor(red: 0.45, green: 0.68, blue: 1, alpha: 1) : NSColor(red: 0.12, green: 0.39, blue: 0.92, alpha: 1)
            let para = NSMutableParagraphStyle(); para.alignment = .center
            func item(_ symbol: String, _ text: String, _ color: NSColor) {
                if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .bold).applying(.init(paletteColors: [color]))) {
                    y -= 12; img.draw(in: CGRect(x: bounds.midX - 6, y: y, width: 12, height: 12))
                }
                y -= 13
                NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold), .foregroundColor: color, .paragraphStyle: para])
                    .draw(in: CGRect(x: 0, y: y, width: bounds.width, height: 12))
                y -= 4
            }
            if i.glance.showsTasks { item("checkmark.square", "\(i.glance.tasks)", accent) }
            if let t = i.glance.next.split(separator: " ").first { item("calendar", String(t), ink) }
            if i.glance.showsTasks || !i.glance.next.isEmpty { return }
        }
        let d: CGFloat = 6, step: CGFloat = 10
        func spot(_ k: Int) -> CGPoint {
            i.vertical ? CGPoint(x: bounds.midX, y: icon.minY - 10 - CGFloat(k) * step)
                       : CGPoint(x: icon.maxX + 10 + CGFloat(k) * step, y: bounds.midY)
        }
        for (k, c) in i.dots.enumerated() {
            let p = spot(k)
            c.setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)).fill()
        }
        if i.extra > 0 {
            let t = NSAttributedString(string: "+\(i.extra)", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                                                                         .foregroundColor: ink.withAlphaComponent(0.7)])
            let p = spot(i.dots.count), sz = t.size()
            t.draw(at: CGPoint(x: i.vertical ? p.x - sz.width / 2 : p.x - 3, y: p.y - sz.height / 2))
        }
    }

    // MARK: 캐릭터 (F11)

    /// 그림의 바닥선(아래에서 12%)
    static let floor: CGFloat = 0.12
    /// 움직임을 받는 층(발바닥 축)과 그 안의 표정 그림, 머리 위 효과
    private let bodyLayer = CALayer()
    private let faceLayer = CALayer()
    private let effectLayer = CALayer()
    /// F28 13차 C+E: 지금 보여 주는 감정 그림. 바뀔 때마다 빛나는 입자 3개가 어긋나게 천천히 떠오르며 사라진다
    private var effectImage: NSImage?
    private func setEffect(_ img: NSImage?) {
        guard img !== effectImage else { return }
        effectImage = img
        effectLayer.contents = nil
        effectLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard let img else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let b = effectLayer.bounds
        let specs: [(dx: CGFloat, scale: CGFloat, delay: Double)] = reduce ? [(0, 1, 0)] : [(-0.2, 0.7, 0), (0.15, 1, 0.45), (-0.05, 0.85, 0.9)]
        for (i, sp) in specs.enumerated() {
            let l = CALayer()
            l.contents = img; l.contentsGravity = .resizeAspect
            let side = b.width * sp.scale
            l.frame = CGRect(x: b.midX - side / 2 + sp.dx * b.width, y: 0, width: side, height: side)
            l.opacity = 0
            effectLayer.addSublayer(l)
            let g = CAAnimationGroup()
            g.duration = reduce ? 1.2 : 3; g.beginTime = CACurrentMediaTime() + sp.delay
            g.repeatCount = .infinity; g.fillMode = .backwards
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let fade = CAKeyframeAnimation(keyPath: "opacity"); fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.2, 0.6, 1]
            if reduce { g.animations = [fade] } else {
                let rise = CABasicAnimation(keyPath: "position.y"); rise.byValue = b.height * 1.4
                let drift = CABasicAnimation(keyPath: "position.x"); drift.byValue = (i % 2 == 0 ? 1 : -1) * b.width * 0.15
                let sc = CAKeyframeAnimation(keyPath: "transform.scale"); sc.values = [0.4, 1, 1.1]; sc.keyTimes = [0, 0.25, 1]
                g.animations = [fade, rise, drift, sc]
            }
            l.add(g, forKey: "drift")
        }
    }
    var character: Character? { didSet { show(); updateBreathing() } }
    /// 바탕 상황. 잠깐 반응이 끝나면 이리로 돌아온다.
    var base: Situation = .idle { didSet { if base != oldValue, transient == nil { show() } } }
    /// 걷기 그림은 왼쪽을 보므로 오른쪽으로 걸을 때 뒤집는다
    var walkingRight = false
    private var transient: Situation?
    private var transientWork: DispatchWorkItem?
    private var blinkTimer: Timer?
    /// F34 시선 타이머와 지금 보는 쪽(-1 왼쪽 · 0 가운데 · 1 오른쪽)
    private var lookTimer: Timer?
    private var looking = 0
    private var walkTimer: Timer?

    // MARK: 클릭과 끌기

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let now = NSEvent.mouseLocation
        if !dragging, hypot(now.x - start.x, now.y - start.y) < 3 { return }
        dragging = true
        // 잡은 곳에서 얼마나 왔는지(누적). 조각조각 더하면 창 좌표 반올림이 쌓여 커서가 캐릭터에서 멀어진다.
        delegate?.petDragged(by: CGVector(dx: now.x - start.x, dy: now.y - start.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil; dragging = false }
        if dragging { delegate?.petDragEnded(); return }
        // F27: 한 번 = 원형 메뉴, 두 번 = 오늘 카드. 두 번 누르기는 0.22초 안에 다시 눌렀을 때만(시스템 간격보다 짧게)
        let now = ProcessInfo.processInfo.systemUptime
        if let pending = pendingClick, now - lastClickUp < Self.doubleClickWindow {
            pending.cancel(); pendingClick = nil
            delegate?.petDoubleClicked()
            return
        }
        lastClickUp = now
        let work = DispatchWorkItem { [weak self] in self?.pendingClick = nil; self?.delegate?.petClicked() }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleClickWindow, execute: work)
    }
    static let doubleClickWindow: TimeInterval = 0.22
    private var pendingClick: DispatchWorkItem?
    private var lastClickUp: TimeInterval = 0

    // MARK: 호버와 쓰다듬기

    override func mouseEntered(with event: NSEvent) { delegate?.petHover(true) }
    override func mouseExited(with event: NSEvent) {
        lastRubX = nil
        delegate?.petHover(false)
    }

    /// 버튼을 누르지 않고 좌우로 문지르면 쓰다듬기. 0.8초 안에 방향이 3번 바뀌면 인정.
    override func mouseMoved(with event: NSEvent) {
        let x = event.locationInWindow.x
        defer { lastRubX = x }
        guard let last = lastRubX, abs(x - last) > 2 else { return }
        let dir: CGFloat = x > last ? 1 : -1
        if rubDirection != 0, dir != rubDirection {
            let now = Date()
            rubTurns = rubTurns.filter { now.timeIntervalSince($0) < 0.8 } + [now]
            if rubTurns.count >= 3 { rubTurns = []; delegate?.petRubbed() }
        }
        rubDirection = dir
    }

    /// 귀환 브리핑(F8): 앞쪽 위에 둥근 손을 보이고 1.5초 동안 세 번 흔든다(손 모양은 에셋 받으면 교체)
    func waveHand() {
        guard let layer else { return }
        let s = bounds.width / 120
        let r = 9 * s
        // 눈이 있는 쪽(앞쪽) 위, 펫 창 안에 들어오게
        let cx = (mirrored ? 120 - 14 : 14) * s, cy = 64 * s
        let hand = CAShapeLayer()
        hand.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
        hand.anchorPoint = CGPoint(x: 0.5, y: 0)       // 손목(아래)을 축으로 흔든다
        hand.position = CGPoint(x: cx, y: cy - r)
        hand.path = CGPath(ellipseIn: hand.bounds, transform: nil)
        hand.fillColor = bodyColor.cgColor
        hand.strokeColor = NSColor(red: 0.23, green: 0.45, blue: 0.27, alpha: 1).cgColor
        hand.lineWidth = 2 * s
        layer.addSublayer(hand)
        CATransaction.begin()
        CATransaction.setCompletionBlock { hand.removeFromSuperlayer() }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1; a.toValue = 1; a.duration = 1.5
            hand.add(a, forKey: "show")
        } else {
            let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let t = CGFloat.pi / 7
            a.values = [0, t, -t, t, -t, t, 0]
            a.duration = 1.5
            hand.add(a, forKey: "wave")
        }
        CATransaction.commit()
    }

    func wiggle() {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
        a.values = [1, 0.88, 1.06, 0.97, 1]
        a.duration = 0.45
        layer.add(a, forKey: "wiggle")
    }
}

extension PetView {
    /// 상황에 맞는 표정·움직임·효과. 캐릭터 그림이 없으면 지금의 콩깍지 반응을 한다.
    func react(_ s: Situation) {
        let r = Reaction.of(s)
        guard character?.resolve(r.pose) != nil else {
            switch s {
            case .briefing: waveHand()
            case .pet, .converted, .jobDone, .jobWaiting, .jobFailed: wiggle()
            default: break
            }
            if r.seconds == 0 { base = s }
            return
        }
        guard r.seconds > 0 else {
            // 바탕 상황은 하던 잠깐 반응을 끊는다(삐친 채로 끌려가지 않게)
            transientWork?.cancel()
            transient = nil
            if base == s { show() } else { base = s }
            return
        }
        transientWork?.cancel()
        transient = s
        show()
        let work = DispatchWorkItem { [weak self] in self?.transient = nil; self?.show() }
        transientWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + r.seconds, execute: work)
    }

    /// 창 안에서 몸이 차지하는 부분(0...1). 캐릭터는 그림을 바닥선만큼 내려 그린 만큼 옮긴다.
    var bodyUnit: CGRect {
        if island != nil { return CGRect(x: 0, y: 0, width: 1, height: 1) }   // 알약 전체가 몸
        guard let character, character.resolve(.idle) != nil else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let b = character.bodyRect(peeking ? .peek : .idle).offsetBy(dx: 0, dy: -Self.floor)
        return b.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// 지금 캐릭터 그림을 보여 주고 있는지(아니면 콩깍지)
    var showsCharacter: Bool { faceLayer.contents != nil }

    /// 표정은 그대로 두고 효과만 잠깐(싱잉볼을 칠 때 음표)
    func flash(_ effect: Effect) {
        guard showsCharacter else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setEffect(effect.image)
        CATransaction.commit()
        let shown = effectImage
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self, self.effectImage === shown else { return }
            self.setEffect(self.showsCharacter ? Reaction.of(self.transient ?? self.base).effect?.image : nil)
        }
    }

    private func setFace(_ pose: Pose) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        faceLayer.contents = island != nil ? character?.head : character?.image(pose)   // F34: 알약에서는 머리 그림
        CATransaction.commit()
    }

    private func show() {
        let s = transient ?? base
        let r = Reaction.of(s)
        setFace(peeking && transient == nil && (r.pose == .idle || r.pose == .sleep) ? .peek : r.pose)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let flip = (s == .walk && walkingRight) || r.motion == .turn
        faceLayer.setAffineTransform(flip ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        setEffect(faceLayer.contents == nil ? nil : r.effect?.image)
        CATransaction.commit()
        needsDisplay = true
        animate(faceLayer.contents == nil ? .none : r.motion)
        walkTimer?.invalidate()
        walkTimer = nil
        if s == .walk, faceLayer.contents != nil {
            var second = false
            walkTimer = Ticker.every("걷는 그림 바꾸기", 0.3) { [weak self] _ in
                second.toggle()
                self?.setFace(second ? .walk2 : .walk1)
            }
        }
        scheduleBlink()
        scheduleLook()
    }

    /// F34 시선: 쉬는 동안 커서가 몸 옆으로 멀리 가면 그쪽을 보는 그림(그림이 있을 때만)
    private func scheduleLook() {
        lookTimer?.invalidate()
        lookTimer = nil
        looking = 0
        guard transient == nil, base == .idle, island == nil, !peeking,
              character?.files[.lookleft] != nil || character?.files[.lookright] != nil else { return }
        lookTimer = Ticker.every("커서 쪽 보기", 0.25) { [weak self] _ in
            guard let self, let w = self.window, self.transient == nil, self.base == .idle else { return }
            let l = Sprite.look(cursorX: NSEvent.mouseLocation.x, body: w.frame)
            guard l != self.looking else { return }
            self.looking = l
            self.setFace(l < 0 ? .lookleft : l > 0 ? .lookright : .idle)
        }
    }

    /// 대기 중 3~8초마다 0.15초 눈 감기
    private func scheduleBlink() {
        blinkTimer?.invalidate()
        guard transient == nil, base == .idle, !peeking, character?.files[.blink] != nil else { return }
        blinkTimer = Ticker.once("눈 깜빡이기", .random(in: 3...8)) { [weak self] _ in
            guard let self, self.transient == nil, self.base == .idle else { return }
            self.setFace(.blink)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.transient == nil, self.base == .idle else { return }
                self.setFace(self.looking < 0 ? .lookleft : self.looking > 0 ? .lookright : .idle)
                self.scheduleBlink()
            }
        }
    }

    /// 동작 줄이기면 표정만 바뀌고 움직이지 않는다
    private func animate(_ m: Motion) {
        bodyLayer.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // F34: 픽셀 그림은 그림 픽셀 단위로 옮기기만 한다(늘이기·회전은 픽셀이 뭉개짐)
        if island == nil, character != nil {
            for a in Sprite.anims(m, p: faceLayer.bounds.height / Sprite.art) {
                let k = CAKeyframeAnimation(keyPath: a.path)
                k.values = a.values
                k.duration = a.duration
                if a.discrete { k.calculationMode = .discrete } else { k.timingFunction = CAMediaTimingFunction(name: .easeOut) }
                if a.forever { k.repeatCount = .infinity }
                bodyLayer.add(k, forKey: a.path)
            }
            return
        }
        let h = bounds.height
        func kf(_ path: String, _ values: [CGFloat], _ duration: Double, times: [NSNumber]? = nil,
                forever: Bool = false, reverse: Bool = false) {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = values
            a.keyTimes = times
            a.duration = duration
            a.autoreverses = reverse
            if forever { a.repeatCount = .infinity }
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bodyLayer.add(a, forKey: path)
        }
        switch m {
        case .none, .turn: break
        case .breathe: kf("transform.scale.y", [1, 1.025, 1], 4, forever: true)
        case .breatheSlow: kf("transform.scale.y", [1, 1.035, 1], 6, forever: true)
        case .breatheRest: kf("transform.scale.y", [1, 1.06, 1], 10, times: [0, 0.4, 1], forever: true)   // 4초 들숨·6초 날숨
        case .hop: kf("transform.translation.y", [0, h * 0.1, 0], 0.35)
        case .jumpTwice: kf("transform.translation.y", [0, h * 0.14, 0, h * 0.08, 0], 0.8)
        case .sway: kf("transform.rotation.z", [0, 0.12, -0.12, 0.12, -0.12, 0], 1.1)
        case .squish:
            kf("transform.scale.y", [1, 0.78, 1.06, 1], 0.4)
            kf("transform.scale.x", [1, 1.15, 0.97, 1], 0.4)
        case .pendulum: kf("transform.rotation.z", [-0.12, 0.12], 0.6, forever: true, reverse: true)
        case .shake: kf("transform.translation.x", [0, -4, 4, -4, 4, -3, 3, 0], 0.5)
        case .chew: kf("transform.scale.y", [1, 0.93, 1], 0.28, forever: true)
        case .stretch: kf("transform.scale.y", [1, 1.1], 0.5, forever: true, reverse: true)
        case .wave: kf("transform.rotation.z", [0, 0.1, -0.1, 0.1, -0.1, 0], 1.5)
        case .walk: kf("transform.translation.y", [0, 3, 0], 0.3, forever: true)
        }
    }
}
