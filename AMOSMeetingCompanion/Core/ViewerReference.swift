import Foundation

/// Prepared for the forthcoming reference-based display contract; no new socket block is assumed.
struct ViewerReference: Equatable {
    let url: URL
    init(url: URL, platform: URL) throws {
        guard url.scheme == "https", platform.scheme == "https", let host = platform.host,
              url.host == host, (url.port ?? 443) == (platform.port ?? 443),
              url.user == nil, url.password == nil else {
            throw APIError(status: 0, code: "unsafe_viewer_url")
        }
        self.url = url
    }
    func allowsNavigation(to candidate: URL) -> Bool {
        (try? ViewerReference(url: candidate, platform: url)) != nil
    }
}
