import ImageIO
import Metal
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// Pip faces, drawn from solid, colour and pose by the shader in Face.metal, never from shipped art.
// Small faces are rendered once to cached frames, so a long list costs the main thread nothing while they hold
// still, and are drawn live only for the length of a move. Large ones render live throughout. Motion values come from
// design/multi-otto/style.css, the tween from faces/src/live.js.

enum FaceState: String, Codable, CaseIterable, Sendable {
    case rest, working, needs, asleep, gpt, failed
    init(from decoder: Decoder) throws {
        self = FaceState(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .rest   // a newer server's state
    }
    var blinks: Bool { self == .rest || self == .working || self == .failed }
}

enum FaceSolid: String, Codable, CaseIterable, Sendable {
    case sphere, roundedCube = "rounded-cube", capsule, gumdrop, gem, drum, diamond
    init(from decoder: Decoder) throws {
        self = FaceSolid(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .gem   // a newer server's solid
    }
    /// face.js FACE_SOLIDS: shape, then the pose and eye offset that solid looks right in.
    fileprivate var geometry: (shape: Int32, pitch: Float, yaw: Float, roll: Float, eyes: SIMD2<Float>) {
        switch self {
        case .sphere: (0, 0.05, -0.10, 0, [0, 0])
        case .roundedCube: (1, 0.1, -0.12, 0.02, [0, 0])
        case .capsule: (2, 0.14, -0.30, -0.16, [0, -0.02])
        case .gumdrop: (3, 0.16, -0.20, 0, [0, -0.16])
        case .gem: (4, 0.18, -0.2, 0.08, [0, 0])
        case .diamond: (6, 0.08, -0.16, 0, [0, 0.12])
        case .drum: (5, 0.34, -0.24, 0, [0, -0.02])
        }
    }
}

struct FaceLook: Hashable, Sendable {
    var solid: FaceSolid
    /// #RRGGBB, from the server.
    var colour: String
    var state: FaceState

    static let otto = FaceLook(solid: .sphere, colour: "#FF7C1A", state: .rest)
    func with(_ state: FaceState) -> FaceLook { var l = self; l.state = state; return l }

    /// 0–1 sRGB channels.
    var rgb: SIMD3<Float> {
        let hex = UInt32(colour.drop { $0 == "#" }, radix: 16) ?? 0xFF7C1A
        return SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }
    /// A touch lighter than the solid: the sleep z and the handoff arc.
    var tint: UIColor {
        let c = rgb + (SIMD3<Float>(repeating: 1) - rgb) * 0.08
        return UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }
}

/// Mirrors the struct in Face.metal.
struct FaceUniforms {
    var shape: Int32 = 0, shape2: Int32 = 0, arc: Int32 = 0, n: Int32 = 4
    var albedo = SIMD3<Float>(), pose = SIMD3<Float>()
    var e0 = SIMD4<Float>(), e1 = SIMD4<Float>()
    var er = SIMD2<Float>(), eo = SIMD2<Float>()
    var b: Float = 0, morph: Float = 0, res: Float = 0, bend: Float = 1

    /// `across`: the pose's mirror image about the solid's own (Otto's other corner when it thinks).
    init(_ look: FaceLook, b: Float = 0, across: Bool = false) {
        let g = look.solid.geometry
        let s = Self.state(look.state, otto: look.solid == .sphere)
        let nudge = look.solid == .roundedCube ? s.nudge * 0.4 : s.nudge   // a flat face foreshortens the eyes
        shape = g.shape; shape2 = g.shape
        albedo = SIMD3(pow(look.rgb.x, 2.2), pow(look.rgb.y, 2.2), pow(look.rgb.z, 2.2))
        pose = SIMD3(g.pitch, g.yaw, g.roll) + nudge
        e0 = s.e0; e1 = s.e1; er = s.er; arc = s.arc; eo = g.eyes
        if across {
            (e0, e1) = (SIMD4(-e1.x, e1.y, -e1.z, e1.w), SIMD4(-e0.x, e0.y, -e0.z, e0.w))
            er = SIMD2(er.y, er.x); eo.x = -eo.x; pose.y = 2 * g.yaw - pose.y; pose.z = 2 * g.roll - pose.z
        }
        self.b = b
    }

    /// face.js FACE_STATES, in the same old 100-unit face box.
    private static func state(_ s: FaceState, otto: Bool) -> (e0: SIMD4<Float>, e1: SIMD4<Float>, er: SIMD2<Float>, arc: Int32, nudge: SIMD3<Float>) {
        func eye(_ x: Float, _ y: Float, _ tilt: Float, _ half: Float) -> SIMD4<Float> {
            SIMD4((x - 50) / 50, (54 - y) / 50, tilt * .pi / 180, half)
        }
        switch s {
        case .rest: return (eye(37, 51, 0, 0.09), eye(63, 51, 0, 0.09), [0.1, 0.1], 0, [0, 0, 0])
        // Otto at work (Think): looking up into its left corner to work something out, the eyes 8 across and 10 up, the
        // head 14° up and 11° to its left (the Mac's numbers, otto-desktop #142). The pips keep the pose below.
        case .working where otto: return (eye(29, 41, 0, 0.085), eye(55, 41, 0, 0.085), [0.1, 0.1], 0, [0.24, 0.2, 0])
        case .working: return (eye(39, 45, -8, 0.08), eye(63, 45, -8, 0.08), [0.1, 0.1], 0, [0.1, 0.1, 0])
        case .needs: return (eye(36, 51, 0, 0.17), eye(64, 51, 0, 0.17), [0.12, 0.12], 0, [-0.1, 0, 0])
        case .asleep: return (eye(37, 52, 0, 0.14), eye(63, 52, 0, 0.14), [0.05, 0.05], -1, [0.14, 0, -0.1])
        case .gpt: return (eye(37, 53, 0, 0.14), eye(63, 53, 0, 0.14), [0.058, 0.058], 1, [0, -0.14, 0.05])
        case .failed: return (eye(37, 60, -32, 0.09), eye(63, 60, 32, 0.09), [0.1, 0.1], 0, [0.2, 0, 0])
        }
    }
}

// MARK: - Rendering

/// The Metal side, shared by the cached frames and the live layers.
enum FaceGPU {
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()
    static let pipeline: MTLRenderPipelineState? = {
        guard let device, let library = device.makeDefaultLibrary() else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "faceVertex")
        d.fragmentFunction = library.makeFunction(name: "faceFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: d)
    }()

    static func encode(_ uniforms: FaceUniforms, into texture: MTLTexture, on buffer: MTLCommandBuffer) {
        guard let pipeline else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = uniforms
        e.setRenderPipelineState(pipeline)
        e.setFragmentBytes(&u, length: MemoryLayout<FaceUniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    /// One frame as a premultiplied image. Private texture and a blit: the simulator has no shared textures.
    static func image(_ look: FaceLook, b: Float, px: Int, samples: Int32 = 5, across: Bool = false) -> CGImage? {
        guard let device, let queue else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: px, height: px, mipmapped: false)
        d.usage = .renderTarget; d.storageMode = .private
        let length = px * px * 4
        guard let texture = device.makeTexture(descriptor: d),
              let readback = device.makeBuffer(length: length, options: .storageModeShared),
              let buffer = queue.makeCommandBuffer() else { return nil }
        var u = FaceUniforms(look, b: b, across: across)
        u.n = samples; u.res = Float(px)
        encode(u, into: texture, on: buffer)
        guard let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: px, height: px, depth: 1),
                  to: readback, destinationOffset: 0, destinationBytesPerRow: px * 4, destinationBytesPerImage: length)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        // iOS refuses GPU work from the background, where stay-awake keeps the app running, and can cut off
        // a long render. Either leaves the texture clear: a transparent face that must never be kept.
        guard buffer.status == .completed else { return nil }
        let data = Data(bytes: readback.contents(), count: length)
        return data.withUnsafeBytes { raw -> CGImage? in
            guard let ctx = CGContext(data: UnsafeMutableRawPointer(mutating: raw.baseAddress!), width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            return ctx.makeImage()
        }
    }
}

/// Everything a cached face shows: its still, the three blink frames when it blinks, the
/// silhouette a group picture cuts around it, and for Otto at work, its other corner's still.
final class FaceFrames: @unchecked Sendable {   // immutable after init
    let rest: CGImage
    let blink: [CGImage]
    let halo: CGImage?
    let across: CGImage?
    init(rest: CGImage, blink: [CGImage], halo: CGImage?, across: CGImage?) { self.rest = rest; self.blink = blink; self.halo = halo; self.across = across }
}

enum FaceCache {
    private static let memory = NSCache<NSString, FaceFrames>()
    private static let work = DispatchQueue(label: "otto.faces", qos: .userInitiated)
    /// Bump when the shader or a pose changes, so old renders on disk aren't used.
    private static let version = 3   // 2: drops the blank faces version 1 could save; 3: Otto's thinking pose
    private static let folder: URL = {
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "faces-\(version - 1)"))
        let dir = URL.cachesDirectory.appending(path: "faces-\(version)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func key(_ look: FaceLook, _ px: Int) -> String { "\(look.solid.rawValue)-\(look.colour.dropFirst())-\(look.state.rawValue)-\(px)" }

    static func cached(_ look: FaceLook, px: Int) -> FaceFrames? { memory.object(forKey: key(look, px) as NSString) }

    /// Rendered once ever: memory, then disk, then the GPU, off the main thread.
    static func load(_ look: FaceLook, px: Int, done: @escaping @MainActor (FaceFrames) -> Void) {
        work.async {
            let frames = cached(look, px: px) ?? render(look, px: px)
            guard let frames else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(frames) } }
        }
    }

