import Foundation

/// The Health screen's pages, in the order of the chips.
enum HealthPage: String, CaseIterable, Identifiable {
    case summary = "Summary", sleep = "Sleep", battery = "Body battery", steps = "Steps", heart = "Heart"
    var id: Self { self }
}

/// A page's headline and the grey line under it.
struct HealthNote: Equatable { let title: String; let text: String }

/// What the Health screen says about the numbers. Every line is arithmetic on the watch's answer: it compares,
/// and never says why, or what to do about it. Scripts/health-check.sh reads these.
extension DashHealth {
    /// The days before the one the numbers belong to: today is still filling up, so it stays out of an average.
    private var earlier: [Day] { days.filter { $0.date < day } }

    private static func mean(_ v: [Double]) -> Int? { v.isEmpty ? nil : Int((v.reduce(0, +) / Double(v.count)).rounded()) }
    var usualSteps: Int? { Self.mean(earlier.compactMap { $0.steps.map(Double.init) }) }
    var usualScore: Int? { Self.mean(earlier.compactMap(\.sleepScore)) }

    var nightAverage: Int? { Self.mean(days.compactMap { $0.sleepHours.map { $0 * 60 } }) }
    /// Today's steps over the goal: past 1 once it's reached, 0 when there's no goal.
    var stepShare: Double { today.stepGoal > 0 ? Double(today.steps ?? 0) / Double(today.stepGoal) : 0 }

    /// Today's goal held against each of the two weeks: the server sends no other.
    var goalDays: Int { today.stepGoal > 0 ? days.count { ($0.steps ?? 0) >= today.stepGoal } : 0 }

    // MARK: Sleep

    /// Garmin's word for the night, or its own bands when only the score came.
    var sleepWord: String? {
        guard let s = today.sleep else { return nil }
        if let q = s.qualifier?.lowercased(), ["excellent", "good", "fair", "poor"].contains(q) { return q }
        return s.score.map { $0 >= 90 ? "excellent" : $0 >= 80 ? "good" : $0 >= 60 ? "fair" : "poor" }
    }

    var sleepNote: HealthNote {
        guard let s = today.sleep else {
            let last = earlier.last { $0.sleepHours != nil }
            return HealthNote(title: "No sleep recorded", text: "The watch may have been off your wrist."
                              + (last.map { " The last night it recorded was \(Otto.day($0.date))." } ?? ""))
        }
        let title = sleepWord.map { "\($0 == "excellent" ? "An" : "A") \($0) night’s sleep" } ?? "\(hm(s.minutes)) asleep"
        var lines: [String] = []
        // Only the very night before: across a gap "the night before" would be some other night.
        if let i = days.firstIndex(where: { $0.date == day }), i > 0, let hours = days[i - 1].sleepHours {
            let d = Int(((Double(s.minutes) - hours * 60) / 5).rounded()) * 5   // the day's hours come to a tenth: no minute is exact
            lines.append(abs(d) < 15 ? "You slept about as long as the night before."
                         : "You slept about \(hm(abs(d))) \(d > 0 ? "more" : "less") than the night before.")
        }
        if let score = s.score {
            lines.append(usualScore.map { "Your score was \(score). Over two weeks you average \($0)." } ?? "Your score was \(score).")
        }
        return HealthNote(title: title, text: lines.isEmpty ? "There’s no earlier night to compare it with." : lines.joined(separator: " "))
    }

    // MARK: Body battery

    /// Garmin's four bands.
    var batteryWord: String? {
        today.bodyBattery.map { $0.now > 75 ? "High" : $0.now > 50 ? "Medium" : $0.now > 25 ? "Low" : "Very low" }
    }

