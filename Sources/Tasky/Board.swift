import AppKit
import EventKit

// 합친 창의 '모든 할 일' 탭: 위 띠 = 오늘 할 일(투데이뷰와 같은 순서), 아래 = 쌓아 둔 일(카테고리 칸).
// 끌어 놓기: 순서·우선순위·카테고리 바꾸기, 띠로 올리면 오늘 할 일, 내리면 오늘에서 빼기.

struct BoardCategory { var id: String; var name: String; var color: NSColor }

final class AllView: TaskCanvas {
    private var filter: TaskPriority?
    private var showOld = false
    /// 띠와 카테고리 칸을 옆으로 넘긴 만큼
    private var cardsX: CGFloat = 0, colsX: CGFloat = 0
    private var cardsRect = CGRect.zero, colsRect = CGRect.zero, cardsWidth: CGFloat = 0, colsWidth: CGFloat = 0
    private var editor: FieldBox?, editing: String?

    override func rebuild() {
        if let e = editing, !data.cats.contains(where: { $0.id == e }) { cancelEditing() }
        super.rebuild()
    }

    private struct Column { var cat: BoardCategory; var all: [TaskItem]; var shown: [(TaskItem, NSAttributedString, String, CGFloat)]; var height: CGFloat }
    private struct Card { var item: TaskItem; var title: NSAttributedString; var titleHeight: CGFloat; var top: String; var late: Bool }

    // MARK: 재기

    private func columns(_ width: CGFloat) -> (w: CGFloat, list: [Column]) {
        let n = CGFloat(max(1, data.cats.count)), w = max(196, floor((width - (n - 1) * 10) / n))
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR")
        return (w, zip(data.cats, data.stacks).map { cat, all in
            let shown = all.filter { filter == nil || $0.priority == filter }.map { i -> (TaskItem, NSAttributedString, String, CGFloat) in
                f.dateFormat = i.hasTime ? "M월 d일 EEEE H:mm" : "M월 d일 EEEE"
                let day = i.date.map(f.string) ?? ""
                let t = Self.text(i.title, 13, Style.ink, wrap: true)
                let room = w - 16 - 16 - 26 - (i.priority == .high ? 32 : 0)
                return (i, t, day, max(34, Self.height(t, room) + 14 + (day.isEmpty ? 0 : 16)))
            }
            return Column(cat: cat, all: all, shown: shown, height: 10 + 24 + shown.reduce(0) { $0 + $1.3 } + 6 + 32 + 10)
        })
    }
    private func cards(_ width: CGFloat) -> (w: CGFloat, h: CGFloat, list: [Card], more: Bool) {
        let t = data.today, items = t.todos + (showOld ? t.old : [])
        let n = CGFloat(items.count + (t.old.isEmpty ? 0 : 1))
        let w = n == 0 ? 0 : t.todos.isEmpty && !showOld ? 152 : min(220, max(152, floor((width - (n - 1) * 10) / n)))
        let f = DateFormatter(); f.dateFormat = "H:mm"
        let list = items.enumerated().map { k, i -> Card in
            let first = k == 0 && !t.todos.isEmpty
            let title = Self.text(i.title, 14, first ? Style.onAccent : Style.ink, .semibold, wrap: true)
            let n = TodayList.note(i, now: data.now)
            let timed = t.timed.contains { $0.id == i.id }
            return Card(item: i, title: title, titleHeight: min(57, Self.height(title, w - 24 - 26)), top: timed ? "\(f.string(from: i.date!)) \(n.text)" : i.priority.title, late: n.late)
        }
        let title = list.map(\.titleHeight).max() ?? 0
        return (w, max(92, title + 71), list, !t.old.isEmpty)
    }
    private func bandHeight(_ w: CGFloat) -> CGFloat {
        let inner = w - 28, c = cards(inner)
        let hasCards = !data.today.todos.isEmpty || !data.today.old.isEmpty
        var h: CGFloat = 40 + 14
        if data.today.todos.isEmpty { h += suggestion(width: min(520, inner)).height + (hasCards ? 10 : 0) }
        return h + (hasCards ? c.h : 0)
    }
    override func contentHeight(width: CGFloat) -> CGFloat {
        let w = width - 32
        if let b = notice(w) { return 8 + b.height + 14 }
        let tallest = columns(w).list.map(\.height).max() ?? 0
        let top: CGFloat = data.loading ? 28 : 2
        return top + bandHeight(w) + 48 + tallest + 16
    }

    private func notice(_ w: CGFloat) -> Block? {
        if let b = accessBox(width: w) { return b }
        guard data.cats.isEmpty else { return nil }
        return box("카테고리가 없어요", "\(data.missing.joined(separator: " · ")) 목록을 미리 알림에 만들까요? 아이폰에도 같이 생겨요.", [
            ("목록 만들기", { if let e = TaskStore.shared.createDefaultCategories() { DoneToast.show(text: e) } }),
            ("있는 목록 고르기", { [weak self] in self?.onOpenSettings() })], width: w)
    }

