import CoreGraphics
import Foundation

/// One key on the board. Letters type themselves; the rest are actions.
enum KeyKind: Equatable {
    case char(String)
    case shift, delete, space, ret, globe, emoji, otto
    case page(Page)            // switches to letters / numbers / symbols
}

enum Page { case letters, numbers, symbols }

struct KeyDef {
    var kind: KeyKind
    var width: CGFloat = 1     // in letter-key widths
}

/// EN, IT and PT all use QWERTY on iOS, so one board serves any pair; the languages
/// differ in their accents, which come from a long press.
enum Layout {
    /// `extra`: keys beside space for the field's kind, "." for a URL or search, "@" and "." for an email.
    static func rows(_ page: Page, showGlobe: Bool, extra: [String] = []) -> [[KeyDef]] {
        let bottomLeft: [KeyDef] = [KeyDef(kind: .page(page == .letters ? .numbers : .letters), width: 1.25)]
            + (showGlobe ? [KeyDef(kind: .globe, width: 1.25)] : [])
            + [KeyDef(kind: .emoji, width: 1.25)]
        let spaceW = (showGlobe ? 4.75 : 6) - CGFloat(extra.count) * 1.1
        let bottom = bottomLeft + [KeyDef(kind: .space, width: spaceW)]
            + extra.map { KeyDef(kind: .char($0), width: 1.1) } + [KeyDef(kind: .ret, width: 2.25)]
        func chars(_ s: String) -> [KeyDef] { s.map { KeyDef(kind: .char(String($0))) } }
        switch page {
        case .letters:
            return [chars("qwertyuiop"), chars("asdfghjkl"),
                    [KeyDef(kind: .shift, width: 1.4)] + chars("zxcvbnm") + [KeyDef(kind: .delete, width: 1.4)],
                    bottom]
        case .numbers:
            return [chars("1234567890"), chars("-/:;()€&@\""),
                    [KeyDef(kind: .page(.symbols), width: 1.4)] + chars(".,?!'") .map { var k = $0; k.width = 1.38; return k }
                        + [KeyDef(kind: .delete, width: 1.4)],
                    bottom]
        case .symbols:
            return [chars("[]{}#%^*+="), chars("_\\|~<>$£¥•"),
                    [KeyDef(kind: .page(.numbers), width: 1.4)] + chars(".,?!'").map { var k = $0; k.width = 1.38; return k }
                        + [KeyDef(kind: .delete, width: 1.4)],
                    bottom]
        }
    }

    /// Long-press alternatives, the accents of all three languages together (iOS order: most used first).
    static let variants: [String: [String]] = [
        "a": ["à", "á", "â", "ã", "ä", "å", "æ", "ª"],
        "e": ["è", "é", "ê", "ë", "ē", "€"],
        "i": ["ì", "í", "î", "ï"],
        "o": ["ò", "ó", "ô", "õ", "ö", "ø", "º"],
        "u": ["ù", "ú", "û", "ü"],
        "c": ["ç", "ć", "č"],
        "n": ["ñ", "ń"],
        "s": ["ß", "ś", "š"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
        "l": ["ł"],
        "0": ["°"],
        "-": ["–", "—", "•"],
        "/": ["\\"],
        "€": ["$", "£", "¥", "₩", "R$"],
        "$": ["€", "£", "¥", "R$"],
        "&": ["§"],
        "\"": ["“", "”", "„", "«", "»"],
        "'": ["‘", "’", "`"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
        "%": ["‰"],
    ]

    /// Top-row digits, for styles with number hints.
    static let digits: [String: String] = Dictionary(uniqueKeysWithValues: zip("qwertyuiop".map(String.init), "1234567890".map(String.init)))

    /// The letter key a character is typed with, for swipe paths: é → e.
    static func base(_ ch: Character) -> Character {
        let s = String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        if ch == "ß" { return "s" }
        if ch == "æ" { return "a" }
        if ch == "ø" { return "o" }
        return s.first ?? ch
    }
}

// MARK: - tap zones

extension Layout {
    /// How much of an unlikely neighbour a likely next letter can take: its outer 30% of the width (about 10pt). Across rows
    /// the same points reach past the row gap, about 7pt into the next row. Was a flat 3pt (#67), too little for a real miss.
    static let reach: CGFloat = 0.3
    /// The reach when the word lists are sure of the next letter (q → u, "gl" → i): up to 40% of a neighbour.
    static let sureReach: CGFloat = 0.4
    /// A touch in a key's middle, inside the reach it can lose on each side, is that key whatever the lean, so
    /// unusual words aren't fought.
    static func core(_ f: CGRect, reach r: CGFloat = reach) -> CGRect { f.insetBy(dx: f.width * r, dy: f.height * r) }
    /// How far this lean reaches: `reach`, rising to `sureReach` as the likeliest letter's share of the odds goes from half
    /// to 90%. `likely` is scaled so the likeliest is 1, so that share is one over the sum.
    static func reach(for likely: [[CGFloat]]) -> CGFloat {
        let sum = likely.joined().reduce(0) { $0 + max($1, 0) }
        guard sum > 0 else { return reach }
        return reach + (sureReach - reach) * min(max((1 / sum - 0.5) / 0.4, 0), 1)
    }

    /// The key a touch at `p` means, as (row, key) indexes. Every point resolves: the row is the nearest by height (the
    /// gaps between rows split at the middle, above the top row is the top row, below the bottom one the bottom), then
    /// the nearest key in it by width (the gaps split at the middle, the margins go to the edge keys).
    /// `rows`: each row's drawn key frames, left to right. `likely`: per key, 0...1, how likely it is to come next;
    /// a key grows by that times (gap + 2 × `reach` × its width), so between a likely key (1) and an unlikely one (0)
    /// the boundary moves past the gap's middle by half the gap plus `reach` of the unlikely key, up to its core.
    /// A negative `likely` marks a key the lean never takes from (space, shift, delete: no word model speaks for them).
    static func hit(_ p: CGPoint, rows: [[CGRect]], likely: [[CGFloat]] = []) -> (row: Int, key: Int)? {
        let reach = reach(for: likely)
        for (r, row) in rows.enumerated() {
            if let k = row.firstIndex(where: { core($0, reach: reach).contains(p) }) { return (r, k) }
        }
        if !likely.isEmpty, let plain = hit(p, rows: rows), plain.row < likely.count, plain.key < likely[plain.row].count,
           likely[plain.row][plain.key] < 0 { return plain }
        func grow(_ r: Int, _ k: Int) -> CGFloat {
            guard r < likely.count, k < likely[r].count else { return 0 }
            let row = rows[r], gap = row.count > 1 ? max(0, row[1].minX - row[0].maxX) : 0
            return min(max(likely[r][k], 0), 1) * (gap + 2 * reach * row[k].width)
        }
        // How far outside the span the value is; inside, minus how deep.
        func outside(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo - v, v - hi) }
        var best: (row: Int, key: Int, d: CGFloat)?
        for (r, row) in rows.enumerated() {
            guard let k = row.indices.min(by: {
                outside(p.x, row[$0].minX, row[$0].maxX) - grow(r, $0) < outside(p.x, row[$1].minX, row[$1].maxX) - grow(r, $1)
            }) else { continue }
            let d = outside(p.y, row[k].minY, row[k].maxY) - grow(r, k)
            if best == nil || d < best!.d { best = (r, k, d) }
        }
        return best.map { ($0.row, $0.key) }
    }
}
