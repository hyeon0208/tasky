import AppKit
import EventKit
import Quartz
import Carbon

/// 펫 한 마리의 위치·빼꼼 상태, 링, 폴더 서랍, 드롭 변환을 관리한다. 펫마다 하나씩 만든다.
final class PetController: NSObject, PetViewDelegate, NSWindowDelegate {
    let id: String
    /// F34 크기 단계(작게·보통·크게). 픽셀이 흐려지지 않게 그림 1픽셀 = 화면 픽셀 정수 개로만 키운다.
    /// 옛 크기 배율(scale)이 있으면 가장 가까운 단계로 옮긴다.
    private var sizeStep: Int {
        get {
            if let s = UserDefaults.standard.object(forKey: key("sizeStep")) as? Int { return s }
            return (UserDefaults.standard.object(forKey: key("scale")) as? Double).map(Sprite.step(legacyScale:)) ?? Sprite.defaultStep
        }
        set { UserDefaults.standard.set(newValue, forKey: key("sizeStep")); place(animated: false) }
    }
    /// 캐릭터는 정사각 창
    private var petSize: CGSize {
        let side = Sprite.points(step: sizeStep, backing: screen.backingScaleFactor)
        return CGSize(width: side, height: side)
    }
    /// 콩깍지 몸 색. 펫 순서에 따라 민트·살구·라일락·크림(예전에 고른 색이 있으면 그 색). 색 고르기는 F11에서 숨김.
    private var bodyColor: NSColor {
        guard let c = UserDefaults.standard.array(forKey: key("rgb")) as? [Double], c.count == 3 else {
            return PetView.defaultColors[initialColor % PetView.defaultColors.count]
        }
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
    }
    /// F34: 번들 픽셀 캐릭터(1차: 곰·구름). 펫마다 따로 고른다
    static let characters = [("bear", "곰"), ("cloud", "구름")]
    private var characterName: String {
        get { DockOnly.on ? "bear" : UserDefaults.standard.string(forKey: key("pixelCharacter")).flatMap { n in Self.characters.first { $0.0 == n }?.0 } ?? "bear" }
        set { UserDefaults.standard.set(newValue, forKey: key("pixelCharacter")); applyCharacter(); place(animated: false) }
    }
    private func applyCharacter() {
        petView.character = Character(bundled: characterName)
    }
    /// 다른 펫들(펫끼리 반응용)
    private let neighbors: () -> [PetController]
    var frame: CGRect { pet.frame }
    /// 화면에서 몸이 차지하는 사각형(캐릭터 둘레의 투명한 부분 제외)
    private var bodyFrame: CGRect {
        let b = petView.bodyUnit, f = pet.frame
        return CGRect(x: f.minX + b.minX * f.width, y: f.minY + b.minY * f.height, width: b.width * f.width, height: b.height * f.height)
    }
    private var lastInteraction = Date()
    private var dragVelocity = CGVector.zero
    private var lastDragTime: Date?
    private var dragOrigin: CGPoint?   // 잡았을 때 펫 위치
    private var lastDragDelta = CGVector.zero
    private var lifeTimers: [Timer] = []
    /// 싱잉볼 쉼 중이면 반응이 끝난 뒤 쉼 자세로 돌아간다
    private var resting = false
    private var calm: Situation { resting ? .rest : .idle }
    private var tossID = 0

    /// 진행 중인 창 이동 애니메이션(던지기·걷기)을 지금 자리에서 멈춘다
    private func stopMoving() {
        NSAnimationContext.runAnimationGroup { $0.duration = 0; pet.animator().setFrame(pet.frame, display: false) }
    }
    private let initialColor: Int
    private let pet: FloatingPanel
    private let petView: PetView
    private var bubble: FloatingPanel?

    private var drawer: FloatingPanel?
    private var drawerContent: DrawerController?
    private var hoverKeyTimer: Timer?

    private var spot: Spot = .free
    private var origin: CGPoint = .zero      // 자유 상태 위치(붙었을 때는 가장자리를 따라가는 좌표로 씀)
    private var screenID: Int?
    private var hoverWork: DispatchWorkItem?
    /// 지금 진행 중인 변환 수
    private var convertingCount = 0

