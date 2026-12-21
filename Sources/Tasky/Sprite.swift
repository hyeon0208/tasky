import AppKit

// F34 3단계: 픽셀 캐릭터를 흐리지 않게 그리는 계산(순수 계산, 자체 검사 대상).
// 원칙: 그림 1픽셀 = 화면 픽셀 정수 개. 크기·위치·움직임 모두 그림 픽셀 단위로만 바꾼다(크기 늘이기·회전 없음).

enum Sprite {
    /// PixelLab 그림 한 변(px)
    static let art: CGFloat = 96
    /// 크기 단계: 작게 · 보통 · 크게 (레티나에서 48·96·144pt)
    static let steps = 1...3
    static let defaultStep = 2
    private static let targets: [CGFloat] = [48, 96, 144]

    /// 그림 1픽셀이 화면 픽셀 몇 개인지(1 이상 정수)
    static func multiplier(step: Int, backing: CGFloat) -> Int {
        let t = targets[min(max(step, steps.lowerBound), steps.upperBound) - 1]
        return max(1, Int((t * backing / art).rounded()))
    }

    /// 창 한 변(pt)
    static func points(step: Int, backing: CGFloat) -> CGFloat {
        art * CGFloat(multiplier(step: step, backing: backing)) / backing
    }

    /// 옛 크기 배율(0.6~1.8, 120pt 기준)에서 가장 가까운 단계. 같은 거리면 작은 쪽.
    static func step(legacyScale s: Double) -> Int {
        let pt = 120 * CGFloat(s)
        return steps.min { abs(targets[$0 - 1] - pt) < abs(targets[$1 - 1] - pt) || (abs(targets[$0 - 1] - pt) == abs(targets[$1 - 1] - pt) && $0 < $1) }!
    }

    /// 화면 픽셀에 맞춘 값
    static func snap(_ v: CGFloat, backing: CGFloat) -> CGFloat { (v * backing).rounded() / backing }

    /// 레이어 움직임 하나. discrete면 값 사이를 이어 그리지 않고 뚝뚝 바뀐다(픽셀 그림답게).
    struct Anim: Equatable {
        var path: String
        var values: [CGFloat]
        var duration: Double
        var discrete = true
        var forever = false
    }

    /// 움직임 → 그림 픽셀 단위 이동만. `p`는 그림 1픽셀의 pt 크기.
    static func anims(_ m: Motion, p: CGFloat) -> [Anim] {
        let y = "transform.translation.y", x = "transform.translation.x"
        switch m {
        // 가만히 있을 때는 움직이지 않는다(위아래 들썩임이 거슬린다는 사용자 의견, 2026-12-08). 눈 깜빡임·시선만.
        case .none, .turn, .breathe, .breatheSlow, .breatheRest: return []
        case .hop: return [Anim(path: y, values: [0, 6 * p, 0], duration: 0.35, discrete: false)]
        case .jumpTwice: return [Anim(path: y, values: [0, 10 * p, 0, 5 * p, 0], duration: 0.8, discrete: false)]
        case .sway, .wave: return [Anim(path: x, values: [0, p, 0, -p, 0], duration: 1.2)]
        case .pendulum: return [Anim(path: x, values: [-p, p], duration: 1.2, forever: true)]
        case .shake: return [Anim(path: x, values: [0, -2 * p, 2 * p, -2 * p, 2 * p, -p, p, 0], duration: 0.5)]
        case .squish: return [Anim(path: y, values: [0, -2 * p, 0], duration: 0.4)]
        case .chew: return [Anim(path: y, values: [0, -p], duration: 0.56, forever: true)]
        case .stretch: return [Anim(path: y, values: [0, p], duration: 1, forever: true)]
        case .walk: return [Anim(path: y, values: [0, p], duration: 0.3, forever: true)]
        }
    }

    /// 빼꼼 자리의 움직임: 앞발이 독에 걸쳐 있어 위로 뜨면 잘린 밑동이 보인다. 위로 가는 것은 독 뒤로 쏙 들어갔다 나오는 것으로
    static func peekAnims(_ m: Motion, p: CGFloat) -> [Anim] {
        anims(m, p: p).map { a in
            var a = a
            if a.path.hasSuffix(".y") { a.values = a.values.map { -abs($0) } }
            return a
        }
    }