    private static func render(_ look: FaceLook, px: Int) -> FaceFrames? {
        let k = key(look, px)
        func frame(_ name: String, b: Float, across: Bool = false) -> CGImage? {
            let url = folder.appending(path: "\(k)-\(name).png")
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) { return img }
            // Cut off at full quality: a lighter render for this run, and the full one next launch.
            guard let img = FaceGPU.image(look, b: b, px: px, across: across) else { return FaceGPU.image(look, b: b, px: px, samples: 2, across: across) }
            if let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(out, img, nil)
                CGImageDestinationFinalize(out)
            }
            return img
        }
        guard let rest = frame("rest", b: 0) else { return nil }
        // render.html's three blink frames.
        let blink = look.state.blinks ? [frame("b1", b: 0.5), frame("b2", b: 0.85), frame("b3", b: 1)].compactMap { $0 } : []
        let across = look.state == .working && look.solid == .sphere ? frame("x", b: 0, across: true) : nil
        let frames = FaceFrames(rest: rest, blink: blink, halo: halo(rest, px: px), across: across)
        memory.setObject(frames, forKey: k as NSString)
        return frames
    }

    /// style.css `.cl .av img`: the solid drawn at four hard offsets, a ring that follows its shape.
    private static func halo(_ image: CGImage, px: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let r = CGFloat(px) * 0.035, box = CGRect(x: 0, y: 0, width: px, height: px)
        for (x, y) in [(r, 0), (-r, 0), (0, r), (0, -r)] as [(CGFloat, CGFloat)] { ctx.draw(image, in: box.offsetBy(dx: x, dy: y)) }
        return ctx.makeImage()
    }
}

// MARK: - Idle life

/// Otto's idle life at rest, so it never sits still. Now and then one small move from a weighted set: most often a
/// look (the head turns 15° to 25° to a side or up and the eyes go with it, held, then back; sometimes a second look
/// first), then a squash (8% wider and shorter, back with a little overshoot), and rarely a deep look (30° to 38° to a
/// side, or 28° to 32° down), a look down as if reading, a wink, or eyes wide. The eyes always stay long: no turn takes
/// either eye under 80% of its resting height on screen (past 38° to the side the far eye slips round the sphere, past
/// 20° up both flatten), and nothing shrinks them.
/// Ordinary resting in between: one move in each 8 s slot, starting somewhere in its first 3 s, so a move is on about
/// one moment in six and never on a beat. Read off the clock and seeded by the look, so every face of Otto's on
/// screen (the header's, the card's, a small one in a list) makes the same move at the same moment.
enum Idle {
    struct Look: Equatable {
        /// Radians, in the shader's sense: a turn (positive yaw turns the face to its left on screen), and up
        /// (positive pitch) or down (negative).
        let yaw: Float, pitch: Float
        /// Seconds out on the spring, and held there.
        let out: Double, hold: Double
    }
    enum Move: Equatable {
        case look(Look, then: Look?)
        case squash
        /// One eye a flat line for a beat.
        case wink(left: Bool, hold: Double)
        /// Both eyes clearly larger for a beat, still long.
        case eyes(scale: Float, hold: Double)

        var duration: Double {
            switch self {
            case .look(let a, let b): a.out + a.hold + (b.map { $0.out + $0.hold } ?? 0) + a.out
            case .squash: Idle.squashTime
            case .wink(_, let hold): Idle.close + hold + Idle.open
            case .eyes(_, let hold): 0.3 + hold + 0.25
            }
        }
    }
    static let squashTime = 0.55, close = 0.15, open = 0.2
    private static let slot = 8.0

    static func seed(_ look: FaceLook) -> UInt64 { UInt64(bitPattern: Int64(look.with(.rest).hashValue)) }

    /// 0..<1, the same for the same seed, slot and salt (splitmix64).
    fileprivate static func unit(_ seed: UInt64, _ k: Int, _ salt: UInt64) -> Double {
        var z = seed &+ UInt64(bitPattern: Int64(k)) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
    private static func deg(_ d: Double) -> Float { Float(d * .pi / 180) }

    /// Slot k's move. It starts in the slot's first 3 s and the longest (a double look) lasts 4.5 s, so it has always
    /// ended before the next slot begins: one move at a time, without asking what came before.
    static func move(_ k: Int, seed: UInt64) -> (at: Double, move: Move) {
        let u = { (salt: UInt64) in unit(seed, k, salt) }
        let at = Double(k) * slot + 3 * u(1), side: Float = u(3) < 0.5 ? -1 : 1
        func look(_ yaw: Float, _ pitch: Float, out: Double = 0.35, _ salt: UInt64) -> Look {
            Look(yaw: yaw, pitch: pitch, out: out + 0.15 * u(salt), hold: 0.6 + 0.9 * u(salt + 1))
        }
        let move: Move
        switch u(2) {
        case ..<0.55:   // an ordinary look, to a side or up; one in four goes on across to the other side
            let first = u(4) < 0.8 ? look(side * deg(15 + 10 * u(5)), 0, 6) : look(0, deg(12 + 8 * u(5)), 6)
            move = .look(first, then: u(8) < 0.25 ? look((first.yaw > 0 ? -1 : 1) * deg(15 + 10 * u(9)), 0, 10) : nil)
        case ..<0.70: move = .squash
        case ..<0.78:   // deep, well round to a side; now and then far down instead
            move = .look(u(4) < 0.7 ? look(side * deg(30 + 8 * u(5)), 0, out: 0.45, 6) : look(0, -deg(28 + 4 * u(5)), out: 0.45, 6), then: nil)
        case ..<0.86: move = .look(look(side * deg(6 * u(5)), -deg(18 + 8 * u(6)), 7), then: nil)   // down, as if reading
        case ..<0.94: move = .wink(left: side < 0, hold: 0.35 + 0.2 * u(5))
        default: move = .eyes(scale: 1.35, hold: 0.5 + 0.4 * u(5))
        }
        return (at, move)
    }

    /// The next move after `t`.
    static func next(after t: Double, seed: UInt64) -> (at: Double, move: Move) {
        #if DEBUG
        if tour { return toured(after: t) }
        #endif
        var k = max(0, Int(t / slot))
        while true { let m = move(k, seed: seed); if m.at > t { return m }; k += 1 }
    }

    #if DEBUG
    /// `-idleTour YES`: every kind of move in turn, 4 s apart, for the PR's filmstrip.
    private static let tour = UserDefaults.standard.bool(forKey: "idleTour")
    private static func toured(after t: Double) -> (at: Double, move: Move) {
        let l = { (yaw: Double, pitch: Double) in Look(yaw: deg(yaw), pitch: deg(pitch), out: 0.42, hold: 1.0) }
        let all: [Move] = [.look(l(-20, 0), then: nil), .squash, .look(l(-38, 0), then: nil), .look(l(0, -22), then: nil),
                           .wink(left: true, hold: 0.45), .eyes(scale: 1.35, hold: 0.7), .look(l(0, 18), then: l(22, 0)),
                           .look(l(0, -32), then: nil)]
        let k = Int(t / 4) + 1
        return (Double(k) * 4, all[k % all.count])
    }
    #endif
}

/// Otto at work, looking away to work something out: eyes up in one corner with the head tipped up and turned, held
/// 0.8 to 1.8 s, then across to the other corner with the head following (now and then stopping straight up on the way),
/// and in some holds a short narrowing of the eyes as if concentrating. The Mac's numbers (otto-desktop #142). Read off
/// the clock and seeded like Idle, so every face of Otto's on screen looks the same way at the same moment, and a long
/// piece of work never plays the same stretch twice.
enum Think {
    struct Visit: Equatable {
        /// When the eyes set off for this corner.
        let at: Double
        /// To the other corner from the pose's own (FaceUniforms' `across`).
        let across: Bool
        /// Seconds held straight up on the way (2 slides in 16), or none.
        let up: Double?
        /// Seconds into the hold that the eyes narrow (3 holds in 10), or none.
        let narrow: Double?
    }
    /// Seconds from one corner to the other, and to straight up.
    static let travel = 0.48, rise = 0.32
    /// The narrowing: in, held, out (420 ms), to about half shut.
    static let narrowing = (close: 0.12, hold: 0.18, open: 0.12, amount: Float(0.45))
    /// Visits come in runs of 16, an even number so the corners keep alternating from run to run, two of them by way of
    /// straight up, and fill 30.6 s exactly: each hold is drawn from 0.8–1.8 s and the run's holds are scaled to fit.
    private static let run = 30.6, count = 16

    private static func visits(_ r: Int, seed: UInt64) -> [Visit] {
        let u = { (i: Int, salt: UInt64) in Idle.unit(seed, r * count + i, salt) }
        let stop = Int(u(0, 23) * Double(count)), stop2 = (stop + 1 + Int(u(1, 23) * Double(count - 1))) % count
        let ups = (0..<count).map { $0 == stop || $0 == stop2 ? 0.5 + 0.5 * u($0, 24) : nil }
        let holds = (0..<count).map { 0.8 + u($0, 20) }
        let moving = (0..<count).map { travel + (ups[$0].map { rise + $0 } ?? 0) }.reduce(0, +)
        let scale = (run - moving) / holds.reduce(0, +)
        var at = Double(r) * run, out: [Visit] = []
        for (i, h) in holds.enumerated() {
            let hold = h * scale, n = narrowing.close + narrowing.hold + narrowing.open
            // At least 250 ms into the hold, and over at least 100 ms before it ends.
            let narrow = u(i, 22) < 0.3 && hold > 0.25 + n + 0.1 ? 0.25 + (hold - 0.35 - n) * u(i, 21) : nil
            out.append(Visit(at: at, across: i % 2 == 1, up: ups[i], narrow: narrow))
            at += travel + (ups[i].map { rise + $0 } ?? 0) + hold
        }
        return out
    }

