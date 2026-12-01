import Cocoa
import QuartzCore

// The mascot is built only from rectangles (same idea as the Codrops article), in a
// 1-unit grid where the body spans x 6...100 and the feet touch the ground at y = 84.
// Everything is drawn procedurally every frame from the current mood + elapsed time.

enum Mood: String { case idle, working, waiting, done }

struct ArmPose { var dx: CGFloat = 0; var dy: CGFloat = 0; var rot: CGFloat = 0 }
enum EyeStyle { case normal, focused, happy }

struct Pose {
    var gx: CGFloat = 0, gy: CGFloat = 0
    var bodyDX: CGFloat = 0, bodyDY: CGFloat = 0, bodyRot: CGFloat = 0, bodySY: CGFloat = 1
    var eyeDX: CGFloat = 0, eyeDY: CGFloat = 0, blink: CGFloat = 1, eyes: EyeStyle = .normal
    var lArm = ArmPose(), rArm = ArmPose()
    var legRot: [CGFloat] = [0, 0, 0, 0]
    var legSY: [CGFloat] = [1, 1, 1, 1]
    var legLift: [CGFloat] = [0, 0, 0, 0]
    var rArmHidden = false
    var rArmReach: CGFloat = 0    // extra arm length out to the right (the arm stays rooted in the body)
    var legUpperDX: CGFloat = 0
    var legHipPivot = false       // walking: legs swing from the hip (and get clipped by the ground)   // two-part legs: feet stay planted, the upper part sways with the body
}

struct Scene {
    var mood: Mood
    var t: Double          // seconds since this mood started
    var title: String
    var subtitle: String
}

// MARK: - Geometry & palette

private enum G {
    // Same proportions as the reference (Codrops article): one ~11-unit "pixel" grid.
    // Outer legs line up with the body's edges; arms are leg-width blocks on each side.
    static let body = CGRect(x: 11, y: 0, width: 85, height: 60)
    // Hands are 22x22 squares centred on the body edge: at rest half is tucked inside the
    // body (11 wide showing); when an arm moves, the whole square swings out.
    static let lArm = CGRect(x: 0, y: 22, width: 22, height: 22)
    static let rArm = CGRect(x: 85, y: 22, width: 22, height: 22)
    static let lPivot = CGPoint(x: 11, y: 33)
    static let rPivot = CGPoint(x: 96, y: 33)
    static let eyeX: [CGFloat] = [20, 76]
    static let eyeY: CGFloat = 12, eyeSize: CGFloat = 11
    static let legX: [CGFloat] = [11, 32, 64, 85]
    static let legW: CGFloat = 11, hip: CGFloat = 60, ground: CGFloat = 86
    static let bodyPivot = CGPoint(x: 53.5, y: 60)
    // vertical units visible in the bar: -21 ... 89
    static let viewTop: CGFloat = -21, viewUnits: CGFloat = 110
}

