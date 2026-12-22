import AppKit
import QuickLookThumbnailing

// F27 9번: 원형 변환. 파일을 들고 곰에 오면 곰 위에 둥근 부채꼴 칸이 펼쳐지고, 칸에 놓으면 변환한다.
// 그리기는 wheel-style B "한 판 유리"(유리 고리 + 얇은 경계선 + 올린 칸 알약, 2026-11-06).
// 칸이 7개 이하면 고리 하나, 넘으면 안쪽(형식)·바깥(동작) 두 고리. 화면 끝에서는 반원.

struct WheelItem {
    let title: String
    var note: String? = nil
    var isFormat = true
    /// 칸에 올렸을 때 가운데 원에 보일 설명
    var detail: String = ""
    /// F33: 올려 두면 바깥으로 펼쳐지는 하위 칸(목표 용량)
    var children: [WheelItem] = []
    let action: () -> Void
}

/// 칸 배치와 맞추기(순수 계산, 자체 검사 대상). 각도는 도(반시계, 0 = 오른쪽), 칸은 `start`에서 시계 방향으로.
enum WheelMath {
    struct Wedge: Equatable { var r0: CGFloat, r1: CGFloat, a0: Double, a1: Double }   // a0 > a1 (시계 방향)
    static let single = (r0: CGFloat(60), r1: CGFloat(170))
    static let inner = (r0: CGFloat(52), r1: CGFloat(116))
    static let outer = (r0: CGFloat(120), r1: CGFloat(182))
    static let maxSingle = 7

    /// 화면 끝에 가까우면 반대쪽으로 반원: (시작 각, 펼침 각)
    static func arc(center c: CGPoint, in v: CGRect, reach: CGFloat) -> (start: Double, span: Double) {
        if c.y - reach < v.minY { return (180, 180) }   // 아래 끝 → 위 반원
        if c.y + reach > v.maxY { return (0, 180) }     // 위 끝 → 아래 반원
        if c.x - reach < v.minX { return (90, 180) }    // 왼쪽 끝 → 오른쪽 반원
        if c.x + reach > v.maxX { return (270, 180) }   // 오른쪽 끝 → 왼쪽 반원
        return (90, 360)                               // 위에서 시작해 한 바퀴
    }

    /// `formats`·`actions` 개수로 칸 자리. 고리 하나면 순서대로 한 고리에
    static func layout(formats: Int, actions: Int, start: Double, span: Double) -> [Wedge] {
        func ring(_ n: Int, _ r: (r0: CGFloat, r1: CGFloat)) -> [Wedge] {
            guard n > 0 else { return [] }
            let step = span / Double(n)
            return (0..<n).map { i in Wedge(r0: r.r0, r1: r.r1, a0: start - Double(i) * step, a1: start - Double(i + 1) * step) }
        }
        let total = formats + actions
        if total <= maxSingle || formats == 0 || actions == 0 { return ring(total, single) }
        return ring(formats, inner) + ring(actions, outer)
    }

    /// F33: 부모 칸 바깥에 칸당 16°로 펼친 하위 칸. 반원(span < 360)이면 [start - span, start] 안으로 밀어 넣는다
    static let childGap: CGFloat = 6, childDepth: CGFloat = 58
    static func children(of parent: Wedge, count: Int, start: Double, span: Double) -> [Wedge] {
        guard count > 0 else { return [] }
        let step = 16.0, total = step * Double(count)
        var top = (parent.a0 + parent.a1) / 2 + total / 2
        if span < 360 { top = min(start, max(start - span + total, top)) }
        let r0 = parent.r1 + childGap
        return (0..<count).map { i in Wedge(r0: r0, r1: r0 + childDepth, a0: top - Double(i) * step, a1: top - Double(i + 1) * step) }
    }

    static func outerRadius(_ wedges: [Wedge]) -> CGFloat { wedges.map(\.r1).max() ?? single.r1 }