    /// The visit under way at `t`. The runs either side are asked too: at a run's edge, `t / run` can round either way.
    static func now(_ t: Double, seed: UInt64) -> Visit {
        let r = Int(t / run)
        return (max(0, r - 1)...r + 1).flatMap { visits($0, seed: seed) }.last { $0.at <= t } ?? visits(0, seed: seed)[0]
    }

    /// The next visit after `t`.
    static func next(after t: Double, seed: UInt64) -> Visit {
        var r = max(0, Int(t / run) - 1)
        while true {
            if let v = visits(r, seed: seed).first(where: { $0.at > t }) { return v }
            r += 1
        }
    }
}

// MARK: - The live layer

/// A face drawn as it animates (a large one always, a small one for the length of a move): every change on a spring,
/// blinks, and capsule eyes closing to a flat line that bends into an arc.
@MainActor final class LiveFaceLayer: CAMetalLayer {
    private struct Pose { var u: FaceUniforms; var close: Float = 0 }
    private var from: Pose?, to: Pose?
    private var started: CFTimeInterval = -1e9, blinkAt: CFTimeInterval = -1e9
    private var link: CADisplayLink?
    private var inFlight = false, redraw = false, lastLook: FaceLook?
    /// Fewer samples in motion; a slower GPU trades edges for frame rate. Full quality once settled.
    private var motionSamples: Int32 = 2
    private var blinkTimer: Task<Void, Never>?
    /// The way back from a look that doesn't last: a glance, a beat of joy.
    private var back: Task<Void, Never>?
    /// A beat of joy or a failed look is up: a change of state underneath waits for it, so a reply's smile isn't cut
    /// short by the typing that stops a moment later.
    private var passing = false
    /// You're talking to it (a voice note, a talk, a call): a resting face listens.
    private var listening = false
    /// The move under way, on a spring: a change of pose lands with a little overshoot (`change`); idle life's own moves
    /// don't. `v0` is the speed it set off with, kept from a move it cut into; `settle`, when it's still.
    private var spring = LiveFaceLayer.change, v0 = 0.0, settle: CFTimeInterval = 0
    /// Every change of pose: there in about 300 ms, about 5% past, and back. (A spring of duration d and bounce 0.3 first
    /// reaches its target at 0.52 d.)
    static let change = Spring(duration: 0.58, bounce: 0.3)
    /// Both eyes narrowing for a moment while Otto thinks (Think), then open again.
    private var lid: (at: CFTimeInterval, amount: Float, close: Double, hold: Double, open: Double)?
    private static let blinkTime: CFTimeInterval = 0.24
    /// Otto thinking in its other corner (Think) now, so a cached face settles on that corner's frame.
    private(set) var across = false
    /// Something is still moving or waiting to.
    var moving: Bool { link != nil || back != nil || passing }
    /// Everything has settled and nothing is waiting to move: a cached face goes back to its frames (FaceUIView).
    var onRest: (() -> Void)?
    /// Up for a cached face's move (FaceUIView.lift). `onShown` runs once its first frame is on screen, so the cached
    /// frame under it can go; `onRest`, once its last one is. With `inStep` the first frame shows with the views'
    /// instead (a change of pose, where the cached frame under it has already changed).
    var handsOver = false, inStep = false
    var onShown: (() -> Void)?
    private var presented = false
    /// Under Reduce Motion a change cross-fades instead of moving: called just before the new face is drawn.
    var fade: () -> Void = {}
    var calm = false
    /// Idle life (blinks, glances): off under Reduce Motion and Low Power Mode.
    var lively = true
    /// Whether anyone can see it right now (the app in front, nothing fading it out); idle life waits for that.
    var seen: () -> Bool = { true }
    /// Quiet hours: a calmer resting face, never a half-shut stare (home). Coming or going while it rests, it travels
    /// there; a look under way comes back to it by itself.
    var drowse = false {
        didSet { if drowse != oldValue, lastLook?.state == .rest, to != nil, !passing, back == nil { tween(to: home) } }
    }

    /// Quiet hours, when a resting face is drowsy. ponytail: a fixed 23:00–07:00 local window; the server's own
    /// (access.json `quietHours`) isn't on the app's wire, so read it from there once it is.
    static var drowsy: Bool {
        #if DEBUG
        if UserDefaults.standard.object(forKey: "drowsy") != nil { return UserDefaults.standard.bool(forKey: "drowsy") }   // `-drowsy YES|NO`
        if CommandLine.arguments.contains("-wipeDefaults") { return false }   // shoot.sh: never the clock
        #endif
        let h = Calendar.current.component(.hour, from: .now)
        return h >= 23 || h < 7
    }
    #if DEBUG
    /// `-faceBeat glance|cheer|frown`: that, every idle beat, for recordings. With `-faceHold YES` the first one stays, for stills.
    private static let beat = UserDefaults.standard.string(forKey: "faceBeat")
    private static let held = UserDefaults.standard.bool(forKey: "faceHold")
    #endif

    override init() { super.init(); setUp() }
    override init(layer: Any) { super.init(layer: layer); setUp() }
    required init?(coder: NSCoder) { super.init(coder: coder); setUp() }

