import SwiftUI
import AVKit
import CoreImage

/// Opens the full-screen media viewer on one photo: tapping any photo in the thread.
@MainActor @Observable
final class MediaViewer {
    static let shared = MediaViewer()
    /// The `MediaItem.id` it opens on; nil when closed. `-media`: open on the newest photo, for screenshots.
    var start: String? = ProcessInfo.processInfo.arguments.contains("-media") ? "" : nil
}

/// The files of the thread, Otto's photos and voice notes above all: fetched once, kept in Caches (iOS empties it when
/// space runs low, and then they're fetched again), and shared by the bubble and the viewer.
/// Like `OttoBackend.file`: nil when the file is gone, a throw when it couldn't be fetched.
@MainActor enum MediaCache {
    static var data: [String: Data] = [:]
    static func load(_ file: RemoteFile, from backend: any OttoBackend) async throws -> Data? {
        if let hit = data[file.id] { return hit }
        // A video has its own copy, with the ending a player needs (`url`); sample files aren't worth one.
        let kept = file.kind == "video" || backend is MockBackend ? nil : Self.kept(file.id)
        var d: Data?
        if let kept { d = await Task.detached { try? Data(contentsOf: kept) }.value }
        if d == nil {
            d = try await backend.file(file.id)
            if let kept, let bytes = d { Task.detached { try? bytes.write(to: kept, options: .atomic) } }
        }
        if let d {
            data[file.id] = d
            if file.kind == "image" {
                if tints[file.id] == nil { tints[file.id] = average(d) }
                if shapes[file.id] == nil, let s = UIImage(data: d)?.size, s.height > 0 { shapes[file.id] = s.width / s.height }
            }
        }
        return d
    }
    private static func kept(_ id: String) -> URL { .cachesDirectory.appending(path: "media-\(id)") }

    /// Their message was taken back: nothing of them stays on the phone.
    static func forget(_ files: [RemoteFile]) {
        for f in files {
            data[f.id] = nil; thumbs[f.id] = nil; tints[f.id] = nil; shapes[f.id] = nil
            for url in [kept(f.id), video(f)] { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Each photo's width over its height, kept across launches: the box that waits for it is the size it will be, so
    /// the thread doesn't move when it lands.
    static var shapes: [String: Double] = UserDefaults.standard.dictionary(forKey: "otto.photoShapes") as? [String: Double] ?? [:] {
        didSet { UserDefaults.standard.set(shapes, forKey: "otto.photoShapes") }
    }
    /// The room a photo takes in the thread (`RemoteFileView`: 280 by 340 at most), or a square while its shape isn't known.
    static func box(_ id: String) -> CGSize {
        guard let shape = shapes[id], shape > 0 else { return CGSize(width: 220, height: 220) }
        let width = min(280, 340 * shape)
        return CGSize(width: width, height: width / shape)
    }

    /// Each photo's average colour (0xRRGGBB), kept across launches: one that has to be fetched loads into its own colour.
    // ponytail: one entry per photo ever shown, never pruned; trim to the thread's files if it grows.
    static var tints: [String: Int] = UserDefaults.standard.dictionary(forKey: "otto.photoTints") as? [String: Int] ?? [:] {
        didSet { UserDefaults.standard.set(tints, forKey: "otto.photoTints") }
    }
    static func tint(_ id: String?) -> Color? {
        guard let id, let c = tints[id] else { return nil }
        return Color(red: Double(c >> 16 & 0xFF) / 255, green: Double(c >> 8 & 0xFF) / 255, blue: Double(c & 0xFF) / 255)
    }
    private static let context = CIContext()
    private static func average(_ d: Data) -> Int? {
        guard let img = CIImage(data: d),
              let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: img.extent)])?.outputImage
        else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Int(px[0]) << 16 | Int(px[1]) << 8 | Int(px[2])
    }

    /// A video needs a file to play from: the bytes written once to caches, named by id.
    static func url(_ file: RemoteFile, from backend: any OttoBackend) async throws -> URL? {
        let url = video(file)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let d = try await load(file, from: backend), (try? d.write(to: url)) != nil else { return nil }
        data[file.id] = nil   // the file holds it now; don't keep a second copy in memory
        return url
    }

    private static func video(_ file: RemoteFile) -> URL {
        let ext = (file.name as NSString).pathExtension
        return .cachesDirectory.appending(path: "media-\(file.id).\(ext.isEmpty ? "mp4" : ext)")
    }

