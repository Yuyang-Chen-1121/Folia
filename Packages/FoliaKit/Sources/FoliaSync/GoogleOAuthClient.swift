import CryptoKit
import Darwin
import FoliaCore
import Foundation

public struct PKCEPair: Sendable {
    public let codeVerifier: String
    public let codeChallenge: String

    public init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices {
            bytes[i] = UInt8.random(in: 0...255)
        }
        self.codeVerifier = Self.base64URL(Data(bytes))
        let digest = SHA256.hash(data: Data(codeVerifier.utf8))
        self.codeChallenge = Self.base64URL(Data(digest))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Lightweight RFC 8252 loopback HTTP listener on 127.0.0.1:<ephemeral_port>
/// for zero-friction default-browser Google Drive OAuth sign-in on macOS.
public final class OAuthLoopbackServer: @unchecked Sendable {
    public let port: UInt16
    public var redirectURI: String { "http://127.0.0.1:\(port)/oauth2callback" }

    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var isClosed = false

    public init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw FoliaError.syncFailed("Unable to open local OAuth callback socket.")
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // OS picks an ephemeral free port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            throw FoliaError.syncFailed("Unable to bind local OAuth callback port.")
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameRes == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw FoliaError.syncFailed("Unable to listen for local OAuth callback.")
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if !isClosed && listenFD >= 0 {
            isClosed = true
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
            listenFD = -1
        }
    }

    /// Waits for Google's browser redirect and returns the authorization code.
    public func waitForAuthorizationCode(expectedState: String, isEnglish: Bool, timeoutSeconds: Int = 180) async throws -> String {
        try await Task.detached(priority: .userInitiated) { [self] in
            defer { self.close() }

            var pfd = pollfd(fd: self.listenFD, events: Int16(POLLIN), revents: 0)
            let pollStatus = Darwin.poll(&pfd, 1, Int32(timeoutSeconds * 1000))
            guard pollStatus > 0 else {
                throw FoliaError.syncFailed(isEnglish ? "Google sign-in timed out." : "Google 登录超时，请重试。")
            }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(self.listenFD, sockPtr, &clientLen)
                }
            }
            guard clientFD >= 0 else {
                throw FoliaError.syncFailed(isEnglish ? "OAuth callback interrupted." : "授权回调已取消。")
            }
            defer { Darwin.close(clientFD) }

            var buffer = [UInt8](repeating: 0, count: 8192)
            let bytesRead = Darwin.recv(clientFD, &buffer, buffer.count, 0)
            guard bytesRead > 0 else {
                throw FoliaError.syncFailed("Empty OAuth callback response.")
            }

            let rawRequest = String(decoding: buffer.prefix(bytesRead), as: UTF8.self)
            let firstLine = rawRequest.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let pathAndQuery = parts.count >= 2 ? String(parts[1]) : "/"
            let comps = URLComponents(string: "http://127.0.0.1\(pathAndQuery)")
            let items = comps?.queryItems ?? []

            let returnedState = items.first(where: { $0.name == "state" })?.value
            let errorParam = items.first(where: { $0.name == "error" })?.value
            let code = items.first(where: { $0.name == "code" })?.value

            let succeeded = (errorParam == nil && code != nil && returnedState == expectedState)
            let title = succeeded
                ? (isEnglish ? "Google Drive Connected" : "Google Drive 授权成功")
                : (isEnglish ? "Authorization Cancelled" : "授权未完成")
            let bodyMsg = succeeded
                ? (isEnglish ? "You can close this browser tab and return to Folia." : "账号关联已完成，您现在可以关闭此浏览器标签页并返回 Folia。")
                : (isEnglish ? "Please return to Folia and try signing in again." : "请返回 Folia 后重新发起登录。")

            let html = """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><title>\(title)</title>
            <style>body{font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#F5F0E3;color:#2B251E;}
            .card{background:#fff;padding:32px 40px;border-radius:14px;box-shadow:0 8px 30px rgba(0,0,0,0.08);text-align:center;max-width:420px;}
            h1{font-size:20px;margin:0 0 10px 0;}p{font-size:14px;color:#6E6E73;margin:0;line-height:1.6;}</style></head>
            <body><div class="card"><h1>\(title)</h1><p>\(bodyMsg)</p></div></body></html>
            """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            _ = response.withCString { ptr in
                Darwin.send(clientFD, ptr, strlen(ptr), 0)
            }

            if let errorParam {
                throw FoliaError.syncFailed("Google OAuth error: \(errorParam)")
            }
            guard returnedState == expectedState, let code, !code.isEmpty else {
                throw FoliaError.syncFailed(isEnglish ? "Invalid OAuth state or missing code." : "授权校验失败，请重试。")
            }
            return code
        }.value
    }
}

public struct GoogleOAuthClient: Sendable {
    public static let scope = "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/userinfo.email"
    public let clientID: String
    public let clientSecret: String
    public let redirectURI: String
    public let tokenStorage: any TokenStorage

    public init(
        clientID: String,
        clientSecret: String = "",
        redirectURI: String = "http://127.0.0.1",
        tokenStorage: any TokenStorage = MacOSKeychainStore()
    ) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
        self.tokenStorage = tokenStorage
    }

    public func authorizationURL(pkce: PKCEPair, state: String = UUID().uuidString) -> URL? {
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }

    public func exchangeCode(_ code: String, pkce: PKCEPair) async throws -> GoogleOAuthTokens {
        var bodyParams = [
            "client_id": clientID,
            "code": code,
            "code_verifier": pkce.codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ]
        if !clientSecret.isEmpty {
            bodyParams["client_secret"] = clientSecret
        }
        var tokens = try await postTokenRequest(params: bodyParams, fallbackRefresh: "")
        tokens.accountEmail = try? await fetchAccountEmail(accessToken: tokens.accessToken)
        try tokenStorage.saveTokens(tokens)
        return tokens
    }

    public func validAccessToken() async throws -> String {
        guard let stored = try tokenStorage.loadTokens() else {
            throw FoliaError.syncAuthRequired
        }
        if !stored.isExpired {
            return stored.accessToken
        }
        guard !stored.refreshToken.isEmpty else {
            throw FoliaError.syncAuthRequired
        }
        var bodyParams = [
            "client_id": clientID,
            "refresh_token": stored.refreshToken,
            "grant_type": "refresh_token",
        ]
        if !clientSecret.isEmpty {
            bodyParams["client_secret"] = clientSecret
        }
        var refreshed = try await postTokenRequest(params: bodyParams, fallbackRefresh: stored.refreshToken)
        refreshed.accountEmail = stored.accountEmail
        try tokenStorage.saveTokens(refreshed)
        return refreshed.accessToken
    }

    public func signOut() throws {
        try tokenStorage.deleteTokens()
    }

    private func postTokenRequest(params: [String: String], fallbackRefresh: String) async throws -> GoogleOAuthTokens {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw FoliaError.syncFailed("Invalid token endpoint.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        request.httpBody = Data(encoded.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String
        else {
            throw FoliaError.syncFailed("Google OAuth token exchange failed.")
        }

        let refreshToken = (json["refresh_token"] as? String) ?? fallbackRefresh
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        return GoogleOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn)
        )
    }

    private func fetchAccountEmail(accessToken: String) async throws -> String? {
        guard let url = URL(string: "https://www.googleapis.com/oauth2/v2/userinfo") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["email"] as? String
    }
}