    private func setUp() {
        device = FaceGPU.device
        pixelFormat = .bgra8Unorm
        isOpaque = false
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    func show(_ look: FaceLook, listening: Bool = false) {
        guard look != lastLook || listening != self.listening else { return }
        lastLook = look
        self.listening = listening
        guard to != nil else { from = home; to = home; draw(); return }
        if passing { return }   // the beat plays out, then comes back to this
        back?.cancel(); back = nil   // a real change of state wins over a passing look
        across = false
        tween(to: home)
    }

    /// Standing still in `look` (in its other corner when `across`), as a cached face shows it: where a move it's drawn
    /// live for starts from.
    func place(_ look: FaceLook, across: Bool) {
        lastLook = look; listening = false; self.across = across
        from = Pose(u: FaceUniforms(look, across: across)); to = from
    }

    /// The face as it is when nothing passes over it. Listening is made of the renderer's own parameters, no new
    /// shape, with the Mac's numbers (otto-desktop faces.jsx): eyes a little bigger and higher, the head cocked about 17°.
    private var home: Pose {
        let look = lastLook ?? .otto
        var u = FaceUniforms(look)
        if listening, look.state == .rest {
            u.e0 = SIMD4(-0.26, 0.1, 0, 0.12); u.e1 = SIMD4(0.26, 0.1, 0, 0.12); u.er = SIMD2(0.11, 0.11)
            u.pose += SIMD3(-0.04, 0.1, 0.3)
        }
        // Drowsy: the same long eyes, 3 units lower and 8% narrower (radius into length, so just as tall), and the head
        // tilted a little toward asleep's. A pose like any other, so every move to or from it travels.
        if drowse, look.state == .rest {
            u.pose.z -= 0.06
            u.e0.y -= 0.06; u.e1.y -= 0.06
            u.e0.w += u.er.x * 0.08; u.e1.w += u.er.y * 0.08; u.er *= 0.92
        }
        return Pose(u: u)
    }

    /// Idle life (Idle), at rest, when nothing else is moving the face.
    func idle(_ move: Idle.Move) {
        guard let look = lastLook, look.state == .rest, !listening, !passing, to?.u.arc == 0 else { return }
        switch move {
        case .look(let first, let second):
            // The head turns and the eyes go with it, across the face; a deep turn mostly by the head, the near eye
            // foreshortened as the sphere carries it round.
            func turned(_ l: Idle.Look) -> FaceUniforms {
                var u = home.u
                u.pose += SIMD3(l.pitch, l.yaw, 0)
                u.eo += SIMD2(max(-0.16, min(0.16, -l.yaw * 0.6)), max(-0.12, min(0.12, l.pitch * 0.5)))
                return u
            }
            hold(turned(first), spring: first.out, for: first.hold, then: second.map { (turned($0), $0.out, $0.hold) }, back: first.out)
        case .squash: break   // the body squashes (FaceUIView.play), the eyes with it, still long
        case .wink(let left, let h):
            // One eye a short flat line: wider than tall, which the eye's own radius and a negative half length draw.
            var u = home.u
            if left { u.er.x *= 1.15; u.e0.w = 0.022 - u.er.x } else { u.er.y *= 1.15; u.e1.w = 0.022 - u.er.y }
            hold(u, spring: Idle.close, for: h, back: Idle.open)
        case .eyes(let scale, let h):
            var u = home.u
            u.er *= scale; u.e0.w *= 1.2; u.e1.w *= 1.2
            hold(u, spring: 0.3, for: h, back: 0.25)
        }
    }

    /// Otto at work (Think): eyes and head across to the visit's corner on a spring, by way of straight up (halfway
    /// between the corners) when the visit stops there, and the eyes narrowing a moment in the hold when it has one.
    func think(_ v: Think.Visit) {
        guard let look = lastLook, look.state == .working, !passing else { return }
        let corner = FaceUniforms(look, across: v.across)
        across = v.across
        back?.cancel(); back = nil
        // There at the Mac's 480 and 320 ms (a bounce-0.25 spring first reaches its target at 0.58 of its duration).
        let slide = Spring(duration: Think.travel / 0.58, bounce: 0.25)
        if v.up != nil {
            var mid = corner, other = FaceUniforms(look, across: !v.across)
            mid.e0 = (corner.e0 + other.e0) / 2; mid.e1 = (corner.e1 + other.e1) / 2; mid.er = (corner.er + other.er) / 2
            mid.pose = (corner.pose + other.pose) / 2; mid.eo = (corner.eo + other.eo) / 2
            tween(to: Pose(u: mid), spring: Spring(duration: Think.rise / 0.58, bounce: 0.25))
        } else {
            tween(to: Pose(u: corner), spring: slide)
        }
        guard v.up != nil || v.narrow != nil else { return }
        back = Task { [weak self] in
            if let up = v.up {
                try? await Task.sleep(for: .seconds(Think.rise + up))
                guard !Task.isCancelled, let self else { return }
                self.tween(to: Pose(u: corner), spring: slide)
            }
            if let n = v.narrow {
                try? await Task.sleep(for: .seconds(Think.travel + n))
                guard !Task.isCancelled, let self else { return }
                let w = Think.narrowing
                self.lid = (CACurrentMediaTime(), w.amount, w.close, w.hold, w.open); self.run()
            }
            if !Task.isCancelled { self?.back = nil }
        }
    }

    /// To `u` on a spring, held, then (by way of `then`, when there is one) back home.
    private func hold(_ u: FaceUniforms, spring: Double, for hold: Double, then next: (FaceUniforms, Double, Double)? = nil, back: Double) {
        tween(to: Pose(u: u), spring: Spring(duration: spring, bounce: 0))
        self.back?.cancel()
        self.back = Task { [weak self] in
            try? await Task.sleep(for: .seconds(spring + hold))
            if let next {
                guard !Task.isCancelled, let self else { return }
                self.tween(to: Pose(u: next.0), spring: Spring(duration: next.1, bounce: 0))
                try? await Task.sleep(for: .seconds(next.1 + next.2))
            }
            guard !Task.isCancelled, let self else { return }
            self.tween(to: self.home, spring: Spring(duration: back, bounce: 0)); self.back = nil
        }
    }

    /// From what's on screen now to `target`, so a move cut into carries on rather than jumping, at the speed it had
    /// along the new way.
    private func tween(to target: Pose, spring: Spring = LiveFaceLayer.change) {
        let now = CACurrentMediaTime()
        var carried = pose(at: now).0
        carried.u.shape = carried.u.morph > 0.5 ? carried.u.shape2 : carried.u.shape
        var v0 = 0.0
        if let from, let to, now - started < settle {
            let was = Self.flat(to.u) - Self.flat(from.u), way = Self.flat(target.u) - Self.flat(carried.u), d = (way * way).sum()
            let speed = self.spring.velocity(target: 1.0, initialVelocity: self.v0, time: now - started)
            if d > 1e-4 { v0 = min(8, max(-8, speed * Double((was * way).sum() / d))) }
        }
        from = carried
        to = target
        self.spring = spring; self.v0 = v0
        settle = spring.settlingDuration(target: 1.0, initialVelocity: v0, epsilon: 0.002)
        if calm { fade() }
        started = calm ? -1e9 : now
        run()
        if calm { draw() }
    }

    /// What a move carries, as one vector: the head's pose, the eyes' offset, places, half lengths and radii.
    private static func flat(_ u: FaceUniforms) -> SIMD16<Float> {
        SIMD16(u.pose.x, u.pose.y, u.pose.z, u.eo.x, u.eo.y, u.e0.x, u.e0.y, u.e0.w, u.e1.x, u.e1.y, u.e1.w, u.er.x, u.er.y, 0, 0, 0)
    }

    /// A look held for `hold` seconds, then back to the face's own. `passing`: a beat that a change of state waits for.
    private func glimpse(_ u: FaceUniforms, hold: Double, passing: Bool = false) {
        tween(to: Pose(u: u))
        self.passing = passing
        across = false
        back?.cancel()
        var wait = hold
        #if DEBUG
        if Self.held { wait = 3600 }
        #endif
        back = Task { [weak self, wait] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.lastLook != nil else { return }
            self.passing = false
            self.tween(to: self.home); self.back = nil
        }
    }

    /// One blink, now.
    func blink() { blinkAt = CACurrentMediaTime(); run() }

    /// Eyes and head turn a little to one side, as if something caught its eye, and come back.
    func glance() {
        guard let look = lastLook, look.state == .rest, !listening, to?.u.arc == 0 else { return }
        var u = FaceUniforms(look)
        let side: Float = Bool.random() ? 1 : -1
        u.eo += SIMD2(0.13 * side, .random(in: -0.03...0.04))
        u.pose += SIMD3(.random(in: -0.06...0.06), 0.3 * side, 0)
        glimpse(u, hold: .random(in: 0.8...1.4))
    }

    /// A beat of joy: the eyes close into smiles and the chin lifts, then it's itself again. At you, even when it lands
    /// while the face is still at work, up in a corner.
    func cheer() {
        guard let look = lastLook, look.state != .asleep, look.state != .failed else { return }
        var u = FaceUniforms(look.state == .working ? look.with(.rest) : look)
        let happy = FaceUniforms(look.with(.gpt))
        u.e0 = happy.e0; u.e1 = happy.e1; u.er = happy.er; u.arc = happy.arc
        u.pose.x -= 0.06
        glimpse(u, hold: 0.9, passing: true)
    }

    /// Something didn't go through: the failed look (eyes slanting down, head lowered) for a moment, then itself again.
    /// Asleep too: a send fails when the Mac has been out of reach a minute, which is when the face sleeps.
    func frown() {
        guard let look = lastLook else { return }
        glimpse(FaceUniforms(look.with(.failed)), hold: 1.5, passing: true)
    }

    /// Draws one settled frame, and keeps a blink (now and then a glance) coming while it's on screen.
    func onScreen(_ on: Bool) {
        blinkTimer?.cancel()
        link?.invalidate(); link = nil
        guard on else {
            // Gone mid-glance: it comes back looking ahead, not still turned aside.
            back?.cancel(); passing = false
            if lastLook != nil { from = home; to = home }
            return
        }
        draw()
        guard lively else { return }
        blinkTimer = Task { [weak self] in
            var n = 0
            while !Task.isCancelled {
                let drowsy = self?.drowse ?? false
                try? await Task.sleep(for: .seconds(Double.random(in: 2.6...5.4) * (drowsy ? 1.6 : 1)))
                guard let self else { return }
                guard !Task.isCancelled, self.seen(), !self.passing, self.lastLook?.state != .needs, self.to?.u.arc == 0 else { continue }
                n += 1
                #if DEBUG
                if let beat = Self.beat { if beat == "cheer" { self.cheer() } else if beat == "frown" { self.frown() } else { self.glance() }; continue }
                #endif
                // Mostly a blink; about one beat in six a look to one side, never while drowsy. Otto's own looks are Idle's.
                if !drowsy, n % 3 == 0, Bool.random(), self.lastLook?.solid != .sphere { self.glance() } else { self.blinkAt = CACurrentMediaTime(); self.run() }
            }
        }
    }

    private func run() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick() { draw() }

    private func pose(at now: CFTimeInterval) -> (Pose, busy: Bool) {
        guard let from, let to else { return (Pose(u: FaceUniforms(.otto)), false) }
        func lerp<V: SIMD>(_ a: V, _ b: V, _ k: Float) -> V where V.Scalar == Float { a + (b - a) * k }
        // k runs a little past 1 and back as a change lands; p is held to 0–1, for what mustn't overshoot.
        let t = now - started
        let k = t >= settle ? 1 : Float(spring.value(target: 1.0, initialVelocity: v0, time: t)), p = min(1, max(0, k))
        let blink = Float((now - blinkAt) / Self.blinkTime)
        var lids: Float = 0, lidding = false
        if let lid {
            let t = now - lid.at, s = { (x: Double) in Float(x * x * (3 - 2 * x)) }
            lidding = t < lid.close + lid.hold + lid.open
            lids = lid.amount * (t < lid.close ? s(t / lid.close) : t < lid.close + lid.hold ? 1 : lidding ? s(1 - (t - lid.close - lid.hold) / lid.open) : 0)
        }
        var v = to.u
        v.albedo = lerp(from.u.albedo, to.u.albedo, p); v.eo = lerp(from.u.eo, to.u.eo, k); v.pose = lerp(from.u.pose, to.u.pose, k)
        v.shape = from.u.shape; v.shape2 = to.u.shape
        v.morph = from.u.shape == to.u.shape ? 0 : p
        var close: Float
        if from.u.arc == to.u.arc {
            v.e0 = lerp(from.u.e0, to.u.e0, k); v.e1 = lerp(from.u.e1, to.u.e1, k); v.er = lerp(from.u.er, to.u.er, k); v.arc = to.u.arc
            close = from.close * (1 - p)
            v.bend = from.u.bend + (1 - from.u.bend) * p
        } else {
            // The eye goes through a flat line: a capsule closes into it, an arc straightens into it.
            let s = p * p * (3 - 2 * p), out = s < 0.5, q = out ? s * 2 : s * 2 - 1
            let side = out ? from : to, t = out ? q : 1 - q, isArc = side.u.arc != 0
            let hasCapsule = from.u.arc == 0 || to.u.arc == 0
            let capsule = from.u.arc == 0 ? from : to.u.arc == 0 ? to : from
            func line(_ e: SIMD4<Float>, _ r: Float) -> (w: Float, r: Float) {   // sized to match a fully closed capsule exactly
                guard hasCapsule else { return (e.w, r) }
                let h = (e.w + r) * 0.2
                return (r * 1.25 - h, h)
            }
            func eye(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ e: SIMD4<Float>, _ cap: SIMD4<Float>, _ r: Float) -> SIMD4<Float> {
                let xy = lerp(SIMD2(a.x, a.y), SIMD2(b.x, b.y), s), w = line(cap, r).w
                return SIMD4(xy.x, xy.y, e.z, isArc ? e.w + (w - e.w) * t : e.w)
            }
            v.e0 = eye(from.u.e0, to.u.e0, side.u.e0, capsule.u.e0, capsule.u.er.x)
            v.e1 = eye(from.u.e1, to.u.e1, side.u.e1, capsule.u.e1, capsule.u.er.y)
            let lr = (line(capsule.u.e0, capsule.u.er.x).r, line(capsule.u.e1, capsule.u.er.y).r)
            v.er = isArc ? SIMD2(side.u.er.x + (lr.0 - side.u.er.x) * t, side.u.er.y + (lr.1 - side.u.er.y) * t) : side.u.er
            v.arc = side.u.arc
            close = isArc ? 0 : out ? from.close + (1 - from.close) * q : 1 - q
            v.bend = !isArc ? 1 : out ? from.u.bend * (1 - q) : q
        }
        let blinking = blink >= 0 && blink < 1
        v.b = max(close, v.arc == 0 ? max(blinking ? sin(.pi * blink) : 0, lids) : 0)
        return (Pose(u: v, close: close), t < settle || blinking || lidding)
    }

    private func draw() {
        if inFlight { redraw = true; return }   // the settled frame must not be the one dropped
        redraw = false
        guard to != nil, drawableSize.width > 0, let drawable = nextDrawable(),
              let buffer = FaceGPU.queue?.makeCommandBuffer() else { return }
        let (p, busy) = pose(at: CACurrentMediaTime())
        var u = p.u
        u.n = busy && !handsOver ? motionSamples : 4   // a small face is cheap at full quality, and shows every jag without it
        u.res = Float(drawableSize.width)
        FaceGPU.encode(u, into: drawable.texture, on: buffer)
        // A cached face drawn live for a move: it's laid over its frame, and that frame goes once the first live one is
        // on screen and comes back once the last one is, the same picture both times, so nothing waits on the GPU. Only
        // a change of pose shows its first frame in step with the views.
        let first = !presented
        presented = true
        presentsWithTransaction = handsOver && first && inStep
        let shownLater = handsOver && first && !inStep, restLater = handsOver && !busy
        if !presentsWithTransaction { buffer.present(drawable) }
        inFlight = true
        let start = CACurrentMediaTime()
        buffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.inFlight = false
                    if busy, CACurrentMediaTime() - start > 0.024 { self.motionSamples = 1 }
                    if self.redraw { self.draw() }
                    // About two frames on, that frame is on screen: the cached frame under it can go, or come back.
                    guard shownLater || restLater else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.034) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            if shownLater { self.onShown?() }
                            if restLater, !self.moving { self.onRest?() }
                        }
                    }
                }
            }
        }
        buffer.commit()
        if presentsWithTransaction { buffer.waitUntilScheduled(); drawable.present(); onShown?() }
        if !busy { link?.invalidate(); link = nil }
    }
}