    static var thumbs: [String: UIImage] = [:]
    /// The video's first frame, for the bubble.
    static func thumbnail(_ file: RemoteFile, from backend: any OttoBackend) async throws -> UIImage? {
        if let hit = thumbs[file.id] { return hit }
        guard let url = try await url(file, from: backend) else { return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 720, height: 720)
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        let img = UIImage(cgImage: cg); thumbs[file.id] = img
        return img
    }
}

/// Where a photo is still coming: a still box (no shimmer) in `fill`, shown only after 150 ms
/// so one that arrives sooner never flashes a box first. The caller sizes and clips it.
struct MediaPlaceholder: View {
    let fill: Color
    @State private var shown = false
    var body: some View {
        fill.opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation(.easeOut(duration: 0.2)) { shown = true }
            }
    }
}

extension Text {
    /// What a file that couldn't be fetched (offline, a timeout, a 5xx; never a 404) says in its place.
    static var couldntLoad: Text { Text("Couldn’t load. ").foregroundStyle(Color.quietInk) + Text("Try again").fontWeight(.semibold).foregroundStyle(Color.actionInk) }
}

/// One photo in the thread, yours (the JPEG you sent) or one the Mac has (fetched on demand).
struct MediaItem: Identifiable {
    let id: String
    let date: Date
    let mine: Bool
    /// A photo of yours, read from disk only when it's shown.
    let local: (() -> Data?)?
    let file: RemoteFile?
    var isVideo: Bool { file?.kind == "video" }

    /// Every photo in the thread, oldest first, the order you swipe through them.
    static func all(in messages: [Message]) -> [MediaItem] {
        messages.flatMap { m -> [MediaItem] in
            var out: [MediaItem] = []
            if m.isPhoto { out.append(MediaItem(id: m.id.uuidString, date: m.date, mine: m.from == .me, local: { m.imageData }, file: nil)) }
            for f in m.files ?? [] where f.kind == "image" || f.kind == "video" {
                out.append(MediaItem(id: f.id, date: m.date, mine: m.from == .me, local: nil, file: f))
            }
            return out
        }
    }
}

