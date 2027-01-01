import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Only the fixed OpenAI HTTPS origins used by the API client are trusted.
/// Do not forward an OAuth grant, refresh token, API key or screen payload
/// across an origin boundary (including a downgrade or a different port).
enum GlideSecureHTTP {
    private static let hosts: Set<String> = ["auth.openai.com", "chatgpt.com", "api.openai.com"]

    private static func origin(_ url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), hosts.contains(host),
              (url.port ?? 443) == 443, url.user == nil, url.password == nil else {
            return nil
        }
        return host
    }

    static func permitsRedirect(from source: URL?, to destination: URL?) -> Bool {
        guard let source = origin(source), let destination = origin(destination) else { return false }
        return source == destination
    }

    static let accountSession = makeSession()
    static let visionSession = makeSession()

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let allowed = GlideSecureHTTP.permitsRedirect(from: task.originalRequest?.url, to: request.url)
                && GlideSecureHTTP.permitsRedirect(from: response.url, to: request.url)
            completionHandler(allowed ? request : nil)
        }
    }
}