private func rgb(_ v: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

private enum C {
    static let clay = rgb(0xD97757)
    static let eye = rgb(0x2A1B16)
    static let wood = rgb(0x8A5A3B)
    static let steel = rgb(0xA7AFB8)
    static let steelDark = rgb(0x7D858F)
    static let brick = rgb(0xC9B8A6)
    static let brickNew = rgb(0xF0DCC4)
    static let pole = rgb(0xD9D4CB)
    static let gold = rgb(0xF2C14E)
    static let ink = rgb(0x1E1E1E)
    static let flagDark = rgb(0x4A4A4A)   // visible on the black Touch Bar
    static let paper = rgb(0xF4F1EA)
    static let confetti: [CGColor] = [0xD97757, 0xF2C14E, 0x6FB7E8, 0x8BD17C, 0xE86FA8, 0xF4F1EA].map(rgb)
}

// MARK: - Easing / helpers (GSAP-style)

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
private func seg(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp01((t - a) / (b - a)) }
private func power2Out(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }
private func power2InOut(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
private func power3In(_ x: Double) -> Double { x * x * x }
private func lerp(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }
private func rad(_ deg: CGFloat) -> CGFloat { deg * .pi / 180 }
private func fmod(_ a: Double, _ b: Double) -> Double { let r = a.truncatingRemainder(dividingBy: b); return r < 0 ? r + b : r }

/// Tiny deterministic RNG so particles look random but stay stable frame to frame.
private struct LCG {
    var s: UInt64
    init(_ seed: Int) { s = UInt64(truncatingIfNeeded: seed &* 2654435761 &+ 1013904223) | 1 }
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

// MARK: - Poses per mood

private func breathe(_ p: inout Pose, _ t: Double) {
    let b = sin(t * 2 * .pi / 2.8)
    p.bodySY = 1 + 0.02 * CGFloat(b)
    p.lArm.dy -= 0.7 * CGFloat(b)
    p.rArm.dy -= 0.7 * CGFloat(b)
}

private func blink(_ p: inout Pose, _ t: Double) {
    let bt = fmod(t, 3.7)
    if bt > 3.56 || (Int(t / 3.7) % 3 == 2 && bt > 3.30 && bt < 3.42) { p.blink = 0.15 }
}

/// Lean left (k < 0) or right (k > 0): eyes, body and legs move in one beat.
private func lean(_ p: inout Pose, _ k: Double) {
    let a = CGFloat(abs(k)), s: CGFloat = k < 0 ? -1 : 1
    p.eyeDX += 3 * s * a
    p.bodyRot += 3 * s * a
    p.bodyDX += 3 * s * a
    p.bodyDY -= 5 * a
    let rot: [CGFloat] = k < 0 ? [-7, -8, -8, -9] : [9, 8, 8, 7]
    let sy: [CGFloat] = k < 0 ? [0.35, 0.3, 0.2, 0.15] : [0.15, 0.2, 0.3, 0.35]
    for i in 0..<4 { p.legRot[i] += rot[i] * a; p.legSY[i] += sy[i] * a }
}

// Idle, based on the "Walking Claude" clip: look around (lean left, lean right), look down,
// a small hop, then a crouched scuttle to the right where the lowered body pushes the legs
// into the ground clip so only stubs show. Then the same on the other side, walking back.
private let walkDistance: CGFloat = 70
private let lookDuration = 3.4     // lean L, lean R, settle, look down, hop
private let walkDuration = 1.5
private let restDuration = 0.6      // short pause before looking around (walk starts at 4 s)
private let restAfterWalk = 1.8    // breathe and blink after arriving
private let idleHalf = restDuration + lookDuration + walkDuration + restAfterWalk
private let idleLoop = idleHalf * 2

private func power3InOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
private func sineOut(_ x: Double) -> Double { sin(x * .pi / 2) }
private func power1InOut(_ x: Double) -> Double { power2InOut(x) * 0.5 + x * 0.5 }

private func idlePose(_ t: Double) -> Pose {
    var p = Pose()
    let lt = fmod(t, idleLoop)
    let goingBack = lt >= idleHalf
    let u = goingBack ? lt - idleHalf : lt        // time within this half
    let dir: CGFloat = goingBack ? -1 : 1         // walking direction for this half
    let startX: CGFloat = goingBack ? walkDistance : 0
    p.gx = startX

    if u < restDuration {
        // Quiet moment: breathe and blink.
        breathe(&p, u)
        blink(&p, t)
        return p
    }
    let v = u - restDuration
    if v < lookDuration {
        // Lean left, hold; lean right, hold; settle with eyes down; hop.
        var k = 0.0
        if v < 1.0 { k = -power2Out(seg(v, 0, 0.35)) }
        else if v < 2.0 { k = lerp(-1, 1, power2InOut(seg(v, 1.0, 1.35))) }
        else { k = 1 - power2Out(seg(v, 2.0, 2.3)) }
        lean(&p, k)
        if v < 2.3 { blink(&p, t) }
        if v >= 2.3 { p.eyeDY = CGFloat(4 * power2Out(seg(v, 2.3, 2.45))) }  // look down
        if v >= 2.55 && v < 2.65 {                                           // crouch, gathering
            let c = power3In(seg(v, 2.55, 2.65))
            p.bodyDY = CGFloat(8 * c); p.lArm.dy = CGFloat(4 * c); p.rArm.dy = CGFloat(4 * c)
        } else if v >= 2.65 && v < 3.15 {                                    // the hop
            let h = v < 2.9 ? sineOut(seg(v, 2.65, 2.9)) : 1 - power3In(seg(v, 2.9, 3.15))
            p.gy = CGFloat(-14 * h)
            p.gx += dir * CGFloat(6 * seg(v, 2.65, 3.15))
        } else if v >= 3.15 {                                                // land low into the walk
            let c = power2Out(seg(v, 3.15, 3.4))
            p.gx += dir * 6
            p.bodyDY = CGFloat(9 * c); p.lArm.dy = CGFloat(-2 * c); p.rArm.dy = CGFloat(-2 * c)
            p.legHipPivot = true
            p.eyeDY = CGFloat(4 * (1 - c))
            p.eyeDX = 4 * dir * CGFloat(c)
        }
        return p
    }
    // Crouched scuttle: the body stays low, legs swing from the hip in alternating pairs.
    let w = v - lookDuration
    if w < walkDuration {
        let prog = power1InOut(seg(w, 0, walkDuration - 0.2))
        p.gx += dir * (6 + (walkDistance - 6) * CGFloat(prog))
        p.legHipPivot = true
        let phase = w / 0.26 * 2 * .pi
        let standUp = seg(w, walkDuration - 0.2, walkDuration)
        let low = 9 * (1 - power2Out(standUp))
        p.bodyDY = CGFloat(low + 1.5 * abs(sin(phase)) * (1 - standUp))
        p.eyeDX = 4 * dir
        for i in 0..<4 {
            let s = sin(phase + (i % 2 == 0 ? 0 : .pi)) * (1 - standUp)
            // Alternate pairs: one pair lifts clear of the ground while the other is planted.
            // (The legs reach below the ground while crouched, so lift from the crouch depth.)
            let up: CGFloat = s > 0.15 ? 7 : 0
            p.legLift[i] = CGFloat(low) + up
        }
        p.lArm.dy = CGFloat(-2 * (1 - standUp)); p.rArm.dy = p.lArm.dy
    } else {
        p.gx = startX + dir * walkDistance
        breathe(&p, w - walkDuration)
        blink(&p, t)
    }
    return p
}

private let hammerPeriod = 0.72
private let hammerImpact = 0.58

private func hammerAngle(_ u: Double) -> Double {
    if u < 0.34 { return lerp(95, -35, power2Out(u / 0.34)) }               // wind up
    if u < 0.48 { return -35 - 5 * sin(.pi * (u - 0.34) / 0.14) }           // anticipation
    if u < hammerImpact { return lerp(-35, 95, power3In((u - 0.48) / 0.10)) } // strike
    return 95 - 10 * sin(.pi * (u - hammerImpact) / (hammerPeriod - hammerImpact)) // rebound
}

private func workingPose(_ t: Double) -> Pose {
    var p = Pose()
    let u = fmod(t, hammerPeriod)
    let ang = hammerAngle(u)
    p.rArm.rot = CGFloat(ang)
    p.bodyRot = CGFloat((ang - 30) / 65 * 2.5)
    p.bodyDX = CGFloat((ang - 30) / 65 * 1.5)
    if u >= hammerImpact {
        let k = 1 - (u - hammerImpact) / (hammerPeriod - hammerImpact)
        p.bodySY = 1 - 0.05 * CGFloat(k)
        p.lArm.dy = 2 * CGFloat(k)
    }
    p.eyes = .normal                 // eyes fully open while working
    p.eyeDX = 3
    p.rArmReach = 11                 // hammer arm is longer: reaches a full square out of the body
    for i in 0..<4 { p.legRot[i] = p.bodyRot * 0.8 }
    return p
}

private func waitingPose(_ t: Double) -> Pose {
    var p = Pose()
    breathe(&p, t)
    blink(&p, t)
    p.eyeDY = -2
    // Shrug: both hands fully out (whole 22x22 squares, touching the body). They pop up with
    // the shoulders, hang there a beat, then drop with a little overshoot bounce and rest.
    let u = fmod(t, 1.6)
    var lift = 0.0                                   // + = up
    if u < 0.14 { lift = power2Out(u / 0.14) }                                    // quick pop up
    else if u < 0.55 { lift = 1 }                                                 // hold the shrug
    else if u < 0.68 { lift = lerp(1, -0.45, power3In(seg(u, 0.55, 0.68))) }      // drop
    else if u < 0.84 { lift = lerp(-0.45, 0.15, power2Out(seg(u, 0.68, 0.84))) }  // bounce back up
    else if u < 0.96 { lift = lerp(0.15, 0, power2InOut(seg(u, 0.84, 0.96))) }    // settle
    p.lArm.dx = -11
    p.rArm.dx = 11
    let handsLower: CGFloat = 9                      // whole shrug sits lower on the body
    p.lArm.dy += handsLower - CGFloat(8 * lift)
    p.rArm.dy += handsLower - CGFloat(8 * lift)
    p.bodyDY -= CGFloat(3 * max(0, lift))            // shoulders come up with the hands
    p.eyeDY -= CGFloat(1 * max(0, lift))
    return p
}

private let celebrateDuration = 3.0   // three full stomp cycles (24 frames x 125 ms)
private let stompFrame = 0.125

private func stompPose(_ f: Int) -> Pose {
    var p = Pose()
    p.eyes = .happy
    let m: CGFloat = f >= 4 ? -1 : 1     // frames 4...7 mirror 0...3
    switch f % 4 {
    case 0:
        p.bodyRot = -6 * m; p.bodyDX = -3 * m
        if m > 0 { p.lArm.rot = 70; p.rArm.rot = 10; p.legLift = [0, 0, 6, 6] }
        else { p.rArm.rot = -70; p.lArm.rot = -10; p.legLift = [6, 6, 0, 0] }
    case 1:
        p.gy = -11; p.bodySY = 1.04; p.lArm.rot = 78; p.rArm.rot = -78
    case 2:
        p.gy = -4; p.lArm.rot = 50; p.rArm.rot = -50
    default:
        p.bodySY = 0.92; p.lArm.rot = 20; p.rArm.rot = -20
    }
    return p
}

// Flag waver, matched to the reference clip: the pole always stays vertical and the flag is
// a sequence of drawn poses (edge-on, streaming right, streaming left, up-left), one per
// 80 ms. The hand pulls against the flag, the body sways opposite to it (feet planted), and
// the low left hand drops when the body shifts left. The first three poses (the flag rising)
// play once, then the loop repeats.
private let flagFrame = 0.08
private enum FlagShape { case limp, half, edge, right, left, leftHigh }
private struct FlagKey { let shape: FlagShape; let sway: CGFloat; let hand: CGFloat; let lhand: CGFloat }
private let flagRise: [FlagKey] = [
    FlagKey(shape: .limp, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .half, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .edge, sway: -2, hand: -1, lhand: 0),
]
private let flagLoop: [FlagKey] = [
    FlagKey(shape: .right, sway: -5, hand: -3, lhand: 4),
    FlagKey(shape: .right, sway: -5, hand: -4, lhand: 4),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
    FlagKey(shape: .left, sway: 4, hand: 3, lhand: 0),
    FlagKey(shape: .left, sway: 4, hand: 4, lhand: 0),
    FlagKey(shape: .leftHigh, sway: 4, hand: 5, lhand: 0),
    FlagKey(shape: .leftHigh, sway: 0, hand: 5, lhand: 0),
    FlagKey(shape: .edge, sway: 0, hand: 0, lhand: 0),
]

private func flagKey(_ tf: Double) -> FlagKey {
    let step = Int(tf / flagFrame)
    return step < flagRise.count ? flagRise[step] : flagLoop[(step - flagRise.count) % flagLoop.count]
}

private func flagPose(_ tf: Double) -> Pose {
    var p = Pose()
    let k = flagKey(tf)
    p.eyes = .happy
    p.rArmHidden = true
    p.bodyDX = k.sway
    p.legUpperDX = k.sway
    p.lArm.dx = -11                            // left hand fully out: the whole 22x22 square
    p.lArm.dy = 10 + k.lhand
    return p
}

/// Flag cells for a pose as (column, row): column 0 is the pole, negative is left;
/// row 0 is level with the top of the pole and rows grow downwards. Outlines traced from
/// the reference clip (cells are ~0.4 of a leg wide, the flag ~11 cells across).
private func flagCells(_ shape: FlagShape) -> [(Int, Int)] {
    var cells: [(Int, Int)] = []
    func column(_ c: Int, _ top: Int, _ bottom: Int, ragged: Bool = false) {
        guard bottom >= top else { return }
        for r in top...bottom where !(ragged && (r - top) % 2 == 1) { cells.append((c, r)) }
    }
    switch shape {
    case .limp:                                    // hanging down the pole
        column(1, 0, 4)
        column(2, 1, 5, ragged: true)
    case .half:                                    // lifting out to the right, still drooping
        for c in 1...5 { column(c, c / 2, c / 2 + 3, ragged: c == 5) }
    case .edge:                                    // turning through: a stub left, bulk right
        column(-1, 0, 3)
        for c in 1...4 { column(c, c / 3, 5 - c / 2, ragged: c == 4) }
    case .right:                                   // streaming right, sloping down to the tip
        for c in 1...7 { let top = max(0, (c - 2) / 2); column(c, top, top + 3, ragged: c == 7) }
    case .left:                                    // streaming left, the far end curling down
        for c in 1...6 {
            let top = c <= 4 ? 0 : c - 4
            let bottom = c <= 3 ? 3 : c
            column(-c, top, bottom, ragged: c == 6)
        }
    case .leftHigh:                                // whipped up-left, far end flicked up a row
        for c in 1...7 {
            let top = c >= 4 ? -1 : 0
            let bottom = c <= 3 ? 4 : 3
            column(-c, top, bottom, ragged: c == 7)
        }
    }
    return cells
}

/// How far up the view reaches: zooms out for the flag so the pole fits in the 30 pt bar.
private func viewTop(_ sc: Scene) -> CGFloat {
    guard sc.mood == .done, Renderer.character == .claude else { return G.viewTop }
    let celebrateTop: CGFloat = -80     // room for the reaching hand and the confetti
    if sc.t <= celebrateDuration { return celebrateTop }
    return CGFloat(lerp(Double(celebrateTop), -38, power2InOut(seg(sc.t - celebrateDuration, 0, 0.35))))
}

// MARK: - Renderer

enum Renderer {
    /// Draws the scene into `bounds` of a flipped view.
    static func draw(_ c: CGContext, bounds: CGRect, scene: Scene, compact: Bool) {
        let s0 = bounds.height / G.viewUnits
        let top = viewTop(scene)
        let s = bounds.height / (G.ground + 3 - top)
        let keepCentre = G.body.midX * (s0 - s)     // zooming keeps the mascot centred where it was
        let x0: CGFloat = (compact ? bounds.minX + 2 + 10 * s0 : bounds.minX + 8 + 22 * s0) + keepCentre

        if !compact {
            drawText(scene, x: bounds.minX + 8 + 22 * s0 + stageUnits * s0 + 10, maxX: bounds.maxX - 6, bounds: bounds)
        }

        c.saveGState()
        c.clip(to: bounds)
        c.translateBy(x: x0, y: bounds.minY - top * s)
        c.scaleBy(x: s, y: s)
        drawStage(c, scene, compact: compact)
        c.restoreGState()
    }

    /// Which character to draw: .phoenix (pixel phoenix) or .claude (the original mascot).
    static var character: MascotCharacter = .phoenix

    private static func drawStage(_ c: CGContext, _ sc: Scene, compact: Bool) {
        if character == .phoenix { drawPhoenixStage(c, sc, compact: compact); return }
        if character == .mysyarikat { drawMySyarikatStage(c, sc, compact: compact); return }
        let t = sc.t
        switch sc.mood {
        case .idle:
            var p = idlePose(t)
            if compact { p.gx = 0 }
            drawMascot(c, p)

        case .waiting:
            let p = waitingPose(t)
            drawMascot(c, p)
            drawBubble(c, t)

        case .working:
            if !compact { drawWall(c, t) }
            drawMascot(c, workingPose(t), prop: drawHammer)
            drawSparks(c, t)

        case .done:
            drawConfetti(c, t)      // behind the mascot
            if t < celebrateDuration {
                drawStompSprite(c, Int(t / stompFrame) % 8)
            } else {
                let tf = t - celebrateDuration
                drawMascot(c, flagPose(tf), bodyProp: { c in drawFlag(c, tf) })
            }
        }
    }

    // MARK: Mascot

    private static func applyArm(_ c: CGContext, _ a: ArmPose, pivot: CGPoint) {
        c.translateBy(x: a.dx, y: a.dy)
        c.translateBy(x: pivot.x, y: pivot.y)
        c.rotate(by: rad(a.rot))
        c.translateBy(x: -pivot.x, y: -pivot.y)
    }

    private static func applyBody(_ c: CGContext, _ p: Pose) {
        c.translateBy(x: p.bodyDX, y: p.bodyDY)
        c.translateBy(x: G.bodyPivot.x, y: G.bodyPivot.y)
        c.rotate(by: rad(p.bodyRot))
        c.scaleBy(x: 1, y: p.bodySY)
        c.translateBy(x: -G.bodyPivot.x, y: -G.bodyPivot.y)
    }

    static func drawMascot(_ c: CGContext, _ p: Pose, prop: ((CGContext) -> Void)? = nil,
                           bodyProp: ((CGContext) -> Void)? = nil) {
        c.saveGState()
        c.translateBy(x: p.gx, y: p.gy)

        // Legs pivot at the feet and are clipped at the ground so stretching never pokes through.
        c.saveGState()
        c.clip(to: CGRect(x: -60, y: -80, width: 300, height: 80 + G.ground))
        c.setFillColor(C.clay)
        for i in 0..<4 {
            c.saveGState()
            if p.legHipPivot {
                c.translateBy(x: G.legX[i] + G.legW / 2, y: G.hip + p.bodyDY)
                c.rotate(by: rad(p.legRot[i]))
                let len = G.ground - G.hip - p.legLift[i]
                c.fill(CGRect(x: -G.legW / 2, y: -6, width: G.legW, height: len + 6))
                c.restoreGState()
                continue
            }
            c.translateBy(x: G.legX[i] + G.legW / 2, y: G.ground)
            c.rotate(by: rad(p.legRot[i]))
            c.scaleBy(x: 1, y: p.legSY[i])
            let full = G.ground - G.hip + 6
            if p.legUpperDX != 0 {
                let foot: CGFloat = 9
                c.fill(CGRect(x: -G.legW / 2, y: -foot, width: G.legW, height: foot))
                c.fill(CGRect(x: -G.legW / 2 + p.legUpperDX, y: -full, width: G.legW, height: full - foot + 0.5))
            } else {
                c.fill(CGRect(x: -G.legW / 2, y: -full, width: G.legW, height: full - p.legLift[i]))
            }
            c.restoreGState()
        }
        c.restoreGState()

        c.saveGState()
        applyBody(c, p)
        c.setFillColor(C.clay)
        var arms = [(p.lArm, G.lArm, G.lPivot)]
        if !p.rArmHidden {
            var r = G.rArm; r.size.width += p.rArmReach
            arms.append((p.rArm, r, G.rPivot))
        }
        for (arm, rect, pivot) in arms {
            c.saveGState(); applyArm(c, arm, pivot: pivot); c.fill(rect); c.restoreGState()
        }
        c.fill(G.body)
        drawEyes(c, p)
        bodyProp?(c)
        if let prop {
            c.saveGState(); applyArm(c, p.rArm, pivot: G.rPivot); prop(c); c.restoreGState()
        }
        c.restoreGState()
        c.restoreGState()
    }

    private static func drawEyes(_ c: CGContext, _ p: Pose) {
        c.setFillColor(C.eye)
        c.setStrokeColor(C.eye)
        for ex in G.eyeX {
            let x = ex + p.eyeDX, y = G.eyeY + p.eyeDY
            switch p.eyes {
            case .normal:
                let h = G.eyeSize * p.blink
                c.fill(CGRect(x: x, y: y + (G.eyeSize - h) / 2, width: G.eyeSize, height: h))
            case .focused:
                c.fill(CGRect(x: x, y: y + 3, width: G.eyeSize, height: 6))
            case .happy:
                // Pixel ^ made of 6-unit blocks: a bar with a block under each end.
                // Nudged slightly towards the middle of the face.
                // Centred 22 units either side of the middle of the face.
                let cx = (ex < G.body.midX ? G.body.midX - 24 : G.body.midX + 24) + p.eyeDX
                let topGap: CGFloat = 8.5
                let hy = G.body.minY + topGap + p.eyeDY
                c.fill(CGRect(x: cx - 6, y: hy, width: 12, height: 6))
                c.fill(CGRect(x: cx - 12, y: hy + 6, width: 6, height: 6))
                c.fill(CGRect(x: cx + 6, y: hy + 6, width: 6, height: 6))
            }
        }
    }

    // MARK: Props (drawn in right-arm space; hand is around x 98...116, y 26...42)

    private static func drawHammer(_ c: CGContext) {
        // Drawn for the long (reaching) arm: the hand end is at x 107...118.
        c.setFillColor(C.wood)
        c.fill(CGRect(x: 110, y: 4, width: 5, height: 30))
        c.setFillColor(C.steel)
        c.fill(CGRect(x: 101, y: -4, width: 23, height: 11))
        c.setFillColor(C.steelDark)
        c.fill(CGRect(x: 119, y: -4, width: 5, height: 11))
        // The whole arm is drawn again on top, from inside the body to the hand, so it stays
        // joined to the body however far it swings (no gap at the shoulder).
        c.setFillColor(C.clay)
        c.fill(CGRect(x: G.rArm.minX, y: G.rArm.minY, width: G.rArm.width + 11, height: G.rArm.height))
    }

    /// Drawn in body space: raised hand on the body's top-right corner, a vertical pole, and
    /// the flag as 5-unit checker cells (white and grey, since the Touch Bar is black).
    private static func drawFlag(_ c: CGContext, _ tf: Double) {
        let k = flagKey(tf)
        let g: CGFloat = 6.5                     // big flag cells, fewer of them
        // Hand sticks out of the body's right side at arm height, gripping the pole.
        let handTop: CGFloat = G.rArm.minY
        let hx = G.rArm.minX + k.hand
        c.setFillColor(C.clay)
        c.fill(CGRect(x: hx, y: handTop, width: G.rArm.width, height: G.rArm.height))

        // When the flag whips up-left, the top of the pole kicks one cell out to the right of
        // the part in the hand, leaving a step in the pole (as in the reference).
        let poleX = hx + 15
        let topShift: CGFloat = k.shape == .leftHigh ? g : 0
        let poleTopY: CGFloat = handTop - 7 * g
        for (col, row) in flagCells(k.shape) {
            c.setFillColor((row + col) % 2 == 0 ? C.paper : C.flagDark)
            c.fill(CGRect(x: poleX + topShift + CGFloat(col) * g, y: poleTopY + CGFloat(row) * g,
                          width: g, height: g))
        }
        c.setFillColor(rgb(0xFFFFFF))   // white pole
        var y = poleTopY
        while y < handTop {
            let lower = y >= handTop - 3 * g
            c.fill(CGRect(x: lower ? poleX : poleX + topShift, y: y, width: g, height: g + 0.3))
            y += g
        }
    }

    // MARK: World effects

    private static func drawWall(_ c: CGContext, _ t: Double) {
        // A brick lands every second hammer strike; the wall resets after 16 bricks.
        let strikes = t < hammerImpact ? 0 : Int((t - hammerImpact) / hammerPeriod) + 1
        let n = (strikes / 2) % 17
        for i in 0..<n {
            let row = i / 4, col = i % 4
            var y = G.ground - CGFloat(row + 1) * 8 + 1
            let x = 135 + CGFloat(col) * 13 + (row % 2 == 1 ? 6 : 0)
            var color = C.brick
            if i == n - 1 {
                let landed = hammerImpact + Double(2 * n - 1) * hammerPeriod
                let k = clamp01((t - landed) / 0.16)
                y -= CGFloat(14 * (1 - k) * (1 - k))
                if t - landed < 0.5 { color = C.brickNew }
            }
            c.setFillColor(color)
            c.fill(CGRect(x: x, y: y, width: 12, height: 7))
        }
    }

    private static func drawSparks(_ c: CGContext, _ t: Double) {
        guard t >= hammerImpact else { return }
        let k = Int((t - hammerImpact) / hammerPeriod)
        let age = t - (hammerImpact + Double(k) * hammerPeriod)
        guard age < 0.26 else { return }
        var rng = LCG(k)
        for i in 0..<6 {
            let ang = -Double.pi * (0.15 + 0.7 * rng.next())
            let v = 90 + 80 * rng.next()
            let x = 133 + cos(ang) * v * age
            let y = 52 + sin(ang) * v * age + 260 * age * age
            c.setFillColor(i % 2 == 0 ? C.gold : C.paper)
            let sz: CGFloat = age < 0.15 ? 4 : 3
            c.fill(CGRect(x: (x / 2).rounded() * 2, y: (y / 2).rounded() * 2, width: sz, height: sz))
        }
    }

    // MARK: Celebration (sprite frames measured from the reference clip)

    /// One stomp frame. Drawn on the reference's pixel grid: P = one leg width, x in pixels
    /// from the body's left edge, y in pixels up from the ground. Frames: 0 squat, 1-3 reach
    /// up-right (the tilt is drawn as half-pixel steps, not a rotation), 4 squat, 5-7 mirrored.
    private static func drawStompSprite(_ c: CGContext, _ frame: Int) {
        let P: CGFloat = G.legW
        let mirrored = frame >= 5
        let f = frame >= 4 ? frame - 4 : frame
        func px(_ x: CGFloat) -> CGFloat { mirrored ? 8 - x : x }
        // Pieces are collected and filled as one shape, so touching columns have no seams.
        var rects: [CGRect] = []
        func cell(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            let a = px(x0), b = px(x1)
            rects.append(CGRect(x: G.body.minX + min(a, b) * P, y: G.ground - y1 * P,
                                width: abs(b - a) * P, height: (y1 - y0) * P))
        }
        var eyes: [(CGFloat, CGFloat)] = []
        if f == 0 {
            // Squat: low body, both hands straight out as full squares, stubby legs.
            for lx in [0, 2, 5, 7] as [CGFloat] { cell(lx, 0, lx + 1, 1.5) }
            cell(0, 1, 8, 6.75)
            cell(-2, 1.75, 0, 3.75)
            cell(8, 1.75, 10, 3.75)
            eyes = [(0.9, 3.75), (5.9, 3.75)]
        } else {
            let reachHigh = f == 2
            let lift: CGFloat = f == 3 ? 0.3 : (f == 2 ? 0.3 : 0)   // stomp: far legs leave the ground
            let drop: CGFloat = reachHigh ? -0.25 : 0
            // Legs: near pair planted, far pair (under the raised hand) a little shorter.
            cell(0, 0, 1, 2.6); cell(2, 0, 3, 2.6)
            cell(5, lift, 6, 3.1); cell(7, lift, 8, 3.1)
            // Body columns step up towards the raised hand.
            cell(0, 2.33 + drop, 2, 8.5 + drop)
            cell(2, 2.33 + drop, 4, 9.0 + drop)
            cell(4, 2.8 + drop, 8, 9.5 + drop)
            // Raised hand: a tall block on the top corner; angled further out when reaching high.
            if reachHigh {
                cell(7.5, 8.2, 8, 9.6)
                cell(7.9, 8.25, 9.5, 10.45)
                cell(8, 7.9, 9.0, 8.3)
                cell(8, 7.6, 8.5, 7.95)
            } else {
                cell(7.75, 7.5, 9.75, 10.4)
            }
            // Other hand sticks straight out (lower on the high reach).
            if reachHigh { cell(-2, 2.9, 0, 4.9) } else { cell(-2, 4.25, 0, 6.3) }
            eyes = [(0.9, 6.45 + drop), (6.0, 7.5 + drop)]
        }
        c.setFillColor(C.clay)
        c.beginPath(); c.addRects(rects); c.fillPath()
        rects.removeAll()
        for (ex, ey) in eyes { cell(ex, ey, ex + 1, ey + 1) }
        c.setFillColor(C.eye)
        c.beginPath(); c.addRects(rects); c.fillPath()
    }

    /// Confetti burst sprite, transcribed from the reference's 8 frames. Each frame is a fixed
    /// scatter of 12 px squares (pairs make the bars and diagonals) in a 235 px cell: a tight
    /// cluster that spreads, drifts down and thins out to one dot. The whole cell moves through
    /// the air with the article's particleYOffsets. 0 = orange, 1 = pink, 2 = blue.
    private static let burstY: [CGFloat] = [-65, -72, -76, -70, -58, -42, -22, 0]
    private static let burstFrames: [[(CGFloat, CGFloat, Int)]] = [
        [(43, 39, 0), (55, 39, 0), (103, 44, 1), (91, 56, 1), (18, 72, 2), (18, 84, 2),
         (56, 72, 1), (56, 84, 1), (103, 86, 0), (91, 98, 0), (30, 109, 2), (42, 121, 2),
         (113, 119, 2), (101, 131, 2)],
        [(67, 20, 0), (79, 20, 0), (135, 20, 1), (147, 20, 1), (67, 46, 1), (79, 58, 1),
         (19, 51, 2), (31, 63, 2), (114, 85, 0), (126, 85, 0), (54, 109, 2), (66, 109, 2),
         (149, 121, 2), (161, 133, 2)],
        [(81, 21, 0), (69, 33, 0), (149, 32, 1), (161, 44, 1), (69, 65, 1), (81, 65, 1),
         (12, 78, 2), (24, 78, 2), (116, 86, 0), (128, 98, 0), (55, 109, 2), (43, 121, 2),
         (163, 127, 2), (163, 139, 2)],
        [(73, 26, 0), (73, 38, 0), (204, 34, 1), (204, 46, 1), (67, 66, 1), (55, 78, 1),
         (17, 92, 2), (140, 92, 0), (152, 92, 0), (37, 119, 2), (37, 131, 2),
         (198, 136, 2), (186, 148, 2)],
        [(70, 56, 0), (82, 68, 0), (204, 88, 1), (70, 109, 1), (17, 120, 2), (157, 127, 0),
         (32, 154, 2), (198, 172, 2), (186, 184, 2)],
        [(59, 99, 0), (189, 127, 1), (17, 193, 2), (177, 222, 2)],
        [(17, 149, 0), (147, 176, 1)],
        [(17, 203, 1)],
    ]
    private static let confettiColors: [CGColor] = [rgb(0xD97757), rgb(0xC46686), rgb(0x6A9BCC)]

    private static func drawConfetti(_ c: CGContext, _ t: Double) {
        // Burst 1 fires one frame in, when the right hand is up; burst 2 (mirrored, from the
        // left) fires six frames in, at the opposite stomp. Each repeats every 8 frames.
        let cycle = 8 * stompFrame
        let k: CGFloat = 0.42                      // reference px -> mascot units (square ~ half a leg)
        let cellW = 235 * k
        let sq = 12 * k
        for (delay, mirrored) in [(stompFrame, false), (6 * stompFrame, true)] {
            guard t >= delay else { continue }
            let n = floor((t - delay) / cycle)
            let start = delay + n * cycle
            guard start < celebrateDuration else { continue }
            let frame = Int((t - start) / stompFrame)
            guard frame < 8 else { continue }
            let cellX = mirrored ? G.body.midX + 15 - cellW : G.body.midX - 15
            let cellY: CGFloat = -40 + burstY[frame] * 0.6
            for (x, y, col) in burstFrames[frame] {
                let lx = mirrored ? cellW - x * k - sq : x * k      // scale(-1, 1) for burst 2
                c.setFillColor(confettiColors[col])
                c.fill(CGRect(x: cellX + lx, y: cellY + y * k, width: sq, height: sq))
            }
        }
    }

    /// Pixel "?" in the mascot's orange, synced to the shrug: it pops up and tips over as the
    /// hands go up, wobbles while the shrug is held, and lands with a little bounce.
    private static let questionGlyph = [
        ".###.",
        "#...#",
        "....#",
        "..##.",
        "..#..",
        ".....",
        "..#..",
    ]
    private static func drawBubble(_ c: CGContext, _ t: Double) {
        let u = fmod(t, 1.6)
        var hop = 0.0, tilt = 0.0
        if u < 0.16 { hop = sin(u / 0.16 * .pi / 2) }                                  // pop up
        else if u < 0.55 { hop = 1; tilt = 12 * sin((u - 0.16) / 0.39 * 2 * .pi) }    // wobble
        else if u < 0.7 { hop = 1 - power3In(seg(u, 0.55, 0.7)) * 1.25 }               // drop
        else if u < 0.86 { hop = lerp(-0.25, 0, power2Out(seg(u, 0.7, 0.86))) }       // bounce
        let px: CGFloat = 4
        let w = px * 5, h = px * 7
        let origin = CGPoint(x: 114, y: -12 - CGFloat(hop) * 5)
        c.saveGState()
        c.translateBy(x: origin.x + w / 2, y: origin.y + h)          // tip from the bottom dot
        c.rotate(by: rad(CGFloat(tilt)))
        c.translateBy(x: -w / 2, y: -h)
        c.setFillColor(C.clay)
        var rects: [CGRect] = []
        for (r, row) in questionGlyph.enumerated() {
            for (col, ch) in row.enumerated() where ch == "#" {
                rects.append(CGRect(x: CGFloat(col) * px, y: CGFloat(r) * px, width: px, height: px))
            }
        }
        c.beginPath(); c.addRects(rects); c.fillPath()
        c.restoreGState()
    }

    // MARK: Text

    static var workingTitleWidth: CGFloat = 82

    private static func drawText(_ sc: Scene, x: CGFloat, maxX: CGFloat, bounds: CGRect) {
        let title = NSAttributedString(string: sc.title, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let sub = NSAttributedString(string: sc.subtitle, attributes: [
            .paragraphStyle: para,
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(white: 1, alpha: 0.6),
        ])
        let th = title.size().height
        let y = bounds.midY - th / 2
        title.draw(at: NSPoint(x: x, y: y))
        // While working, the subtitle sits after a fixed column (wide enough for the longest
        // spinner verb plus "..."), so it doesn't jump as the words and dots change.
        let titleCol = sc.mood == .working ? workingTitleWidth : title.size().width
        let subX = x + titleCol + 10
        sub.draw(with: NSRect(x: subX, y: y + (th - sub.size().height) / 2 + 0.5, width: max(0, maxX - subX), height: sub.size().height),
                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

// MARK: - Phoenix character
//
// A pixel phoenix. Body, legs and wings come from small sprite grids (one character = one
// pixel); the flaming tail, fire breath, fireball and ash are drawn procedurally. It faces
// right with its feet on the ground line. Each mood picks a pose plus the effects around it:
//   idle    perch, doze off (zzz), wake, fly low across the bar, land; then back again
//   working draw breath, then breathe fire to the right
//   waiting hop and flap with a flashing "!"
//   done    burst into flame, fall to ash, explode and rise again (rebirth), then land proudly

enum MascotCharacter { case phoenix, mysyarikat, claude }

private enum PX {
    static let P: CGFloat = 6.5                      // units per pixel
    static let cols: CGFloat = 22, rows: CGFloat = 14
    static let ox: CGFloat = 16                      // sprite column 0 (the tail reaches ~4 columns further left)
    static let oy: CGFloat = G.ground - rows * P     // sprite top, so the feet touch the ground
    static let eye = (col: 17, row: 4)
    static let palette: [Character: CGColor] = [
        "R": rgb(0xE8432E),   // red plumage
        "D": rgb(0xB0281C),   // dark red shading
        "O": rgb(0xF5862A),   // orange
        "Y": rgb(0xFFC93C),   // yellow flame
        "W": rgb(0xFFF1C9),   // white-hot
        "K": rgb(0xF2B233),   // beak and legs
        "a": rgb(0x4E4741),   // ash
        "b": rgb(0x766D65),
        "c": rgb(0x9C9188),
    ]
    static func col(_ ch: Character) -> CGColor { palette[ch]! }

    static let body: [String] = [
        "..........Y..Y",
        "...........OO.O",
        ".............OOOO",
        "..............RRRRR",
        ".............RRRRRRKK",
        ".............RRRRRRK",
        "..............RRRR",
        ".............RRRR",
        "..........RRRRRRR",
        "........DRRRRRRRR",
        ".......DDRRRRRRR",
        "........DDRRRRR",
    ]
    static let legs: [(Int, String)] = [(12, "..........K..K"), (13, "..........KK.KK")]

    enum Wing: Int { case fold, up, mid, down }
    static let wings: [[(Int, String)]] = [
        // fold
        [(8, "...........OOOO"), (9, "..........OYYYO"), (10, ".........OOYOO"), (11, "........OYO")],
        // up
        [(1, ".......Y"), (2, "......YO..Y"), (3, ".......OO.O"), (4, "........OOYO"), (5, ".........OYOO"),
         (6, "..........OYOO"), (7, "...........OOOO"), (8, "............OOO")],
        // mid
        [(6, "....Y.Y"), (7, "....YOOOOO"), (8, ".....OYYOOOOOO"), (9, ".......OOOOOO")],
        // down
        [(9, "...........OOOO"), (10, "..........OYYOO"), (11, "........OOYOO"), (12, ".......OYOY"), (13, "......Y.Y")],
    ]
    static let flap: [Wing] = [.up, .mid, .down, .mid]

    /// Top filled row of the body in each column (for flames licking over it).
    static let bodyTop: [Int: Int] = {
        var m: [Int: Int] = [:]
        for (r, line) in body.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." && m[c] == nil { m[c] = r }
        }
        return m
    }()
}

/// Pixels collected per colour and filled in one go (no seams between touching pixels).
private struct Cells {
    var palette: [Character: CGColor] = PX.palette
    var byColor: [Character: [CGRect]] = [:]
    mutating func add(_ col: Double, _ row: Double, _ ch: Character, size: Double = 1) {
        let P = Double(PX.P)
        byColor[ch, default: []].append(CGRect(x: col * P, y: row * P, width: size * P + 0.2, height: size * P + 0.2))
    }
    mutating func grid(_ rows: [(Int, String)]) {
        for (r, line) in rows {
            for (i, ch) in line.enumerated() where ch != "." { add(Double(i), Double(r), ch) }
        }
    }
    func fill(_ c: CGContext) {
        for ch in byColor.keys.sorted() {
            guard let col = palette[ch], let rects = byColor[ch] else { continue }
            c.setFillColor(col); c.beginPath(); c.addRects(rects); c.fillPath()
        }
    }
}

private enum PEyes { case open, closed, happy }

private struct PhoenixPose {
    var gx: CGFloat = 0, gy: CGFloat = 0
    var facing: CGFloat = 1                // 1 = right, -1 = left
    var wing: PX.Wing = .fold
    var legs = true
    var eyes: PEyes = .open
    var squash: CGFloat = 1                // vertical squash from the feet (breathing, landing)
    var scale: CGFloat = 1                 // whole-bird scale from the feet (rebirth)
    var flame: Double = 1                  // tail fire intensity
    var engulf: Double = 0                 // flames covering the body (rebirth)
    var hidden = false
}

private func flapWing(_ t: Double, _ frame: Double) -> PX.Wing { PX.flap[Int(max(0, t) / frame) % PX.flap.count] }
private func isBlink(_ t: Double) -> Bool { fmod(t, 3.3) > 3.15 }

// MARK: Idle: perch, doze, wake, fly across, land (then the same back the other way)

private let pRest = 2.6, pSleep = 4.2, pWake = 0.6, pFly = 1.9, pLand = 0.8
private let pHalf = pRest + pSleep + pWake + pFly + pLand
private let pTravel: CGFloat = 78

/// The pose, plus how long it has been asleep (for the zzz), if it is.
private func phoenixIdle(_ t: Double) -> (PhoenixPose, Double?) {
    var p = PhoenixPose()
    let lt = fmod(t, pHalf * 2)
    let back = lt >= pHalf
    var u = back ? lt - pHalf : lt
    let dir: CGFloat = back ? -1 : 1
    let start: CGFloat = back ? pTravel : 0
    p.gx = start
    p.facing = dir
    p.squash = 1 + 0.025 * CGFloat(sin(t * 2 * .pi / 2.6))
    if u < pRest {
        if isBlink(t) { p.eyes = .closed }
        return (p, nil)
    }
    u -= pRest
    if u < pSleep {                                  // dozing: eyes shut, slow deep breaths, low flame
        p.eyes = .closed
        p.flame = 0.4
        p.squash = 1 + 0.04 * CGFloat(sin(u * 2 * .pi / 2.1))
        p.gy = CGFloat(3 * power2Out(seg(u, 0, 0.5)))
        return (p, u)
    }
    u -= pSleep
    if u < pWake {                                   // wake with a start and shake the wings out
        p.gy = CGFloat(3 * (1 - power2Out(seg(u, 0, 0.15))))
        if u > 0.15 { p.wing = flapWing(u - 0.15, 0.1) }
        p.flame = 0.4 + 0.9 * seg(u, 0, pWake)
        return (p, nil)
    }
    u -= pWake
    if u < pFly {                                    // low flight across, gliding in the middle
        let k = u / pFly
        p.gx = start + dir * pTravel * CGFloat(power2InOut(k))
        p.gy = CGFloat(-12 * sin(.pi * k))
        p.legs = k < 0.08 || k > 0.92
        p.wing = (k > 0.42 && k < 0.62) ? .mid : flapWing(u, 0.08)
        p.flame = 1.4
        return (p, nil)
    }
    u -= pFly
    p.gx = start + dir * pTravel                     // landed
    if u < 0.15 { p.squash = 0.93; p.wing = .mid }
    if isBlink(t) { p.eyes = .closed }
    return (p, nil)
}

// MARK: Working: draw breath, then breathe fire

private let firePeriod = 1.4, fireStart = 0.32, fireEnd = 1.05

private func phoenixWorking(_ t: Double) -> PhoenixPose {
    var p = PhoenixPose()
    p.flame = 1.3
    let u = fmod(t, firePeriod)
    if u < fireStart {                               // rear back, chest up, wings raised
        let k = power2Out(u / fireStart)
        p.gx = CGFloat(-5 * k); p.squash = 1 + 0.05 * CGFloat(k); p.wing = .up
    } else if u < fireEnd {                          // lunge and breathe fire, wings beating
        p.gx = CGFloat(lerp(-5, 2, power2Out(seg(u, fireStart, fireStart + 0.08))))
        p.squash = 0.97
        p.wing = flapWing(u - fireStart, 0.09)
        p.flame = 1.7
    } else {
        p.gx = CGFloat(2 * (1 - power2Out(seg(u, fireEnd, firePeriod))))
        if isBlink(t) { p.eyes = .closed }
    }
    return p
}

// MARK: Waiting: hop and flap to get your attention

private func phoenixWaiting(_ t: Double) -> PhoenixPose {
    var p = PhoenixPose()
    p.flame = 1.3
    let u = fmod(t, 0.8)
    if u < 0.4 {
        let k = u / 0.4
        p.gy = CGFloat(-13 * sin(.pi * k))
        p.wing = k < 0.5 ? .up : .mid
    } else if u < 0.5 {
        p.wing = .down; p.squash = 0.92
    }
    return p
}

// MARK: Done: rebirth

private let rbIgnite = 0.7, rbCollapse = 1.25, rbBurst = 1.8, rbRise = 2.25, rbSoar = 3.1

private func phoenixDone(_ t: Double) -> PhoenixPose {
    var p = PhoenixPose()
    if t < rbIgnite {                                // catches fire from the tail up
        p.engulf = seg(t, 0, rbIgnite)
        p.flame = 1.5 + p.engulf
        p.wing = t < 0.25 ? .mid : .up
        p.eyes = .closed
        p.squash = 1 - 0.08 * CGFloat(p.engulf)
    } else if t < rbBurst {                          // only the fireball and ash are left
        p.hidden = true
    } else if t < rbRise {                           // reborn: rises out of the ash, growing
        let k = power2Out(seg(t, rbBurst, rbRise))
        p.scale = CGFloat(0.25 + 0.75 * k)
        p.gy = CGFloat(lerp(4, -12, k))
        p.wing = .up; p.legs = false; p.eyes = .happy; p.flame = 1.8
    } else if t < rbSoar {                           // soars, flapping hard
        p.gy = -12 + CGFloat(3 * sin((t - rbRise) * 2 * .pi / 0.56))
        p.wing = flapWing(t - rbRise, 0.07)
        p.legs = false; p.eyes = .happy; p.flame = 1.6
    } else {                                         // lands and holds the wings up proudly
        let tf = t - rbSoar
        let land = power2InOut(seg(tf, 0, 0.35))
        p.gy = CGFloat(-12 * (1 - land))
        p.legs = land > 0.5
        p.eyes = .happy
        p.flame = 1.2
        p.wing = tf < 0.35 ? flapWing(tf, 0.07) : .up
        if tf >= 0.35 && tf < 0.5 { p.squash = 0.92 }
        if tf >= 0.5 {
            p.squash = 1 + 0.02 * CGFloat(sin(tf * 2 * .pi / 1.4))
            if Int(tf / 1.4) % 3 == 2 && fmod(tf, 1.4) < 0.3 { p.wing = flapWing(tf, 0.075) }
        }
    }
    return p
}

// MARK: Phoenix renderer

extension Renderer {
    /// Width of the stage (in mascot units) before the text starts.
    static var stageUnits: CGFloat { character == .phoenix ? 262 : (character == .mysyarikat ? 190 : 206) }

    fileprivate static func drawPhoenixStage(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let t = sc.t
        c.saveGState()
        if compact {                                 // the 46 pt tray: a little smaller so it fits
            c.translateBy(x: 0, y: G.ground); c.scaleBy(x: 0.8, y: 0.8); c.translateBy(x: 0, y: -G.ground)
        }
        switch sc.mood {
        case .idle:
            var (p, zzz) = phoenixIdle(t)
            if compact { p.gx = 0; p.facing = 1 }
            drawPhoenix(c, p, t, embers: zzz == nil ? 5 : 0)
            if let z = zzz { drawZzz(c, p, z) }
        case .working:
            let p = phoenixWorking(t)
            drawPhoenix(c, p, t, embers: 8)
            drawFireBreath(c, p, t)
        case .waiting:
            drawPhoenix(c, phoenixWaiting(t), t, embers: 6)
            if !compact { drawAlert(c, t) }
        case .done:
            let p = phoenixDone(t)
            drawRebirth(c, t)
            if !p.hidden { drawPhoenix(c, p, t, embers: t < rbSoar ? 16 : 6) }
        }
        c.restoreGState()
    }

    private static func drawPhoenix(_ c: CGContext, _ p: PhoenixPose, _ t: Double, embers: Int = 0) {
        let P = PX.P, w = PX.cols * P, h = PX.rows * P
        c.saveGState()
        c.translateBy(x: PX.ox + p.gx, y: PX.oy + p.gy)
        if p.facing < 0 { c.translateBy(x: w, y: 0); c.scaleBy(x: -1, y: 1) }
        c.translateBy(x: 12 * P, y: h)               // squash and scale from between the feet
        c.scaleBy(x: p.scale, y: p.scale * p.squash)
        c.translateBy(x: -12 * P, y: -h)

        if embers > 0 { drawEmbers(c, t, count: embers) }
        var tail = Cells(); flameTail(&tail, t, intensity: p.flame); tail.fill(c)
        var body = Cells()
        if p.legs { body.grid(PX.legs) }
        body.grid(PX.body.enumerated().map { ($0.offset, $0.element) })
        body.fill(c)
        var wing = Cells(); wing.grid(PX.wings[p.wing.rawValue]); wing.fill(c)

        // Eye: a dark pixel, a thin line when shut, a little ^ when happy.
        let ex = CGFloat(PX.eye.col) * P, ey = CGFloat(PX.eye.row) * P
        c.setFillColor(C.eye)
        switch p.eyes {
        case .open: c.fill(CGRect(x: ex, y: ey, width: P, height: P))
        case .closed: c.fill(CGRect(x: ex, y: ey + P * 0.6, width: P, height: P * 0.3))
        case .happy:
            let q = P / 3
            c.fill(CGRect(x: ex + q, y: ey, width: q, height: q))
            c.fill(CGRect(x: ex, y: ey + q, width: q, height: q * 1.4))
            c.fill(CGRect(x: ex + 2 * q, y: ey + q, width: q, height: q * 1.4))
        }
        if p.engulf > 0 { var fl = Cells(); engulfFlames(&fl, t, p.engulf); fl.fill(c) }
        c.restoreGState()
    }

    /// The tail is a ribbon of fire: it droops from the bird's back and curls up at the end,
    /// ripples, and licks flames upwards (more of them the higher the intensity).
    private static func flameTail(_ cells: inout Cells, _ t: Double, intensity: Double) {
        let n = 12
        let frame = Int(t / 0.09)
        for k in 0...n {
            let f = Double(k) / Double(n)
            let col = 8.0 - Double(k)
            let wave = 0.6 * sin(t * 7 - Double(k) * 0.75) * f
            let centre = 10.2 + 1.5 * sin(.pi * f) - 3.4 * pow(f, 3) + wave
            let half = max(0.45, 1.5 - 1.0 * f) * (0.75 + 0.25 * min(intensity, 1.4))
            let top = Int((centre - half).rounded()), bottom = max(top, Int((centre + half).rounded()))
            for r in top...bottom {
                let edge = r == top || r == bottom
                let ch: Character
                if k <= 1 { ch = edge ? "D" : "R" }
                else if edge { ch = f > 0.55 ? "O" : "R" }
                else { ch = f > 0.4 ? "Y" : "O" }
                cells.add(col, Double(r), ch)
            }
            var rng = LCG(k &* 131 &+ frame &* 7)
            let lick = rng.next() * intensity
            if lick > 0.3 { cells.add(col, Double(top - 1), f > 0.5 ? "Y" : "O") }
            if lick > 0.75 { cells.add(col, Double(top - 2), "Y") }
            if lick > 1.2 { cells.add(col + 0.25, Double(top - 3), "W", size: 0.5) }
        }
        // Loose flames flicking off the tip.
        var rng = LCG(frame &* 31 &+ 5)
        for _ in 0..<Int(2 + 2 * intensity) {
            let x = 8.0 - Double(n) - 0.5 - 2 * rng.next()
            let y = 5.5 + 3 * rng.next()
            cells.add(x, y, rng.next() > 0.5 ? "Y" : "O", size: 0.5)
        }
    }

    /// Flames over the whole body while it burns up.
    private static func engulfFlames(_ cells: inout Cells, _ t: Double, _ e: Double) {
        let frame = Int(t / 0.07)
        for (r, line) in PX.body.enumerated() {
            for (col, ch) in line.enumerated() where ch != "." {
                var rng = LCG(col &* 53 &+ r &* 7 &+ frame &* 11)
                let v = rng.next()
                if v < e * 0.8 { cells.add(Double(col), Double(r), v < e * 0.3 ? "W" : (v < e * 0.55 ? "Y" : "O")) }
            }
        }
        for (col, top) in PX.bodyTop {
            var rng = LCG(col &* 97 &+ frame &* 13)
            let hgt = Int(e * (1 + 3.5 * rng.next()))
            guard hgt > 0 else { continue }
            for i in 1...hgt { cells.add(Double(col), Double(top - i), i == hgt ? "Y" : "O") }
        }
    }

    /// Embers drifting off the tail, rising and fading.
    private static func drawEmbers(_ c: CGContext, _ t: Double, count: Int) {
        let life = 0.8
        for i in 0..<count {
            let phase = Double(i) / Double(count) * life
            let cycle = floor((t + phase) / life)
            let age = (t + phase) - cycle * life
            var rng = LCG(i &* 977 &+ Int(cycle))
            let sx = -24 + 45 * rng.next(), sy = 40 + 30 * rng.next()
            let vx = -(15 + 45 * rng.next()), vy = -(20 + 45 * rng.next())
            let x = sx + vx * age, y = sy + vy * age
            let k = age / life
            let sz: CGFloat = k < 0.4 ? 4 : (k < 0.75 ? 3 : 2)
            c.setFillColor(PX.col(["Y", "O", "R", "W"][(i + Int(cycle)) % 4]))
            c.fill(CGRect(x: (x / 2).rounded() * 2, y: (y / 2).rounded() * 2, width: sz, height: sz))
        }
    }

    /// A cone of fire from the beak to the right: white-hot, then yellow, orange, red as it cools.
    private static func drawFireBreath(_ c: CGContext, _ p: PhoenixPose, _ t: Double) {
        let u = fmod(t, firePeriod)
        let cycle = Int(t / firePeriod)
        let bx = Double(PX.ox + p.gx + 21.6 * PX.P), by = Double(PX.oy + p.gy + 4.8 * PX.P)
        let life = 0.42, n = 48
        for i in 0..<n {
            let born = fireStart + (fireEnd - fireStart - 0.05) * Double(i) / Double(n)
            let age = u - born
            guard age >= 0, age < life else { continue }
            var rng = LCG(i &* 389 &+ cycle &* 17)
            let vx = 190 + 90 * rng.next(), vy = -28 + 56 * rng.next()
            let x = bx + vx * age, y = by + vy * age - 60 * age * age
            let k = age / life
            let sz = CGFloat(3 + 20 * k * (1 - k))
            let ch: Character = k < 0.15 ? "W" : (k < 0.4 ? "Y" : (k < 0.7 ? "O" : "R"))
            c.setFillColor(PX.col(ch))
            c.fill(CGRect(x: CGFloat((x / 2).rounded() * 2) - sz / 2, y: CGFloat((y / 2).rounded() * 2) - sz / 2,
                          width: sz, height: sz))
        }
    }

    /// Flashing pixel "!" beside the head, alternating yellow and red with a little pulse.
    private static func drawAlert(_ c: CGContext, _ t: Double) {
        let on = Int(t / 0.2) % 2 == 0
        let px: CGFloat = 4.5
        let x = PX.ox + 23.5 * PX.P, y: CGFloat = -14
        let pulse: CGFloat = on ? 1.15 : 1
        c.saveGState()
        c.translateBy(x: x + px, y: y + 3 * px); c.scaleBy(x: pulse, y: pulse); c.translateBy(x: -px, y: -3 * px)
        c.setFillColor(PX.col(on ? "Y" : "R"))
        c.fill(CGRect(x: 0, y: 0, width: 2 * px, height: 4 * px))
        c.fill(CGRect(x: 0, y: 5 * px, width: 2 * px, height: 1.6 * px))
        if on {                                      // little rays
            c.setFillColor(PX.col("O"))
            c.fill(CGRect(x: -2 * px, y: 0.5 * px, width: px, height: px))
            c.fill(CGRect(x: 3 * px, y: 0.5 * px, width: px, height: px))
        }
        c.restoreGState()
    }

    /// Three pixel z's drifting up from the head while it dozes.
    private static func drawZzz(_ c: CGContext, _ p: PhoenixPose, _ z: Double) {
        let headX = PX.ox + p.gx + (p.facing > 0 ? 18 * PX.P : (PX.cols - 18) * PX.P)
        let glyph = ["####", "..#.", ".#..", "####"]
        for i in 0..<3 {
            let zt = z - 0.4 - Double(i) * 0.7
            guard zt >= 0 else { continue }
            let ph = fmod(zt, 2.1) / 2.1
            let px = CGFloat(2.4 + ph * 1.6)
            let x = headX + p.facing * CGFloat(12 + ph * 44) - 2 * px
            let y = CGFloat(10 - ph * 30)
            c.setFillColor(CGColor(srgbRed: 0.78, green: 0.86, blue: 0.97, alpha: CGFloat(1 - ph * 0.7)))
            for (r, row) in glyph.enumerated() {
                for (col, ch) in row.enumerated() where ch == "#" {
                    c.fill(CGRect(x: x + CGFloat(col) * px, y: y + CGFloat(r) * px, width: px, height: px))
                }
            }
        }
    }

    /// Fireball, ash pile and the burst of rebirth, all in the bird's pixel grid.
    private static func drawRebirth(_ c: CGContext, _ t: Double) {
        guard t < rbRise + 0.5 else { return }
        c.saveGState()
        c.translateBy(x: PX.ox, y: PX.oy)
        let cx = 12.5
        var cells = Cells()

        // Fireball: the burning bird balls up and sinks to the ground, shrinking.
        if t >= rbIgnite - 0.1 && t < rbCollapse {
            let k = power2In(seg(t, rbIgnite - 0.1, rbCollapse))
            let R = 4.6 - 3.0 * k
            let cy = 8.0 + 4.5 * k
            var rng = LCG(Int(t / 0.06) &* 19)
            let ri = Int(R.rounded(.up))
            for dy in -ri...ri {
                for dx in -ri...ri {
                    let d = (Double(dx * dx + dy * dy)).squareRoot() / R
                    guard d <= 1 + 0.25 * rng.next() else { continue }
                    let ch: Character = d < 0.4 ? "W" : (d < 0.7 ? "Y" : (d < 0.92 ? "O" : "R"))
                    cells.add(cx + Double(dx) - 0.5, cy + Double(dy), ch)
                }
            }
            for i in 0..<5 {                         // tongues on top
                let tx = cx - R + 2 * R * rng.next()
                cells.add(tx.rounded() - 0.5, cy - R - 1 - Double(i % 2), "Y")
            }
        }

        // Ash pile: builds as the fireball lands, glows, then blows away in the burst.
        let grow = seg(t, rbCollapse - 0.25, rbCollapse + 0.1)
        let gone = seg(t, rbBurst, rbBurst + 0.35)
        if grow > 0 && gone < 1 {
            let frame = Int(t / 0.12)
            let rowsW: [(Double, Double)] = [(13, 11), (12, 7), (11, 3)]
            for (row, width) in rowsW {
                let wNow = (width * grow * (1 - gone)).rounded()
                guard wNow >= 1 else { continue }
                var x = cx - wNow / 2
                while x < cx + wNow / 2 - 0.01 {
                    var rng = LCG(Int(x * 10) &* 29 &+ Int(row) &* 3 &+ frame &* 101)
                    let v = rng.next()
                    let smoulder = t < rbBurst
                    let ch: Character = smoulder && v < 0.18 ? "O" : (smoulder && v < 0.26 ? "R" : (v < 0.55 ? "a" : (v < 0.85 ? "b" : "c")))
                    cells.add(x, row, ch)
                    x += 1
                }
            }
        }
        cells.fill(c)

        // Embers rising off the ash while it smoulders.
        if t >= rbCollapse && t < rbBurst {
            for i in 0..<6 {
                let life = 0.5
                let a = fmod(t - rbCollapse + Double(i) * life / 6, life)
                var rng = LCG(i &* 71 &+ Int((t - rbCollapse + Double(i) * life / 6) / life))
                let x = (cx - 4 + 8 * rng.next()) * Double(PX.P) + 12 * sin(a * 9)
                let y = 12.5 * Double(PX.P) - 70 * a
                c.setFillColor(PX.col(i % 2 == 0 ? "Y" : "O"))
                c.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: 3, height: 3))
            }
        }

        // Burst: a flash and a ring of fire flying outwards as the phoenix is reborn.
        if t >= rbBurst && t < rbBurst + 0.5 {
            let a = t - rbBurst
            let ox = cx * Double(PX.P), oy = 11.5 * Double(PX.P)
            if a < 0.1 {
                c.setFillColor(PX.col("W"))
                let r = 14 + 120 * a
                c.fill(CGRect(x: CGFloat(ox - r), y: CGFloat(oy - r * 0.7), width: CGFloat(2 * r), height: CGFloat(1.4 * r)))
            }
            for i in 0..<20 {
                var rng = LCG(i &* 13 &+ 7)
                let ang = Double(i) / 20 * 2 * .pi + 0.2 * rng.next()
                let v = 120 + 70 * rng.next()
                let x = ox + cos(ang) * v * a, y = oy + sin(ang) * v * a * 0.75 + 80 * a * a
                let k = a / 0.5
                let sz = CGFloat(6 * (1 - k) + 2)
                c.setFillColor(PX.col(k < 0.25 ? "W" : (k < 0.5 ? "Y" : (k < 0.75 ? "O" : "R"))))
                c.fill(CGRect(x: CGFloat(x) - sz / 2, y: CGFloat(y) - sz / 2, width: sz, height: sz))
            }
        }
        c.restoreGState()
    }
}

private func power2In(_ x: Double) -> Double { x * x }

// MARK: - MySyarikat character
//
// A chibi pixel figure seen from the front: curly black afro, black glasses, blue skin with
// blush, a blue shirt with the white three-bar logo. Head, face and shirt come from one grid;
// the arms are overlays (down, half up, fist up) mirrored for the other side.
//   idle    breathe, blink, glance left, glasses glint, and now and then a wave
//   working typing on a laptop, the screen glowing on the glasses
//   waiting hand up, waving, with a "?"
//   done    jumping fist pumps with confetti, then holds the fist up proudly

private enum MS {
    static let P: CGFloat = 6.5
    static let cols = 18, rows: CGFloat = 14
    static let ox: CGFloat = 14
    static let oy: CGFloat = G.ground - rows * P
    static let palette: [Character: CGColor] = [
        "H": rgb(0x3A3A42),   // hair (dark grey so it shows on the black bar)
        "h": rgb(0x6A6A75),   // hair curl highlight
        "S": rgb(0x3D7BE0),   // skin
        "s": rgb(0x2C5FBF),   // skin shade
        "G": rgb(0x0B0B0B),   // glasses frame
        "E": rgb(0x0E0E14),   // eyes
        "w": rgb(0xFFFFFF),   // shine
        "B": rgb(0x86A8F0),   // blush
        "M": rgb(0x10204F),   // mouth
        "T": rgb(0x1F47BD),   // shirt
        "t": rgb(0x17378F),   // shirt shade
        "L": rgb(0xF2F4F8),   // logo
        "g": rgb(0x9FD4FF),   // screen glow on the lenses
        "X": rgb(0xAEB7C4),   // laptop lid
        "x": rgb(0x7E8794),   // laptop edge
    ]
    static let body: [String] = [
        "....hHHhHHhHHh....",
        "..hHHhHHhHHhHHhH..",
        ".HhHHhHHhHHhHHhHh.",
        ".hHHSSSSSSSSSShHH.",
        "HhHGGGGGGGGGGGGHhH",
        "hHHGSSSGSSGSSSGHHh",
        "HHhGSSSGSSGSSSGhHH",
        "hHHGGGGGSSGGGGGHHh",
        ".HhSBSMSSSSMSBShH.",
        "..hSSSSMMMMSSSSh..",
        "...sSSSSSSSSSSs...",
        "..TTTTTTTTTTTTTT..",
        "..tTTTTTTTTTTTTt..",
        "..tTTTTTTTTTTTTt..",
    ]
    enum Arm { case down, mid, up }
    static let left: [Arm: [(Int, String)]] = [
        .down: [(11, "TT"), (12, "TT"), (13, "SS")],
        .mid: [(7, "SS"), (8, "SS"), (9, "TT"), (10, "TTT"), (11, "TTT")],
        .up: [(2, "SSS"), (3, "SSS"), (4, "sSS"), (5, "SS"), (6, "SS"), (7, "SS"), (8, "TT"), (9, "TT"), (10, "TTT"), (11, "TTT")],
    ]
    static func mirrored(_ rows: [(Int, String)]) -> [(Int, String)] {
        rows.map { r in (r.0, String(r.1.padding(toLength: cols, withPad: ".", startingAt: 0).reversed())) }
    }
    static let right: [Arm: [(Int, String)]] = left.mapValues(mirrored)
    static let laptop: [(Int, String)] = [
        (10, "...xXXXXXXXXXXx..."),
        (11, "...XXXXXXXXXXXX..."),
        (12, "...XXXXXLXXXXXX..."),
        (13, "...XXXXXXXXXXXX..."),
    ]
}

private enum MSEyes { case open, closed, happy }

private struct MSPose {
    var gx: CGFloat = 0, gy: CGFloat = 0
    var squash: CGFloat = 1
    var lArm: MS.Arm = .down, rArm: MS.Arm = .down
    var eyes: MSEyes = .open
    var look: Int = 0                 // -1 = glance left
    var glint: Double = -1            // 0...1 while a shine sweeps across the glasses
    var laptop = false
    var glow = false
    var typing = 0                    // which hand is tapping
}

private func msIdle(_ t: Double) -> MSPose {
    var p = MSPose()
    p.squash = 1 + 0.02 * CGFloat(sin(t * 2 * .pi / 2.6))
    if isBlink(t) { p.eyes = .closed }
    let u = fmod(t, 9.0)
    if u > 2.2 && u < 3.4 { p.look = -1 }                       // glance left
    if u > 4.0 && u < 4.35 { p.glint = (u - 4.0) / 0.35 }       // glasses catch the light
    if u > 6.0 && u < 7.6 {                                      // a friendly wave
        p.rArm = Int((u - 6.0) / 0.2) % 2 == 0 ? .up : .mid
        p.eyes = .happy
    }
    return p
}

private func msWorking(_ t: Double) -> MSPose {
    var p = MSPose()
    p.laptop = true
    p.glow = true
    p.typing = Int(t / 0.12) % 2
    p.gy = CGFloat(0.8 * sin(t * 2 * .pi / 0.24))
    if isBlink(t) { p.eyes = .closed }
    if fmod(t, 5.0) > 4.2 { p.look = -1 }
    return p
}

private func msWaiting(_ t: Double) -> MSPose {
    var p = MSPose()
    p.squash = 1 + 0.02 * CGFloat(sin(t * 2 * .pi / 1.6))
    p.rArm = Int(t / 0.22) % 2 == 0 ? .up : .mid
    if isBlink(t) { p.eyes = .closed }
    return p
}

private func msDone(_ t: Double) -> MSPose {
    var p = MSPose()
    if t < celebrateDuration {                                   // jumping fist pumps
        let u = fmod(t, 0.6), k = u / 0.6
        p.gy = CGFloat(-12 * max(0, sin(.pi * k * 1.25)))
        let left = Int(t / 0.6) % 2 == 0
        p.lArm = left ? .up : .mid
        p.rArm = left ? .mid : .up
        p.squash = k > 0.85 ? 0.94 : 1
        p.eyes = .happy
    } else {                                                     // the pose from the poster
        let tf = t - celebrateDuration
        p.lArm = .up
        p.squash = 1 + 0.02 * CGFloat(sin(tf * 2 * .pi / 2.0))
        if isBlink(tf + 1) { p.eyes = .closed }
        if fmod(tf, 6.0) > 3.0 && fmod(tf, 6.0) < 3.35 { p.glint = (fmod(tf, 6.0) - 3.0) / 0.35 }
    }
    return p
}

extension Renderer {
    fileprivate static func drawMySyarikatStage(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let t = sc.t
        c.saveGState()
        if compact { c.translateBy(x: 0, y: G.ground); c.scaleBy(x: 0.85, y: 0.85); c.translateBy(x: 0, y: -G.ground) }
        switch sc.mood {
        case .idle: drawMS(c, msIdle(t))
        case .working: drawMS(c, msWorking(t))
        case .waiting:
            drawMS(c, msWaiting(t))
            if !compact { c.saveGState(); c.translateBy(x: 24, y: 2); drawBubble(c, t); c.restoreGState() }
        case .done:
            if t < celebrateDuration + 1.2 { drawMSConfetti(c, t) }
            drawMS(c, msDone(t))
        }
        c.restoreGState()
    }

    private static func drawMS(_ c: CGContext, _ p: MSPose) {
        let P = MS.P, h = MS.rows * P
        c.saveGState()
        c.translateBy(x: MS.ox + p.gx, y: MS.oy + p.gy)
        c.translateBy(x: 9 * P, y: h); c.scaleBy(x: 1, y: p.squash); c.translateBy(x: -9 * P, y: -h)

        var body = Cells(palette: MS.palette)
        body.grid(MS.body.enumerated().map { ($0.offset, $0.element) })
        // Logo: three rounded bars (short, tall, mid) on the chest.
        for (i, hgt) in [1.1, 1.7, 1.4].enumerated() {
            body.byColor["L", default: []].append(CGRect(x: (7.55 + Double(i) * 0.8) * Double(P), y: (13.7 - hgt) * Double(P),
                                                         width: 0.5 * Double(P), height: hgt * Double(P)))
        }
        if p.glow { for r in 5...6 { for col in [4, 5, 6, 11, 12, 13] { body.add(Double(col), Double(r), "g") } } }
        body.fill(c)

        // Eyes inside the lenses (interiors: columns 4-6 and 11-13, rows 5-6).
        var eyes = Cells(palette: MS.palette)
        for lens in [4.0, 11.0] {
            switch p.eyes {
            case .open:
                let px = lens + 0.95 + 0.7 * Double(p.look)
                eyes.add(px, 5.25, "E", size: 1.35)
                eyes.add(px + 0.75, 5.35, "w", size: 0.45)
            case .closed:
                eyes.add(lens, 6.2, "E", size: 0.4); eyes.add(lens + 0.4, 6.2, "E", size: 0.4)
                eyes.add(lens + 1, 6.2, "E", size: 0.4); eyes.add(lens + 1.4, 6.2, "E", size: 0.4)
                eyes.add(lens + 2, 6.2, "E", size: 0.4); eyes.add(lens + 2.6, 6.2, "E", size: 0.4)
            case .happy:
                eyes.add(lens + 1, 5, "E"); eyes.add(lens, 6, "E"); eyes.add(lens + 2, 6, "E")
            }
        }
        eyes.fill(c)
        if p.glint >= 0 {                                        // a diagonal shine sweeping across each lens
            c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            for lens in [4.0, 11.0] {
                let x = (lens + p.glint * 3) * Double(P)
                for i in 0..<3 { c.fill(CGRect(x: x + Double(i) * 2.2, y: 7 * Double(P) - Double(i + 1) * 3.6, width: 2.4, height: 3.6)) }
            }
        }

        if p.laptop {
            var lap = Cells(palette: MS.palette)
            lap.grid(MS.laptop)
            // Hands tapping at the sides of the lid.
            lap.add(1.6, p.typing == 0 ? 10.6 : 11, "S"); lap.add(15.4, p.typing == 1 ? 10.6 : 11, "S")
            lap.fill(c)
            var sleeves = Cells(palette: MS.palette)
            sleeves.add(1.6, 12, "T"); sleeves.add(15.4, 12, "T"); sleeves.add(1.6, 13, "T"); sleeves.add(15.4, 13, "T")
            sleeves.fill(c)
        } else {
            var arms = Cells(palette: MS.palette)
            arms.grid(MS.left[p.lArm]!)
            arms.grid(MS.right[p.rArm]!)
            arms.fill(c)
        }
        c.restoreGState()
    }

    /// Confetti in the logo's blues, white and yellow, falling across the bar.
    private static func drawMSConfetti(_ c: CGContext, _ t: Double) {
        let colors: [CGColor] = [rgb(0x3D7BE0), rgb(0xFFFFFF), rgb(0xFFC93C), rgb(0x8FC1FF), rgb(0x1F47BD)]
        for i in 0..<28 {
            var rng = LCG(i &* 41 &+ 3)
            let x0 = -10 + 210 * rng.next(), speed = 55 + 45 * rng.next(), delay = 0.6 * rng.next()
            let a = t - delay
            guard a >= 0 else { continue }
            let y = -30 + speed * a
            guard y < 92 else { continue }
            let x = x0 + 7 * sin(a * 5 + Double(i))
            let flip = Int(a / 0.15 + Double(i)) % 2 == 0
            c.setFillColor(colors[i % colors.count])
            c.fill(CGRect(x: x, y: y, width: flip ? 5 : 2.5, height: flip ? 3 : 5))
        }
    }
}