    /// `index`는 몇 번째 펫인지. 색과, 처음 놓일 자리를 조금씩 비키는 데 쓴다.
    /// `neighbors`는 만들 때부터 받는다(자리를 잡을 때 다른 펫이 Dock에 있는지 봐야 독 감시를 끄지 않는다)
    init(id: String, index: Int, neighbors: @escaping () -> [PetController]) {
        self.id = id
        self.neighbors = neighbors
        initialColor = index
        pet = FloatingPanel(size: CGSize(width: 120, height: 84))
        petView = PetView(frame: CGRect(origin: .zero, size: CGSize(width: 120, height: 84)))
        super.init()
        pet.contentView = PetRoot(petView: petView)   // F34: 알약 뒤 유리
        pet.appearance = Theme.current.appearance
        petView.delegate = self
        petView.bodyColor = bodyColor
        applyCharacter()
        restore(index: index)
        place(animated: false)
        pet.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.place(animated: true) }
        // F34: 독이 숨거나 올라오면 Dock 자리 펫이 따라 움직인다
        NotificationCenter.default.addObserver(forName: DockWatch.changed, object: nil, queue: .main) { [weak self] _ in
            if self?.spot == .dock { self?.place(animated: true) }
        }
        NotificationCenter.default.addObserver(forName: TaskStore.changedNote, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.spot.hasPill, !self.hovering { self.place(animated: true) }   // 칩만큼 알약 길이가 바뀐다
            if self.spot == .dock { self.updateDockPill() }
        }
        // F34: 끝내면 알약이 3초 동안 초록(완료! …)
        NotificationCenter.default.addObserver(forName: TaskStore.completedNote, object: nil, queue: .main) { [weak self] n in
            guard let self, self.spot.hasPill || self.spot == .dock else { return }
            self.doneFlash = ((n.userInfo?["title"] as? String) ?? "", Date())
            if self.spot == .dock { self.updateDockPill() } else if !self.hovering { self.place(animated: true) }
            Ticker.once("알약 완료 표시 끝", PillInfo.doneSeconds + 0.05) { [weak self] _ in
                guard let self else { return }
                self.doneFlash = nil
                if self.spot.hasPill, !self.hovering { self.place(animated: true) }
                if self.spot == .dock { self.updateDockPill() }
            }
        }
        // F34: 테마를 바꾸면 알약 유리·글자색을 다시
        NotificationCenter.default.addObserver(forName: Theme.changedNote, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.pet.appearance = Theme.current.appearance
            if let i = self.petView.island { self.petView.island = self.islandContent(expanded: i.expanded) }
            (self.pet.contentView as? PetRoot)?.arrange()
            self.petView.needsDisplay = true
            self.updateDockPill()
        }
        NotificationCenter.default.addObserver(forName: InfoMode.changed, object: nil, queue: .main) { [weak self] _ in self?.updateDockPill() }
        // F34 12단계: 집중을 켜고 끄면 알약 틴트·남은 시간
        NotificationCenter.default.addObserver(forName: FocusSession.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if FocusSession.shared.isOn { self.stopWalk() }
            if self.spot.hasPill, !self.hovering { self.place(animated: true) }
            if self.spot == .dock { self.updateDockPill() }
        }
        // F26: 칩의 '다음 일정'·남은 수는 시간이 지나면 바뀐다(1분마다 다시 그림)
        chipTimer = Ticker.every("칩 시간 갱신", 60) { [weak self] _ in
            guard let self else { return }
            if self.spot.hasPill, !self.hovering { self.place(animated: true) }
            if self.spot == .dock { self.updateDockPill() }
        }
        lifeTimers = [
            Ticker.every("졸 시간인지 보기", 30) { [weak self] _ in
                guard let self, self.petView.base == .idle, Interaction.isSleepy(last: self.lastInteraction) else { return }
                self.petView.react(.sleepy)
            },
            Ticker.every("펫 걷기 정하기", 4) { [weak self] _ in self?.wanderTick() },   // F34 12단계 펫 모드
            Ticker.every("알약 시계 갱신", 15) { [weak self] _ in   // 펼친 알약의 분 단위 시계
                guard let self, let i = self.petView.island, i.expanded else { return }
                self.petView.island = self.islandContent(expanded: true)
            },
        ]
    }

    /// `animated`: Dock에서 두리번거리며 나오고 쏙 들어간다(꺼내기·들여보내기)
    func setVisible(_ visible: Bool, animated: Bool = false) {
        if !visible { briefingWindow?.close() }
        closeDrawer()
        if !visible { closeSettings() }
        if visible {
            place(animated: false)
            if animated, spot == .dock { petView.slide(Sprite.emerge) }
            pet.orderFrontRegardless()
        } else {
            let hide = { [weak self] in
                self?.pet.orderOut(nil)
                self?.updateDockPill()
                if DockOnly.on { DockWatch.setNeeded(false) }
            }
            if animated, spot == .dock { hideDockPill(); petView.slide(Sprite.hide, done: hide) } else { hide() }
        }
        updateDockPill()
    }

    var isVisible: Bool { pet.isVisible }
    var isDocked: Bool { spot.isDocked }

    // MARK: 위치

    /// 저장한 모니터가 없으면(분리됨) 주 화면의 같은 자리로.
    private var screen: NSScreen {
        NSScreen.screens.first { $0.number == screenID } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func place(animated: Bool, out: CGFloat = 0) {
        // 독 상태부터 읽고 자리를 계산한다(거꾸로 하면 켤 때 숨은 독 높이에 곰이 떠 있다)
        DockWatch.setNeeded(neighbors().contains { $0.spot == .dock } || spot == .dock)
        let noDock = DockWatch.absent(on: screen)
        var f: CGRect
        if spot.hasPill {   // F20: 위·좌·우 가장자리면 펫 창이 알약이 된다. 호버(out)·새 알림이면 펼침
            let expanded = out > 0
            let i = islandContent(expanded: expanded)
            petView.island = i
            let c = CGPoint(x: origin.x + petSize.width / 2, y: origin.y + petSize.height / 2)
            f = Geometry.islandFrame(spot: spot, expanded: expanded, center: c, in: screen.visibleFrame,
                                     content: PillDraw.contentWidth(i.info, short: i.short), expandedHeight: PillDraw.expandedHeight(i.info))
            setRowKeys(expanded ? i.info.rows.count : 0)
        } else if spot == .dock {   // F34: 독 뒤에서 빼꼼 그림, 자동 가리기로 숨으면 화면 아래 끝에서 빼꼼
            petView.island = nil
            petView.peeking = petView.character?.files[.peek] != nil
            f = Geometry.dockFrame(size: petSize, x: origin.x, full: screen.frame, dockTop: DockWatch.top(of: screen),
                                   hidden: noDock, out: out, peek: petView.peeking,
                                   bar: DockOnly.on ? DockWatch.bar(on: screen) : nil, body: petView.bodyUnit)
        } else {
            petView.island = nil
            f = Geometry.frame(size: petSize, origin: origin, spot: spot, in: screen.visibleFrame, out: out, body: petView.bodyUnit)
        }
        if !spot.hasPill && spot != .dock { setRowKeys(0) }
        if spot != .dock { petView.peeking = false }
        petView.mirrored = spot.mirrored
        petView.clipBelow = spot == .dock && !noDock ? max(0, DockWatch.top(of: screen) - f.minY) : 0
        pet.level = spot == .dock ? DockWatch.behindLevel : .floating
        f = pet.backingAlignedRect(f, options: .alignAllEdgesNearest)   // F34: 화면 픽셀에 맞춰 흐림 방지
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup {
                $0.duration = spot.hasPill ? 0.2 : 0.22
                $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
                pet.animator().setFrame(f, display: true)
            }
        } else {
            pet.setFrame(f, display: true)
        }
        updateDockPill()
    }

    /// F34 알약 바 내용(design 100~104): 지금 할 일·경과·작업 중 N·다음 일정, 상태 틴트. 좌·우는 짧은 알약
    private func islandContent(expanded: Bool) -> PetView.Island {
        PetView.Island(info: pillInfo(), expanded: expanded, short: spot != .top, dark: Theme.current == .dark)
    }

    private func pillInfo() -> PillInfo {
        let store = TaskStore.shared
        return PillInfo.make(items: TaskStore.anyOn ? store.items : [], since: store.workingSince,
                             category: { store.categoryName($0) }, done: doneFlash, now: Date(), focusEnd: FocusSession.shared.end)
    }

    /// F34 Dock 자리 알약(design 103): 독에 있는 곰에 커서를 0.3초 올려 두면 곰 머리 위에 뜬다(사용자 결정 2026-12-05).
    /// 커서가 곰과 알약 둘 다 떠나면 숨긴다. Dock 자리의 첫 펫(자리 캐릭터)만, 옆 독이면 없음
    private var dockPill: DockPill?
    private var dockPillWanted = false
    private var dockHoverWork: DispatchWorkItem?
    static let dockPillDwell: TimeInterval = 0.3

    private func dockHover(_ inside: Bool) {
        dockHoverWork?.cancel()
        guard inside, !dockPillWanted, InfoMode.current == .hover, !TodayCard.shared.isOpen, !MenuList.shared.isOpen, !FocusPicker.shared.isOpen else { return }   // 오늘 카드·메뉴가 열려 있으면 알약은 안 띄운다
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.spot == .dock, !TodayCard.shared.isOpen, !MenuList.shared.isOpen else { return }
            self.dockPillWanted = true
            self.updateDockPill()
            self.watchDockPillLeave()
        }
        dockHoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dockPillDwell, execute: work)
    }

    /// 0.25초마다 커서가 곰·알약 위에 있는지 보고, 둘 다 떠나면 숨긴다
    private func watchDockPillLeave() {
        Ticker.once("독 알약 떠남 보기", 0.25) { [weak self] _ in
            guard let self, self.dockPillWanted else { return }
            let m = NSEvent.mouseLocation
            let onPill = self.dockPill.map { $0.panel.isVisible && $0.panel.frame.insetBy(dx: -4, dy: -4).contains(m) } ?? false
            // 얼굴(커서 감지 영역과 같음)부터 알약 아래까지. Dock이 숨어 곰이 내려가도 알약으로 가는 길이 끊기지 않게
            var way = self.petView.hitRect.offsetBy(dx: self.pet.frame.minX, dy: self.pet.frame.minY)
            if let pill = self.dockPill?.panel, pill.isVisible { way.size.height = max(way.height, pill.frame.minY - way.minY) }
            if onPill || way.contains(m) { self.watchDockPillLeave(); return }
            self.dockPillWanted = false
            self.updateDockPill()
        }
    }

    private func updateDockPill() {
        let first = neighbors().first { $0.spot == .dock && $0.isVisible }
        let mine = spot == .dock && pet.isVisible && (first.map { $0 === self } ?? true)
        let focus = FocusSession.shared.isOn   // 집중하는 동안은 커서가 없어도 남은 시간을 띄워 둔다(사용자 결정 2026-12-22)
        guard mine, InfoMode.current.shows(hovered: dockPillWanted, focus: focus), DockWatch.info.bottom,
              !TodayCard.shared.isOpen, !MenuList.shared.isOpen, !FocusPicker.shared.isOpen else {
            if spot != .dock { dockPillWanted = false }
            if let d = dockPill, d.panel.isVisible { d.hide(); setRowKeys(0) }
            return
        }
        let d = dockPill ?? {
            let d = DockPill()
            d.onClick = { [weak self] in self?.openToday() }
            d.onExpand = { [weak self, weak d] on in self?.setRowKeys(on ? d?.info.rows.count ?? 0 : 0) }
            dockPill = d
            return d
        }()
        d.info = pillInfo()
        if d.panel.isVisible, InfoMode.current != .always, !focus { return }   // 떠 있는 동안은 자리를 옮기지 않는다(독이 숨거나 곰이 내려가도)
        let body = bodyFrame
        let floor = (DockWatch.absent(on: screen) ? screen.frame.minY : DockWatch.top(of: screen)) + 8
        d.show(at: CGPoint(x: body.midX, y: max(min(body.maxY, pet.frame.maxY) + 6, floor)), avoiding: .null, in: screen.frame)
    }

    /// 완료 순간 초록 틴트(3초)
    private var doneFlash: (title: String, at: Date)?

    /// 펼친 동안만 ⌘1~N = 작업 중 N번째 끝내기(접으면 바로 푼다, 권한 없음)
    private var rowKeys = 0
    private func setRowKeys(_ n: Int) {
        guard n != rowKeys else { return }
        for k in 0..<TaskQueue.limit { HotKey.shared.remove(id: 300 + UInt32(k)) }
        rowKeys = n
        let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8]
        for k in 0..<min(n, codes.count) {
            _ = HotKey.shared.add(id: 300 + UInt32(k), keyCode: UInt32(codes[k]), modifiers: UInt32(cmdKey)) {
                let w = TaskStore.shared.working
                if k < w.count { TaskStore.shared.complete(w[k]) }
            }
        }
    }

    /// Dock 전용 끌기: 빼꼼한 채 독 막대 위에서 좌우로만. 다른 모니터로 끌면 그 모니터로 간다
    private func dockDragged(by delta: CGVector) {
        if dragOrigin == nil {
            touched()
            stopMoving()
            TodayCard.shared.close(); MenuList.shared.close(); hideDockPill()
            dragOrigin = pet.frame.origin
        }
        let m = NSEvent.mouseLocation
        if let s = NSScreen.screens.first(where: { $0.frame.contains(m) }) { screenID = s.number }
        origin.x = dragOrigin!.x + delta.dx
        place(animated: false)
    }

    func petDragged(by delta: CGVector) {
        if DockOnly.on { dockDragged(by: delta); return }
        if petView.base != .drag {
            touched()
            stopMoving()   // 던지기·걷기 중에 잡으면 그 자리에서 멈춘다
            tossID += 1
            petView.react(.drag)
            if spot.isDocked {   // 알약을 잡으면 보통 펫 크기로 돌아와 커서 아래에 온다
                TodayCard.shared.close()   // 알약 기준으로 놓인 카드는 닫는다
                spot = .free
                updateDockPill()   // 끄는 동안 Dock 알약이 남지 않게
                hoverWork?.cancel()
                petView.island = nil
                petView.clipBelow = 0
                petView.peeking = false
                let m = NSEvent.mouseLocation, s = petSize
                stopMoving()   // 펼침 애니메이션이 돌고 있으면 멈춘다
                pet.setFrame(CGRect(x: m.x - s.width / 2, y: m.y - s.height / 2, width: s.width, height: s.height), display: true)
                dragOrigin = CGPoint(x: pet.frame.minX - delta.dx, y: pet.frame.minY - delta.dy)
                lastDragDelta = .zero
            }
        }
        if dragOrigin == nil { dragOrigin = pet.frame.origin; lastDragDelta = .zero }
        let step = CGVector(dx: delta.dx - lastDragDelta.dx, dy: delta.dy - lastDragDelta.dy)
        lastDragDelta = delta
        let now = Date()
        if let last = lastDragTime, now.timeIntervalSince(last) > 0 {
            let dt = now.timeIntervalSince(last)
            // 최근 움직임에 무게를 둔 속도(pt/s)
            dragVelocity = CGVector(dx: dragVelocity.dx * 0.5 + step.dx / dt * 0.5, dy: dragVelocity.dy * 0.5 + step.dy / dt * 0.5)
        }
        lastDragTime = now
        var f = pet.frame
        f.origin = CGPoint(x: dragOrigin!.x + delta.dx, y: dragOrigin!.y + delta.dy)   // 커서가 잡은 자리에 붙어 있게
        pet.setFrame(f, display: true)
    }

    func petDragEnded() {
        dragOrigin = nil
        if DockOnly.on { origin.x = pet.frame.minX; save(); return }
        petView.react(calm)
        let recent = lastDragTime.map { Date().timeIntervalSince($0) < 0.1 } ?? false
        let v = dragVelocity
        lastDragTime = nil
        dragVelocity = .zero
        // 빠르게 놓으면 던지기: 미끄러지다 화면 안에서 멈춘다
        if recent, hypot(v.dx, v.dy) > 900, petView.showsCharacter, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let s = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screen
            let target = Interaction.glide(from: pet.frame.origin, velocity: v, size: pet.frame.size, in: s.visibleFrame)
            petView.react(.toss)
            let id = tossID
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.45
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                pet.animator().setFrame(CGRect(origin: target, size: pet.frame.size), display: true)
            }) { [weak self] in if let self, self.tossID == id, self.petView.base != .drag { self.settle() } }
        } else {
            petView.react(.land)
            settle()
        }
    }

    /// 놓은 자리에서 가장자리 붙기·저장·펫끼리 반응
    private func settle() {
        let mouse = NSEvent.mouseLocation
        let s = NSScreen.screens.first { $0.frame.contains(mouse) } ?? screen
        screenID = s.number
        spot = Geometry.spot(for: bodyFrame, in: s.visibleFrame, full: s.frame, dockBottom: DockWatch.info.bottom)
        origin = pet.frame.origin
        place(animated: true)
        save()
        onSettled(self)
        if petView.showsCharacter, let other = neighbors().first(where: { $0 !== self && $0.isVisible && Interaction.near(pet.frame, $0.frame) }) {
            petView.react(.friend)
            other.greet()
        }
    }

    func greet() { petView.react(.friend) }
    func bowlStruck() { petView.flash(.note) }

    /// 상호작용이 있으면 졸음 시계를 처음으로, 졸고 있으면 깬다
    private func touched() {
        stopWalk()
        lastInteraction = Date()
        if petView.base == .sleepy { petView.base = .idle }
    }

    func petRubbed() {
        touched()
        petView.react(.pet)
    }

    func petHover(_ inside: Bool) {
        if inside { touched() }
        hovering = inside
        hoverWork?.cancel()
        hoverKeyTimer?.invalidate()
        hoverKeyTimer = nil
        if inside {
            // 서랍 키를 누르고 있는지는 호버하는 동안만 확인한다(전역 키 감지 없음)
            // .default: 메뉴가 열린 동안 ⌥로 서랍이 열리지 않게
            hoverKeyTimer = Ticker.every("서랍 열기 키 눌렸는지 보기", 0.1, mode: .default) { [weak self] _ in
                guard let self, NSEvent.modifierFlags.contains(self.drawerKey) else { return }
                self.openDrawer(pinned: false)
            }
        }
        if spot == .dock { dockHover(inside) }
        guard spot.hasPill, drawer == nil else { return }
        if inside {
            let work = DispatchWorkItem { [weak self] in self?.place(animated: true, out: 1) }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + PillHover.dwell, execute: work)   // F34: 0.4초 머물면 펼침
        } else {
            // 오른쪽·위에 붙은 알약은 펼칠 때 창이 커서 쪽으로 옮겨 가며 나갔다 들어온 신호가 잘못 올 수 있다.
            // 잠깐 기다렸다 커서가 정말 알약 밖일 때만 접는다(안 그러면 펼침·접힘이 반복됨).
            collapseWhenOutside()
        }
    }

    /// 커서가 알약 밖으로 나갈 때까지 0.25초마다 보고 접는다(다시 들어온 신호가 오면 취소됨)
    private func collapseWhenOutside() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.spot.hasPill, self.drawer == nil else { return }
            if self.pet.frame.contains(NSEvent.mouseLocation) { self.collapseWhenOutside(); return }
            self.place(animated: true)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func togglePeek() {
        if spot.isDocked {
            spot = .free
            let v = screen.visibleFrame
            origin = CGPoint(x: min(pet.frame.minX, v.maxX - petSize.width - 40),
                             y: max(pet.frame.minY, v.minY + 40))
        } else {
            spot = .dock
        }
        place(animated: true)
        save()
        onSettled(self)   // 자리 캐릭터는 하나
    }

    // MARK: 귀환 브리핑 (F8)

    private(set) var briefing = Briefing()
    /// 이 펫에서 끝난 변환(시각, 결과). 브리핑에 쓴다. 최근 50개.
    private var conversions: [(Date, [URL])] = []
    private var briefingWindow: BriefingWindow?

    func leaveBriefing() { briefing.leave() }

    /// 돌아옴: 이 펫의 변환만 모은다. 새로 생기면 손을 흔든다.
    func collectBriefing() {
        if briefing.collect(conversions: conversions) > 0, pet.isVisible { petView.react(.briefing) }
    }

    func openBriefing() {
        guard briefingWindow == nil else { return }
        let shown = briefing.items
        briefingWindow = BriefingWindow(items: shown, nextTo: pet.frame, in: screen.visibleFrame) { [weak self] in
            self?.briefing.remove(shown)
            self?.briefingWindow = nil
        }
        follow(briefingWindow?.panel)
    }
    // MARK: 싱잉볼 쉼 (F6)

    var onBowl: ((PetController) -> Void)?
    /// 싱잉볼 창을 붙일 기준: 펫 창 위치와 화면의 쓸 수 있는 영역
    var petWindow: NSWindow { pet }
    var anchor: (frame: CGRect, visible: CGRect) { (pet.frame, screen.visibleFrame) }
    /// 펫에서 나온 창은 펫을 끌면 함께 움직인다
    func follow(_ window: NSWindow?) {
        guard let window, window.isVisible else { return }
        stopWalk()   // 붙은 창이 끌려가지 않게
        pet.addChildWindow(window, ordered: .above)
    }

    /// 클립보드에 새로 복사됨: 잠깐 받아 드는 반응 + 앞부분 쪽지
    func copied(_ item: ClipItem) {
        guard UserDefaults.standard.bool(forKey: "clipReact") else { return }   // 기본 꺼짐(사용자 결정 2026-12-21)
        petView.react(.fileNear)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if let self, self.petView.base == .fileNear { self.petView.react(self.calm) }
        }
        let p = item.preview
        say("📋 " + (p.count > 20 ? String(p.prefix(20)) + "…" : p), seconds: 1.5)
    }

    // MARK: 시계 말풍선 (시안 '커서 올리면 말풍선', 초 단위)

    private var hovering = false

    // MARK: 남은 할 일 (F24)

    private var chipTimer: Timer?
    deinit { chipTimer?.invalidate() }

    /// F34: 잠 안 자기 켜짐 → 각성 얼굴
    func setAwake(_ on: Bool) { petView.awake = on }

    func setResting(_ on: Bool) {
        petView.breathing = on
        petView.holdingBowl = on
        resting = on
        if on { stopMoving() }
        petView.react(calm)
    }

    /// F34: 오른쪽 클릭 = 세로 메뉴(사용자 결정 2026-12-05)
    func petRightClicked() {
        if !DrawerStore.shared.pinned, drawer != nil { closeDrawer() }
        touched()
        stopMoving()
        if petView.island?.expanded == true { place(animated: false) }
        toggleMenu()
    }

    /// F27 10번: 원형 메뉴 '캡처' — 오늘 찍은 캡처 띠
    func openCaptureStrip() { CaptureStrip.shared.toggle(near: bodyFrame, in: screen.visibleFrame) }

    /// 빠른 실행 명령 바
    func openQuickRun() { QuickRunWindow.shared.open() }

    /// F34: 왼쪽 한 번 누르기 = 설정에서 고른 동작(기본 오늘 카드, 사용자 결정 2026-12-05). 만세·삐침 동작 없음
    func petClicked() {
        if !DrawerStore.shared.pinned, drawer != nil { closeDrawer() }   // 펫을 눌러도 바깥 클릭처럼 닫는다(끌기는 닫지 않고 함께 움직임)
        touched()
        stopMoving()
        if petView.island?.expanded == true { place(animated: false) }
        let id = ClickAction.current
        if id == ClickAction.menu { toggleMenu(); return }
        if id == "today", TodayCard.shared.isOpen { TodayCard.shared.close(); return }
        MenuList.shared.close()
        menuGroups.joined().first { $0.id == id }?.action?() ?? openToday()
    }

    /// 오늘 카드(세로 메뉴·Dock 알약에서). 꺼내 둔 곰은 아래에, 펫을 옮기면 따라온다. `typing` = 할 일 적기(입력에 커서)
    private func openToday(typing: Bool = false) {
        FirstUse.mark(typing ? .write : .today)
        stopWalk()   // 카드가 걷는 펫을 따라 움직이지 않게
        TodayCard.shared.onOpenSettings = { [weak self] in SettingsTabs.openNext("tasks"); self?.openSettings() }   // 누른 펫의 설정
        TodayCard.shared.mascot = petView.character?.image(.happy)
        MenuList.shared.close()   // 열린 것은 앱 전체에서 하나
        TaskBoard.shared.close()
        if TodayCard.shared.isOpen, !typing { TodayCard.shared.close(); return }
        hideDockPill()
        if !TodayCard.shared.isOpen {
            TodayCard.shared.onClose = { [weak self] in self?.updateDockPill() }   // 정보 보기 '항상'이면 알약이 돌아온다
            // F34: 메뉴처럼 자리마다 여는 방향(Dock = 곰 머리 위, 사용자 결정 2026-12-05)
            TodayCard.shared.open(near: { [weak self] in self?.bodyFrame ?? .zero }, in: screen.visibleFrame, below: spot == .free, parent: pet,
                                  placer: { [weak self] size in
                                      guard let self else { return nil }
                                      return MenuPlace.frame(spot: self.spot, body: self.bodyFrame, size: size, in: self.screen.visibleFrame)
                                  })
        }
        if typing { TodayCard.shared.focusInput() }
    }

    /// F34 세로 메뉴 칸(design 0-1③ + plan Q3: 원형 칸 기능은 둘째 묶음). id는 F21 칸 순서 저장 이름(옛 원형 칸 id 그대로)
    private var menuGroups: [[MenuList.Item]] {
        [[MenuList.Item(id: "today", title: "투데이뷰", symbol: "list.bullet") { [weak self] in self?.openToday() },
          MenuList.Item(id: "board", title: "작업 보드", symbol: "square.grid.3x2") { [weak self] in self?.openBoard() },
          MenuList.Item(id: "write", title: "할 일 적기", symbol: "plus") { [weak self] in self?.openToday(typing: true) },
          MenuList.Item(id: "focus", title: FocusSession.shared.isOn ? "집중 그만" : "집중", symbol: "timer") { [weak self] in self?.focusTapped() }],
         [MenuList.Item(id: "quickrun", title: "빠른 실행", symbol: "bolt") { [weak self] in self?.openQuickRun() },
          MenuList.Item(id: "drawer", title: "폴더 서랍", symbol: "folder") { [weak self] in self?.openDrawer(pinned: false) },
          MenuList.Item(id: "capture", title: "캡처", symbol: "camera.viewfinder") { [weak self] in self?.openCaptureStrip() },
          MenuList.Item(id: "awake", title: Awake.shared.isOn ? "잠 안 자기 끄기" : "잠 안 자기", symbol: "cup.and.saucer") {
              Awake.shared.isOn ? Awake.shared.stop() : Awake.shared.start(minutes: Awake.minutes)
          },
          MenuList.Item(id: "pet", title: canRetire || DockOnly.on ? "들여보내기" : "펫 꺼내기", symbol: "pawprint") { [weak self] in
              guard let self else { return }
              if DockOnly.on {
                  App.petsHidden = true
                  DoneToast.show(text: "곰을 들여보냈어요. 메뉴 막대 아이콘에서 다시 꺼내요", symbol: "pawprint")
                  return
              }
              self.canRetire ? self.onRetire(self) : self.onTakeOut()
          },
          MenuList.Item(id: "settings", title: "설정…", symbol: "gearshape") { [weak self] in self?.openSettings() }]]
    }

    /// F34 8단계: 한 번 누르기 = 세로 메뉴(여는 방향은 자리마다)
    /// F34 10단계: 작업 보드(화면 가운데 큰 창, 한 번에 하나만)
    private func openBoard() {
        FirstUse.mark(.board)
        if TodayCard.shared.isOpen { TodayCard.shared.close() }
        TaskBoard.shared.onOpenSettings = { [weak self] in SettingsTabs.openNext("tasks"); self?.openSettings() }
        TaskBoard.shared.open(on: screen)
    }

    /// F34 11단계 전역 단축키 · 메뉴 막대 메뉴에서
    func runShortcut(_ s: AppShortcut, fromMenu: Bool = false) {
        switch s {
        case .today: openToday()
        case .write: openToday(typing: true)
        case .board: TaskBoard.shared.isOpen ? TaskBoard.shared.close() : openBoard()
        case .focus:
            // 단축키는 마지막에 고른 시간으로 바로 시작. 메뉴에서 열었거나 처음이면 시간부터 고른다
            if !FocusSession.shared.isOn, !fromMenu, let m = FocusSession.chosen { FocusSession.shared.start(minutes: m) } else { focusTapped() }
        }
    }

    /// 집중 중이면 그만두고, 아니면 곰 위에 시간 고르기를 연다
    private func focusTapped() {
        FirstUse.mark(.focus)
        if FocusSession.shared.isOn { FocusSession.shared.stop(); return }
        MenuList.shared.close(); TodayCard.shared.close()
        FocusPicker.shared.open(at: MenuPlace.frame(spot: spot, body: bodyFrame, size: FocusPicker.size, in: screen.visibleFrame)) { [weak self] in
            self?.updateDockPill()
        }
        hideDockPill()
    }
    var headImage: NSImage? { petView.character?.head }
    /// 처음 실행: Dock 뒤에서 올라온다(design 처음 실행)
    func riseFromDock() {
        guard spot == .dock else { return }
        petView.slide(Sprite.emerge)
    }
    func celebrateFocus() { petView.react(.jobDone) }

    // MARK: F34 12단계 펫 모드

    /// App이 정한다: 펫 꺼내기 · 들여보내기 · 자리에 놓았을 때(자리 캐릭터는 하나)
    var onTakeOut: () -> Void = {}
    var onRetire: (PetController) -> Void = { _ in }
    var onSettled: (PetController) -> Void = { _ in }
    var hasSpot: Bool { spot != .free }
    var character: String {
        get { characterName }
        set { characterName = newValue }
    }
    /// 바탕화면 펫이고 혼자가 아니면 메뉴에 '들여보내기'
    private var canRetire: Bool { spot == .free && neighbors().count > 1 }

    /// 자리를 다른 펫에게 내주고 바탕화면 펫이 된다(화면 가운데 근처)
    func becomeFree() {
        guard spot != .free else { return }
        spot = .free
        petView.island = nil
        petView.clipBelow = 0
        petView.peeking = false
        let v = screen.visibleFrame
        origin = CGPoint(x: v.midX - petSize.width / 2 + CGFloat.random(in: -120...120), y: v.midY - petSize.height / 2)
        place(animated: true)
        save()
    }

    /// 창을 닫고 저장한 값을 지운다(들여보내기)
    func retire() {
        stopWalk()
        lifeTimers.forEach { $0.invalidate() }; lifeTimers = []
        chipTimer?.invalidate()
        hoverKeyTimer?.invalidate(); hoverWork?.cancel(); dockHoverWork?.cancel()
        petView.stopTimers()
        if MenuList.shared.owner === self { MenuList.shared.close() }
        setVisible(false)
        let d = UserDefaults.standard
        for k in d.dictionaryRepresentation().keys where k.hasPrefix("pet.\(id).") { d.removeObject(forKey: k) }
    }

    private var stepTimer: Timer?
    private var magnifySum: CGFloat = 0

    /// 4초마다: 바탕화면 펫이 한가하면 가끔 천천히 걷는다(화면 밖으로 안 나감, 창은 무시)
    private func wanderTick() {
        // Dock: 1분에 한 번쯤 앞발로 톡톡(한가할 때만, 집중 중에는 안 함)
        if spot == .dock, isVisible, !resting, !hovering, dragOrigin == nil, petView.base == .idle, !FocusSession.shared.isOn,
           !MenuList.shared.isOpen, !TodayCard.shared.isOpen, Double.random(in: 0..<1) < 0.07 { petView.play(Sprite.tap) }
        guard spot == .free, isVisible, stepTimer == nil, !resting, !hovering, petView.base == .idle, petView.island == nil,
              pet.childWindows?.contains(where: \.isVisible) != true,   // 설정·서랍·소식 창이 붙어 있으면 창까지 끌려간다
              !FocusSession.shared.isOn, MenuList.shared.owner !== self || !MenuList.shared.isOpen, !TodayCard.shared.isOpen,
              Double.random(in: 0..<1) < 0.35 else { return }
        let v = screen.visibleFrame
        let goal = Walk.target(x: pet.frame.minX, width: pet.frame.width, in: v, roll: Double.random(in: 0..<1))
        let p = pet.frame.width / Sprite.art   // 그림 1픽셀(pt): 그림 픽셀 단위로만 움직인다
        let dir: CGFloat = goal > pet.frame.minX ? 1 : -1
        petView.walkingRight = dir > 0
        petView.base = .walk
        stepTimer = Ticker.every("펫 걷기", 0.1) { [weak self] _ in
            guard let self else { return }
            var f = self.pet.frame
            f.origin.x += dir * p
            if (dir > 0 && f.minX >= goal) || (dir < 0 && f.minX <= goal) || f.minX < v.minX || f.maxX > v.maxX { self.stopWalk(); return }
            f.origin.x = Sprite.snap(f.origin.x, backing: self.screen.backingScaleFactor)
            self.pet.setFrame(f, display: true)
        }
    }

    private func stopWalk() {
        guard let t = stepTimer else { return }
        t.invalidate(); stepTimer = nil
        origin = pet.frame.origin
        if petView.base == .walk { petView.base = .idle }
        save()
    }

    /// 트랙패드 핀치로 크기 단계(작게·보통·크게, 정수 배율로만)
    func petMagnified(_ m: CGFloat) {
        guard !spot.hasPill else { return }
        magnifySum += m
        guard abs(magnifySum) > 0.3 else { return }
        let next = min(max(sizeStep + (magnifySum > 0 ? 1 : -1), Sprite.steps.lowerBound), Sprite.steps.upperBound)
        magnifySum = 0
        if next != sizeStep { sizeStep = next }
    }

    private func toggleMenu() {
        if TodayCard.shared.isOpen { TodayCard.shared.close() }
        TaskBoard.shared.close()
        let wasOpen = MenuList.shared.isOpen && MenuList.shared.owner === self
        MenuList.shared.toggle(owner: self, window: pet, groups: menuGroups) { [weak self] size in
            guard let self else { return .zero }
            return MenuPlace.frame(spot: self.spot, body: self.bodyFrame, size: size, in: self.screen.visibleFrame)
        }
        if !wasOpen, MenuList.shared.isOpen {
            hideDockPill()
            MenuList.shared.onClose = { [weak self] in self?.updateDockPill() }
        }
    }

    /// 메뉴·오늘 카드가 열리면 Dock 알약은 숨긴다(열린 것이 더 많이 보여 줌)
    var pillFrame: CGRect? { dockPill.flatMap { $0.panel.isVisible ? $0.panel.frame : nil } }
    private func hideDockPill() {
        guard spot == .dock else { return }
        dockHoverWork?.cancel(); dockPillWanted = false; updateDockPill()
    }

    // MARK: 드롭 변환

    func petFilesEntered(_ urls: [URL]) {
        touched()
        stopMoving()
        closeDrawer()
        if spot.isDocked, spot != .menuBar { place(animated: true, out: 1) }
        // 서랍 키를 누른 채 오면 변환 대신 서랍(끌던 파일을 서랍 폴더에 놓을 수 있게)
        if NSEvent.modifierFlags.contains(drawerKey) { wheel.close(); openDrawer(pinned: false); return }
        // F27: 원형 변환 — 곰 위에 둥근 칸
        let center = Geometry.visibleCenter(of: bodyFrame, in: screen.visibleFrame)
        wheel.open(items: convertItems(for: urls), files: urls, center: center, in: screen.visibleFrame, onCenterDrop: { [weak self] in
            self?.say("둘레의 칸 위에 놓아 주세요")
        }, onParentDrop: { [weak self] in self?.say("칸에 잠깐 올려 두면 고를 수 있는 칸이 펼쳐져요") })
        petView.react(.fileNear)
        // 변환 창이 떠 있는 동안 서랍 키를 누르면 변환 창을 닫고 서랍을 연다(끌기 중엔 호버 키 확인이 돌지 않음)
        wheelKeyTimer?.invalidate()
        wheelKeyTimer = Ticker.every("변환 창에서 서랍 키 보기", 0.1) { [weak self] t in
            guard let self, self.wheel.panel != nil, !self.wheel.isWorking else { t.invalidate(); self?.wheelKeyTimer = nil; return }
            guard NSEvent.modifierFlags.contains(self.drawerKey) else { return }
            t.invalidate(); self.wheelKeyTimer = nil
            self.wheel.close(); self.openDrawer(pinned: false)
        }
    }
    private var wheelKeyTimer: Timer?

    func petFilesDroppedOnBody() {
        wheel.close()
        say("둘레의 칸 위에 놓아 주세요")
    }

    private let wheel = ConvertWheel()

    private func convertItems(for urls: [URL]) -> [WheelItem] {
        let ops = ConvertOp.options(for: urls)
        func item(_ op: ConvertOp) -> WheelItem {
            WheelItem(title: op.short, note: op.note, isFormat: op.isFormat, detail: op.title + "\n원본은 그대로") { [weak self] in self?.convert(op, urls) }
        }
        // F33: 목표 용량 5개는 '용량 줄이기' 칸 하나로 묶고, 올려 두면 펼친다
        var items: [WheelItem] = []
        // 해상도 5개도 '해상도 줄이기' 칸 하나로 묶는다. 하위 칸은 첫 파일 기준 바뀔 해상도(가로×세로), 이미 작은 것은 뺀다
        let px = urls.first.flatMap(Converter.pixelSize)
        let sizes: [WheelItem] = ops.filter { $0.longEdge != nil }.compactMap { op in
            guard let px else { return item(op) }
            guard let r = Converter.reduced(px, longEdge: op.longEdge!) else { return nil }
            return WheelItem(title: "\(r.width)×\(r.height)", isFormat: false, detail: "지금 \(px.width)×\(px.height)\n원본은 그대로") { [weak self] in self?.convert(op, urls) }
        }
        for op in ops where (op.targetBytes == nil && op.longEdge == nil) || op == ConvertOp.shrinks[0] || (op == ConvertOp.longs[0] && !sizes.isEmpty) {
            items.append(op == ConvertOp.shrinks[0] ? WheelItem(title: "용량 줄이기", isFormat: false, detail: "올려 두면\n목표 용량", children: ops.filter { $0.targetBytes != nil }.map(item)) {}
                : op == ConvertOp.longs[0] ? WheelItem(title: "해상도 줄이기", isFormat: false, detail: px.map { "지금 \($0.width)×\($0.height)\n올려 두면 고르기" } ?? "올려 두면\n해상도 고르기", children: sizes) {}
                : item(op))
        }
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        if !folders.isEmpty, folders.count == urls.count {
            items.append(WheelItem(title: "서랍에 저장", isFormat: false, detail: "고정 폴더로") { [weak self] in
                let reasons = folders.compactMap { DrawerStore.shared.add($0) }
                self?.wheel.close()
                self?.say(reasons.first ?? "서랍에 넣었어요")
            })
        }
        if items.count <= 1, ConvertOp.options(for: urls) == [.zip] {
            items.insert(WheelItem(title: "다른 변환 없음", isFormat: false, detail: "이 형식은 아직 못 바꿔요") { [weak self] in self?.wheel.close() }, at: 0)
        }
        return items
    }

    private func convert(_ op: ConvertOp, _ urls: [URL]) {
        var use = UserDefaults.standard.dictionary(forKey: "convertUse") as? [String: Int] ?? [:]
        use[op.rawValue, default: 0] += 1
        UserDefaults.standard.set(use, forKey: "convertUse")

        say("\(op.title) 바꾸는 중… (\(urls.count)개)")
        wheel.showWorking(op.short)
        petView.react(.converting)
        convertingCount += 1
        Converter.run(op, urls) { [weak self] outputs, errors, notes in
            guard let self else { return }
            if self.wheel.isWorking { self.wheel.close() }   // 그 사이 새로 연 원은 닫지 않는다
            self.convertingCount -= 1
            if self.petView.base == .converting { self.petView.react(self.calm) }
            if !outputs.isEmpty {
                self.conversions = Array((self.conversions + [(Date(), outputs)]).suffix(50))
            }
            if errors.isEmpty, let first = notes.first {   // F33: "이미 1MB 이하예요"·"목표에 못 맞췄어요"
                if !outputs.isEmpty { self.petView.react(.converted) }
                self.say(notes.count > 1 ? "\(first) 외 \(notes.count - 1)건" : first, seconds: 4)
            } else if errors.isEmpty {
                self.petView.react(.converted)
                self.say("다 바꿨어요. 원본 옆에 저장했어요")
            } else {
                self.say(outputs.isEmpty ? errors[0] : "\(outputs.count)개 성공, \(errors.count)개 실패: \(errors[0])", seconds: 4)
            }
        }
    }

    // MARK: 폴더 서랍

    /// 서랍을 여는 키 (설정에서 바꾼다)
    static let drawerKeys: [(id: String, title: String, flag: NSEvent.ModifierFlags)] = [
        ("option", "⌥ Option", .option), ("control", "⌃ Control", .control),
        ("command", "⌘ Command", .command), ("shift", "⇧ Shift", .shift),
    ]

    private var drawerKey: NSEvent.ModifierFlags {
        let id = UserDefaults.standard.string(forKey: "drawerKey")
        return Self.drawerKeys.first { $0.id == id }?.flag ?? .option
    }

    // MARK: 설정

    private var settingsPanel: FloatingPanel?
    private weak var settingsTabs: SettingsTabs?
    private var settingsKeepAlive: [AnyObject] = []
    private var settingsMonitor: Any?

    /// 메뉴 막대에서: 펫이 숨어 있어도 연다(화면 가운데)
    func openSettingsFromMenu() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    private func openSettings() {
        guard settingsPanel == nil else { settingsTabs?.showNext(); return }

        func popup(_ items: [String], selected: Int, _ pick: @escaping (Int) -> Void) -> NSPopUpButton {
            let p = NSPopUpButton()
            let menu = NSMenu()
            for (i, title) in items.enumerated() { menu.addItem(ClosureMenuItem(title) { pick(i) }) }
            p.menu = menu
            p.selectItem(at: max(selected, 0))
            return p
        }
        func check(_ on: Bool, _ toggle: @escaping (Bool) -> Void) -> NSView { SettingsTabs.toggle(on, toggle) }
        // F34: 크기는 세 단계(픽셀 그림을 정수 배율로만 키움)
        settingsKeepAlive = []
        let sizeRow = popup(["작게", "보통", "크게"], selected: sizeStep - 1) { [weak self] in self?.sizeStep = $0 + 1 }

        func hint(_ text: String) -> NSTextField {
            let t = NSTextField(labelWithString: text)
            t.font = .systemFont(ofSize: 11)
            t.textColor = .secondaryLabelColor
            return t
        }
        let label = NSTextField.init(labelWithString:)

        // 키보드(F12, 모든 펫 공통): 한영 전환 상태 줄과 키 반복 슬라이더
        let kbStatus = hint("")
        let permissionButton = ClosureButton("권한 열기") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
        let longPressSwitch = SettingsTabs.toggle(SwitchOptions.longPressCaps) { on in
            SwitchOptions.longPressCaps = on
            KeySwitcher.shared.apply()
        }
        func refreshKeyboard() {
            let ks = KeySwitcher.shared
            let active = ks.anyActive   // F31: 전체 끔이어도 '켬' 키보드가 있으면 켜짐
            // 권한을 준 뒤 설정을 다시 열면 그때 감지를 시작한다
            if active, ks.hasPermission, !ks.running { ks.apply() }
            if ks.running, !ks.hasPermission { ks.stop() }   // 권한을 거둔 뒤 Caps Lock이 먹통이 되지 않게
            permissionButton.isHidden = !(active && !ks.hasPermission)
            longPressSwitch.isEnabled = ks.activeKeys.contains(.capsLock) || (!active && KeySwitcher.key == .capsLock)   // ①은 Caps에만
            kbStatus.stringValue =
                !active ? "켜면 입력 모니터링 권한을 물어요"
                : !ks.hasPermission ? "입력 모니터링 권한이 필요해요"
                : !InputSources.available ? "한국어·영문 입력 소스를 모두 켜 주세요"
                : ks.activeKeys.contains(.capsLock) ? "비정상 종료 뒤엔 다시 켜거나 재시동하면 Caps Lock이 돌아와요"
                : "그 키만 눌렀다 떼면 바뀌어요"
        }
        refreshKeyboard()
        // F31 ③ 내부 전환 키: 다른 시스템 단축키가 쓰는 키는 흐리게
        func internalKeyPopup() -> NSPopUpButton {
            let keys = InternalKey.allCases
            let p = popup(keys.map(\.title), selected: keys.firstIndex(of: InternalKey.current) ?? 0) { i in
                InternalKey.current = keys[i]
                InternalKey.chosen = true
                KeySwitcher.shared.apply()
                refreshKeyboard()
            }
            p.menu?.autoenablesItems = false
            let hotkeys = SystemShortcut.all()
            for (i, k) in keys.enumerated() where k != InternalKey.current && SystemShortcut.usedByOthers(k.keyCode, in: hotkeys) {
                p.menu?.item(at: i)?.isEnabled = false
            }
            return p
        }
        // F31 ④ 키보드별: 연결된 키보드와 기억한 키보드
        func keyboardRows() -> [[NSView]] {
            let connected = Keyboards.connected()
            Keyboards.remember(connected)
            let ids = Keyboards.saved.keys.sorted { a, b in
                let ca = connected.contains { $0.id == a }, cb = connected.contains { $0.id == b }
                return ca != cb ? ca : (Keyboards.saved[a]?["name"] ?? a) < (Keyboards.saved[b]?["name"] ?? b)
            }
            let keyChoices: [SwitchKey?] = [nil] + SwitchKey.allCases
            var rows: [[NSView]] = ids.map { id in
                let isOn = connected.contains { $0.id == id }
                let name = label(Keyboards.saved[id]?["name"] ?? id)
                if !isOn { name.textColor = .secondaryLabelColor }
                let use = popup(DeviceUse.allCases.map(\.title), selected: DeviceUse.allCases.firstIndex(of: Keyboards.use(id)) ?? 1) { i in
                    Keyboards.set(id, use: DeviceUse.allCases[i])
                    KeySwitcher.shared.apply()
                    refreshKeyboard()
                }
                let key = popup(keyChoices.map { $0?.title ?? "기본값" }, selected: keyChoices.firstIndex(of: Keyboards.key(id)) ?? 0) { i in
                    Keyboards.set(id, key: keyChoices[i])
                    KeySwitcher.shared.apply()
                    refreshKeyboard()
                }
                var controls: [NSView] = [key, use]
                if !isOn {
                    let forget = ClosureButton("지우기") {}
                    forget.handler = { [weak name, weak use, weak key, weak forget] in
                        Keyboards.forget(id)
                        name?.stringValue += " (지움)"
                        [use, key, forget].forEach { $0?.isEnabled = false }
                    }
                    controls.append(forget)
                }
                let box = NSStackView(views: controls)
                box.spacing = 6
                return [name, box, hint(isOn ? "연결됨" : "연결 안 됨")]
            }
            if rows.isEmpty { rows = [[NSView(), hint("키보드를 찾지 못했어요. 위의 설정이 모든 키보드에 쓰여요")]] }
            rows.append([NSView(), hint("기본값은 위의 '한 키로 한영 바꾸기'·'쓸 키'를 따라요. 키보드마다 구분되는 건 Caps Lock뿐이에요(오른쪽 ⌘·⌥는 어느 키보드에서 눌렀는지 알 수 없어요)")])
            return rows
        }
        let kbStatusRow = NSStackView(views: [kbStatus, permissionButton])
        kbStatusRow.spacing = 6
        func repeatRow(_ key: String) -> NSView {
            let r = KeyRepeat.range(key)
            let value = min(max(KeyRepeat.read(key) ?? KeyRepeat.fallback(key), r.lowerBound), r.upperBound)
            // 숫자 칸: ms를 키보드로 적고 ↩(또는 칸을 벗어나면) 적용. 시스템 단위(1/60초)에 맞춰 가장 가까운 값으로 고친다
            let ms = NSTextField(string: "")
            ms.alignment = .right
            ms.widthAnchor.constraint(equalToConstant: 52).isActive = true
            ms.cell?.sendsActionOnEndEditing = true
            func show(_ v: Int) { ms.stringValue = "\(KeyRepeat.ms(v))" }
            show(value)
            let slider = NSSlider(value: Double(value),
                                  minValue: Double(r.lowerBound), maxValue: Double(r.upperBound), target: nil, action: nil)
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
            func apply(_ v: Int) {
                KeyRepeat.set(key, v)
                show(v)
                repeatDemo.restart()
            }
            let handler = ClosureButton("") {}
            handler.handler = { [weak slider] in
                guard let v = slider.map({ Int($0.doubleValue.rounded()) }) else { return }
                apply(v)
            }
            slider.target = handler
            slider.action = #selector(ClosureButton.performClick(_:))
            let typed = ClosureButton("") {}
            typed.handler = { [weak slider, weak ms] in
                guard let slider, let ms else { return }
                let current = Int(slider.doubleValue.rounded())
                guard let n = Double(ms.stringValue.trimmingCharacters(in: .whitespaces)) else { show(current); return }
                let v = KeyRepeat.value(ms: n, key)
                slider.doubleValue = Double(v)
                if v != current { apply(v) } else { show(v) }
            }
            ms.target = typed
            ms.action = #selector(ClosureButton.performClick(_:))
            settingsKeepAlive += [handler, typed]
            let row = NSStackView(views: [hint("빠름"), slider, hint("느림"), ms, hint("ms")])
            row.spacing = 6
            return row
        }
        let repeatDemo = KeyRepeatDemo(frame: CGRect(x: 0, y: 0, width: 360, height: 54))
        settingsKeepAlive.append(repeatDemo)
        let initialRow = repeatRow(KeyRepeat.initial), rateRow = repeatRow(KeyRepeat.rate)
        let restoreButton = ClosureButton("처음 값으로") { [weak self] in
            KeyRepeat.restore()
            self?.closeSettings()   // 슬라이더를 되돌린 값으로 다시 그리도록 닫는다
        }
        let keyTest = KeyTestField()
        settingsKeepAlive.append(keyTest)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "개발 빌드"
        let contactNote = hint("버그·기여 문의 · 누르면 주소가 복사돼요")
        func copyButton(_ text: String) -> NSView {
            let b = ClosureButton(text) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                contactNote.stringValue = "복사했어요"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { contactNote.stringValue = "버그·기여 문의 · 누르면 주소가 복사돼요" }
            }
            b.bezelStyle = .inline
            return b
        }
        func permission(_ on: Bool) -> NSTextField {
            let t = NSTextField(labelWithString: on ? "허용됨" : "허용 안 됨")
            t.textColor = on ? .systemGreen : .secondaryLabelColor
            return t
        }
        let tabs = [
            SettingsTab(id: "general", title: "일반", symbol: "gearshape", content: SettingsTabs.grid([(nil, [
                [label("로그인할 때 Tasky 열기"), check(LoginItem.isOn) { LoginItem.set($0) }],
                [label("폴더 서랍 바로 열기"),
                 popup(Self.drawerKeys.map(\.title), selected: Self.drawerKeys.firstIndex { $0.id == UserDefaults.standard.string(forKey: "drawerKey") } ?? 0) {
                     UserDefaults.standard.set(Self.drawerKeys[$0].id, forKey: "drawerKey") }],
                [NSView(), hint("이 키를 누른 채 곰에 커서를 올리면 자주 가는 폴더 서랍이 열려요. 파일을 끌고 올 때 이 키를 누르고 있으면 서랍에 바로 넣을 수 있어요.")],
                // F26: 싱잉볼은 꺼 둠(원형 메뉴에서도 뺐다) — 소리 크기 설정도 숨긴다
                [label("보이는 방식"), popup(["Dock의 곰", "메뉴 막대만(곰 들여보내기)"], selected: App.petsHidden ? 1 : 0) { App.petsHidden = $0 == 1 },
                 hint("메뉴 막대만: 곰을 숨기고 화면 맨 위 메뉴 막대에 할 일 수·다음 일정을 보여 줘요. 기능은 메뉴 막대 아이콘에서 써요.")],
                [label("곰 누르기"), popup(ClickAction.choices.map(\.title), selected: ClickAction.choices.firstIndex { $0.id == ClickAction.current } ?? 0) {
                    ClickAction.current = ClickAction.choices[$0].id },
                 hint("왼쪽으로 눌렀을 때 열 것을 골라요. 오른쪽 클릭은 늘 메뉴예요.")],
            ])])),
            SettingsTab(id: "pet", title: "캐릭터", symbol: "pawprint", content: SettingsTabs.grid([(DockOnly.on ? nil : "이 펫에만 적용 — 펫이 여러 마리면 지금 연 펫만 바뀌어요", (DockOnly.on ? [] : [
                [NSView(), CharacterPicker(Self.characters.map { ($0.0, $0.0 == "bear" ? "곰 (기본)" : $0.1) }, selected: self.characterName) { [weak self] in self?.characterName = $0 }],
            ]) + [
                [label("크기"), sizeRow],
            ]), (DockOnly.on ? nil : "모든 펫에 적용", [
                [label("정보 보기"), popup(InfoMode.allCases.map(\.title), selected: InfoMode.allCases.firstIndex(of: InfoMode.current) ?? 0) { InfoMode.current = InfoMode.allCases[$0] },
                 hint("곰 머리 위 알약(지금 할 일·다음 일정)을 언제 띄울지")],
                [label("펼침 지연"), popup(PillHover.choices.map { "\($0)초" }, selected: PillHover.choices.firstIndex(of: PillHover.dwell) ?? 1) { PillHover.dwell = PillHover.choices[$0] },
                 hint("알약에 커서를 이만큼 올려 두면 펼쳐져요")],
                [label("테마"), popup(Theme.allCases.map(\.title), selected: Theme.allCases.firstIndex(of: Theme.current) ?? 0) { Theme.current = Theme.allCases[$0] },
                 hint("알약·투데이뷰·메뉴·작업 보드에 함께 적용돼요")],
            ])])),
            SettingsTab(id: "keyboard", title: "키보드", symbol: "keyboard", content: SettingsTabs.grid([
                ("여기서 쳐 보기", [[NSView(), keyTest]]),
                ("한영 전환", [
                [label("한 키로 한영 바꾸기"), check(KeySwitcher.enabled) { on in
                    KeySwitcher.enabled = on
                    KeySwitcher.shared.apply(ask: on)
                    refreshKeyboard()
                }],
                [label("쓸 키"), popup(SwitchKey.allCases.map(\.title), selected: SwitchKey.allCases.firstIndex(of: KeySwitcher.key) ?? 0) {
                    KeySwitcher.key = SwitchKey.allCases[$0]
                    KeySwitcher.shared.apply()
                    refreshKeyboard()
                }],
                [label("길게 눌러 대문자 고정"), longPressSwitch, hint("Caps Lock을 0.5초 꾹 누르면 대문자 고정. 끄면 한 번만 바뀌어요")],
                [label("바꿀 때 대문자 고정 유지"), check(SwitchOptions.keepCaps) { SwitchOptions.keepCaps = $0 },
                 hint("끄면 한/영을 바꿀 때 대문자 고정을 꺼요")],
                [NSView(), kbStatusRow],
                [NSView(), hint("Caps Lock: 누르는 순간 바뀌어서 빠르게 쳐도 씹히지 않아요(손쉬운 사용 권한이 켜져 있으면 바뀐 뒤에 다음 글자가 들어가요). 다른 한영 전환 앱과 함께 켜 두면 서로 부딪혀요.")],
                ]), ("고급", [
                [label("내부 전환 키"), internalKeyPopup(),
                 hint("Caps Lock을 이 키로 바꿔 보내고, 시스템 '이전 입력 소스 선택' 단축키도 이 키로 맞춰요. 흐린 키는 다른 단축키가 쓰는 중이에요")],
                ]), ("키보드별", keyboardRows()), ("키 반복", [
                [label("꾹 누르고 반복이 시작될 때까지"), initialRow],
                [NSView(), hint("키(예: ㅋ, ←, ⌫)를 누른 채로 있을 때, 두 번째 글자가 나오기까지 기다리는 시간이에요. 짧을수록 꾹 누르자마자 반복돼요.")],
                [label("반복 빠르기"), rateRow],
                [NSView(), hint("반복이 시작된 뒤 글자가 하나씩 나오는 간격이에요. 짧을수록 ⌫로 빨리 지우고 ←→로 빨리 움직여요.")],
                [label("미리보기"), repeatDemo],
                [NSView(), hint("키를 꾹 눌렀을 때 지금 값으로 글자가 어떻게 나오는지 보여 줘요(실제 키 입력 아님). 바로 적용되고 계속 유지돼요. 일부 앱은 다시 열어야 적용돼요.")],
                [NSView(), restoreButton],
                ]),
            ])),
            SettingsTab(id: "clipboard", title: "클립보드", symbol: "doc.on.clipboard", content: self.clipboardSettings()),
            SettingsTab(id: "snap", title: "창 정리", symbol: "rectangle.split.2x1", content: self.snapSettings()),
            SettingsTab(id: "capture", title: "화면 캡처", symbol: "camera.viewfinder", content: self.captureSettings()),
            SettingsTab(id: "tasks", title: "할 일·일정", symbol: "checklist.checked", content: self.taskSettings()),
            SettingsTab(id: "awake", title: "잠 안 자기", symbol: "cup.and.saucer", content: self.awakeSettings()),
        ] + (Debug.isOn ? [SettingsTab(id: "debug", title: "개발자", symbol: "hammer", content: {
                let d = DebugTab()
                self.settingsKeepAlive.append(d)
                return d
            }())] : []) + [
            SettingsTab(id: "about", title: "정보", symbol: "info.circle", content: SettingsTabs.grid([(nil, [
                [label("버전"), NSTextField(labelWithString: version)],
            ] + (Updater.isAvailable ? [
                [label("업데이트"), ClosureButton("지금 확인") { Updater.checkNow() }],
                [label("자동으로 확인"), SettingsTabs.toggle(Updater.automatic) { Updater.automatic = $0 }, hint("새 버전이 나오면 알려 줘요")],
            ] : []) + [
                [label("문의"), copyButton("nextmade.studio@gmail.com"), contactNote],
                [label("데이터 저장 위치"), NSTextField(labelWithString: "이 Mac에만"), hint("설정·클립보드 기록·서랍은 이 Mac에만 저장되고 어디로도 보내지 않아요. 할 일·일정은 macOS '미리 알림'·'캘린더' 앱에 저장돼요.")],
            ]), ("권한 — 쓰는 기능을 켰을 때만 물어요", [
                [label("입력 모니터링"), permission(CGPreflightListenEventAccess()), hint("한 키로 한영 바꾸기: 어떤 키를 눌렀는지만 판단하고 저장·전송하지 않아요")],
                [label("손쉬운 사용"), permission(AXIsProcessTrusted()), hint("창 정리: 다른 앱 창의 위치·크기를 바꿔요")],
                [label("화면 기록"), permission(CGPreflightScreenCaptureAccess()), hint("화면 캡처")],
                [label("미리 알림"), permission(EKEventStore.authorizationStatus(for: .reminder) == .fullAccess), hint("할 일 읽기·추가·끝내기")],
                [label("캘린더"), permission(EKEventStore.authorizationStatus(for: .event) == .fullAccess), hint("일정 읽기·추가·고치기")],
                [label("집중 모드 상태"), permission(FocusState.available), hint("집중 모드일 때 일정·할 일 알림을 띄우지 않으려고 켜져 있는지만 봐요")],
                [NSView(), ClosureButton("시스템 설정의 개인정보 보호 열기") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!) }],
            ]), ("단축키 한눈에", [
                [label("투데이뷰·작업 보드·할 일 적기·집중"), NSTextField(labelWithString: AppShortcut.allCases.map { $0.title + " " + $0.statusTitle }.joined(separator: " · ")),
                 hint("겹침이면 그 키는 Tasky로 오지 않아요. 시스템 설정 > 키보드 > 단축키에서 겹친 키를 끄면 다음 실행부터 걸려요.")],
                [label("메뉴 막대 설명"), ClosureButton("설명 다시 보기") { FirstUse.reset() }],
                [label("빠른 실행"), NSTextField(labelWithString: QuickRun.keyTitle.isEmpty ? "꺼짐" : QuickRun.keyTitle)],
                [label("클립보드 기록"), NSTextField(labelWithString: ClipWatcher.enabled ? HotKey.title() : "꺼짐")],
                [label("화면 캡처"), NSTextField(labelWithString: Capture.enabled ? CaptureMode.allCases.compactMap { m in m.key.map { m.title + " " + HotKey.title(keyCode: $0.code, modifiers: $0.mods) } }.joined(separator: " · ") : "꺼짐")],
                [label("창 정리"), NSTextField(labelWithString: SnapController.enabled ? "⌃⌥를 누르고 있으면 도움말" : "꺼짐")],
                [label("곰"), NSTextField(labelWithString: "누르기: 투데이뷰 · 오른쪽 클릭: 기능 메뉴")],
            ])])),
        ]
        let tabView = SettingsTabs(tabs: tabs) { [weak self] in
            self?.closeSettings()
            AppShortcut.actions[.board]?()
        }
        settingsTabs = tabView
        let size = tabView.frame.size
        // 불투명한 바탕(사용자 결정 2026-12-22): 흐림 재질은 배경화면에 따라 글이 안 보였다
        let back = NSBox(frame: CGRect(origin: .zero, size: size))
        back.boxType = .custom
        back.titlePosition = .noTitle
        back.borderWidth = 0
        back.fillColor = .windowBackgroundColor
        back.contentViewMargins = .zero
        back.wantsLayer = true
        back.layer?.cornerRadius = 12
        back.layer?.masksToBounds = true
        back.contentView = tabView

        let v = (pet.isVisible ? screen : NSScreen.main ?? screen).visibleFrame
        // 알약은 접힌 크기 기준(펼친 채 열어도 접히면 붙어 있게)
        let petFrame = spot.hasPill ? Geometry.islandFrame(spot: spot, expanded: false, center: CGPoint(x: pet.frame.midX, y: pet.frame.midY), in: v) : pet.frame
        let shown = petFrame.intersection(v).isNull ? petFrame : petFrame.intersection(v)
        // 펫 위, 안 되면 아래, 둘 다 넘치면 화면 가운데. 옆에 붙은 알약은 알약 옆에(알약이 설정 창을 가리지 않게)
        var x = min(max(shown.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8)
        var y = shown.maxY + 8 + size.height <= v.maxY ? shown.maxY + 8
            : shown.minY - size.height - 8 >= v.minY ? shown.minY - size.height - 8 : v.midY - size.height / 2
        if spot.hasPill && spot != .top {
            x = spot.mirrored ? shown.maxX + 8 : shown.minX - size.width - 8
            y = min(max(shown.midY - size.height / 2, v.minY + 8), v.maxY - size.height - 8)
        }
        let origin = pet.isVisible ? CGPoint(x: x, y: y) : CGPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2)   // 펫이 숨어 있으면 화면 가운데
        let panel = FloatingPanel(size: size)
        panel.keyable = true
        panel.setFrame(CGRect(origin: origin, size: size), display: false)
        panel.contentView = back
        panel.hasShadow = true
        panel.orderFrontRegardless()
        panel.makeKey()   // 켜진 스위치가 색으로 보이고 첫 클릭부터 듣는다
        settingsPanel = panel
        if pet.isVisible { follow(panel) }
        // 바깥(다른 앱)을 클릭하면 닫는다
        settingsMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in self?.closeSettings() }
    }

    /// 설정 '창 정리' 탭 (F15)
    private func snapSettings() -> NSView {
        func label(_ t: String) -> NSTextField { NSTextField(labelWithString: t) }
        func note(_ t: String) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: t)
            f.font = .systemFont(ofSize: 11)
            f.textColor = .secondaryLabelColor
            f.preferredMaxLayoutWidth = 320
            return f
        }
        func check(_ on: Bool, _ toggle: @escaping (Bool) -> Void) -> NSView { SettingsTabs.toggle(on, toggle) }
        let status = note("")
        let openPermission = ClosureButton("권한 열기") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        let statusRow = NSStackView(views: [status, openPermission])
        var rows: [(SnapAction, NSButton, NSTextField)] = []
        func keyTitle(_ a: SnapAction) -> String { a.key.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "없음" }
        func refresh() {
            let snap = SnapController.shared
            let apps = SnapController.runningSnapApps()
            openPermission.isHidden = !SnapController.enabled || AXIsProcessTrusted()
            status.stringValue = !SnapController.enabled ? "꺼져 있어요. 켜면 '손쉬운 사용' 권한을 요청해요."
                : !AXIsProcessTrusted() ? "손쉬운 사용 권한을 기다리고 있어요. 권한을 주면 바로 켜져요."
                : apps.isEmpty ? "켜져 있어요. 창을 화면 가장자리로 끌어도 맞춰져요."
                : "\(apps.joined(separator: ", "))이(가) 켜져 있어 같은 단축키는 겹칠 수 있어요."
            for (a, button, mark) in rows {
                button.title = keyTitle(a)
                switch snap.status[a] {
                case .system?: mark.stringValue = "겹침(시스템)"; mark.textColor = .systemRed
                case .taken?: mark.stringValue = "겹침(다른 앱)"; mark.textColor = .systemRed
                case .ours?: mark.stringValue = "겹침(Tasky 안)"; mark.textColor = .systemRed
                default: mark.stringValue = ""
                }
            }
        }
        var keyRows: [[NSView]] = []
        for a in SnapAction.allCases {
            let mark = NSTextField(labelWithString: "")
            mark.font = .systemFont(ofSize: 11)
            let record = ClosureButton(keyTitle(a)) {}
            record.handler = { [weak self, weak record] in
                self?.stopKeyRecorder()
                record?.title = "키를 누르세요…"
                HotKey.shared.unregister()
                SnapController.shared.stop()
                self?.keyRecorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                    self?.stopKeyRecorder()
                    // Esc 취소, ⌫만 누르면 지우기. ⌘·⌃·⌥ 중 하나는 있어야 한다
                    if e.keyCode == 51 && e.modifierFlags.intersection([.command, .control, .option]).isEmpty { a.key = nil }
                    else if e.keyCode != 53, !e.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                        a.key = (UInt32(e.keyCode), HotKey.carbonModifiers(e.modifierFlags))
                    }
                    SnapController.shared.start()
                    return nil
                }
            }
            let reset = ClosureButton("기본") { a.key = a.defaultKey; SnapController.shared.start() }
            rows.append((a, record, mark))
            keyRows.append([label(a.title), NSStackView(views: [record, reset, mark])])
        }
        SnapController.shared.onChange = { refresh() }
        refresh()
        return SettingsTabs.grid([(nil, [
            [label("단축키로 창 정리"), check(SnapController.enabled) { SnapController.shared.setEnabled($0) }, note("켜면 '손쉬운 사용' 권한을 물어요")],
            [NSView(), statusRow],
            [label("화면 끝으로 끌어 맞추기"), check(SnapController.dragOn) { SnapController.dragOn = $0 }, note("창을 왼쪽·오른쪽·위 끝이나 모서리로 끌어요")],
            [NSView(), note("단축키 버튼을 누르고 새 키를 누르세요. ⌫는 지우기, Esc는 취소예요.")],
        ] + keyRows)])
    }

    /// 설정 '화면 캡처' 탭 (F22)
    /// F23·F30 잠 안 자기 설정
    private func awakeSettings() -> NSView {
        func popup(_ items: [String], selected: Int, _ pick: @escaping (Int) -> Void) -> NSPopUpButton {
            let p = NSPopUpButton()
            let menu = NSMenu()
            for (i, title) in items.enumerated() { menu.addItem(ClosureMenuItem(title) { pick(i) }) }
            p.menu = menu
            p.selectItem(at: max(selected, 0))
            return p
        }
        func note(_ t: String) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: t)
            f.font = .systemFont(ofSize: 11); f.textColor = .secondaryLabelColor; f.preferredMaxLayoutWidth = 320
            return f
        }
        let status = note("확인하는 중이에요.")
        let remove = ClosureButton("권한 제거") {}
        remove.isHidden = true
        var after: () -> Void = {}
        let lid = SettingsTabs.toggle(Awake.lidAwake) { on in Awake.setLidAwake(on); after() }
        func refresh() {
            lid.state = Awake.lidAwake ? .on : .off
            DispatchQueue.global(qos: .userInitiated).async {   // sudo로 확인해서 느리다. 화면을 멈추지 않게 뒤에서
                let ok = LidSleep.installed
                DispatchQueue.main.async {
                    status.stringValue = ok ? "관리자 권한이 설치되어 있어요(뚜껑 막기 명령 두 개만)." : "처음 켤 때 관리자 암호를 한 번 물어요."
                    remove.isHidden = !ok
                }
            }
        }
        after = refresh
        remove.handler = { Awake.removePermission(); refresh() }
        refresh()
        return SettingsTabs.grid([(nil, [
            [NSTextField(labelWithString: "기본 시간"),
             popup(Awake.choices.map(\.title), selected: Awake.choices.firstIndex { $0.minutes == Awake.minutes } ?? 0) { Awake.minutes = Awake.choices[$0].minutes }],
            [NSView(), note("메뉴 막대 아이콘을 오른쪽 클릭하면 이 시간만큼 켜져요.")],
            [NSTextField(labelWithString: Awake.lidTitle), lid],
            [NSView(), note("잠 안 자기가 켜진 동안 뚜껑을 닫아도 Mac이 잠들지 않아요. 닫은 채 가방에 넣으면 뜨거워질 수 있어요.")],
            [NSTextField(labelWithString: "배터리 보호"),
             popup(Awake.batteryChoices.map { "\($0)% 아래면 풀기" }, selected: Awake.batteryChoices.firstIndex(of: Awake.lidBattery) ?? 2) {
                 Awake.lidBattery = Awake.batteryChoices[$0]; Awake.shared.syncLid(); Awake.shared.onChange?() }],
            [NSView(), status],
            [NSView(), remove],
        ])])
    }

    private func captureSettings() -> NSView {
        func label(_ t: String) -> NSTextField { NSTextField(labelWithString: t) }
        func note(_ t: String) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: t)
            f.font = .systemFont(ofSize: 11)
            f.textColor = .secondaryLabelColor
            f.preferredMaxLayoutWidth = 320
            return f
        }
        let status = note("")
        let openPermission = ClosureButton("권한 열기") { Capture.openPermission() }
        let folder = ClosureButton(Capture.folder.lastPathComponent) {}
        folder.handler = { [weak folder] in
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = Capture.folder
            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let url = panel.url { Capture.folder = url; folder?.title = url.lastPathComponent }
        }
        var rows: [(CaptureMode, NSButton, NSTextField)] = []
        func keyTitle(_ m: CaptureMode) -> String { m.key.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "없음" }
        func refresh() {
            let granted = Capture.hasPermission
            openPermission.isHidden = granted
            status.stringValue = !Capture.enabled ? "단축키가 꺼져 있어요. 메뉴 막대 메뉴로는 언제든 찍을 수 있어요."
                : granted ? "켜져 있어요. 찍으면 클립보드에 복사되고 오른쪽 아래에 미리보기가 떠요."
                : "화면 기록 권한이 필요해요. 권한을 켠 뒤 Tasky를 다시 열어야 할 수 있어요."
            for (m, button, mark) in rows {
                button.title = keyTitle(m)
                switch Capture.shared.status[m] {
                case .system?: mark.stringValue = "겹침(시스템)"; mark.textColor = .systemRed
                case .taken?: mark.stringValue = "겹침(다른 앱)"; mark.textColor = .systemRed
                case .ours?: mark.stringValue = "겹침(Tasky 안)"; mark.textColor = .systemRed
                default: mark.stringValue = ""
                }
            }
        }
        var keyRows: [[NSView]] = []
        for m in CaptureMode.allCases {
            let mark = NSTextField(labelWithString: "")
            mark.font = .systemFont(ofSize: 11)
            let record = ClosureButton(keyTitle(m)) {}
            record.handler = { [weak self, weak record] in
                self?.stopKeyRecorder()
                record?.title = "키를 누르세요…"
                HotKey.shared.unregister()
                SnapController.shared.stop()
                Capture.shared.stop()
                self?.keyRecorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                    self?.stopKeyRecorder()
                    // Esc 취소, ⌫만 누르면 지우기. ⌘·⌃·⌥ 중 하나는 있어야 한다
                    if e.keyCode == 51 && e.modifierFlags.intersection([.command, .control, .option]).isEmpty { m.key = nil }
                    else if e.keyCode != 53, !e.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                        m.key = (UInt32(e.keyCode), HotKey.carbonModifiers(e.modifierFlags))
                    }
                    Capture.shared.start()
                    return nil
                }
            }
            let reset = ClosureButton("기본") { m.key = m.defaultKey; Capture.shared.start() }
            rows.append((m, record, mark))
            keyRows.append([label(m.title), NSStackView(views: [record, reset, mark])])
        }
        Capture.shared.onChange = { refresh() }
        refresh()
        return SettingsTabs.grid([(nil, [
            [label("단축키로 화면 캡처"), SettingsTabs.toggle(Capture.enabled) { Capture.shared.setEnabled($0) }, note("켜면 '화면 기록' 권한을 물어요")],
            [NSView(), NSStackView(views: [status, openPermission])],
            [NSView(), note("단축키 버튼을 누르고 새 키를 누르세요. ⌫는 지우기, Esc는 취소예요.")],
        ] + keyRows + [
            [label("저장 폴더"), folder, note("편집 창에서 ⌘S를 누르면 여기에 PNG로 저장해요")],
        ])])
    }

    /// 설정 '할 일·일정' 탭 (F24)
    private func taskSettings() -> NSView {
        func label(_ t: String) -> NSTextField { NSTextField(labelWithString: t) }
        func note(_ t: String) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: t)
            f.font = .systemFont(ofSize: 11)
            f.textColor = .secondaryLabelColor
            f.preferredMaxLayoutWidth = 320
            return f
        }
        let store = TaskStore.shared
        let nudges = [0, 15, 30, 60, 120]
        func choice(_ titles: [String], selected: Int, _ pick: @escaping (Int) -> Void) -> NSPopUpButton {
            let p = NSPopUpButton()
            for (i, t) in titles.enumerated() { p.menu?.addItem(ClosureMenuItem(t) { pick(i) }) }
            p.selectItem(at: selected)
            return p
        }
        func status(_ type: EKEntityType, on: Bool) -> String {
            !on ? "꺼져 있어요" : !TaskStore.canAsk(type) ? "앱으로 실행해야 해요(dist/Tasky.app)"
                : TaskStore.granted(type) ? "켜져 있어요" : "권한이 필요해요. 권한을 켠 뒤 Tasky를 다시 열어야 할 수 있어요."
        }
        let remStatus = note(""), evStatus = note("")
        let remOpen = ClosureButton("권한 열기") { TaskStore.openPermission(.reminder) }
        let evOpen = ClosureButton("권한 열기") { TaskStore.openPermission(.event) }
        let remList = NSPopUpButton(), evList = NSPopUpButton()
        func fill(_ popup: NSPopUpButton, _ cals: [EKCalendar], selected: EKCalendar?, key: String) {
            popup.removeAllItems()
            for c in cals {
                let item = ClosureMenuItem(c.title) { UserDefaults.standard.set(c.calendarIdentifier, forKey: key) }
                popup.menu?.addItem(item)
                if c.calendarIdentifier == selected?.calendarIdentifier { popup.select(item) }
            }
            popup.isEnabled = !cals.isEmpty
        }
        // F34: 작업 보드 카테고리 = 미리 알림 목록. 켜고 끄기(연결만 바뀌고 목록은 그대로)와 새로 만들기
        let catBox = NSStackView()
        catBox.orientation = .vertical; catBox.alignment = .leading; catBox.spacing = 8
        let catProblem = note(""); catProblem.textColor = .systemRed
        func refreshCategories() {
            let lists = store.reminderAccess == .ok ? store.store.calendars(for: .reminder).filter(\.allowsContentModifications) : []
            let on = store.categoryIDs
            var rows: [NSView] = lists.map { c in
                let id = c.calendarIdentifier
                let dot = NSTextField(labelWithString: "●"); dot.font = .systemFont(ofSize: 10); dot.textColor = c.color ?? .systemGray
                let name = label(c.title); name.lineBreakMode = .byTruncatingTail
                name.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let sw = SettingsTabs.toggle(on.contains(id)) { isOn in
                    store.categoryIDs = store.categoryIDs.filter { $0 != id } + (isOn ? [id] : [])
                }
                sw.setAccessibilityLabel(c.title)
                let row = NSStackView(views: [dot, name, NSView(), sw])
                row.widthAnchor.constraint(equalToConstant: SettingsTabs.width - 76).isActive = true
                return row
            }
            if rows.isEmpty { rows = [note("위에서 '할 일'을 켜고 권한을 주면 미리 알림 목록이 여기에 보여요.")] }
            catBox.setViews(rows, in: .leading)
            SettingsTabs.refit(catBox)
        }
        let catName = NSTextField()
        catName.placeholderString = "새 카테고리 이름"
        catName.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let catAdd = ClosureButton("추가") {
            let name = catName.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            let problem = store.addCategories([name])
            catProblem.stringValue = problem ?? ""
            if problem == nil { catName.stringValue = "" }
            refreshCategories()
        }
        catName.target = catAdd; catName.action = #selector(NSButton.performClick(_:))
        (catName.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false   // ↩일 때만(칸을 벗어났다고 목록을 만들지 않게)
        func refresh() {
            remStatus.stringValue = status(.reminder, on: TaskStore.remindersOn)
            evStatus.stringValue = status(.event, on: TaskStore.eventsOn)
            remOpen.isHidden = !TaskStore.remindersOn || !TaskStore.canAsk(.reminder) || TaskStore.granted(.reminder)
            evOpen.isHidden = !TaskStore.eventsOn || !TaskStore.canAsk(.event) || TaskStore.granted(.event)
            fill(remList, TaskStore.granted(.reminder) ? store.store.calendars(for: .reminder).filter(\.allowsContentModifications) : [], selected: store.reminderCalendar(), key: "tasksReminderList")
            fill(evList, TaskStore.granted(.event) ? store.store.calendars(for: .event).filter(\.allowsContentModifications) : [],
                 selected: store.eventCalendar(), key: "tasksEventCalendar")
            refreshCategories()
        }
        refresh()
        // F26 빠른 실행 단축키
        func quickTitle() -> String { QuickRun.key.map { HotKey.title(keyCode: $0.code, modifiers: $0.mods) } ?? "없음" }
        let quickMark = NSTextField(labelWithString: ""); quickMark.font = .systemFont(ofSize: 11); quickMark.textColor = .systemRed
        let quickKey = ClosureButton(quickTitle()) {}
        func quickRefresh() {
            quickKey.title = quickTitle()
            quickMark.stringValue = QuickRun.status == .system ? "겹침(시스템)" : QuickRun.status == .taken ? "겹침(다른 앱)" : ""
        }
        quickKey.handler = { [weak self, weak quickKey] in
            self?.stopKeyRecorder()
            quickKey?.title = "키를 누르세요…"
            HotKey.shared.remove(id: QuickRun.hotKeyID)
            self?.keyRecorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                self?.stopKeyRecorder()
                if e.keyCode == 51 && e.modifierFlags.intersection([.command, .control, .option]).isEmpty { QuickRun.key = nil }
                else if e.keyCode != 53, !e.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                    QuickRun.key = (UInt32(e.keyCode), HotKey.carbonModifiers(e.modifierFlags))
                }
                QuickRun.register(); quickRefresh()
                return nil
            }
        }
        let quickReset = ClosureButton("기본") { UserDefaults.standard.removeObject(forKey: "quickRunKey"); QuickRun.register(); quickRefresh() }
        quickRefresh()
        return SettingsTabs.grid([(nil, [
            [label("할 일"), SettingsTabs.toggle(TaskStore.remindersOn) { on in store.setEnabled(.reminder, on) { refresh() } }, note("Tasky의 할 일은 Mac에 들어 있는 '미리 알림' 앱에 저장돼요. 그래서 iPhone 미리 알림에도 똑같이 보여요. 켜면 '미리 알림' 권한을 물어요.")],
            [NSView(), NSStackView(views: [remStatus, remOpen])],
            [label("할 일 저장할 목록"), remList],
            [NSView(), note("'미리 알림' 앱에는 '미리 알림'·'업무'처럼 목록이 여러 개 있을 수 있어요. 투데이뷰나 빠른 실행에서 새 할 일을 적으면 여기서 고른 목록에 들어가요. 할 일을 보여 줄 때는 모든 목록을 함께 보여 줘요.")],
        ]), ("작업 보드 카테고리", [
            [NSView(), note("켠 목록이 작업 보드의 열이 돼요. 켠 순서대로 왼쪽부터 놓이고, 꺼도 목록과 할 일은 지워지지 않아요.")],
            [NSView(), catBox],
            [NSView(), NSStackView(views: [catName, catAdd])],
            [NSView(), note("없는 이름이면 '미리 알림' 앱에 새 목록을 만들어요. iPhone에도 같이 생겨요.")],
            [NSView(), catProblem],
        ]), (nil, [
            [label("일정"), SettingsTabs.toggle(TaskStore.eventsOn) { on in store.setEnabled(.event, on) { refresh() } }, note("일정은 Mac의 '캘린더' 앱(iCloud·Google 계정 포함)에서 읽고 저장해요. 켜면 '캘린더' 권한을 물어요.")],
            [NSView(), NSStackView(views: [evStatus, evOpen])],
            [label("일정 저장할 캘린더"), evList],
            [NSView(), note("'캘린더' 앱에는 '집'·'직장'·Google 계정처럼 캘린더가 여러 개 있어요. 시간이 있는 입력(예: 내일 3시 치과)은 일정으로 저장되는데, 그때 들어갈 캘린더를 고르는 곳이에요. 볼 때는 모든 캘린더를 함께 보여 줘요.")],
            [label("할 일 알려 주기"), choice(nudges.map { $0 == 0 ? "끄기" : "\($0)분마다" }, selected: nudges.firstIndex(of: TaskStore.nudgeMinutes) ?? 3) { TaskStore.nudgeMinutes = nudges[$0] }],
            [NSView(), note("일정은 1시간 전에 알리고(다시 알려 줄 시간은 알림에서 고름), '알겠어요(알림 끄기)'를 누르지 않았으면 시작할 때 한 번 더 알려 줘요. 남은 할 일은 정한 간격마다 곰 옆에 알려 줘요. macOS 집중 모드가 켜져 있으면 띄우지 않아요.")],
            [label("알릴 때 소리"), SettingsTabs.toggle(TaskStore.soundOn) { TaskStore.soundOn = $0 }],
            [NSView(), note("시간이 된 항목은 macOS 알림으로도 와요. Tasky가 켜져 있으면 곰도 알려 줘요.")],
            [label("빠른 실행 단축키"), NSStackView(views: [quickKey, quickReset, quickMark])],
            [NSView(), note("어느 앱에서든 이 키를 누르면 화면 가운데에 명령 바가 떠요. 할 일·일정 적기, 기능 실행(캡처·창 정리 등), 할 일·클립보드 찾기를 한 줄로 해요.")],
            [NSView(), note("할 일 적기·기능 실행·찾기를 한 줄로 해요. ⌘P는 거의 모든 앱의 '프린트'라 ⌘⇧P를 기본으로 했어요.")],
        ])])
    }

    /// F24: 시간이 된 할 일·일정
    func taskDue(_ item: TaskNotice) {
        let bar = pet.isVisible ? nil : App.menuBarAnchor()   // F26: 메뉴 막대만 쓰면 상태 칸 아래에
        guard pet.isVisible || bar != nil else { return }
        petView.react(.jobWaiting)
        petView.play(Sprite.perk)
        if TaskStore.soundOn { NSSound(named: "Glass")?.play() }
        TaskAlertPanel.show(item, nextTo: bar?.frame ?? pet.frame, in: bar?.visible ?? screen.visibleFrame)
    }

    /// 설정 '클립보드' 탭
    private func clipboardSettings() -> NSView {
        func check(_ on: Bool, _ toggle: @escaping (Bool) -> Void) -> NSView { SettingsTabs.toggle(on, toggle) }
        func note(_ t: String) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: t)
            f.font = .systemFont(ofSize: 11)
            f.textColor = .secondaryLabelColor
            f.preferredMaxLayoutWidth = 320
            return f
        }
        let status = note("")
        func refresh() {
            status.stringValue = !ClipWatcher.enabled ? "꺼져 있어요"
                : HotKey.shared.registered ? "\(HotKey.title())로 기록 창을 열어요. 크롬 개발자 도구·Finder의 같은 단축키는 가려져요."
                : "\(HotKey.title())는 다른 앱이 쓰고 있어요. 다른 키를 골라 주세요."
        }
        refresh()
        let record = ClosureButton(HotKey.title()) {}
        record.handler = { [weak self, weak record] in
            self?.stopKeyRecorder()   // 두 번 눌러도 듣는 것은 하나
            record?.title = "키를 누르세요…"
            HotKey.shared.unregister()
            SnapController.shared.stop()
            self?.keyRecorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                self?.stopKeyRecorder()
                let mods = HotKey.carbonModifiers(e.modifierFlags)
                // Esc는 취소. ⌘·⌃·⌥ 중 하나는 있어야 한다(⇧만이면 대문자 입력을 빼앗음)
                if e.keyCode != 53, !e.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                    HotKey.keyCode = UInt32(e.keyCode)
                    HotKey.modifiers = mods
                    HotKey.shared.register()
                }
                record?.title = HotKey.title()
                refresh()
                return nil
            }
        }
        let limit = NSPopUpButton()
        let counts = [10, 20, 50, 100, 200]
        limit.addItems(withTitles: counts.map { "\($0)개" })
        limit.selectItem(at: counts.firstIndex(of: ClipStore.limit) ?? 2)
        let limitHandler = ClosureButton("") {}
        limitHandler.handler = { [weak limit] in if let i = limit?.indexOfSelectedItem { ClipStore.limit = counts[i] } }
        limit.target = limitHandler
        limit.action = #selector(ClosureButton.performClick(_:))
        settingsKeepAlive.append(limitHandler)
        let clear = ClosureButton("고정 빼고 지우기") { ClipStore.shared.update { $0.items.removeAll { !$0.pinned } } }
        let clearAll = ClosureButton("모두 지우기") { ClipStore.shared.update { $0.items.removeAll() } }
        let clearRow = NSStackView(views: [clear, clearAll])
        func label(_ t: String) -> NSTextField { NSTextField(labelWithString: t) }
        return SettingsTabs.grid([(nil, [
            [label("복사한 것 기록하기"), check(ClipWatcher.enabled) { on in
                ClipWatcher.enabled = on
                if on { HotKey.shared.register() } else { HotKey.shared.unregister() }
                refresh()
            }],
            [label("기록 열기 단축키"), record],
            [NSView(), status],
            [label("최대 기록 수"), limit, note("고정한 것은 세지 않아요")],
            [label("복사하면 펫이 받아 들기"), check(UserDefaults.standard.bool(forKey: "clipReact")) {
                UserDefaults.standard.set($0, forKey: "clipReact") }],
            [label("기록 지우기"), clearRow],
            [NSView(), note("비밀번호 관리자가 숨김 표시한 복사는 기록하지 않아요. 기록은 이 Mac에만 저장돼요.")],
        ])])
    }

    private var keyRecorder: Any?
    private func stopKeyRecorder() {
        if let m = keyRecorder {
            NSEvent.removeMonitor(m)
            // 녹화 동안 멈춘 단축키를 다시 건다(등록된 키는 녹화 칸까지 오지 않음)
            HotKey.shared.register()
            SnapController.shared.start()
            Capture.shared.start()
        }
        keyRecorder = nil
    }

    private func closeSettings() {
        stopKeyRecorder()
        SnapController.shared.onChange = {}
        Capture.shared.onChange = {}
        if let m = settingsMonitor { NSEvent.removeMonitor(m); settingsMonitor = nil }
        settingsPanel?.orderOut(nil)
        settingsPanel = nil
        settingsKeepAlive.compactMap { $0 as? KeyTestField }.forEach { $0.stop() }
        settingsKeepAlive.compactMap { $0 as? DebugTab }.forEach { $0.stop() }
        settingsKeepAlive = []
    }

    private func openDrawer(pinned: Bool) {
        hoverKeyTimer?.invalidate()
        hoverKeyTimer = nil
        guard drawer == nil else { return }
        let store = DrawerStore.shared
        store.pinned = pinned

        // 크기는 사용자가 크기 단추나 가장자리 끌기로 바꾼 크기만 기억한다. 처음에는 보통(칼럼 3개).
        let v = screen.visibleFrame
        let d = UserDefaults.standard
        if !d.bool(forKey: "drawerWClamped") {   // 예전 버전이 자동으로 넓혀 저장한 큰 폭은 처음 한 번 크게(칼럼 4개) 이하로
            d.set(true, forKey: "drawerWClamped")
            if d.double(forKey: "drawerW") > DrawerController.width(columns: 4) { d.set(DrawerController.width(columns: 4), forKey: "drawerW") }
        }
        let size = CGSize(
            width: min(d.double(forKey: "drawerW") > 0 ? d.double(forKey: "drawerW") : DrawerController.width(columns: 3), v.width - 16),
            height: min(d.double(forKey: "drawerH") > 0 ? d.double(forKey: "drawerH") : 560, v.height - 16))
        let shown = pet.frame.intersection(v)
        let c = Geometry.visibleCenter(of: pet.frame, in: v)
        // 펫이 화면 오른쪽에 있으면 서랍은 펫 왼쪽에 열리고, 넓어질 때 왼쪽으로 자란다
        let growsLeft = c.x > v.midX
        var x = growsLeft ? shown.minX - size.width - 8 : shown.maxX + 8
        var y = min(max(c.y - size.height / 2, v.minY + 8), v.maxY - size.height - 8)
        if spot == .top {   // 위(노치) 알약: 접힌 알약 바로 아래, 가운데 맞춤
            let pill = Geometry.islandFrame(spot: .top, expanded: false, center: c, in: v)
            x = pill.midX - size.width / 2
            y = max(pill.minY - size.height - 8, v.minY + 8)
        }
        x = min(max(x, v.minX + 8), v.maxX - size.width - 8)

        let panel = FloatingPanel(size: size)
        panel.keyable = true            // 클릭하면 키 입력(스페이스, Esc)을 받는다. 열 때는 포커스를 가져가지 않는다
        panel.styleMask.insert(.resizable)
        panel.minSize = CGSize(width: DrawerController.width(columns: 2), height: 320)
        panel.hasShadow = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = true   // 빈 곳(아래 막대 등)을 끌어 옮긴다
        panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: false)
        let content = DrawerController(size: size, onClose: { [weak self] in self?.closeDrawer() })
        // 크기 단추: 곰 쪽 변을 붙박고 반대쪽으로 자라거나 준다. 화면을 넘으면 안으로 밀고, 그래도 모자라면 화면 폭 − 16까지.
        let saveSize = { [weak panel] in
            guard let panel else { return }
            d.set(panel.frame.width, forKey: "drawerW")
            d.set(panel.frame.height, forKey: "drawerH")
        }
        content.onSize = { [weak panel] width in
            guard let panel else { return }
            let w = min(width, v.width - 16)
            var f = panel.frame
            if growsLeft { f.origin.x = f.maxX - w }
            f.size.width = w
            f.origin.x = min(max(f.origin.x, v.minX + 8), v.maxX - w - 8)
            panel.setFrame(f, display: true)
            saveSize()
        }
        content.onUserResize = saveSize
        panel.contentView = content.view
        content.updateLayout()
        panel.orderFrontRegardless()
        drawer = panel
        drawerContent = content
        follow(panel)   // 펫을 끌면 함께 움직인다
        drawerResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak content] _ in content?.updateLayout() }

        // 서랍 밖을 눌렀다가 끌지 않고 떼면 닫는다(고정하면 안 닫힘). 누르는 순간 닫지 않아서,
        // 고정하지 않아도 다른 앱에서 파일을 끌어 와 서랍에 넣을 수 있다. 다른 앱과 이 앱의 다른 창을 모두 본다.
        drawerMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] e in
                self?.drawerOutsideMouse(e, outside: true)
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] e in
                if let self, let drawer = self.drawer {
                    let outside = e.window !== drawer && e.window !== self.pet && !(e.window is QLPreviewPanel) && NSApp.modalWindow == nil
                    self.drawerOutsideMouse(e, outside: outside)
                }
                return e
            },
        ].compactMap { $0 }
    }

    private var drawerMonitors: [Any] = []
    private var drawerResizeObserver: Any?
    /// 서랍 밖에서 누른 자리(끌었는지 보려고)
    private var drawerPressAt: CGPoint?

    private func drawerOutsideMouse(_ e: NSEvent, outside: Bool) {
        switch e.type {
        case .leftMouseDown, .rightMouseDown:
            drawerPressAt = outside ? NSEvent.mouseLocation : nil
        default:
            guard let start = drawerPressAt else { return }
            drawerPressAt = nil
            let p = NSEvent.mouseLocation
            if hypot(p.x - start.x, p.y - start.y) < 4, !DrawerStore.shared.pinned { closeDrawer() }
        }
    }

    private func closeDrawer() {
        drawerMonitors.forEach(NSEvent.removeMonitor)
        drawerMonitors = []
        if let o = drawerResizeObserver { NotificationCenter.default.removeObserver(o); drawerResizeObserver = nil }
        drawerPressAt = nil
        drawer?.orderOut(nil)
        drawer = nil
        drawerContent = nil
        if spot.hasPill, !pet.frame.contains(NSEvent.mouseLocation) { place(animated: true) }
    }

    // MARK: 말풍선


    private func say(_ text: String, seconds: Double = 1.8) {
        bubble?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingMiddle
        let size = CGSize(width: min(label.intrinsicContentSize.width + 20, 420), height: 26)
        let panel = FloatingPanel(size: size)
        let box = NSView(frame: CGRect(origin: .zero, size: size))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.85).cgColor
        box.layer?.cornerRadius = 8
        label.frame = CGRect(x: 10, y: 5, width: size.width - 20, height: 16)
        box.addSubview(label)
        panel.contentView = box
        let v = screen.visibleFrame
        let c = Geometry.visibleCenter(of: pet.frame, in: v)
        let x = min(max(c.x - size.width / 2, v.minX + 8), v.maxX - size.width - 8)
        panel.setFrameOrigin(CGPoint(x: x, y: min(max(pet.frame.maxY, v.minY) + 6, v.maxY - size.height)))
        panel.orderFrontRegardless()
        bubble = panel
        follow(panel)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.bubble === panel { self?.bubble = nil }
        }
    }

    // MARK: 저장 (펫마다 따로)

    private func key(_ name: String) -> String { "pet.\(id).\(name)" }

    private func save() {
        let d = UserDefaults.standard
        d.set(spot.rawValue, forKey: key("dock"))
        d.set(origin.x, forKey: key("originX"))
        d.set(origin.y, forKey: key("originY"))
        d.set(screenID, forKey: key("screen"))
    }

    private func restore(index: Int) {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: key("dock")), let saved = Spot(saved: raw) {
            spot = saved
            origin = CGPoint(x: d.double(forKey: key("originX")), y: d.double(forKey: key("originY")))
            screenID = d.object(forKey: key("screen")) as? Int
            if DockOnly.on { spot = .dock }
        } else {
            // F34 처음 자리 = Dock(사용자 결정 Q4), 가운데에서 여러 마리면 조금씩 비켜 선다.
            spot = index == 0 || DockOnly.on ? .dock : .free
            let v = screen.visibleFrame
            let shift = CGFloat(index % 6) * 40
            origin = CGPoint(x: v.midX - petSize.width / 2 + shift, y: v.midY - petSize.height / 2 - shift)
        }
    }
}