// MARK: - The view

/// A face at any size, with the mockup's motion. Cached frames unless `live`, drawn live while they move.
final class FaceUIView: UIView {
    private let driftLayer = CALayer(), wiggleLayer = CALayer(), bodyLayer = CALayer(), imageLayer = CALayer(), ringLayer = CALayer(), ringMask = CALayer(), badgeLayer = CALayer()
    private var liveLayer: LiveFaceLayer?
    private var shown: (look: FaceLook, size: CGFloat, live: Bool, drift: Bool, listening: Bool)?
    private var frames: FaceFrames?
    /// Where the loops are: read off the clock, so a face that's reconfigured or mounted again carries on where it was,
    /// and two faces of one look (the header's Otto and the contact card's, handed over in the zoom) move as one.
    /// Different looks keep their own offsets, so a row of faces doesn't breathe in step.
    private var phase: Double { CACurrentMediaTime() + Double(UInt(bitPattern: shown?.look.with(.rest).hashValue ?? 0) % 500) / 100 }
    var ring: UIColor = .systemBackground { didSet { if ring != oldValue { paint() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(driftLayer)
        driftLayer.addSublayer(wiggleLayer)
        wiggleLayer.addSublayer(bodyLayer)
        wiggleLayer.addSublayer(badgeLayer)
        bodyLayer.addSublayer(ringLayer)
        bodyLayer.addSublayer(imageLayer)
        ringLayer.mask = ringMask
        NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(restart), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retryBlank), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: FaceUIView, _: UITraitCollection) in v.buildBadge(); v.paint() }
    }
    required init?(coder: NSCoder) { fatalError() }
    private var calm: Bool { UIAccessibility.isReduceMotionEnabled }
    /// Idle life (breathing, blinks, glances, drift) on top of what says its state; off in Low Power Mode too.
    private var lively: Bool { !calm && !ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// The joys asked for so far: a change is a beat. Nil until the first, which is only where it starts.
    private var beats: Int?
    /// In front and not faded out (the header's face under the contact card is there at no opacity).
    private var visible: Bool {
        guard window != nil, UIApplication.shared.applicationState == .active else { return false }
        var v: UIView? = self
        while let u = v { if u.isHidden || u.alpha < 0.01 { return false }; v = u.superview }
        return true
    }
    private var scale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }

    func configure(look: FaceLook, size: CGFloat, live: Bool, drift: Bool, ringed: Bool, listening: Bool = false) {
        ringLayer.isHidden = !ringed
        guard shown?.look != look || shown?.size != size || shown?.live != live || shown?.drift != drift || shown?.listening != listening else { return }
        let was = shown, sameFace = was?.live == true && live && was?.size == size
        // A cached face's change of pose is drawn live, from the pose it shows (move). In Low Power Mode and under Reduce
        // Motion its new frames cross-fade in instead (a live face fades its own, LiveFaceLayer.fade).
        // Only the same face in a new pose moves (not another pip's, nor a recoloured one: those just change).
        let moves = lively && !live && was?.live == false && was?.size == size && visible && was?.look.with(look.state) == look
        if !lively, !live, was?.look != nil, was?.look != look { crossFade() }
        if !moves { drop() }
        shown = (look, size, live, drift, listening)
        let box = CGRect(x: 0, y: 0, width: size, height: size)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [driftLayer, wiggleLayer, badgeLayer, imageLayer, ringLayer, ringMask] { l.frame = box }
        bodyLayer.bounds = box
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: look.state == .asleep ? 0.98 : 0.5)   // breathes from where it sits
        bodyLayer.position = CGPoint(x: size / 2, y: size * bodyLayer.anchorPoint.y)
        if live { startLive(look, size: size, sameFace: sameFace) } else {
            stopLive()
            if moves, let was, was.look != look { move(from: was.look) { $0.show(look) } }
            loadFrames(look, size: size)
        }
        buildBadge()
        CATransaction.commit()
        restart()
    }

    private func startLive(_ look: FaceLook, size: CGFloat, sameFace: Bool) {
        let l = liveLayer ?? {
            let l = LiveFaceLayer()
            bodyLayer.addSublayer(l)
            liveLayer = l
            return l
        }()
        imageLayer.isHidden = true
        l.calm = !lively
        l.lively = lively
        l.seen = { [weak self] in self?.visible ?? false }
        l.fade = { [weak self] in self?.crossFade() }
        l.frame = CGRect(x: 0, y: 0, width: size, height: size)
        l.contentsScale = scale
        l.drawableSize = CGSize(width: size * scale, height: size * scale)
        l.drowse = LiveFaceLayer.drowsy && look.state == .rest   // before show, so a change of pose heads for the night face
        l.show(look, listening: shown?.listening ?? false)
        if !sameFace { l.onScreen(window != nil) }
    }

    /// Reduce Motion: the face as it was, laid over the new one and faded out. An explicit animation: this often runs
    /// inside configure's transaction, whose actions are off.
    private func crossFade() {
        guard window != nil, let old = snapshotView(afterScreenUpdates: false) else { return }
        addSubview(old)
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1; a.toValue = 0; a.duration = 0.2
        old.layer.opacity = 0
        old.layer.add(a, forKey: "fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { old.removeFromSuperview() }
    }

    private func stopLive() {
        guard liveLayer != nil else { return }
        liveLayer?.onScreen(false)
        liveLayer?.removeFromSuperlayer()
        liveLayer = nil
        imageLayer.isHidden = false
    }

    /// A cached face's live layer, up only for the length of a move.
    private var mover: LiveFaceLayer?

    /// Something moves the face. A live face draws it; a cached one is drawn live for the move, from the pose its frame
    /// shows (`from`, or the one it's in), and goes back to its frames once it settles (land), or at once when nothing
    /// moved after all. Only while it can be seen, and not in Low Power Mode or under Reduce Motion.
    private func move(from look: FaceLook? = nil, _ f: (LiveFaceLayer) -> Void) {
        if let liveLayer { f(liveLayer); return }
        guard lively, visible, let s = shown, !s.live else { return }
        let l = mover ?? lift(look ?? s.look, inStep: look != nil)
        f(l)
        if !l.moving, !thinks { land() }
    }

    /// A cached face handed to a live layer standing in `look`, as its frame shows it, laid over that frame until its
    /// first frame is on screen. `inStep`: a change of pose, whose cached frame has already changed under it, so the
    /// first live frame shows with the views and the frame goes at once.
    private func lift(_ look: FaceLook, inStep: Bool) -> LiveFaceLayer {
        let l = LiveFaceLayer(), size = shown?.size ?? 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        l.handsOver = true; l.inStep = inStep
        l.lively = false   // no blinks of its own: it's only up for a move
        l.seen = { [weak self] in self?.visible ?? false }
        l.frame = CGRect(x: 0, y: 0, width: size, height: size)
        l.contentsScale = scale
        l.drawableSize = CGSize(width: size * scale, height: size * scale)
        l.place(look, across: across)
        bodyLayer.addSublayer(l)
        mover = l
        l.onShown = { [weak self, weak l] in
            guard let self, let l, self.mover === l else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.imageLayer.isHidden = true
            CATransaction.commit()
            self.imageLayer.removeAnimation(forKey: "blink")
        }
        l.onScreen(true)
        // Thinking, it stays up between corners: a settled live layer draws nothing, and lifting costs a new layer.
        l.onRest = { [weak self, weak l] in if let self, self.mover === l, !self.thinks { self.land() } }
        return l
    }

    /// The move has settled: the cached frame of where it ended, in the frame the live one stops. With the frames still
    /// rendering, it waits for them (apply).
    private func land() {
        guard let l = mover, let f = frames else { return }
        across = l.across && f.across != nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.contents = across ? f.across : f.rest
        imageLayer.isHidden = false
        l.onRest = nil; l.onShown = nil; l.onScreen(false); l.removeFromSuperlayer()
        CATransaction.commit()
        mover = nil
        animateBlink()
    }

    /// The move stops where it is: back to the frames, no landing.
    private func drop() {
        guard let l = mover else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.onRest = nil; l.onShown = nil; l.onScreen(false); l.removeFromSuperlayer()
        imageLayer.isHidden = false
        across = false
        if let f = frames { imageLayer.contents = f.rest }
        CATransaction.commit()
        mover = nil
    }

    /// Low Power Mode on or off; posted on any thread.
    @objc nonisolated private func powerChanged() { Task { @MainActor in self.restart() } }

    /// A face asked for while the app was in the background couldn't be drawn; now it can.
    @objc private func retryBlank() {
        if frames == nil, let s = shown, !s.live { loadFrames(s.look, size: s.size) }
    }

    private func loadFrames(_ look: FaceLook, size: CGFloat) {
        let px = max(1, Int((size * scale).rounded()))
        if let f = FaceCache.cached(look, px: px) { apply(f); return }
        frames = nil
        FaceCache.load(look, px: px) { [weak self] f in
            guard let self, self.shown?.look == look, self.shown?.size == size else { return }
            self.apply(f)
        }
    }

    private func apply(_ f: FaceFrames) {
        frames = f
        across = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.contents = f.rest
        ringMask.contents = f.halo
        CATransaction.commit()
        animateBlink()
        if let m = mover, !m.moving { land() }
    }

    private func paint() {
        ringLayer.backgroundColor = ring.resolvedColor(with: traitCollection).cgColor
        buildBadge()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { restart() } else { idle?.cancel(); drop() }
        liveLayer?.onScreen(window != nil)
    }

    override func layoutSubviews() { super.layoutSubviews(); paint() }

    // MARK: Motion

    @objc private func restart() {
        guard let shown else { return }
        if !lively { drop() }
        // Not the hop: a reply lands as the face goes from working to rest, often in a later update than the hop's.
        driftLayer.removeAllAnimations(); bodyLayer.removeAllAnimations(); wiggleLayer.removeAnimation(forKey: "wiggle")
        animateBlink()
        startIdle()
        let drowsy = LiveFaceLayer.drowsy && shown.look.state == .rest
        if let l = liveLayer {
            l.calm = !lively   // Low Power Mode and Reduce Motion: a change cross-fades
            l.drowse = drowsy   // a look, not motion: under Reduce Motion too
            if l.lively != lively { l.lively = lively; l.onScreen(window != nil) }
        }
        guard !calm else { return }
        if shown.drift && lively { driftLayer.add(alternating("transform.translation", to: CGSize(width: 1.5, height: -2), 5, phase), forKey: "drift") }
        switch shown.look.state {
        // A face big enough to be the one you look at breathes while it rests, slower when drowsy.
        case .rest where lively && shown.size >= 56:
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.toValue = 1.016; a.duration = drowsy ? 2.6 : 1.9; a.autoreverses = true
            bodyLayer.add(looped(a, phase), forKey: "breathe")
        // Otto thinking moves from corner to corner instead (Think); in Low Power Mode it bobs, as before.
        case .working where !thinks: bodyLayer.add(alternating("transform.translation.y", to: -shown.size * 0.03, 0.7, phase), forKey: "bob")
        case .asleep:
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.toValue = 1.035; a.duration = 1.7; a.autoreverses = true
            bodyLayer.add(looped(a, phase), forKey: "breathe")
        case .needs:
            let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let deg = CGFloat.pi / 180
            a.values = [0, 0, -5 * deg, 4 * deg, -2 * deg, 0]
            a.keyTimes = [0, 0.82, 0.86, 0.91, 0.95, 1]
            a.duration = 4.5
            wiggleLayer.add(looped(a, phase), forKey: "wiggle")
        default: break
        }
    }

    private func animateBlink() {
        imageLayer.removeAnimation(forKey: "blink")
        // Not while thinking: the loop would hold the first corner's still over the other's.
        guard let f = frames, f.blink.count == 3, lively, shown?.live == false, !thinks else { return }
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = [f.rest, f.blink[0], f.blink[1], f.blink[2], f.blink[1], f.blink[0], f.rest]
        a.keyTimes = [0, 0.94, 0.95, 0.96, 0.97, 0.98, 0.99, 1]
        a.calculationMode = .discrete
        a.duration = 5.2
        imageLayer.add(looped(a, phase), forKey: "blink")
    }

    /// A new count is one blink.
    func blink(_ n: Int) {
        defer { blinked = n }
        if let last = blinked, n != last { liveLayer?.blink() }
    }
    private var blinked: Int?

    /// A new joy is a beat: the eyes close into smiles. (The hop that goes with it is SwiftUI's, `.hop`.)
    func beat(joys: Int) {
        defer { beats = joys }
        if let last = beats, joys != last { move { $0.cheer() } }
    }

    // MARK: Idle life

    private var idle: Task<Void, Never>?
    /// Otto at work, moving between its corners (Think): Otto only, and not under Reduce Motion or in Low Power Mode.
    private var thinks: Bool { lively && shown?.look.solid == .sphere && shown?.look.state == .working }
    /// Which corner a cached face's frames show now.
    private var across = false

    /// Otto's idle life (Idle) while it rests, and its thinking (Think) while it works: off for a pip, in any other pose,
    /// while listening at rest, at night at rest, under Reduce Motion and in Low Power Mode, and skipped while it can't
    /// be seen (the app behind, the face faded out).
    private func startIdle() {
        idle?.cancel(); idle = nil
        guard let s = shown, s.look.solid == .sphere, lively, window != nil else { return }
        let seed = Idle.seed(s.look)
        if thinks {
            // Into the corner the clock is on, without replaying that visit's stop or narrowing.
            let v = Think.now(CACurrentMediaTime(), seed: seed)
            think(Think.Visit(at: v.at, across: v.across, up: nil, narrow: nil))
            idle = Task { [weak self] in
                var t = CACurrentMediaTime()
                while !Task.isCancelled {
                    let v = Think.next(after: t, seed: seed)
                    t = v.at
                    try? await Task.sleep(for: .seconds(max(0, v.at - CACurrentMediaTime())))
                    guard !Task.isCancelled, let self else { return }
                    if self.visible { self.think(v) }
                }
            }
            return
        }
        guard s.look.state == .rest, !s.listening else { return }
        idle = Task { [weak self] in
            var t = CACurrentMediaTime()
            while !Task.isCancelled {
                let (at, move) = Idle.next(after: t, seed: seed)
                t = at
                try? await Task.sleep(for: .seconds(max(0, at - CACurrentMediaTime())))
                guard !Task.isCancelled, let self else { return }
                if self.visible, !LiveFaceLayer.drowsy { self.play(move) }
            }
        }
    }

    /// One idle move, drawn live at every size (LiveFaceLayer.idle); the squash only squashes the body.
    private func play(_ m: Idle.Move) {
        guard let s = shown else { return }
        guard case .squash = m else { move { $0.idle(m) }; return }
        // 8% wider and shorter, standing where it sat, and back past it a little before it settles.
        let d = Idle.squashTime, times: [NSNumber] = [0, 0.22, 0.55, 0.8, 1]
        for (key, values) in [("transform.scale.x", [0, 0.08, -0.025, 0.008, 0]), ("transform.scale.y", [0, -0.08, 0.025, -0.008, 0]),
                              ("transform.translation.y", [0, 0.04, -0.0125, 0.004, 0].map { $0 * s.size })] {
            let a = CAKeyframeAnimation(keyPath: key)
            a.values = values; a.keyTimes = times; a.duration = d; a.isAdditive = true
            a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut),
                                 CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            bodyLayer.add(a, forKey: "squash-" + key)
        }
    }

    /// One visit of Otto's thinking (Think), drawn live at every size. A cached face already in that corner with no
    /// narrowing to do stays on its frame.
    private func think(_ v: Think.Visit) {
        if liveLayer == nil, mover == nil, v.across == across, v.up == nil, v.narrow == nil { return }
        move { $0.think(v) }
    }

    /// A new count is something that didn't go through: the failed look, briefly.
    func frown(_ n: Int) {
        defer { frowns = n }
        if let last = frowns, n != last { move { $0.frown() } }
    }
    private var frowns: Int?

    private func looped<A: CAAnimation>(_ a: A, _ offset: Double) -> A {
        a.repeatCount = .infinity
        a.timeOffset = offset
        a.isRemovedOnCompletion = false   // survives the app going to the background
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        if a is CAKeyframeAnimation { a.timingFunction = nil }
        return a
    }

    private func alternating(_ key: String, to: Any, _ duration: Double, _ offset: Double) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: key)
        a.toValue = to
        a.duration = duration
        a.autoreverses = true
        return looped(a, offset)
    }

    // MARK: Badges (style.css, in the face's 100-unit box)

    /// The pose the badge was built for: when it changes, the old badge goes and the new one comes, never popping.
    private var badged: FaceState?

    private func buildBadge() {
        guard let shown else { return }
        let state = shown.look.state, changed = badged != nil && badged != state && window != nil
        badged = state
        let u = shown.size / 100
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if changed, let old = badgeLayer.sublayers, !old.isEmpty {
            let gone = CALayer()
            gone.bounds = badgeLayer.bounds; gone.anchorPoint = badgeLayer.anchorPoint; gone.position = badgeLayer.position
            old.forEach { gone.addSublayer($0) }
            wiggleLayer.addSublayer(gone)
            gone.opacity = 0
            gone.add(badgeFade(in: false), forKey: "fade")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { gone.removeFromSuperlayer() }
        } else { badgeLayer.sublayers?.forEach { $0.removeFromSuperlayer() } }
        // Each badge grows and shrinks about its own middle, in the 100-unit box.
        let mid = switch state {
        case .working: CGPoint(x: 80, y: 5)
        case .needs: CGPoint(x: 86, y: 15)
        case .gpt: CGPoint(x: 86, y: 86)
        default: CGPoint(x: 82, y: 12)   // the z
        }
        badgeLayer.anchorPoint = CGPoint(x: mid.x / 100, y: mid.y / 100)
        badgeLayer.position = CGPoint(x: mid.x * u, y: mid.y * u)
        CATransaction.commit()
        func scaled(_ p: CGPath) -> CGPath { var t = CGAffineTransform(scaleX: u, y: u); return p.copy(using: &t) ?? p }
        func shape(_ p: CGPath, fill: UIColor?, stroke: UIColor? = nil, width: CGFloat = 0) -> CAShapeLayer {
            let s = CAShapeLayer()
            s.path = scaled(p)
            s.fillColor = (fill?.resolvedColor(with: traitCollection) ?? .clear).cgColor
            s.strokeColor = (stroke?.resolvedColor(with: traitCollection) ?? .clear).cgColor
            s.lineWidth = width * u
            s.lineCap = .round; s.lineJoin = .round
            badgeLayer.addSublayer(s)
            return s
        }
        func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil) }
        let dark = traitCollection.userInterfaceStyle == .dark
        switch shown.look.state {
        case .working:
            let pill = CGPath(roundedRect: CGRect(x: 60, y: -6, width: 40, height: 22), cornerWidth: 11, cornerHeight: 11, transform: nil)
            _ = shape(pill, fill: dark ? UIColor(rgb: 0x3A3A3C) : .white, stroke: UIColor.black.withAlphaComponent(0.08), width: 1)
            for (i, x) in [71, 80, 89].map(CGFloat.init).enumerated() {
                let dot = shape(disc(x, 5, 2.7), fill: dark ? UIColor(rgb: 0xD1D1D6) : UIColor(rgb: 0x8A8A90))
                if !calm { dot.add(Self.dotPulse(delay: Double(i) * 0.18), forKey: "dot") } else { dot.opacity = 0.6 }
            }
        case .needs:
            _ = shape(disc(86, 15, 13), fill: ring, stroke: ring, width: 8)
            _ = shape(disc(86, 15, 13), fill: UIColor(rgb: 0xFF6A00))
            _ = shape(CGPath(roundedRect: CGRect(x: 84.4, y: 7.5, width: 3.2, height: 9), cornerWidth: 1.6, cornerHeight: 1.6, transform: nil), fill: .white)
            _ = shape(disc(86, 21.5, 1.9), fill: .white)
        case .gpt:
            _ = shape(disc(86, 86, 13), fill: ring, stroke: ring, width: 8)
            _ = shape(disc(86, 86, 13), fill: UIColor(rgb: 0x46526B))
            let swap = CGMutablePath()
            swap.addLines(between: [CGPoint(x: 79.5, y: 83.5), CGPoint(x: 91.5, y: 83.5), CGPoint(x: 88.5, y: 80.5)])
            swap.addLines(between: [CGPoint(x: 92.5, y: 88.5), CGPoint(x: 80.5, y: 88.5), CGPoint(x: 83.5, y: 91.5)])
            _ = shape(swap, fill: nil, stroke: .white, width: 1.9)
        case .asleep:
            let z = Self.zPath()
            for i in 0..<3 {
                let l = shape(z, fill: shown.look.tint)
                l.opacity = 0
                if calm {
                    if i == 0 { l.opacity = 0.7 }
                } else {
                    l.add(Self.zee(delay: Double(i) * 1.05, unit: u), forKey: "zee")
                }
            }
        default: break
        }
        if changed, badgeLayer.sublayers?.isEmpty == false { badgeLayer.add(badgeFade(in: true), forKey: "fade") }
    }

    /// A badge coming or going over 180 ms: faded, and scaled from or to 70% unless in Low Power Mode or under Reduce
    /// Motion, where it only fades.
    private func badgeFade(in coming: Bool) -> CAAnimation {
        let fade = CABasicAnimation(keyPath: "opacity"), grow = CABasicAnimation(keyPath: "transform.scale")
        fade.fromValue = coming ? 0 : 1; fade.toValue = coming ? 1 : 0
        grow.fromValue = coming ? 0.7 : 1; grow.toValue = coming ? 1 : 0.7
        let g = CAAnimationGroup()
        g.animations = lively ? [fade, grow] : [fade]
        g.duration = 0.18
        g.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
        return g
    }

    /// style.css @keyframes dots.
    static func dotPulse(delay: Double, duration: Double = 1.1) -> CAAnimation {
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0.3, 1, 0.3, 0.3]
        a.keyTimes = [0, 0.3, 0.6, 1]
        a.duration = duration
        a.repeatCount = .infinity
        a.beginTime = CACurrentMediaTime() + delay
        a.fillMode = .backwards
        a.isRemovedOnCompletion = false
        return a
    }

    /// style.css @keyframes zee.
    private static func zee(delay: Double, unit: CGFloat) -> CAAnimation {
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0]; fade.keyTimes = [0, 0.25, 1]
        let move = CABasicAnimation(keyPath: "transform.translation")
        move.fromValue = CGSize(width: 0, height: 4 * unit); move.toValue = CGSize(width: 8 * unit, height: -16 * unit)
        let g = CAAnimationGroup()
        g.animations = [fade, move]
        g.duration = 3.2
        g.repeatCount = .infinity
        g.beginTime = CACurrentMediaTime() + delay
        g.fillMode = .backwards
        g.isRemovedOnCompletion = false
        g.timingFunction = CAMediaTimingFunction(name: .easeIn)
        return g
    }

    /// The letter as a path, so it stays crisp at every size: 800-weight rounded, 24 units, baseline at (74, 22).
    private static func zPath() -> CGPath {
        let base = UIFont.systemFont(ofSize: 24, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 24) } ?? base
        var ch: UniChar = 122, glyph: CGGlyph = 0
        CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)
        var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 74, ty: 22)   // glyphs are y-up
        return CTFontCreatePathForGlyph(font, glyph, &t) ?? CGMutablePath()
    }
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// One face. `ringed` cuts the group picture's outline around it; `ring` is the colour behind it.
struct FaceView: UIViewRepresentable {
    let look: FaceLook
    let size: CGFloat
    var live = false
    var drift = false
    var ringed = false
    var ring: UIColor = .systemBackground
    /// Bump for a beat of joy (a job merged, a poke): the eyes smile. Pair it with `.hop`.
    var joys = 0
    /// Bump for one blink now (the launch's face, once it has landed). Live faces only.
    var blinks = 0
    /// You're talking to it: a resting face listens (eyes taller, head cocked). Live faces only.
    var listening = false
    /// Bump when something didn't go through (a send): the failed look, briefly.
    var fails = 0

