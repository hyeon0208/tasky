import AppKit

// F11 캐릭터·인터랙션. 근거: intent/F11-캐릭터-인터랙션/{intent,spec,plan,ASSETS}.md

/// 표정 그림 이름. 파일은 영어(`idle.png`) 또는 한국어(`기본.png`) 이름으로 둔다.
enum Pose: String, CaseIterable {
    case idle, blink, sleep, happy, surprised, sad, handup, mouthopen, squish, dangle, walk1, walk2, bowl, grumpy, jump
    /// F34: 커서 쪽 보기(시선), Dock 빼꼼, 메모 들기(정보 보기)
    case lookleft, lookright, peek, note
    /// F34: 잠 안 자기 켜짐(눈 번쩍, 커피잔) — 평소·빼꼼
    case awake, awakePeek = "awake-peek"

    var korean: String {
        switch self {
        case .idle: "기본"
        case .blink: "눈감음"
        case .sleep: "졸음"
        case .happy: "행복"
        case .surprised: "놀람"
        case .sad: "슬픔"
        case .handup: "인사"
        case .mouthopen: "입벌림"
        case .squish: "눌림"
        case .dangle: "대롱"
        case .walk1: "걷기"
        case .walk2: "걷기2"
        case .bowl: "명상"
        case .grumpy: "화남"
        case .jump: "점프"
        case .lookleft: "왼쪽보기"
        case .lookright: "오른쪽보기"
        case .peek: "빼꼼"
        case .note: "메모"
        case .awake: "각성"
        case .awakePeek: "각성빼꼼"
        }
    }

    /// 그림이 없을 때 찾아볼 순서. 기본이 없으면 무표정에 가까운 점프, 그다음 행복.
    var chain: [Pose] {
        let idleChain: [Pose] = [.idle, .jump, .happy]
        switch self {
        case .idle: return idleChain
        case .jump: return [.jump, .happy, .idle]
        case .lookleft, .lookright, .peek, .note, .awake: return [self, .idle]
        case .awakePeek: return [.awakePeek, .peek, .idle]
        case .walk2: return [.walk2, .walk1] + idleChain
        case .bowl: return [.bowl, .sleep] + idleChain
        case .grumpy: return [.grumpy, .sad] + idleChain
        default: return [self] + idleChain
        }
    }
}

/// 캐릭터 한 종의 그림 폴더. 처음 쓸 때 읽어 캐시한다. 하위 폴더(`원본/` 등)는 읽지 않는다.
final class Character {
    static let names: [String: String] = [
        "chick": "병아리", "capybara": "카피바라", "hamster": "햄스터", "seal": "물범", "blueshark": "파란 상어",
        "shiba": "시바", "cat": "고양이", "grayshark": "회색 상어", "bird": "새",
        "doodlebear": "낙서 곰", "longcat": "길쭉 냥이",   // F26
    ]
    static func root(_ base: URL = Paths.support) -> URL { base.appendingPathComponent("Characters") }

