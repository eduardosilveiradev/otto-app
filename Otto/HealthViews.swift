import Charts
import SwiftUI

/// What the watch sent, laid out like the Insights tab of Apple's Health app (iOS 27.3): a strip of chips that stays
/// at the top, and under it the summary or one page: a big dial, a headline, the numbers, two weeks of them.
/// What the words say is HealthWords.swift's.
struct HealthScreen: View {
    @State var page: HealthPage = .summary
    var body: some View {
        Loaded(path: "health") { (h: DashHealth, reload) in HealthPages(h: h, page: $page, reload: reload) }
            .navigationTitle("Health").navigationBarTitleDisplayMode(.inline)
    }
}

private struct HealthPages: View {
    let h: DashHealth
    @Binding var page: HealthPage
    let reload: () async -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if h.stale { SyncedLine(h: h).padding(.horizontal, 16) }
                switch page {
                case .summary: SummaryPage(h: h, page: $page)
                case .sleep: SleepPage(h: h)
                case .battery: BatteryPage(h: h)
                case .steps: StepsPage(h: h)
                case .heart: HeartPage(h: h)
                }
                if !h.stale { SyncedLine(h: h).padding(.horizontal, 16) }
            }
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 24)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)   // the page fades out under the chips, with no line across it
        .refreshable { await reload() }
        .id(page)   // each page starts at its top
        .transition(.opacity)
        .animation(.easeOut(duration: 0.15), value: page)
        .safeAreaBar(edge: .top, spacing: 0) {
            // The soft edge alone leaves words readable behind the title: the page's own colour covers them up to the
            // chips' middle and thins out below.
            Chips(h: h, page: $page).background {
                let ground = Color(.systemGroupedBackground)
                LinearGradient(stops: [.init(color: ground.opacity(0.94), location: 0.6), .init(color: ground.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
        }
        .background(Color(.systemGroupedBackground))
    }
}

// MARK: - Chips

/// The summary, then a chip a page: its dial in small and where it stands. The page you're on is the solid one.
private struct Chips: View {
    let h: DashHealth
    @Binding var page: HealthPage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityDifferentiateWithoutColor) private var outlined

    var body: some View {
        ScrollViewReader { strip in
            ScrollView(.horizontal) {
                HStack(spacing: 6) { ForEach(HealthPage.allCases) { chip($0) } }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            .onAppear { strip.scrollTo(page, anchor: .center) }
            .onChange(of: page) { _, p in withAnimation(still ? nil : .spring(duration: 0.35, bounce: 0)) { strip.scrollTo(p, anchor: .center) } }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)   // two lines tall, and it never leaves the screen
        .sensoryFeedback(.selection, trigger: page)
    }

    private func chip(_ p: HealthPage) -> some View {
        let on = p == page, shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button { page = p } label: {
            HStack(spacing: 10) {
                icon(p)
                if p != .summary {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.rawValue).foregroundStyle(Color.quietInk)
                        Text(value(p)).fontWeight(.semibold).foregroundStyle(.primary)
                    }
                    .font(size: 15, relativeTo: .subheadline).lineLimit(1)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(minWidth: 60, minHeight: 56, maxHeight: .infinity)
            .background { if on { shape.fill(Color.healthChip) } }
            .overlay { if on && outlined { shape.strokeBorder(.primary, lineWidth: 1.5) } }
            .contentShape(shape)
        }
        .buttonStyle(.press)
        .glassEffect(on ? .identity : .regular.interactive(), in: shape)
        .accessibilityLabel(p == .summary ? p.rawValue : "\(p.rawValue), \(value(p))")
        .accessibilityAddTraits(on ? .isSelected : [])
        .id(p)
    }

    @ViewBuilder private func icon(_ p: HealthPage) -> some View {
        let t = h.today
        switch p {
        case .summary:
            VStack(spacing: 4) {
                Image(systemName: "heart.fill").font(.system(size: 17)).foregroundStyle(Color.healthHeartShape)
                Capsule().fill(.primary.opacity(0.3)).frame(width: 20, height: 2.5)
                Capsule().fill(.primary.opacity(0.3)).frame(width: 12, height: 2.5).frame(width: 20, alignment: .leading)
            }
        case .sleep: Ring(value: Double(t.sleep?.score ?? 0) / 100, color: .healthSleep, width: 5, label: t.sleep?.score.map { "\($0)" }, size: 13).frame(width: 36, height: 36)
        case .battery: ArcDial(battery: t.bodyBattery, width: 6, number: 13).frame(width: 42).offset(y: -2)
        case .steps: Ring(value: h.stepShare, color: .healthStepsRing, width: 5).frame(width: 36, height: 36)
        case .heart: Image(systemName: "heart.fill").font(.system(size: 26)).foregroundStyle(Color.healthHeartShape.opacity(t.restingHr == nil ? 0.25 : 1))
        }
    }

    private func value(_ p: HealthPage) -> String {
        let t = h.today
        return switch p {
        case .summary: ""
        case .sleep: t.sleep.map { s in h.sleepWord?.capitalized ?? hm(s.minutes) } ?? "No data"
        case .battery: h.batteryWord ?? "No data"
        case .steps: t.steps?.formatted() ?? "No data"
        case .heart: t.restingHr.map { "\($0) bpm" } ?? "No data"
        }
    }
}

// MARK: - Summary

/// The headline of whatever is most timely, then a card a page.
private struct SummaryPage: View {
    let h: DashHealth
    @Binding var page: HealthPage

    var body: some View {
        let order = h.order(hour: dashDate(h.syncedAt).map { Calendar.current.component(.hour, from: $0) })
        VStack(alignment: .leading, spacing: 20) {
            Note(note: h.note(order[0])).padding(.horizontal, 16)
            VStack(spacing: 12) {
                // The first one's words are the headline above it.
                ForEach(order) { p in card(p, words: p != order[0]) }
            }
        }
    }

    private func card(_ p: HealthPage, words: Bool) -> some View {
        let t = h.today
        return Button { page = p } label: {
            VStack(alignment: .leading, spacing: 14) {
                switch p {
                case .sleep:
                    top("Sleep", t.sleep == nil ? "No sleep recorded" : h.sleepWord.map { "\($0.capitalized) night" } ?? "Last night",
                        t.sleep.map { ("Duration", hm($0.minutes)) }) {
                        if let score = t.sleep?.score { Ring(value: Double(score) / 100, color: .healthSleep, width: 15, label: "\(score)") }
                    }
                    if let s = t.sleep { Divider(); StageRows(stages: s.stages) }
                case .battery:
                    top("Body battery", h.batteryWord ?? "No reading", nil) {
                        if let b = t.bodyBattery { ArcDial(battery: b, width: 13, number: 27) }
                    }
                case .steps:
                    top("Steps", t.steps?.formatted() ?? "No count", t.stepGoal > 0 ? ("Goal", t.stepGoal.formatted()) : nil) {
                        if t.stepGoal > 0, t.steps != nil {
                            Ring(value: h.stepShare, color: .healthStepsRing, width: 15, label: h.stepShare.formatted(.percent.precision(.fractionLength(0))), size: 19)
                        }
                    }
                default:
                    top("Resting heart rate", t.restingHr.map { "\($0) bpm" } ?? "No reading", nil) {
                        Image(systemName: "heart.fill").font(.system(size: 44)).foregroundStyle(Color.healthHeartShape.opacity(t.restingHr == nil ? 0.25 : 1))
                    }
                }
                if words {
                    Divider()
                    Text(h.note(p).text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(p.rawValue)")
    }

    /// What it is and where it stands, a second number under them, the dial in the corner.
    private func top(_ kind: String, _ value: String, _ more: (String, String)?, @ViewBuilder dial: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind).font(.subheadline.weight(.medium)).foregroundStyle(Color.quietInk)
                    Text(value).font(.title3.weight(.semibold))
                }
                if let more {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(more.0).font(.subheadline.weight(.medium)).foregroundStyle(Color.quietInk)
                        Text(more.1).font(.subheadline.weight(.semibold))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            dial().frame(width: 96)
        }
    }
}

// MARK: - Pages

private struct SleepPage: View {
    let h: DashHealth
    var body: some View {
        let s = h.today.sleep
        Hero(note: h.sleepNote) {
            Ring(value: Double(s?.score ?? 0) / 100, color: .healthSleep, width: 28) {
                if let score = s?.score {
                    BigNumber(text: "\(score)", unit: "score")
                } else {
                    Image(systemName: "bed.double.fill").font(.system(size: 52)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 256, height: 256)
        }
        if let s {
            Stats(color: .healthSleep, stats: [
                Stat("Duration", hm(s.minutes), s.from.flatMap { f in s.to.map { "\(f) to \($0)" } }, spoken: hmSpoken(s.minutes)),
                s.awakeCount.map { Stat("Woke up", $0 == 0 ? "Not once" : $0 == 1 ? "Once" : $0 == 2 ? "Twice" : "\($0) times") },
                s.respiration.map { Stat("Breathing", "\(Int($0.rounded()))", "breaths a minute") },
                s.spo2.map { Stat("Blood oxygen", "\(Int($0.rounded()))%", "average") },
            ])
            Part("Stages") { StageRows(stages: s.stages) }
        }
        DayBars(title: "Last 14 nights", color: .healthSleep, days: h.days, value: { $0.sleepHours.map { 0...$0 } }, rule: 8, ruleLabel: "8h",
                resting: h.nightAverage.map { ("Average", hm($0)) },
                format: { hm(Int(($0.upperBound * 60).rounded())) }, tick: { "\(Int($0))h" })
    }
}

private struct BatteryPage: View {
    let h: DashHealth
    var body: some View {
        let b = h.today.bodyBattery
        Hero(note: h.batteryNote) { ArcDial(battery: b, width: 43, number: 78).frame(maxWidth: 336) }
        if let b, b.high != nil || b.low != nil {
            Stats(color: .healthBattery, stats: [
                b.high.map { Stat("Highest", "\(Int($0.rounded()))", b.highAt.map { "at \($0)" }) },
                b.low.map { Stat("Lowest", "\(Int($0.rounded()))") },
            ])
        }
        DayBars(title: "Last 14 days", color: .healthBattery, days: h.days,
                value: { d in d.bodyBattery.flatMap { $0.count == 2 && $0[0] <= $0[1] ? $0[0]...$0[1] : nil } },
                resting: ("Each day", "Lowest to highest"), top: 100,
                format: { "\(Int($0.lowerBound.rounded())) to \(Int($0.upperBound.rounded()))" }, tick: { "\(Int($0))" })
    }
}

private struct StepsPage: View {
    let h: DashHealth
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let t = h.today
        let best = h.days.filter { $0.steps ?? 0 > 0 }.max { $0.steps ?? 0 < $1.steps ?? 0 }
        Hero(note: h.stepsNote) {
            Ring(value: h.stepShare, color: .healthStepsRing, width: 28) {
                BigNumber(text: t.steps?.formatted() ?? "—", unit: t.stepGoal > 0 ? "of \(t.stepGoal.formatted())" : "steps", size: 46)
            }
            .frame(width: 256, height: 256)
        }
        Stats(color: .healthSteps, stats: [
            t.stepGoal > 0 ? Stat("Goal reached", h.goalDays == 1 ? "1 day" : "\(h.goalDays) days", "in the last two weeks") : nil,
            best.map { Stat("Best day", ($0.steps ?? 0).formatted(), day($0.date)) },
        ])
        DayBars(title: "Last 14 days", color: .healthSteps, days: h.days, value: { $0.steps.map { 0...Double($0) } },
                rule: t.stepGoal > 0 ? Double(t.stepGoal) : nil, ruleLabel: "goal",
                resting: h.usualSteps.map { ("Average", $0.formatted()) },
                format: { Int($0.upperBound).formatted() }, tick: { $0 >= 1000 ? "\(($0 / 1000).formatted())k" : Int($0).formatted() })
        if !h.activity.isEmpty { Part("Activity") { activity } }
    }

    private var activity: some View {
        VStack(spacing: 0) {
            ForEach(Array(h.activity.enumerated()), id: \.offset) { i, a in
                if i > 0 { Divider() }
                // The distance goes under the rest at the largest text sizes, where beside it the name broke mid-word.
                let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                row {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.label)
                        Text("\(a.date == Date.now.formatted(.iso8601.year().month().day()) ? "Today" : day(a.date)), \(hm(a.minutes))")
                            .font(.footnote).foregroundStyle(Color.quietInk)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(a.km.formatted(.number.precision(.fractionLength(1)))) km").fontWeight(.semibold).monospacedDigit().fixedSize()
                }
                .padding(.vertical, 11)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct HeartPage: View {
    let h: DashHealth
    var body: some View {
        let t = h.today
        Hero(note: h.heartNote) {
            ZStack {
                Image(systemName: "heart.fill").resizable().scaledToFit().frame(width: 286).foregroundStyle(Color.healthHeartShape.opacity(0.14))
                Image(systemName: "heart.fill").resizable().scaledToFit().frame(width: 222).foregroundStyle(Color.healthHeartShape.opacity(t.restingHr == nil ? 0.25 : 1))
                if let r = t.restingHr {
                    // Black on the red in both appearances, as Apple's: white on it is 3.5:1.
                    BigNumber(text: "\(r)", unit: "bpm").foregroundStyle(.black).environment(\.colorScheme, .light).offset(y: -10)
                }
            }
        }
        let beats = h.beats
        if let low = beats.map(\.low).min(), let high = beats.map(\.high).max() {
            Stats(color: .healthHeart, stats: [
                Stat("Range", "\(low)–\(high) bpm", spoken: "\(low) to \(high) bpm"),
                h.latestBeat.map { Stat("Latest", "\($0.bpm) bpm", "at \($0.at)") },
            ])
            Part(h.stale ? day(h.day) : "Today") { BeatChart(beats: beats, low: low, high: high) }
        }
    }
}

// MARK: - Pieces

/// The dial, centred, then the headline under it.
private struct Hero<Dial: View>: View {
    let note: HealthNote
    @ViewBuilder let dial: Dial
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            dial.frame(maxWidth: .infinity).accessibilityHidden(true)   // the words under it say the number
            Note(note: note).padding(.horizontal, 16)
        }
    }
}

private struct Note: View {
    let note: HealthNote
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(size: 30, weight: .semibold, relativeTo: .title).tracking(-0.4).accessibilityAddTraits(.isHeader)
            Text(note.text).font(size: 20, relativeTo: .title3).foregroundStyle(Color.quietInk)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Part<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
        }
        .padding(.horizontal, 16)
    }
}

/// The number in the middle of a dial. It holds its size: the dial does too, and the words under it grow instead.
private struct BigNumber: View {
    let text: String
    var unit: String? = nil
    var size: CGFloat = 72
    var body: some View {
        VStack(spacing: 0) {
            Text(text).font(.system(size: size, weight: .semibold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
            if let unit { Text(unit).font(.system(size: 15, weight: .medium)).opacity(0.7) }
        }
        .frame(maxWidth: 170)
    }
}

/// A share of a whole as a ring, from the top. Past the whole it's a full ring.
private struct Ring<Middle: View>: View {
    let value: Double
    let color: Color
    let width: CGFloat
    @ViewBuilder let middle: Middle
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawn = false

    var body: some View {
        ZStack {
            Circle().inset(by: width / 2).stroke(color.opacity(0.2), lineWidth: width)
            if value > 0 {
                Circle().inset(by: width / 2).trim(from: 0, to: drawn || still ? min(value, 1) : 0)
                    .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            middle
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { withAnimation(.spring(duration: 0.7, bounce: 0)) { drawn = true } }
        .accessibilityHidden(true)
    }
}

extension Ring where Middle == Text? {
    init(value: Double, color: Color, width: CGFloat, label: String? = nil, size: CGFloat = 28) {
        self.init(value: value, color: color, width: width) {
            label.map { Text($0).font(.system(size: size, weight: .semibold, design: .rounded)) }
        }
    }
}

/// Body battery on 0 to 100: the day's range as a pale band, a dot where it is now.
private struct ArcDial: View {
    let battery: DashHealth.Battery?
    let width: CGFloat
    /// The number's size.
    let number: CGFloat

    var body: some View {
        ZStack {
            Arc(from: 0, to: 1, width: width).stroke(Color.primary.opacity(0.16), style: line)
            if let b = battery {
                Arc(from: share(b.low ?? Double(b.now)), to: share(b.high ?? Double(b.now)), width: width).stroke(Color.healthBatteryRange, style: line)
                Arc(from: share(Double(b.now)), to: share(Double(b.now)) + 0.0001, width: width)
                    .stroke(Color.healthBattery, style: StrokeStyle(lineWidth: width * 0.62, lineCap: .round))
            }
        }
        .aspectRatio(1 / Arc.height, contentMode: .fit)
        .overlay(alignment: .bottom) {
            if let b = battery {
                Text("\(b.now)").font(.system(size: number, weight: .semibold, design: .rounded)).foregroundStyle(Color.healthBattery).offset(y: number * 0.15)
            }
        }
        .accessibilityHidden(true)
    }

    private var line: StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round) }
    private func share(_ v: Double) -> Double { min(max(v, 0), 100) / 100 }

    /// Part of an arc that stops 12° short of level at each end, as Apple's does.
    struct Arc: Shape {
        let from: Double, to: Double, width: CGFloat
        static let height: CGFloat = 0.48   // of its width, the round ends included
        func path(in r: CGRect) -> Path {
            func at(_ v: Double) -> Angle { .degrees(192 + 156 * v) }
            return Path { $0.addArc(center: CGPoint(x: r.midX, y: r.minY + r.width / 2), radius: (r.width - width) / 2, startAngle: at(from), endAngle: at(to), clockwise: false) }
        }
    }
}

private struct Stat: Identifiable {
    let name: String, value: String, note: String?, spoken: String?
    var id: String { name }
    init(_ name: String, _ value: String, _ note: String? = nil, spoken: String? = nil) { self.name = name; self.value = value; self.note = note; self.spoken = spoken }
}

/// Numbers two to a row, the name in the page's colour. One to a row at the largest text sizes.
private struct Stats: View {
    let color: Color
    let stats: [Stat?]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let shown = stats.compactMap { $0 }
        if !shown.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading), count: type.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 20) {
                ForEach(shown) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                        Text(s.value).font(.title3.weight(.semibold))
                        if let note = s.note { Text(note).font(.subheadline).foregroundStyle(Color.quietInk) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(s.name).accessibilityValue([s.spoken ?? s.value, s.note].compactMap { $0 }.joined(separator: ", "))
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// The night's four stages, a row each: its length, and a bar of it against the longest. The watch sends how long
/// each took, not when, so there's no timeline to draw.
private struct StageRows: View {
    let stages: DashHealth.Stages
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let rows: [(name: String, minutes: Int, color: Color)] = [
            ("Awake", stages.awake, .sleepAwake), ("REM", stages.rem, .sleepREM), ("Light", stages.light, .sleepLight), ("Deep", stages.deep, .sleepDeep)]
        let longest = CGFloat(max(rows.map(\.minutes).max() ?? 0, 1))
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(rows, id: \.name) { r in
                GridRow {
                    Text(r.name).foregroundStyle(r.color)
                    Text(hm(r.minutes)).monospacedDigit().gridColumnAlignment(.trailing)
                    if !type.isAccessibilitySize {
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(r.color)
                                .frame(width: r.minutes > 0 ? max(4, g.size.width * CGFloat(r.minutes) / longest) : 0)
                        }
                        .frame(height: 14)
                    }
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep stages")
        .accessibilityValue(rows.map { "\($0.name) \(hmSpoken($0.minutes))" }.joined(separator: ", "))
    }
}

/// Two weeks, a bar a day, the latest at full strength, with a dashed line for a goal. A day without a reading leaves
/// its slot empty, never a zero. Touch and hold a bar for its number.
private struct DayBars: View {
    let title: String
    let color: Color
    let days: [DashHealth.Day]
    let value: (DashHealth.Day) -> ClosedRange<Double>?
    /// The dashed line (the step goal, 8h), or none: a goal of 0 means the server doesn't know it.
    var rule: Double? = nil
    var ruleLabel = ""
    /// What stands over the chart until a bar is touched.
    var resting: (String, String)?
    /// The scale's end, where it has one.
    var top: Double? = nil
    let format: (ClosedRange<Double>) -> String
    let tick: (Double) -> String
    @State private var touched: String?

    var body: some View {
        if days.contains(where: { value($0) != nil }) {
            Part(title) {
                VStack(alignment: .leading, spacing: 12) {
                    let picked = days.first { $0.date == touched }
                    if let line = picked.map({ (day($0.date), value($0).map(format) ?? "No reading") }) ?? resting {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.0).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                            Text(line.1).font(.headline).monospacedDigit()
                        }
                        .accessibilityHidden(true)
                    }
                    chart
                }
            }
        }
    }

    private var chart: some View {
        let lit = touched ?? days.last?.date
        return Chart {
            ForEach(days, id: \.date) { d in
                if let v = value(d) {
                    BarMark(x: .value("Day", d.date), yStart: .value("From", v.lowerBound), yEnd: .value("To", v.upperBound), width: .ratio(0.5))
                        .foregroundStyle(color.opacity(d.date == lit ? 1 : 0.4))
                        .cornerRadius(4)
                }
            }
            if let rule {
                RuleMark(y: .value(ruleLabel, rule))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) { Text(ruleLabel).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .chartXScale(domain: days.map(\.date))   // every day keeps its slot, read or not
        .chartYScale(domain: 0...(top ?? max(days.compactMap { value($0)?.upperBound }.max() ?? 0, rule ?? 0, 1) * 1.08))
        .chartXSelection(value: $touched)
        .chartXAxis {
            AxisMarks(values: days.map(\.date)) { v in
                AxisValueLabel { Text(dashDate(v.as(String.self))?.formatted(.dateTime.weekday(.narrow)) ?? "") }
            }
        }
        .chartYAxis {
            AxisMarks { v in
                AxisGridLine()
                AxisValueLabel { Text(v.as(Double.self).map(tick) ?? "") }
            }
        }
        .frame(height: 170)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)   // fourteen letters share the width; the line above grows instead
        .sensoryFeedback(.selection, trigger: touched)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(days.map { "\(day($0.date)), \(value($0).map(format) ?? "no reading")" }.joined(separator: "; ")
                            + (rule.map { "; \(ruleLabel == "goal" ? "goal \(format(0...$0))" : "line at \(ruleLabel)")" } ?? ""))
    }
}

/// The day's heart rate, a bar a half hour from its lowest to its highest, the latest at full strength.
private struct BeatChart: View {
    let beats: [DashHealth.Beats]
    let low: Int, high: Int

    var body: some View {
        Chart(beats, id: \.minute) { b in
            // A half hour that never moved is still a mark.
            BarMark(x: .value("Time", b.minute + 15), yStart: .value("Lowest", Double(b.low) - 0.75), yEnd: .value("Highest", Double(b.high) + 0.75), width: 4)
                .foregroundStyle(Color.healthHeart.opacity(b == beats.last ? 1 : 0.5))
                .cornerRadius(2)
        }
        .chartXScale(domain: 0...1440)
        .chartYScale(domain: max(0, low - 8)...(high + 8))
        .chartXAxis {
            AxisMarks(values: [0, 360, 720, 1080, 1440]) { v in
                AxisGridLine()
                if let m = v.as(Int.self), m < 1440 { AxisValueLabel(anchor: .topLeading) { Text(String(format: "%02d:00", m / 60)) } }
            }
        }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .frame(height: 150)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heart rate through the day")
        .accessibilityValue("From \(low) to \(high) bpm")
    }
}

/// "Last synced" under the page; when the watch has gone quiet it stands on top instead, with the waiting mark and
/// what to do, because it changes what every number means.
private struct SyncedLine: View {
    let h: DashHealth
    var body: some View {
        let at = dashDate(h.syncedAt)
        if h.stale {
            VStack(alignment: .leading, spacing: 4) {
                // NeedsMark's dot and ink, as words that can wrap at large sizes (NeedsMark is fixed to one line).
                HStack(spacing: 6) {
                    Circle().fill(Color.otto).frame(width: 7, height: 7)
                    Text(at.map { "Not synced since \(clock($0, weekday: true))" } ?? "Not synced yet")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.ottoInk)
                }
                Text("These numbers are from \(day(h.day)). Open Garmin Connect on your phone and the watch catches up.")
                    .font(.footnote).foregroundStyle(Color.quietInk)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(at.map { "Watch synced \(clock($0))" } ?? "Not synced yet").font(.footnote).monospacedDigit().foregroundStyle(Color.quietInk)
        }
    }

    /// "14:52", or "Fri 23:10": the watch's own 24-hour clock, as the server sends sleep times.
    private func clock(_ d: Date, weekday: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = weekday ? "EEE HH:mm" : "HH:mm"
        return f.string(from: d)
    }
}
