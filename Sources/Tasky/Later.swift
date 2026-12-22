import AppKit

// 알림 예약: 파일·링크·글을 곰에게 맡기면 정한 시각에 다시 꺼내 준다. 이 Mac의 later.json에만 저장한다.

struct LaterItem: Codable, Equatable {
    struct File: Codable, Equatable { var name: String; var path: String; var bookmark: Data? }
    enum Kind: String, Codable { case file, link, text }
    var id = UUID().uuidString
    var kind: Kind
    /// 링크 주소 또는 글
    var text = ""
    /// 링크 제목
    var name = ""
    var files: [File] = []
    var at = Date()
    /// 알림을 보여 줬는지. 열거나 지울 때까지 투데이뷰에 남는다
    var shown = false

    init(files urls: [URL]) {
        kind = .file
        files = urls.map { File(name: FileManager.default.displayName(atPath: $0.path), path: $0.path, bookmark: try? $0.bookmarkData()) }
    }
    init(link: URL, name: String) { kind = .link; text = link.absoluteString; self.name = name }
    init(text t: String) { kind = .text; text = t }

    var title: String {
        switch kind {
        case .file: return (files.first?.name ?? "") + (files.count > 1 ? " 외 \(files.count - 1)개" : "")
        case .link: return name.isEmpty ? text : name
        case .text: return "“" + text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(80) + "”"
        }
    }
    /// 파일이 예약할 때 있던 폴더 이름
    var folder: String { files.first.map { FileManager.default.displayName(atPath: ($0.path as NSString).deletingLastPathComponent) } ?? "" }
    var sub: String {
        switch kind {
        case .file: return "파일 · " + folder
        case .link: return "링크" + (URL(string: text)?.host.map { " · " + $0 } ?? "")
        case .text: return "글"
        }
    }
    var symbol: String { switch kind { case .file: return "doc"; case .link: return "link"; case .text: return "text.alignleft" } }

    /// 지금 있는 파일들. 옮겼으면 옮긴 곳을 찾고, 휴지통에 있으면 없는 것으로 본다
    func found() -> [URL] {
        files.compactMap { f in
            var stale = false
            let url = f.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) } ?? URL(fileURLWithPath: f.path)
            return FileManager.default.fileExists(atPath: url.path) && !url.pathComponents.contains(".Trash") ? url : nil
        }
    }

    /// 끌어다 놓은 것: 링크(http·https)나 글. 파일은 따로 받는다
    static func dropped(_ pb: NSPasteboard) -> LaterItem? {
        if let u = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.first(where: { !$0.isFileURL }), isWeb(u) {
            return LaterItem(link: u, name: pb.string(forType: .init("public.url-name")) ?? "")
        }
        guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if !s.contains(where: \.isWhitespace), let u = URL(string: s), isWeb(u) { return LaterItem(link: u, name: "") }
        return LaterItem(text: s)
    }
    private static func isWeb(_ u: URL) -> Bool { ["http", "https"].contains(u.scheme?.lowercased() ?? "") && u.host != nil }
}