/// 메뉴 막대 아이콘과 펫 목록. 펫 ID 목록을 저장해 다음 실행 때 같은 펫들을 다시 띄운다.
final class App: NSObject {
    private var pets: [PetController] = []
    private var statusItem: NSStatusItem!
    private var statusMenu = NSMenu()
    private var bearIcon: NSImage?
    private var awakeItem: NSMenuItem?
    private let statusHeader = StatusHeaderView()
    private var featureItems: [AppShortcut: NSMenuItem] = [:]
    private var briefingItem: NSMenuItem?
    private var peekItem: NSMenuItem?
    private var petOutItem: NSMenuItem?
    private var quickRunItem: NSMenuItem?
    private var captureItem: NSMenuItem?
    private var steamTimer: Timer?
    private var counter: Int

    override init() {
        counter = UserDefaults.standard.integer(forKey: "petCounter")
        super.init()
        let ids = UserDefaults.standard.stringArray(forKey: "pets") ?? []
        // F34: 여러 마리(사용자 결정 2026-12-03). F34 이전에 부른 펫(캐릭터를 고른 적 없음)은 첫 펫 말고는 띄우지 않는다
        for (k, id) in ids.enumerated() where k == 0 || !DockOnly.on && UserDefaults.standard.string(forKey: "pet.\(id).pixelCharacter") != nil { spawn(id: id) }
        let firstRun = pets.isEmpty || FirstUse.sample
        if pets.isEmpty { addPet() }
        if let first = pets.first(where: \.hasSpot) { keepOneSpot(first) }
        if !DockOnly.on { saveList() }   // Dock 전용이면 꺼내 두었던 다른 펫의 목록을 지우지 않는다
        if App.petsHidden { pets.forEach { $0.setVisible(false) } }
        setUpStatusItem()

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) {
            [weak self] _ in
            self?.synth.stop()
            KeySwitcher.shared.shutdown()
            Awake.shared.syncLid(quitting: true)
        }
        // F12: 켜 두었으면 감지 시작(권한 창은 띄우지 않음), 꺼져 있으면 비정상 종료 뒤 남은 Caps Lock 바꿈을 지운다
        KeySwitcher.shared.apply()
        KeySwitcher.cleanUpOnSignals()
        PerfSampler.shared.windows = { [weak self] in self?.pets.map(\.petWindow) ?? [] }
        // F16 클립보드: 감시·단축키, 복사하면 보이는 첫 펫이 받아 든다
        ClipWatcher.shared.onCopy = { [weak self] item in self?.pets.first { $0.isVisible }?.copied(item) }
        ClipWatcher.shared.apply()
        HotKey.shared.onPress = { ClipWindow.shared.toggle() }
        HotKey.shared.register()
        // F26 빠른 실행(⌘⇧P)
        QuickRun.onPress = { QuickRunWindow.shared.toggle() }
        QuickRunWindow.shared.runCommand = { [weak self] id in
            switch id {
            case "settings": (self?.pets.first { $0.isVisible } ?? self?.pets.first)?.openSettingsFromMenu()   // 메뉴 막대만이면 펫이 숨어 있다
            case "awake": Awake.shared.isOn ? Awake.shared.stop() : Awake.shared.start(minutes: Awake.minutes)
            default: break
            }
        }
        QuickRun.register()
        for s in AppShortcut.allCases { AppShortcut.actions[s] = { [weak self] in self?.runShortcut(s) } }
        // F34 12단계 집중: 켜는 동안 캐릭터 알림 동작은 미룬다(싱잉볼 쉼과 같은 방식). 울릴 때마다 모아 둔 것을 보낸다
        FocusSession.shared.onEvent = { [weak self] event in
            let m = FocusSession.shared.minutes
            func toast(_ text: String) { DoneToast.show(text: text, symbol: "timer", above: self?.pets.compactMap(\.pillFrame).first) }
            switch event {
            case .started:
                self?.awayStart("focus")
                toast("집중 시작 · \(m)분마다 알려 줘요")
            case .rang:
                self?.awayEnd("focus"); self?.awayStart("focus")
                TaskAlerts.shared.releaseHeld()
                self?.pets.filter(\.isVisible).forEach { $0.celebrateFocus() }
                NSSound(named: "Glass")?.play()
                toast("\(m)분 지났어요. 잠깐 쉬어요")
            case .stopped:
                self?.awayEnd("focus")
                TaskAlerts.shared.releaseHeld()
                toast("집중을 그만뒀어요")
            }
        }
        AppShortcut.register()
        // F34 13단계 처음 실행(design 14): 곰이 Dock 뒤에서 올라오고, 기능 설명이 붙은 메뉴 막대 메뉴를 한 번 열어 보여 준다
        if firstRun, !App.petsHidden {
            Ticker.once("처음 실행 인사", 0.8) { [weak self] _ in self?.pets.first?.riseFromDock() }
            Ticker.once("처음 실행 메뉴", 2) { [weak self] _ in self?.showStatusMenu() }
        }
        SnapController.shared.start()   // F15: 켜져 있을 때만 단축키·마우스 감시
        Capture.shared.start()   // F22: 켜져 있을 때만 단축키
        FocusState.start()
        TaskAlerts.shared.onDue = { [weak self] item in self?.pets.first { $0.isVisible }?.taskDue(item) }
        TaskStore.shared.start()   // F24: 켜져 있고 권한이 있을 때만 읽는다(권한 창은 띄우지 않음)
        PerfSampler.shared.update()   // --debug이고 기록이 켜져 있으면 바로 기록 시작

