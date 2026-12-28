import SwiftUI

@main
struct GuokeApp: App {
    /// 默认服务器地址；用户在应用内更改地址后以 UserDefaults 中保存的为准。
    static let defaultServerURL = "https://hg.kkgy.cc:2025/"

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

enum ServerAddressStore {
    static let defaultsKey = "serverURL"

    static func load() -> URL {
        if let saved = UserDefaults.standard.string(forKey: defaultsKey),
           let url = validate(saved) {
            return url
        }
        return URL(string: GuokeApp.defaultServerURL)!
    }

    static func save(_ url: URL) {
        UserDefaults.standard.set(url.absoluteString, forKey: defaultsKey)
    }

    /// 只接受 https:// 开头且 host 非空的地址。
    static func validate(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url,
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false
        else {
            return nil
        }
        return url
    }
}
