#if DEBUG
import SwiftUI

/// `-faceLab`: Otto at the header's 68 pt and the marks' 20 and 13 pt, through rest, thinking, a
/// reply's happy beat, asleep, needs you and a failed send, over and over, for recording the moves between poses.
struct FaceLab: View {
    static let on = CommandLine.arguments.contains("-faceLab")
    @State private var state = FaceState.rest
    @State private var joys = 0
    @State private var fails = 0
    @State private var step = "rest"

    var body: some View {
        VStack(spacing: 28) {
            HStack(alignment: .center, spacing: 36) {
                FaceView(look: .otto.with(state), size: 68, live: true, joys: joys, fails: fails).frame(width: 68, height: 68)
                    .hop(hops: joys, size: 68, roomAbove: false)
                ForEach([20, 13] as [CGFloat], id: \.self) { s in
                    FaceView(look: .otto.with(state), size: s, joys: joys, fails: fails).frame(width: s, height: s)
                }
            }
            Text(step).font(.footnote.monospaced()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .task {
            func go(_ s: FaceState, _ label: String, _ wait: Double) async {
                state = s; step = label
                try? await Task.sleep(for: .seconds(wait))
            }
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                await go(.rest, "rest", 2)
                await go(.working, "thinking", 7)
                // As in the thread: the hop lands while it's still at work, and rest follows a moment later.
                joys += 1; step = "reply: happy, then rest"
                try? await Task.sleep(for: .seconds(0.2))
                await go(.rest, "reply: happy, then rest", 2.8)
                await go(.asleep, "asleep", 3)
                await go(.rest, "rest", 2)
                await go(.needs, "needs you", 3)
                await go(.rest, "rest", 2)
                fails += 1; step = "failed send"
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
#endif