        // F8: 자리 비움 감지. 화면 잠금은 비공식 알림(앞으로 바뀌면 잠금 후 브리핑만 빠짐), 잠자기는 공식 알림.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.awayStart("lock") }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.awayEnd("lock") }
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.awayStart("sleep") }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.awayEnd("sleep"); FocusSession.shared.resync() }
    }

    /// F26 보이는 방식(곰과 알약 / 메뉴 막대만)이 바뀜
    static let viewModeChanged = Notification.Name("TaskyViewModeChanged")
    /// 메뉴 막대만 쓸 때 상태 칸 자리(알림·오늘 카드를 그 아래에). 아니면 nil
    static var menuBarAnchor: () -> (frame: CGRect, visible: CGRect)? = { nil }
    static var petsHidden: Bool {
        get { UserDefaults.standard.bool(forKey: "petsHidden") }
        set {
            UserDefaults.standard.set(newValue, forKey: "petsHidden")
            NotificationCenter.default.post(name: viewModeChanged, object: nil)
        }
    }

    func addPet() {
        spawn(id: UUID().uuidString)
        saveList()
    }

    private func spawn(id: String) {
        let index = counter
        counter += 1
        UserDefaults.standard.set(counter, forKey: "petCounter")
        let pet = PetController(id: id, index: index) { [weak self] in self?.pets ?? [] }
        pet.onBowl = { [weak self] in self?.openBowl(from: $0) }
        pet.setAwake(Awake.shared.isOn)
        pet.onTakeOut = { [weak self] in self?.takeOutPet() }
        pet.onRetire = { [weak self] in self?.retirePet($0) }
        pet.onSettled = { [weak self] p in self?.keepOneSpot(p) }
        pets.append(pet)
    }

    /// F34 12단계 펫 꺼내기: 바탕화면에 새 펫(아직 안 꺼낸 캐릭터부터)
    private func takeOutPet() {
        if DockOnly.on { App.petsHidden.toggle(); return }
        if App.petsHidden { App.petsHidden = false; return }   // '메뉴 막대만'이면 숨긴 캐릭터부터 꺼낸다
        let used = Set(pets.map(\.character))
        let id = UUID().uuidString
        UserDefaults.standard.set((PetController.characters.first { !used.contains($0.0) } ?? PetController.characters[0]).0, forKey: "pet.\(id).pixelCharacter")
        spawn(id: id)
        saveList()
    }

    private func retirePet(_ p: PetController) {
        guard pets.count > 1 else { return }
        p.retire()
        pets.removeAll { $0 === p }
        saveList()
    }

    /// 자리(Dock·메뉴 막대·가장자리)에 붙는 캐릭터는 하나: 새로 붙은 펫이 있으면 앞의 펫은 바탕화면 펫이 된다
    private func keepOneSpot(_ p: PetController) {
        guard p.hasSpot else { return }
        pets.filter { $0 !== p && $0.hasSpot }.forEach { $0.becomeFree() }
    }

    // MARK: 자리 비움 (F8)

    private var away = AwayState()

    private func awayStart(_ source: String) {
        if away.start(source) { pets.forEach { $0.leaveBriefing() } }
    }

    private func awayEnd(_ source: String) {
        if away.end(source) { pets.forEach { $0.collectBriefing() } }
    }

    // MARK: 싱잉볼 쉼 (F6)

    private var rest: RestSession?
    private var bowl: BowlWindow?
    private let synth = BowlSynth()
    private weak var restPet: PetController?

    /// 원형 메뉴 '싱잉볼' → 펫 옆 창을 열고 바로 쉼을 시작한다
    private func openBowl(from pet: PetController) {
        if let bowl { bowl.panel.orderFrontRegardless(); return }
        restPet = pet
        let a = pet.anchor
        let window = BowlWindow(nextTo: a.frame, in: a.visible, onStop: { [weak self] in self?.endRest() })
        window.bowl.onStrike = { [weak self] in
            self?.synth.strike()
            self?.restPet?.bowlStruck()
        }
        window.bowl.onRub = { [weak self] in self?.synth.rub(angularSpeed: $0) }
        bowl = window
        pet.follow(window.panel)
        rest = RestSession(start: Date())
        do { try synth.start(); synth.volume = BowlSynth.userVolume } catch { window.showSoundError() }
        pets.forEach { $0.setResting(true) }
        awayStart("rest")
    }

    /// 그만두기·Esc 모두 여기로
    private func endRest() {
        guard rest != nil else { bowl?.close(); bowl = nil; return }
        rest = nil
        pets.forEach { $0.setResting(false) }
        // 그만두면 끝 울림 없이 창을 바로 닫고 소리는 짧게 줄여 끈다(뚝 끊김 방지)
        bowl?.close()
        bowl = nil
        synth.fadeOutAndStop()
        // 쉼 중 보류는 알림을 막는 데만 쓰고, 그 사이 일은 브리핑(F8)이 보여 준다
        awayEnd("rest")
    }

    private func saveList() { UserDefaults.standard.set(pets.map(\.id), forKey: "pets") }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 앱 아이콘의 곰 윤곽(흑백 템플릿, 다크 모드에서 자동 반전). 없으면 체크 기호.
        let logo = Resources.bundle?.image(forResource: "MenuBarIcon") ?? NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
        logo?.isTemplate = true
        logo?.size = NSSize(width: 18, height: 18)
        logo?.accessibilityDescription = "Tasky"
        statusItem.button?.image = logo
        bearIcon = logo
        let menu = statusMenu
        // F34 11단계(design 90·91): 상태 한 줄 → 기능 4개(단축키, 처음엔 설명) → 캐릭터 → 그 밖의 기능 → 설정·끝내기
        let header = NSMenuItem()
        header.view = statusHeader
        menu.addItem(header)
        menu.addItem(.separator())
        for s in AppShortcut.allCases {
            let item = ClosureMenuItem(s.title) { [weak self] in DispatchQueue.main.async { self?.runShortcut(s, fromMenu: true) } }   // 메뉴가 닫힌 뒤 연다
            item.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            item.keyEquivalent = s.menuKey
            item.keyEquivalentModifierMask = [.option, .command]
            menu.addItem(item)
            featureItems[s] = item
        }
        menu.addItem(.separator())
        let petOut = ClosureMenuItem("캐릭터 꺼내기") { [weak self] in self?.takeOutPet() }
        petOut.image = NSImage(systemSymbolName: "pawprint", accessibilityDescription: nil)
        menu.addItem(petOut)
        petOutItem = petOut
        let change = ClosureMenuItem("캐릭터 바꾸기…") { [weak self] in SettingsTabs.openNext("pet"); self?.pets.first?.openSettingsFromMenu() }
        change.image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)
        if !DockOnly.on { menu.addItem(change) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("빠른 실행") { DispatchQueue.main.async { QuickRunWindow.shared.open() } })
        quickRunItem = menu.items.last
        let away = ClosureMenuItem("그 사이 소식") { [weak self] in DispatchQueue.main.async { self?.pets.first { $0.isVisible }?.openBriefing() } }
        menu.addItem(away)
        briefingItem = away
        menu.addItem(ClosureMenuItem("빼꼼") { [weak self] in DispatchQueue.main.async { self?.pets.first { $0.isVisible }?.togglePeek() } })
        peekItem = menu.items.last
        menu.addItem(.separator())
        // F23 잠 안 자기: 고르면 그 시간으로 바로 켜진다
        let awake = NSMenuItem(title: "잠 안 자기", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for c in Awake.choices { sub.addItem(ClosureMenuItem(c.title) { Awake.shared.start(minutes: c.minutes) }) }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem("끄기") { Awake.shared.stop() })
        // F30 뚜껑 닫아도 깨어 있기
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(Awake.lidTitle) { Awake.setLidAwake(!Awake.lidAwake) })
        let battery = NSMenuItem(title: "배터리 보호", action: nil, keyEquivalent: "")
        let batSub = NSMenu()
        for v in Awake.batteryChoices { batSub.addItem(ClosureMenuItem("\(v)%") { Awake.lidBattery = v; Awake.shared.syncLid(); Awake.shared.onChange?() }) }
        battery.submenu = batSub
        sub.addItem(battery)
        awake.submenu = sub
        menu.addItem(awake)
        awakeItem = awake
        // F22 화면 캡처: 단축키는 표시만(메뉴가 열려 있을 때만 동작)
        let capture = NSMenuItem(title: "화면 캡처", action: nil, keyEquivalent: "")
        let capSub = NSMenu()
        for m in CaptureMode.allCases { capSub.addItem(ClosureMenuItem(m.title) { Capture.shared.take(m) }) }
        capture.submenu = capSub
        menu.addItem(capture)
        captureItem = capture
        menu.addItem(.separator())
        // 바탕화면에서 펫을 숨겨 두고 메뉴 막대로만 쓸 수 있다(다시 켜도 기억)
        let shown = ClosureMenuItem("펫 보이기") {}
        shown.state = App.petsHidden ? .off : .on
        shown.handler = { [weak self, weak shown] in
            App.petsHidden.toggle()
            shown?.state = App.petsHidden ? .off : .on
        }
        NotificationCenter.default.addObserver(forName: App.viewModeChanged, object: nil, queue: .main) { [weak self, weak shown] _ in
            shown?.state = App.petsHidden ? .off : .on
            TodayCard.shared.close()
            self?.pets.forEach { $0.setVisible(!App.petsHidden, animated: true) }
            self?.refreshStatusTitle()
        }
        if !DockOnly.on { menu.addItem(shown); menu.addItem(.separator()) }   // Dock 전용이면 '꺼내기·들여보내기'가 같은 일
        let settings = ClosureMenuItem("설정…") { [weak self] in self?.pets.first?.openSettingsFromMenu() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Tasky 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // 왼쪽 클릭은 메뉴, 오른쪽(⌃)클릭은 메뉴 없이 잠 안 자기 켜기/끄기
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        Awake.shared.onChange = { [weak self] in self?.awakeChanged() }
        Awake.shared.restoreOnLaunch()
        // F26 메뉴 막대만: 상태 칸 제목(할 일 수 · 다음 일정 · 작업 점)
        App.menuBarAnchor = { [weak self] in
            guard App.petsHidden, let b = self?.statusItem.button, let w = b.window else { return nil }
            let f = w.convertToScreen(b.convert(b.bounds, to: nil))
            let s = NSScreen.screens.first { $0.frame.intersects(f) } ?? NSScreen.main
            return (f, s?.visibleFrame ?? f)
        }
        NotificationCenter.default.addObserver(forName: TaskStore.changedNote, object: nil, queue: .main) { [weak self] _ in self?.refreshStatusTitle() }
        titleTimer = Ticker.every("메뉴 막대 제목 갱신", 60) { [weak self] _ in self?.refreshStatusTitle() }
        refreshStatusTitle()
    }

    private var titleTimer: Timer?

    func refreshStatusTitle() {
        guard let b = statusItem?.button else { return }
        guard App.petsHidden else { b.title = ""; b.imagePosition = .imageOnly; return }
        let g = Glance.make(items: TaskStore.anyOn ? TaskStore.shared.items : [], tasksOn: TaskStore.anyOn, now: Date())
        let font = NSFont.menuBarFont(ofSize: 0)
        let t = NSMutableAttributedString(string: g.menuTitle.isEmpty ? "" : " " + g.menuTitle, attributes: [.font: font])
        b.attributedTitle = t
        b.imagePosition = t.length == 0 ? .imageOnly : .imageLeading
    }

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            Awake.shared.isOn ? Awake.shared.stop() : Awake.shared.start(minutes: Awake.minutes)
            return
        }
        showStatusMenu()
    }

    /// F26 메뉴 막대만: 메뉴 맨 위 '오늘 보기'에서 연다(상태 칸 아래)
    /// 단축키·메뉴 막대 기능: 펫이 보이면 그 펫에서, 메뉴 막대만 쓰면 상태 칸 아래·화면 가운데에서
    private func runShortcut(_ s: AppShortcut, fromMenu: Bool = false) {
        FocusPicker.shared.close()   // 투데이뷰·보드는 키 창이 되지 않아 저절로 안 닫힌다
        if let pet = pets.first(where: { $0.isVisible }) { return pet.runShortcut(s, fromMenu: fromMenu) }
        switch s {
        case .today, .write:
            FirstUse.mark(s)
            if TodayCard.shared.isOpen, s == .today { TodayCard.shared.close(); return }
            if !TodayCard.shared.isOpen { openTodayFromMenuBar() }
            if s == .write { TodayCard.shared.focusInput() }
        case .board:
            FirstUse.mark(s)
            TaskBoard.shared.onOpenSettings = { [weak self] in SettingsTabs.openNext("tasks"); self?.pets.first?.openSettingsFromMenu() }
            TaskBoard.shared.isOpen ? TaskBoard.shared.close() : TaskBoard.shared.open(on: NSScreen.main ?? NSScreen.screens[0])
        case .focus:
            FirstUse.mark(s)
            if FocusSession.shared.isOn { FocusSession.shared.stop() }
            else if !fromMenu, let m = FocusSession.chosen { FocusSession.shared.start(minutes: m) }
            else if let bar = App.menuBarAnchor() { TodayCard.shared.close(); FocusPicker.shared.open(at: MenuPlace.frame(spot: .menuBar, body: bar.frame, size: FocusPicker.size, in: bar.visible)) }
        }
    }

    private func openTodayFromMenuBar() {
        guard let bar = App.menuBarAnchor() else { return }
        TodayCard.shared.onOpenSettings = { [weak self] in SettingsTabs.openNext("tasks"); self?.pets.first?.openSettingsFromMenu() }
        TodayCard.shared.mascot = nil
        TodayCard.shared.open(near: { App.menuBarAnchor()?.frame ?? bar.frame }, in: bar.visible, below: true, parent: nil)
    }

    private func showStatusMenu() {
        refreshAwakeMenu()
        refreshCaptureMenu()
        refreshTopMenu()
        statusItem.menu = statusMenu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// 메뉴를 열 때마다 지금 단축키를 옆에 표시한다(켜져 있고 한 글자 키일 때만)
    private func refreshCaptureMenu() {
        for (item, m) in zip(captureItem?.submenu?.items ?? [], CaptureMode.allCases) {
            let key = Capture.enabled ? m.key : nil
            let ch = key.map { HotKey.title(keyCode: $0.code, modifiers: 0) } ?? ""
            item.keyEquivalent = ch.count == 1 ? ch.lowercased() : ""
            item.keyEquivalentModifierMask = key.map { HotKey.cocoaModifiers($0.mods) } ?? []
        }
    }

    /// '오늘 보기 — 할 일 3 · 2:00 치과', 빠른 실행 옆에 지금 단축키. 오늘 카드는 메뉴 막대만일 때만(펫이면 곰을 누르면 된다)
    private func refreshTopMenu() {
        statusHeader.update(head: pets.first?.headImage, items: TaskStore.anyOn ? TaskStore.shared.items : [])
        for (s, item) in featureItems {
            let on = AppShortcut.actions[s] != nil
            item.title = (s == .focus && FocusSession.shared.isOn ? "집중 그만" : s.title) + (on ? "" : "  (준비 중)")
            item.action = on ? #selector(ClosureMenuItem.run) : nil
            if #available(macOS 14.4, *) { item.subtitle = FirstUse.isNew(s) ? s.hint : nil }   // 처음 쓸 때만 한 줄 설명
            // 시스템과 겹친 단축키는 옆에 표시하지 않는다(눌러도 Tasky로 오지 않음)
            item.keyEquivalent = AppShortcut.status[s] == .ok ? s.menuKey : ""
        }
        quickRunItem?.title = QuickRun.keyTitle.isEmpty ? "빠른 실행" : "빠른 실행  " + QuickRun.keyTitle
        let pet = pets.first { $0.isVisible }
        let away = pet?.briefing.items.count ?? 0
        briefingItem?.title = "그 사이 소식 \(away)건"
        briefingItem?.isHidden = away == 0
        peekItem?.title = pet?.isDocked == true ? "빼꼼 그만" : "빼꼼"
        peekItem?.isHidden = pet == nil || DockOnly.on
        if DockOnly.on { petOutItem?.title = App.petsHidden ? "곰 꺼내기" : "곰 들여보내기" }
    }

    private func refreshAwakeMenu() {
        let a = Awake.shared
        awakeItem?.title = a.end.map { "잠 안 자기 (\(Awake.left($0.timeIntervalSinceNow)))" } ?? (a.isOn ? "잠 안 자기 (켜짐)" : "잠 안 자기")
        for item in awakeItem?.submenu?.items ?? [] {
            let m = Awake.choices.first { $0.title == item.title }?.minutes
            if item.title == Awake.lidTitle { item.state = Awake.lidAwake ? .on : .off; continue }
            item.state = a.isOn && m == Awake.minutes ? .on : .off
        }
        for item in awakeItem?.submenu?.items.last?.submenu?.items ?? [] { item.state = item.title == "\(Awake.lidBattery)%" ? .on : .off }
    }

    private func awakeChanged() {
        pets.forEach { $0.setAwake(Awake.shared.isOn) }   // F34: 곰 얼굴도 각성
        steamTimer?.invalidate(); steamTimer = nil
        guard Awake.shared.isOn else { statusItem.button?.image = bearIcon; return }
        statusItem.button?.image = AwakeIcon.image(bear: bearIcon, steam: 2)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // 3초 주기: 김 없음 → 낮게 → 높게
        var frame = 0
        steamTimer = Ticker.every("잠 안 자기 김", 1) { [weak self] _ in
            frame = (frame + 1) % 3
            self?.statusItem.button?.image = AwakeIcon.image(bear: self?.bearIcon, steam: frame)
        }
    }
}

