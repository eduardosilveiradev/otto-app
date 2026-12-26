import Charts
import SwiftUI

/// What the watch sent: the pages by name in a strip that stays at the top, and under it the summary (a sentence, a tile a
/// page, the night, the day's heart) or one page (its number and its dial, the words, the numbers, two weeks of them). The
/// colours are Apple's Health app's, this screen's own. What the words say is HealthWords.swift's.
struct HealthScreen: View {
    @State var page: HealthPage = .summary
    var body: some View {
        Loaded(path: "health") { (h: DashHealth, reload) in HealthPages(h: h, page: $page, reload: reload) }
            .navigationTitle("Health").navigationBarTitleDisplayMode(.inline)   // large, it left the strip nowhere to stand
    }
}

private struct HealthPages: View {
    let h: DashHealth
    @Binding var page: HealthPage
    let reload: () async -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if h.stale { SyncedLine(h: h) }
                switch page {
                case .summary: SummaryPage(h: h, page: $page)
                case .sleep: SleepPage(h: h)
                case .battery: BatteryPage(h: h)
                case .steps: StepsPage(h: h)
                case .heart: HeartPage(h: h)
                }
                if !h.stale { SyncedLine(h: h) }
            }
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)   // the page fades out under the chips, with no line across it
        .refreshable { await reload() }
        .id(page)   // each page starts at its top
        .transition(.opacity)
        .animation(.easeOut(duration: 0.15), value: page)
        .safeAreaBar(edge: .top, spacing: 0) {
            // The soft edge alone leaves words readable behind the title: the page's own colour covers them up to the
            // strip's middle and thins out below.
            Pages(page: $page).background {
                let ground = Color.ground
                LinearGradient(stops: [.init(color: ground.opacity(0.94), location: 0.6), .init(color: ground.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
        }
        .background(Color.ground)
    }
}

// MARK: - The strip

/// The pages by name. The one you're on is the solid one.
private struct Pages: View {
    @Binding var page: HealthPage
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ScrollViewReader { strip in
            ScrollView(.horizontal) {
                HStack(spacing: 8) { ForEach(HealthPage.allCases) { chip($0) } }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            .onAppear { strip.scrollTo(page, anchor: .center) }
            .onChange(of: page) { _, p in withAnimation(still ? nil : .spring(duration: 0.35, bounce: 0)) { strip.scrollTo(p, anchor: .center) } }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)   // it never leaves the screen
        .sensoryFeedback(.selection, trigger: page)
    }

    private func chip(_ p: HealthPage) -> some View {
        let on = p == page
        return Button { page = p } label: {
            Text(p.rawValue).font(size: 16, weight: .medium, relativeTo: .callout).lineLimit(1)
                .foregroundStyle(on ? Color.onMain : .primary)
                .padding(.horizontal, 16).frame(minHeight: 40)
                .background { if on { Capsule().fill(Color.main) } }
                .padding(.vertical, 2).contentShape(.rect).padding(.vertical, -2)
        }
        .buttonStyle(.press)
        .glassEffect(on ? .identity : .regular.interactive(), in: .capsule)
        .accessibilityAddTraits(on ? .isSelected : [])
        .id(p)
    }
}

// MARK: - Summary

/// Whatever is most timely as a sentence, a tile a page, what the others have to say, the night and the day's heart.
private struct SummaryPage: View {
    let h: DashHealth
    @Binding var page: HealthPage
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let order = h.order(hour: dashDate(h.syncedAt).map { Calendar.current.component(.hour, from: $0) })
        Note(note: h.note(order[0]))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: type.isAccessibilitySize ? 1 : 2), spacing: 10) {
            ForEach(order) { tile($0) }
        }
        Rows {
            // The first one's words are the headline.
            ForEach(order.dropFirst()) { p in
                let note = h.note(p)
                Button { page = p } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(note.title).font(size: 17, weight: .semibold, relativeTo: .headline).foregroundStyle(.primary)
                            Text(note.text).font(.subheadline).foregroundStyle(Color.quietInk)
                        }
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(size: 13, weight: .semibold, relativeTo: .footnote).foregroundStyle(Color.faintInk).accessibilityHidden(true)
                    }
                    .padding(.vertical, 14)
                }
                .buttonStyle(.press)
                .accessibilityHint("Opens \(p.rawValue)")
            }
        }
        if let s = h.today.sleep { Part(h.stale ? "Night before \(day(h.day))" : "Last night") { NightBar(stages: s.stages).panelBox(18) } }
        let beats = h.beats
        if let low = beats.map(\.low).min(), let high = beats.map(\.high).max() {
            Part(h.stale ? "Heart rate, \(day(h.day))" : "Heart rate today") { BeatChart(beats: beats, low: low, high: high).panelBox(18) }
        }
    }

    private func tile(_ p: HealthPage) -> some View {
        let t = h.today
        let (value, line, color): (String, String, Color) = switch p {
        case .sleep: (t.sleep.map { hm($0.minutes) } ?? "None", t.sleep == nil ? "No sleep recorded" : h.sleepWord.map { "\($0.capitalized) night" } ?? (h.stale ? "Asleep" : "Last night"), .healthSleep)
        case .battery: (t.bodyBattery.map { "\($0.now)" } ?? "None", h.batteryWord ?? "No reading", .healthBattery)
        case .steps: (t.steps?.formatted() ?? "None", t.stepGoal > 0 ? "of \(t.stepGoal.formatted())" : "steps", .healthSteps)
        default: (t.restingHr.map { "\($0) bpm" } ?? "None", "Resting", .healthHeart)
        }
        return Button { page = p } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text(p.rawValue).font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    dial(p).frame(width: 48, height: 48, alignment: .topTrailing)
                }
                Spacer(minLength: 10)
                Text(value).font(size: 28, weight: .semibold, relativeTo: .title).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.6)
                Text(line).font(.subheadline).foregroundStyle(Color.quietInk).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.primary)
            .padding(16).frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
            .background(Color.panel, in: .rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(p.rawValue)")
    }

    @ViewBuilder private func dial(_ p: HealthPage) -> some View {
        let t = h.today
        switch p {
        case .sleep: Ring(value: Double(t.sleep?.score ?? 0) / 100, color: .healthSleep, width: 7, label: t.sleep?.score.map { "\($0)" }, size: 15)
        case .battery: ArcDial(battery: t.bodyBattery, width: 8, number: nil)
        case .steps: Ring(value: h.stepShare, color: .healthStepsRing, width: 7)
        default: Image(systemName: "heart.fill").font(.system(size: 34)).foregroundStyle(Color.healthHeartShape.opacity(t.restingHr == nil ? 0.25 : 1))
        }
    }
}

