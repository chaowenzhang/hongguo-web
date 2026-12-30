import Foundation
import OSLog
import Security

private let keychainLog = Logger(subsystem: "com.chaowenzhang.hongguo", category: "Session")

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
/// 所有 SecItem* 都检查 OSStatus 并记录诊断日志。
///
/// 兜底策略：Sideloadly 自签 / 无 Keychain entitlement 环境下 SecItemAdd 可能返回
/// errSecMissingEntitlement(-34018) 或 errSecInteractionNotAllowed；此时仍会把会话写入
/// HTTPCookieStorage（服务端 Set-Cookie 为带 Max-Age 的持久 Cookie），并在 Keychain
/// 写入失败时用 UserDefaults 保存 HGSavedSession 作为重启兜底。
/// 安全权衡：UserDefaults 未加密，仅在 Keychain 写入失败时写入，且退出登录/401 时清理。
actor KeychainStore {
    static let shared = KeychainStore()

    static let sessionCookieName = "hg_session"

    private let service: String
    private let sessionAccount = "session"
    private let tokenAccount = "token"
    private let fallbackKey = "com.chaowenzhang.hongguo.session.fallback.v1"
    private var memorySession: HGSavedSession?

    init(service: String = "com.chaowenzhang.hongguo.session") {
        self.service = service
    }

    // MARK: - Public Session API

    /// 保存登录会话：Keychain 优先；失败时记录 OSStatus 并写入 UserDefaults 兜底；无论如何都写入持久 Cookie。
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
        memorySession = saved

        var keychainError: Error?
        do {
            let data = try JSONEncoder().encode(saved)
            try saveData(data, account: sessionAccount)
            if let tokenData = token.data(using: .utf8) {
                try saveData(tokenData, account: tokenAccount)
            }
            clearFallback()
            keychainLog.info("keychain session saved domain=\(domain, privacy: .public)")
        } catch {
            keychainError = error
            let status: OSStatus
            if case KeychainError.status(let code) = error { status = code } else { status = -1 }
            keychainLog.error("keychain save failed status=\(status) msg=\(Self.secMessage(status), privacy: .public); using UserDefaults fallback + persistent cookie")
            saveFallback(saved)
        }

        // 即使 Keychain 不可用，也把持久 Cookie 写入 HTTPCookieStorage（服务端 Cookie 带 Max-Age）。
        installCookie(token: token, expiresAt: expiresAt, baseURL: baseURL)
        if let keychainError { throw keychainError }
    }

    /// 读取当前 token（没有则返回 nil）。Keychain 不可用时回退 UserDefaults 兜底。
    func loadToken() -> String? {
        if let saved = loadSavedSession(), !saved.token.isEmpty {
            return saved.token
        }
        if let data = loadData(account: tokenAccount),
           let token = String(data: data, encoding: .utf8),
           !token.isEmpty {
            return token
        }
        return nil
    }

    func loadSavedSession() -> HGSavedSession? {
        // 1) 内存（本次进程登录后立即可用，不依赖 Keychain）
        if let memory = memorySession, !memory.token.isEmpty {
            if isExpired(memory) {
                keychainLog.info("memory session expired; clearing stored session")
                clearStoredSession()
                return nil
            }
            return memory
        }
        // 2) UserDefaults 兜底：只在 Keychain 写入失败时存在，视为比 Keychain 旧数据更新
        if let fallback = loadFallback() {
            if isExpired(fallback) {
                keychainLog.info("fallback session expired; clearing stored session")
                clearStoredSession()
                return nil
            }
            memorySession = fallback
            keychainLog.info("using UserDefaults fallback session domain=\(fallback.domain, privacy: .public)")
            return fallback
        }
        // 3) Keychain 主存储
        if let data = loadData(account: sessionAccount) {
            do {
                let saved = try JSONDecoder().decode(HGSavedSession.self, from: data)
                if isExpired(saved) {
                    keychainLog.info("keychain session expired; clearing stored session")
                    clearStoredSession()
                    return nil
                }
                memorySession = saved
                return saved
            } catch {
                keychainLog.error("keychain session decode failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return nil
    }

    /// 启动时把已保存的会话恢复到 HTTPCookieStorage（服务端 Cookie 本身为带 Max-Age 的持久 Cookie）。
    func restoreCookies(into storage: HTTPCookieStorage = .shared, baseURL: URL = HGURL.defaultBaseURL) {
        guard let saved = loadSavedSession(), !saved.token.isEmpty else {
            let existing = (storage.cookies(for: baseURL) ?? []).filter { $0.name == KeychainStore.sessionCookieName }
            keychainLog.info("restoreCookies: no saved session, existing hg_session cookies=\(existing.count)")
            return
        }
        installCookie(token: saved.token, expiresAt: saved.expiresAt, baseURL: baseURL, into: storage)
        let count = (storage.cookies(for: baseURL) ?? []).filter { $0.name == KeychainStore.sessionCookieName }.count
        keychainLog.info("restoreCookies: installed hg_session domain=\(saved.domain, privacy: .public) cookies=\(count)")
    }

    /// 退出登录 / 收到 401 时清理 Keychain、兜底与 HTTPCookieStorage。
    func clearSession(into storage: HTTPCookieStorage = .shared, baseURL: URL = HGURL.defaultBaseURL) {
        memorySession = nil
        deleteData(account: sessionAccount)
        deleteData(account: tokenAccount)
        clearFallback()
        removeCookies(into: storage, baseURL: baseURL)
        keychainLog.info("session cleared")
    }

    /// 仅清理本地保存的凭据（Keychain + 兜底），保留 HTTPCookieStorage 中可能仍有效的 Cookie。
    private func clearStoredSession() {
        memorySession = nil
        deleteData(account: sessionAccount)
        deleteData(account: tokenAccount)
        clearFallback()
    }

    // MARK: - Fallback (UserDefaults)

    private func saveFallback(_ saved: HGSavedSession) {
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: fallbackKey)
        }
    }

    private func loadFallback() -> HGSavedSession? {
        guard let data = UserDefaults.standard.data(forKey: fallbackKey) else { return nil }
        return try? JSONDecoder().decode(HGSavedSession.self, from: data)
    }

    private func clearFallback() {
        UserDefaults.standard.removeObject(forKey: fallbackKey)
    }

    private func isExpired(_ saved: HGSavedSession) -> Bool {
        guard let expiresAt = saved.expiresAt, expiresAt > 0 else { return false }
        return expiresAt <= Int64(Date().timeIntervalSince1970)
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
        } else {
            // 服务端 Max-Age 未知时给一个 7 天持久化期限，避免变成重启即失效的 session cookie。
            properties[.expires] = Date().addingTimeInterval(7 * 24 * 3600)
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

    private static func secMessage(_ status: OSStatus) -> String {
        SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
    }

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
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed, errSecMissingEntitlement:
            keychainLog.error("keychain read \(account, privacy: .public) failed status=\(status) msg=\(Self.secMessage(status), privacy: .public)")
            return nil
        default:
            keychainLog.error("keychain read \(account, privacy: .public) failed status=\(status) msg=\(Self.secMessage(status), privacy: .public)")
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
            keychainLog.error("keychain delete \(account, privacy: .public) failed status=\(status) msg=\(Self.secMessage(status), privacy: .public)")
        }
    }
}
