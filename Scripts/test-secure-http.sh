#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/check.swift" <<'SWIFT'
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@main struct Check {
    static func main() {
        func allows(_ a: String, _ b: String) -> Bool {
            GlideSecureHTTP.permitsRedirect(from: URL(string:a), to: URL(string:b))
        }
        precondition(allows("https://auth.openai.com/oauth/token", "https://auth.openai.com:443/other"))
        precondition(allows("https://chatgpt.com/realtime/sd", "https://chatgpt.com/realtime/other"))
        precondition(allows("https://api.openai.com/v1/responses", "https://api.openai.com/v1/responses2"))
        for bad in ["http://auth.openai.com/oauth/token", "https://auth.openai.com:8443/path",
                    "https://evil.example/path", "https://auth.openai.com.evil.example/",
                    "https://auth.openai.com@evil.example/", "https://user@auth.openai.com/",
                    "https://chatgpt.com/path", "https://api.openai.com/path"] {
            precondition(!allows("https://auth.openai.com/oauth/token", bad), "Unexpected redirect: "+bad)
        }
        precondition(!allows("https://evil.example", "https://evil.example/test"))
        precondition(!GlideSecureHTTP.permitsRedirect(from:nil,to:URL(string:"https://auth.openai.com")))
        let session = GlideSecureHTTP.makeSession()
        precondition(session.configuration.urlCache == nil)
        precondition(session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        session.invalidateAndCancel()
        print("Secure HTTP origin, redirect and cache policy checks passed.")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SecureHTTP.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