    /// 가운데에서 `p`만큼 떨어진 점이 몇 번 칸인지(칸 사이 틈은 이웃 칸으로 봐 손떨림에 너그럽게)
    static func slot(_ p: CGPoint, _ wedges: [Wedge]) -> Int? {
        let d = hypot(p.x, p.y)
        var a = atan2(Double(p.y), Double(p.x)) * 180 / .pi
        return wedges.firstIndex { w in
            guard d >= w.r0 - 2, d <= w.r1 + 6 else { return false }
            while a > w.a0 { a -= 360 }
            while a <= w.a0 - 360 { a += 360 }
            return a > w.a1
        }
    }
}

final class ConvertWheelView: NSView {
    var items: [WheelItem] = [] { didSet { needsDisplay = true } }
    var wedges: [WheelMath.Wedge] = []
    var center = CGPoint.zero
    var thumbnail: NSImage? { didSet { needsDisplay = true } }
    var caption = ""
    var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    /// 놓은 뒤 변환 중(가운데 진행 링이 돈다)
    var working: String? { didSet { needsDisplay = true; spin() } }
    var onPick: (Int) -> Void = { _ in }
    var onCenterDrop: () -> Void = {}
    /// F33: 자식 칸이 있는 부모 칸에 놓았을 때
    var onParentDrop: () -> Void = {}
    var arc: (start: Double, span: Double) = (90, 360)
    /// 펼친 부모 칸 번호와 그 자식 칸 자리
    private var expanded: Int?
    private var childWedges: [WheelMath.Wedge] = []
    private var expandTimer: Timer?
    private var angle: CGFloat = 0
    private var spinTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { spinTimer?.invalidate(); expandTimer?.invalidate() }

    private func collapse() { expandTimer?.invalidate(); expandTimer = nil; expanded = nil; childWedges = []; needsDisplay = true }

    /// 펼친 동안은 자식 칸을 먼저 본다. 자식 칸 번호는 `items.count + i`
    private func hit(_ p: CGPoint) -> Int? {
        if expanded != nil, let c = WheelMath.slot(p, childWedges) { return items.count + c }
        return WheelMath.slot(p, wedges)
    }

    private func spin() {
        spinTimer?.invalidate(); spinTimer = nil
        guard working != nil else { return }
        spinTimer = Ticker.every("변환 진행 링", 1 / 30) { [weak self] _ in self?.angle -= 8; self?.needsDisplay = true }
    }

    private func point(_ sender: NSDraggingInfo) -> CGPoint {
        let p = convert(sender.draggingLocation, from: nil)
        return CGPoint(x: p.x - center.x, y: p.y - center.y)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard working == nil else { return [] }
        let h = hit(point(sender))
        if let e = expanded, h != e, (h ?? -1) < items.count { collapse() }   // 부모·자식 밖으로 가면 접는다
        if h != hovered {
            expandTimer?.invalidate(); expandTimer = nil
            if let h, h < items.count, !items[h].children.isEmpty, expanded != h {
                expandTimer = Ticker.once("변환 칸 펼치기", 0.5) { [weak self] _ in
                    guard let self, self.hovered == h else { return }
                    self.expanded = h
                    self.childWedges = WheelMath.children(of: self.wedges[h], count: self.items[h].children.count, start: self.arc.start, span: self.arc.span)
                    self.self.needsDisplay = true
                }
            }
        }
        hovered = h
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hovered = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard working == nil else { return false }
        if let i = hit(point(sender)) {
            if i >= items.count, let e = expanded { let child = items[e].children[i - items.count]; collapse(); hovered = nil; child.action() }
            else if !items[i].children.isEmpty { collapse(); onParentDrop() }
            else { onPick(i) }
        } else { onCenterDrop() }
        return true
    }

