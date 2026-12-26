import Foundation
import MetricKit

/// A crash, told to the Mac Otto runs on and to nobody else (`POST /app/crash`, otto-core's docs/app-api.md, "App crash
/// reports"). iOS hands a crash over at a launch after it; it's kept here until the Mac has taken it.
///
/// Only what iOS says of the crash itself: the signal, the exception's name and its message before anything is filled into
/// it, and where in the code each frame was. Nothing of the thread, and no screen's name.
final class Crashes: NSObject, MXMetricManagerSubscriber {
    static let shared = Crashes()
    func start() { MXMetricManager.shared.add(self) }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let new = payloads.flatMap { $0.crashDiagnostics ?? [] }.map(Self.report)
        guard !new.isEmpty else { return }
        Task { @MainActor in
            Self.waiting = Array((Self.waiting + new).suffix(5))
            await Self.send()
        }
    }

    @MainActor private static var waiting: [[String: String]] {
        get { UserDefaults.standard.array(forKey: "otto.crashes") as? [[String: String]] ?? [] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: "otto.crashes") }
    }
    @MainActor private static var sending = false

    /// What's waiting, on a new one and on each connect. What the Mac doesn't take waits for the next.
    @MainActor static func send() async {
        guard !sending, !waiting.isEmpty, let live = OttoStore.shared.backend as? LiveBackend else { return }
        sending = true; defer { sending = false }
        for r in waiting {
            guard await live.postCrash(r) else { continue }
            waiting.removeAll { $0 == r }
        }
    }

    private static func report(_ c: MXCrashDiagnostic) -> [String: String] {
        var why: [String] = []
        if let e = c.exceptionReason { why.append("\(e.exceptionName): \(e.formatString)") }
        if let s = c.signal { why.append("signal \(s)") }
        if let t = c.exceptionType { why.append("exception \(t)") }
        if let t = c.terminationReason { why.append(t) }
        return ["app": "ios", "version": c.applicationVersion, "build": c.metaData.applicationBuildVersion, "screen": "",
                "reason": why.isEmpty ? "crash" : why.joined(separator: ", "), "stack": stack(c.callStackTree.jsonRepresentation())]
    }

    /// The thread that crashed, a frame a line from the innermost: "Otto +12345", with each binary's id the first time it's
    /// named, which is what a symbol lookup needs.
    static func stack(_ json: Data) -> String {
        guard let tree = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let threads = tree["callStacks"] as? [[String: Any]],
              let thread = threads.first(where: { $0["threadAttributed"] as? Bool == true }) ?? threads.first else { return "" }
        var lines: [String] = [], named: Set<String> = []
        var frame = (thread["callStackRootFrames"] as? [[String: Any]])?.first
        while let f = frame, lines.count < 40 {
            let name = f["binaryName"] as? String ?? "?", offset = f["offsetIntoBinaryTextSegment"] as? Int ?? 0
            let id = named.insert(name).inserted ? (f["binaryUUID"] as? String).map { " (\($0))" } ?? "" : ""
            lines.append("\(name) +\(offset)\(id)")
            frame = (f["subFrames"] as? [[String: Any]])?.first
        }
        return lines.joined(separator: "\n")
    }
}