    // MARK: 그리기

    override func paint() {
        rows = []
        let w = bounds.width - 32
        if let b = notice(w) { b.draw(CGRect(x: 16, y: 8, width: w, height: b.height)); return }
        var y: CGFloat = 2
        let g = NSGraphicsContext.current?.cgContext
        if data.loading {
            line(Self.text("미리 알림에서 불러오는 중… 지난 내용을 먼저 보여 줘요", 12, Style.ink2), x: 24, mid: y + 8)
            y += 26; g?.saveGState(); g?.setAlpha(0.55)
        }
        let bh = bandHeight(w)
        band(CGRect(x: 16, y: y, width: w, height: bh)); y += bh + 14
        filters(CGRect(x: 18, y: y, width: w - 4, height: 26)); y += 26 + 8
        stacks(CGRect(x: 16, y: y, width: w, height: max(bounds.height, minHeight) - 16 - y))
        if data.loading { g?.restoreGState() }
    }

    private func inside(_ r: CGRect, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: r).addClip(); clip = r
        body()
        clip = nil; NSGraphicsContext.restoreGraphicsState()
    }
    private func faded(_ i: TaskItem, _ body: () -> Void) {
        let g = NSGraphicsContext.current?.cgContext
        g?.saveGState(); if dragging?.id == i.id { g?.setAlpha(0.4) }
        body(); g?.restoreGState()
    }

    private func band(_ r: CGRect) {
        let t = data.today, inner = r.width - 28, n = t.count
        fill(r, 14, Style.group); if Style.moreContrast { stroke(r, 14, Style.line) }
        let mid = r.minY + 12 + 9
        let x = line(Self.text(n > 0 ? "오늘 할 일 \(n)개" : data.done > 0 ? "오늘 할 일을 다 끝냈어요" : "오늘 할 일이 없어요", 13, Style.ink, .semibold), x: r.minX + 14, mid: mid)
        line(Self.text("아래에서 끌어 올리면 오늘 할 일이 되고, 끌어 내리면 오늘에서 빠져요", 12, Style.ink2), x: r.maxX - 14, mid: mid, max: inner - x - 12, right: true)
        var y = r.minY + 40
        if n == 0 {
            let s = suggestion(width: min(520, inner))
            s.draw(CGRect(x: r.minX + 14, y: y, width: min(520, inner), height: s.height)); y += s.height + 10
        }
        let c = cards(inner)
        cardsRect = CGRect(x: r.minX + 12, y: y - 2, width: inner + 4, height: c.h + 4)
        let count = CGFloat(c.list.count + (c.more ? 1 : 0))
        cardsWidth = count * (c.w + 10) - 10
        cardsX = min(max(0, cardsX), max(0, cardsWidth - inner))
        var cells: [(rect: CGRect, item: TaskItem)] = []
        if count > 0 {
            inside(cardsRect) {
                var x = r.minX + 14 - cardsX
                let old = c.list.count - (showOld ? t.old.count : 0)
                for (k, e) in c.list.enumerated() {
                    if k == old { more(CGRect(x: x, y: y, width: c.w, height: c.h)); x += c.w + 10 }
                    let q = CGRect(x: x, y: y, width: c.w, height: c.h)
                    card(q, e, first: k == 0 && n > 0, drag: k < old)
                    if k < t.list.count { cells.append((q, e.item)) }
                    x += c.w + 10
                }
                if c.more, old == c.list.count { more(CGRect(x: x, y: y, width: c.w, height: c.h)) }
            }
        }
        zones.append(Zone(rect: r, target: .today, sideways: true, cells: cells, all: t.list, filter: nil))
    }

    private func more(_ r: CGRect) {
        if hovering(r) { fill(r, 11, Style.hover) }
        stroke(r, 11, Style.line)
        let s = "오래된 할 일 \(data.today.old.count)개 \(showOld ? "접기" : "보기")", t = Self.text(s, 13, Style.ink2, wrap: true), h = Self.height(t, r.width - 24)
        t.draw(with: CGRect(x: r.minX + 12, y: r.midY - h / 2, width: r.width - 24, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        hit(r, s) { [weak self] in self?.showOld.toggle(); self?.needsDisplay = true; self?.onResize() }
    }

    private func card(_ r: CGRect, _ e: Card, first: Bool, drag: Bool) {
        let i = e.item
        faded(i) {
            let over = hovering(r) && dragging == nil
            fill(r, 11, first ? Style.accent : over ? Style.hover : Style.win)
            if Style.moreContrast { stroke(r, 11, Style.line) }
            hit(r, "\(e.top) \(i.title), 고치기") { [weak self] in self?.edit(i, r) }
            rows.append((r, i)); if drag { grabs.append((r, i)) }
            let soft = first ? Style.onAccent : Style.ink2
            line(Self.text(e.top, 12, first ? Style.onAccent : e.late ? Style.now : Style.ink2, e.late ? .semibold : .regular), x: r.minX + 12, mid: r.minY + 11 + 8, max: r.width - 24)
            check(i, CGRect(x: r.minX + 12, y: r.minY + 31, width: 17, height: 17), big: first)
            e.title.draw(with: CGRect(x: r.minX + 38, y: r.minY + 30, width: r.width - 24 - 26, height: e.titleHeight), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
            let mid = r.maxY - 11 - 11
            if over, canClear(i) {
                button("오늘에서 빼기", x: r.minX + 12, mid: mid, first ? .onAccent : .onGroup, small: true, label: "\(i.title) 오늘에서 빼기") { TaskStore.shared.clearToday(i) }
            } else {
                let s = TodayTasks.sinceText(i, now: data.now) ?? ""
                let sw = line(Self.text(s, 12, soft), x: r.maxX - 12, mid: mid, right: true)
                if let c = data.cat(i) { category(c, x: r.minX + 12, mid: mid, max: r.width - 24 - sw - 8, ink: first ? Style.onAccent : nil) }
            }
        }
    }

    private func filters(_ r: CGRect) {
        line(Self.text("쌓아 둔 일 \(data.stacks.reduce(0) { $0 + $1.count })개", 13, Style.ink, .semibold), x: r.minX, mid: r.midY)
        var x = r.maxX
        for f in [TaskPriority.low, .normal, .high, nil] as [TaskPriority?] {
            let on = filter == f, s = Self.text(f?.title ?? "전체", 13, on ? Style.ink : Style.ink2, on ? .semibold : .regular), w = ceil(s.size().width) + 20
            let q = CGRect(x: x - w, y: r.minY, width: w, height: 26)
            if on || hovering(q) { fill(q, 7, Style.hover) }
            line(s, x: q.minX + 10, mid: q.midY)
            hit(q, "우선순위 \(f?.title ?? "전체")\(on ? ", 고름" : "")", role: .radioButton) { [weak self] in self?.filter = f; self?.needsDisplay = true; self?.onResize() }
            x = q.minX - 4
        }
        line(Self.text("우선순위", 13, Style.ink2), x: x, mid: r.midY, right: true)
    }

    private func stacks(_ r: CGRect) {
        let c = columns(r.width)
        colsRect = r; colsWidth = CGFloat(c.list.count) * (c.w + 10) - 10
        colsX = min(max(0, colsX), max(0, colsWidth - r.width))
        inside(r) {
            var x = r.minX - colsX
            for col in c.list { column(CGRect(x: x, y: r.minY, width: c.w, height: r.height), col); x += c.w + 10 }
        }
    }
    private func column(_ r: CGRect, _ c: Column) {
        fill(r, 14, Style.group); if Style.moreContrast { stroke(r, 14, Style.line) }
        c.cat.color.setFill(); NSBezierPath(ovalIn: CGRect(x: r.minX + 14, y: r.minY + 14, width: 9, height: 9)).fill()
        let nw = line(Self.text("\(c.all.count)", 13, Style.ink2), x: r.maxX - 14, mid: r.minY + 18.5, right: true)
        line(Self.text(c.cat.name, 13, Style.ink, .semibold), x: r.minX + 30, mid: r.minY + 18.5, max: r.width - 44 - nw - 8)
        var y = r.minY + 34
        var cells: [(rect: CGRect, item: TaskItem)] = []
        for (i, t, day, h) in c.shown {
            let q = CGRect(x: r.minX + 8, y: y, width: r.width - 16, height: h)
            cells.append((q, i)); grabs.append((clip.map(q.intersection) ?? q, i)); rows.append((q, i))
            faded(i) {
                let over = hovering(q) && dragging == nil, go = over && i.date == nil
                if over { fill(q, 9, Style.hover) }
                hit(q, "\(i.title) \(day), 고치기") { [weak self] in self?.edit(i, q) }
                check(i, CGRect(x: q.minX + 8, y: q.midY - 8.5, width: 17, height: 17))
                let room = q.width - 16 - 26 - (i.priority == .high ? 32 : 0)
                let th = h - 14 - (day.isEmpty ? 0 : 16), top = q.midY - (min(th, Self.height(t, room)) + (day.isEmpty ? 0 : 16)) / 2
                t.draw(with: CGRect(x: q.minX + 34, y: top, width: room, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading])
                if !day.isEmpty { line(Self.text(day, 12, Style.ink2), x: q.minX + 34, mid: q.maxY - 7 - 8, max: room) }
                if go {
                    let b = CGRect(x: q.maxX - 12 - Self.buttonWidth("오늘 하기", small: true), y: q.minY + 2, width: Self.buttonWidth("오늘 하기", small: true) + 12, height: q.height - 4)
                    fill(b, 6, Style.hover)   // 긴 이름 위에 겹치지 않게
                    button("오늘 하기", x: q.maxX - 8, mid: q.midY, right: true, .go, small: true, label: "\(i.title) 오늘 하기") { TaskStore.shared.setToday(i) }
                } else if i.priority == .high { line(Self.text("높음", 12, Style.accentText, .semibold), x: q.maxX - 8, mid: q.midY, right: true) }
            }
            y += h
        }
        let add = CGRect(x: r.minX + 8, y: r.maxY - 42, width: r.width - 16, height: 32)
        if editing == c.cat.id { editor?.frame = add }
        else {
            if hovering(add) { fill(add, 8, Style.hover) }
            line(Self.text("+ 할 일 적기", 13, hovering(add) ? Style.ink : Style.ink2), x: add.minX + 8, mid: add.midY)
            hit(add, "\(c.cat.name)에 할 일 적기") { [weak self] in self?.beginEditing(c.cat.id, add) }
        }
        zones.append(Zone(rect: r.intersection(colsRect), target: .stack(c.cat.id), sideways: false, cells: cells, all: c.all, filter: filter))
    }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) {
            if cardsRect.contains(p), cardsWidth > cardsRect.width { cardsX -= e.scrollingDeltaX; needsDisplay = true; return }
            if colsRect.contains(p), colsWidth > colsRect.width { guard commitEditing() else { return }; colsX -= e.scrollingDeltaX; needsDisplay = true; return }
        }
        super.scrollWheel(with: e)
    }

    // MARK: 칸에 바로 적기

    private func beginEditing(_ id: String, _ r: CGRect) {
        guard commitEditing() else { return }
        let f = FieldBox(placeholder: "할 일 적고 ↩")
        f.frame = r
        f.onEnter = { [weak self] in _ = self?.commitEditing() }
        addSubview(f)
        editor = f; editing = id
        window?.makeKey()
        window?.makeFirstResponder(f.field)
        needsDisplay = true
    }
    /// 적던 글을 저장하고 칸을 닫는다(다른 칸을 누르거나 탭을 바꾸거나 창을 닫을 때도). 저장하지 못하면 글을 남기고 거짓
    @discardableResult
    func commitEditing() -> Bool {
        guard let f = editor, let id = editing else { return true }
        let text = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            guard let list = TaskStore.shared.categories.first(where: { $0.calendarIdentifier == id }) else { NSSound.beep(); return false }
            if let e = TaskStore.shared.add(title: text, date: nil, hasTime: false, asEvent: false, list: list) { NSSound.beep(); DoneToast.show(text: e); return false }
        }
        cancelEditing()
        return true
    }
    /// 적는 중이었으면 닫고 참
    @discardableResult
    func cancelEditing() -> Bool {
        guard let f = editor else { return false }
        editor = nil; editing = nil
        f.removeFromSuperview()
        needsDisplay = true
        return true
    }
}

