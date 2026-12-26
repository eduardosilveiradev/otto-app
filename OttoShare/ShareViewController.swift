import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// "Otto" in the share sheet: what you shared, a line to add, Send. It goes to the app
/// through ShareOutbox, so it lands in the thread exactly as if you'd sent it there.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }
}

@MainActor @Observable
final class ShareModel {
    var text = ""
    /// What goes, and a small picture of it for the preview. Not the decoded images: five PDFs are up to forty pages of
    /// about 6 MB each, far more than a share extension may hold.
    struct Picture { let jpeg: Data; let preview: UIImage }
    var images: [Picture] = []
    var note = ""
    var state = State.editing
    var finish: () -> Void = {}
    /// A failed send can go again as it is.
    var canSend: Bool { if case .failed = state { true } else { state == .editing } }

    enum State: Equatable { case editing, sending, sent, queued, failed(ServerProblem) }
    /// True until every attachment has been read: Send waits, so a photo still loading isn't left out.
    var loading = true
    /// What couldn't be read (a photo, a locked PDF) and what Otto has no way to take (any other kind of
    /// file), said under the preview rather than dropped without a word.
    var unreadable = 0
    var unsupported = 0

    /// Your words over what was shared: the text that goes.
    private var message: String {
        [note, text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    /// Spaces alone are nothing: they went as an empty share the app threw away, and this said "Sent".
    var isEmpty: Bool { images.isEmpty && message.isEmpty }

    /// Keeps a picture as it will go; false when it can't be made a JPEG.
    private func add(_ image: UIImage) -> Bool {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return false }
        let k = min(1, 396 / max(1, min(image.size.width, image.size.height)))   // the preview's 132 pt, at 3x
        let preview = image.preparingThumbnail(of: CGSize(width: image.size.width * k, height: image.size.height * k))
        images.append(Picture(jpeg: jpeg, preview: preview ?? image))
        return true
    }

    /// Shared text isn't always a String: it can be text with its styles, its bytes, or a file.
    private static func words(_ item: Any?) -> String? {
        if let s = item as? String { return s }
        if let s = item as? NSAttributedString { return s.string }
        if let d = item as? Data { return String(data: d, encoding: .utf8) }
        if let u = item as? URL { return try? String(contentsOf: u, encoding: .utf8) }
        return nil
    }

    /// Pulls out the link, text and images. Safari hands over the page URL, plus its title
    /// as the item's text, which is noise next to the link.
    func load(_ items: [NSExtensionItem]) async {
        loading = true
        defer { loading = false }
        var parts: [String] = [], others = 0
        for p in items.flatMap({ $0.attachments ?? [] }) {
            if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if let data = try? await p.loadData(UTType.image), let img = UIImage.downsampled(data), add(img) { continue }
                unreadable += 1
            } else if p.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                // Before the URL branch: a PDF from Files is also a file URL. It goes as its pages, drawn.
                let read = (try? await p.loadData(UTType.pdf)).flatMap { $0 }.map { PDFPages.images($0) }
                if let read, !read.pages.isEmpty {
                    for page in read.pages where !add(page) { unreadable += 1 }
                    parts.append(PDFPages.caption(p.suggestedName.map { $0.lowercased().hasSuffix(".pdf") ? $0 : $0 + ".pdf" } ?? "PDF", shown: read.pages.count, total: read.total))
                } else { unreadable += 1 }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                // A file that is neither a picture nor a PDF arrives as a file URL: its path on this phone means
                // nothing to the Mac, so it isn't sent as if it were a link.
                let item = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier)
                // Some apps hand a link over as its bytes.
                if let url = (item as? URL) ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) {
                    if url.isFileURL { unsupported += 1 } else { parts.append(url.absoluteString) }
                } else { unreadable += 1 }
            } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let s = Self.words(try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier)) { parts.append(s) } else { unreadable += 1 }
            } else { others += 1 }
        }
        // A contact card, say. Said only when it's all there was: apps also hang things of their own beside a link.
        if images.isEmpty, parts.isEmpty, unreadable + unsupported == 0 { unsupported = others }
        text = parts.joined(separator: "\n")
    }

    /// One id per item (the text, or each photo), made once and used by both the outbox and the
    /// direct path, so a retry or a fallback after a partial queue is deduped, not doubled.
    @ObservationIgnored private var itemIDs: [UUID] = []
    /// How the direct way ended; nil while it's still going.
    @ObservationIgnored private var went: Bool?

    func send() {
        state = .sending
        let message = self.message
        if itemIDs.isEmpty { itemIDs = (0..<max(1, images.count)).map { _ in UUID() } }
        var ok = true
        if images.isEmpty {
            ok = ShareOutbox.put(text: message, jpeg: nil, id: itemIDs[0])
        } else {
            // The words ride along with the first photo, as a caption.
            for (i, img) in images.enumerated() {
                ok = ok && ShareOutbox.put(text: i == 0 ? message : "", jpeg: img.jpeg, id: itemIDs[i])
                Thread.sleep(forTimeInterval: 0.002)   // the app sorts them by the millisecond they were put there
            }
        }
        guard ok else {
            // No app group on this build: hand it to the server directly instead.
            Task {
                do throws(ServerProblem) {
                    try await ShareDirect.send(text: message, jpegs: images.map(\.jpeg), ids: itemIDs)
                    await sent()
                } catch {
                    state = .failed(error)
                }
            }
            return
        }
        // A running app answers at once. Otherwise it goes from here, under the same ids, and only if that fails does it
        // wait for the app to open next.
        var taken = false
        ShareOutbox.observe(ShareOutbox.ack) { taken = true }
        ShareOutbox.post(ShareOutbox.ping)
        Task {
            try? await Task.sleep(for: .seconds(1))
            if taken { await sent(); return }
            went = nil
            Task {
                do throws(ServerProblem) {
                    try await ShareDirect.send(text: message, jpegs: images.map(\.jpeg), ids: itemIDs)
                    went = true
                } catch { went = false }
            }
            // A Mac that doesn't answer isn't waited on for long: what's shared is safe in the outbox.
            let limit = ContinuousClock.now + .seconds(images.isEmpty ? 6 : 20)
            while went == nil, !taken, ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(100)) }
            if went == true { ShareOutbox.remove(itemIDs) }
            if went == true || taken { await sent(); return }
            state = .queued
            try? await Task.sleep(for: .seconds(2.5))   // long enough to read the line before the sheet goes
            finish()
        }
    }

    /// Long enough to read "Sent" before the sheet goes.
    private func sent() async {
        state = .sent
        try? await Task.sleep(for: .seconds(0.8))
        finish()
    }
}