    func makeUIView(context: Context) -> FaceUIView { FaceUIView() }
    func updateUIView(_ v: FaceUIView, context: Context) {
        v.ring = ring
        v.configure(look: look, size: size, live: live, drift: drift, ringed: ringed, listening: listening)
        v.beat(joys: joys)
        v.blink(blinks)
        v.frown(fails)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: FaceUIView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

extension View {
    /// A happy beat, once for each new hop (a reply landed) and bigger for each new joy (a job merged, a poke): up off
    /// where it sits and down, with a smaller second bounce, like something light landing, over in about half a
    /// second. Where there's no room above (the thread's header, right under the status bar) it pops in place
    /// instead, growing from that top edge. Not under Reduce Motion, where the smile alone says it.
    func hop(hops: Int, joys: Int = 0, size: CGFloat, roomAbove: Bool = true) -> some View {
        modifier(Hop(hops: hops, joys: joys, size: size, lift: roomAbove))
    }
}

private struct Hop: ViewModifier {
    let hops: Int, joys: Int, size: CGFloat, lift: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: still ? 0 : hops) { v, k in beat(v, k) } keyframes: { _ in bounce(0.1) }
            .keyframeAnimator(initialValue: CGFloat(0), trigger: still ? 0 : joys) { v, k in beat(v, k) } keyframes: { _ in bounce(0.15) }
    }

