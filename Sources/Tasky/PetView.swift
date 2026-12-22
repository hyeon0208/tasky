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
    /// 키 창이 아닐 때의 첫 클릭은 뷰에 따라 버려진다(설정 왼쪽 목록의 아이콘·여백, 처음 화면 카드). 먼저 키 창이 되어 첫 클릭부터 듣게 한다
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, keyable, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
    /// 펫을 따라다니던 창은 닫힐 때 떼어 낸다(붙어 있으면 펫이 앞으로 올 때 다시 나타난다)
    override func orderOut(_ sender: Any?) {
        parent?.removeChildWindow(self)
        super.orderOut(sender)
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

protocol PetViewDelegate: AnyObject {
    func petClicked()
    /// F34 12단계: 핀치로 크기
    func petMagnified(_ m: CGFloat)
    /// F34: 오른쪽 클릭(또는 control+클릭) → 세로 메뉴
    func petRightClicked()
    /// delta: 누른 곳부터 지금 커서까지(누적)
    func petDragged(by delta: CGVector)
    func petDragEnded()
    func petHover(_ inside: Bool)
    func petFilesEntered(_ urls: [URL])
    func petFilesDroppedOnBody()
    /// 링크나 글을 끌고 얼굴에 닿음 / 떠남 / 놓음(알림 예약)
    func petTextNear(_ near: Bool)
    func petTextDropped(_ item: LaterItem)
    func petRubbed()
}

/// 2D 깍지. 그리기만 맡고, 상태 판단은 AppController가 한다(나중에 3D로 바꿀 때 이 파일만 교체).
final class PetView: NSView {
    weak var delegate: PetViewDelegate?
    /// 정사각 창(캐릭터 그림·3D)인지, 120×84 콩깍지인지
    var isSquare: Bool { character?.resolve(.idle) != nil }
    var mirrored = false { didSet { needsDisplay = true } }
    /// F34 Dock 자리: 쉬는 동안 빼꼼 그림(머리와 앞발만)을 쓴다
    var peeking = false { didSet { if peeking != oldValue { needsLayout = true; show(); updateTrackingAreas() } } }
    /// F34: 잠 안 자기 켜짐 = 각성 얼굴(평소·시선·깜빡임·졸음 대신, 그림이 있을 때만)
    var awake = false { didSet { if awake != oldValue { show() } } }
    /// F34 Dock 자리: 창 아래에서 이만큼(pt)은 그리지 않는다. 독은 반투명이라 뒤에 두기만 하면 몸이 비쳐 보여서, 독 윗선 아래를 잘라 낸다
    var clipBelow: CGFloat = 0 {
        didSet {
            guard clipBelow != oldValue, let layer else { return }
            defer { updateTrackingAreas() }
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
    /// F34 알약 바: 내용(PillInfo), 펼침, 좌·우 짧은 알약, 테마
    struct Island: Equatable {
        var info = PillInfo()
        var expanded = false
        var short = false
        var dark = true
    }
    var island: Island? {
        didSet {
            guard island != oldValue else { return }
            (superview as? PetRoot)?.arrange()   // F34: 알약 뒤 유리 켜기·끄기
            effectLayer.isHidden = island != nil
            if (island == nil) != (oldValue == nil) { show() }   // F34: 알약 ↔ 몸 그림 바꾸기
            needsLayout = true
            needsDisplay = true
            updateTrackingAreas()
        }
    }
    /// 캐릭터가 그려지는 자리: 보통은 창 전체, 알약이면 작은 얼굴 칸
    private var iconRect: CGRect {
        guard let i = island else { return bounds }
        // F34: 머리 그림을 칸 안에서 정수 배율로(흐림 방지)
        let backing = window?.backingScaleFactor ?? 2
        let s = character?.head.map { Sprite.headPoints(cropPx: $0.size.width, slot: PillDraw.iconSlot, backing: backing) } ?? PillDraw.iconSlot
        if i.expanded { return CGRect(x: 14, y: bounds.maxY - PillDraw.headerHeight / 2 - s / 2, width: s, height: s) }
        let pad = min(8, max(2, (bounds.height - s) / 2))
        return CGRect(x: i.short && mirrored ? bounds.width - pad - s : pad, y: bounds.midY - s / 2, width: s, height: s)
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
        registerForDraggedTypes([.fileURL, .URL, .string])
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
        updateTrackingAreas()   // 얼굴 자리는 창 크기를 따라간다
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
        effectLayer.frame = Sprite.effectFrame(peekBody: peeking ? bodyUnit : nil, size: bounds.width)
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 파일 받기

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        draggedText = urls.isEmpty ? LaterItem.dropped(sender.draggingPasteboard) : nil
        guard !urls.isEmpty || draggedText != nil else { return [] }
        dragged = urls
        return draggingUpdated(sender)
    }
    /// 얼굴에 닿았을 때 한 번만 알린다(창의 빈 곳을 지나가면 아무 일도 없음)
    private var dragged: [URL] = []
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard hitRect.contains(convert(sender.draggingLocation, from: nil)) else { textNear = false; return [] }
        if draggedText != nil { textNear = true }
        if !dragged.isEmpty { let urls = dragged; dragged = []; delegate?.petFilesEntered(urls) }
        return .copy
    }
    private var draggedText: LaterItem?
    private var textNear = false { didSet { if textNear != oldValue { delegate?.petTextNear(textNear) } } }
    override func draggingExited(_ sender: NSDraggingInfo?) { textNear = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { textNear = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let i = draggedText { draggedText = nil; delegate?.petTextDropped(i); return true }
        delegate?.petFilesDroppedOnBody()
        return true
    }

    /// 커서와 클릭을 받는 곳: 보이는 얼굴만(창은 하트가 뜰 자리까지 있어 훨씬 크다). 독에 가린 부분도 뺀다. 알약이면 전체
    var hitRect: CGRect {
        let b = bodyUnit, r = CGRect(x: b.minX * bounds.width, y: b.minY * bounds.height, width: b.width * bounds.width, height: b.height * bounds.height)
        return r.intersection(CGRect(x: 0, y: clipBelow, width: bounds.width, height: max(0, bounds.height - clipBelow)))
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        hitRect.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: hitRect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self))
        // 영역이 줄어 커서가 밖에 남으면 나감 신호가 오지 않는다
        if hovering, let window, !hitRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { hoverEnded() }
    }
    private var hovering = false
    private func hoverEnded() {
        hovering = false
        lastRubX = nil
        delegate?.petHover(false)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let island { drawIsland(island) }
        // F28: 콩깍지 그림은 지웠다(캐릭터는 테디 하나)
    }

    /// 유리 알약(유리는 뒤 PetRoot가 깐다) + 내용(PillDraw)
    private func drawIsland(_ i: Island) {
        let r = bounds.insetBy(dx: 1, dy: 1), radius = min(r.width, r.height, 44) / 2
        let pill = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if !(superview is PetRoot) {   // 유리가 없을 때만 칠한다
            (i.dark ? NSColor(white: 0.08, alpha: 0.94) : NSColor(white: 1, alpha: 0.97)).setFill()
            pill.fill()
        }
        PillDraw.draw(i.info, in: bounds, icon: iconRect, expanded: i.expanded, short: i.short, mirrored: mirrored, dark: i.dark)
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
    var character: Character? { didSet { show(); updateBreathing(); updateTrackingAreas() } }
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
    /// Dock 빼꼼 시선(좌우 -2…2, 위 0…2)과 눈을 감은 순간
    private var gaze: (x: Int, up: Int) = (0, 0)
    private var blinking = false
    /// 귀·앞발 상태와 마지막으로 보인 표정(귀·앞발만 바꿔 다시 그릴 때)
    private var variant = PeekVariant.plain { didSet { if variant != oldValue { setFace(face) } } }
    private var face = Pose.idle
    /// 나오기·들어가기·귀·앞발 순서. 새 순서를 시작하면 앞의 것은 버린다
    private var playID = 0
    private(set) var moving = false
    private var walkTimer: Timer?

    // MARK: 클릭과 끌기

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let now = NSEvent.mouseLocation
        if !dragging, hypot(now.x - start.x, now.y - start.y) < Self.dragSlop { return }
        dragging = true
        // 잡은 곳에서 얼마나 왔는지(누적). 조각조각 더하면 창 좌표 반올림이 쌓여 커서가 캐릭터에서 멀어진다.
        delegate?.petDragged(by: CGVector(dx: now.x - start.x, dy: now.y - start.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil; dragging = false }
        if dragging { delegate?.petDragEnded(); return }
        // 바로 연다. 습관처럼 빠르게 두 번 누르면(0.25초) 둘째는 버린다(열렸다 바로 닫히지 않게)
        guard event.timestamp - lastClick > 0.25 else { return }
        lastClick = event.timestamp
        delegate?.petClicked()
    }
    private var lastClick: TimeInterval = -1
    /// 이만큼(pt) 움직여야 끌기. 누르다 손이 조금 떨려도 클릭으로 본다
    static let dragSlop: CGFloat = 8

    override func rightMouseDown(with event: NSEvent) { delegate?.petRightClicked() }
    override func magnify(with event: NSEvent) { delegate?.petMagnified(event.magnification) }

    // MARK: 호버와 쓰다듬기

    override func mouseEntered(with event: NSEvent) { hovering = true; delegate?.petHover(true) }
    override func mouseExited(with event: NSEvent) { hoverEnded() }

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
            case .pet, .converted, .jobDone, .jobWaiting: wiggle()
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
    /// 지금 보이는 얼굴 그림(자체 검사용)
    var faceImage: NSImage? { faceLayer.contents as? NSImage }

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
        let asked = pose
        face = asked
        var pose = pose
        if awake, island == nil, let c = character {
            let a: Pose? = switch pose {
            case .idle, .blink, .lookleft, .lookright, .sleep: .awake
            case .peek: .awakePeek
            default: nil
            }
            if let a, c.files[a] != nil { pose = a }
        }
        // Dock에서는 무슨 일이 있어도 빼꼼 얼굴(일어선 그림으로 바꾸지 않는다). 웃음·졸음은 감은 눈
        let peek = peeking && island == nil
        if peek, let f = character?.peekFace(awake: awake, closed: [.blink, .sleep, .happy].contains(asked), gaze: gaze, variant: variant) {
            faceLayer.contents = f
        } else {
            faceLayer.contents = island != nil ? character?.head : character?.image(peek ? (awake ? .awakePeek : .peek) : pose)   // F34: 알약에서는 머리 그림
        }
        CATransaction.commit()
    }

    private func show() {
        let s = transient ?? base
        let r = Reaction.of(s)
        setFace(r.pose)   // 빼꼼이면 setFace가 빼꼼 얼굴로 바꾼다(졸면 감은 눈)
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

    /// 들여보낼 때: 반복 작업을 모두 멈춘다(남으면 앱이 꺼질 때까지 돈다)
    func stopTimers() {
        transientWork?.cancel()
        playID += 1
        [blinkTimer, lookTimer, walkTimer].forEach { $0?.invalidate() }
        blinkTimer = nil; lookTimer = nil; walkTimer = nil
    }

    // MARK: Dock 모션(그림 픽셀 단위로 끊어 움직인다)

    private func run(_ steps: [(at: Double, act: () -> Void)], done: @escaping () -> Void = {}) {
        playID += 1
        let id = playID
        for (k, s) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + s.at) { [weak self] in
                guard let self, self.playID == id else { return }
                s.act()
                if k == steps.count - 1 { done() }
            }
        }
    }

    private var canPlay: Bool { peeking && island == nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 귀 쫑긋·앞발 톡톡. 나오거나 들어가는 중이면 하지 않는다
    func play(_ steps: [(at: Double, variant: PeekVariant)]) {
        guard canPlay, !moving else { return }
        run(steps.map { s in (s.at, { [weak self] in self?.variant = s.variant }) })
    }

    /// Dock 뒤에서 나오기·들어가기. 동작 줄이기면 바로 끝낸다
    func slide(_ steps: [(at: Double, down: CGFloat, gaze: (x: Int, up: Int))], done: @escaping () -> Void = {}) {
        guard canPlay else { sink(0); moving = false; done(); return }
        moving = true
        variant = .plain
        sink(steps[0].down)   // 창이 보이기 전에 숨은 자리부터
        run(steps.map { s in (s.at, { [weak self] in
            guard let self else { return }
            self.sink(s.down)
            self.gaze = s.gaze
            self.setFace(.idle)
        }) }) { [weak self] in self?.moving = false; done() }
    }

    /// 몸을 그림 픽셀만큼 아래로
    private func sink(_ px: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bodyLayer.setAffineTransform(CGAffineTransform(translationX: 0, y: -px * faceLayer.bounds.height / Sprite.art))
        CATransaction.commit()
    }

    /// F34 시선: 쉬는 동안 커서가 몸 옆으로 멀리 가면 그쪽을 보는 그림(그림이 있을 때만)
    private func scheduleLook() {
        lookTimer?.invalidate()
        lookTimer = nil
        looking = 0
        guard transient == nil, base == .idle, island == nil else { return }
        if peeking {   // Dock: 눈이 커서를 따라간다
            lookTimer = Ticker.every("Dock 시선", 0.1) { [weak self] _ in
                guard let self, let w = self.window, w.isVisible, self.transient == nil, self.base == .idle, !self.blinking, !self.moving else { return }
                let m = NSEvent.mouseLocation, f = w.frame, b = self.bodyUnit
                let g = Sprite.gaze(dx: m.x - (f.minX + b.midX * f.width), dy: m.y - (f.minY + b.midY * f.height), size: f.width)
                guard g != self.gaze else { return }
                self.gaze = g
                self.setFace(.idle)
            }
            return
        }
        guard              character?.files[.lookleft] != nil || character?.files[.lookright] != nil else { return }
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
        blinking = false
        guard transient == nil, base == .idle, character?.files[.blink] != nil else { return }
        blinkTimer = Ticker.once("눈 깜빡이기", .random(in: 3...8)) { [weak self] _ in
            guard let self, self.transient == nil, self.base == .idle else { return }
            self.blinking = true
            self.setFace(.blink)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.blinking = false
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
            let p = faceLayer.bounds.height / Sprite.art
            for a in peeking ? Sprite.peekAnims(m, p: p) : Sprite.anims(m, p: p) {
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
        case .breathe, .breatheSlow, .breatheRest: break   // 가만히 있을 때는 고정(사용자 의견 2026-12-08)
        case .hop: kf("transform.translation.y", [0, h * 0.1, 0], 0.35)
        case .jumpTwice: kf("transform.translation.y", [0, h * 0.14, 0, h * 0.08, 0], 0.8)
        case .sway: kf("transform.rotation.z", [0, 0.12, -0.12, 0.12, -0.12, 0], 1.1)
        case .squish:
            kf("transform.scale.y", [1, 0.78, 1.06, 1], 0.4)
            kf("transform.scale.x", [1, 1.15, 0.97, 1], 0.4)
        case .pendulum: kf("transform.rotation.z", [-0.12, 0.12], 0.6, forever: true, reverse: true)
        case .shake: kf("transform.translation.x", [0, -4, 4, -4, 4, -3, 3, 0], 0.5)
        case .wave: kf("transform.rotation.z", [0, 0.1, -0.1, 0.1, -0.1, 0], 1.5)
        }
    }
}
