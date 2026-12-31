import Foundation

public enum LinkParser {
    /// Returns the URL string when the raw text is a single http(s) URL, otherwise nil.
    public static func singleURL(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return trimmed
    }

    /// Infer a card title from the URL: meaningful last path segment, else the host (without "www.").
    public static func inferTitle(from urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host, !host.isEmpty else {
            return urlString
        }
        let loweredHost = host.lowercased()
        let hostClean = loweredHost.hasPrefix("www.") ? String(loweredHost.dropFirst(4)) : loweredHost
        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if let last = segments.last {
            let decoded = (last.removingPercentEncoding ?? last).trimmingCharacters(in: .whitespacesAndNewlines)
            if !decoded.isEmpty, decoded.count <= 40, decoded.rangeOfCharacter(from: .letters) != nil {
                return decoded
                    .replacingOccurrences(of: "-", with: " ")
                    .replacingOccurrences(of: "_", with: " ")
            }
        }
        return hostClean
    }

    /// Display URL without the scheme.
    public static func displayURL(_ raw: String) -> String {
        let lowered = raw.lowercased()
        for prefix in ["https://", "http://"] where lowered.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        return raw
    }
}
