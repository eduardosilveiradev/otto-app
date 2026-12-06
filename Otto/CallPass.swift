import Foundation

/// The one-time call pass: fetched from the Mac right before each web call and sent with it as
/// `assistantOverrides.metadata.ottoCallPass`, so the server knows the call is this phone's owner and not a
/// stranger. Good for one call within 2 minutes. It's a secret while the call lasts: kept in memory only,
/// never stored, logged or shown. Without one (an older Mac, no answer, an error) the call starts anyway.
enum CallPass {
    /// POST <server>/app/dash/calls/pass, no body, with the app's token.
    static func request(base: URL, token: String) -> URLRequest {
        var req = URLRequest(url: base.appending(path: "app/dash/calls/pass"), timeoutInterval: 2)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }

    /// The pass, or nil on any failure (403 native_only, 429 rate_limited, auth errors, no answer).
    static func fetch(base: URL, token: String, send: (URLRequest) async throws -> (Data, URLResponse)) async -> String? {
        guard let (data, resp) = try? await send(request(base: base, token: token)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let pass = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["pass"] as? String,
              !pass.isEmpty else { return nil }
        return pass
    }

    /// `overrides` with the pass added to its `metadata`, keeping whatever both already hold. Waits at most
    /// `limit` for it; without one in time, `overrides` as they were.
    static func overrides(_ overrides: [String: Any], within limit: Duration = .seconds(2),
                          fetch: @escaping @Sendable () async -> String?) async -> [String: Any] {
        let pass = await withTaskGroup(of: String?.self) { group in
            group.addTask { await fetch() }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let pass else { return overrides }
        var out = overrides
        var metadata = out["metadata"] as? [String: Any] ?? [:]
        metadata["ottoCallPass"] = pass
        out["metadata"] = metadata
        return out
    }
}
