import Foundation

/// 单个可播放条目（通常为一集短剧）。
public struct PlaybackItem: Identifiable, Equatable {
    /// 稳定唯一标识，用于列表与选集定位。
    public let id: String
    /// 主标题，通常为剧名或本集标题。
    public let title: String
    /// 副标题，例如“第 1 集”或本集简介。
    public let subtitle: String?
    /// 视频流地址（HLS / MP4）。
    public let streamURL: URL
    /// 请求视频流时附加的 HTTP 头，例如 Authorization / Cookie。
    public let headers: [String: String]

    /// 创建一个播放条目。
    ///
    /// - Parameters:
    ///   - id: 稳定唯一标识。
    ///   - title: 主标题。
    ///   - subtitle: 副标题，默认为 `nil`。
    ///   - streamURL: 视频流地址。
    ///   - headers: 附加 HTTP 头，默认为空。
    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        streamURL: URL,
        headers: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.streamURL = streamURL
        self.headers = headers
    }
}
