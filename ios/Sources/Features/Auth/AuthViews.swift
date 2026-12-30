import SwiftUI

struct HGAuthField: View {
    let icon: String
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var contentType: UITextContentType? = nil
    var submitLabel: SubmitLabel = .next
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.hgMuted)
                .frame(width: 22)
            if isSecure {
                SecureField(placeholder, text: $text)
                    .textContentType(contentType)
                    .submitLabel(submitLabel)
                    .onSubmit(onSubmit)
            } else {
                TextField(placeholder, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(contentType)
                    .submitLabel(submitLabel)
                    .onSubmit(onSubmit)
            }
        }
        .font(.system(size: 16))
        .foregroundStyle(Color.hgText)
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(Color(hex: 0xFFF7F4), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.hgLine, lineWidth: 1.2)
        )
    }
}

private struct AuthBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: 0xFFE4D8).opacity(0.85), Color.hgBg, Color.hgBg],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

struct LoginView: View {
    @Environment(SessionStore.self) private var session
    @State private var username = ""
    @State private var password = ""
    @State private var errorMessage = ""
    @State private var busy = false
    @FocusState private var focus: Field?
    enum Field { case username, password }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 42)
                VStack(spacing: 10) {
                    BrandMark(size: 58)
                    BrandTitle(size: 25)
                    Text("登录后继续你的短剧时光")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.hgMuted)
                }
                .padding(.bottom, 28)

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("用户名").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HGAuthField(icon: "person", placeholder: "请输入用户名", text: $username, contentType: .username, submitLabel: .next) {
                            focus = .password
                        }
                        .focused($focus, equals: .username)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("密码").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HGAuthField(icon: "lock", placeholder: "请输入密码", text: $password, isSecure: true, contentType: .password, submitLabel: .go) {
                            submit()
                        }
                        .focused($focus, equals: .password)
                    }
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "登录中…" : "登录").font(.system(size: 16, weight: .heavy))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.hgBrand, in: Capsule())
                        .shadow(color: Color.hgBrand.opacity(0.3), radius: 14, x: 0, y: 8)
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.98))
                    .disabled(busy)
                    .padding(.top, 6)

                    Text(errorMessage.isEmpty ? (session.lastError ?? "") : errorMessage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.hgError)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 20)
                }
                .padding(22)
                .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.hgLine.opacity(0.8), lineWidth: 1))
                .shadow(color: Color(hex: 0x9A4632).opacity(0.15), radius: 28, x: 0, y: 14)

                Text("首次部署默认管理员为 admin / admin，登录后会强制重新设置用户名和密码。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.hgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .padding(.top, 16)
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 22)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AuthBackground())
        .preferredColorScheme(.light)
        .onAppear { focus = .username }
    }

    private func submit() {
        guard !busy else { return }
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty, !password.isEmpty else { errorMessage = "请输入用户名和密码"; return }
        errorMessage = ""
        busy = true
        Task {
            do {
                _ = try await session.login(username: u, password: password)
                Haptics.notify(.success)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Haptics.notify(.error)
            }
            busy = false
        }
    }
}

struct SetupView: View {
    @Environment(SessionStore.self) private var session
    let user: HGUser
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var errorMessage = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 30)
                VStack(spacing: 10) {
                    BrandMark(size: 54)
                    Text("设置管理员账号").font(.system(size: 23, weight: .heavy)).foregroundStyle(Color.hgText)
                    Text("当前仍在使用默认管理员账号，请先重新设置用户名和密码。")
                        .font(.system(size: 13)).foregroundStyle(Color.hgMuted)
                        .multilineTextAlignment(.center)
                }
                .padding(.bottom, 20)

                VStack(alignment: .leading, spacing: 13) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Color.hgBrand).font(.system(size: 15))
                        Text("首次使用必须修改默认凭据后才能进入系统。")
                            .font(.system(size: 12.8, weight: .medium)).foregroundStyle(Color(hex: 0xB33F2C))
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        LinearGradient(colors: [Color(hex: 0xFFF4EE), Color(hex: 0xFFECE3)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前用户名").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HStack(spacing: 10) {
                            Image(systemName: "person").foregroundStyle(Color.hgMuted).frame(width: 22)
                            Text(user.username).foregroundStyle(Color.hgMuted)
                            Spacer()
                        }
                        .font(.system(size: 15.5))
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(Color(hex: 0xF7EFEC), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("新用户名").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HGAuthField(icon: "person", placeholder: "至少 2 个字符，不能沿用 admin", text: $username, contentType: .username)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("新密码（至少 6 位）").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HGAuthField(icon: "lock", placeholder: "请输入新密码", text: $password, isSecure: true, contentType: .newPassword)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("确认新密码").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.hgTextDim)
                        HGAuthField(icon: "lock", placeholder: "请再次输入新密码", text: $confirm, isSecure: true, contentType: .newPassword, submitLabel: .go) {
                            submit()
                        }
                    }

                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "保存中…" : "保存并进入").font(.system(size: 16, weight: .heavy))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.hgBrand, in: Capsule())
                        .shadow(color: Color.hgBrand.opacity(0.3), radius: 14, x: 0, y: 8)
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.98))
                    .disabled(busy)
                    .padding(.top, 4)

                    Text(errorMessage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.hgError)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 18)

                    Text("忘记密码或需要重新初始化：删除服务端 server/config/users.json 后重启容器，会恢复默认 admin / admin。")
                        .font(.system(size: 12)).foregroundStyle(Color.hgMuted)
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.hgSurfaceSoft, in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                    Button("退出登录") {
                        Task { await session.logout() }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.hgBrand)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                }
                .padding(20)
                .background(Color.hgSurface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.hgLine.opacity(0.8), lineWidth: 1))
                .shadow(color: Color(hex: 0x9A4632).opacity(0.15), radius: 28, x: 0, y: 14)
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AuthBackground())
        .preferredColorScheme(.light)
    }

    private func submit() {
        guard !busy else { return }
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.count < 2 { errorMessage = "用户名至少 2 个字符"; return }
        if u.lowercased() == "admin" { errorMessage = "请设置一个新的用户名（不能沿用 admin）"; return }
        if password.count < 6 { errorMessage = "密码至少 6 位"; return }
        if password != confirm { errorMessage = "两次输入的密码不一致"; return }
        errorMessage = ""
        busy = true
        Task {
            do {
                _ = try await session.setup(username: u, password: password)
                Haptics.notify(.success)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Haptics.notify(.error)
            }
            busy = false
        }
    }
}