    /// 그림이 하나라도 있는 캐릭터 폴더 이름(정렬)
    static func available(in base: URL = Paths.support) -> [String] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root(base), includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return dirs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { !Character(folder: $0).files.isEmpty }
            .map(\.lastPathComponent).sorted()
    }

    let name: String
    private let folder: URL
    /// 있는 표정 → 파일
    let files: [Pose: URL]
    private var cache: [Pose: NSImage] = [:]

    convenience init(folder: URL) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        self.init(name: folder.lastPathComponent, folder: folder, urls: urls, prefix: "")
    }

    /// F34: 앱에 넣은 픽셀 캐릭터. 리소스 묶음의 `<이름>-<표정>.png`
    convenience init(bundled name: String) {
        let dir = Resources.bundle?.resourceURL ?? URL(fileURLWithPath: "/nonexistent")
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        self.init(name: name, folder: dir, urls: urls, prefix: name + "-")
    }

    private init(name: String, folder: URL, urls: [URL], prefix: String) {
        self.folder = folder
        self.name = name
        let byName = Dictionary(urls.filter { $0.pathExtension.lowercased() == "png" && $0.lastPathComponent.hasPrefix(prefix) }
            .map { (String($0.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping, $0) }) { a, _ in a }
        var files: [Pose: URL] = [:]
        for pose in Pose.allCases {
            if let u = byName[pose.rawValue] ?? byName[pose.korean.precomposedStringWithCanonicalMapping] { files[pose] = u }
        }
        self.files = files
        peekFiles = byName.filter { $0.key.contains("peek") }
    }
    private let peekFiles: [String: URL]
    private var peekCache: [String: NSImage] = [:]

    /// Dock 빼꼼 얼굴: 시선(좌우 -2…2, 위 0…2)·눈 감음. 그림(Assets/make-peek-gaze.py)이 없는 캐릭터는 nil
    func peekFace(awake: Bool, closed: Bool, gaze: (x: Int, up: Int), variant: PeekVariant = .plain) -> NSImage? {
        if closed, !awake { return sheet("peek-blink") }
        let name = (awake ? "awake-peek-gaze" : "peek-gaze") + variant.rawValue, key = "\(name) \(gaze.x) \(gaze.up)"
        if let i = peekCache[key] { return i }
        guard let cg = sheet(name)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let n = cg.width / 5
        guard let c = cg.cropping(to: CGRect(x: (gaze.x + 2) * n, y: gaze.up * n, width: n, height: n)) else { return nil }
        let i = NSImage(cgImage: c, size: NSSize(width: n, height: n))
        peekCache[key] = i
        return i
    }
    private func sheet(_ name: String) -> NSImage? {
        if let i = peekCache[name] { return i }
        guard let u = peekFiles[name], let i = NSImage(contentsOf: u) else { return nil }
        peekCache[name] = i
        return i
    }

    convenience init?(name: String, base: URL = Paths.support) {
        let dir = Self.root(base).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        self.init(folder: dir)
    }

    var displayName: String { Self.names[name] ?? name }

    /// 실제로 쓰일 표정(대신 규칙 적용). 그림이 하나도 맞지 않으면 nil.
    func resolve(_ pose: Pose) -> Pose? { pose.chain.first { files[$0] != nil } }

    /// 기본 그림에서 불투명한 부분(0...1 비율, 아래가 0). 빼꼼·링 위치를 몸 기준으로 잡는 데 쓴다.
    var bodyRect: CGRect { bodyRect(.idle) }
    private var bodyCache: [Pose: CGRect] = [:]
    /// F34: 표정마다 불투명한 부분(빼꼼 그림은 머리만이라 기본 그림과 다르다)
    func bodyRect(_ pose: Pose) -> CGRect {
        if let r = bodyCache[pose] { return r }
        let r = Self.opaqueRect(image(pose))
        bodyCache[pose] = r
        return r
    }
    private static func opaqueRect(_ img: NSImage?) -> CGRect {
        guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        let w = rep.pixelsWide, h = rep.pixelsHigh, step = max(1, w / 128)
        var minX = w, maxX = 0, minY = h, maxY = 0
        for y in stride(from: 0, to: h, by: step) {
            for x in stride(from: 0, to: w, by: step) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX > minX, maxY > minY else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        // 비트맵 y는 위가 0
        return CGRect(x: CGFloat(minX) / CGFloat(w), y: 1 - CGFloat(maxY + step) / CGFloat(h),
                      width: CGFloat(maxX - minX + step) / CGFloat(w), height: CGFloat(maxY - minY + step) / CGFloat(h))
    }

    /// F34 알약 바용 머리 그림: `<이름>-head.png`가 있으면 그것, 없으면 기본 그림에서 몸 위쪽 정사각형을 잘라 쓴다.
    /// 자른 크기는 짝수 픽셀이라 알약 칸(pt)에 정수 배율로 맞출 수 있다.
    lazy var head: NSImage? = {
        if let img = NSImage(contentsOf: folder.appendingPathComponent(name + "-head.png")) { return img }
        guard let cg = image(.idle)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let r = Sprite.headCrop(body: bodyRect, size: cg.width)
        return cg.cropping(to: r).map { NSImage(cgImage: $0, size: NSSize(width: r.width, height: r.height)) }
    }()

    func image(_ pose: Pose) -> NSImage? {
        guard let p = resolve(pose), let url = files[p] else { return nil }
        if let img = cache[p] { return img }
        let img = NSImage(contentsOf: url)
        cache[p] = img
        return img
    }
}

/// Dock 빼꼼 얼굴의 귀·앞발 상태(그림 이름 뒤에 붙는 말)
enum PeekVariant: String, CaseIterable { case plain = "", ears = "-ears", pawLeft = "-pawl", pawRight = "-pawr" }

/// 머리 위 효과. `Effects/<이름>.png`가 없으면 SF Symbols로 대신한다.
enum Effect: String, CaseIterable {
    case zz, dots, exclaim, question, heart, sweat, sparkle, puff, note, shock

    private var symbol: String {
        switch self {
        case .zz: "zzz"
        case .dots: "ellipsis.bubble"
        case .exclaim: "exclamationmark"
        case .question: "questionmark"
        case .heart: "heart.fill"
        case .sweat: "drop.fill"
        case .sparkle: "sparkles"
        case .puff: "cloud"
        case .note: "music.note"
        case .shock: "burst"
        }
    }

    private static var cache: [Effect: NSImage] = [:]

    /// F28 13차 C(빛 입자): 감정 색 기호 + 두 겹 은은한 빛(블룸)
    private var color: NSColor {
        switch self {
        case .heart: NSColor(red: 1, green: 0.30, blue: 0.48, alpha: 1)
        case .exclaim, .shock: NSColor(red: 1, green: 0.62, blue: 0.1, alpha: 1)
        case .sparkle, .note: NSColor(red: 1, green: 0.82, blue: 0.3, alpha: 1)
        case .question, .sweat: NSColor(red: 0.35, green: 0.72, blue: 1, alpha: 1)
        case .zz, .dots, .puff: NSColor(red: 0.62, green: 0.55, blue: 1, alpha: 1)
        }
    }

    var image: NSImage? {
        if let img = Self.cache[self] { return img }
        let file = Paths.support.appendingPathComponent("Effects/\(rawValue).png")
        if let custom = NSImage(contentsOf: file) { Self.cache[self] = custom; return custom }
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .heavy).applying(.init(paletteColors: [.white]))) else { return nil }
        let size = NSSize(width: 96, height: 96), c = color
        let img = NSImage(size: size, flipped: false) { r in
            let g = glyph.size, rect = CGRect(x: (r.width - g.width) / 2, y: (r.height - g.height) / 2, width: g.width, height: g.height)
            // 바깥 빛 두 겹(넓게·좁게), 그 위에 색 기호, 가운데 흰 심
            for (blur, alpha) in [(22.0, 0.55), (9.0, 0.9)] {
                NSGraphicsContext.saveGraphicsState()
                let sh = NSShadow(); sh.shadowBlurRadius = blur; sh.shadowColor = c.withAlphaComponent(alpha); sh.shadowOffset = .zero; sh.set()
                glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
            }
            let tinted = NSImage(size: g, flipped: false) { tr in
                glyph.draw(in: tr); c.blended(withFraction: 0.35, of: .white)?.set(); tr.fill(using: .sourceAtop); return true
            }
            tinted.draw(in: rect)
            glyph.draw(in: rect.insetBy(dx: g.width * 0.22, dy: g.height * 0.22), from: .zero, operation: .sourceOver, fraction: 0.55)
            return true
        }
        Self.cache[self] = img
        return img
    }
}