    /// `k` is the share of the face's size: that far up, or that much bigger at 60% of it.
    private func beat(_ v: some View, _ k: CGFloat) -> some View {
        v.offset(y: lift ? -k * size : 0).scaleEffect(lift ? 1 : 1 + k * 0.6, anchor: .top)
    }

    private func bounce(_ h: CGFloat) -> KeyframeTrack<CGFloat, CGFloat, some KeyframeTrackContent<CGFloat>> {
        KeyframeTrack {
            CubicKeyframe(h, duration: 0.18)
            CubicKeyframe(0, duration: 0.16)
            CubicKeyframe(h * 0.25, duration: 0.1)
            CubicKeyframe(0, duration: 0.11)
        }
    }
}

/// A group's picture: faces blobbed in a loose cluster, never a row, Otto largest and on top.
struct GroupFace: View {
    let id: String
    let members: [FaceLook]
    /// Otto is always a member; the rest are the first two pips.
    let otto: FaceLook?
    let size: CGFloat
    var ring: UIColor = .systemBackground

    /// style.css's three clusters, per face: scale, x, y. Picked by the group's id so a picture never reshuffles.
    private static let clusters: [[(k: CGFloat, x: CGFloat, y: CGFloat)]] = [
        [(0.46, 0, 0.46), (0.44, 0.56, 0.52), (0.66, 0.18, 0)],
        [(0.46, 0.52, 0), (0.44, 0, 0.20), (0.60, 0.22, 0.40)],
        [(0.42, 0.06, 0), (0.46, 0.54, 0.12), (0.62, 0.14, 0.38)],
    ]

