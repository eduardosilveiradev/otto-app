import SwiftUI

/// What Otto says, drawn: words alone as one text, as a bubble always was, and lists, code and the like as blocks (Said).
/// Its font and colours are the ones round it.
struct SaidView: View {
    let text: String
    /// How long its words stand still before they're taken as all there.
    private static let settles = Duration.seconds(1.5)
    /// The text that's known to be whole. Any other may still be growing (an `edit` for each piece), so it's drawn with
    /// what's half there closed or held back, and the bubble only ever gets longer.
    @State private var whole: String?

    /// `fresh`: it has only just come, so the rest of it may still be on its way.
    init(text: String, fresh: Bool = false) {
        self.text = text
        _whole = State(initialValue: fresh ? nil : text)
    }

    var body: some View {
        let half = whole == text ? text : Said.half(text)
        Group {
            switch Drawn.of(half.isEmpty ? text : half).shape {
            case .text(let words): Text(words)
            case .blocks(let blocks): SaidBlocks(blocks: blocks)
            }
        }
        .task(id: text) {
            guard whole != text else { return }
            try? await Task.sleep(for: Self.settles)
            if !Task.isCancelled { whole = text }
        }
    }
}

/// A message as it's drawn, kept by its text: every row asks on every pass of the thread.
@MainActor final class Drawn {
    enum Shape { case text(AttributedString), blocks([Said.Block]) }
    let shape: Shape
    /// What there is to press, in order, each with its title.
    let links: [(title: String, url: URL)]

    /// What its blocks take over the lines of its words, in lines: the space between them, and round code.
    var extraLines: Int { if case .blocks(let b) = shape { Said.count(b) } else { 0 } }

    private static let kept: NSCache<NSString, Drawn> = { let c = NSCache<NSString, Drawn>(); c.countLimit = 500; return c }()
    /// A list of thousands would be thousands of views in one row: past this it's its plain words in one text.
    private static let most = 300

    static func of(_ text: String) -> Drawn {
        if let hit = kept.object(forKey: text as NSString) { return hit }
        let d = Drawn(text)
        kept.setObject(d, forKey: text as NSString)
        return d
    }

    private init(_ text: String) {
        var links: [(title: String, url: URL)] = []
        func note(_ words: AttributedString) {
            for (url, range) in words.runs[\.link] { if let url { links.append((String(words[range].characters), url)) } }
        }
        switch Said.read(text) {
        case .words(let words):
            let ink = Self.ink(words)
            note(ink)
            shape = .text(ink)
        case .blocks(let blocks) where Said.count(blocks) > Self.most:
            let ink = Pin.linked(Said.plain(text, copy: true), web: true)
            note(ink)
            shape = .text(ink)
        case .blocks(let blocks):
            Said.words(blocks).forEach { note(Self.ink($0)) }
            shape = .blocks(blocks)
        }
        self.links = links
    }

    /// Words with their looks. A link reads as links do elsewhere in the thread: underlined, and a long bare one cut short.
    static func ink(_ spans: [Said.Span]) -> AttributedString {
        var all = AttributedString()
        for s in spans {
            var a: AttributedString
            if let to = s.link, let url = URL(string: to) {
                let itself = s.text == to || s.text == url.absoluteString || "https://" + s.text == to
                a = AttributedString(itself ? Pin.short(s.text, url) : s.text)
                a.link = url
                a.underlineStyle = .single
            } else if s.code {
                a = AttributedString(s.text)
            } else if !s.text.contains(".") {
                a = AttributedString(s.text)
            } else {
                a = Pin.linked(s.text, web: true)   // "example.com", with no https:// before it
            }
            var intent: InlinePresentationIntent = []
            if s.bold { intent.insert(.stronglyEmphasized) }
            if s.italic { intent.insert(.emphasized) }
            if s.code { intent.insert(.code); a.backgroundColor = .raised }
            if !intent.isEmpty { a.inlinePresentationIntent = intent }
            if s.strike { a.strikethroughStyle = .single }
            all += a
        }
        return all
    }
}

private struct SaidBlocks: View {
    let blocks: [Said.Block]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                SaidBlock(block: b).padding(.top, b.isHeading && i > 0 ? 4 : 0)
            }
        }
    }
}

private struct SaidBlock: View {
    let block: Said.Block
    var body: some View {
        switch block {
        case .words(let words): Text(Drawn.ink(words))
        case .heading(let words): Text(Drawn.ink(words)).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        case .code(let code):
            // Long lines wrap: a block that scrolled sideways would fight the row's swipe to reply.
            Text(verbatim: code)
                .font(size: 15, design: .monospaced, relativeTo: .subheadline)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.raised, in: .rect(cornerRadius: 10, style: .continuous))
        case .quote(let inner):
            SaidBlocks(blocks: inner)
                .foregroundStyle(Color.quietInk)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Color.faintInk).frame(width: 3) }
        case .rule: Divider()
        case .list(let items): SaidList(items: items)
        case .table(let rows): SaidTable(rows: rows)
        }
    }
}