    /// 모서리 둥근 부채꼴(칸 사이 간격은 평행하게). `inset`만큼 안쪽으로
    private func wedgePath(_ w: WheelMath.Wedge, gap: CGFloat, rad: CGFloat, inset: CGFloat = 0) -> NSBezierPath {
        let r0 = w.r0 + inset, r1 = w.r1 - inset, g = gap / 2 + inset
        func deg(_ d: CGFloat, _ r: CGFloat) -> Double { Double(d / r) * 180 / .pi }
        func pt(_ r: CGFloat, _ a: Double) -> CGPoint { CGPoint(x: center.x + r * cos(a * .pi / 180), y: center.y + r * sin(a * .pi / 180)) }
        func toward(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> CGPoint { let l = hypot(b.x - a.x, b.y - a.y); return CGPoint(x: a.x + (b.x - a.x) / l * d, y: a.y + (b.y - a.y) / l * d) }
        let oa0 = w.a0 - deg(g, r1), oa1 = w.a1 + deg(g, r1), ia0 = w.a0 - deg(g, r0), ia1 = w.a1 + deg(g, r0)
        let rr = min(rad, (r1 - r0) / 2 - 0.5)
        let p1 = pt(r1, oa0), p2 = pt(r1, oa1), p3 = pt(r0, ia1), p4 = pt(r0, ia0)
        let p = NSBezierPath()
        p.move(to: pt(r1, oa0 - deg(rr, r1)))
        p.appendArc(withCenter: center, radius: r1, startAngle: oa0 - deg(rr, r1), endAngle: oa1 + deg(rr, r1), clockwise: true)
        p.curve(to: toward(p2, p3, rr), controlPoint: p2)
        p.line(to: toward(p3, p2, rr))
        p.curve(to: pt(r0, ia1 + deg(rr, r0)), controlPoint: p3)
        p.appendArc(withCenter: center, radius: r0, startAngle: ia1 + deg(rr, r0), endAngle: ia0 - deg(rr, r0), clockwise: false)
        p.curve(to: toward(p4, p1, rr), controlPoint: p4)
        p.line(to: toward(p1, p4, rr))
        p.curve(to: pt(r1, oa0 - deg(rr, r1)), controlPoint: p1)
        p.close()
        return p
    }

    private var centerRadius: CGFloat { min(46, (wedges.map(\.r0).min() ?? 52) - 6) }

    /// 바탕 모양: 고리(한 바퀴면 동그란 고리, 반원이면 둥근 반고리) + 가운데 원 + 펼친 하위 칸
    private func platePath() -> NSBezierPath {
        let p = NSBezierPath(); p.windingRule = .evenOdd
        var rings: [(CGFloat, CGFloat)] = []
        for w in wedges where !rings.contains(where: { $0 == (w.r0, w.r1) }) { rings.append((w.r0, w.r1)) }
        for (r0, r1) in rings {
            if arc.span >= 360 {
                p.appendOval(in: CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2))
                p.appendOval(in: CGRect(x: center.x - r0, y: center.y - r0, width: r0 * 2, height: r0 * 2))
            } else {
                p.append(wedgePath(.init(r0: r0, r1: r1, a0: arc.start, a1: arc.start - arc.span), gap: 0, rad: 14))
            }
        }
        let r = centerRadius
        p.appendOval(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        childWedges.forEach { p.append(wedgePath($0, gap: 3, rad: 10)) }
        return p
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = Style.ink, onText = Style.onAccent
        let shape = platePath()
        // 그림자: 바탕 바깥에만
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds); outside.append(shape); outside.windingRule = .evenOdd; outside.addClip()
        let shadow = NSShadow(); shadow.shadowOffset = NSSize(width: 0, height: -12); shadow.shadowBlurRadius = 22
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18); shadow.set()
        NSColor.black.setFill(); shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        Style.win.setFill(); shape.fill()
        Style.line.setStroke(); shape.lineWidth = 1; shape.stroke()
        // 칸 경계선(반원의 양 끝은 긋지 않는다)
        Style.line.setStroke()
        for w in wedges where arc.span >= 360 || abs(w.a0 - arc.start) > 0.01 {
            let a = w.a0 * .pi / 180, line = NSBezierPath()
            line.move(to: CGPoint(x: center.x + (w.r0 + 6) * cos(a), y: center.y + (w.r0 + 6) * sin(a)))
            line.line(to: CGPoint(x: center.x + (w.r1 - 6) * cos(a), y: center.y + (w.r1 - 6) * sin(a)))
            line.lineWidth = 1; line.stroke()
        }
        // 알약: 올린 칸(그림자), 펼친 부모 칸은 흐린 알약
        let allWedges = wedges + childWedges
        let allItems = items + (expanded.map { items[$0].children } ?? [])
        if let e = expanded, e != hovered, e < wedges.count {
            Style.hover.setFill(); wedgePath(wedges[e], gap: 0, rad: 14, inset: 4).fill()
        }
        if let h = hovered, h < allWedges.count {
            NSGraphicsContext.saveGraphicsState()
            let s = NSShadow(); s.shadowOffset = NSSize(width: 0, height: -3); s.shadowBlurRadius = 6; s.shadowColor = NSColor.black.withAlphaComponent(0.18); s.set()
            Style.accent.setFill(); wedgePath(allWedges[h], gap: 0, rad: 14, inset: 4).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        // 칸 이름: 형식 13pt, 동작·하위 11.5·11pt. 동작 이름은 마지막 띄어쓰기에서 두 줄
        for (i, w) in allWedges.enumerated() where i < allItems.count {
            let on = i == hovered, item = allItems[i], isChild = i >= wedges.count
            let mid = (w.a0 + w.a1) / 2 * .pi / 180, r = (w.r0 + w.r1) / 2
            let p = CGPoint(x: center.x + r * cos(mid), y: center.y + r * sin(mid))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: !isChild && item.isFormat ? 13 : 12, weight: .bold), .foregroundColor: on ? onText : ink]
            var parts = [item.title]
            if !item.isFormat, !isChild, let sp = item.title.lastIndex(of: " ") { parts = [String(item.title[..<sp]), String(item.title[item.title.index(after: sp)...])] }
            if isChild, let x = item.title.firstIndex(of: "×") { parts = [String(item.title[...x]), String(item.title[item.title.index(after: x)...])] }   // 해상도는 × 뒤에서 두 줄
            var lines = parts.map { NSAttributedString(string: $0, attributes: attrs) }
            if let note = item.note {
                var n = attrs; n[.font] = NSFont.systemFont(ofSize: 12, weight: .regular); n[.foregroundColor] = on ? onText : Style.ink2
                lines.append(NSAttributedString(string: note, attributes: n))
            }
            let lh: CGFloat = 14.5
            for (k, l) in lines.enumerated() {
                let sz = l.size(), y = p.y + (CGFloat(lines.count - 1) / 2 - CGFloat(k)) * lh
                l.draw(at: CGPoint(x: p.x - sz.width / 2, y: y - sz.height / 2))
            }
        }
        // 가운데 원
        let r = centerRadius
        let circle = NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        Style.line.setStroke(); circle.lineWidth = 1; circle.stroke()
        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineBreakMode = .byTruncatingTail
        func attrs(_ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: para]
        }
        func lines(_ texts: [String]) {
            let h: CGFloat = 15, top = center.y + CGFloat(texts.count) * h / 2
            for (k, s) in texts.enumerated() {
                NSAttributedString(string: s, attributes: k == 0 ? attrs(12.5, .bold, ink) : attrs(12, .regular, Style.ink2))
                    .draw(in: CGRect(x: center.x - r + 6, y: top - CGFloat(k + 1) * h, width: r * 2 - 12, height: h))
            }
        }
        if let working {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: r - 6, startAngle: angle, endAngle: angle + 250)
            Style.on.setStroke()
            arc.lineWidth = 4; arc.lineCapStyle = .round; arc.stroke()
            lines([working, "바꾸는 중"])
        } else if let i = hovered, i < allItems.count {
            lines([allItems[i].title] + allItems[i].detail.split(separator: "\n").map(String.init))
        } else {
            if let thumbnail {
                let s: CGFloat = r * 1.1
                thumbnail.draw(in: CGRect(x: center.x - s / 2, y: center.y - s / 2 + 8, width: s, height: s * 0.75), from: .zero, operation: .sourceOver, fraction: 1)
            }
            NSAttributedString(string: caption, attributes: attrs(12, .bold, ink))
                .draw(in: CGRect(x: center.x - r + 6, y: center.y - r + 12, width: r * 2 - 12, height: 14))
        }
    }
}