/// 한 줄 입력칸(테두리 ctl, 쓰는 동안 ring)
final class FieldBox: NSView, NSTextFieldDelegate {
    final class Field: NSTextField {
        var onFocus: (Bool) -> Void = { _ in }
        override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { onFocus(true) }; return ok }
        override func textDidEndEditing(_ n: Notification) { super.textDidEndEditing(n); onFocus(false) }
    }
    let field = Field()
    var onEnter: () -> Void = {}, onChange: () -> Void = {}
    private var focused = false { didSet { needsDisplay = true } }
    var text: String { get { field.stringValue } set { field.stringValue = newValue } }

    init(_ text: String = "", placeholder: String = "", label: String? = nil) {
        super.init(frame: CGRect(x: 0, y: 0, width: 200, height: 30))
        field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: Style.ink2, .font: NSFont.systemFont(ofSize: 13)])
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: 13); field.textColor = Style.ink
        field.cell?.isScrollable = true; field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel(label ?? placeholder)
        field.onFocus = { [weak self] in self?.focused = $0 }
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); field.frame = CGRect(x: 7, y: (bounds.height - 17) / 2, width: bounds.width - 14, height: 17) }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 8, yRadius: 8)
        Style.win.setFill(); p.fill()
        (focused ? Style.ring : Style.ctl).setStroke(); p.lineWidth = 1.5; p.stroke()
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    func controlTextDidChange(_ obj: Notification) { onChange() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        onEnter(); return true
    }
}