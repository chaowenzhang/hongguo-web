import Foundation
import Security

/// Keychain 操作错误。
enum KeychainError: Error, LocalizedError {
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let code):
            let message = SecCopyErrorMessageString(code, nil) as String? ?? "未知错误"
            return "Keychain 操作失败（\(code)）：\(message)"
        }
    }
}

/// 持久化的会话凭据（只保存 token / Cookie 元信息，不保存密码）。
struct HGSavedSession: Codable, Equatable {
    let token: String
    let expiresAt: Int64?
    let domain: String
    let path: String
    let secure: Bool
    let savedAt: Int64
}

/// 使用 Security 框架保存/读取/删除会话 Cookie / token。
///
/// 使用 actor 隔离，避免在 MainActor 上执行阻塞的 SecItem* 调用；
/// 所有 SecItem* 都检查 OSStatus，并使用 add-or-update 与显式 accessibility。
actor KeychainStore {
    static let shared = KeychainStore()

    static let sessionCookieName = "hg_session"

    private let service: String
    private let sessionAccount = "session"
    private let tokenAccount = "token"

    init(service: String = "com.chaowenzhang.hongguo.session") {
        self.service = service
    }

    // MARK: - Public Session API

    /// 保存登录会话，并同步写入 HTTPCookieStorage，供 URLSession / AVPlayer 使用。
    func saveSession(token: String, expiresAt: Int64?, baseURL: URL = HGURL.defaultBaseURL) throws {
        let domain = baseURL.host ?? "hg.kkgy.cc"
        let secure = baseURL.scheme?.lowercased() == "https"
        let saved = HGSavedSession(
            token: token,
            expiresAt: expiresAt,
            domain: domain,
            path: "/",
            secure: secure,
            savedAt: Int64(Date().timeIntervalSince1970)
        )
        let data = try JSONEncoder().encode(saved)
        try saveData(data, account: sessionAccount)
        if let tokenData = token.data(using: .utf8) {
            try saveData(tokenData, account: tokenAccount)
        }
        installCookie(token: token, expiresAt: expiresAt, baseURL: baseURL)
    }

    /// 读取当前 token（没有则返回 nil）。
    func loadToken() -> String? {
        if let data = loadData(account: tokenAccount),
           let token = String(data: data, encoding: .utf8),
           !token.isEmpty {
            return token
        }
        return loadSavedSession()?.token
    }

    func loadSavedSession() -> HGSavedSession? {
        guard let data = loadData(account: sessionAccount) else { return nil }
        return try? JSONDecoder().decode(HGSavedSession.self, from: data)
    }

    /// 启动时把 Keychain 中保存的会话恢复到 HTTPCookieStorage。
    func restoreCookies(into storage: HTTPCookieStorage = .shared, baseURL: URL = HGURL.defaultBaseURL) {
        guard let saved = loadSavedSession(), !saved.token.isEmpty else { return }
        if let expiresAt = saved.expiresAt, expiresAt > 0 {
            let now = Int64(Date().timeIntervalSince1970)
            if expiresAt <= now {
                clearSession(into: storage, baseURL: baseURL)
                return
            }
        }
        installCookie(token: saved.token, expiresAt: saved.expiresAt, baseURL: baseURL, into: storage)
    }

    /// 退出登录 / 收到 401 时清理 Keychain 与 HTTPCookieStorage。
    func clearSession(into storage: HTTPCookieStorage = .shared, baseURL: URL = HGURL.defaultBaseURL) {
        deleteData(account: sessionAccount)
        deleteData(account: tokenAccount)
        removeCookies(into: storage, baseURL: baseURL)
    }

    // MARK: - Cookie Helpers

    private func makeCookie(token: String, expiresAt: Int64?, baseURL: URL) -> HTTPCookie? {
        let domain = baseURL.host ?? "hg.kkgy.cc"
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: KeychainStore.sessionCookieName,
            .value: token,
            .domain: domain,
            .path: "/",
            .secure: baseURL.scheme?.lowercased() == "https",
            .version: 0,
        ]
        if let expiresAt = expiresAt, expiresAt > 0 {
            properties[.expires] = Date(timeIntervalSince1970: TimeInterval(expiresAt))
        }
        return HTTPCookie(properties: properties)
    }

    private func installCookie(token: String, expiresAt: Int64?, baseURL: URL,
                               into storage: HTTPCookieStorage = .shared) {
        guard let cookie = makeCookie(token: token, expiresAt: expiresAt, baseURL: baseURL) else { return }
        let host = (baseURL.host ?? "").lowercased()
        if let existing = storage.cookies {
            for old in existing where old.name == KeychainStore.sessionCookieName {
                let oldHost = old.domain.lowercased().hasPrefix(".") ? String(old.domain.lowercased().dropFirst()) : old.domain.lowercased()
                if oldHost == host || host.hasSuffix("." + oldHost) {
                    storage.deleteCookie(old)
                }
            }
        }
        storage.setCookie(cookie)
    }

    private func removeCookies(into storage: HTTPCookieStorage, baseURL: URL) {
        let host = (baseURL.host ?? "").lowercased()
        guard let cookies = storage.cookies else { return }
        for cookie in cookies where cookie.name == KeychainStore.sessionCookieName {
            let cookieHost = cookie.domain.lowercased().hasPrefix(".")
                ? String(cookie.domain.lowercased().dropFirst())
                : cookie.domain.lowercased()
            if host.isEmpty || cookieHost == host || host.hasSuffix("." + cookieHost) {
                storage.deleteCookie(cookie)
            }
        }
    }

    // MARK: - Raw Keychain CRUD

    private func saveData(_ data: Data, account: String) throws {
        let identity: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        var add = identity
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(add as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let update: [CFString: Any] = [kSecValueData: data]
            let updateStatus = SecItemUpdate(
                identity as CFDictionary,
                update as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw KeychainError.status(updateStatus)
            }
        default:
            throw KeychainError.status(status)
        }
    }

    private func loadData(account: String) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound, errSecInteractionNotAllowed:
            return nil
        default:
            return nil
        }
    }

    private func deleteData(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            // 退出清理不应因 Keychain 异常阻断本地登出；错误由上层 UI 兜底。
            return
        }
    }
}
