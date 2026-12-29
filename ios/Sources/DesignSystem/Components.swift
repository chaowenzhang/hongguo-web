import SwiftUI

/// 封面图：直接加载上游封面（iOS 原生支持 JPEG/HEIC），失败或为空时展示红果风渐变占位。
struct HGCover: View {
    let urlString: String?
    var body: some View {
        GeometryReader { geo in
            if let raw = urlString, !raw.isEmpty, let url = URL(string: raw) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    case .failure:
                        CoverPlaceholder()
                    case .empty:
                        CoverPlaceholder().overlay(ProgressView().tint(.white.opacity(0.7)))
                    @unknown default:
                        CoverPlaceholder()
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            } else {
                CoverPlaceholder()
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .clipped()
    }
}

struct HGPill: View {
    let text: String
    var highlighted: Bool = false
    var dark: Bool = false
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: highlighted ? .bold : .semibold))
            .foregroundStyle(dark ? Color.white : (highlighted ? Color.hgBrandDeep : Color.hgTextDim))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Group {
                    if dark {
                        Capsule().fill(Color.white.opacity(highlighted ? 0.22 : 0.14))
                    } else if highlighted {
                        Capsule().fill(Color(hex: 0xFFF0EB))
                    } else {
                        Capsule().fill(Color.hgSurface)
                    }
                }
            )
            .overlay(
                Capsule().strokeBorder(
                    dark ? Color.white.opacity(0.12) : (highlighted ? Color.hgBrand.opacity(0.28) : Color.hgLine.opacity(0.9)),
                    lineWidth: 1
                )
            )
    }
}

struct HGChannelChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .heavy : .semibold))
                .foregroundStyle(selected ? Color.hgBrand : Color.hgTextDim)
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) {
                    if selected {
                        Capsule()
                            .fill(Color.hgBrandGradient)
                            .frame(width: 18, height: 3)
                            .offset(y: 4)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

struct HGPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var loading: Bool = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if loading {
                    ProgressView().tint(.white)
                } else if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 15, weight: .bold))
                }
                Text(title).font(.system(size: 15.5, weight: .heavy))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Color.hgBrandGradient, in: Capsule())
            .shadow(color: Color.hgBrand.opacity(0.28), radius: 12, x: 0, y: 7)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
        .disabled(loading)
    }
}

struct HGRoundIconButton: View {
    let systemImage: String
    var size: CGFloat = 36
    var foreground: Color = Color.hgTextDim
    var background: Color = Color.hgSurfaceSoft
    let action: () -> Void
    var body: some View {
        Button(action: {
            Haptics.impact(.light, intensity: 0.5)
            action()
        }) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(background, in: Circle())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.9))
    }
}

struct HGSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 21, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.hgText)
                .kerning(-0.3)
            if let subtitle {
                Text(subtitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hgMuted)
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.hgMuted)
            }
        }
        .padding(.horizontal, 2)
    }
}

struct HGErrorBanner: View {
    let message: String
    var retry: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.hgBrand)
            Text(message)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.hgTextDim)
                .multilineTextAlignment(.center)
            if let retry {
                Button("重试", action: retry)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24).padding(.vertical, 9)
                    .background(Color.hgBrandGradient, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .hgCard(radius: 22, padding: 0)
        .padding(.horizontal, 18)
    }
}

struct HGEmptyState: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0xFFF1EB), Color(hex: 0xFFE4DA)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 56, height: 56)
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.hgBrand)
            }
            Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.hgText)
            if let subtitle {
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.hgMuted).multilineTextAlignment(.center)
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity)
        .hgCard(radius: 22, padding: 0)
        .padding(.horizontal, 18)
    }
}

struct HGSkeletonGrid: View {
    var count: Int = 9
    var columns: Int = 3
    var body: some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columns)
        LazyVGrid(columns: cols, spacing: 16) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 7) {
                    ShimmerBlock(cornerRadius: 12).aspectRatio(3.0 / 4.0, contentMode: .fit)
                    ShimmerBlock(cornerRadius: 4, height: 11)
                    ShimmerBlock(cornerRadius: 4, height: 9).padding(.trailing, 26)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }
}

/// 卡片式剧集海报（剧场/搜索/榜单/筛选共用）
struct HGPosterCard: View {
    let title: String
    var cover: String? = nil
    var badge: String? = nil
    var episodeCount: Int? = nil
    var subtitle: String? = nil
    var seenText: String? = nil
    var tracked: Bool = false
    var selected: Bool = false
    var batchMode: Bool = false
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    HGCover(urlString: cover)
                        .aspectRatio(3.0 / 4.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.8)
                        )
                        .overlay(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.28)], startPoint: .center, endPoint: .bottom)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if let episodeCount, episodeCount > 0 {
                                Text("\(episodeCount)集")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if let badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Color.hgBrandGradient)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if tracked {
                                Text("已入库")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.black.opacity(0.65), in: Capsule())
                                    .padding(5)
                            }
                        }
                        .overlay {
                            if batchMode {
                                ZStack(alignment: .topTrailing) {
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .fill(selected ? Color.hgBrand.opacity(0.22) : Color.clear)
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 22, weight: .semibold))
                                        .foregroundStyle(selected ? Color.hgBrand : Color.white)
                                        .shadow(color: .black.opacity(0.3), radius: 3)
                                        .padding(7)
                                }
                            }
                        }
                        .shadow(color: Color(hex: 0x9A4632).opacity(0.16), radius: 9, x: 0, y: 5)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color.hgText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 8)
                    .padding(.horizontal, 1)
                if let seenText, !seenText.isEmpty {
                    Text(seenText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.hgBrand)
                        .lineLimit(1)
                        .padding(.top, 3)
                } else if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.hgMuted)
                        .lineLimit(1)
                        .padding(.top, 3)
                }
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.965))
    }
}

struct HGToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(hex: 0x1F1818).opacity(0.9), in: Capsule())
            .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 6)
    }
}

struct HGLoadMoreButton: View {
    let loading: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if loading { ProgressView().tint(Color.hgBrand) }
                Text(loading ? "加载中…" : "加载更多")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color.hgBrand)
            }
            .frame(maxWidth: .infinity).frame(height: 42)
            .background(Color.hgSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hgLine, lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
        .disabled(loading)
    }
}