    /// Dock에서 나오기: 숨음 → 귀와 눈만 → 왼쪽·오른쪽 두리번 → 다 나옴. `down`은 내려간 그림 픽셀, `at`은 시각(초)
    static let emerge: [(at: Double, down: CGFloat, gaze: (x: Int, up: Int))] =
        [(0, 32, (0, 0)), (0.08, 24, (0, 0)), (0.16, 14, (0, 0)), (0.24, 7, (0, 0)), (0.55, 7, (-2, 0)), (1.0, 7, (2, 0)), (1.45, 7, (0, 1)), (1.6, 3, (0, 1)), (1.68, 0, (0, 0))]
    /// 들어가기: 아래로 쏙
    static let hide: [(at: Double, down: CGFloat, gaze: (x: Int, up: Int))] = [(0, 3, (0, 0)), (0.07, 10, (0, 0)), (0.14, 20, (0, 0)), (0.21, 32, (0, 0))]
    /// 귀 쫑긋 두 번, 앞발 톡톡(왼·오른 두 번씩)
    static let perk: [(at: Double, variant: PeekVariant)] = [(0, .ears), (0.18, .plain), (0.3, .ears), (0.9, .plain)]
    static let tap: [(at: Double, variant: PeekVariant)] =
        [(0, .pawLeft), (0.14, .plain), (0.28, .pawLeft), (0.42, .plain), (0.7, .pawRight), (0.84, .plain), (0.98, .pawRight), (1.12, .plain)]

    /// 빼꼼 시선: 눈을 옮길 그림 픽셀(좌우 -2…2, 위 0…2). `dx`·`dy`는 얼굴에서 커서까지, `size`는 창 크기
    static func gaze(dx: CGFloat, dy: CGFloat, size: CGFloat) -> (x: Int, up: Int) {
        let ax = abs(dx) / size, x = ax < 0.35 ? 0 : ax < 2 ? 1 : 2
        let ay = dy / size
        return (dx < 0 ? -x : x, ay < 0.6 ? 0 : ay < 3 ? 1 : 2)
    }

    /// 하트 같은 효과가 뜨는 자리(여기서 자기 높이의 1.4배만큼 떠오른다). 빼꼼이면 창 위쪽이 비어 있으니 귀 바로 옆에서 작게
    static func effectFrame(peekBody b: CGRect?, size: CGFloat) -> CGRect {
        guard let b else { return CGRect(x: size * 0.7, y: size * 0.72, width: size * 0.26, height: size * 0.26) }
        let e = size * 0.16
        return CGRect(x: b.maxX * size - e * 0.6, y: b.maxY * size - e * 0.6, width: e, height: e)
    }

    /// 머리 자르기: 몸 위쪽 정사각형(비트맵 좌표, 위가 0). 한 변은 몸 너비, 짝수 픽셀, 그림 안.
    static func headCrop(body: CGRect, size: Int) -> CGRect {
        let n = CGFloat(size)
        var side = (body.width * n / 2).rounded(.down) * 2
        side = min(max(side, 8), n)
        let x = min(max(((body.midX * n) - side / 2).rounded(), 0), n - side)
        let top = min(max(((1 - body.maxY) * n).rounded(), 0), n - side)
        return CGRect(x: x, y: top, width: side, height: side)
    }

    /// 알약 칸에 넣을 머리 크기(pt): 칸 안에 들어가는 가장 큰 정수 배율. 한 배도 안 들어가면 칸 크기.
    static func headPoints(cropPx: CGFloat, slot: CGFloat, backing: CGFloat) -> CGFloat {
        let k = (slot * backing / cropPx).rounded(.down)
        return k >= 1 ? cropPx * k / backing : slot
    }

    /// 커서가 몸 가로 범위 밖으로 이만큼(몸 너비 배) 나가면 그쪽을 본다
    static let lookMargin: CGFloat = 0.25
    /// 시선: -1 왼쪽, 0 가운데, 1 오른쪽
    static func look(cursorX: CGFloat, body: CGRect) -> Int {
        let m = body.width * lookMargin
        if cursorX < body.minX - m { return -1 }
        if cursorX > body.maxX + m { return 1 }
        return 0
    }
}
