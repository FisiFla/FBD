import Foundation

/// Shared networking helpers for the display-network controllers
/// (LG/Tizen/Philips/Yamaha).
enum NetworkHost {
    /// Brackets IPv6 literals so `URL(string:)` accepts them (RFC 3986).
    /// IPv4 hosts and already-bracketed literals pass through unchanged.
    static func bracketed(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }

    /// Build a validated URL via `URLComponents` so untrusted `host` values
    /// can never inject schemes, credentials, ports, paths, queries, or fragments.
    static func buildURL(
        scheme: String,
        host rawHost: String,
        port: Int? = nil,
        path: String = "",
        queryItems: [URLQueryItem]? = nil
    ) -> URL? {
        guard let validated = NetworkDeviceRegistry.validatedHost(rawHost) else { return nil }
        // URLComponents.host expects an unbracketed IPv6 literal; strip outer brackets if given.
        let bareHost: String
        if validated.hasPrefix("["), validated.hasSuffix("]") {
            bareHost = String(validated.dropFirst().dropLast())
        } else {
            bareHost = validated
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = bareHost
        components.port = port
        components.path = path
        components.queryItems = queryItems
        return components.url
    }
}