/// 시간 막대(순수 계산, 자체 검사 대상): 10분 단위, 처음 값은 1시간 뒤쯤, 끝은 내일 밤 11:30
enum LaterTime {
    static let step: TimeInterval = 600
    private static func up(_ d: Date) -> Date { Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / step).rounded(.up) * step) }
    static func range(now: Date, calendar: Calendar = .current) -> (first: Date, start: Date, last: Date) {
        let day = calendar.startOfDay(for: now)
        let last = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: calendar.date(byAdding: .day, value: 1, to: day)!)!
        return (up(now.addingTimeInterval(300)), up(now.addingTimeInterval(3300)), last)
    }
    static func at(_ i: Int, now: Date, calendar: Calendar = .current) -> Date { min(range(now: now, calendar: calendar).first.addingTimeInterval(Double(i) * step), range(now: now, calendar: calendar).last) }
    static func index(_ d: Date, now: Date, calendar: Calendar = .current) -> Int { Int((d.timeIntervalSince(range(now: now, calendar: calendar).first) / step).rounded()) }

    /// "오늘 오후 3:20"
    static func text(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.calendar = calendar; f.timeZone = calendar.timeZone
        let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
        f.dateFormat = [0: "오늘 a h:mm", 1: "내일 a h:mm", -1: "어제 a h:mm"][n] ?? "M월 d일 a h:mm"
        return f.string(from: d)
    }
    /// "57분 뒤", "1시간 30분 뒤"
    static func left(_ d: Date, now: Date) -> String {
        let m = max(1, Int((d.timeIntervalSince(now) / 60).rounded(.up)))
        return m < 60 ? "\(m)분 뒤" : "\(m / 60)시간" + (m % 60 > 0 ? " \(m % 60)분" : "") + " 뒤"
    }
    /// 막대 아래 표시: 겹치지 않는 것만 (자리 0~1, 글)
    static func ticks(now: Date, calendar: Calendar = .current) -> [(at: Double, title: String)] {
        let r = range(now: now, calendar: calendar), day = calendar.startOfDay(for: now), all = r.last.timeIntervalSince(r.first)
        let mid = [(calendar.date(bySettingHour: 21, minute: 0, second: 0, of: day)!, "오늘 밤"), (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 1, to: day)!)!, "내일 아침")]
            .map { ($0.0.timeIntervalSince(r.first) / all, $0.1) }.filter { $0.0 > 0.17 && $0.0 < 0.83 }
        return [(0, "지금")] + mid + [(1, "내일 밤")]
    }
}

final class LaterStore {
    static let shared = LaterStore(file: Paths.support.appendingPathComponent("later.json"))
    static let changed = Notification.Name("TaskyLaterChanged")
    private let file: URL
    private(set) var items: [LaterItem]
    /// 시간이 된 것(App이 연결). 자리 비움 표시 중이면 끝난 뒤 모아서 보인다
    var onDue: ([LaterItem]) -> Void = { _ in }
    private var timer: Timer?

