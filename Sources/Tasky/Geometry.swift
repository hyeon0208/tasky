import AppKit
import EventKit

/// F34 자리: 캐릭터가 붙는 곳(GLOSSARY). free = 바탕화면 펫(펫 모드).
/// dock = macOS 독 뒤에서 빼꼼, menuBar = 메뉴 막대 바로 아래에 매달림, top·left·right = 모니터 가장자리 알약.
enum Spot: String {
    case free, left, right, top, dock, menuBar

    var isDocked: Bool { self != .free }
    /// 펫 창이 알약 바가 되는 자리
    var hasPill: Bool { self == .left || self == .right || self == .top }
    /// 눈이 화면 안쪽을 보도록 그림을 뒤집어야 하는지
    var mirrored: Bool { self == .left }
    /// 옛 저장값(F20 가장자리 7가지)에서. 아래·아래 구석은 Dock 자리로.
    init?(saved raw: String) {
        switch raw {
        case "bottom", "bottomLeft", "bottomRight": self = .dock
        default: self.init(rawValue: raw)
        }
    }
}

/// Dock 전용(사용자 결정 2026-12-21): 곰 하나가 Dock에서만 산다. 알약 자리(위·좌·우), 메뉴 막대 자리, 바탕화면 펫·여러 마리·걷기,
/// 구름은 코드를 남긴 채 꺼 둔다. 다시 켜려면 false
enum DockOnly { static let on = true }

/// macOS 독 정보(권한 없이 읽는 값만). 독 높이는 설정 아이콘 크기로 어림한다.
struct DockInfo: Equatable {
    var autohide = false
    var bottom = true
    var tile: CGFloat = 48
    /// 자동 가리기일 때 독이 올라와 있는 화면(모니터가 여러 대면 그중 하나). nil = 숨음
    var shownOn: CGRect?
    /// shortcut: 독 막대 높이 = 아이콘 + 위아래 여백 16pt로 어림, 실제와 몇 pt 다를 수 있다. 자동 가리기가 아니면 visibleFrame으로 정확히 잰다
    var height: CGFloat { tile + 16 }
    /// 독 막대 폭(어림): 아이콘마다 +3pt, 양 끝·구분선 20pt. 2026-12-21 실제 860pt와 같았다(아이콘 21개, 37pt)
    static func barWidth(icons: Int, tile: CGFloat) -> CGFloat { CGFloat(icons) * (tile + 3) + 20 }

    /// 이 화면 아래 끝에 지금 독이 없는지: 자동 가리기로 숨었거나, 독이 옆이나 다른 모니터에 있음. 그러면 곰은 화면 아래 끝에서 빼꼼한다
    func absent(full: CGRect, visible v: CGRect) -> Bool {
        guard bottom else { return true }
        guard autohide else { return v.minY <= full.minY }
        return !(shownOn.map { full.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false)
    }
    static func read() -> DockInfo {
        let d = UserDefaults(suiteName: "com.apple.dock")
        var i = DockInfo()
        i.autohide = d?.bool(forKey: "autohide") ?? false
        i.bottom = (d?.string(forKey: "orientation") ?? "bottom") == "bottom"
        if let t = d?.object(forKey: "tilesize") as? Double, t > 0 { i.tile = CGFloat(t) }
        return i
    }
}

enum Geometry {
    static let snap: CGFloat = 24

    /// 놓은 자리. `v`는 쓸 수 있는 영역, `full`은 화면 전체(메뉴 막대 포함). 메뉴 막대 높이로 끌어 올리면 메뉴 막대 자리,
    /// 아래 끝은 Dock 자리(독이 아래일 때. 옆 독이면 아래 끝은 붙지 않는다), 위 구석은 옆으로.
    static func spot(for frame: CGRect, in v: CGRect, full: CGRect, dockBottom: Bool = true) -> Spot {
        let nearL = frame.minX <= v.minX + snap
        let nearR = frame.maxX >= v.maxX - snap
        if frame.maxY >= full.maxY - 2, full.maxY > v.maxY, !nearL, !nearR { return .menuBar }
        if frame.maxY >= v.maxY - snap, !nearL, !nearR { return .top }
        if nearL { return .left }
        if nearR { return .right }
        if dockBottom, frame.minY <= v.minY + snap { return .dock }
        return .free
    }

