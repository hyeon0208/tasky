import AppKit
import EventKit

// F34 10단계 작업 보드(design 94~97, plan 2·5).
// 위 띠 = 작업 중 & 추천(N / 8), 아래 = 카테고리 열(높음·보통·낮음 필터, "+ 할 일").
// 끌어 놓기: 열 안 순서·카테고리 옮기기·우선순위(놓은 자리 위 항목을 따름), 띠로 올리면 작업 시작, 작업 카드를 열로 내리면 큐로.
// `TASKY_SAMPLE_BOARD=1|full|empty`면 예시 내용(실제 미리 알림은 읽거나 쓰지 않음).

struct BoardCategory { var id: String; var name: String; var color: NSColor }

struct BoardData {
    enum State { case ok, off, noAccess(TaskStore.Access), noCategories }
    var state: State = .ok
    var cats: [BoardCategory] = []
    var working: [TaskItem] = []
    /// cats와 같은 순서, 작업 중이 아닌 큐 항목만(우선순위·저장 순서)
    var columns: [[TaskItem]] = []
    var since: [String: Date] = [:]
    var missing: [String] = []
    var recommend: TaskItem? {
        TaskQueue.recommend(columns: zip(cats, columns).map { ($0.id, $1) }, working: working)
    }
    func catName(_ id: String?) -> String { cats.first { $0.id == id }?.name ?? "" }
    func catColor(_ id: String?) -> NSColor? { cats.first { $0.id == id }?.color }
}

enum BoardOp {
    case start(TaskItem), stop(TaskItem), complete(TaskItem)
    /// col 열의 index번째(움직인 항목을 뺀 열 기준)에 놓기. priority = 놓은 자리 우선순위
    case place(TaskItem, col: Int, index: Int, priority: TaskPriority)
    case setPriority(TaskItem, TaskPriority)
    case add(String, col: Int)
}

final class TaskBoard: NSObject {
    static let shared = TaskBoard()
    private var panel: FloatingPanel?
    private var board: BoardView?
    private var glass: LiquidGlassView?
    private var monitors: [Any] = []
    private var openedAt = CGPoint.zero
    var isOpen: Bool { panel != nil }
    var onOpenSettings: () -> Void = {}

    func toggle(on screen: NSScreen) { isOpen ? close() : open(on: screen) }