/// 펫이 놓인 상황. 바탕 상황(대기·졸기·끌기·파일 다가옴·변환 중·쉼·걷기)은 바뀔 때까지 이어지고,
/// 나머지는 잠깐 보였다가 바탕으로 돌아간다.
enum Situation: CaseIterable {
    case idle, sleepy, pet, drag, land, toss, fileNear, converting, converted
    case jobDone, jobWaiting, briefing, rest, walk, friend
}

enum Motion { case none, breathe, breatheSlow, breatheRest, hop, jumpTwice, sway, squish, pendulum, shake, chew, stretch, wave, walk, turn }

struct Reaction: Equatable {
    let pose: Pose
    let motion: Motion
    let effect: Effect?
    /// 0이면 바탕 상황(다음 상황까지 유지)
    let seconds: Double

    /// ASSETS.md 5절의 상황별 동작 표
    static func of(_ s: Situation) -> Reaction {
        switch s {
        case .idle: Reaction(pose: .idle, motion: .breathe, effect: nil, seconds: 0)
        case .sleepy: Reaction(pose: .sleep, motion: .breatheSlow, effect: nil, seconds: 0)   // 졸음 표시(zz)는 뺐다(사용자 결정 2026-12-21). 감은 눈으로만
        case .pet: Reaction(pose: .happy, motion: .sway, effect: .heart, seconds: 1.2)
        case .drag: Reaction(pose: .dangle, motion: .pendulum, effect: nil, seconds: 0)
        case .land: Reaction(pose: .squish, motion: .squish, effect: nil, seconds: 0.4)
        case .toss: Reaction(pose: .surprised, motion: .none, effect: .shock, seconds: 0.8)
        case .fileNear: Reaction(pose: .mouthopen, motion: .stretch, effect: nil, seconds: 0)
        case .converting: Reaction(pose: .mouthopen, motion: .chew, effect: nil, seconds: 0)
        case .converted: Reaction(pose: .happy, motion: .hop, effect: .sparkle, seconds: 1.2)
        case .jobDone: Reaction(pose: .jump, motion: .jumpTwice, effect: .note, seconds: 1.2)
        case .jobWaiting: Reaction(pose: .handup, motion: .sway, effect: .exclaim, seconds: 2.5)
        case .briefing: Reaction(pose: .handup, motion: .wave, effect: nil, seconds: 1.6)
        case .rest: Reaction(pose: .bowl, motion: .breatheRest, effect: nil, seconds: 0)
        case .walk: Reaction(pose: .walk1, motion: .walk, effect: nil, seconds: 0)
        case .friend: Reaction(pose: .happy, motion: .hop, effect: .heart, seconds: 1.5)
        }
    }
}

enum Interaction {
    /// 마지막 상호작용 뒤 5분이면 존다
    static func isSleepy(last: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(last) >= 300 }

    /// 던지기: 놓을 때 속도(pt/s)로 미끄러지다 마찰로 멈추는 자리. 화면 안으로 제한한다.
    static func glide(from origin: CGPoint, velocity v: CGVector, size: CGSize, in screen: CGRect) -> CGPoint {
        let travel: CGFloat = 0.25   // 감속이 끝날 때까지 간 거리 = 속도 × 0.25초
        return CGPoint(x: min(max(origin.x + v.dx * travel, screen.minX), screen.maxX - size.width),
                       y: min(max(origin.y + v.dy * travel, screen.minY), screen.maxY - size.height))
    }

    /// 펫끼리 가까움: 가운데 사이가 200pt 안
    static func near(_ a: CGRect, _ b: CGRect) -> Bool { hypot(a.midX - b.midX, a.midY - b.midY) < 200 }
}