// MARK: - Pages

private struct SleepPage: View {
    let h: DashHealth
    var body: some View {
        let s = h.today.sleep
        Hero(note: h.sleepNote, number: s?.score.map { "\($0)" }, unit: "sleep score", color: .healthSleep) {
            Ring(value: Double(s?.score ?? 0) / 100, color: .healthSleep, width: 20) {
                Image(systemName: "bed.double.fill").font(.system(size: 34)).foregroundStyle(s?.score == nil ? Color.faintInk : .healthSleep)
            }
        }
        if let s {
            Part("Stages") { NightBar(stages: s.stages).panelBox(18) }
            Stats(color: .healthSleep, stats: [
                Stat("Duration", hm(s.minutes), s.from.flatMap { f in s.to.map { "\(f) to \($0)" } }, spoken: hmSpoken(s.minutes)),
                s.awakeCount.map { Stat("Woke up", $0 == 0 ? "Not once" : $0 == 1 ? "Once" : $0 == 2 ? "Twice" : "\($0) times") },
                s.respiration.map { Stat("Breathing", "\(Int($0.rounded()))", "breaths a minute") },
                s.spo2.map { Stat("Blood oxygen", "\(Int($0.rounded()))%", "average") },
            ])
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
        Hero(note: h.batteryNote, number: b.map { "\($0.now)" }, unit: "out of 100", color: .healthBattery) { ArcDial(battery: b, width: 24, number: nil).frame(width: 150) }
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
        Hero(note: h.stepsNote, number: t.steps?.formatted(), unit: t.stepGoal > 0 ? "of \(t.stepGoal.formatted()) steps" : "steps", color: .healthSteps) {
            Ring(value: h.stepShare, color: .healthStepsRing, width: 20) {
                if t.stepGoal > 0, t.steps != nil {
                    Text(h.stepShare, format: .percent.precision(.fractionLength(0))).font(.system(size: 26, weight: .semibold)).minimumScaleFactor(0.5).lineLimit(1).padding(.horizontal, 24)
                } else { Image(systemName: "shoeprints.fill").font(.system(size: 30)).foregroundStyle(Color.healthSteps) }
            }
        }
        Stats(color: .healthSteps, stats: [
            t.stepGoal > 0 ? Stat("Goal reached", h.goalDays == 1 ? "1 day" : "\(h.goalDays) days", "in the last two weeks") : nil,
            best.map { Stat("Best day", ($0.steps ?? 0).formatted(), day($0.date)) },
        ])
        DayBars(title: "Last 14 days", color: .healthSteps, days: h.days, value: { $0.steps.map { 0...Double($0) } },
                rule: t.stepGoal > 0 ? Double(t.stepGoal) : nil, ruleLabel: "goal",
                resting: h.usualSteps.map { ("Average", $0.formatted()) },
                format: { Int($0.upperBound).formatted() }, tick: { $0 >= 1000 ? "\(($0 / 1000).formatted())k" : Int($0).formatted() })
        if !h.activity.isEmpty { Part("Activity") { Rows { activity } } }
    }

    private var activity: some View {
        ForEach(Array(h.activity.enumerated()), id: \.offset) { _, a in
            // The distance goes under the rest at the largest text sizes, where beside it the name broke mid-word.
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            row {
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.label).font(size: 17, weight: .medium, relativeTo: .body)
                    Text("\(a.date == dayKey() ? "Today" : day(a.date)), \(hm(a.minutes))")
                        .font(.subheadline).foregroundStyle(Color.quietInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(a.km.formatted(.number.precision(.fractionLength(1)))) km").font(size: 20, weight: .semibold, relativeTo: .title3).monospacedDigit().fixedSize()
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct HeartPage: View {
    let h: DashHealth
    var body: some View {
        let t = h.today
        Hero(note: h.heartNote, number: t.restingHr.map { "\($0)" }, unit: "bpm at rest", color: .healthHeart) {
            ZStack {
                Image(systemName: "heart.fill").resizable().scaledToFit().foregroundStyle(Color.healthHeartShape.opacity(0.14))
                Image(systemName: "heart.fill").resizable().scaledToFit().padding(18).foregroundStyle(Color.healthHeartShape.opacity(t.restingHr == nil ? 0.25 : 1))
            }
        }
        let beats = h.beats
        if let low = beats.map(\.low).min(), let high = beats.map(\.high).max() {
            Stats(color: .healthHeart, stats: [
                Stat("Range", "\(low)–\(high) bpm", spoken: "\(low) to \(high) bpm"),
                h.latestBeat.map { Stat("Latest", "\($0.bpm) bpm", "at \($0.at)") },
            ])
            Part(h.stale ? "\(day(h.day))" : "Today") { BeatChart(beats: beats, low: low, high: high).panelBox(18) }
        }
    }
}

// MARK: - Pieces

/// The page's number, as large as it goes, and its dial beside it; then the headline under both.
private struct Hero<Dial: View>: View {
    let note: HealthNote
    /// Nil when there's none: the dial stands alone, empty.
    let number: String?
    let unit: String
    let color: Color
    @ViewBuilder let dial: Dial
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // It holds its size: the dial does too, and the words under it grow instead.
            HStack(spacing: 16) {
                if let number {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(number).font(.system(size: 84, weight: .semibold)).tracking(-3).minimumScaleFactor(0.4).lineLimit(1)
                        Text(unit).font(.system(size: 17, weight: .medium)).foregroundStyle(color)
                    }
                }
                Spacer(minLength: 0)
                dial.frame(maxWidth: 150, maxHeight: 150)
            }
            .accessibilityHidden(true)   // the words under it say the number
            Note(note: note)
        }
    }
}

private struct Note: View {
    let note: HealthNote
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(note.title).font(size: 28, weight: .semibold, relativeTo: .title).tracking(-0.5).accessibilityAddTraits(.isHeader)
            Text(note.text).font(size: 20, relativeTo: .title3).foregroundStyle(Color.quietInk)
        }
        .fixedSize(horizontal: false, vertical: true)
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
            label.map { Text($0).font(.system(size: size, weight: .semibold)) }
        }
    }
}