    func open(on screen: NSScreen) {
        close()
        let v = screen.visibleFrame
        let size = CGSize(width: min(1180, v.width - 80), height: min(720, v.height - 80))
        let p = FloatingPanel(size: size)
        p.appearance = Theme.current.appearance
        p.keyable = true   // "+ 할 일" 입력칸(앱을 앞으로 가져오지는 않음)
        p.hasShadow = true
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        let g = LiquidGlassView(frame: root.bounds, cornerRadius: 28, theme: .current)
        g.autoresizingMask = [.width, .height]
        let b = BoardView(frame: root.bounds)
        b.autoresizingMask = [.width, .height]
        b.onClose = { [weak self] in self?.close() }
        b.onOpenSettings = { [weak self] in self?.close(); self?.onOpenSettings() }
        root.addSubview(g)
        root.addSubview(b)
        p.contentView = root
        p.isMovable = true   // 빈 곳을 끌면 창이 움직인다(BoardView.mouseDown)
        // 옮긴 자리를 기억한다(어느 화면이든 안에 다 들어올 때만). 없으면 가운데
        let saved = UserDefaults.standard.string(forKey: "boardOrigin").map { CGRect(origin: NSPointFromString($0), size: size) }
        let mid = CGRect(x: (v.midX - size.width / 2).rounded(), y: (v.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        p.setFrame(saved.flatMap { f in NSScreen.screens.contains { $0.visibleFrame.contains(f) } ? f : nil } ?? mid, display: false)
        openedAt = p.frame.origin
        panel = p; board = b; glass = g
        if BoardSample.shared == nil { TaskStore.shared.reload() }
        b.reload()
        p.orderFrontRegardless()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.panel, let b = self.board else { return e }
                if e.keyCode == 53 { if !b.cancelEditing() { self.close() }; return nil }   // Esc: 입력 중이면 입력만 닫기
                if e.keyCode == 36, !b.isEditing, b.startToast() { return nil }   // ↩: 추천 알림의 [시작]
                return e
            },
        ].compactMap { $0 }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.changedNote, object: nil)
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        NotificationCenter.default.removeObserver(self, name: TaskStore.changedNote, object: nil)
        NotificationCenter.default.removeObserver(self, name: Theme.changedNote, object: nil)
        if let o = panel?.frame.origin, o != openedAt { UserDefaults.standard.set(NSStringFromPoint(o), forKey: "boardOrigin") }
        panel?.orderOut(nil); panel = nil; board = nil; glass = nil
    }

    @objc private func changed() { board?.reload() }
    @objc private func themeChanged() {
        panel?.appearance = Theme.current.appearance
        glass?.theme = .current
        board?.reload()
    }

    // MARK: 데이터

    static func load() -> BoardData {
        if let s = BoardSample.shared { return s.data() }
        let store = TaskStore.shared
        var d = BoardData()
        guard TaskStore.remindersOn else { d.state = .off; return d }
        let access = store.reminderAccess
        guard access == .ok else { d.state = .noAccess(access); return d }
        store.syncWorkingSince()
        d.cats = store.categories.map { BoardCategory(id: $0.calendarIdentifier, name: $0.title, color: $0.color ?? .systemGray) }
        d.missing = store.missingDefaultCategories
        if d.cats.isEmpty { d.state = .noCategories }
        d.working = Array(store.working.prefix(TaskQueue.limit))
        d.columns = store.columns().map { $0.items.filter { !$0.working } }
        d.since = store.workingSince
        return d
    }

    /// 바꾸기 하나. 실패하면 이유
    static func apply(_ op: BoardOp, _ d: BoardData) -> String? {
        if let s = BoardSample.shared { return s.apply(op, d) }
        let store = TaskStore.shared
        switch op {
        case .start(let i): return store.setWorking(i, true)
        case .stop(let i): return store.setWorking(i, false)
        case .complete(let i): store.complete(i); return nil
        case .setPriority(let i, let p): return store.setPriority(i, p)
        case .add(let title, let col):
            guard let list = store.categories.first(where: { $0.calendarIdentifier == d.cats[col].id }) else { return "목록을 찾지 못했어요." }
            return store.add(title: title, date: nil, hasTime: false, asEvent: false, list: list)
        case .place(let i, let col, let index, let p):
            let cat = d.cats[col].id
            if i.working, let e = store.setWorking(i, false) { return e }
            if i.listID != cat {
                guard let list = store.categories.first(where: { $0.calendarIdentifier == cat }) else { return "목록을 찾지 못했어요." }
                if let e = store.move(i, to: list) { return e }
            }
            if i.priority != p, let e = store.setPriority(i, p) { return e }
            let ids = d.columns[col].map(\.id).filter { $0 != i.id }
            store.setOrder(TaskQueue.dropOrder(ids, moving: i.id, at: index), of: cat)
            return nil
        }
    }
}

// MARK: - 예시(개발 확인용, 디자인 94와 같은 내용)

final class BoardSample {
    static let shared: BoardSample? = ProcessInfo.processInfo.environment["TASKY_SAMPLE_BOARD"].map(BoardSample.init)
    private var items: [TaskItem] = []
    private var order: [String: [String]] = [:]
    private let cats: [BoardCategory]
    private let since = Date().addingTimeInterval(-25 * 60)

