//
//  ImageDownloader.swift
//  CliporaCore
//
//  Fetches the image behind a copied image link. Only public https addresses, without cookies or
//  sign-in, and never more than one attachment may hold. Anything else returns nil and the link stays
//  as it is.
//

import CFNetwork
import Foundation

public enum ImageDownloader {
    /// Give up after this long without any data, or after a minute in all.
    static let idleTimeout: TimeInterval = 10
    static let totalTimeout: TimeInterval = 60

    @Sendable public static func fetch(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            Download(limit: CaptureLimits.default.maxAttachmentBytes) { continuation.resume(returning: $0) }.start(url)
        }
    }

    /// A web page chooses the address, so it must not make Clipora call this Mac or its local network.
    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[].")).lowercased(), !host.isEmpty,
              host != "localhost", !host.hasSuffix(".localhost"), !host.hasSuffix(".local") else { return false }
        if let literal = addresses(of: host, numericOnly: true) { return literal.allSatisfy(isPublic) }
        guard host.contains(".") else { return false }
        // Behind a proxy the name is resolved there, and the local answer may be missing or wrong.
        if usesProxy(url) { return true }
        guard let resolved = addresses(of: host, numericOnly: false) else { return false }
        return resolved.allSatisfy(isPublic)
    }

    private static func usesProxy(_ url: URL) -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[CFString: Any]],
              let type = proxies.first?[kCFProxyTypeKey] as? String else { return false }
        return type != kCFProxyTypeNone as String
    }

    /// Raw IPv4 (4 bytes) and IPv6 (16 bytes) addresses, or nil when the name has none.
    private static func addresses(of host: String, numericOnly: Bool) -> [[UInt8]]? {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = numericOnly ? AI_NUMERICHOST : 0
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return nil }
        defer { freeaddrinfo(list) }
        var result: [[UInt8]] = []
        var next = list
        while let entry = next?.pointee {
            if entry.ai_family == AF_INET {
                entry.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { address in
                    result.append(withUnsafeBytes(of: address.pointee.sin_addr) { Array($0) })
                }
            } else if entry.ai_family == AF_INET6 {
                entry.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { address in
                    result.append(withUnsafeBytes(of: address.pointee.sin6_addr) { Array($0) })
                }
            }
            next = entry.ai_next
        }
        return result.isEmpty ? nil : result
    }

    static func isPublic(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 16 {
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) {
                // ::, ::1 and IPv4 written as IPv6.
                return bytes[10] == 0xff && bytes[11] == 0xff && isPublic(Array(bytes.suffix(4)))
            }
            if bytes.starts(with: [0x00, 0x64, 0xff, 0x9b]) { return isPublic(Array(bytes.suffix(4))) }
            let isUniqueLocal = bytes[0] & 0xfe == 0xfc
            let isLinkOrSiteLocal = bytes[0] == 0xfe && bytes[1] & 0x80 == 0x80
            return !isUniqueLocal && !isLinkOrSiteLocal && bytes[0] != 0xff
        }
        guard bytes.count == 4 else { return false }
        // 198.18.0.0/15 is left out on purpose: proxy apps answer with it for every public name.
        switch (bytes[0], bytes[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127), (224..., _): return false
        default: return true
        }
    }
}

private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let completion: @Sendable (Data?) -> Void
    // Touched only on the session's serial delegate queue.
    private var data = Data()

    init(limit: Int, completion: @escaping @Sendable (Data?) -> Void) {
        self.limit = limit
        self.completion = completion
    }

    func start(_ url: URL) {
        // Checking the address may wait for DNS.
        DispatchQueue.global(qos: .utility).async { [self] in
            guard ImageDownloader.isAllowed(url) else { return completion(nil) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = ImageDownloader.idleTimeout
            configuration.timeoutIntervalForResource = ImageDownloader.totalTimeout
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue("image/png,image/jpeg,image/gif,image/webp,image/*;q=0.8", forHTTPHeaderField: "Accept")
            session.dataTask(with: request).resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ImageDownloader.isAllowed) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let isImage = (response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType?.lowercased().hasPrefix("image/") == true
        completionHandler(isImage && response.expectedContentLength <= Int64(limit) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > limit { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completion(error == nil && !data.isEmpty ? data : nil)
    }
}