    init(file: URL) {
        self.file = file
        items = []
        guard let data = try? Data(contentsOf: file) else { return }
        if let list = try? JSONDecoder().decode([LaterItem].self, from: data) { items = list; return }
        // 깨진 파일은 덮어쓰지 않고 이름을 바꿔 남긴다
        let keep = file.deletingLastPathComponent().appendingPathComponent("later 깨짐 \(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: file, to: keep)
        NSLog("Tasky 알림 예약 파일을 읽지 못해 옮겨 둠: \(keep.lastPathComponent)")
    }

    /// 저장에 실패하면 되돌리고 이유를 돌려준다
    @discardableResult
    private func change(_ body: (inout [LaterItem]) -> Void) -> String? {
        let old = items
        body(&items)
        items.sort { $0.at < $1.at }
        do {
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)   // 나만 읽을 수 있게
        } catch {
            items = old
            return "저장하지 못했어요. \(error.localizedDescription)"
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        watch()
        return nil
    }
    func put(_ i: LaterItem) -> String? { change { l in l.removeAll { $0.id == i.id }; l.append(i) } }
    func remove(_ id: String) { if let e = change({ $0.removeAll { $0.id == id } }) { DoneToast.show(text: e) } }
    func markShown(_ ids: Set<String>) { change { for k in $0.indices where ids.contains($0[k].id) { $0[k].shown = true } } }
    func snoozeAll(_ ids: Set<String>, to d: Date) { change { for k in $0.indices where ids.contains($0[k].id) { $0[k].at = d; $0[k].shown = false } } }

    static func due(_ items: [LaterItem], now: Date) -> [LaterItem] { items.filter { !$0.shown && $0.at <= now } }

    /// 앱을 켤 때와 깨어날 때, 그 뒤로는 20초마다 본다(예약이 있을 때만)
    func watch() {
        let need = items.contains { !$0.shown }
        if need, timer == nil { timer = Ticker.every("알림 예약", 20) { [weak self] _ in self?.check() } }
        if !need { timer?.invalidate(); timer = nil }
    }
    func check(now: Date = Date()) {
        let list = Self.due(items, now: now)
        guard !list.isEmpty else { return }
        markShown(Set(list.map(\.id)))
        onDue(list)
    }
}

/// 알림 예약 창들
enum LaterCard {
    /// 시간 고르기. 이미 있는 예약이면 시각만 바꾼다(다시 미루기)
    static func pick(_ item: LaterItem, slot: Card.Slot = .pick) {
        let now = Date(), r = LaterTime.range(now: now)
        let when = Card.label(LaterTime.text(r.start, now: now), 22, Style.ink, .bold)
        var at = r.start
        let go = PillButton(LaterTime.left(at, now: now) + " 알려 주기", primary: true) {
            var i = item; i.at = at; i.shown = false
            if let e = LaterStore.shared.put(i) { NSSound.beep(); DoneToast.show(text: e); return }
            saved(i, slot)
        }
        let time = TimeSlider(now: now, start: at) { d in
            at = d; when.stringValue = LaterTime.text(d, now: now)
            go.setTitle(LaterTime.left(d, now: Date()) + " 알려 주기")
        }
        let end = Card.end([PillButton("취소", primary: false) { Card.dismiss(slot) }, go])
        time.resize = { [weak go] in   // 글이 길어지면 단추를 왼쪽으로 늘린다
            guard let go, let box = go.superview else { return }
            let w = go.intrinsicContentSize.width + 6
            go.frame = CGRect(x: Card.inner - w, y: 0, width: w, height: 32)
            box.subviews.first { $0 !== go }?.frame.origin.x = Card.inner - w - 8 - (box.subviews.first { $0 !== go }?.frame.width ?? 0)
        }
        Card.show(slot, "알림 예약", [
            Card.item(item.symbol, item.title, item.sub),
            Card.Part(view: when, height: 28, gap: 14),
            Card.Part(view: time, height: 46, gap: 6),
            Card.text("그때 곰이 다시 꺼내 줘요." + (item.kind == .file ? " 파일은 그 자리에 그대로 있어요." : ""), gap: 8),
            end,
        ])
    }
    private static func saved(_ i: LaterItem, _ slot: Card.Slot) {
        Card.show(slot, "예약했어요", [Card.item(i.symbol, i.title, LaterTime.text(i.at, now: Date()) + "에 알려 줘요"), Card.text("투데이뷰의 ‘알림 예약’에서 보고 지울 수 있어요.", gap: 10)])
        Ticker.once("예약했어요 닫기", 4) { _ in if Card.title(slot) == "예약했어요" { Card.dismiss(slot) } }
    }

    private static var showing: [LaterItem] = []
    /// 시간이 됨. 이미 떠 있으면 그 창에 모은다
    static func due(_ list: [LaterItem]) {
        let old = Card.isOpen(.due) ? showing.filter { o in LaterStore.shared.items.contains { $0.id == o.id } } : []
        showing = old + list.filter { n in !old.contains { $0.id == n.id } }
        draw()
    }
    private static func draw() {
        showing.removeAll { o in !LaterStore.shared.items.contains { $0.id == o.id } }
        guard let first = showing.first else { Card.dismiss(.due); return }
        if showing.count == 1 {
            if first.kind == .file, first.found().isEmpty { lost(first); return }
            Card.show(.due, "다시 볼 시간이에요", [
                Card.item(first.symbol, first.title, first.sub),
                Card.end([PillButton("다시 미루기", primary: false) { pick(first, slot: .due) }, PillButton(first.kind == .text ? "복사" : "열기", primary: true) { use(first) }]),
            ], key: false)
            return
        }
        var parts = showing.prefix(6).enumerated().map { k, i in row(i, gap: k == 0 ? 0 : 6) { draw() } }
        if showing.count > 6 { parts.append(Card.text("\(showing.count - 6)개는 투데이뷰의 ‘알림 예약’에 있어요.", gap: 8)) }
        let ids = Set(showing.map(\.id))
        parts.append(Card.end([
            PillButton("모두 1시간 미루기", primary: false) { LaterStore.shared.snoozeAll(ids, to: Date().addingTimeInterval(3600)); Card.dismiss(.due) },
            PillButton("확인", primary: true) { Card.dismiss(.due) },
        ]))
        Card.show(.due, "예약한 알림 \(showing.count)개", parts, key: false)
    }
    /// 목록 한 줄: 열거나 복사하면 예약을 지우고 다시 그린다
    static func row(_ i: LaterItem, gap: CGFloat, _ after: @escaping () -> Void) -> Card.Part {
        let f = DateFormatter(); f.dateFormat = "H:mm"
        return Card.item(i.symbol, i.title, f.string(from: i.at) + " 예약", button: (i.kind == .text ? "복사" : "열기", {
            guard open(i) else { lost(i); return }
            showing.removeAll { $0.id == i.id }
            after()
        }), gap: gap)
    }
    private static func use(_ i: LaterItem) { if open(i) { Card.dismiss(.due) } else { lost(i) } }