    init(mode: String) {
        func c(_ n: String, _ r: Int, _ g: Int, _ b: Int) -> BoardCategory { BoardCategory(id: n, name: n, color: NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)) }
        cats = [c("일", 0x3B, 0x82, 0xF6), c("개발/프로젝트", 0xA8, 0x55, 0xF7), c("공부", 0x06, 0xB6, 0xD4), c("생활", 0x22, 0xC5, 0x5E), c("아이디어", 0x94, 0xA3, 0xB8)]
        func t(_ title: String, _ list: String, _ p: TaskPriority = .normal, w: Bool = false) -> TaskItem {
            TaskItem(id: title, title: title, date: nil, hasTime: false, isEvent: false, listID: list, priority: p, working: w)
        }
        items = [t("견적서 작성", "일", w: true), t("디자인 시안 정리", "개발/프로젝트", w: true), t("블로그 글 초안", "개발/프로젝트", w: true),
                 t("SwiftUI 강의 3강", "공부", w: true), t("이사 업체 알아보기", "생활", w: true),
                 t("거래처 회신", "일", .high), t("월간 보고서", "일"), t("독 빼꼼 목업 다듬기", "개발/프로젝트", .high), t("리팩터링 메모", "개발/프로젝트"),
                 t("다크 모드 실험", "개발/프로젝트", .low), t("영어 단어 30개", "공부"), t("은행 들르기", "생활", .high), t("우유 사기", "생활"), t("책장 정리", "생활", .low),
                 t("캐릭터 날씨 반응", "아이디어"), t("명령어 팔레트", "아이디어")]
        if mode == "full" { items += [t("월말 정산", "일", w: true), t("발표 자료", "일", w: true), t("독서 30쪽", "공부", w: true)] }
        if mode == "empty" { items.removeAll { $0.listID == "공부" && !$0.working } }
    }

    func data() -> BoardData {
        var d = BoardData()
        d.cats = cats
        d.working = items.filter(\.working)
        d.columns = cats.map { c in TaskQueue.column(items.filter { $0.listID == c.id && !$0.working }, order: order[c.id] ?? []) }
        d.since = Dictionary(uniqueKeysWithValues: d.working.enumerated().map { ($1.id, since.addingTimeInterval(Double(-$0 * 40 * 60))) })
        return d
    }

    func apply(_ op: BoardOp, _ d: BoardData) -> String? {
        func edit(_ id: String, _ f: (inout TaskItem) -> Void) { if let k = items.firstIndex(where: { $0.id == id }) { f(&items[k]) } }
        switch op {
        case .start(let i):
            guard TaskQueue.canStart(working: items.filter(\.working).count) else { return "작업 중은 \(TaskQueue.limit)개까지예요. 하나를 끝내거나 내려놓아 주세요." }
            edit(i.id) { $0.working = true }
        case .stop(let i): edit(i.id) { $0.working = false }
        case .complete(let i): items.removeAll { $0.id == i.id }
        case .setPriority(let i, let p): edit(i.id) { $0.priority = p }
        case .add(let title, let col): items.append(TaskItem(id: title + "\(items.count)", title: title, date: nil, hasTime: false, isEvent: false, listID: cats[col].id))
        case .place(let i, let col, let index, let p):
            let cat = cats[col].id
            edit(i.id) { $0.working = false; $0.listID = cat; $0.priority = p }
            order[cat] = TaskQueue.dropOrder(d.columns[col].map(\.id).filter { $0 != i.id }, moving: i.id, at: index)
        }
        NotificationCenter.default.post(name: TaskStore.changedNote, object: nil)
        return nil
    }
}

// MARK: - 그리기

private enum BInk {
    static var dark: Bool { Theme.current == .dark }
    static var main: NSColor { Theme.current.ink }
    static var muted: NSColor { main.withAlphaComponent(0.62) }
    static var faint: NSColor { main.withAlphaComponent(0.35) }
    static var band: NSColor { dark ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 1, alpha: 0.30) }
    static var column: NSColor { dark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 1, alpha: 0.26) }
    static var card: NSColor { dark ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 1, alpha: 0.78) }
    static var row: NSColor { dark ? NSColor(white: 1, alpha: 0.11) : NSColor(white: 1, alpha: 0.62) }
    static let orange = NSColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1)
    static let red = NSColor(srgbRed: 0xEF / 255.0, green: 0x44 / 255.0, blue: 0x44 / 255.0, alpha: 1)
    static func text(_ s: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p])
    }
}