private struct SaidList: View {
    let items: [Said.Item]
    var body: some View {
        // Every number takes the room of the longest, so the words line up.
        let widest = items.map { if case .number(let n) = $0.mark { "\(n)." } else { "" } }.max { $0.count < $1.count } ?? ""
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark(item.mark, widest).foregroundStyle(Color.quietInk)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Drawn.ink(item.words))
                        if !item.blocks.isEmpty { SaidBlocks(blocks: item.blocks) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func mark(_ m: Said.Mark, _ widest: String) -> some View {
        switch m {
        case .bullet: Text(verbatim: "•").accessibilityHidden(true)
        case .number(let n):
            ZStack(alignment: .trailing) {
                Text(verbatim: widest).hidden()
                Text(verbatim: "\(n).")
            }
            .monospacedDigit().lineLimit(1).fixedSize()
        case .task(let done):
            Image(systemName: done ? "checkmark.square" : "square").accessibilityLabel(done ? "Done" : "Not done")
        }
    }
}

/// A small table as one. A wide one, or any at the accessibility sizes, would be a word or two a line on a phone: there each
/// row is a block of its own, with the head's words before each value.
private struct SaidTable: View {
    let rows: [[[Said.Span]]]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let head = rows.first ?? [], rest = Array(rows.dropFirst())
        if head.count < 4, !type.isAccessibilitySize {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { cells(head, .semibold) }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rest.enumerated()), id: \.offset) { _, r in GridRow { cells(r, .regular) } }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array((rest.isEmpty ? [head] : rest).enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(r.enumerated()), id: \.offset) { i, cell in
                            if i == 0 || rest.isEmpty { Text(Drawn.ink(cell)).fontWeight(.semibold) }
                            else if head[i].isEmpty { Text(Drawn.ink(cell)) }
                            else if !cell.isEmpty { Text("\(Text(Drawn.ink(head[i])).foregroundStyle(Color.quietInk)): \(Text(Drawn.ink(cell)))") }
                        }
                    }
                }
            }
        }
    }

    private func cells(_ row: [[Said.Span]], _ weight: Font.Weight) -> some View {
        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(Drawn.ink(cell)).fontWeight(weight) }
    }
}

extension Message {
    /// Otto's own words, which are read as markdown. Yours stay as you typed them, and a draft as it would go out.
    var isSaid: Bool { from == .otto && draft == nil }
    /// A message as it's read, without marks: for quotes, pins, search and alerts.
    var words: String { isSaid ? Said.kept(text) : text }
    /// The same as VoiceOver says it.
    var heard: String { isSaid ? Said.kept(text, .told) : text }
    /// The same to paste elsewhere: lists keep their bullets, and a link its address.
    var copied: String { isSaid ? Said.plain(text, copy: true) : text }
}

extension Said {
    private static let plains: NSCache<NSString, NSString> = { let c = NSCache<NSString, NSString>(); c.countLimit = 2000; return c }()
    /// `plain`, kept: search asks for every message at every letter, and a talk for its line on every frame.
    static func kept(_ text: String, _ struck: Struck = .marked) -> String {
        let key = (struck.rawValue + text) as NSString
        if let hit = plains.object(forKey: key) { return hit as String }
        let p = plain(text, struck: struck)
        plains.setObject(p as NSString, forKey: key)
        return p
    }
}

#if DEBUG
extension Message {
    /// `-markdownThread`: what Otto's markdown looks like, and as the last thing it says is still being written.
    static let markdownDemo = "Two things for **Thursday**, both *small*:\n\n- Sign [the form](https://example.com/form?id=1) by `17:00`\n- Bring:\n  1. a **photo**\n  2. the ~~old~~ new card\n- [x] Pay the fee\n\n## On the Mac\n\n```sh\nmake all && echo \"a line long enough to wrap in the bubble\"\n```\n\n| Day | Who |\n| --- | --- |\n| Fri | **Ada** |\n| Sat | Lin |\n\n> The office closes at noon.\n\n[bank.example](https://other.example/a) shows its real address, and [this](otto://settings) isn’t a link."
    static func markdownThread() -> [Message] {
        [Message(from: .me, text: "**mine** stays as I typed it, [this](https://example.com) too", read: true),
         Message(from: .otto, text: "Only words: **bold**, *italic*, `code` and [a link](https://example.com).", date: .now.addingTimeInterval(-60)),
         Message(from: .otto, text: "| Train | Leaves | Arrives | Platform |\n|---|---|---|---|\n| R 101 | 09:10 | 10:25 | 4 |\n| R 103 | 10:10 | 11:25 | 2 |", date: .now.addingTimeInterval(-50)),
         Message(from: .otto, text: "Two")]
    }
}
#endif
