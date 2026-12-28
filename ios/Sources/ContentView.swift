import SwiftUI

struct ContentView: View {
    @State private var serverURL: URL
    @State private var reloadID = UUID()
    @State private var isLoading = true
    @State private var progress: Double = 0
    @State private var loadError: String?
    @State private var showAddressEditor = false

    init() {
        // 启动时读取用户保存过的地址，无则使用默认地址。
        _serverURL = State(initialValue: ServerAddressStore.load())
    }

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()

            WebView(
                url: serverURL,
                reloadID: reloadID,
                onStartLoading: {
                    isLoading = true
                    loadError = nil
                },
                onProgress: { value in
                    progress = value
                },
                onFinishLoading: {
                    isLoading = false
                    loadError = nil
                },
                onFailure: { message in
                    isLoading = false
                    loadError = message
                }
            )
            .ignoresSafeArea()

            if isLoading && loadError == nil {
                VStack(spacing: 0) {
                    LoadingBar(progress: progress)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            if let loadError {
                ErrorView(
                    address: serverURL.absoluteString,
                    message: loadError,
                    onRetry: retry,
                    onChangeAddress: { showAddressEditor = true }
                )
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showAddressEditor) {
            AddressEditorView(currentAddress: serverURL.absoluteString) { newURL in
                ServerAddressStore.save(newURL)
                serverURL = newURL
                progress = 0
                isLoading = true
                loadError = nil
                reloadID = UUID()
            }
        }
    }

    private func retry() {
        loadError = nil
        isLoading = true
        progress = 0
        reloadID = UUID()
    }
}

private struct LoadingBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.clear
                Rectangle()
                    .fill(Color.brand)
                    .frame(width: max(6, geo.size.width * min(max(progress, 0), 1)))
                    .animation(.easeOut(duration: 0.2), value: progress)
            }
        }
        .frame(height: 3)
    }
}

private struct ErrorView: View {
    let address: String
    let message: String
    let onRetry: () -> Void
    let onChangeAddress: () -> Void

    var body: some View {
        ZStack {
            Color.appBackground
            VStack(spacing: 18) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(Color.brand)

                Text("页面加载失败")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                Text(address)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                VStack(spacing: 12) {
                    Button(action: onRetry) {
                        Text("重试")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brand)

                    Button(action: onChangeAddress) {
                        Text("更改地址")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                .padding(.top, 8)
                .padding(.horizontal, 32)
                .frame(maxWidth: 420)
            }
            .padding(.vertical, 24)
        }
        .ignoresSafeArea()
    }
}

private struct AddressEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let currentAddress: String
    let onSave: (URL) -> Void

    @State private var input: String
    @State private var errorMessage: String?

    init(currentAddress: String, onSave: @escaping (URL) -> Void) {
        self.currentAddress = currentAddress
        self.onSave = onSave
        _input = State(initialValue: currentAddress)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com", text: $input)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.URL)
                } header: {
                    Text("服务器地址")
                } footer: {
                    Text("仅支持 https:// 开头且包含主机名的地址。")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Color.brand)
                    }
                }
            }
            .navigationTitle("更改地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func save() {
        guard let url = ServerAddressStore.validate(input) else {
            errorMessage = "地址无效：仅支持 https:// 开头且主机名不为空的地址。"
            return
        }
        onSave(url)
        dismiss()
    }
}

extension Color {
    static let appBackground = Color(red: 0x0e / 255.0, green: 0x0f / 255.0, blue: 0x13 / 255.0)
    static let brand = Color(red: 0xff / 255.0, green: 0x2e / 255.0, blue: 0x4d / 255.0)
}