private final class BoardView: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    var onClose: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    private var data = BoardData()
    private var filter: TaskPriority?
    /// 끝낸 직후 추천 알림(95)
    private var toast: TaskItem?
    private var problem: String?

    private enum Hit {
        case card(TaskItem), check(TaskItem), start(TaskItem), row(TaskItem, col: Int), add(Int), filter(TaskPriority?)
        case addCategory, createDefaults, toastStart, toastLater, button(() -> Void)
    }
    private var hits: [(CGRect, Hit)] = []
    private var bandRect = CGRect.zero
    private var colRects: [CGRect] = []
    /// 열마다 보이는 줄(필터 적용) 자리
    private var rowRects: [[(CGRect, TaskItem)]] = []
    private let rowH: CGFloat = 38, rowGap: CGFloat = 8

    // 끌기
    private var press: (item: TaskItem, at: CGPoint, offset: CGPoint, size: CGSize)?
    private var dragging = false
    private var dragAt = CGPoint.zero

    private var editor: NSTextField?
    private var editingCol = -1
    var isEditing: Bool { editor != nil }

    func reload() {
        data = TaskBoard.load()
        if let t = toast, !data.columns.joined().contains(where: { $0.id == t.id }) { toast = nil }
        if editor != nil, editingCol >= data.cats.count { _ = cancelEditing() }
        needsDisplay = true
    }

    private func run(_ op: BoardOp) {
        let before = data
        problem = TaskBoard.apply(op, before)
        if problem != nil { NSSound.beep() }
        if case .complete(let i) = op, problem == nil {   // 95: 자리가 비면 추천
            toast = TaskQueue.recommend(columns: zip(before.cats, before.columns).map { ($0.id, $1) }, working: before.working.filter { $0.id != i.id })
        }
        if case .start(let i) = op, toast?.id == i.id { toast = nil }
        reload()
    }

    @discardableResult func startToast() -> Bool {
        guard let t = toast else { return false }
        toast = nil
        run(.start(t))
        return true
    }

    // MARK: 배치 + 그리기(한 번에: 그리면서 누를 자리를 모은다)

    override func draw(_ dirtyRect: NSRect) {
        hits = []; colRects = []; rowRects = []
        let pad: CGFloat = 24, w = bounds.width, inner = w - pad * 2
        let full = !TaskQueue.canStart(working: data.working.count)

        // 머리줄
        let title = BInk.text("작업 보드", 22, BInk.main, .bold)
        title.draw(at: CGPoint(x: pad, y: 18))
        var x = pad + title.size().width + 14
        if case .ok = data.state {
            let n = BInk.text("작업 중 \(data.working.count) / \(TaskQueue.limit)", 15, BInk.muted, .medium)
            n.draw(at: CGPoint(x: x, y: 24)); x += n.size().width + 24
            BInk.text("⚑ 작업 중 · 주황 테두리 = 자리가 빈 카테고리의 추천", 12, BInk.muted).draw(at: CGPoint(x: x, y: 27))
        }
        var cx = w - pad
        cx = chip("+ 카테고리", right: cx, y: 22, hit: .addCategory) - 8
        if case .ok = data.state { _ = chip("끌어서 우선순위·카테고리·순서 바꾸기", right: cx, y: 22, hit: nil) }

        switch data.state {
        case .off: return notice("미리 알림이 꺼져 있어요", "설정에서 켜면 작업 보드에 카테고리별 할 일이 보여요.", [("설정 열기", onOpenSettings)])
        case .noAccess(let a):
            let ask: (String, () -> Void) = a == .notAsked
                ? ("권한 허용", { [weak self] in TaskStore.shared.setEnabled(.reminder, true) { self?.reload() } })
                : ("시스템 설정 열기", { TaskStore.openPermission(.reminder) })
            return notice("미리 알림에 접근할 수 없어요", "권한을 켜면 카테고리(미리 알림 목록)별 할 일을 불러와요.", [ask, ("다시 시도", { [weak self] in TaskStore.shared.start(); self?.reload() })])
        case .noCategories:
            return notice("카테고리가 없어요", "기본 카테고리 \(data.missing.joined(separator: " · ")) 목록을 미리 알림에 만들까요? 아이폰 미리 알림에도 같이 생겨요.",
                          [("목록 만들기", { [weak self] in self?.createDefaults() }), ("설정에서 연결", onOpenSettings)])
        case .ok: break
        }

        // 위 띠: 작업 중 & 추천
        bandRect = CGRect(x: pad, y: 62, width: inner, height: 168)
        let overBand = dragging && bandRect.contains(dragAt) && !(press?.item.working ?? true)
        fill(bandRect, 20, overBand ? BInk.orange.withAlphaComponent(0.18) : BInk.band)
        BInk.text("작업 중 & 추천 (\(data.working.count) / \(TaskQueue.limit))", 14, BInk.main, .bold).draw(at: CGPoint(x: bandRect.minX + 18, y: bandRect.minY + 14))
        let rec = full ? nil : data.recommend
        let right = full ? BInk.text("가득 참 — 하나를 끝내거나 큐로 내려놓으면 시작할 수 있어요", 12, BInk.orange, .semibold)
                         : BInk.text("작업 중 \(data.working.count)" + (rec == nil ? "" : " · 추천 1"), 12, BInk.muted)
        right.draw(at: CGPoint(x: bandRect.maxX - 18 - right.size().width, y: bandRect.minY + 16))
        var cards: [(TaskItem, Bool)] = data.working.map { ($0, false) }
        if let rec { cards.append((rec, true)) }
        let cardsRect = CGRect(x: bandRect.minX + 16, y: bandRect.minY + 44, width: bandRect.width - 32, height: 108)
        if cards.isEmpty {
            dashed(cardsRect, 14)
            let t = BInk.text("작업 중인 일이 없어요 · 아래 큐에서 끌어 올리면 시작해요", 13, BInk.muted)
            t.draw(at: CGPoint(x: cardsRect.midX - t.size().width / 2, y: cardsRect.midY - t.size().height / 2))
        } else {
            let gap: CGFloat = 12, minW: CGFloat = 150
            let fit = max(1, Int((cardsRect.width + gap) / (minW + gap)))
            let shown = cards.count <= fit ? cards : Array(cards.prefix(fit - 1))
            let slots = max(cards.count <= fit ? cards.count : fit, min(fit, 5))
            let cw = ((cardsRect.width - gap * CGFloat(slots - 1)) / CGFloat(slots)).rounded(.down)
            for (k, c) in shown.enumerated() {
                card(CGRect(x: cardsRect.minX + CGFloat(k) * (cw + gap), y: cardsRect.minY, width: cw, height: cardsRect.height), c.0, recommended: c.1)
            }
            if shown.count < cards.count {
                let r = CGRect(x: cardsRect.minX + CGFloat(shown.count) * (cw + gap), y: cardsRect.minY, width: cw, height: cardsRect.height)
                dashed(r, 14)
                let t = BInk.text("+\(cards.count - shown.count)개 더", 14, BInk.muted, .semibold)
                t.draw(at: CGPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
            }
        }

        // 필터 줄 + 알림
        var fy = bandRect.maxY + 20
        BInk.text("대기 큐", 13, BInk.muted, .semibold).draw(at: CGPoint(x: pad + 4, y: fy))
        var fx = pad + 66
        for (name, p) in [("전체", nil), ("높음", TaskPriority.high), ("보통", .normal), ("낮음", .low)] as [(String, TaskPriority?)] {
            let t = BInk.text(name, 13, filter == p ? BInk.main : BInk.muted, filter == p ? .bold : .regular)
            let r = CGRect(x: fx - 8, y: fy - 3, width: t.size().width + 16, height: 22)
            if filter == p { fill(r, 11, BInk.band) }
            t.draw(at: CGPoint(x: fx, y: fy))
            hits.append((r, .filter(p)))
            fx = r.maxX + 6
        }
        if let problem {
            let t = BInk.text(problem, 12, BInk.red, .semibold)
            t.draw(at: CGPoint(x: w - pad - t.size().width, y: fy + 1))
        } else if !data.missing.isEmpty, BoardSample.shared == nil {
            let bx = chip("목록 만들기", right: w - pad, y: fy - 3, hit: .createDefaults)
            let t = BInk.text("기본 카테고리 \(data.missing.joined(separator: " · ")) 목록이 없어요", 12, BInk.muted)
            t.draw(at: CGPoint(x: bx - 10 - t.size().width, y: fy + 1))
        }
        fy += 32

        // 카테고리 열
        let n = max(1, data.cats.count), cgap: CGFloat = 14
        let colW = ((inner - cgap * CGFloat(n - 1)) / CGFloat(n)).rounded(.down)
        let colH = bounds.height - pad - fy
        for (k, cat) in data.cats.enumerated() {
            let r = CGRect(x: pad + CGFloat(k) * (colW + cgap), y: fy, width: colW, height: colH)
            colRects.append(r)
            column(r, k, cat)
        }

        // 끝낸 직후 추천 알림(95)
        if let t = toast {
            let tw = min(560, inner), th: CGFloat = 52
            let r = CGRect(x: (w - tw) / 2, y: bounds.height - pad - th - 52, width: tw, height: th)
            fill(r, 16, BInk.dark ? NSColor(white: 0.16, alpha: 0.96) : NSColor(white: 1, alpha: 0.96))
            BInk.orange.setStroke(); let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 16, yRadius: 16); b.lineWidth = 1.5; b.stroke()
            var bx = chip("나중에", right: r.maxX - 12, y: r.midY - 11, hit: .toastLater)
            bx = chip("시작 ↩", right: bx - 6, y: r.midY - 11, hit: .toastStart, accent: true)
            let s = NSMutableAttributedString(attributedString: BInk.text("자리가 비었어요 — 추천: ", 13, BInk.muted))
            s.append(BInk.text(t.title, 13, BInk.main, .bold))
            s.draw(with: CGRect(x: r.minX + 16, y: r.midY - 9, width: bx - r.minX - 28, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }

        // 끄는 중인 항목
        if dragging, let p = press {
            let r = CGRect(origin: CGPoint(x: dragAt.x - p.offset.x, y: dragAt.y - p.offset.y), size: p.size)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow(); sh.shadowBlurRadius = 10; sh.shadowColor = NSColor.black.withAlphaComponent(0.3); sh.shadowOffset = NSSize(width: 0, height: -3); sh.set()
            fill(r, 10, BInk.dark ? NSColor(white: 0.25, alpha: 0.95) : NSColor(white: 1, alpha: 0.95))
            NSGraphicsContext.restoreGraphicsState()
            BInk.text(p.item.title, 13.5, BInk.main, .medium).draw(with: CGRect(x: r.minX + 14, y: r.midY - 9, width: r.width - 24, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private func card(_ r: CGRect, _ item: TaskItem, recommended: Bool) {
        let hidden = dragging && press?.item.id == item.id
        fill(r, 14, BInk.card.withAlphaComponent(hidden ? 0.04 : (BInk.dark ? 0.13 : 0.78)))
        let border = recommended ? BInk.orange : BInk.main.withAlphaComponent(0.85)
        border.setStroke()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14); b.lineWidth = recommended ? 2 : 1.5; b.stroke()
        if hidden { return }
        var y = r.minY + 14
        if let c = data.catColor(item.listID) {
            c.setFill(); NSBezierPath(ovalIn: CGRect(x: r.minX + 14, y: y + 4, width: 8, height: 8)).fill()
        }
        BInk.text(data.catName(item.listID), 12, BInk.muted).draw(with: CGRect(x: r.minX + 28, y: y, width: r.width - 64, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        y += 22
        let t = BInk.text((recommended ? "" : "⚑ ") + item.title, 14.5, BInk.main, .bold)
        t.draw(with: CGRect(x: r.minX + 14, y: y, width: r.width - 28, height: 40), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if recommended {
            BInk.text("추천", 12.5, BInk.orange, .bold).draw(at: CGPoint(x: r.minX + 14, y: r.maxY - 28))
            let bt = BInk.text("시작", 12.5, .white, .bold)
            let br = CGRect(x: r.maxX - 14 - bt.size().width - 20, y: r.maxY - 32, width: bt.size().width + 20, height: 22)
            fill(br, 11, BInk.orange)
            bt.draw(at: CGPoint(x: br.minX + 10, y: br.minY + 3))
            hits.append((br.insetBy(dx: -4, dy: -4), .start(item)))
        } else {
            let e = PillInfo.elapsed(data.since[item.id], now: Date())
            BInk.text(e.isEmpty ? "진행 중" : (e.hasSuffix("분") ? e + "째" : e), 12, BInk.muted).draw(at: CGPoint(x: r.minX + 14, y: r.maxY - 26))
            let cr = CGRect(x: r.maxX - 32, y: r.maxY - 30, width: 18, height: 18)   // 누르면 끝내기
            BInk.main.withAlphaComponent(0.5).setStroke()
            let o = NSBezierPath(ovalIn: cr); o.lineWidth = 1.5; o.stroke()
            hits.append((cr.insetBy(dx: -5, dy: -5), .check(item)))
        }
        hits.append((r, .card(item)))
    }

    private func column(_ r: CGRect, _ k: Int, _ cat: BoardCategory) {
        let over = dragging && r.contains(dragAt)
        fill(r, 18, over ? BInk.band.blended(withFraction: 0.3, of: cat.color) ?? BInk.band : BInk.column)
        cat.color.setFill(); NSBezierPath(ovalIn: CGRect(x: r.minX + 16, y: r.minY + 21, width: 9, height: 9)).fill()
        let all = data.columns[k]
        let items = filter.map { f in all.filter { $0.priority == f } } ?? all
        BInk.text(cat.name, 14.5, BInk.main, .bold).draw(with: CGRect(x: r.minX + 32, y: r.minY + 16, width: r.width - 72, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let cnt = BInk.text("\(items.count)", 12, BInk.muted)
        cnt.draw(at: CGPoint(x: r.maxX - 16 - cnt.size().width, y: r.minY + 18))

        let addR = CGRect(x: r.minX + 14, y: r.maxY - 14 - 34, width: r.width - 28, height: 34)
        var y = r.minY + 48
        var rects: [(CGRect, TaskItem)] = []
        let room = Int((addR.minY - 8 - y + rowGap) / (rowH + rowGap))
        let shown = items.count <= room ? items : Array(items.prefix(max(0, room - 1)))
        for item in shown {
            let rr = CGRect(x: r.minX + 14, y: y, width: r.width - 28, height: rowH)
            rects.append((rr, item))
            if !(dragging && press?.item.id == item.id) {
                fill(rr, 10, BInk.row)
                if item.priority != .normal {   // 우선순위 표시: 높음 빨강 점, 낮음 흐린 점
                    (item.priority == .high ? BInk.red : BInk.faint).setFill()
                    NSBezierPath(ovalIn: CGRect(x: rr.minX + 9, y: rr.midY - 3, width: 6, height: 6)).fill()
                }
                BInk.text(item.title, 13.5, BInk.main, .medium).draw(with: CGRect(x: rr.minX + 22, y: rr.midY - 9, width: rr.width - 32, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                dashed(rr, 10)
            }
            hits.append((rr, .row(item, col: k)))
            y += rowH + rowGap
        }
        rowRects.append(rects)
        if shown.count < items.count {
            BInk.text("+\(items.count - shown.count)개 더", 12, BInk.muted).draw(at: CGPoint(x: r.minX + 22, y: y + 8))
        }
        if items.isEmpty {   // 96
            let a = BInk.text(filter == nil ? "대기 중인 할 일이 없어요" : "이 우선순위에는 없어요", 13, BInk.muted, .medium)
            let b = BInk.text("+ 할 일 또는 ⌥⌘N", 12, BInk.faint)
            a.draw(at: CGPoint(x: r.midX - a.size().width / 2, y: r.midY - 20))
            b.draw(at: CGPoint(x: r.midX - b.size().width / 2, y: r.midY + 2))
        }
        if over, let p = press {   // 놓을 자리 선
            let idx = dropIndex(k, at: dragAt, moving: p.item)
            let ly = idx.visible < rects.count ? rects[idx.visible].0.minY - rowGap / 2 : (rects.last.map { $0.0.maxY + rowGap / 2 } ?? r.minY + 44)
            BInk.orange.setFill()
            NSBezierPath(roundedRect: CGRect(x: r.minX + 14, y: ly - 1.5, width: r.width - 28, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
        if editingCol != k {
            dashed(addR, 10)
            let t = BInk.text("+ 할 일", 13, BInk.muted)
            t.draw(at: CGPoint(x: addR.midX - t.size().width / 2, y: addR.midY - t.size().height / 2))
        }
        hits.append((addR, .add(k)))
    }

    private func notice(_ title: String, _ body: String, _ buttons: [(String, () -> Void)]) {
        let r = CGRect(x: bounds.midX - 260, y: bounds.midY - 80, width: 520, height: 150)
        fill(r, 20, BInk.band)
        let t = BInk.text(title, 17, BInk.main, .bold)
        t.draw(at: CGPoint(x: r.minX + 24, y: r.minY + 22))
        let p = NSMutableParagraphStyle(); p.lineSpacing = 2
        NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: BInk.muted, .paragraphStyle: p])
            .draw(with: CGRect(x: r.minX + 24, y: r.minY + 52, width: r.width - 48, height: 40), options: [.usesLineFragmentOrigin])
        var x = r.minX + 24
        for (k, b) in buttons.enumerated() {
            let bt = BInk.text(b.0, 13, k == 0 ? .white : BInk.main, .semibold)
            let br = CGRect(x: x, y: r.maxY - 44, width: bt.size().width + 28, height: 28)
            fill(br, 14, k == 0 ? NSColor.controlAccentColor : BInk.band)
            bt.draw(at: CGPoint(x: br.minX + 14, y: br.midY - bt.size().height / 2))
            hits.append((br, .button(b.1)))
            x = br.maxX + 10
        }
    }

    /// 오른쪽 끝을 맞춘 작은 알약 단추. 왼쪽 끝 x를 돌려준다
    private func chip(_ s: String, right: CGFloat, y: CGFloat, hit: Hit?, accent: Bool = false) -> CGFloat {
        let t = BInk.text(s, 12, accent ? .white : BInk.main, .medium)
        let r = CGRect(x: right - t.size().width - 20, y: y, width: t.size().width + 20, height: 22)
        fill(r, 11, accent ? BInk.orange : BInk.band)
        t.draw(at: CGPoint(x: r.minX + 10, y: r.midY - t.size().height / 2))
        if let hit { hits.append((r, hit)) }
        return r.minX
    }

    private func fill(_ r: CGRect, _ radius: CGFloat, _ c: NSColor) {
        c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
    private func dashed(_ r: CGRect, _ radius: CGFloat) {
        BInk.faint.setStroke()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        b.setLineDash([4, 3], count: 2, phase: 0); b.lineWidth = 1; b.stroke()
    }

    // MARK: 놓을 자리

    /// 보이는 줄 기준 자리와, 움직인 항목을 뺀 전체 열 기준 자리·우선순위
    private func dropIndex(_ col: Int, at p: CGPoint, moving: TaskItem) -> (visible: Int, index: Int, priority: TaskPriority) {
        let visible = rowRects[col].filter { $0.1.id != moving.id }
        let v = visible.firstIndex { p.y < $0.0.midY } ?? visible.count
        let list = data.columns[col].filter { $0.id != moving.id }
        let index: Int
        if v < visible.count { index = list.firstIndex { $0.id == visible[v].1.id } ?? list.count }
        else if let last = visible.last, let k = list.firstIndex(where: { $0.id == last.1.id }) { index = k + 1 }
        else { index = list.count }
        let pri = filter ?? TaskQueue.dropPriority(list, at: index, keep: moving.priority)
        // 그린 선 자리: 움직인 항목 자신의 줄은 빼고 셈
        let drawn = rowRects[col].firstIndex { $0.1.id == (v < visible.count ? visible[v].1.id : "") } ?? rowRects[col].count
        return (drawn, index, pri)
    }

    // MARK: 마우스

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func hit(_ p: CGPoint) -> Hit? { hits.last { $0.0.contains(p) }?.1 }   // 위에 그린 것 먼저

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        press = nil; dragging = false
        if editor != nil, !(editor!.frame.contains(p)) { commitEditing() }
        switch hit(p) {
        case .card(let i): if let r = hits.first(where: { if case .card(let c) = $0.1 { return c.id == i.id }; return false })?.0, i.working {
            press = (i, p, CGPoint(x: min(p.x - r.minX, 120), y: 19), CGSize(width: min(r.width, 240), height: rowH)) }
        case nil:   // 빈 곳: 창 옮기기
            window?.performDrag(with: event)
        case .row(let i, _): if let r = rowRects.joined().first(where: { $0.1.id == i.id })?.0 {
            press = (i, p, CGPoint(x: p.x - r.minX, y: p.y - r.minY), r.size) }
        default: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pr = press else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !dragging, hypot(p.x - pr.at.x, p.y - pr.at.y) < 4 { return }
        dragging = true; dragAt = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { press = nil; dragging = false; needsDisplay = true }
        if dragging, let pr = press {
            if bandRect.contains(p) { if !pr.item.working { run(.start(pr.item)) }; return }
            if let col = colRects.firstIndex(where: { $0.contains(p) }) {
                let d = dropIndex(col, at: p, moving: pr.item)
                run(.place(pr.item, col: col, index: d.index, priority: d.priority))
            }
            return
        }
        switch hit(p) {
        case .check(let i): run(.complete(i))
        case .start(let i): run(.start(i))
        case .filter(let f): filter = f
        case .add(let k): beginEditing(k)
        case .addCategory: onOpenSettings()
        case .createDefaults: createDefaults()
        case .toastStart: startToast()
        case .toastLater: toast = nil
        case .button(let f): f()
        default: break
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let item: TaskItem
        switch hit(p) {
        case .card(let i), .check(let i), .start(let i), .row(let i, _): item = i
        default: return nil
        }
        let m = NSMenu()
        if item.working {
            m.addItem(ClosureMenuItem("끝내기") { [weak self] in self?.run(.complete(item)) })
            m.addItem(ClosureMenuItem("큐로 내려놓기") { [weak self] in self?.run(.stop(item)) })
        } else {
            m.addItem(ClosureMenuItem("작업 시작") { [weak self] in self?.run(.start(item)) })
            m.addItem(ClosureMenuItem("끝내기") { [weak self] in self?.run(.complete(item)) })
            m.addItem(.separator())
            for (name, pr) in [("높음", TaskPriority.high), ("보통", .normal), ("낮음", .low)] as [(String, TaskPriority)] {
                let mi = ClosureMenuItem("우선순위 " + name) { [weak self] in self?.run(.setPriority(item, pr)) }
                mi.state = item.priority == pr ? .on : .off
                m.addItem(mi)
            }
        }
        return m
    }

    private func createDefaults() {
        problem = TaskStore.shared.createDefaultCategories()
        reload()
    }

    // MARK: "+ 할 일" 입력

    private func beginEditing(_ col: Int) {
        guard col < colRects.count else { return }
        _ = cancelEditing()
        let r = colRects[col]
        let f = NSTextField(frame: CGRect(x: r.minX + 14, y: r.maxY - 14 - 34, width: r.width - 28, height: 34))
        f.placeholderString = "할 일 적고 ↩"
        f.font = .systemFont(ofSize: 13.5)
        f.bezelStyle = .roundedBezel
        f.focusRingType = .none
        f.delegate = self
        f.target = self; f.action = #selector(enter)
        addSubview(f)
        editor = f; editingCol = col
        window?.makeKey()
        window?.makeFirstResponder(f)
        needsDisplay = true
    }

    @objc private func enter() { commitEditing() }

    private func commitEditing() {
        guard let f = editor else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), col = editingCol
        _ = cancelEditing()
        if !text.isEmpty { run(.add(text, col: col)) }
    }

    /// 입력 중이었으면 닫고 true
    func cancelEditing() -> Bool {
        guard let f = editor else { return false }
        editor = nil; editingCol = -1
        f.removeFromSuperview()
        needsDisplay = true
        return true
    }
}