/// 원형 변환 패널(포커스를 뺏지 않음). 칸에 놓으면 변환하고 끝나면 접힌다. 끌기를 그만두면 닫힌다.
final class ConvertWheel {
    private(set) var panel: FloatingPanel?
    private var view: ConvertWheelView?
    private var dragTimer: Timer?
    /// 어떻게 닫혔든(고르지 않고 그만둠·가운데에 놓음·서랍 키) 부른다. 곰이 '파일이 가까이 옴'에 머물지 않게
    var onClose: () -> Void = {}

    func open(items: [WheelItem], files: [URL], center c: CGPoint, in v: CGRect, onCenterDrop: @escaping () -> Void, onParentDrop: @escaping () -> Void = {}) {
        close()
        let formats = items.filter(\.isFormat), actions = items.filter { !$0.isFormat }
        let ordered = formats + actions
        let hasChildren = items.contains { !$0.children.isEmpty }   // F33: 하위 칸 고리까지 화면 안에 들어가는지로 반원 판단
        let reach = WheelMath.outer.r1 + 12 + (hasChildren ? WheelMath.childGap + WheelMath.childDepth : 0)
        let arc = WheelMath.arc(center: c, in: v, reach: reach)
        let wedges = WheelMath.layout(formats: formats.count, actions: actions.count, start: arc.start, span: arc.span)
        let grow = ordered.contains { !$0.children.isEmpty } ? WheelMath.childGap + WheelMath.childDepth : 0
        let side = (WheelMath.outerRadius(wedges) + grow + 20) * 2
        let p = FloatingPanel(size: CGSize(width: side, height: side))
        p.setFrame(CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side), display: false)
        let wv = ConvertWheelView(frame: CGRect(origin: .zero, size: p.frame.size))
        wv.center = CGPoint(x: side / 2, y: side / 2)
        wv.wedges = wedges
        wv.arc = arc
        wv.onParentDrop = { [weak self] in self?.close(); onParentDrop() }
        wv.items = ordered
        wv.caption = files.count > 1 ? "\(files.count)개" : Self.sizeText(files.first)
        wv.onCenterDrop = { [weak self] in self?.close(); onCenterDrop() }
        wv.onPick = { [weak wv] i in guard let wv, i < ordered.count else { return }; wv.hovered = nil; ordered[i].action() }
        p.contentView = wv
        p.orderFrontRegardless()
        panel = p; view = wv
        Self.thumbnail(files.first) { [weak wv] img in wv?.thumbnail = img }
        // 칸이 아닌 곳에 놓거나 끌기를 그만두면 닫는다(변환 중이면 끝날 때 닫는다)
        dragTimer = Ticker.every("변환 원 끌기 끝났는지 보기", 0.2) { [weak self] _ in
            guard let self, self.view?.working == nil, NSEvent.pressedMouseButtons == 0 else { return }
            self.close()
        }
    }

    var isWorking: Bool { view?.working != nil }

    /// 놓은 뒤: 가운데 진행 링
    func showWorking(_ title: String) { view?.working = title; dragTimer?.invalidate(); dragTimer = nil }

    func close() {
        dragTimer?.invalidate(); dragTimer = nil
        view?.working = nil
        guard let p = panel else { return }
        p.orderOut(nil); panel = nil; view = nil
        onClose()
    }

    static func sizeText(_ url: URL?) -> String {
        guard let url, let n = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return url?.lastPathComponent ?? "" }
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    private static func thumbnail(_ url: URL?, _ done: @escaping (NSImage?) -> Void) {
        guard let url else { done(nil); return }
        done(NSWorkspace.shared.icon(forFile: url.path))
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 72), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async { done(img) }
        }
    }
}