/// 클로저로 동작하는 메뉴 항목
final class ClosureMenuItem: NSMenuItem {
    var handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func run() { handler() }
}

private extension NSScreen {
    var number: Int? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue }
}

/// 컴퓨터를 켤 때(로그인할 때) 함께 실행. 앱 번들이 아니라서 macOS 로그인 항목 API 대신
/// 사용자 LaunchAgent 파일로 처리한다.
/// shortcut: 지금 실행 파일 경로를 기록하므로 .build를 지우거나 옮기면 다시 켜야 한다, .app으로 포장하면 SMAppService로 바꾼다.
enum LoginItem {
    static let plist = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/com.tasky.pet.plist")

    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }

    static func set(_ on: Bool) {
        if !on { try? FileManager.default.removeItem(at: plist); return }
        let dict: [String: Any] = [
            "Label": "com.tasky.pet",
            "ProgramArguments": [Bundle.main.executablePath ?? CommandLine.arguments[0]],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
        ]
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        (dict as NSDictionary).write(to: plist, atomically: true)
    }
}

/// F28: 키 반복 미리보기. 지금 설정(시작까지·간격)으로 'ㅋ'가 이어지는 모습을 되풀이해 보여 준다
final class KeyRepeatDemo: NSView {
    private let text = NSTextField(labelWithString: "")
    private let key = NSTextField(labelWithString: "ㅋ")
    private var timer: Timer?
    override init(frame: NSRect) {
        super.init(frame: frame)
        key.font = .systemFont(ofSize: 13, weight: .bold); key.alignment = .center
        key.wantsLayer = true; key.layer?.cornerRadius = 6; key.layer?.borderWidth = 1
        key.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
        key.frame = CGRect(x: 0, y: 16, width: 28, height: 22)
        text.font = .monospacedSystemFont(ofSize: 13, weight: .medium); text.lineBreakMode = .byClipping
        text.frame = CGRect(x: 40, y: 18, width: frame.width - 40, height: 18)
        addSubview(key); addSubview(text)
        widthAnchor.constraint(equalToConstant: frame.width).isActive = true
        heightAnchor.constraint(equalToConstant: frame.height).isActive = true
        restart()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { timer?.invalidate() }
    override func viewDidMoveToWindow() { if window == nil { timer?.invalidate(); timer = nil } else if timer == nil { restart() } }

    /// 눌림(1.6초) → 쉼(0.8초)을 되풀이. 첫 글자 → 시작까지 기다림 → 간격마다 한 글자
    func restart() {
        timer?.invalidate()
        let initial = Double(KeyRepeat.ms(KeyRepeat.read(KeyRepeat.initial) ?? KeyRepeat.fallback(KeyRepeat.initial))) / 1000
        let rate = max(0.015, Double(KeyRepeat.ms(KeyRepeat.read(KeyRepeat.rate) ?? KeyRepeat.fallback(KeyRepeat.rate))) / 1000)
        let start = Date()
        timer = Ticker.every("키 반복 미리보기", 1.0 / 60) { [weak self] _ in
            guard let self else { return }
            let t = Date().timeIntervalSince(start).truncatingRemainder(dividingBy: 2.4)
            let down = t < 1.6
            let n = !down ? 0 : t < initial ? 1 : 1 + Int((t - initial) / rate) + 1
            self.key.layer?.backgroundColor = (down ? NSColor.controlAccentColor.withAlphaComponent(0.35) : NSColor.clear).cgColor
            self.text.stringValue = down ? String(repeating: "ㅋ", count: min(n, 40)) : ""
        }
    }
}
