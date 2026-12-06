#!/bin/bash
# The web call's one-time pass: the request is POST /app/dash/calls/pass with the app's token, the pass is
# merged into the call's overrides without dropping what they hold, and with no pass (an error, no answer,
# a Mac that stalls past 2 seconds) the overrides go out as they were. Runs Otto/CallPass.swift against a stub
# network, no simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp Otto/CallPass.swift "$T/CallPass.swift"
cat > "$T/main.swift" <<'SWIFT'
import Foundation

@main struct Check {
    static let base = URL(string: "http://mac.invalid:10000")!
    static let pass = String(repeating: "A", count: 43)

    static func answer(_ code: Int, _ body: String) -> (URLRequest) async throws -> (Data, URLResponse) {
        { req in (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!) }
    }

    static func main() async {
        // The request.
        let req = CallPass.request(base: base, token: "tok")
        assert(req.httpMethod == "POST")
        assert(req.url?.absoluteString == "http://mac.invalid:10000/app/dash/calls/pass")
        assert(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        assert(req.httpBody == nil && req.timeoutInterval == 2)

        // A 200 gives the pass; the stub sees the same request.
        var seen: URLRequest?
        let ok = await CallPass.fetch(base: base, token: "tok") { r in
            seen = r
            return try await answer(200, #"{"pass":"\#(pass)","expiresAt":"2026-12-06T10:02:00.000Z"}"#)(r)
        }
        assert(ok == pass && seen?.url == req.url && seen?.httpMethod == "POST")

        // Every failure is nil.
        for (code, body) in [(403, #"{"error":"native_only"}"#), (429, #"{"error":"rate_limited"}"#),
                             (401, #"{"error":"unauthorized"}"#), (200, "not json"), (200, #"{"pass":""}"#)] {
            let got = await CallPass.fetch(base: base, token: "tok", send: answer(code, body))
            assert(got == nil, "\(code) \(body)")
        }
        let offline = await CallPass.fetch(base: base, token: "tok") { _ in throw URLError(.notConnectedToInternet) }
        assert(offline == nil)

        // Merged into what the call already sends: variableValues and metadata keep their keys.
        let existing: [String: Any] = ["variableValues": ["conversation": "c1"], "metadata": ["kept": 1]]
        let merged = await CallPass.overrides(existing) { pass }
        assert((merged["variableValues"] as? [String: String]) == ["conversation": "c1"])
        let meta = merged["metadata"] as? [String: Any]
        assert(meta?["ottoCallPass"] as? String == pass && meta?["kept"] as? Int == 1 && meta?.count == 2)
        // No metadata yet: one is made.
        let fresh = await CallPass.overrides([:]) { pass }
        assert((fresh["metadata"] as? [String: String]) == ["ottoCallPass": pass] && fresh.count == 1)

        // No pass: the overrides go out unchanged, so the call starts as before.
        let none = await CallPass.overrides(existing) { nil }
        assert(NSDictionary(dictionary: none).isEqual(to: existing))
        // A Mac that never answers is given up on at the limit, not waited for.
        let clock = ContinuousClock()
        let start = clock.now
        let slow = await CallPass.overrides(existing, within: .milliseconds(200)) {
            try? await Task.sleep(for: .seconds(30)); return pass
        }
        assert(NSDictionary(dictionary: slow).isEqual(to: existing) && clock.now - start < .seconds(1))
        print("call pass checks passed")
    }
}
SWIFT
swiftc -parse-as-library "$T/CallPass.swift" "$T/main.swift" -o "$T/check"
"$T/check"