/// Telegram-style: swipe sideways through every photo in the thread, pinch or double-tap
/// to zoom, drag down to close.
struct MediaViewerView: View {
    let store: OttoStore
    @Environment(\.dismiss) private var dismiss
    @State private var items: [MediaItem] = []
    @State private var current: String?
    @State private var zoomed = false
    @State private var chrome = true
    @State private var drop: CGFloat = 0
    @State private var sharing: Any?
    @State private var unshared = false

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(abs(drop) / 400, 0.7)).ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { item in
                    Group {
                        if item.isVideo { VideoPage(item: item, store: store, showing: current == item.id) }
                        else { MediaPage(item: item, store: store, zoomed: current == item.id ? $zoomed : .constant(false)) }
                    }
                    .tag(Optional(item.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .offset(y: drop)
            .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { chrome.toggle() } }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { v in
                        guard !zoomed, abs(v.translation.height) > abs(v.translation.width) else { return }
                        drop = v.translation.height
                    }
                    .onEnded { v in
                        if abs(drop) > 120 || abs(v.predictedEndTranslation.height) > 400 { dismiss() }
                        else { withAnimation(.snappy) { drop = 0 } }
                    },
                including: zoomed ? .subviews : .all
            )
            if chrome && drop == 0 { bar.transition(.opacity) }
        }
        .statusBarHidden(!chrome)
        .onAppear {
            items = MediaItem.all(in: store.messages)
            let start = MediaViewer.shared.start
            current = items.first { $0.id == start }?.id ?? items.last?.id
        }
        .onChange(of: current) { zoomed = false }
        .sheet(item: Binding(get: { sharing.map(Shared.init) }, set: { _ in sharing = nil })) {
            ShareSheet(items: [$0.item]).presentationDetents([.medium, .large])
        }
        .alert("Couldn’t load it", isPresented: $unshared) { Button("OK") {} } message: { Text("Your Mac didn’t answer, or doesn’t have it any more.") }
    }

    private struct Shared: Identifiable { let id = UUID(); let item: Any }

    private var bar: some View {
        let i = items.firstIndex { $0.id == current }
        return VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Close")
                Spacer()
                if let i {
                    VStack(spacing: 1) {
                        Text("\(i + 1) of \(items.count)").font(size: 15, weight: .semibold, relativeTo: .subheadline)
                        Text("\(items[i].mine ? "You" : "Otto"), \(messageWhen(items[i].date))")
                            .font(size: 12, relativeTo: .caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                }
                Spacer()
                Button {
                    guard let i else { return }
                    let item = items[i]
                    Task {
                        if item.isVideo, let f = item.file {
                            if let url = try? await MediaCache.url(f, from: store.backend) { sharing = url } else { unshared = true }
                        } else if let image = try? await MediaPage.image(item, store: store) { sharing = image } else { unshared = true }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Share")
            }
            .tint(.white)
            .padding(.horizontal, 16)
            Spacer()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// One photo, zoomable. Panning only takes over once it's zoomed, so swipes page at 1×.
private struct MediaPage: View {
    let item: MediaItem
    let store: OttoStore
    @Binding var zoomed: Bool
    @State private var image: UIImage?
    /// Couldn't be fetched: tap to try again, and it tries again once the connection is back.
    @State private var failed = false
    /// The Mac no longer has it.
    @State private var gone = false
    @State private var tries = 0
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero

    /// Nil when it's gone, a throw when it couldn't be fetched, as `OttoBackend.file`.
    static func image(_ item: MediaItem, store: OttoStore) async throws -> UIImage? {
        if let load = item.local { return load().flatMap(UIImage.init(data:)) }
        guard let f = item.file, let d = try await MediaCache.load(f, from: store.backend) else { return nil }
        return UIImage(data: d)
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .scaleEffect(scale)
                        .offset(pan)
                } else if gone {
                    Label("No longer available", systemImage: "exclamationmark.triangle").foregroundStyle(.white)
                } else if failed {
                    VStack(spacing: 12) {
                        Label("Couldn’t load this photo", systemImage: "exclamationmark.triangle").foregroundStyle(.white)
                        Button("Try again") { tries += 1 }.buttonStyle(.bordered).tint(.white)
                    }
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(.rect)
            .gesture(
                MagnifyGesture()
                    .onChanged { scale = min(max(1, base * $0.magnification), 6); pan = held(pan, in: geo.size) }
                    .onEnded { _ in settle() }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { pan = held(CGSize(width: panBase.width + $0.translation.width, height: panBase.height + $0.translation.height), in: geo.size) }
                    .onEnded { _ in panBase = pan; settle() },
                including: scale > 1 ? .all : .subviews
            )
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1 { scale = 1; pan = .zero } else { scale = 2.5 }
                }
                base = scale; panBase = pan; zoomed = scale > 1
            }
        }
        .task(id: "\(item.id) \(tries)") {
            guard image == nil else { return }
            failed = false
            do { image = try await Self.image(item, store: store); gone = image == nil } catch { failed = !Task.isCancelled }
        }
        .onChange(of: store.connected) { if store.connected && failed { tries += 1 } }
    }

    /// The picture never leaves the place it had at 1×, however far it's dragged.
    private func held(_ pan: CGSize, in room: CGSize) -> CGSize {
        guard let s = image?.size, s.width > 0, s.height > 0 else { return .zero }
        let fit = min(room.width / s.width, room.height / s.height)
        return BrowserFullScreen.kept(pan, in: CGSize(width: s.width * fit, height: s.height * fit), zoom: scale)
    }

    private func settle() {
        withAnimation(.snappy) {
            if scale <= 1.01 { scale = 1; pan = .zero }
        }
        base = scale; panBase = pan; zoomed = scale > 1
    }
}

/// One video: a spinner while it downloads, then the system player. It plays while it's the page on screen.
private struct VideoPage: View {
    let item: MediaItem
    let store: OttoStore
    let showing: Bool
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var playing = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else if failed {
                Label("Couldn’t load this video", systemImage: "exclamationmark.triangle").foregroundStyle(.white)
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(.white).controlSize(.large)
                    Text("Loading video").font(size: 15, relativeTo: .subheadline).foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.id) {
            guard let f = item.file, let url = try? await MediaCache.url(f, from: store.backend) else { failed = true; return }
            player = AVPlayer(url: url)
            if showing { await play() }
        }
        .onChange(of: showing) { _, on in if on { Task { await play() } } else { pause() } }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { n in
            if let item = player?.currentItem, n.object as? AVPlayerItem === item, playing { Speaker.give(.video) }   // music goes on
        }
        .onDisappear { pause() }
    }

    private func play() async {
        guard player != nil else { return }
        playing = true
        await Speaker.take(.video)
        if playing { player?.play() }
    }
    /// Swiped away or closed. Only the page that played gives the sound back: its neighbours come and go too.
    private func pause() {
        player?.pause()
        if playing { playing = false; Speaker.give(.video, again: true) }
    }
}