    var body: some View {
        let cluster = Self.clusters[id.utf8.reduce(0) { ($0 + Int($1)) % 3 }]
        let pips = Array(members.prefix(2))
        ZStack(alignment: .topLeading) {
            ForEach(Array(pips.enumerated()), id: \.offset) { i, look in slot(look, cluster[i]) }
            if let otto { slot(otto, cluster[2]) }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func slot(_ look: FaceLook, _ s: (k: CGFloat, x: CGFloat, y: CGFloat)) -> some View {
        FaceView(look: look, size: (size * s.k).rounded(), drift: true, ringed: true, ring: ring)
            .frame(width: (size * s.k).rounded(), height: (size * s.k).rounded())
            .offset(x: size * s.x, y: size * s.y)
    }
}

/// The three pulsing dots beside an activity line.
struct TypingDots: UIViewRepresentable {
    var dot: CGFloat = 7
    var gap: CGFloat = 4

    final class Dots: UIView {
        var dot: CGFloat = 7, gap: CGFloat = 4
        private var layers: [CALayer] = []
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            layers.forEach { $0.removeFromSuperlayer() }
            layers = (0..<3).map { i in
                let l = CALayer()
                l.frame = CGRect(x: CGFloat(i) * (dot + gap), y: 0, width: dot, height: dot)
                l.cornerRadius = dot / 2
                l.backgroundColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection).cgColor
                if UIAccessibility.isReduceMotionEnabled { l.opacity = 0.6 } else { l.add(FaceUIView.dotPulse(delay: Double(i) * 0.18), forKey: "dot") }
                layer.addSublayer(l)
                return l
            }
        }
    }

    func makeUIView(context: Context) -> Dots { let v = Dots(); v.dot = dot; v.gap = gap; return v }
    func updateUIView(_ v: Dots, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Dots, context: Context) -> CGSize? { CGSize(width: dot * 3 + gap * 2, height: dot) }
}

#if DEBUG
/// The one runnable check for idle life: an hour of Idle's schedule for a few looks. Moves never overlap and start 5
/// to 11 s apart, a move is on about one moment in six, every kind turns up, ordinary turns stay within 15° to 25° and
/// deep ones within 28° to 38°, no turn goes past where an eye stays 80% of its resting height (38° to a side, 20° up,
/// 32° down), no move makes the eyes smaller, and a face that starts watching late gets the same moves as one that
/// watched all along. Then an hour of Think's: corners alternate, holds vary around 1.3 s, stops and narrowings stay in
/// their share and place, and late faces agree there too.
/// Run with `-idleCheck`; it asserts and prints "idle check ok".
enum IdleCheck {
    static func run() {
        let d = Float.pi / 180
        for look in [FaceLook.otto, .otto.with(.working), FaceLook(solid: .sphere, colour: "#FF7C1A", state: .rest)] {
            let seed = Idle.seed(look)
            var t = 0.0, moves: [(at: Double, move: Idle.Move)] = []
            while t < 3600 { let m = Idle.next(after: t, seed: seed); moves.append(m); t = m.at }
            for (a, b) in zip(moves, moves.dropFirst()) {
                assert(a.at + a.move.duration < b.at, "moves overlap at \(a.at)")
                assert(b.at - a.at > 5 && b.at - a.at < 11, "moves \(b.at - a.at) s apart")
            }
            let busy = moves.map(\.move.duration).reduce(0, +) / 3600
            assert(busy > 0.1 && busy < 0.3, "moving \(busy) of the time")
            var kinds = Set<String>()
            for m in moves.map(\.move) {
                switch m {
                case .look(let a, let b):
                    for l in [a] + (b.map { [$0] } ?? []) {
                        // Measured on the renderer: past these an eye drops under 80% of its resting height on screen.
                        assert(abs(l.yaw) <= 38 * d && l.pitch <= 20 * d && l.pitch >= -32 * d, "a look of \(l.yaw / d)°, \(l.pitch / d)°")
                        let turn = max(abs(l.yaw), abs(l.pitch))
                        assert(turn <= 26 * d || turn >= 28 * d, "a look of \(turn / d)°, between ordinary and deep")
                        kinds.insert(turn >= 28 * d ? "deep" : l.pitch < 0 && abs(l.yaw) < 7 * d ? "down" : "look")
                    }
                case .squash: kinds.insert("squash")
                case .wink: kinds.insert("wink")
                case .eyes(let k, _): assert(k > 1, "eyes \(k)× their size"); kinds.insert("wide")
                }
            }
            assert(kinds == ["look", "deep", "down", "squash", "wink", "wide"], "missing kinds: \(kinds)")
            let late = Idle.next(after: moves[200].at - 0.01, seed: seed)
            assert(late.at == moves[200].at && late.move == moves[200].move, "a late face disagrees")

            // Thinking: the corners alternate, holds stay near 0.8–1.8 s and vary (never a metronome), no stretch of
            // work repeats, one slide in eight stops straight up for 0.5–1 s, and the eyes narrow in about three holds
            // in ten, never in a hold's first 250 ms or last 100 ms; a face that starts late agrees.
            var visits: [Think.Visit] = []
            t = 0
            while t < 3600 { let v = Think.next(after: t, seed: seed); visits.append(v); t = v.at }
            let holds = zip(visits, visits.dropFirst()).map { $1.at - $0.at - Think.travel - ($0.up.map { Think.rise + $0 } ?? 0) }
            assert(zip(visits, visits.dropFirst()).allSatisfy { $0.across != $1.across }, "the same corner twice")
            assert(holds.allSatisfy { $0 > 0.6 && $0 < 2.3 }, "holds of \(holds.min()!) to \(holds.max()!) s")
            let mean = holds.reduce(0, +) / Double(holds.count)
            let spread = (holds.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(holds.count)).squareRoot()
            assert(mean > 1.1 && mean < 1.5 && spread > 0.2, "holds \(mean) s ± \(spread)")
            assert(Set(stride(from: 0, through: holds.count - 16, by: 16).map { Array(holds[$0..<$0 + 16]) }).count == holds.count / 16, "a run repeats")
            let ups = visits.compactMap(\.up), w = Think.narrowing
            assert(abs(Double(ups.count) / Double(visits.count) - 0.125) < 0.01 && ups.allSatisfy { $0 >= 0.5 && $0 <= 1 }, "\(ups.count) stops up")
            assert(zip(visits, holds).allSatisfy { v, h in v.narrow.map { $0 >= 0.25 && $0 + w.close + w.hold + w.open + 0.1 <= h + 1e-9 } ?? true }, "a narrowing out of its hold")
            let narrowing = Double(visits.count { $0.narrow != nil }) / Double(visits.count)
            assert(narrowing > 0.2 && narrowing < 0.4, "narrows in \(narrowing) of holds")
            let v = visits[300]
            assert(Think.next(after: v.at - 0.01, seed: seed) == v && Think.now(v.at + 0.3, seed: seed) == v, "a late face disagrees on thinking")
        }
        print("idle check ok")
    }
}
#endif