/// Body battery on 0 to 100: the day's range as a pale band, a dot where it is now.
private struct ArcDial: View {
    let battery: DashHealth.Battery?
    let width: CGFloat
    /// The number's size, where the dial says it itself.
    let number: CGFloat?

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
            if let b = battery, let number {
                Text("\(b.now)").font(.system(size: number, weight: .semibold)).foregroundStyle(Color.healthBattery).offset(y: number * 0.15)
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

/// Numbers two to a row, a tile each, the name in the page's colour. One to a row at the largest text sizes.
private struct Stats: View {
    let color: Color
    let stats: [Stat?]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let shown = stats.compactMap { $0 }
        if !shown.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .topLeading), count: type.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 10) {
                ForEach(shown) { s in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.name).font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(color)
                        Text(s.value).font(size: 22, weight: .semibold, relativeTo: .title2).tracking(-0.3)
                        if let note = s.note { Text(note).font(.subheadline).foregroundStyle(Color.quietInk) }
                    }
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color.panel, in: .rect(cornerRadius: 20, style: .continuous))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(s.name).accessibilityValue([s.spoken ?? s.value, s.note].compactMap { $0 }.joined(separator: ", "))
                }
            }
        }
    }
}

/// The night as one bar, cut into its four stages by how long each took, deepest first. The watch sends how long, not when,
/// so there's no timeline to draw.
private struct NightBar: View {
    let stages: DashHealth.Stages
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let rows: [(name: String, minutes: Int, color: Color)] = [
            ("Deep", stages.deep, .sleepDeep), ("Light", stages.light, .sleepLight), ("REM", stages.rem, .sleepREM), ("Awake", stages.awake, .sleepAwake)]
        let shown = rows.filter { $0.minutes > 0 }
        let total = CGFloat(max(shown.reduce(0) { $0 + $1.minutes }, 1))
        VStack(alignment: .leading, spacing: 16) {
            GeometryReader { g in
                let room = g.size.width - CGFloat(max(shown.count - 1, 0)) * 3
                HStack(spacing: 3) {
                    ForEach(shown, id: \.name) { r in
                        UnevenRoundedRectangle(topLeadingRadius: r.name == shown.first?.name ? 10 : 3, bottomLeadingRadius: r.name == shown.first?.name ? 10 : 3,
                                               bottomTrailingRadius: r.name == shown.last?.name ? 10 : 3, topTrailingRadius: r.name == shown.last?.name ? 10 : 3, style: .continuous)
                            .fill(r.color).frame(width: max(4, room * CGFloat(r.minutes) / total))
                    }
                }
            }
            .frame(height: 36).clipped()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: type.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 10) {
                ForEach(rows, id: \.name) { r in
                    HStack(spacing: 8) {
                        Circle().fill(r.color).frame(width: 9, height: 9)
                        Text(r.name).foregroundStyle(Color.quietInk)
                        Spacer(minLength: 4)
                        Text(hm(r.minutes)).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.subheadline)
                }
            }
        }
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
            Part("\(title)") {
                VStack(alignment: .leading, spacing: 14) {
                    let picked = days.first { $0.date == touched }
                    if let line = picked.map({ (day($0.date), value($0).map(format) ?? "No reading") }) ?? resting {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.0).font(size: 15, weight: .semibold, relativeTo: .subheadline).foregroundStyle(color)
                            Text(line.1).font(size: 22, weight: .semibold, relativeTo: .title2).tracking(-0.3).monospacedDigit()
                        }
                        .accessibilityHidden(true)
                    }
                    chart
                }
                .panelBox(18)
            }
        }
    }

    private var chart: some View {
        let lit = touched ?? days.last?.date
        return Chart {
            ForEach(days, id: \.date) { d in
                if let v = value(d) {
                    BarMark(x: .value("Day", d.date), yStart: .value("From", v.lowerBound), yEnd: .value("To", v.upperBound), width: .ratio(0.62))
                        .foregroundStyle(color.opacity(d.date == lit ? 1 : 0.4))
                        .cornerRadius(5)
                }
            }
            if let rule {
                RuleMark(y: .value(ruleLabel, rule))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) { Text(ruleLabel).font(.caption).foregroundStyle(Color.quietInk) }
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
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ottoInk)
                }
                Text("These numbers are from \(day(h.day)). Open Garmin Connect on your phone and the watch catches up.")
                    .font(.subheadline).foregroundStyle(Color.quietInk)
            }
            .accessibilityElement(children: .combine)
            .panelBox()
        } else {
            Text(at.map { "Watch synced \(clock($0))" } ?? "Not synced yet").font(.subheadline).monospacedDigit().foregroundStyle(Color.quietInk)
        }
    }

    /// "14:52", or "Fri 23:10": the watch's own 24-hour clock, as the server sends sleep times.
    private func clock(_ d: Date, weekday: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = weekday ? "EEE HH:mm" : "HH:mm"
        return f.string(from: d)
    }
}