    /// 열고 예약을 지운다. 파일을 하나도 찾지 못했으면 거짓
    @discardableResult
    static func open(_ i: LaterItem) -> Bool {
        switch i.kind {
        case .file:
            let found = i.found()
            guard !found.isEmpty else { return false }
            found.forEach { NSWorkspace.shared.open($0) }
            if found.count < i.files.count { DoneToast.show(text: "파일 \(i.files.count - found.count)개는 찾을 수 없었어요") }
        case .link: if let u = URL(string: i.text) { NSWorkspace.shared.open(u) }
        case .text:
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(i.text, forType: .string)
            DoneToast.show(text: "복사했어요")
        }
        LaterStore.shared.remove(i.id)
        return true
    }
    static func lost(_ i: LaterItem) {
        showing.removeAll { $0.id == i.id || !Card.isOpen(.due) }   // 닫은 알림을 되살리지 않는다
        Card.show(.due, "파일을 찾을 수 없어요", [
            Card.item(i.symbol, i.title, "옮겼거나 지운 것 같아요", bad: true),
            Card.text("예약할 때 있던 곳: \(i.folder)", gap: 10),
            Card.end([PillButton("예약 지우기", primary: false) { LaterStore.shared.remove(i.id); draw() }, PillButton("폴더 열기", primary: true) {
                var u = URL(fileURLWithPath: i.files.first?.path ?? "/").deletingLastPathComponent()
                while u.path != "/", !FileManager.default.fileExists(atPath: u.path) { u.deleteLastPathComponent() }   // 폴더도 없어졌으면 가장 가까운 곳
                NSWorkspace.shared.open(u)
                draw()
            }]),
        ], key: false)
    }

    /// 막대와 아래 표시
    private final class TimeSlider: NSView {
        private let now: Date, change: (Date) -> Void
        private var slider: StyledSlider!
        var resize: () -> Void = {}
        override var isFlipped: Bool { true }
        init(now: Date, start: Date, _ change: @escaping (Date) -> Void) {
            self.now = now; self.change = change
            super.init(frame: CGRect(x: 0, y: 0, width: Card.inner, height: 46))
            slider = StyledSlider(Double(LaterTime.index(start, now: now)), 0...Double(LaterTime.index(LaterTime.range(now: now).last, now: now)), target: self, action: #selector(moved))
            slider.setAccessibilityLabel("알려 줄 시각")
            slider.frame = CGRect(x: 0, y: 0, width: Card.inner, height: 28); addSubview(slider)
            for t in LaterTime.ticks(now: now) {
                let l = Card.label(t.title, 12, Style.ink2); let w = ceil((t.title as NSString).size(withAttributes: [.font: l.font!]).width) + 6
                l.frame = CGRect(x: max(0, min(Card.inner - w, Card.inner * t.at - w / 2)), y: 29, width: w, height: 16); addSubview(l)
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func moved() {
            let i = slider.doubleValue.rounded(); slider.doubleValue = i
            change(LaterTime.at(Int(i), now: now)); resize()
            slider.setAccessibilityValueDescription(LaterTime.text(LaterTime.at(Int(i), now: now), now: now))
        }
    }
}