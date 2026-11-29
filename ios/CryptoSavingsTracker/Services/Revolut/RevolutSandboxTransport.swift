#if REVOLUT_SANDBOX
import CryptoKit
import Foundation
import os
import Security

nonisolated struct RevolutEndpoint: Codable, Equatable, Sendable {
    let url: URL
    let pin: String

    private enum CodingKeys: String, CodingKey { case url, pin }
    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(address: keys.decode(URL.self, forKey: .url).absoluteString, fingerprint: keys.decode(String.self, forKey: .pin))
    }

    init(address: String, fingerprint: String) throws {
        let host = Bundle.main.object(forInfoDictionaryKey: "RevolutSandboxHost") as? String ?? "localhost"
        let allowed = Set(["localhost", "127.0.0.1", "[::1]", "::1", host.lowercased()])
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let name = parts.host?.lowercased(), allowed.contains(name),
              parts.port == 8765, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path == "" || parts.path == "/", let base = parts.url else { throw RevolutClientError.invalidEndpoint }
        let pin = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard pin.utf8.count == 64, pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw RevolutClientError.invalidPin
        }
        self.url = base; self.pin = pin
    }
}

nonisolated struct RevolutCredential: Codable, Sendable {
    let token: String
    let deviceID: String
    let endpoint: RevolutEndpoint
    let cacheKey: Data
}

private nonisolated final class RevolutTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let endpoint: RevolutEndpoint
    init(_ endpoint: RevolutEndpoint) { self.endpoint = endpoint }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard challenge.previousFailureCount == 0, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) ==
                endpoint.url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              space.port == endpoint.url.port, let trust = space.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        guard hash == endpoint.pin, SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

nonisolated enum RevolutTransport {
    static func encode<T: Encodable>(_ request: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(request)
    }

    private static func send(endpoint: RevolutEndpoint, token: String?, path: String, body: Data,
                             completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        let session = URLSession(configuration: configuration, delegate: RevolutTrustDelegate(endpoint), delegateQueue: nil)
        var request = URLRequest(url: endpoint.url.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Pilot-Protocol")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil, let http = response as? HTTPURLResponse, let data, data.count <= 4_194_304 else {
                return completion(.failure(RevolutClientError.unavailable))
            }
            guard (200..<300).contains(http.statusCode) else {
                struct Failure: Decodable { let error: String }
                let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error
                if let code, code.utf8.count < 80, code.utf8.allSatisfy({ $0 == 95 || (97...122).contains($0) }) {
                    return completion(.failure(RevolutClientError.code(code)))
                }
                return completion(.failure(RevolutClientError.unavailable))
            }
            completion(.success(data))
        }.resume()
    }

    static func post(endpoint: RevolutEndpoint, token: String?, path: String, body: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            send(endpoint: endpoint, token: token, path: path, body: body) { continuation.resume(with: $0) }
        }
    }

    // Synchronous legacy mutation entry points need an authority decision before SwiftData writes.
    // URLSession delivers results on its own queue, independently of the calling MainActor.
    static func commandSync(_ body: Data, credential: RevolutCredential) throws -> Data {
        let reply = OSAllocatedUnfairLock(initialState: Result<Data, Error>?.none)
        let signal = DispatchSemaphore(value: 0)
        send(endpoint: credential.endpoint, token: credential.token, path: "v1/command", body: body) { result in
            reply.withLock { $0 = result }
            signal.signal()
        }
        guard signal.wait(timeout: .now() + 13) == .success, let result = reply.withLock({ $0 }) else {
            throw RevolutClientError.unavailable
        }
        return try result.get()
    }
}
#endif
