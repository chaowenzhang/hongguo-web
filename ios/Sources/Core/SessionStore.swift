import Foundation
import Observation

/// 登录会话状态：启动校验中 / 未登录 / 已登录。
enum HGSessionState: Equatable {
    case checking
    case loggedOut
    case loggedIn
}

/// 全局会话状态与登录流程（@MainActor + @Observable）。
///
/// 凭据持久化由 KeychainStore 负责；收到任意 API 401 / 登录重定向时自动登出。
@MainActor
@Observable
final class SessionStore {
    static let shared = SessionStore()

    private(set) var user: HGUser?
    private(set) var state: HGSessionState = .checking
    /// 首次登录后服务端要求强制重设用户名与密码。
    private(set) var needsCredentialSetup: Bool = false
    private(set) var lastError: String?

    private let client: APIClient

    var isAuthenticated: Bool {
        state == .loggedIn && user != nil
    }

    var isAdmin: Bool {
        user?.isAdmin ?? false
    }

    var requiresCredentialSetup: Bool {
        needsCredentialSetup
    }

    init(client: APIClient = .shared) {
        self.client = client
        _ = NotificationCenter.default.addObserver(
            forName: .hgAPIUnauthorized,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.markLoggedOut()
            }
        }
    }

    /// 启动时恢复 Cookie 并校验当前登录态。
    func bootstrap() async {
        state = .checking
        lastError = nil
        await KeychainStore.shared.restoreCookies(baseURL: client.baseURL)
        do {
            let me = try await client.fetchMe()
            user = me.user
            needsCredentialSetup = me.mustResetCredentials || me.user.mustReset
            state = .loggedIn
        } catch APIError.unauthorized {
            user = nil
            needsCredentialSetup = false
            state = .loggedOut
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            user = nil
            needsCredentialSetup = false
            state = .loggedOut
        }
    }

    /// 登录；成功后若服务端返回 must_reset_credentials，`needsCredentialSetup` 为 true。
    @discardableResult
    func login(username: String, password: String) async throws -> HGUser {
        do {
            let response = try await client.login(username: username, password: password)
            user = response.user
            needsCredentialSetup = response.mustResetCredentials || response.user.mustReset
            state = .loggedIn
            lastError = nil
            return response.user
        } catch {
            if case APIError.unauthorized = error {
                state = .loggedOut
            }
            throw error
        }
    }

    /// 首次强制改密：设置新的用户名与密码。
    @discardableResult
    func setup(username: String, password: String) async throws -> HGUser {
        try await updateCredentials(username: username, password: password)
    }

    /// 登录用户自改凭据（服务端要求同时提供新用户名与新密码）。
    @discardableResult
    func updateCredentials(username: String, password: String) async throws -> HGUser {
        let response = try await client.updateCredentials(username: username, password: password)
        user = response.user
        needsCredentialSetup = response.mustResetCredentials || response.user.mustReset
        state = .loggedIn
        lastError = nil
        return response.user
    }

    @discardableResult
    func changePassword(username: String, password: String) async throws -> HGUser {
        try await updateCredentials(username: username, password: password)
    }

    @discardableResult
    func changePassword(newUsername: String, newPassword: String) async throws -> HGUser {
        try await updateCredentials(username: newUsername, password: newPassword)
    }

    /// 退出登录：吊销服务端会话并清理 Keychain / Cookie 与本地状态。
    func logout() async {
        do {
            try await client.logout()
        } catch {
            await KeychainStore.shared.clearSession(baseURL: client.baseURL)
        }
        markLoggedOut()
    }

    /// 重新拉取当前用户信息。
    @discardableResult
    func refreshUser() async throws -> HGUser {
        let me = try await client.fetchMe()
        user = me.user
        needsCredentialSetup = me.mustResetCredentials || me.user.mustReset
        state = .loggedIn
        return me.user
    }

    private func markLoggedOut() {
        HomeFeedCache.shared.clearAll()
        FeedEpisodeCache.shared.clearAll()
        user = nil
        needsCredentialSetup = false
        state = .loggedOut
    }
}
