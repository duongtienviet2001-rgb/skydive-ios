#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation
@main struct Check {
    @MainActor static func main() async throws {
        let session = try BrowserLogin()
        let url = session.authorizeURL(client:"fixture")
        let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
        func value(_ key:String) -> String { fields.first { $0.name == key }!.value! }
        precondition(url.host == "auth.openai.com")
        precondition(value("code_challenge_method") == "S256" && value("code_challenge").count == 43)
        precondition(value("redirect_uri") == BrowserLogin.redirect)
        let state = value("state")
        let watchdog = Task {
            try await Task.sleep(for:.seconds(8))
            fatalError("Loopback timed out")
        }
        let grant = try await session.wait {
            Task {
                let queries = [
                    "?state=unrelated&code=wrong",
                    "?state="+state+"&state="+state+"&code=duplicate-state",
                    "?state="+state+"&code=wrong&code=duplicate",
                    "?state="+state+"&code=wrong&error=access_denied",
                    "?state="+state+"&code=fixture"
                ]
                for query in queries {
                    let callback = URL(string:BrowserLogin.redirect+query)!
                    _ = try? await URLSession.shared.data(from:callback)
                }
            }
        }
        watchdog.cancel()
        precondition(grant == "fixture")
        print("Browser sign-in loopback and state checks passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{GlideAccount,AccountUsage,BrowserLogin,SecureHTTP}.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