    var batteryNote: HealthNote {
        guard let b = today.bodyBattery, let word = batteryWord else {
            return HealthNote(title: "No body battery reading", text: "The watch hasn’t sent one.")
        }
        let title = stale ? "Body battery was \(word.lowercased())" : "Body battery is \(word.lowercased())"
        let now = stale ? "was at \(b.now) when the watch last synced" : "is at \(b.now) now"
        guard let high = b.high.map({ Int($0.rounded()) }), high > b.now else { return HealthNote(title: title, text: "It \(now).") }
        return HealthNote(title: title, text: "It peaked at \(high)\(b.highAt.map { " at \($0)" } ?? "") and \(now).")
    }

    // MARK: Steps

    var stepsNote: HealthNote {
        let usual = usualSteps.map { " Over two weeks you average \($0.formatted()) a day." } ?? ""
        guard let n = today.steps else { return HealthNote(title: "No step count", text: "The watch hasn’t sent one.") }
        let goal = today.stepGoal
        let title = goal > 0 && n >= goal ? "Step goal reached"
            : n == 0 ? (stale ? "No steps recorded" : "No steps yet")
            : goal > 0 ? "\((goal - n).formatted()) steps \(stale ? "short of the goal" : "to go")"
            : "\(n.formatted()) steps"
        let count = goal > 0 ? "\(n.formatted()) of \(goal.formatted())" : "\(n.formatted()) steps"
        return HealthNote(title: title, text: "\(count) \(stale ? "on \(Otto.day(day))" : "so far today").\(usual)")
    }

    // MARK: Heart

    var heartNote: HealthNote {
        guard let r = today.restingHr else {
            return HealthNote(title: "No resting heart rate", text: "The watch hasn’t sent one.")
        }
        guard let usual = today.restingHr7d.map({ Int($0.rounded()) }) else { return HealthNote(title: "Resting heart rate", text: "\(r) bpm. There’s no 7-day average yet.") }
        let d = r - usual
        // A beat or two either way is how it always moves.
        return HealthNote(title: "Resting heart rate is \(abs(d) <= 2 ? "steady" : d > 0 ? "up" : "down")",
                          text: d == 0 ? "\(r) bpm, the same as your 7-day average."
                                       : "\(r) bpm, \(abs(d)) \(d > 0 ? "above" : "below") your 7-day average of \(usual).")
    }

    /// The day's heart rate in half hours, each the lowest and highest of its ten-minute averages.
    struct Beats: Equatable { let minute: Int; let low: Int; let high: Int }
    var beats: [Beats] {
        let points = (heartRate ?? []).filter { $0.count == 2 }
        return Dictionary(grouping: points) { Int($0[0]) / 30 * 30 }
            .map { m, p in Beats(minute: m, low: Int(p.map { $0[1] }.min() ?? 0), high: Int(p.map { $0[1] }.max() ?? 0)) }
            .sorted { $0.minute < $1.minute }
    }

    var latestBeat: (bpm: Int, at: String)? {
        (heartRate ?? []).last { $0.count == 2 }.map { (Int($0[1]), String(format: "%02d:%02d", Int($0[0]) / 60, Int($0[0]) % 60)) }
    }

    // MARK: Summary

    func note(_ page: HealthPage) -> HealthNote {
        switch page {
        case .sleep: sleepNote
        case .battery: batteryNote
        case .steps: stepsNote
        case .heart: heartNote
        case .summary: note(order(hour: nil)[0])
        }
    }

    /// The summary's cards, most timely first: the night in the morning, the day's steps from noon. `hour` is when
    /// the watch last synced, on this phone's clock. Quiet since another day, it's the night.
    func order(hour: Int?) -> [HealthPage] {
        if !stale, let hour, hour >= 12 { [.steps, .battery, .heart, .sleep] } else { [.sleep, .battery, .steps, .heart] }
    }
}

/// "7h 42m", "6m".
func hm(_ minutes: Int) -> String { minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m" }

/// The same for VoiceOver, which would read "7h 42m" letter by letter: "7 hours, 42 minutes".
func hmSpoken(_ minutes: Int) -> String {
    let f = DateComponentsFormatter()
    f.unitsStyle = .full; f.allowedUnits = [.hour, .minute]
    return f.string(from: TimeInterval(minutes * 60)) ?? hm(minutes)
}