    /// 자유 상태면 화면 안으로 끌어오고, 가장자리면 몸 대부분을 화면 밖으로 숨긴다.
    /// `out`(0...1)은 호버 때 고개를 더 내미는 정도. `body`는 창 안에서 몸이 차지하는 부분(0...1 비율)이고,
    /// 숨기는 정도와 화면 안 제한은 창이 아니라 몸 기준이다(캐릭터 그림은 둘레가 투명해서).
    static func frame(size: CGSize, origin: CGPoint, spot: Spot, in v: CGRect, out: CGFloat = 0,
                      body b: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> CGRect {
        let bx = b.minX * size.width, bw = b.width * size.width
        let by = b.minY * size.height, bh = b.height * size.height
        let showX = bw * (0.38 + 0.3 * out)
        let showY = bh * (0.45 + 0.3 * out)
        let clampedX = min(max(origin.x, v.minX - bx), v.maxX - bx - bw)
        let clampedY = min(max(origin.y, v.minY - by), v.maxY - by - bh)
        let x: CGFloat, y: CGFloat
        switch spot {
        case .free, .dock: (x, y) = (clampedX, clampedY)
        case .left: (x, y) = (v.minX + showX - bx - bw, clampedY)
        case .right: (x, y) = (v.maxX - showX - bx, clampedY)
        case .top: (x, y) = (clampedX, v.maxY - showY - by)
        case .menuBar: (x, y) = (clampedX, v.maxY - by - bh)   // 메뉴 막대 바로 아래에 몸 전체가 매달림
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// F34 Dock 자리: 독 윗선 위로 몸 위쪽 45%(호버면 더)가 보인다. 자동 가리기로 독이 숨으면 화면 아래 끝에서 눈까지(30%).
    /// `full`은 화면 전체, `dockTop`은 독 윗선 y.
    /// `peek`면 빼꼼 그림(머리·앞발만): 앞발이 독 윗선(숨으면 화면 아래 끝)에 걸치고 머리 전체가 보인다.
    static func dockFrame(size: CGSize, x: CGFloat, full: CGRect, dockTop: CGFloat, hidden: Bool, out: CGFloat = 0, peek: Bool = false,
                          bar: ClosedRange<CGFloat>? = nil, body b: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> CGRect {
        let bx = b.minX * size.width, bw = b.width * size.width
        let by = b.minY * size.height, bh = b.height * size.height
        let show = peek ? bh * (1 + 0.15 * out) : bh * (hidden ? 0.3 : 0.45 + 0.3 * out)
        let base = hidden ? full.minY : dockTop
        // `bar`(독 막대의 좌우 끝)가 있으면 몸이 그 위에만 있게, 막대가 몸보다 좁으면 가운데
        let lo = max(full.minX, bar?.lowerBound ?? full.minX), hi = min(full.maxX, bar?.upperBound ?? full.maxX)
        let cx = hi - lo < bw ? (lo + hi - bw) / 2 - bx : min(max(x, lo - bx), hi - bx - bw)
        return CGRect(x: cx, y: base + show - by - bh, width: size.width, height: size.height)
    }

    /// F34 알약 바(design 100~102): 위·좌·우 모두 가로 알약. 접힘은 글 길이만큼(위 최대 460, 좌·우 짧은 알약 최대 180),
    /// 펼침은 작업 중 목록 높이(`expandedHeight`)
    static func islandSize(spot: Spot, expanded: Bool, content: CGFloat = 0, expandedHeight: CGFloat = 102) -> CGSize {
        if expanded { return CGSize(width: PillDraw.expandedWidth, height: expandedHeight) }
        let w = 8 + PillDraw.iconSlot + 8 + content + 14
        return CGSize(width: min(max(96, ceil(w)), spot == .top ? 460 : 180), height: 30)
    }

    /// 화면 끝에서 4pt 안쪽. 펼쳐도 같은 끝에 붙은 채 안쪽으로 커진다. `center`는 붙기 전 펫 가운데(끝을 따라가는 자리).
    static func islandFrame(spot: Spot, expanded: Bool, center c: CGPoint, in v: CGRect, content: CGFloat = 0, expandedHeight: CGFloat = 102) -> CGRect {
        let inset: CGFloat = 4
        var s = islandSize(spot: spot, expanded: expanded, content: content, expandedHeight: expandedHeight)
        s = CGSize(width: min(s.width, v.width - inset * 2), height: min(s.height, v.height - inset * 2))
        let clampX = min(max(c.x - s.width / 2, v.minX + inset), v.maxX - inset - s.width)
        let clampY = min(max(c.y - s.height / 2, v.minY + inset), v.maxY - inset - s.height)
        let left = v.minX + inset, right = v.maxX - inset - s.width
        let o: CGPoint = switch spot {
        case .left: CGPoint(x: left, y: clampY)
        case .right: CGPoint(x: right, y: clampY)
        case .top: CGPoint(x: clampX, y: v.maxY - inset - s.height)
        case .free, .dock, .menuBar: CGPoint(x: clampX, y: clampY)
        }
        return CGRect(origin: o, size: s)
    }

    /// 펫 창에서 화면에 보이는 부분의 가운데. 링의 중심으로 쓴다.
    static func visibleCenter(of frame: CGRect, in v: CGRect) -> CGPoint {
        let r = frame.intersection(v)
        return r.isNull ? CGPoint(x: frame.midX, y: frame.midY) : CGPoint(x: r.midX, y: r.midY)
    }
}

/// `Tasky --selftest`로 실행하는 최소 검증.
enum SelfTest {
    static func run() -> Int32 {
        let v = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 120, height: 84)
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL:", what); failures += 1 } }
        var failures = 0

        // F34 자리 5곳 + 펫 모드
        let full = CGRect(x: 0, y: 0, width: 1440, height: 900)   // 위 25pt = 메뉴 막대
        func at(_ x: CGFloat, _ y: CGFloat) -> Spot { Geometry.spot(for: CGRect(x: x, y: y, width: 120, height: 84), in: v, full: full) }
        check(at(5, 400) == .left && at(1330, 400) == .right, "왼쪽·오른쪽 가장자리")
        check(at(600, 400) == .free, "화면 가운데는 펫 모드")
        check(at(600, 800) == .top && at(2, 820) == .left, "위 가장자리, 위 구석은 옆")
        check(at(600, 820) == .menuBar, "메뉴 막대까지 끌어 올리면 메뉴 막대 자리")
        check(at(600, 5) == .dock && at(1330, 5) == .right, "아래 끝은 Dock, 아래 구석은 옆")
        check(Geometry.spot(for: CGRect(x: 600, y: 5, width: 120, height: 84), in: v, full: full, dockBottom: false) == .free, "옆 독이면 아래 끝은 안 붙음")
        check(Spot(saved: "bottomRight") == .dock && Spot(saved: "bottom") == .dock && Spot(saved: "left") == .left && Spot(saved: "free") == .free && Spot(saved: "x") == nil, "옛 자리 옮기기")
        check([Spot.left, .right, .top].allSatisfy(\.hasPill) && ![Spot.free, .dock, .menuBar].contains(where: \.hasPill), "알약은 위·좌·우만")

        let free = Geometry.frame(size: size, origin: CGPoint(x: 2000, y: -50), spot: .free, in: v)
        check(v.contains(free), "자유 상태는 화면 안으로")
        for sp in [Spot.left, .right, .top] {
            let f = Geometry.frame(size: size, origin: CGPoint(x: 600, y: 400), spot: sp, in: v)
            let shown = f.intersection(v)
            check(!shown.isNull && shown.width * shown.height < size.width * size.height * 0.5, "\(sp) 절반 넘게 숨김")
        }
        let mb = Geometry.frame(size: size, origin: CGPoint(x: 600, y: 0), spot: .menuBar, in: v)
        check(mb.maxY == v.maxY && v.contains(mb), "메뉴 막대 자리는 바로 아래 매달림")
        do {
            let sq = CGSize(width: 96, height: 96), body = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8)
            let up = Geometry.dockFrame(size: sq, x: 700, full: full, dockTop: 60, hidden: false, body: body)
            let bodyTop = up.minY + (0.1 + 0.8) * 96
            check(abs(bodyTop - 60 - 0.45 * 0.8 * 96) < 0.01, "Dock: 독 윗선 위로 몸 45%")
            let hid = Geometry.dockFrame(size: sq, x: 700, full: full, dockTop: 60, hidden: true, body: body)
            check(abs(hid.minY + 0.9 * 96 - 0.3 * 0.8 * 96) < 0.01, "Dock 숨김: 화면 아래 끝에서 눈까지 30%")
            check(Geometry.dockFrame(size: sq, x: 5000, full: full, dockTop: 60, hidden: false, body: body).maxX <= full.maxX + 0.25 * 96, "Dock: 몸은 화면 안")
            let out = Geometry.dockFrame(size: sq, x: 700, full: full, dockTop: 60, hidden: false, out: 1, body: body)
            check(out.minY > up.minY, "Dock 호버: 더 올라옴")
            check(DockInfo(tile: 41).height == 57, "독 높이 어림")
            check(DockInfo.barWidth(icons: 21, tile: 37) == 860, "독 폭 어림")
            func inBar(_ x: CGFloat) -> CGRect { Geometry.dockFrame(size: sq, x: x, full: full, dockTop: 60, hidden: false, bar: 400...1000) }
            check(inBar(0).minX == 400 && inBar(5000).maxX == 1000 && inBar(600).minX == 600, "Dock 전용: 독 막대 위에서만 좌우로")
            check(Sprite.gaze(dx: 0, dy: 10, size: 100) == (0, 0) && Sprite.gaze(dx: -900, dy: 0, size: 100) == (-2, 0)
                  && Sprite.gaze(dx: 90, dy: 200, size: 100) == (1, 1) && Sprite.gaze(dx: 0, dy: 900, size: 100) == (0, 2), "빼꼼 시선: 가까우면 가운데, 멀수록 크게, 위로")
            let bear = Character(bundled: "bear")
            check(bear.peekFace(awake: false, closed: false, gaze: (-2, 2))?.size == NSSize(width: 96, height: 96)
                  && bear.peekFace(awake: true, closed: false, gaze: (2, 0)) != nil && bear.peekFace(awake: false, closed: true, gaze: (0, 0)) != nil, "빼꼼 시선 그림")
            let ef = Sprite.effectFrame(peekBody: CGRect(x: 0.25, y: 0.03, width: 0.41, height: 0.31), size: 144)
            check(ef.minY < 0.34 * 144 && ef.minY > 0.2 * 144 && ef.maxY < 0.45 * 144, "빼꼼 효과: 머리 바로 옆에서 \(ef)")
            do {   // 졸면 눈을 감는다(뜬 채로 졸던 것)
                let v = PetView(frame: CGRect(x: 0, y: 0, width: 96, height: 96)); v.character = bear; v.peeking = true
                v.react(.sleepy)
                check(v.faceImage === bear.peekFace(awake: false, closed: true, gaze: (0, 0)), "빼꼼 졸음: 감은 눈")
                v.stopTimers()
            }
            check(PeekVariant.allCases.allSatisfy { v in [true, false].allSatisfy { bear.peekFace(awake: $0, closed: false, gaze: (0, 0), variant: v) != nil } }, "빼꼼 귀·앞발 그림")
            check(Sprite.emerge.last!.down == 0 && Sprite.hide.last!.down >= 30 && Sprite.perk.last!.variant == .plain && Sprite.tap.last!.variant == .plain, "Dock 모션: 끝나면 제자리")
            check(Sprite.peekAnims(.hop, p: 1).allSatisfy { $0.values.allSatisfy { $0 <= 0 } } && !Sprite.peekAnims(.jumpTwice, p: 1).isEmpty, "빼꼼 움직임: 독 뒤로만 들어갔다 나온다")
            // 이 화면에 독이 있는지: 고정·자동 가리기·옆 독·다른 모니터
            let two = CGRect(x: 1440, y: 200, width: 1920, height: 1080), fixedV = CGRect(x: 0, y: 60, width: 1440, height: 815)
            check(!DockInfo().absent(full: full, visible: fixedV) && DockInfo().absent(full: two, visible: two), "독: 고정이면 독이 있는 모니터에서만")
            check(DockInfo(autohide: true).absent(full: full, visible: full)
                  && !DockInfo(autohide: true, shownOn: full).absent(full: full, visible: full) && DockInfo(autohide: true, shownOn: full).absent(full: two, visible: two), "독: 자동 가리기면 올라온 모니터에서만")
            check(DockInfo(bottom: false).absent(full: full, visible: full), "독: 옆 독이면 아래 끝에는 없음")
            let pk = Geometry.dockFrame(size: sq, x: 700, full: full, dockTop: 60, hidden: false, peek: true, body: body)
            check(abs(pk.minY + 0.1 * 96 - 60) < 0.01, "빼꼼 그림: 앞발(몸 아래)이 독 윗선에")
            let pkh = Geometry.dockFrame(size: sq, x: 700, full: full, dockTop: 60, hidden: true, peek: true, body: body)
            check(abs(pkh.minY + 0.1 * 96 - full.minY) < 0.01, "빼꼼 그림: 독이 숨으면 화면 아래 끝에")
        }

        // F34: 옛 Tasky 훅만 빼고 다른 훅은 그대로, 백업 남김 (TASKY_HOME 임시 폴더에서)
        if let home = ProcessInfo.processInfo.environment["TASKY_HOME"] {
            let file = HookCleanup.Tool.claude.file
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\"/old/Kongpod\" --hook claude"},{"type":"command","command":"other"}]}],"SessionStart":[{"hooks":[{"type":"command","command":"\"/x/Tasky\" --hook claude"}]}]}}"#.utf8).write(to: file)
            check(HookCleanup.count(.claude) == 2, "옛 훅 2개 찾기")
            try? HookCleanup.remove(.claude)
            let after = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let backups = ((try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []).filter { $0.contains("tasky-backup") }
            check(HookCleanup.count(.claude) == 0 && after.contains("other") && !after.contains("SessionStart") && backups.count == 1, "Tasky 훅 0개, 다른 훅 그대로, 백업 1개")
            try? HookCleanup.remove(.claude)
            let again = ((try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []).filter { $0.contains("tasky-backup") }
            check(again.count == 1, "뺄 훅이 없으면 파일·백업을 건드리지 않음")
            // 설정 파일이 링크(dotfiles)면 링크를 지키고, 백업에는 바꾸기 전 내용이 남는다
            let fm = FileManager.default, codex = HookCleanup.Tool.codex.file, real = URL(fileURLWithPath: home).appendingPathComponent("dotfiles-hooks.json")
            try? fm.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\"/x/Tasky\" --hook codex"},{"type":"command","command":"other"}]}]}}"#.utf8).write(to: real)
            try? fm.createSymbolicLink(at: codex, withDestinationURL: real)
            try? HookCleanup.remove(.codex)
            let kept = (try? String(contentsOf: real, encoding: .utf8)) ?? ""
            let old = ((try? fm.contentsOfDirectory(at: codex.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []).first { $0.lastPathComponent.contains("tasky-backup") }
            let oldText = old.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            check((try? fm.destinationOfSymbolicLink(atPath: codex.path)) != nil && kept.contains("other") && !kept.contains("--hook") && oldText.contains("--hook"), "링크인 설정 파일: 링크 유지, 원본 고침, 백업은 옛 내용")
            try? fm.removeItem(at: codex.deletingLastPathComponent()); try? fm.removeItem(at: real)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: home).appendingPathComponent(".claude"))
            // 지우지 못한 훅이 남아도 도구가 깨지지 않게 --hook은 바로 0으로 끝난다
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            p.arguments = ["--hook", "codex"]
            try? p.run()
            p.waitUntilExit()
            check(p.terminationStatus == 0, "--hook은 아무것도 안 하고 0")
        }

        // 집중 알림음: 다섯 개 모두 파일이 있고 짧다(1초 안)
        for s in FocusSound.allCases { check((s.sound?.duration ?? 9) < 1, "집중 알림음: \(s.rawValue)") }
        // 집중 팻말은 아주 작게: 1시간 미만이면 70, 2시간이어도 90을 넘지 않고, 커서를 올릴 때만 넓어진다
        check(FocusSign.size("34:57", hovered: false).width <= 70 && FocusSign.size("2:00:00", hovered: false).width <= 90, "집중 팻말 너비")
        check(FocusSign.size("34:57", hovered: true).width > FocusSign.size("34:57", hovered: false).width + 40, "집중 팻말 펼침")
        // F6 싱잉볼: 소리 세기, 오디오 엔진 켜고 끄기
        check(BowlSynth.targetLevel(angularSpeed: 0) == 0 && BowlSynth.targetLevel(angularSpeed: 0.3) == 0, "느리면 울리지 않음")
        check(BowlSynth.targetLevel(angularSpeed: 3) == 1 && BowlSynth.targetLevel(angularSpeed: -3) == 1, "적당한 속도에서 가장 큼(방향 무관)")
        check(BowlSynth.targetLevel(angularSpeed: 1.5) < 1 && BowlSynth.targetLevel(angularSpeed: 12) < 1, "느리거나 너무 빠르면 작음")
        let d = BowlSynth.decayFactor(sampleRate: 44_100, seconds: 6)
        check(abs(powf(d, 6 * 44_100) - 0.01) < 0.001, "치기 소리는 6초에 1/100로 줄어듦")
        let synth = BowlSynth()
        do {
            try synth.start()
            synth.volume = 0
            synth.strike()
            check(synth.isRunning, "오디오 엔진 시작")
            synth.stop()
            check(!synth.isRunning, "오디오 엔진 정지")
        } catch { print("NOTE: 오디오 출력 장치가 없어 엔진 검사를 건너뜀 (\(error.localizedDescription))") }

        // F8 귀환 브리핑: 모으기 규칙 (F34: 변환만)
        let away = Date(timeIntervalSince1970: 10_000)
        func conv(_ name: String, _ t: Double) -> (Date, [URL]) { (Date(timeIntervalSince1970: t), [URL(fileURLWithPath: "/tmp/\(name)")]) }
        func kinds(_ b: Briefing) -> [String] { b.items.map { if case .conversion(_, let u) = $0 { u[0].lastPathComponent } else { "?" } } }
        var b = Briefing()
        check(b.collect(conversions: [conv("x", 20_000)]) == 0 && b.items.isEmpty, "비운 적 없으면 모으지 않음")
        b.leave(at: away)
        b.leave(at: away.addingTimeInterval(500))
        check(b.awaySince == away, "겹친 자리 비움은 처음 시각 유지")
        check(b.collect(conversions: [conv("a", 9_999), conv("b", 10_050), conv("c", 10_100)]) == 2 && kinds(b) == ["c", "b"], "비운 뒤 것만, 최근 순 \(kinds(b))")
        check(b.awaySince == nil && b.collect(conversions: [conv("z", 99_999)]) == 0, "한 번 모으면 다음 돌아옴까지 0건")
        let shown = b.items
        b.leave(at: away)
        b.collect(conversions: [conv("later", 10_500)])
        b.remove(shown)
        check(kinds(b) == ["later"], "닫으면 보여 준 항목만 비움(창이 열린 사이 새로 모인 것은 남음)")
        b.clear()
        check(b.items.isEmpty, "비움")

        // 자리 비움 출처: 뚜껑 닫기(잠금→잠자기→깨어나기→잠금 해제)는 잠금 해제에서 돌아옴
        var aw = AwayState()
        check(aw.start("lock") && !aw.start("sleep") && !aw.end("sleep") && aw.end("lock"), "잠금+잠자기는 잠금 해제에서 돌아옴")
        check(aw.start("rest") && !aw.start("lock") && !aw.end("lock") && aw.end("rest"), "쉼 중 잠금 해제는 아직 돌아옴 아님")
        check(!aw.end("sleep") && aw.sources.isEmpty, "시작 없이 온 끝은 무시")

        // F11 캐릭터: 그림 찾기(임시 폴더)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tasky-f11-\(UUID().uuidString)")
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        func put(_ path: String) {
            let u = Character.root(home).appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: u)
        }
        // macOS 파일 이름은 자모가 분리된(NFD) 형태로 올 수 있다
        put("chick/" + "행복".decomposedStringWithCanonicalMapping + ".png")
        put("chick/점프.png"); put("chick/sad.png"); put("chick/원본/기본.png")
        put("empty/notes.txt")
        let chick = Character(name: "chick", base: home)
        check(chick?.files[.happy] != nil && chick?.files[.sad] != nil, "한국어·영어 이름 모두 찾기")
        check(chick?.files[.idle] == nil, "원본/ 하위 폴더는 읽지 않음")
        check(chick?.resolve(.idle) == .jump && chick?.resolve(.blink) == .jump, "기본이 없으면 점프로")
        check(chick?.resolve(.grumpy) == .sad && chick?.resolve(.bowl) == .jump, "대신 규칙: 화남→슬픔, 명상→졸음→기본→점프")
        check(chick?.image(.happy) != nil, "그림 읽기")
        check(Character.available(in: home) == ["chick"], "그림 없는 폴더는 목록에서 빠짐")
        check(Character(name: "nothing", base: home) == nil, "없는 캐릭터")
        try? FileManager.default.removeItem(at: home)

        // 들여보낸 펫의 반복 작업이 남지 않는다
        do {
            func timers() -> Int { Ticker.live.reduce(0) { $0 + $1.count } }
            let before = timers(), pet = PetView(frame: CGRect(x: 0, y: 0, width: 96, height: 96))
            pet.character = Character(bundled: "bear")
            let running = timers()
            pet.stopTimers()
            check(running > before && timers() == before, "펫 들여보내기: 타이머 모두 멈춤 \(before)→\(running)→\(timers())")
        }

        // 설정: 2.1.0의 탭 이름 11개가 모두 화면을 열고, '설정 옮김 표'의 항목이 새 자리에 모두 있다
        do {
            let d = UserDefaults.standard, saved = d.object(forKey: "settingsTab")
            for (old, now) in [("home", "general"), ("general", "general"), ("pet", "pet"), ("keyboard", "keyboard"), ("clipboard", "clipboard"), ("snap", "snap"), ("capture", "capture"), ("tasks", "tasks"), ("awake", "awake"), ("about", "about"), ("debug", Debug.isOn ? "debug" : "general")] {
                d.set(old, forKey: "settingsTab"); check(SettingsWindow.page == now, "설정 옛 탭 \(old) → \(SettingsWindow.page)")
            }
            d.set(saved, forKey: "settingsTab")
            let s = SettingsWindow.shared
            func rows(_ id: String) -> [SettingsWindow.Row] { s.groups(id).flatMap(\.rows) }
            let want: [String: [String]] = [
                "general": ["로그인할 때 Tasky 열기", "보이는 방식", "곰을 누르면"], "pet": ["크기", "곰 머리 위 정보", "펼쳐지는 속도", "화면 색"],
                "tasks": ["할 일 쓰기", "새 할 일을 넣을 목록", "새 카테고리", "일정 쓰기", "새 일정을 넣을 캘린더", "남은 할 일 알려 주기", "알릴 때 소리", "알려 줄 간격"],
                "tool": SettingsWindow.tools.map(\.title) + ["기능 찾기", "폴더 서랍"],
                "keyboard": ["한 키로 한영 바꾸기", "쓸 키", "길게 눌러 대문자 고정", "한영을 바꿔도 대문자 고정 유지", "여기서 쳐 보기", "꾹 누르고 반복이 시작될 때까지", "반복 간격", "미리보기", "키 반복을 처음 값으로", "한영 전환에 쓰는 숨은 키"],
                "clipboard": ["복사한 기록 켜기", "기록 열기", "최대 기록 수", "복사하면 곰이 받아 들기", "기록 지우기"],
                "snap": ["창 크기 맞추기 켜기", "화면 끝으로 끌어 맞추기"] + SnapAction.allCases.map(\.title),
                "capture": ["화면 캡처 단축키 켜기", "저장 폴더"] + CaptureMode.allCases.map(\.title), "awake": ["Mac 계속 켜 두기", "기본 시간", Awake.lidTitle, "배터리가 적으면 풀기"],
                "about": ["입력 모니터링", "손쉬운 사용", "화면 기록", "미리 알림", "캘린더", "집중 모드 상태", "Mac의 개인정보 보호 설정", "투데이뷰", "기능 찾기", "메뉴 막대의 첫 설명", "버전", "문의", "저장 위치"],
            ]
            for (id, names) in want { let have = Set(rows(id).map(\.title)); for n in names { check(have.contains(n), "설정 \(id): \(n)") } }
            check(rows("pet")[1].controls.count == 1 && Set(SettingsWindow.snapGroups.flatMap(\.1)).count == SnapAction.allCases.count, "설정: 창 크기 단축키 묶음에 빠진 것 없음")
        }

        // 화면에 보이는 글에 옛 이름이 없다(기능 찾기의 옛 이름 찾기 낱말은 화면에 보이지 않아 뺀다)
        do {
            var texts = Actions.all.flatMap { [$0.title, $0.sub] } + Actions.subs.map(\.title) + ClickAction.choices.map(\.title) + AppShortcut.allCases.map(\.title)
            texts += Actions.menuGroups(petTitle: "들여보내기") { _ in }.flatMap { $0 }.map(\.title)
            texts += SnapAction.allCases.map(\.title) + CaptureMode.allCases.map(\.title) + InfoMode.allCases.map(\.title) + Awake.choices.map(\.title) + [Awake.lidTitle]
            for p in SettingsWindow.pages.map(\.id) + SettingsWindow.tools.map(\.id) where p != "debug" {
                for g in SettingsWindow.shared.groups(p) {
                    texts += [g.title, g.help] + g.rows.flatMap { r in [r.title, r.note] + r.controls.flatMap { ($0 as? NSPopUpButton)?.itemTitles ?? [($0 as? NSButton)?.title ?? ($0 as? NSTextField)?.stringValue ?? ""] } }
                }
            }
            for old in ["작업 보드", "작업 중", "빠른 실행", "클립보드", "창 정리", "잠 안 자기", "깨어 있기", "배터리 보호", "영원히", "정보 보기", "펼침 지연", "테마", "최대화", "펫", "캐릭터"] {
                check(!texts.contains { $0.contains(old) }, "옛 이름이 화면에 남음: \(old) \(texts.filter { $0.contains(old) })")
            }
            check(texts.count > 150, "옛 이름 검사: 글을 모으지 못함 \(texts.count)")
        }

        // F11 반응 표와 판정
        let held: Set<Situation> = [.idle, .sleepy, .drag, .fileNear, .converting, .rest, .walk]
        check(Situation.allCases.allSatisfy { (Reaction.of($0).seconds == 0) == held.contains($0) }, "바탕 상황만 계속, 나머지는 잠깐")
        check(Reaction.of(.jobDone).pose == .jump && Reaction.of(.jobWaiting).effect == .exclaim && Reaction.of(.sleepy).effect == nil, "상황 표")
        let t0 = Date(timeIntervalSince1970: 1000)
        check(!Interaction.isSleepy(last: t0, now: t0.addingTimeInterval(299)) && Interaction.isSleepy(last: t0, now: t0.addingTimeInterval(300)), "5분이면 졸기")
        let sq = CGSize(width: 120, height: 120)
        let g = Interaction.glide(from: CGPoint(x: 1300, y: 10), velocity: CGVector(dx: 5000, dy: -5000), size: sq, in: v)
        check(g == CGPoint(x: v.maxX - 120, y: v.minY), "던지기는 화면 안에서 멈춤")
        check(Interaction.glide(from: CGPoint(x: 500, y: 400), velocity: CGVector(dx: 400, dy: 0), size: sq, in: v).x == 600, "던지기 감속 거리")
        check(Interaction.near(CGRect(x: 0, y: 0, width: 120, height: 120), CGRect(x: 150, y: 0, width: 120, height: 120))
              && !Interaction.near(CGRect(x: 0, y: 0, width: 120, height: 120), CGRect(x: 250, y: 0, width: 120, height: 120)), "펫끼리 거리")
        // 몸이 창 가운데 절반만 차지해도, 빼꼼하면 몸의 38%가 화면에 보인다
        let half = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.7)
        let pr = Geometry.frame(size: sq, origin: .zero, spot: .right, in: v, body: half)
        check(abs((v.maxX - (pr.minX + 0.25 * 120)) - 0.38 * 60) < 0.01, "빼꼼은 몸 기준으로 보인다")

        // F12 키보드: 판정
        func run(_ key: SwitchKey, _ events: [(KeyEvent, Double)], longPress: Bool = true) -> [SwitchAction] {
            var j = SwitchJudge(key: key, code: key == .capsLock ? 79 : nil, longPressOn: longPress)
            return events.compactMap { j.feed($0.0, at: t0.addingTimeInterval($0.1)) }
        }
        let rcmdDown = KeyEvent.flags(code: 54, flags: 0x100000 | 0x10), rcmdUp = KeyEvent.flags(code: 54, flags: 0)
        check(run(.rightCommand, [(rcmdDown, 0), (rcmdUp, 0.1)]) == [.toggleInput], "오른쪽 ⌘ 혼자 → 전환")
        check(run(.rightCommand, [(rcmdDown, 0), (.down(code: 8, isRepeat: false), 0.05), (.up(code: 8), 0.08), (rcmdUp, 0.1)]).isEmpty, "⌘C → 전환 없음")
        check(run(.rightCommand, [(.flags(code: 55, flags: UInt64(0x100000 | 0x8)), 0), (.flags(code: 55, flags: 0), 0.1)]).isEmpty, "왼쪽 ⌘ 무시")
        check(run(.rightOption, [(.flags(code: 61, flags: UInt64(0x80000 | 0x40)), 0), (.flags(code: 61, flags: 0), 0.1)]) == [.toggleInput], "오른쪽 ⌥ 혼자 → 전환")
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.up(code: 79), 0.49)]) == [.toggleInput], "Caps 짧게 → 누르는 순간 전환")
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.up(code: 79), 0.5)]) == [.toggleInput, .capsInstead], "Caps 0.5초 → 전환 되돌리고 대문자 고정")
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.down(code: 79, isRepeat: true), 0.3),
                              (.down(code: 79, isRepeat: true), 0.55), (.down(code: 79, isRepeat: true), 0.6), (.up(code: 79), 0.9)]) == [.toggleInput, .capsInstead],
              "Caps 누르고 있으면 0.5초에 한 번만 대문자 고정")
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.down(code: 0, isRepeat: false), 0.05), (.up(code: 79), 0.08)]) == [.toggleInput], "빠르게 치다 Caps와 다음 글자가 겹쳐도 전환(씹힘 없음)")
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.up(code: 79), 0.05), (.down(code: 79, isRepeat: false), 0.1), (.up(code: 79), 0.15)]) == [.toggleInput, .toggleInput], "연타 두 번 → 두 번 전환")
        var jt = SwitchJudge(key: .capsLock, code: 79)
        _ = jt.feed(.down(code: 79, isRepeat: false), at: t0)
        check(jt.tick(at: t0.addingTimeInterval(0.5)) == .capsInstead && jt.feed(.up(code: 79), at: t0.addingTimeInterval(0.7)) == nil, "반복 없이도 0.5초에 대문자 고정, 떼면 그만")
        check(run(.rightCommand, [(.flags(code: 55, flags: UInt64(0x100000 | 0x8)), 0), (.flags(code: 54, flags: UInt64(0x100000 | 0x8 | 0x10)), 0.1),
                                  (.flags(code: 54, flags: UInt64(0x100000 | 0x8)), 0.2)]).isEmpty, "왼쪽 ⌘을 누른 채 오른쪽 ⌘ → 전환 없음")
        check(run(.rightCommand, [(rcmdDown, 0), (.down(code: -1, isRepeat: false), 0.1), (rcmdUp, 0.2)]).isEmpty, "⌘-클릭 → 전환 없음")
        check(run(.rightCommand, [(rcmdDown, 0), (rcmdUp, 1.5)]).isEmpty, "오래 누르고 떼면 전환 없음")
        // F31 ① 길게 누르기 끔: 한 번만 전환, 대문자 고정 없음
        check(run(.capsLock, [(.down(code: 79, isRepeat: false), 0), (.down(code: 79, isRepeat: true), 0.6), (.up(code: 79), 1.0)], longPress: false) == [.toggleInput], "길게 누르기 끔 → 1초 눌러도 전환 한 번")
        var jl = SwitchJudge(key: .capsLock, code: 79, longPressOn: false)
        _ = jl.feed(.down(code: 79, isRepeat: false), at: t0)
        check(jl.tick(at: t0.addingTimeInterval(0.6)) == nil, "길게 누르기 끔 → 0.5초 타이머도 없음")
        check(run(.capsLock, [(.down(code: 80, isRepeat: false), 0), (.up(code: 80), 0.1)]).isEmpty, "다른 내부 키(F19)는 F18 판정이 무시")
        // F31 ③ 내부 키 코드표, 매핑 항목
        check(InternalKey.allCases.map(\.keyCode) == [105, 107, 113, 106, 64, 79, 80, 90] && InternalKey.f18.hid == 0x7_0000_006D && InternalKey.f20.hid == 0x7_0000_006F, "내부 키 코드표")
        check(KeyMapping.removing([KeyMapping.entry(.f19), KeyMapping.entry(.f13)]).isEmpty, "다른 내부 키 항목도 우리 것으로 지움")
        check(KeyMapping.blocks("R K V\n1   UserKeyMapping   (null)\n2   UserKeyMapping   (\n    {\n        HIDKeyboardModifierMappingDst = 30064771181;\n        HIDKeyboardModifierMappingSrc = 30064771129;\n    }\n)\n")! == [[], [KeyMapping.entry(.f18)]], "장치별 목록 모두 읽기")
        // F31 ③ 시스템 단축키 읽기
        func hk(_ code: Int, _ mods: Int, _ on: Bool = true) -> [String: Any] { ["enabled": on, "value": ["parameters": [65535, code, mods], "type": "standard"]] }
        let hks: [String: Any] = ["60": hk(80, 0x800000), "61": hk(79, 0x800000, false), "79": hk(105, 0x800000), "80": hk(107, 0x100000)]
        check(SystemShortcut.matches(80, in: hks) && !SystemShortcut.matches(79, in: hks), "단축키: 켜진 60이 F19, 꺼진 61은 무시")
        check(SystemShortcut.usedByOthers(105, in: hks) && !SystemShortcut.usedByOthers(107, in: hks) && !SystemShortcut.usedByOthers(80, in: hks), "다른 단축키가 쓰는 키(수정키 없는 것만, 60·61 제외)")
        // F31 ④ 키보드별 실효 설정
        check(Keyboards.activeKeys([], globalOn: true, globalKey: .capsLock) == [.capsLock] && Keyboards.activeKeys([], globalOn: false, globalKey: .capsLock).isEmpty, "키보드를 못 찾으면 전체 설정")
        print("키보드:", Keyboards.connected().map { "\($0.name)(\($0.id))" }.joined(separator: ", "))
        // 매핑 합치기·빼기
        let other: KeyMapping.Entry = ["HIDKeyboardModifierMappingSrc": 1, "HIDKeyboardModifierMappingDst": 2]
        check(KeyMapping.adding([]) == [KeyMapping.ours] && KeyMapping.adding(KeyMapping.adding([other])) == [other, KeyMapping.ours], "매핑 더하기(한 번만, 다른 항목 보존)")
        check(KeyMapping.removing([other, KeyMapping.ours]) == [other], "매핑 빼기(다른 항목 보존)")
        let multi = "RegistryID  Key   Value\n10000cba5   UserKeyMapping   (\n)\n10000cc5c   UserKeyMapping   (\n    {\n        HIDKeyboardModifierMappingDst = 30064771181;\n        HIDKeyboardModifierMappingSrc = 30064771129;\n    }\n)\n"
        check(KeyMapping.parse(KeyMapping.firstBlock(multi)) == [], "키보드별 출력: 첫 장치 목록만(빈 목록)")
        check(KeyMapping.parse(KeyMapping.firstBlock("x   UserKeyMapping   (\n    {\n        HIDKeyboardModifierMappingDst = 30064771181;\n        HIDKeyboardModifierMappingSrc = 30064771129;\n    }\n)\ny   UserKeyMapping   (\n)")) == [KeyMapping.entry(.f18)], "키보드별 출력: 첫 장치 항목 읽기")
        check(KeyMapping.parse("(null)") == [] && KeyMapping.parse("{ weird }") == nil
              && KeyMapping.parse("(\n    {\n        HIDKeyboardModifierMappingDst = 30064771181;\n        HIDKeyboardModifierMappingSrc = 30064771129;\n    }\n)") == [KeyMapping.entry(.f18)],
              "hidutil 출력 읽기")
        // 입력 소스, 키 반복
        let ko = InputSourceInfo(id: "ko", languages: ["ko"], asciiCapable: false), abc = InputSourceInfo(id: "abc", languages: ["en"], asciiCapable: true)
        check(InputSources.pair([abc, ko]).map { [$0.ko, $0.en] } == ["ko", "abc"] && InputSources.pair([abc]) == nil, "한국어·영문 찾기")
        check(InputSources.nextIsKorean(reportedKorean: true, last: nil, now: t0) == false
              && InputSources.nextIsKorean(reportedKorean: true, last: (false, t0), now: t0.addingTimeInterval(0.2)) == true
              && InputSources.nextIsKorean(reportedKorean: true, last: (false, t0), now: t0.addingTimeInterval(2)) == false,
              "연타: 바로 전에 고른 쪽 기준으로 뒤집기")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
        // F16 클립보드
        var ch = ClipHistory(limit: 2)
        ch.insert(ClipItem(kind: .text, text: "하나"))
        ch.insert(ClipItem(kind: .text, text: "Two"))
        ch.items[1].pinned = true
        ch.insert(ClipItem(kind: .text, text: "셋"))
        ch.insert(ClipItem(kind: .text, text: "넷"))
        check(ch.items.map { $0.text ?? "" } == ["넷", "셋", "하나"], "개수 넘으면 오래된 것부터, 고정은 남음")
        ch.insert(ClipItem(kind: .text, text: "셋"))
        check(ch.items.map { $0.text ?? "" } == ["셋", "넷", "하나"], "같은 내용은 맨 위로")
        check(ch.search("two").isEmpty && ch.search("하").first?.text == "하나" && ch.search("").first?.pinned == true, "검색·고정 먼저")
        check(ClipHistory.isConcealed(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"])
              && !ClipHistory.isConcealed(types: ["public.utf8-plain-text"]), "숨김 복사 판정")
        let clipDir = FileManager.default.temporaryDirectory.appendingPathComponent("tasky-clip-\(UUID().uuidString)")
        let store1 = ClipStore(folder: clipDir)
        store1.add(ClipItem(kind: .files, files: ["/tmp/a.txt"]))
        store1.save()
        check(ClipStore(folder: clipDir).history.items.first?.files == ["/tmp/a.txt"], "기록 저장·읽기")
        try? FileManager.default.removeItem(at: clipDir)

        // F20 빼꼼 아일랜드
        do {
            let v = CGRect(x: 0, y: 0, width: 1440, height: 900), c = CGPoint(x: 30, y: 450)
            check(Geometry.islandFrame(spot: .left, expanded: false, center: c, in: v) == CGRect(x: 4, y: 435, width: 96, height: 30), "알약 왼쪽 접힘: 가로 짧은 알약")
            check(Geometry.islandSize(spot: .left, expanded: false, content: 500).width == 180 && Geometry.islandSize(spot: .top, expanded: false, content: 900).width == 460, "알약 최대 길이: 좌·우 180, 위 460")
            let t = Geometry.islandFrame(spot: .top, expanded: true, center: CGPoint(x: 720, y: 890), in: v, expandedHeight: 162)
            check(t.maxY == 896 && t.width == PillDraw.expandedWidth && t.height == 162, "알약 위 펼침: 위 끝에 붙은 채 아래로")
            let e = Geometry.islandFrame(spot: .left, expanded: true, center: c, in: v)
            check(e.minX == 4 && e.width == PillDraw.expandedWidth, "알약 왼쪽 펼침은 같은 끝에서 안쪽으로")
            let r = Geometry.islandFrame(spot: .right, expanded: true, center: CGPoint(x: 1400, y: 450), in: v)
            check(r.maxX == 1436, "아일랜드 오른쪽 펼침은 오른쪽 끝")
            let top = Geometry.islandFrame(spot: .right, expanded: true, center: CGPoint(x: 1400, y: 899), in: v)
            check(top.maxY == 896, "아일랜드 위쪽 끝 안")
            let small = CGRect(x: 0, y: 0, width: 1024, height: 640)
            for d in [Spot.left, .right, .top] {
                for ex in [false, true] {
                    let f = Geometry.islandFrame(spot: d, expanded: ex, center: CGPoint(x: 2000, y: -50), in: small)
                    check(small.contains(f), "아일랜드 작은 화면 안 \(d) \(ex)")
                }
            }
        }
        // F21 링 칸 순서
        do {
            let ids = ["status", "drawer", "bowl", "clipboard", "settings"]
            check(RingOrder.apply(saved: [], ids: ids) == ids, "링 순서 저장 없으면 기본")
            check(RingOrder.apply(saved: ["settings", "status", "drawer", "bowl", "clipboard"], ids: ids) == ["settings", "status", "drawer", "bowl", "clipboard"], "링 순서 저장대로")
            check(RingOrder.apply(saved: ["drawer", "status", "old", "settings"], ids: ids) == ["drawer", "bowl", "clipboard", "status", "settings"], "링 새 칸은 기본 앞 칸 뒤에, 없어진 칸 무시")
            check(RingOrder.move([1, 2, 3, 4], from: 0, to: 2) == [2, 3, 1, 4], "링 칸 뒤로 옮기기")
            check(RingOrder.move([1, 2, 3, 4], from: 3, to: 1) == [1, 4, 2, 3], "링 칸 앞으로 옮기기")
        }
        // F22 화면 캡처: 저장 이름·겹칠 때 번호
        do {
            var c = DateComponents(); c.year = 2026; c.month = 10; c.day = 30; c.hour = 14; c.minute = 5; c.second = 12
            let d = Calendar.current.date(from: c)!
            check(Capture.fileName(d) { _ in false } == "Tasky 캡처 2026-10-30 14.05.12.png", "캡처 저장 이름")
            let taken: Set = ["Tasky 캡처 2026-10-30 14.05.12.png", "Tasky 캡처 2026-10-30 14.05.12 2.png"]
            check(Capture.fileName(d) { taken.contains($0) } == "Tasky 캡처 2026-10-30 14.05.12 3.png", "캡처 이름 겹치면 번호")
        }
        // F22 편집 창: 결과 크기·그린 자리 픽셀·자르기
        do {
            let ctx = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            let base = ctx.makeImage()!
            func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
                let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
                let p = c.data!.assumingMemoryBound(to: UInt8.self) + ((img.height - 1 - y) * img.width + x) * 4
                return (p[0], p[1], p[2])
            }
            let arrow = Mark(tool: .arrow, a: CGPoint(x: 10, y: 50), b: CGPoint(x: 90, y: 50))
            let out = MarkRender.image(base: base, marks: [arrow], scale: 1)!
            check(out.width == 100 && out.height == 100, "편집 결과 크기 = 원본")
            check(pixel(out, 40, 50).1 < 200, "화살표 자리 픽셀이 바뀜")
            check(pixel(out, 40, 90) == (255, 255, 255), "화살표 밖은 그대로")
            let cropped = MarkRender.image(base: base, marks: [arrow, Mark(tool: .crop, a: CGPoint(x: 20, y: 20), b: CGPoint(x: 60, y: 50))], scale: 1)!
            check(cropped.width == 40 && cropped.height == 30, "자르기 크기")
            check(MarkRender.image(base: base, marks: [Mark(tool: .mosaic, a: .zero, b: CGPoint(x: 50, y: 50)),
                                                       Mark(tool: .spotlight, a: CGPoint(x: 60, y: 60), b: CGPoint(x: 90, y: 90))], scale: 1) != nil, "모자이크·스포트라이트 그리기")
            check(pixel(MarkRender.image(base: base, marks: [Mark(tool: .spotlight, a: CGPoint(x: 60, y: 60), b: CGPoint(x: 90, y: 90))], scale: 1)!, 10, 10).0 < 200,
                  "스포트라이트 밖은 어두움")
            let text = NSImage(size: NSSize(width: 400, height: 80), flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                NSAttributedString(string: "Tasky 캡처", attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]).draw(at: NSPoint(x: 10, y: 15))
                return true
            }.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            let read = CaptureEditor.recognize(text).joined()
            check(read.contains("Tasky") && read.contains("캡처"), "글자 인식: \(read)")
        }
        // F23 잠 안 자기
        do {
            let now = Date(timeIntervalSince1970: 0)
            check(Awake.end(minutes: 0, from: now) == nil, "영원히는 끝 없음")
            check(Awake.end(minutes: 720, from: now) == now.addingTimeInterval(43200), "12시간 끝 시각")
            check(Awake.left(42 * 60) == "남은 42분", "남은 분")
            check(Awake.left(41 * 60 + 1) == "남은 42분", "남은 분 올림")
            check(Awake.left(65 * 60) == "남은 1시간 5분", "남은 시간·분")
            check(Awake.left(720 * 60) == "남은 12시간", "남은 시간")
            check(Awake.left(5) == "남은 1분", "1분 미만")
            // F30 뚜껑 닫아도 깨어 있기
            check(LidSleep.sudoersLine(user: "kim") == "kim ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n", "sudoers 한 줄")
            check(LidSleep.parseDisabled("System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n") == true, "SleepDisabled 1 읽기")
            check(LidSleep.parseDisabled(" SleepDisabled\t\t0\n") == false, "SleepDisabled 0 읽기")
            check(LidSleep.parseDisabled("nothing") == nil, "SleepDisabled 없음")
            check(!Awake.lidShouldBlock(on: true, checked: false, onAC: true, percent: 90, threshold: 30), "체크 꺼짐이면 안 막음")
            check(!Awake.lidShouldBlock(on: false, checked: true, onAC: true, percent: 90, threshold: 30), "잠 안 자기 꺼짐이면 안 막음")
            check(Awake.lidShouldBlock(on: true, checked: true, onAC: true, percent: 5, threshold: 30), "전원 연결이면 기준 무시")
            check(Awake.lidShouldBlock(on: true, checked: true, onAC: false, percent: 31, threshold: 30), "기준 위면 막음")
            check(!Awake.lidShouldBlock(on: true, checked: true, onAC: false, percent: 30, threshold: 30), "기준 이하면 풀림")
        }
        // F15 창 정리: 영역 계산·순환·가장자리·좌표
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let win = CGRect(x: 100, y: 100, width: 500, height: 400)
        check(SnapMath.rect(.leftHalf, area: area, current: win) == CGRect(x: 0, y: 0, width: 720, height: 900), "창 정리 왼쪽 반")
        check(SnapMath.rect(.rightHalf, area: area, current: win) == CGRect(x: 720, y: 0, width: 720, height: 900), "창 정리 오른쪽 반")
        check(SnapMath.rect(.topLeft, area: area, current: win) == CGRect(x: 0, y: 450, width: 720, height: 450), "창 정리 왼쪽 위 4분의 1")
        check(SnapMath.rect(.centerThird, area: area, current: win) == CGRect(x: 480, y: 0, width: 480, height: 900), "창 정리 가운데 3분의 1")
        check(SnapMath.rect(.lastTwoThirds, area: area, current: win) == CGRect(x: 480, y: 0, width: 960, height: 900), "창 정리 오른쪽 3분의 2")
        check(SnapMath.rect(.smaller, area: area, current: CGRect(x: 100, y: 100, width: 800, height: 600)) == CGRect(x: 130, y: 130, width: 740, height: 540), "창 정리 작게")
        check(SnapMath.rect(.larger, area: area, current: CGRect(x: 0, y: 100, width: 800, height: 600)) == CGRect(x: 0, y: 70, width: 860, height: 660), "창 정리 크게(화면 안으로)")
        check(SnapMath.rect(.smaller, area: area, current: CGRect(x: 0, y: 0, width: 210, height: 160)) == CGRect(x: 5, y: 5, width: 200, height: 150), "창 정리 작게 최소 크기")
        do {   // 바탕화면 보기 키
            var d = DesktopKey.State()
            check(d.handle(.press, at: 0) == [.startHoldTimer] && d.handle(.holdTimer, at: 0.25) == [.toggle], "꾹 누르면 바탕화면")
            check(d.handle(.press, at: 0.3) == [], "누르는 동안 반복 입력 무시")
            check(d.handle(.release, at: 1) == [.toggle], "떼면 돌아옴")
            check(d.handle(.press, at: 2) == [.startHoldTimer] && d.handle(.release, at: 2.1) == [.cancelHoldTimer], "짧게 한 번은 그대로")
            check(d.handle(.press, at: 2.3) == [.toggle] && d.handle(.release, at: 2.4) == [.cancelHoldTimer], "두 번 누르면 바탕화면에 머묾")
            check(d.handle(.holdTimer, at: 2.6) == [], "머무는 중 타이머 무시")
            check(d.handle(.press, at: 5) == [.toggle], "머무는 중 다시 누르면 돌아옴")
            _ = d.handle(.release, at: 5.1)
            check(d.handle(.press, at: 5.3) == [.startHoldTimer], "돌아온 직후 누름은 두 번 누르기로 보지 않음")
        }
        let shifted = CGRect(x: 1440, y: 25, width: 1920, height: 1055)
        check(SnapMath.rect(.bottomHalf, area: shifted, current: win) == CGRect(x: 1440, y: 25, width: 1920, height: 527.5), "창 정리 원점이 0이 아닌 화면")
        var cyc = CGRect.zero, widths: [CGFloat] = []
        for _ in 0..<4 { cyc = SnapMath.rect(.leftHalf, area: area, current: cyc)!; widths.append(cyc.width) }
        check(widths == [720, 960, 480, 720], "창 정리 반쪽 순환 1/2→2/3→1/3→1/2 \(widths)")
        check(!SnapController.displayRect(cur: area, from: area, to: CGRect(x: 1440, y: 0, width: 1280, height: 800)).origin.x.isNaN, "창 정리 최대화 창을 작은 모니터로(NaN 없음)")
        let scr = CGRect(x: 0, y: 0, width: 1440, height: 900)
        check(SnapMath.edge(CGPoint(x: 3, y: 450), screen: scr) == .leftHalf, "창 정리 왼쪽 가장자리")
        check(SnapMath.edge(CGPoint(x: 2, y: 890), screen: scr) == .topLeft, "창 정리 왼쪽 위 모서리")
        check(SnapMath.edge(CGPoint(x: 720, y: 898), screen: scr) == .maximize, "창 정리 위 가장자리 = 최대화")
        check(SnapMath.edge(CGPoint(x: 720, y: 450), screen: scr) == nil, "창 정리 가운데는 없음")
        let upper = CGRect(x: 200, y: 900, width: 800, height: 600)   // 주 화면 위에 놓인 모니터의 창
        check(SnapMath.flip(SnapMath.flip(upper, primaryHeight: 900), primaryHeight: 900) == upper && SnapMath.flip(upper, primaryHeight: 900).minY == -600, "창 정리 좌표 왕복")
        let spaceLeft: [(code: UInt32, mods: UInt32)] = [(123, 0x1000)]   // ⌃← (Space 이동)
        check(SystemHotKeys.conflicts((123, 0x1000), in: spaceLeft), "창 정리 시스템 단축키와 같으면 겹침")
        check(!SystemHotKeys.conflicts(SnapAction.leftHalf.defaultKey, in: spaceLeft), "창 정리 ⌃⌥←는 ⌃←와 안 겹침")
        print("시스템 단축키(켜진 것):", SystemHotKeys.load().count, "개, 기본 창 정리 키와 겹침:",
              SnapAction.allCases.filter { SystemHotKeys.conflicts($0.defaultKey, in: SystemHotKeys.load()) }.map(\.title))

        // F17
        let t1 = Ticker.every("검사", 100) { _ in }, t2 = Ticker.every("검사", 100) { _ in }
        check(Ticker.live.first { $0.name == "검사 (100초마다)" }?.count == 2, "타이머 2개 셈")
        t1.invalidate()
        check(Ticker.live.first { $0.name == "검사 (100초마다)" }?.count == 1, "멈춘 타이머는 빠짐")
        t2.invalidate()
        let o = Ticker.once("검사 한 번", 100) { _ in }
        check(Ticker.live.contains { $0.name == "검사 한 번 (한 번)" }, "한 번 타이머도 셈")
        o.invalidate()
        check(!Ticker.live.contains { $0.name.hasPrefix("검사 한 번") }, "한 번 타이머 끝나면 빠짐")
        check(PerfSampler.cpuPercent(prev: 1.0, now: 1.25, seconds: 1) == 25, "CPU % 계산")
        check(PerfSampler.csvLine(Date(timeIntervalSince1970: 0), .init(cpu: 1.25, memoryMB: 40, frames: 60, animations: 3, timers: 4))
              == "1970-01-01T00:00:00Z,1.2,40.0,60,3,4\n" || PerfSampler.csvLine(Date(timeIntervalSince1970: 0), .init(cpu: 1.25, memoryMB: 40, frames: 60, animations: 3, timers: 4)) == "1970-01-01T00:00:00Z,1.3,40.0,60,3,4\n", "CSV 한 줄")
        check(PerfSampler.memoryMB() > 1, "메모리 읽기")
        check(KeyRepeat.ms(15) == 250 && KeyRepeat.ms(2) == 33 && KeyRepeat.nanoseconds(2) == 33_333_333, "ms 변환(1/60초)")
        check(KeyRepeat.value(ms: 250, KeyRepeat.initial) == 15 && KeyRepeat.value(ms: 40, KeyRepeat.rate) == 2 && KeyRepeat.value(ms: 5, KeyRepeat.initial) == 10
              && KeyRepeat.value(ms: 0, KeyRepeat.rate) == 1 && KeyRepeat.value(ms: 99999, KeyRepeat.rate) == 120, "적은 ms → 시스템 값(가까운 값·범위)")
        check(KeyRepeat.original(stored: nil, current: 15) == 15 && KeyRepeat.original(stored: 15, current: 10) == 15
              && KeyRepeat.original(stored: nil, current: nil) == -1, "원래 값은 처음 한 번만")
        check(KeyRepeat.restoreValue(-1) == nil && KeyRepeat.restoreValue(15) == 15, "원래 없었으면 지운다")

        // F24 QuickParse (기준: 2026-11-03 화 10:00)
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 10))!
            func d(_ m: Int, _ day: Int, _ h: Int = 0, _ mi: Int = 0, y: Int = 2026) -> Date {
                cal.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: mi))!
            }
            let cases: [(String, QuickParse.Result)] = [
                ("내일 3시 치과", .init(title: "치과", date: d(11, 4, 15), hasTime: true)),
                ("오전 9시 반 회의", .init(title: "회의", date: d(11, 4, 9, 30), hasTime: true)),   // 오늘 그 시각이 지났으면 내일
                ("오늘 오전 9시 회의", .init(title: "회의", date: d(11, 3, 9), hasTime: true)),   // 날을 쓰면 그대로
                ("3시간 운동", .init(title: "3시간 운동", date: nil, hasTime: false)),
                ("3시 반찬 만들기", .init(title: "반찬 만들기", date: d(11, 3, 15), hasTime: true)),
                ("밤 12시 정리", .init(title: "정리", date: d(11, 4, 0), hasTime: true)),
                ("내일배움카드 신청", .init(title: "내일배움카드 신청", date: nil, hasTime: false)),
                ("모레 장보기", .init(title: "장보기", date: d(11, 5), hasTime: false)),
                ("다음 주 금요일 저녁 7시 저녁 약속", .init(title: "저녁 약속", date: d(11, 13, 19), hasTime: true)),
                ("금요일 보고서", .init(title: "보고서", date: d(11, 6), hasTime: false)),
                ("12월 1일 생일", .init(title: "생일", date: d(12, 1), hasTime: false)),
                ("11/20 마감", .init(title: "마감", date: d(11, 20), hasTime: false)),
                ("3월 2일 개학", .init(title: "개학", date: d(3, 2, y: 2027), hasTime: false)),
                ("3일 뒤 택배", .init(title: "택배", date: d(11, 6), hasTime: false)),
                ("14:30 통화", .init(title: "통화", date: d(11, 3, 14, 30), hasTime: true)),
                ("밤 11시 20분 정리", .init(title: "정리", date: d(11, 3, 23, 20), hasTime: true)),
                ("10시 산책", .init(title: "산책", date: d(11, 3, 10), hasTime: true)),
                ("책 읽기", .init(title: "책 읽기", date: nil, hasTime: false)),
            ]
            for (text, want) in cases {
                let got = QuickParse.parse(text, now: now, calendar: cal)
                check(got == want, "QuickParse \(text): \(got)")
            }
            // 묶음 나누기·알릴 항목 고르기
            func it(_ id: String, _ date: Date?, time: Bool = true) -> TaskItem { TaskItem(id: id, title: id, date: date, hasTime: time, isEvent: false) }
            let items = [it("어제", d(11, 2, 9)), it("오늘", d(11, 3, 20)), it("내일", d(11, 4, 9)), it("없음", nil, time: false),
                         it("곧", now.addingTimeInterval(30)), it("지남", now.addingTimeInterval(-30)), it("날만", d(11, 3), time: false)]
            let g = TaskLogic.groups(items, now: now, calendar: cal)
            check(g.today.map(\.id) == ["어제", "날만", "지남", "곧", "오늘"], "할 일 묶음: 오늘(지난 것 포함, 시간 순) \(g.today.map(\.id))")
            check(g.upcoming.map(\.id) == ["내일"] && g.undated.map(\.id) == ["없음"], "할 일 묶음: 다가오는 일·날짜 없음")
            var ev = it("일정", d(11, 3, 11)); ev.isEvent = true
            check(TaskLogic.pending(items + [ev], now: now, calendar: cal).map(\.id) == ["어제", "날만", "지남", "곧", "오늘", "없음"],
                  "남은 할 일: 오늘·날짜 없음, 일정·내일 제외")
            // F32 오늘 끝낸 할 일
            func doneIt(_ id: String, _ at: Date) -> TaskItem { var t = it(id, nil, time: false); t.done = true; t.doneAt = at; return t }
            let startToday = cal.startOfDay(for: now)
            let dones = [doneIt("어제밤", startToday.addingTimeInterval(-60)), doneIt("새벽", startToday.addingTimeInterval(60)), doneIt("방금", now.addingTimeInterval(-10))]
            check(TaskLogic.doneToday(dones, now: now, calendar: cal).map(\.id) == ["방금", "새벽"], "끝낸 할 일: 오늘 것만, 최근 것 먼저")
            check(TaskLogic.due(items, now: now, alerted: []).map(\.id) == ["곧", "지남"], "알릴 항목: 2분 전~1분 뒤·시간 있는 것만")
            let key = TaskLogic.alertKey(items[4], at: items[4].date)!
            check(TaskLogic.due(items, now: now, alerted: [key]).map(\.id) == ["지남"], "알릴 항목: 이미 알린 것 제외")
            check(TaskLogic.due(items, now: now, alerted: [key], snoozed: ["곧": now.addingTimeInterval(600)]).map(\.id) == ["지남"], "알릴 항목: 미룬 것은 아직")
            check(TaskLogic.due(items, now: now.addingTimeInterval(590), alerted: [key], snoozed: ["곧": now.addingTimeInterval(600)]).map(\.id) == ["곧"], "알릴 항목: 미룬 시각에 다시")
            // 번들 밖(.build/debug)에서는 권한을 요청하지 않는다(설명 키가 없으면 앱이 죽을 수 있음)
            if Bundle.main.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") == nil {
                check(!TaskStore.canAsk(.reminder) && !TaskStore.canAsk(.event), "번들 밖에서는 권한 요청 안 함")
            }
            let bad = QuickParse.parse("2/30 메모", now: now, calendar: cal)
            check(bad.title.contains("2/30"), "QuickParse 없는 날은 제목에 남김: \(bad)")
            let en = QuickParse.parse("call mom tomorrow at 5pm", now: now, calendar: cal)
            check(en.hasTime && en.date != nil && en.title == "call mom", "QuickParse 대체(NSDataDetector): \(en)")
            let dateOnly = QuickParse.parse("dentist Dec 5", now: now, calendar: cal)
            check(dateOnly.date != nil && !dateOnly.hasTime, "QuickParse 날짜만 있으면 시간 없음: \(dateOnly)")
        }

        // F26 완료 문구
        check(DoneToast.text("치과") == "‘치과’ 끝냈어요", "완료 토스트 문구")
        // F27 일정·할 일 알림 시각
        do {
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            let ev = TaskItem(id: "e", title: "치과", date: start, hasTime: true, isEvent: true)
            func at(_ min: Double) -> Date { start.addingTimeInterval(min * 60) }
            check(TaskLogic.eventAlerts([ev], now: at(-61), sent: []).isEmpty, "일정 알림: 1시간 전보다 이르면 없음")
            let h = TaskLogic.eventAlerts([ev], now: at(-60), sent: [])
            check(h.map(\.minutes) == [60], "일정 알림: 1시간 전")
            let sent = Set(h.flatMap(\.keys))
            check(TaskLogic.eventAlerts([ev], now: at(-45), sent: sent).isEmpty, "일정 알림: 같은 단계는 한 번")
            check(TaskLogic.eventAlerts([ev], now: at(-30), sent: sent).isEmpty, "일정 알림: 30분 전 알림은 없음(사용자가 직접 미룸)")
            check(TaskLogic.eventAlerts([ev], now: at(0.5), sent: sent).map(\.minutes) == [0], "일정 알림: 정각")
            let late = TaskLogic.eventAlerts([ev], now: at(0.5), sent: [])
            check(late.map(\.minutes) == [0] && late[0].keys.count == 2, "일정 알림: 늦게 켜지면 가장 최근 단계 하나만, 앞 단계도 보낸 것으로")
            check(TaskAlerts.pruned(["e@\(Int(start.timeIntervalSince1970))#60", "old@1000#0", "x"], now: start) == ["e@\(Int(start.timeIntervalSince1970))#60", "x"], "알림 기록: 이틀 지난 것만 버림")
            check(TaskAlertPanel.minutesText(90) == "1시간 30분" && TaskAlertPanel.minutesText(60) == "1시간" && TaskAlertPanel.minutesText(5) == "5분", "미루기 시간 글")
            check(TaskLogic.eventAlerts([ev], now: at(3), sent: []).isEmpty, "일정 알림: 시작 2분 뒤부터는 없음")
            var todo = ev; todo.isEvent = false
            check(TaskLogic.eventAlerts([todo], now: at(0), sent: []).isEmpty, "일정 알림: 할 일은 제외")
            check(TaskLogic.eventLead(start: start, now: at(-60)) == "1시간 뒤 일정" && TaskLogic.eventLead(start: start, now: at(-30)) == "30분 뒤 일정"
                  && TaskLogic.eventLead(start: start, now: at(-90)) == "1시간 30분 뒤 일정" && TaskLogic.eventLead(start: start, now: at(0)) == "지금 시작해요", "일정 알림 윗줄 문구")
            check(TaskLogic.nudgeDue(remaining: 2, last: at(-60), now: at(0), minutes: 60) && !TaskLogic.nudgeDue(remaining: 2, last: at(-59), now: at(0), minutes: 60), "할 일 알림: N분마다")
            check(!TaskLogic.nudgeDue(remaining: 0, last: at(-600), now: at(0), minutes: 60) && !TaskLogic.nudgeDue(remaining: 3, last: at(-600), now: at(0), minutes: 0), "할 일 알림: 남은 게 없거나 끄면 없음")
            let d = UserDefaults.standard
            let saved = d.object(forKey: "nudgeMinutes")
            d.removeObject(forKey: "nudgeMinutes")
            check(TaskStore.nudgeMinutes == 60, "설정 기본값: 할 일 60분")
            d.set(saved, forKey: "nudgeMinutes")
            check(TaskAlertPanel.texts(.nudge([ev, ev]), now: at(-5)).lead == "남은 할 일 2개", "알림 패널: 남은 할 일 문구")
            // F34 집중 중 알림은 모았다 보낸다
            func kinds(_ l: [TaskNotice]) -> [String] {
                l.map { switch $0 { case .event(let i, let m): "일정\(i.id)\(m)"; case .todo(let i): "할일\(i.id)"; case .nudge(let l): "남은\(l.count)" } }
            }
            let held = [TaskNotice.event(ev, minutes: 60), .nudge([todo]), .todo(todo), .event(ev, minutes: 0), .nudge([todo, todo])].reduce([]) { TaskAlerts.hold($0, $1) }
            check(kinds(held) == ["할일e", "일정e0", "남은2"], "집중 중 알림: 같은 일정·남은 할 일은 마지막 것만 \(kinds(held))")
            check(TaskAlerts.isStart(.event(ev, minutes: 0)) && !TaskAlerts.isStart(.event(ev, minutes: 60)) && !TaskAlerts.isStart(.todo(todo)), "집중 중에도 일정 시작 알림은 바로")
            var other = todo; other.id = "x"
            check(TaskAlerts.fresh(.todo(todo), ids: []) == nil && TaskAlerts.fresh(.nudge([todo]), ids: ["x"]) == nil
                  && TaskAlerts.fresh(.nudge([todo, other]), ids: ["x"]).map { kinds([$0]) } == ["남은1"], "집중 뒤 알림: 그 사이 끝낸 것은 뺌")
            // 일정 길이: 종일 하루짜리가 이틀로 저장되던 것(2026-12-21 검토)
            var kst = Calendar(identifier: .gregorian); kst.timeZone = TimeZone(identifier: "Asia/Seoul")!
            func kd(_ day: Int, _ h: Int = 0, _ m: Int = 0, _ s: Int = 0) -> Date { kst.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))! }
            check(TaskLogic.eventEnd(start: kd(22), hasTime: false, calendar: kst) == kd(22), "종일 일정: 하루짜리는 그날 안에서 끝남")
            check(TaskLogic.eventEnd(start: kd(25), hasTime: false, old: (kd(22), kd(24, 23, 59, 59), true), calendar: kst) == kd(27), "종일 일정 고치기: 사흘짜리는 사흘 그대로")
            check(TaskLogic.eventEnd(start: kd(22, 15), hasTime: true, calendar: kst) == kd(22, 16)
                  && TaskLogic.eventEnd(start: kd(23, 9), hasTime: true, old: (kd(22, 15), kd(22, 17), false), calendar: kst) == kd(23, 11)
                  && TaskLogic.eventEnd(start: kd(22, 15), hasTime: true, old: (kd(22), kd(22, 23, 59, 59), true), calendar: kst) == kd(22, 16), "시간 일정: 새것 1시간, 고치면 길이 유지, 종일에서 바꾸면 1시간")
            let day = EKEvent(eventStore: TaskStore.shared.store), today = Calendar.current.startOfDay(for: Date())   // 저장하지 않는다
            day.isAllDay = true; day.startDate = today; day.endDate = TaskLogic.eventEnd(start: today, hasTime: false)
            check(Calendar.current.isDate(day.endDate, inSameDayAs: today), "종일 일정: EventKit에서도 하루짜리 \(day.endDate as Any)")
        }
        // F34 작업 큐(6단계): 입력 분류·작업 중 표시·8개 한도·우선순위·새 할 일·순서·추천
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 10))!   // 화요일
            func d(_ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: h))! }
            func kind(_ t: String) -> (String, Date?, EntryKind) { let (r, k) = TaskQueue.classify(t, now: now, calendar: cal); return (r.title, r.date, k) }
            check(kind("보고서 금요일까지") == ("보고서", d(11, 6), .deadline), "입력 분류: ~까지 = 마감 할 일 \(kind("보고서 금요일까지"))")
            check(kind("금요일 마감 보고서") == ("보고서", d(11, 6), .deadline), "입력 분류: 마감 = 마감 할 일")
            check(kind("내일 3시 치과") == ("치과", d(11, 4, 15), .event), "입력 분류: 시각 = 일정")
            check(kind("모레 장보기") == ("장보기", d(11, 5), .event), "입력 분류: 날짜만 = 일정(하루 종일)")
            check(kind("책 읽기") == ("책 읽기", nil, .today) && kind("마감 정리하기").2 == .today, "입력 분류: 날짜 없음 = 오늘 할 일(마감 말만 있어도)")
            check(kind("오늘 책 읽기") == ("책 읽기", d(11, 3), .today) && kind("오늘 5시 회의").2 == .event && kind("오늘까지 보고서").2 == .deadline, "입력 분류: 시각 없는 오늘 = 오늘 할 일")
            check(kind("11/20 마감").0 == "마감", "입력 분류: 마감만 쓴 제목은 남김")
            check(EntryKind.deadline.toggled(dated: true) == .event && EntryKind.event.toggled(dated: true) == .deadline && EntryKind.today.toggled(dated: true) == .event
                  && EntryKind.today.toggled(dated: false) == .queue && EntryKind.queue.toggled(dated: false) == .today, "입력 칩 Tab: 할 일 ↔ 일정, 오늘 ↔ 보드")

            let m = TaskQueue.workingMark
            check(TaskQueue.isWorking(m + "\n메모") && TaskQueue.isWorking(m) && !TaskQueue.isWorking("메모\n" + m) && !TaskQueue.isWorking(nil), "작업 중 판정: 첫 줄만")
            check(TaskQueue.clearMark(m + "\n메모\n둘째") == "메모\n둘째" && TaskQueue.clearMark(m) == nil && TaskQueue.clearMark(m + "\n") == nil && TaskQueue.clearMark("메모") == "메모" && TaskQueue.clearMark(nil) == nil, "작업 중 표시 빼기: 첫 줄만 빼고 나머지 그대로")
            // 옮기기: 저장하지 않는 할 일로 본다
            do {
                func rem(_ note: String?, due: DateComponents? = nil) -> EKReminder { let r = EKReminder(eventStore: TaskStore.shared.store); r.notes = note; r.dueDateComponents = due; return r }
                let today = DateComponents(year: 2026, month: 12, day: 22), past = DateComponents(year: 2026, month: 12, day: 1), next = DateComponents(year: 2026, month: 12, day: 30, hour: 9)
                let undated = rem(m), old = rem(m + "\n긴 메모\n둘째 줄", due: past), future = rem(m, due: next), plain = rem("그냥 메모"), locked = rem(m)
                let list = [undated, old, future, plain, locked]
                struct Fail: Error {}
                var noted: [String] = [], tries = 0
                func run(failAt: Int? = nil) -> (moved: Int, left: Int) {
                    TaskStore.moveMarked(list, today: today, canEdit: { $0 !== locked }, note: { noted = $0 }, save: { _ in tries += 1; if tries == failAt { throw Fail() } })
                }
                let first = run(failAt: 2)
                check(first == (2, 1) && noted.count == 3 && old.notes == m + "\n긴 메모\n둘째 줄" && old.dueDateComponents?.day == 1, "옮기기: 저장에 실패한 것은 표시를 남겨 다음에 다시 한다 \(first)")
                let second = run()
                check(second == (1, 0) && run() == (0, 0), "옮기기: 다시 하면 남은 것만, 두 번 해도 같은 결과 \(second)")
                check(undated.dueDateComponents?.day == 22 && undated.dueDateComponents?.hour == nil && undated.notes == nil && old.dueDateComponents?.day == 1 && old.notes == "긴 메모\n둘째 줄"
                      && future.dueDateComponents?.day == 30 && future.dueDateComponents?.hour == 9 && plain.notes == "그냥 메모" && plain.dueDateComponents == nil, "옮기기: 날짜 없는 일에만 오늘 날짜, 메모의 다른 줄은 그대로")
                check(locked.notes == m && locked.dueDateComponents == nil, "옮기기: 고칠 수 없는 목록은 건드리지 않는다")
            }
            check([0, 1, 4, 5, 6, 9].map { TaskPriority(ek: $0) } == [.normal, .high, .high, .normal, .low, .low] && TaskPriority.allCases.map(\.ek) == [1, 5, 9], "우선순위 매핑(0 = 보통)")

            func q(_ id: String, _ list: String?, _ p: TaskPriority = .normal, date: Date? = nil, working: Bool = false) -> TaskItem {
                TaskItem(id: id, title: id, date: date, hasTime: false, isEvent: false, listID: list, priority: p, working: working)
            }
            var ev = q("일정", "A"); ev.isEvent = true; ev.date = d(11, 3)
            var done = q("끝", "A"); done.done = true
            let s = TaskQueue.split([q("a1", "A"), q("b1", "B"), q("기본", "INBOX"), q("시리", nil), q("마감", "A", date: d(11, 5)), ev, done], categories: ["A", "B"])
            check(s.queue["A"]?.map(\.id) == ["a1"] && s.queue["B"]?.map(\.id) == ["b1"] && s.new.map(\.id) == ["기본", "시리"], "큐·새 할 일: 날짜 없는 것만, 카테고리 아닌 목록 = 새 할 일")
            let col = TaskQueue.column([q("x", "A"), q("y", "A", .high), q("z", "A"), q("w", "A", .low)], order: ["없어진", "z", "x"])
            check(col.map(\.id) == ["y", "z", "x", "w"], "열 순서: 우선순위 칸 → 저장한 순서(없어진 ID 버림) \(col.map(\.id))")
            let dl = [q("h", "A", .high), q("n1", "A"), q("n2", "A"), q("l", "A", .low)]
            check(TaskQueue.dropPriority(dl, at: 0, keep: .low) == .high && TaskQueue.dropPriority(dl, at: 2, keep: .low) == .normal
                  && TaskQueue.dropPriority(dl, at: 4, keep: .high) == .low && TaskQueue.dropPriority([], at: 0, keep: .low) == .low, "보드 놓기 우선순위: 위 항목, 맨 위면 아래, 빈 열은 그대로")
            let sys: [(code: UInt32, mods: UInt32)] = [(AppShortcut.board.key.code, AppShortcut.board.key.mods), (AppShortcut.today.key.code, 256)]
            check(AppShortcut.conflicts(AppShortcut.allCases, system: sys) == [.board], "단축키 충돌: 키·수정키가 모두 같을 때만")
            check(Set(AppShortcut.allCases.map { "\($0.key.code)-\($0.key.mods)" }).count == AppShortcut.allCases.count, "단축키 4개 서로 다름")
            check(TaskQueue.dropOrder(["a", "b", "c"], moving: "a", at: 2) == ["b", "c", "a"] && TaskQueue.dropOrder(["a", "b"], moving: "x", at: 9) == ["a", "b", "x"], "보드 놓기 순서")
            check(TaskQueue.defaultMatch([("1", "생활"), ("2", "개발"), ("3", "미리 알림"), ("4", "일")]) == ["4", "2", "1"], "카테고리 기본 연결: 같은 이름 목록(개발 → 개발/프로젝트)")
        }
        // 오늘 할 일(window-redesign 3단계)
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            func d(_ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))! }
            let now = d(22, 15)
            func t(_ id: String, _ date: Date?, time: Bool = false, list: String? = nil, _ p: TaskPriority = .normal, event: Bool = false, done: Bool = false) -> TaskItem {
                TaskItem(id: id, title: id, date: date, hasTime: time, isEvent: event, done: done, listID: list, priority: p)
            }
            func make(_ i: [TaskItem], _ order: [String] = [], queue: [String: [String]] = [:]) -> TodayTasks { .make(items: i, order: order, categories: ["A", "B"], queueOrder: queue, now: now, calendar: cal) }
            let all = make([t("낮음", d(22), list: "A", .low), t("b", d(22), list: "B"), t("a", d(22), list: "A"), t("높음", d(22), .high), t("어제 마감", d(21, 18), time: true, list: "B", .high),
                            t("7일", d(15), .low), t("8일", d(14)), t("마감", d(22, 18), time: true), t("지난 마감", d(22, 11), time: true), t("회의", d(22, 14), time: true, event: true),
                            t("종일", d(22), event: true), t("내일", d(23)), t("날짜 없음", nil), t("끝냄", d(22), done: true)])
            check(all.list.map(\.id) == ["어제 마감", "높음", "a", "b", "낮음", "7일"], "오늘 할 일: 우선순위, 카테고리 순, 어제 놓친 마감, 7일째까지 \(all.list.map(\.id))")
            check(all.timed.map(\.id) == ["종일", "지난 마감", "회의", "마감"] && all.old.map(\.id) == ["8일"], "시간이 정해진 일 시각순, 8일째는 오래된 할 일")
            check(all.count == 8 && all.top?.id == "어제 마감" && all.todos.map(\.id).suffix(2) == ["지난 마감", "마감"], "개수·⌘ 숫자: 일정과 오래된 할 일은 빼고 위에서부터")
            check(make([t("a", d(22), list: "A"), t("b", d(22), list: "B"), t("c", d(22), .high), t("n", d(22), list: "A")], ["b", "a", "없어진"]).list.map(\.id) == ["c", "b", "a", "n"], "끌어 정한 순서는 같은 우선순위 안에서만, 새 일은 뒤")
            check(make([t("늦은", d(22, 18), time: true, .high), t("이른", d(22, 11), time: true), t("일정", d(22, 9), time: true, event: true)]).top?.id == "이른", "마감만 남으면 가장 이른 것이 맨 위")
            let und = [t("새", nil), t("b", nil, list: "B"), t("a1", nil, list: "A"), t("a2", nil, list: "A")]
            check(make(und).suggestion?.id == "a1" && make(und, queue: ["A": ["a2", "a1"]]).suggestion?.id == "a2" && make(und + [t("높", nil, list: "B", .high)]).suggestion?.id == "높" && make([t("8일", d(14))]).suggestion == nil,
                  "추천: 우선순위 → 카테고리 → 끌어 정한 순서")
            check(make([t("8일", d(14))]).count == 0, "오래된 할 일만 남으면 다 끝냄")
            check(TodayTasks.sinceText(t("x", d(21, 23), time: true), now: now, calendar: cal) == "어제부터" && TodayTasks.sinceText(t("x", d(18)), now: now, calendar: cal) == "12/18부터"
                && TodayTasks.sinceText(t("x", d(22)), now: now, calendar: cal) == nil, "'어제부터'·'12/18부터'")
            check(TodayTasks.clearBlock(hasTime: true, repeats: false) != nil && TodayTasks.clearBlock(hasTime: false, repeats: true) != nil && TodayTasks.clearBlock(hasTime: false, repeats: false) == nil, "오늘에서 빼기: 시각이 있거나 되풀이하면 거절")
        }
        // F34 세로 메뉴(8단계): 여는 방향·화면 안·숫자 키
        do {
            let v = CGRect(x: 0, y: 0, width: 1440, height: 875), sz = CGSize(width: 240, height: 300)
            let dock = MenuPlace.frame(spot: .dock, body: CGRect(x: 1000, y: 70, width: 60, height: 40), size: sz, in: v)
            check(dock.minY == 116 && dock.midX == 1030, "메뉴: Dock은 곰 위로 \(dock)")
            let top = MenuPlace.frame(spot: .top, body: CGRect(x: 600, y: 840, width: 240, height: 30), size: sz, in: v)
            check(top.maxY == 834, "메뉴: 위 가장자리는 아래로 \(top)")
            let mb = MenuPlace.frame(spot: .menuBar, body: CGRect(x: 1400, y: 820, width: 50, height: 50), size: sz, in: v)
            check(mb.maxY == 814 && mb.maxX == 1432, "메뉴: 메뉴 막대는 아래로, 화면 오른쪽 안 \(mb)")
            let l = MenuPlace.frame(spot: .left, body: CGRect(x: 0, y: 400, width: 150, height: 30), size: sz, in: v)
            check(l.minX == 156 && l.maxY == 430, "메뉴: 왼쪽은 오른쪽으로 \(l)")
            let r = MenuPlace.frame(spot: .right, body: CGRect(x: 1290, y: 100, width: 150, height: 30), size: sz, in: v)
            check(r.maxX == 1284 && r.minY == 8, "메뉴: 오른쪽은 왼쪽으로, 아래 끝 안 \(r)")
            let f = MenuPlace.frame(spot: .free, body: CGRect(x: 700, y: 700, width: 80, height: 80), size: sz, in: v)
            check(f.maxY == 694, "메뉴: 바탕화면 펫은 위가 모자라면 아래로 \(f)")
            check(ClickAction.choices.allSatisfy { $0.id == ClickAction.menu || Actions.clicks[$0.id].map(Actions.known.contains) == true }, "곰 누르기: 고를 수 있는 값마다 동작이 있다(메뉴에서 뺀 서랍·캡처 포함)")
            check(RingOrder.apply(saved: ["quickrun", "drawer", "settings", "capture", "awake", "pet"], ids: Actions.menu[1]) == ["quickrun", "away", "settings", "awake", "pet"], "메뉴 순서: 없어진 칸은 건너뛰고 자리 비움 표시는 기능 찾기 다음")
            // 시간 뒤 잠자기
            let z = Date(timeIntervalSinceReferenceDate: 800_000_000)
            func st(_ left: TimeInterval, _ moved: CGFloat = 0) -> SleepTimer.Step { SleepTimer.step(end: z.addingTimeInterval(left), now: z, moved: moved) }
            check(st(61, 500) == .wait && st(60) == .warn && st(30, 120) == .warn && st(30, 121) == .cancel && st(0) == .sleep && st(-5) == .sleep && st(-31) == .missed, "Mac 잠자기: 1분 전 알림, 120 넘게 움직이면 취소, 자다 깬 뒤엔 다시 안 재움")
            check(SleepTimer.step(end: z.addingTimeInterval(-5), now: z, moved: 0, warned: false) == .missed, "Mac 잠자기: 미리 알리지 못했으면 재우지 않는다")
            var pi = PillInfo.make(today: TodayTasks(), done: nil, now: z, focusEnd: z.addingTimeInterval(600), mac: ("Mac 잠자기까지 30분", false))
            check(pi.tint == .focus && PillDraw.offRect(pi, in: CGRect(x: 0, y: 0, width: 300, height: 80), expanded: true, short: false) != nil, "알약: 집중이 먼저, 펼치면 끄기")
            pi = .make(today: TodayTasks(), done: nil, now: z, focusEnd: z.addingTimeInterval(600), mac: ("1분 뒤 Mac이 잠들어요", true))
            check(pi.tint == .mac && pi.title.hasPrefix("1분 뒤"), "알약: 1분 전 알림이 집중보다 먼저")
            // 알림 예약
            var lc = Calendar(identifier: .gregorian); lc.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let ln = lc.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 14, minute: 23))!, lr = LaterTime.range(now: ln, calendar: lc)
            check(LaterTime.text(lr.first, now: ln, calendar: lc) == "오늘 오후 2:30" && LaterTime.text(lr.start, now: ln, calendar: lc) == "오늘 오후 3:20" && LaterTime.text(lr.last, now: ln, calendar: lc) == "내일 오후 11:30", "알림 예약: 10분 단위, 처음 값 약 1시간 뒤, 끝은 내일 밤")
            check(LaterTime.at(LaterTime.index(lr.last, now: ln, calendar: lc), now: ln, calendar: lc) == lr.last && LaterTime.left(lr.start, now: ln) == "57분 뒤" && LaterTime.ticks(now: ln, calendar: lc).count == 4, "알림 예약: 막대 끝과 표시")
            let lf = FileManager.default.temporaryDirectory.appendingPathComponent("tasky-later-\(UUID().uuidString)"); try? FileManager.default.createDirectory(at: lf, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: lf) }
            let lj = lf.appendingPathComponent("later.json"), ls = LaterStore(file: lj), src = lf.appendingPathComponent("견적서.txt")
            try? "x".write(to: src, atomically: true, encoding: .utf8)
            var li = LaterItem(files: [src]); li.at = ln
            check(ls.put(li) == nil && LaterStore(file: lj).items == [li] && (try? FileManager.default.attributesOfItem(atPath: lj.path)[.posixPermissions] as? Int) == 0o600, "알림 예약: 저장하고 다시 읽음, 나만 읽기")
            try? FileManager.default.moveItem(at: src, to: lf.appendingPathComponent("옮긴 견적서.txt"))
            check(li.found().first?.lastPathComponent == "옮긴 견적서.txt", "알림 예약: 옮긴 파일을 찾음")
            try? FileManager.default.removeItem(at: lf.appendingPathComponent("옮긴 견적서.txt"))
            check(li.found().isEmpty, "알림 예약: 지운 파일은 없음")
            check(LaterStore.due(ls.items, now: ln).count == 1 && LaterStore.due(ls.items, now: ln.addingTimeInterval(-1)).isEmpty, "알림 예약: 시각이 되면 알림")
            ls.markShown([li.id]); check(LaterStore.due(ls.items, now: ln).isEmpty && ls.items.count == 1, "알림 예약: 한 번 알린 뒤에는 열거나 지울 때까지 남음")
            ls.watch(); ls.remove(li.id)
            try? "깨짐".write(to: lj, atomically: true, encoding: .utf8)
            check(LaterStore(file: lj).items.isEmpty && (try? FileManager.default.contentsOfDirectory(atPath: lf.path))?.contains { $0.hasPrefix("later 깨짐") } == true, "알림 예약: 깨진 파일은 이름을 바꿔 남김")
            check(LaterItem.dropped({ let b = NSPasteboard.withUniqueName(); b.setString("https://example.com/a", forType: .string); return b }())?.kind == .link && LaterItem.dropped({ let b = NSPasteboard.withUniqueName(); b.setString("메모 한 줄", forType: .string); return b }())?.kind == .text, "알림 예약: 주소는 링크, 나머지는 글")
            check(MenuList.digit(18) == 0 && MenuList.digit(29) == 9 && MenuList.digit(0) == nil
                  && MenuList.keyLabel(9) == "0" && MenuList.keyLabel(10) == "", "메뉴 숫자 키: 1~9, 0 = 10번째")
        }
        // 합친 창: 줄 글, 입력 칩, 끌어 놓기, 창 자리, 고치기 칸
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            func d(_ day: Int, _ h: Int = 0, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
            let now = d(22, 13, 50)
            func t(_ id: String, _ date: Date? = nil, time: Bool = false, list: String = "A", _ p: TaskPriority = .normal, event: Bool = false) -> TaskItem {
                TaskItem(id: id, title: id, date: date, hasTime: time, isEvent: event, listID: list, priority: p)
            }
            func note(_ i: TaskItem) -> String { TodayList.note(i, now: now, calendar: cal).text }
            check([t("a", d(22, 18), time: true), t("b", d(22, 11), time: true), t("c", d(21)), t("d", d(22, 14), time: true, event: true), t("e", d(22, 15), time: true, event: true), t("f", d(22))].map(note)
                  == ["마감", "지남", "어제부터", "10분 뒤", "", ""], "투데이뷰 오른쪽 글")
            func chip(_ s: String, _ k: EntryKind? = nil) -> String { let (r, kind) = TaskQueue.classify(s, now: now, calendar: cal); return TodayList.chip(r, k ?? kind, stack: "아이디어", now: now, calendar: cal) }
            check(chip("3시까지 견적서") == "할 일 · 오후 3시까지" && chip("5시 치과") == "일정 · 오늘 오후 5시" && chip("우유 사기") == "오늘 할 일" && chip("금요일까지 보고서") == "할 일 · 12월 25일까지"
                  && chip("내일 3시 30분 회의") == "일정 · 내일 오후 3시 30분" && chip("책", .queue) == "쌓아 둘 일 · 아이디어", "입력 칩 글 \(chip("3시까지 견적서")) \(chip("5시 치과")) \(chip("내일 3시 30분 회의"))")

            let names = ["A": "일", "B": "공부", "C": "운동"]
            func drop(_ i: TaskItem, _ to: TaskDrop.Target, _ at: Int, _ rest: [TaskItem], repeats: Bool = false, filter: TaskPriority? = nil) -> TaskDrop.Result {
                TaskDrop.plan(i, to: to, at: at, in: rest, repeats: repeats, name: { names[$0]! }, filter: filter, now: now, calendar: cal)
            }
            let list = [t("h", d(22), .high), t("n", d(22)), t("l", d(22), .low)]
            check(drop(t("x"), .today, 1, list) == .apply(.init(today: true, priority: .high, order: ["h", "x", "n", "l"], text: "오늘 할 일에 넣었어요")), "끌기: 날짜 없는 일을 올리면 오늘 할 일, 우선순위는 위를 따름")
            check(drop(t("n", d(22)), .today, 1, [list[0], list[2]]) == .apply(.init(priority: .high, order: ["h", "n", "l"], text: "우선순위를 높음으로 바꿨어요")), "끌기: 같은 칸에서 옮기면 우선순위만")
            check(drop(t("n", d(22)), .today, 2, [t("h", d(22), .high), t("m", d(22))]) == .apply(.init(order: ["h", "m", "n"])), "끌기: 순서만 바뀌면 안내 없음")
            if case .refuse = drop(t("앞날", d(28)), .today, 0, list) {} else { check(false, "끌기: 앞날 날짜가 있는 일은 올릴 수 없다") }
            if case .refuse = drop(t("마감", d(22, 18), time: true), .stack("A"), 0, []) {} else { check(false, "끌기: 시각이 있는 일은 내릴 수 없다") }
            if case .refuse = drop(t("반복", d(22)), .stack("A"), 0, [], repeats: true) {} else { check(false, "끌기: 되풀이하는 일은 내릴 수 없다") }
            check(drop(t("x", d(22)), .stack("A"), 0, []) == .apply(.init(today: false, order: ["x"], text: "오늘에서 뺐어요"))
                  && drop(t("x", d(21)), .stack("B"), 0, []) == .apply(.init(today: false, list: "B", order: ["x"], text: "오늘에서 빼고 공부로 옮겼어요")), "끌기: 내리면 날짜를 빼고, 다른 카테고리면 옮긴다")
            check(drop(t("앞날", d(28)), .stack("C"), 0, [], filter: .low) == .apply(.init(list: "C", priority: .low, order: ["앞날"], text: "운동으로 옮겼어요")), "끌기: 앞날 일도 카테고리는 바꿀 수 있다")
            check(["일", "공부", "운동", "개발/프로젝트", "Work"].map(TaskDrop.ro) == ["일로", "공부로", "운동으로", "개발/프로젝트로", "Work로"], "조사 로·으로")
            check(TaskQueue.stack([t("a"), t("앞날", d(28)), t("오늘", d(22)), t("지난", d(1)), t("b", list: "B"), t("일정", event: true)], category: "A", order: ["앞날", "a"], now: now, calendar: cal).map(\.id) == ["앞날", "a"], "쌓아 둔 일: 날짜 없는 일과 앞날 일만")

            let v = CGRect(x: 0, y: 60, width: 1440, height: 815), body = CGRect(x: 700, y: 60, width: 60, height: 40), size = CGSize(width: 400, height: 500)
            let home = MainPlace.frame(size: size, spot: .dock, body: body, in: v, saved: nil, screens: [v])
            check(home.frame.minY == 140 && home.frame.midX == 730 && !home.moved, "창 자리: 곰에서 40pt 위 \(home.frame)")
            let kept = MainPlace.frame(size: size, spot: .dock, body: body, in: v, saved: CGPoint(x: 1200, y: 300), screens: [v])
            check(kept.moved && kept.frame.maxX == 1432 && kept.frame.minY == 300, "창 자리: 옮긴 자리가 먼저, 화면 안으로 \(kept.frame)")
            check(!MainPlace.frame(size: size, spot: .dock, body: body, in: v, saved: CGPoint(x: 5000, y: 0), screens: [v]).moved, "창 자리: 없는 화면이면 곰 옆")
            check(MainPlace.frame(size: size, spot: .menuBar, body: CGRect(x: 1400, y: 875, width: 24, height: 24), in: v, saved: nil, screens: [v]).frame.maxY == 867, "창 자리: 메뉴 막대면 아이콘 아래")
            let wide = MainPlace.resized(home.frame, to: CGSize(width: 1180, height: 690), pinTop: false, in: v)
            check(wide.midX == 730 && wide.minY == 140, "창 자리: 탭을 바꾸면 곰 쪽 변과 가운데는 그대로 \(wide)")
            check(MainPlace.resized(kept.frame, to: CGSize(width: 1180, height: 690), pinTop: false, in: v).maxX == 1432, "창 자리: 커져도 화면 안")

            func read(_ a: String, _ b: String) -> TaskEditor.Parsed { TaskEditor.read(date: a, time: b, now: now, calendar: cal) }
            check(read("", "") == .none && read("12월 28일", "") == .date(d(28), hasTime: false) && read("내일", "15:00") == .date(d(23, 15), hasTime: true) && read("", "3시") == .date(d(22, 15), hasTime: true)
                  && read("2027년 1월 5일", "") == .date(cal.date(from: DateComponents(year: 2027, month: 1, day: 5))!, hasTime: false), "고치기: 날짜·시간 읽기")
            if case .bad = read("아무 날", "") {} else { check(false, "고치기: 못 읽는 날짜는 알린다") }
            if case .bad = read("내일", "25:00") {} else { check(false, "고치기: 없는 시각은 알린다") }
            check(FocusTab.clock(1120) == "18:40" && FocusTab.clock(7200) == "2:00:00" && FocusTab.clock(-3) == "0:00", "집중 남은 시간")
        }
        // F34 알약 바(7단계): 내용·상태 틴트·경과·머묾
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 18, minute: 0))!
            let day = cal.startOfDay(for: now)
            func w(_ id: String) -> TaskItem { TaskItem(id: id, title: id, date: day, hasTime: false, isEvent: false) }
            func due(_ id: String, _ h: Double) -> TaskItem { TaskItem(id: id, title: id, date: day.addingTimeInterval(h * 3600), hasTime: true, isEvent: false) }
            func ev(_ id: String, _ min: Double) -> TaskItem { TaskItem(id: id, title: id, date: now.addingTimeInterval(min * 60), hasTime: true, isEvent: true) }
            func pill(_ i: [TaskItem], done: (title: String, at: Date)? = nil, focus: Date? = nil) -> PillInfo {
                .make(today: .make(items: i, order: [], categories: [], now: now, calendar: cal), done: done, now: now, calendar: cal, focusEnd: focus)
            }
            let p = pill([w("시안"), w("견적"), ev("리뷰", 30)])
            check(p.tint == .none && p.title == "시안" && p.rest == "오늘 2개 남음 · 다음 일정 18:30" && p.count == 2, "알약 접힘 \(p.rest)")
            check(p.header == "오늘 할 일 2개" && p.next == .init(title: "다음 일정 · 리뷰", note: "18:30") && p.rows.map(\.title) == ["시안", "견적"], "알약 펼침: 오늘 할 일·다음 일정")
            check(pill([due("회고", 20)]).rest == "20:00까지 · 오늘 1개 남음" && pill([due("반품", 11)]).rest == "11:00 지남 · 오늘 1개 남음", "알약: 마감만 남음")
            let soon = pill([w("시안"), ev("리뷰", 10)])
            check(soon.tint == .soon && soon.title == "10분 뒤 리뷰" && soon.rest == "18:10", "알약 일정 임박: 10분 전부터 주황")
            check(pill([ev("리뷰", 11)]).tint == .none, "알약 일정 임박: 11분 전은 아직")
            let done = pill([w("시안"), ev("리뷰", 5)], done: ("견적", now.addingTimeInterval(-1)))
            check(done.tint == .done && done.title == "끝냈어요!" && done.rest == "견적 · 오늘 1개 남음", "알약 완료 순간: 일정 임박보다 먼저")
            check(pill([], done: ("견적", now.addingTimeInterval(-3))).tint == .none, "알약 완료 표시는 3초")
            check(pill([]).title == "오늘 할 일이 없어요" && pill([]).rest == "⌥⌘N으로 적기" && pill([]).rows.isEmpty, "알약 할 일 없음")
            let many = pill((1...10).map { w("t\($0)") })
            check(many.rows.count == 8 && many.more == 2, "알약 펼침: 최대 8줄, 나머지는 개수")
            let t0 = now
            check(!PillHover.shouldExpand(enteredAt: t0, now: t0.addingTimeInterval(0.2), inside: true), "알약 머묾: 0.2초는 안 펼침")
            check(PillHover.shouldExpand(enteredAt: t0, now: t0.addingTimeInterval(0.4), inside: true), "알약 머묾: 0.4초면 펼침")
            check(!PillHover.shouldExpand(enteredAt: t0, now: t0.addingTimeInterval(1), inside: false), "알약 머묾: 지나가면(나감) 안 펼침")
            check(!PillHover.shouldExpand(enteredAt: t0, now: t0.addingTimeInterval(0.4), inside: true, dwell: 0.8), "알약 머묾: 지연 0.8초면 0.4초에 안 펼침")
            check(InfoMode.always.shows(hovered: false) && InfoMode.hover.shows(hovered: true) && !InfoMode.hover.shows(hovered: false)
                  && !InfoMode.never.shows(hovered: true), "정보 보기: 항상·갖다대면·안 봄")
            check(InfoMode.hover.shows(hovered: false, focus: true) && !InfoMode.never.shows(hovered: false, focus: true), "정보 보기: 집중 중이면 커서 없이도 알약, 안 봄은 그대로")
            let fEnd = now.addingTimeInterval(24.5 * 60)
            check(pill([], focus: fEnd).title == "집중 25분 남음" && pill([w("시안")], focus: fEnd).rest == "시안" && pill([ev("리뷰", 5)], focus: fEnd).rest == "집중 25분 남음 · 18:05",
                  "알약 집중: 할 일이 있어도 일정이 가까워도 남은 시간이 보임")
            // 집중: 고른 시간마다 되풀이, 그만둘 때까지 켜져 있음
            let s = FocusSession()
            var events: [FocusSession.Event] = []
            s.onEvent = { events.append($0) }
            s.start(minutes: 10)
            s.resync(now: Date().addingTimeInterval(60))
            check(events == [.started] && s.isOn, "집중: 시간이 남았으면 안 울림")
            s.resync(now: Date().addingTimeInterval(3 * 3600))   // 오래 자고 깨어남
            check(events == [.started, .rang] && s.isOn && s.end! > Date().addingTimeInterval(9.9 * 60), "집중: 한 번 울리고 처음부터 다시 셈")
            s.stop(); s.stop()
            check(events == [.started, .rang, .stopped] && !s.isOn, "집중: 그만두면 꺼짐")
            check([1, 7, 8, 25, 500].map(FocusSession.snap) == [5, 5, 10, 25, 120], "집중 시간: 5분 단위, 5~120분")
        }
        // F27 변환 칸
        do {
            func ops(_ names: [String]) -> [ConvertOp] { ConvertOp.options(for: names.map { URL(fileURLWithPath: "/tmp/" + $0) }) }
            check(!ops(["a.png"]).contains(.toPNG) && ops(["a.png"]).contains(.toJPEG) && ops(["a.png"]).contains(.imagesToPDF), "변환: PNG는 PNG 칸 없음, 1장도 PDF")
            check(!ops(["a.jpg"]).contains(.toJPEG) && !ops(["a.tif"]).contains(.toTIFF), "변환: jpg·tif도 같은 형식으로 봄")
            check(ops(["a.pdf"]).contains(.pdfToDOCX) && ops(["a.pdf"]).contains(.pdfSplit) && !ops(["a.pdf"]).contains(.pdfMerge) && ops(["a.pdf", "b.pdf"]).contains(.pdfMerge), "변환: PDF 칸, 여럿이면 합치기")
            check(ops(["a.csv"]) == [.csvToXLSX, .sheetToPDF, .zip] && ops(["a.xlsx"]) == [.sheetToCSV, .sheetToPDF, .zip], "변환: 표 칸")
            check(!ops(["a.mov"]).contains(.toMOV) && ops(["a.mov"]).contains(.posterFrame) && !ops(["a.m4a"]).contains(.toM4A) && ops(["a.m4a"]).contains(.toAIFF), "변환: 영상·오디오 같은 형식 빼기")
            check(!ops(["a.docx"]).contains(.docToDOCX) && ops(["a.docx"]).contains(.docToODT), "변환: 문서 ODT")
            check(ConvertOp.pdfToDOCX.note == "글자만" && ConvertOp.sheetToPDF.note == "단순 표", "변환: 품질 제한 칸 설명")
            // F33 목표 용량
            check(ConvertOp.shrinks.allSatisfy { ops(["a.png"]).contains($0) && ops(["a.pdf"]).contains($0) } && !ops(["a.mov"]).contains(.shrink1M), "변환: 이미지·PDF에 목표 용량 5개")
            check(ConvertOp.longs.allSatisfy { ops(["a.png"]).contains($0) } && ConvertOp.longs.map(\.short) == ["3840px", "2560px", "1920px", "1280px", "800px"], "변환: 이미지 크기 5개")
            check(Converter.reduced((4032, 3024), longEdge: 1920)! == (1920, 1440) && Converter.reduced((1080, 1920), longEdge: 1280)! == (720, 1280)
                  && Converter.reduced((800, 600), longEdge: 800) == nil, "변환: 해상도 줄이기 크기(세로 사진·이미 작은 것)")
            check(ConvertOp.shrinks.map(\.targetName) == ["500KB", "1MB", "2MB", "5MB", "10MB"] && ConvertOp.shrink1M.targetBytes == 1_000_000, "변환: 목표 용량 10진")
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tasky-shrink-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                func noise(_ w: Int, _ h: Int) -> CGImage {
                    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    let p = ctx.data!.bindMemory(to: UInt32.self, capacity: w * h)
                    for i in 0..<(w * h) { p[i] = UInt32.random(in: 0...UInt32.max) & 0x3f3f3f3f | UInt32((i / w) % 256) * 0x010101 }
                    return ctx.makeImage()!
                }
                func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
                let big = dir.appendingPathComponent("big.png"), small = dir.appendingPathComponent("small.png"), pdf = dir.appendingPathComponent("doc.pdf")
                try? FileManager.default.moveItem(at: try! Converter.writeImage(noise(3000, 2000), .png, quality: nil), to: big)
                try? FileManager.default.moveItem(at: try! Converter.writeImage(noise(200, 200), .png, quality: nil), to: small)
                var notes: [String] = []
                let out = (try? Converter.convert(.shrink500K, [big]) { notes.append($0) }) ?? []
                check(out.count == 1 && size(out[0]) <= 500_000 && size(out[0]) > 0, "용량 줄이기: 이미지 500KB 이하 \(out.map(size)) \(notes)")
                notes = []
                let none = (try? Converter.convert(.shrink500K, [small]) { notes.append($0) }) ?? [big]
                check(none.isEmpty && notes.first?.contains("이미") == true, "용량 줄이기: 이미 작으면 안 만듦 \(notes)")
                var a4 = CGRect(x: 0, y: 0, width: 595, height: 842)   // 사진 3쪽짜리 A4 PDF
                if let ctx = CGContext(pdf as CFURL, mediaBox: &a4, nil) {
                    for _ in 0..<3 { ctx.beginPDFPage(nil); ctx.draw(noise(2400, 3200), in: a4); ctx.endPDFPage() }
                    ctx.closePDF()
                }
                func pageCount(_ u: URL) -> Int { CGPDFDocument(u as CFURL)?.numberOfPages ?? 0 }
                notes = []
                let pout = (try? Converter.convert(.shrink500K, [pdf]) { notes.append($0) }) ?? []
                check(size(pdf) > 500_000 && pout.count == 1 && size(pout[0]) <= 500_000 && pageCount(pout[0]) == 3,
                      "용량 줄이기: PDF 500KB 이하·쪽 수 같음 \(size(pdf)) → \(pout.map(size)) \(notes)")
            }
            check(XLSX.parseCSV("\u{FEFF}a,\"b,c\"\r\n\"x\"\"y\",2\n") == [["a", "b,c"], ["x\"y", "2"]], "CSV 읽기: 따옴표·쉼표·BOM")
            let xml = XLSX.sheetXML([["이름", "3", "007"]])
            check(xml.contains("<c r=\"B1\"><v>3</v></c>") && xml.contains("<t xml:space=\"preserve\">007</t>") && xml.contains("이름"), "엑셀 쓰기: 숫자·앞 0 글자")
        }
        // F27 원형 변환 배치·맞추기
        do {
            let one = WheelMath.layout(formats: 4, actions: 2, start: 90, span: 360)
            check(one.count == 6 && Set(one.map(\.r1)) == [WheelMath.single.r1], "변환 원: 7개 이하 고리 하나")
            let two = WheelMath.layout(formats: 5, actions: 7, start: 90, span: 360)
            check(two.prefix(5).allSatisfy { $0.r1 == WheelMath.inner.r1 } && two.suffix(7).allSatisfy { $0.r1 == WheelMath.outer.r1 }, "변환 원: 넘으면 두 고리(안 형식·밖 동작)")
            // F33 하위 칸 펼침
            let parent = WheelMath.Wedge(r0: 60, r1: 170, a0: 90, a1: 30)
            let kids = WheelMath.children(of: parent, count: 5, start: 90, span: 360)
            check(kids.count == 5 && kids.allSatisfy { $0.r0 > parent.r1 } && abs((kids[0].a0 + kids[4].a1) / 2 - 60) < 0.01, "변환 원: 하위 칸 5개 부모 바깥·가운데 맞춤")
            let edge = WheelMath.children(of: WheelMath.Wedge(r0: 60, r1: 170, a0: 90, a1: 60), count: 5, start: 90, span: 180)
            check(edge.first!.a0 <= 90 && edge.last!.a1 >= -90, "변환 원: 반원에서 하위 칸 범위 안")
            check(WheelMath.slot(CGPoint(x: 5, y: 100), one) == 0 && WheelMath.slot(CGPoint(x: -5, y: 100), one) == 5, "변환 원: 위 칸 맞추기(시계 방향)")
            check(WheelMath.slot(CGPoint(x: 10, y: 10), one) == nil && WheelMath.slot(CGPoint(x: 0, y: 300), one) == nil, "변환 원: 가운데·바깥은 칸 아님")
            check(WheelMath.slot(CGPoint(x: 5, y: 80), two) == 0 && WheelMath.slot(CGPoint(x: 5, y: 150), two) == 5, "변환 원: 안·밖 고리 구분")
            let v = CGRect(x: 0, y: 0, width: 1440, height: 900)
            check(WheelMath.arc(center: CGPoint(x: 720, y: 450), in: v, reach: 194) == (90, 360) && WheelMath.arc(center: CGPoint(x: 720, y: 60), in: v, reach: 194) == (180, 180), "변환 원: 화면 아래 끝이면 위 반원")
            let half = WheelMath.layout(formats: 3, actions: 0, start: 180, span: 180)
            check(WheelMath.slot(CGPoint(x: -100, y: 10), half) == 0 && WheelMath.slot(CGPoint(x: 100, y: 10), half) == 2 && WheelMath.slot(CGPoint(x: 0, y: -100), half) == nil, "변환 원: 반원 맞추기")
        }
        // F27 서랍 최근 파일
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("tasky-recent-\(UUID().uuidString)/프로젝트")
            try? fm.createDirectory(at: root.appendingPathComponent("a/b/c/d"), withIntermediateDirectories: true)
            let now = Date()
            func make(_ path: String, ago days: Double) {
                let u = root.appendingPathComponent(path)
                fm.createFile(atPath: u.path, contents: Data("x".utf8))
                try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86400)], ofItemAtPath: u.path)
            }
            make("new.txt", ago: 0.1); make("a/mid.txt", ago: 2); make("old.txt", ago: 9); make(".hidden", ago: 0); make("a/b/c/d/deep.txt", ago: 0)
            let r = RecentFiles.collect(roots: [root], now: now)
            check(r.map { $0.url.lastPathComponent } == ["new.txt", "mid.txt"] && r.last?.folder == "프로젝트/a", "서랍 최근: 7일 안·숨김·깊이 제외, 최신 순, 폴더 이름")
            try? fm.removeItem(at: root.deletingLastPathComponent())
        }
        // F27 클립보드: 고정은 칩 줄에, 검색하면 목록에도
        do {
            var a = ClipItem(kind: .text, text: "a"); a.pinned = true
            let b = ClipItem(kind: .text, text: "b")
            check(ClipWindow.listed([a, b], query: "").count == 2, "클립보드: 고정 항목도 목록에(키보드로 고르기)")
        }
        check(SnapController.isHelpChord([.control, .option]) && SnapController.isHelpChord([.control, .option, .capsLock]) && !SnapController.isHelpChord([.control, .option, .shift]) && !SnapController.isHelpChord([.control]), "창 정리 도움말: ⌃⌥만")
        // F26 메뉴 막대 제목
        do {
            var g = Glance(); g.tasks = 3; g.tasksOn = true; g.next = "2:00 치과"
            check(g.menuTitle == "3 · 2:00 치과", "메뉴 막대 제목: \(g.menuTitle)")
            var e = Glance(); e.next = "2:00 치과"
            check(e.menuTitle == "2:00 치과" && Glance().menuTitle.isEmpty, "메뉴 막대 제목: 할 일 꺼지면 일정만")
        }
        // F26 칩 내용
        do {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 13, minute: 52))!
            func at(_ h: Int, _ m: Int, day: Int = 4) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))! }
            let items = [TaskItem(id: "a", title: "장보기", date: at(9, 0), hasTime: false, isEvent: false),
                         TaskItem(id: "b", title: "책 읽기", date: nil, hasTime: false, isEvent: false),
                         TaskItem(id: "c", title: "회의", date: at(11, 0), hasTime: true, isEvent: true),
                         TaskItem(id: "d", title: "치과", date: at(14, 0), hasTime: true, isEvent: true),
                         TaskItem(id: "e", title: "저녁", date: at(19, 0), hasTime: true, isEvent: true),
                         TaskItem(id: "f", title: "내일 일정", date: at(9, 0, day: 5), hasTime: true, isEvent: true)]
            let g = Glance.make(items: items, count: 2, now: now, calendar: cal)
            check(g.tasks == 2, "칩: 개수는 오늘 할 일 계산을 그대로 쓴다")
            check(g.next == "2:00 치과", "칩: 다음 일정은 오늘 가장 가까운 것 \(g.next)")
            check(Glance.make(items: [], count: 0, now: now, calendar: cal).isEmpty, "칩: 없으면 비어 있음")
            check(Glance.make(items: [], count: 0, tasksOn: true, now: now, calendar: cal).isEmpty, "칩: 할 일 0개면 칩 없음(H2)")
            // F26 빠른 실행 후보
            let qa = QuickRun.candidates("내일 3시 치과", tasks: [], clips: [], now: now, calendar: cal)
            if case let .add(t, d, hasTime, event)? = qa.first?.kind { check(t == "치과" && hasTime && event && d != nil, "기능 찾기: 날짜 → 일정 추가 먼저") } else { check(false, "기능 찾기: 날짜 → 일정 추가 먼저 \(qa.first?.title ?? "")") }
            func ids(_ t: String) -> [String] { QuickRun.candidates(t, tasks: [], clips: [], now: now, calendar: cal).compactMap { if case let .command(id) = $0.kind { return id }; return nil } }
            check(ids("") == ["today", "board", "write", "focus", "clip", "capture", "captures", "snap", "drawer", "away", "memo", "sleep", "settings"], "기능 찾기 첫 화면: 기능 13개")
            check(ids("캡처") == ["capture.area", "capture.window", "capture.full", "captures"] && ids("창 ").count >= 21 && !ids("창 ").contains("snap"), "기능 찾기 세부 목록: 캡처 3개, 창 21개 \(ids("캡처")) \(ids("창 ").count)")
            for (old, id) in [("클립보드", "clip"), ("작업 보드", "board"), ("잠 안 자기", "sleep"), ("창 정리", "snap"), ("팻말", "away")] { check(ids(old).contains(id), "기능 찾기: 옛 이름 \(old)") }
            check(QuickRun.candidates("금요일 3시까지 보고서", tasks: [], clips: [], now: now, calendar: cal).first.map { if case let .add(_, _, _, event) = $0.kind { return !event }; return false } == true, "기능 찾기: 까지 → 할 일")
            check(QuickRun.candidates("왼쪽 반", tasks: [], clips: [], now: now, calendar: cal).first?.kind == .command("snap.leftHalf"), "기능 찾기: 왼쪽 반 → 창 정리")
            for t in ["창문 닦기", "잠옷 사기", "복사기 수리"] {   // 명령 단어가 든 할 일은 명령이 먼저 오면 안 된다
                check(QuickRun.candidates(t, tasks: [], clips: [], now: now, calendar: cal).first?.kind == .add(title: t, date: nil, hasTime: false, event: false), "기능 찾기: \(t) → 할 일 추가 먼저")
            }
            func qw(_ t: TaskItem) -> String { QuickRun.when(t, now: now, calendar: cal).text }
            check(qw(TaskItem(id: "p", title: "x", date: at(9, 0, day: 1), hasTime: true, isEvent: true)) == "지난 일정 · 3일 전", "기능 찾기: 지난 일정")
            check(qw(TaskItem(id: "p", title: "x", date: at(9, 0, day: 3), hasTime: false, isEvent: false)) == "놓친 할 일 · 어제", "기능 찾기: 놓친 할 일")
            check(qw(TaskItem(id: "p", title: "x", date: at(9, 0, day: 3), hasTime: false, isEvent: false, done: true)).hasPrefix("끝낸 할 일"), "기능 찾기: 끝낸 할 일")
            check(qw(TaskItem(id: "p", title: "x", date: at(9, 0, day: 9), hasTime: true, isEvent: true)).hasPrefix("5일 뒤 · 11/9"), "기능 찾기: 앞으로 \(qw(TaskItem(id: "p", title: "x", date: at(9, 0, day: 9), hasTime: true, isEvent: true)))")
            let qm = QuickRun.candidates("회의", tasks: items, clips: ["회의록 링크"], now: now, calendar: cal)
            check(qm.first?.kind == .task("c", isEvent: true) && qm.contains { $0.kind == .clip(0) } && qm.last?.kind == .add(title: "회의", date: nil, hasTime: false, event: false), "기능 찾기: 검색 → 할 일·클립보드, 맨 뒤 할 일 추가")
            check(Geometry.islandSize(spot: .top, expanded: false, content: 200).width > Geometry.islandSize(spot: .top, expanded: false).width, "알약: 글만큼 길어짐")
        }

        // F34 픽셀 캐릭터: 정수 배율·옛 크기 옮기기·움직임은 그림 픽셀 단위·시선
        do {
            check(Sprite.points(step: 1, backing: 2) == 48 && Sprite.points(step: 2, backing: 2) == 96 && Sprite.points(step: 3, backing: 2) == 144, "레티나 48·96·144pt")
            for b: CGFloat in [1, 2, 3] { for st in Sprite.steps {
                let dev = Sprite.points(step: st, backing: b) * b
                check(dev.truncatingRemainder(dividingBy: Sprite.art) == 0 && dev >= Sprite.art, "배율 \(b)x 단계 \(st): 화면 픽셀이 그림의 정수 배 \(dev)")
            } }
            check(Sprite.points(step: 9, backing: 2) == 144 && Sprite.points(step: 0, backing: 2) == 48, "단계는 1~3으로 묶음")
            check(Sprite.step(legacyScale: 0.8) == 2 && Sprite.step(legacyScale: 1) == 2 && Sprite.step(legacyScale: 1.3) == 3 && Sprite.step(legacyScale: 0.4) == 1, "옛 크기 0.8·1 → 보통, 1.3 → 크게")
            let p: CGFloat = 1.5
            for m in [Motion.none, .breathe, .breatheSlow, .breatheRest, .hop, .jumpTwice, .sway, .squish, .pendulum, .shake, .wave, .turn] {
                for a in Sprite.anims(m, p: p) {
                    check(a.path.hasPrefix("transform.translation"), "\(m): 늘이기·회전 없음")
                    check(a.values.allSatisfy { ($0 / p).rounded() == $0 / p }, "\(m): 그림 픽셀 단위로만 이동")
                }
            }
            check([Motion.breathe, .breatheSlow, .breatheRest].allSatisfy { Sprite.anims($0, p: p).isEmpty }, "가만히 있을 때는 들썩이지 않음")
            let bob = Situation.allCases.filter { s in Sprite.anims(Reaction.of(s).motion, p: p).contains { $0.forever && $0.path.hasSuffix(".y") } }
            check(bob.isEmpty, "끝없이 위아래로 움직이는 상황 없음: \(bob)")
            // 변환 칸이 닫히면 알린다(곰이 '파일이 가까이 옴'에 남아 떠다니던 것, 2026-12-22). 화면 밖에서 연다
            let wheel = ConvertWheel(); var closed = 0
            wheel.onClose = { closed += 1 }
            wheel.close()
            wheel.open(items: [WheelItem(title: "PDF", isFormat: true, detail: "") {}], files: [], center: CGPoint(x: -9000, y: -9000),
                       in: CGRect(x: -10000, y: -10000, width: 2000, height: 2000), onCenterDrop: {})
            wheel.close(); wheel.close()
            check(closed == 1, "변환 칸 닫힘 알림은 열렸을 때 한 번만 \(closed)")
            let wv = CGRect(x: 0, y: 0, width: 1000, height: 800)
            check(stride(from: 0.0, to: 1.0, by: 0.05).allSatisfy { r in [0, 400, 904].allSatisfy { x in let t = Walk.target(x: x, width: 96, in: wv, roll: r); return t >= 0 && t <= 904 && abs(t - x) >= 30 } }, "걷기 목표: 화면 안, 30pt 이상")
            let body = CGRect(x: 100, y: 0, width: 100, height: 100)
            check(Sprite.look(cursorX: 150, body: body) == 0 && Sprite.look(cursorX: 210, body: body) == 0, "몸 근처는 가운데")
            check(Sprite.look(cursorX: 60, body: body) == -1 && Sprite.look(cursorX: 300, body: body) == 1, "멀면 그쪽")
            check(Sprite.snap(10.3, backing: 2) == 10.5 && Sprite.snap(10.2, backing: 1) == 10, "화면 픽셀에 맞춤")
            check(Character(bundled: "bear").resolve(.idle) == .idle, "번들 곰 그림 있음")
            for name in ["bear", "cloud"] {
                let c = Character(bundled: name)
                check([Pose.idle, .blink, .lookleft, .lookright, .walk1, .walk2, .peek, .note, .jump, .happy, .sleep].allSatisfy { c.files[$0] != nil }, "\(name): 필요한 그림 다 있음")
                let w = c.head?.size.width ?? 0
                check(w >= 8 && w.truncatingRemainder(dividingBy: 2) == 0, "\(name): 알약 머리 그림 짝수 px \(w)")
            }
            check(Sprite.headCrop(body: CGRect(x: 0.2, y: 0, width: 0.6, height: 0.9), size: 96) == CGRect(x: 20, y: 10, width: 56, height: 56), "머리: 몸 위쪽 정사각형 \(Sprite.headCrop(body: CGRect(x: 0.2, y: 0, width: 0.6, height: 0.9), size: 96))")
            check(Sprite.headCrop(body: CGRect(x: 0, y: 0, width: 1, height: 1), size: 96).width == 96, "머리: 그림 밖으로 안 나감")
            check(Sprite.headPoints(cropPx: 48, slot: 26, backing: 2) == 24 && Sprite.headPoints(cropPx: 48, slot: 52, backing: 2) == 48 && Sprite.headPoints(cropPx: 48, slot: 26, backing: 1) == 26 && Sprite.headPoints(cropPx: 20, slot: 26, backing: 1) == 20, "알약 머리: 칸 안 정수 배율")
        }
        // 색 토큰 네 벌: 글 4.5:1, 테두리·점 3:1(2026-12-22)
        do {
            let v = Style.hex
            for i in 0..<4 {
                for bg in [Style.Token.win, .group, .hover] {
                    for t in [Style.Token.ink, .ink2, .accentText, .now, .done] { check(Style.contrast(v(t)[i], v(bg)[i]) >= 4.5, "글 대비 \(t) 위 \(bg) \(i)") }
                    for t in [Style.Token.ctl, .event, .ring, .on, .off] { check(Style.contrast(v(t)[i], v(bg)[i]) >= 3, "테두리·점 대비 \(t) 위 \(bg) \(i)") }
                }
                check(Style.contrast(v(.onAccent)[i], v(.accent)[i]) >= 4.5 && Style.contrast(v(.knob)[i], v(.on)[i]) >= 3, "강조 위 글·스위치 손잡이 \(i)")
            }
            check(Theme.initial(saved: nil, usedBefore: false) == .system && Theme.initial(saved: nil, usedBefore: true) == .dark
                && Theme.initial(saved: "light", usedBefore: true) == nil && Theme.initial(saved: "dark", usedBefore: false) == nil, "화면 색 처음 값: 새 사용자·쓰던 사용자·이미 고른 사용자")
        }
        // 클릭이 사라지지 않는지(2026-12-22)
        do {
            func ev(_ t: NSEvent.EventType, _ p: CGPoint, _ w: NSWindow, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            }
            _ = NSApplication.shared
            var hits = 0
            let card = CardButton(frame: CGRect(x: 0, y: 0, width: 100, height: 100)); card.onClick = { hits += 1 }
            let p = FloatingPanel(size: card.frame.size); p.keyable = true; p.contentView = card
            p.setFrameOrigin(CGPoint(x: -6000, y: -6000)); p.orderFrontRegardless()
            check(!p.isKeyWindow, "클릭 검사: 아직 키 창이 아님")
            p.sendEvent(ev(.leftMouseDown, CGPoint(x: 50, y: 50), p)); p.sendEvent(ev(.leftMouseUp, CGPoint(x: 50, y: 50), p))
            check(hits == 1, "키 창이 아니어도 첫 클릭을 듣는다")
            p.orderOut(nil)
            // 곰은 얼굴에서만 커서·클릭을 받는다
            let v = PetView(frame: CGRect(x: 0, y: 0, width: 96, height: 96)); v.character = Character(bundled: "bear"); v.peeking = true
            let r = v.hitRect
            check(r.width < 60 && r.height < 60 && r.width > 10, "곰이 듣는 곳은 얼굴 크기 \(r)")
            check(v.hitTest(CGPoint(x: r.midX, y: r.midY)) === v && v.hitTest(CGPoint(x: r.maxX + 3, y: r.midY)) == nil && v.hitTest(CGPoint(x: r.midX, y: r.maxY + 3)) == nil, "얼굴 밖은 듣지 않음")
            v.clipBelow = r.midY
            check(v.hitTest(CGPoint(x: r.midX, y: r.midY - 3)) == nil, "독에 가린 부분은 듣지 않음")
            v.setFrameSize(CGSize(width: 120, height: 120))
            check(!v.trackingAreas.isEmpty && v.trackingAreas.allSatisfy { $0.rect == v.hitRect }, "커서 감지도 얼굴만(크기가 바뀌어도)")
        }
        print(failures == 0 ? "selftest ok" : "selftest: \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