private extension NSItemProvider {
    func loadData(_ type: UTType) async throws -> Data? {
        try await withCheckedThrowingContinuation { c in
            _ = loadDataRepresentation(for: type) { data, error in
                if let error { c.resume(throwing: error) } else { c.resume(returning: data) }
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                // What's going, then your words, then how it went.
                VStack(alignment: .leading, spacing: 20) {
                    if model.loading { busy("Getting what you shared…") }
                    if !model.images.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(model.images.indices, id: \.self) { i in
                                    Image(uiImage: model.images[i].preview).resizable().scaledToFill()
                                        .frame(width: 132, height: 132).clipShape(.rect(cornerRadius: 20, style: .continuous))
                                        .accessibilityLabel("Picture \(i + 1) of \(model.images.count)")
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                        .scrollIndicators(.hidden).padding(.horizontal, -20)
                    }
                    if !model.text.isEmpty {
                        Text(model.text).lineLimit(6).foregroundStyle(.secondary)
                    }
                    TextField("Add a message", text: $model.note, axis: .vertical)
                        .focused($focused).font(.title3)
                        .padding(18).background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 24, style: .continuous))
                    if model.unreadable > 0 {
                        Text(model.unreadable == 1 ? "One item couldn’t be read and won’t be sent." : "\(model.unreadable) items couldn’t be read and won’t be sent.")
                            .font(.subheadline).foregroundStyle(.red)
                    }
                    if model.unsupported > 0 {
                        Text("Otto takes photos, PDFs, links and text. \(model.unsupported == 1 ? "One file of another kind" : "\(model.unsupported) files of another kind") won’t be sent.")
                            .font(.subheadline).foregroundStyle(.red)
                    }
                    switch model.state {
                    case .editing: EmptyView()
                    case .sending: busy("Sending to Otto…")
                    case .sent:
                        Label { Text("Sent") } icon: { Image(systemName: "checkmark").foregroundStyle(.green) }.font(.title3.weight(.semibold))
                    case .queued: Label("It goes to Otto next time you open the app.", systemImage: "tray.and.arrow.up").foregroundStyle(.secondary)
                    case .failed(let problem):
                        VStack(alignment: .leading, spacing: 12) {
                            Text(problem.message).foregroundStyle(.red)
                            Button("Try again") { model.send() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle("Otto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.finish() } }
                ToolbarItem(placement: .confirmationAction) {
                    // The app's own Send: orange, with a dark arrow.
                    Button { model.send() } label: { Image(systemName: "arrow.up").fontWeight(.bold).foregroundStyle(Color(white: 0.1)) }
                        .buttonStyle(.glassProminent).tint(Color(red: 1, green: 0.56, blue: 0.2)).accessibilityLabel("Send")
                        .disabled(model.loading || !model.canSend || model.isEmpty)
                }
            }
        }
        .tint(.primary)
        .onAppear { focused = true }
        // The keyboard goes, so the outcome isn't hidden behind it; VoiceOver hears it without hunting.
        .onChange(of: model.state) { _, state in
            switch state {
            case .sending: focused = false
            case .sent: AccessibilityNotification.Announcement("Sent").post()
            case .queued: AccessibilityNotification.Announcement("It goes to Otto next time you open the app.").post()
            case .failed(let problem): AccessibilityNotification.Announcement(problem.message).post()
            default: break
            }
        }
    }

    private func busy(_ what: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(what).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
