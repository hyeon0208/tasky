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
        NotificationCenter.default.addObserver(forName: MainWindow.changed, object: nil, queue: .main) { [weak self] _ in self?.updateDockPill() }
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
        PillInfo.make(today: TaskStore.anyOn ? TaskStore.shared.today : TodayTasks(), done: doneFlash, now: Date(), focusEnd: FocusSession.shared.end, mac: SleepTimer.pill())
    }

    /// F34 Dock 자리 알약(design 103): 독에 있는 곰에 커서를 0.3초 올려 두면 곰 머리 위에 뜬다(사용자 결정 2026-12-05).
    /// 커서가 곰과 알약 둘 다 떠나면 숨긴다. Dock 자리의 첫 펫(자리 캐릭터)만, 옆 독이면 없음
    private var dockPill: DockPill?
    private var focusSign: FocusSign?
    private var dockPillWanted = false
    private var dockHoverWork: DispatchWorkItem?
    static let dockPillDwell: TimeInterval = 0.3

    private func dockHover(_ inside: Bool) {
        dockHoverWork?.cancel()
        guard inside, !dockPillWanted, InfoMode.current == .hover, !MainWindow.shared.isFront, !MenuList.shared.isOpen else { return }   // 합친 창이 맨 앞이거나 메뉴가 열려 있으면 알약은 안 띄운다
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.spot == .dock, !MainWindow.shared.isFront, !MenuList.shared.isOpen else { return }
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
              !MainWindow.shared.isFront, !MenuList.shared.isOpen else {
            if spot != .dock { dockPillWanted = false }
            if let d = dockPill, d.panel.isVisible { d.hide() }
            focusSign?.hide()
            return
        }
        let info = pillInfo(), body = bodyFrame
        let floor = (DockWatch.absent(on: screen) ? screen.frame.minY : DockWatch.top(of: screen)) + 8
        if focus, info.tint != .mac {   // 집중 중에는 작은 팻말만. 곧 잠든다는 알림([끄기])은 알약으로 보인다
            dockPill?.hide()
            let s = focusSign ?? {
                let s = FocusSign()
                s.onClick = { [weak self] in self?.openMain(.today) }
                focusSign = s
                return s
            }()
            s.show(at: CGPoint(x: body.midX, y: max(min(body.maxY, pet.frame.maxY) + 3, floor)), in: screen.frame)
            return
        }
        focusSign?.hide()
        let d = dockPill ?? {
            let d = DockPill()
            d.onClick = { [weak self] in self?.openMain(.today) }
            dockPill = d
            return d
        }()
        d.info = info
        if d.panel.isVisible, InfoMode.current != .always, !focus { return }   // 떠 있는 동안은 자리를 옮기지 않는다(독이 숨거나 곰이 내려가도)
        d.show(at: CGPoint(x: body.midX, y: max(min(body.maxY, pet.frame.maxY) + 6, floor)), avoiding: .null, in: screen.frame)
    }

    /// 완료 순간 초록 틴트(3초)
    private var doneFlash: (title: String, at: Date)?

    /// Dock 전용 끌기: 빼꼼한 채 독 막대 위에서 좌우로만. 다른 모니터로 끌면 그 모니터로 간다
    private func dockDragged(by delta: CGVector) {
        if dragOrigin == nil {
            touched()
            stopMoving()
            MenuList.shared.close(); hideDockPill()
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
    func setAwake(_ on: Bool) { petView.awake = on; refreshPill() }
    /// 켜져 있는 Mac 잠자기·계속 켜 두기를 알약에
    func refreshPill() {
        if let i = petView.island { petView.island = islandContent(expanded: i.expanded) }
        updateDockPill()
    }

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

    /// 오늘 찍은 캡처 띠
    func openCaptureStrip() { CaptureStrip.shared.toggle(near: bodyFrame, in: screen.visibleFrame) }
    func openFolderDrawer() { openDrawer(pinned: false) }
    /// 새로 뜨는 창이 곁에 놓일 자리
    var place: (spot: Spot, body: CGRect, visible: CGRect) { (spot, bodyFrame, screen.visibleFrame) }

    /// F34: 왼쪽 한 번 누르기 = 설정에서 고른 동작(기본 오늘 카드, 사용자 결정 2026-12-05). 만세·삐침 동작 없음
    func petClicked() {
        if !DrawerStore.shared.pinned, drawer != nil { closeDrawer() }   // 펫을 눌러도 바깥 클릭처럼 닫는다(끌기는 닫지 않고 함께 움직임)
        touched()
        stopMoving()
        if petView.island?.expanded == true { place(animated: false) }
        let id = ClickAction.current
        if id == ClickAction.menu { toggleMenu(); return }
        MenuList.shared.close()
        Actions.perform(Actions.clicks[id] ?? "today", self)
    }

    /// 합친 창. 곰 옆에 띄우고, 맨 앞에서 같은 탭을 다시 부르면 닫는다. `typing` = 할 일 적기(입력에 커서)
    private func openMain(_ tab: MainWindow.Tab, typing: Bool = false) {
        FirstUse.mark(tab == .all ? .board : tab == .focus ? .focus : typing ? .write : .today)
        stopWalk()
        MenuList.shared.close()
        hideDockPill()
        MainWindow.shared.show(tab, typing: typing, host: .init(place: { [weak self] in
            guard let self else { return (.dock, .zero, NSScreen.main?.visibleFrame ?? .zero) }
            return (self.spot, self.bodyFrame, self.screen.visibleFrame)
        }, mascot: petView.character?.image(.happy), openSettings: { [weak self] in SettingsWindow.shared.open("tasks", pet: self) }))
    }

    /// 오른쪽 클릭 메뉴 9줄(이름과 동작은 Actions)
    private var menuGroups: [[MenuList.Item]] {
        Actions.menuGroups(petTitle: canRetire || DockOnly.on ? "들여보내기" : "꺼내기") { [weak self] id in
            guard let self else { return }
            Actions.perform(id, self)
        }
    }
    /// 메뉴의 '들여보내기'
    func petMenuTapped() {
        if DockOnly.on {
            App.petsHidden = true
            DoneToast.show(text: "곰을 들여보냈어요. 메뉴 막대 아이콘에서 다시 꺼내요", symbol: "pawprint")
            return
        }
        canRetire ? onRetire(self) : onTakeOut()
    }

    /// F34 11단계 전역 단축키 · 메뉴 막대 메뉴에서
    func runShortcut(_ s: AppShortcut, fromMenu: Bool = false) {
        switch s {
        case .today: openMain(.today)
        case .write: openMain(.today, typing: true)
        case .board: openMain(.all)
        case .focus:
            // 단축키는 마지막에 고른 시간으로 바로 시작. 메뉴에서 열었거나 처음이면 집중 탭을 연다
            if !FocusSession.shared.isOn, !fromMenu, let m = FocusSession.chosen { FocusSession.shared.start(minutes: m) } else { focusTapped() }
        }
    }

    /// 집중 중이면 그만두고, 아니면 집중 탭을 연다
    private func focusTapped() {
        FirstUse.mark(.focus)
        if FocusSession.shared.isOn { FocusSession.shared.stop() } else { openMain(.focus) }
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
           !MenuList.shared.isOpen, !MainWindow.shared.isFront, Double.random(in: 0..<1) < 0.07 { petView.play(Sprite.tap) }
        guard spot == .free, isVisible, stepTimer == nil, !resting, !hovering, petView.base == .idle, petView.island == nil,
              pet.childWindows?.contains(where: \.isVisible) != true,   // 설정·서랍·소식 창이 붙어 있으면 창까지 끌려간다
              !FocusSession.shared.isOn, MenuList.shared.owner !== self || !MenuList.shared.isOpen, !MainWindow.shared.isFront,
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
    var pillFrame: CGRect? { [dockPill?.panel, focusSign?.panel].compactMap { $0 }.first(where: \.isVisible)?.frame }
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
        wheel.onClose = { [weak self] in
            if let self, self.petView.base == .fileNear { self.petView.react(self.calm) }
        }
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

    // 링크·글을 끌어다 놓으면 알림 예약
    func petTextNear(_ near: Bool) {
        if near { touched(); stopMoving(); petView.react(.fileNear) } else if petView.base == .fileNear { petView.react(calm) }
    }
    func petTextDropped(_ item: LaterItem) { LaterCard.pick(item) }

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
        items.append(WheelItem(title: "알림 예약", isFormat: false, detail: "정한 시각에\n다시 꺼내 줘요") { [weak self] in
            self?.wheel.close()
            LaterCard.pick(LaterItem(files: urls))
        })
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

    /// "⌥"
    static var drawerKeyTitle: String {
        let id = UserDefaults.standard.string(forKey: "drawerKey")
        return String((drawerKeys.first { $0.id == id } ?? drawerKeys[0]).title.prefix(1))
    }

    private var drawerKey: NSEvent.ModifierFlags {
        let id = UserDefaults.standard.string(forKey: "drawerKey")
        return Self.drawerKeys.first { $0.id == id }?.flag ?? .option
    }

    // MARK: 설정

    /// 곰 크기 단계(1~3)
    var size: Int { get { sizeStep } set { sizeStep = newValue } }

    /// F24: 시간이 된 할 일·일정
    func taskDue(_ item: TaskNotice) {
        let bar = pet.isVisible ? nil : App.menuBarAnchor()   // F26: 메뉴 막대만 쓰면 상태 칸 아래에
        guard pet.isVisible || bar != nil else { return }
        petView.react(.jobWaiting)
        petView.play(Sprite.perk)
        if TaskStore.soundOn { NSSound(named: "Glass")?.play() }
        TaskAlertPanel.show(item, nextTo: bar?.frame ?? pet.frame, in: bar?.visible ?? screen.visibleFrame)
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
        label.textColor = Style.ink
        label.lineBreakMode = .byTruncatingMiddle
        let size = CGSize(width: min(label.intrinsicContentSize.width + 20, 420), height: 26)
        let panel = FloatingPanel(size: size)
        let box = SolidView(frame: CGRect(origin: .zero, size: size), cornerRadius: 9)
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
        // 기능 찾기(⌘⇧P)와 기능 목록
        QuickRun.onPress = { QuickRunWindow.shared.toggle() }
        QuickRun.register()
        Actions.perform = { [weak self] in self?.perform($0, from: $1) }
        Actions.place = { [weak self] in
            if let p = self?.pets.first(where: \.isVisible) { return p.place }
            let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let bar = App.menuBarAnchor() ?? (CGRect(x: v.maxX - 40, y: v.maxY, width: 24, height: 24), v)
            return (.menuBar, bar.frame, bar.visible)
        }
        // 자리 비움 표시: 켜 둔 동안의 알림은 모아 두었다가 끝나면 한 창에
        AwaySign.shared.onStart = { [weak self] in self?.awayStart("sign") }
        AwaySign.shared.onEnd = { [weak self] in
            guard let self else { return }
            self.awayEnd("sign")
            let later = self.signLater.filter { l in LaterStore.shared.items.contains { $0.id == l.id } }
            self.signLater = []
            AwaySign.back(TaskAlerts.shared.takeHeld(), later)
        }
        // 알림 예약: 지난 것부터 모아 보이고, 그 뒤로 지켜본다. 집중 중에도 알린다(직접 정한 시각이라)
        LaterStore.shared.onDue = { [weak self] list in
            if AwaySign.shared.isOn { self?.signLater += list; return }
            self?.pets.filter(\.isVisible).forEach { $0.greet() }
            LaterCard.due(list)
        }
        NotificationCenter.default.addObserver(forName: LaterStore.changed, object: nil, queue: .main) { _ in MainWindow.shared.reload() }
        SleepTimer.shared.onChange = { [weak self] in self?.pets.forEach { $0.refreshPill() } }
        Ticker.once("지난 알림 예약 보기", 1.5) { _ in LaterStore.shared.check(); LaterStore.shared.watch() }
        for s in AppShortcut.allCases { AppShortcut.actions[s] = { [weak self] in self?.runShortcut(s) } }
        // F34 12단계 집중: 켜는 동안 캐릭터 알림 동작은 미룬다(싱잉볼 쉼과 같은 방식). 울릴 때마다 모아 둔 것을 보낸다
        FocusSession.shared.onEvent = { [weak self] event in
            let m = FocusSession.shared.minutes
            let seen = MainWindow.shared.isFront && MainWindow.shared.tab == .focus   // 집중 탭에서 이미 보인다. 안내가 단추를 가리지 않게 뺀다
            func toast(_ text: String) { DoneToast.show(text: text, symbol: "timer", above: self?.pets.compactMap(\.pillFrame).first) }
            switch event {
            case .started:
                self?.awayStart("focus")
                if seen { MainWindow.shared.close() }   // 큰 창 대신 곰 머리 위 팻말만 남긴다
                toast("집중 시작 · \(m)분마다 알려 줘요")
            case .rang:
                self?.awayEnd("focus"); self?.awayStart("focus")
                TaskAlerts.shared.releaseHeld()
                self?.pets.filter(\.isVisible).forEach { $0.celebrateFocus() }
                FocusSound.chosen.play()
                toast("\(m)분 지났어요. 잠깐 쉬어요")
            case .stopped:
                self?.awayEnd("focus")
                TaskAlerts.shared.releaseHeld()
                if !seen { toast("집중을 그만뒀어요") }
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
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.awayEnd("lock"); self?.cameBack() }
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in SleepTimer.shared.stop(); self?.awayStart("sleep") }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.awayEnd("sleep"); FocusSession.shared.resync(); LaterStore.shared.check(); self?.cameBack() }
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

    /// 기능 하나를 연다(메뉴 · 메뉴 막대 · 기능 찾기 · 곰 누르기). 곰이 들어가 있으면 메뉴 막대 아이콘 아래에
    private func perform(_ id: String, from: PetController?) {
        let pet = from ?? pets.first { $0.isVisible }
        if let s = AppShortcut(rawValue: id) { pet.map { $0.runShortcut(s, fromMenu: true) } ?? runShortcut(s, fromMenu: true); return }
        if id.hasPrefix("capture."), let m = CaptureMode(rawValue: String(id.dropFirst(8))) { Capture.shared.take(m); return }
        if id.hasPrefix("snap."), let a = SnapAction(rawValue: String(id.dropFirst(5))) { SnapController.shared.perform(a); return }
        switch id {
        case "quickrun": QuickRunWindow.shared.open()
        case "clip": ClipWindow.shared.open()
        case "captures":
            if let pet { pet.openCaptureStrip() } else { let p = Actions.place(); CaptureStrip.shared.toggle(near: p.body, in: p.visible) }
        case "drawer": pet?.openFolderDrawer() ?? DoneToast.show(text: "곰을 꺼내면 폴더 서랍을 열 수 있어요", symbol: "folder")
        case "away": AwaySign.shared.pick()
        case "memo": ResumeNote.write()
        case "sleep": SleepTimer.pick()
        case "keep": Awake.shared.isOn ? Awake.shared.stop() : Awake.shared.start(minutes: Awake.minutes)
        case "pet": pet?.petMenuTapped()
        case "settings": SettingsWindow.shared.open(pet: pet ?? pets.first)
        default: break
        }
    }

    // MARK: 자리 비움 (F8)

    private var away = AwayState()

    /// 자리 비움 표시 중에 시간이 된 알림 예약
    private var signLater: [LaterItem] = []

    /// 화면 잠금·잠자기에서 돌아옴: 하던 일 메모를 보인다(자리 비움 표시가 떠 있으면 끌 때)
    private func cameBack() {
        guard !AwaySign.shared.isOn, !Card.isOpen(.back) else { return }
        ResumeNote.back()
    }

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
        let petOut = ClosureMenuItem("곰 꺼내기") { [weak self] in self?.takeOutPet() }
        petOut.image = NSImage(systemSymbolName: "pawprint", accessibilityDescription: nil)
        menu.addItem(petOut)
        petOutItem = petOut
        let change = ClosureMenuItem("캐릭터 바꾸기…") { [weak self] in SettingsWindow.shared.open("pet", pet: self?.pets.first) }
        change.image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)
        if !DockOnly.on { menu.addItem(change) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("기능 찾기") { DispatchQueue.main.async { QuickRunWindow.shared.open() } })
        quickRunItem = menu.items.last
        let away = ClosureMenuItem("그 사이 소식") { [weak self] in DispatchQueue.main.async { self?.pets.first { $0.isVisible }?.openBriefing() } }
        menu.addItem(away)
        briefingItem = away
        menu.addItem(ClosureMenuItem("빼꼼") { [weak self] in DispatchQueue.main.async { self?.pets.first { $0.isVisible }?.togglePeek() } })
        peekItem = menu.items.last
        menu.addItem(.separator())
        // Mac 잠자기: 고르면 바로 켜진다. 표시(state)는 tag로 찾는다
        let awake = NSMenuItem(title: "Mac 잠자기", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        func title(_ t: String) { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; sub.addItem(i) }
        func item(_ t: String, _ tag: Int, _ run: @escaping () -> Void) { let i = ClosureMenuItem(t, run); i.tag = tag; sub.addItem(i) }
        title("시간 뒤 잠자기")
        for m in [15, 30, 60] { item(PillInfo.lead(m), 5000 + m) { SleepTimer.shared.start(minutes: m) } }
        sub.addItem(.separator())
        title("계속 켜 두기")
        for c in Awake.choices { item(c.title, 1000 + c.minutes) { Awake.shared.start(minutes: c.minutes) } }
        sub.addItem(.separator())
        item("끄기", 0) { SleepTimer.off() }
        sub.addItem(.separator())
        item(Awake.lidTitle, 1) { Awake.setLidAwake(!Awake.lidAwake) }
        let battery = NSMenuItem(title: "배터리가 적으면 풀기", action: nil, keyEquivalent: "")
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
        let shown = ClosureMenuItem("곰 보이기") {}
        shown.state = App.petsHidden ? .off : .on
        shown.handler = { [weak self, weak shown] in
            App.petsHidden.toggle()
            shown?.state = App.petsHidden ? .off : .on
        }
        NotificationCenter.default.addObserver(forName: App.viewModeChanged, object: nil, queue: .main) { [weak self, weak shown] _ in
            shown?.state = App.petsHidden ? .off : .on
            self?.pets.forEach { $0.setVisible(!App.petsHidden, animated: true) }
            self?.refreshStatusTitle()
        }
        if !DockOnly.on { menu.addItem(shown); menu.addItem(.separator()) }   // Dock 전용이면 '꺼내기·들여보내기'가 같은 일
        let settings = ClosureMenuItem("설정…") { [weak self] in SettingsWindow.shared.open(pet: self?.pets.first) }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Tasky 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // 왼쪽 클릭은 메뉴, 오른쪽(⌃)클릭은 메뉴 없이 계속 켜 두기 켜기/끄기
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
        let t0 = TaskStore.anyOn ? TaskStore.shared.today : TodayTasks()
        let g = Glance.make(items: t0.timed, count: t0.count, tasksOn: TaskStore.anyOn, now: Date())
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
        if let pet = pets.first(where: { $0.isVisible }) { return pet.runShortcut(s, fromMenu: fromMenu) }
        switch s {
        case .today: openMain(.today)
        case .write: openMain(.today, typing: true)
        case .board: openMain(.all)
        case .focus:
            FirstUse.mark(s)
            if FocusSession.shared.isOn { FocusSession.shared.stop() }
            else if !fromMenu, let m = FocusSession.chosen { FocusSession.shared.start(minutes: m) }
            else { openMain(.focus) }
        }
    }

    /// 곰을 들여보냈을 때: 메뉴 막대 아이콘 아래에
    private func openMain(_ tab: MainWindow.Tab, typing: Bool = false) {
        FirstUse.mark(tab == .all ? .board : tab == .focus ? .focus : typing ? .write : .today)
        MainWindow.shared.show(tab, typing: typing, host: .init(place: {
            let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let bar = App.menuBarAnchor() ?? (CGRect(x: v.maxX - 40, y: v.maxY, width: 24, height: 24), v)
            return (.menuBar, bar.frame, bar.visible)
        }, mascot: nil, openSettings: { [weak self] in SettingsWindow.shared.open("tasks", pet: self?.pets.first) }))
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
        statusHeader.update(head: pets.first?.headImage, today: TaskStore.anyOn ? TaskStore.shared.today : TodayTasks())
        for (s, item) in featureItems {
            let on = AppShortcut.actions[s] != nil
            item.title = (s == .focus && FocusSession.shared.isOn ? "집중 그만두기" : s.title) + (on ? "" : "  (준비 중)")
            item.action = on ? #selector(ClosureMenuItem.run) : nil
            if #available(macOS 14.4, *) { item.subtitle = FirstUse.isNew(s) ? s.hint : nil }   // 처음 쓸 때만 한 줄 설명
            // 시스템과 겹친 단축키는 옆에 표시하지 않는다(눌러도 Tasky로 오지 않음)
            item.keyEquivalent = AppShortcut.status[s] == .ok ? s.menuKey : ""
        }
        quickRunItem?.title = QuickRun.keyTitle.isEmpty ? "기능 찾기" : "기능 찾기  " + QuickRun.keyTitle
        let pet = pets.first { $0.isVisible }
        let away = pet?.briefing.items.count ?? 0
        briefingItem?.title = "그 사이 소식 \(away)건"
        briefingItem?.isHidden = away == 0
        peekItem?.title = pet?.isDocked == true ? "빼꼼 그만" : "빼꼼"
        peekItem?.isHidden = pet == nil || DockOnly.on
        if DockOnly.on { petOutItem?.title = App.petsHidden ? "곰 꺼내기" : "곰 들여보내기" }
    }

    private func refreshAwakeMenu() {
        let a = Awake.shared, t = SleepTimer.shared
        awakeItem?.title = t.isOn ? SleepTimer.pill().text : a.end.map { "Mac 계속 켜 두는 중 (\(Awake.left($0.timeIntervalSinceNow)))" } ?? (a.isOn ? "Mac 계속 켜 두는 중" : "Mac 잠자기")
        for item in awakeItem?.submenu?.items ?? [] {
            item.state = (item.tag == 1 && Awake.lidAwake) || (a.isOn && item.tag == 1000 + Awake.minutes) || (t.isOn && item.tag == 5000 + t.minutes) ? .on : .off
        }
        for item in awakeItem?.submenu?.items.last?.submenu?.items ?? [] { item.state = item.title == "\(Awake.lidBattery)%" ? .on : .off }
    }

    private func awakeChanged() {
        SettingsWindow.shared.refresh()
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
            self.key.layer?.backgroundColor = (down ? Style.on.withAlphaComponent(0.35) : NSColor.clear).cgColor
            self.text.stringValue = down ? String(repeating: "ㅋ", count: min(n, 40)) : ""
        }
    }
}
