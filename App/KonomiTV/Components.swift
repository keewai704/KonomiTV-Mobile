import KonomiCore
import SwiftUI

// MARK: - 読み込み

/// 非同期に読む画面の共通の枠。読み込み中・失敗・再読み込みを受け持つ。
struct Loader<T, Content: View>: View {
    var id: AnyHashable = 0
    /// 読み込めなかったときも上に出すもの。
    var header: AnyView?
    let load: () async throws -> T
    @ViewBuilder let content: (T) -> Content

    @State private var value: T?
    @State private var error: String?

    var body: some View {
        Group {
            if let value {
                content(value)
                    .refreshable { await reload() }
            } else if let error {
                if let header {
                    ScrollView { VStack(spacing: 0) { failure(error); header }.padding(.vertical) }
                } else {
                    failure(error)
                }
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) { await reload() }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("再読み込み") { Task { await reload() } }.buttonStyle(.bordered)
        }
    }

    private func reload() async {
        do {
            let v = try await load()
            value = v
            error = nil
        } catch is CancellationError {
        } catch {
            if value == nil { self.error = error.localizedDescription }
        }
    }
}

// MARK: - チャンネル

struct ChannelLogo: View {
    let channel: Channel
    var height: CGFloat = 36

    @Environment(AppModel.self) private var model

    var body: some View {
        // ロゴは上下に余白のある正方形の画像なので、16:9 に切り抜いて枠いっぱいに出す
        RemoteImage(url: model.client?.logoURL(channel.id), contentMode: .fill) {
            Text(channel.name.prefix(3))
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.gray.gradient)
        }
        .frame(width: height * 16 / 9, height: height)
        .background(.white)
        .clipShape(.rect(cornerRadius: height * 0.2, style: .continuous))
        // 白地のロゴは背景に溶けるので、輪郭を付ける
        .overlay { RoundedRectangle(cornerRadius: height * 0.2, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

// MARK: - アカウント

/// 設定を開く。シートは MainTabs から出す。
struct MenuButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("メニュー", systemImage: "line.3.horizontal") { model.showsAccount = true }.tint(.primary)
    }
}

struct UserAvatar: View {
    var size: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let user = model.user {
                RemoteImage(url: model.client?.iconURL(), authorized: true) {
                    Text(user.name.prefix(1).uppercased())
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.accentColor.gradient)
                }
                .id(user.id)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.gray.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

extension View {
    /// 画面の左上にメニューボタンを置く。
    func menuToolbar() -> some View {
        toolbar { ToolbarItem(placement: .topBarLeading) { MenuButton() } }
    }
}

// MARK: - 番組の進み具合

struct ProgramProgress: View {
    let program: Program

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            ProgressView(value: program.progress(at: ctx.date))
                .progressViewStyle(.linear)
                .tint(.accentColor)
        }
    }
}

// MARK: - 録画番組のカード

struct VideoThumbnail: View {
    let program: RecordedProgram
    var showsDuration = true

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        RemoteImage(url: model.client?.thumbnailURL(program.id))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if showsDuration { badge(Format.duration(program.recordedVideo.duration), .black.opacity(0.7)) }
            }
            .overlay(alignment: .topLeading) {
                if program.isRecording { badge("録画中", .red) }
                else if program.analysisFailed { badge("解析失敗", .orange) }
                else if program.isPartiallyRecorded { badge("一部のみ録画", .orange) }
            }
            .overlay(alignment: .bottom) {
                if let pos = settings.position(for: program.id), program.recordedVideo.duration > 0 {
                    ProgressView(value: min(pos / program.recordedVideo.duration, 1))
                        .tint(.white)
                        .padding(.horizontal, 8).padding(.bottom, 4)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color, in: .capsule)
            .padding(6)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

struct VideoCard: View {
    let program: RecordedProgram

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoThumbnail(program: program)
            Text(program.title.withoutProgramMarks)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(program.channel?.name ?? " ")
                Text(program.startTime.shortDateTime)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // 右下に「…」を重ねる分
            .padding(.trailing, 36)
        }
        .contentShape(.rect)
    }
}

struct VideoRow: View {
    let program: RecordedProgram
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VideoThumbnail(program: program)
                .frame(width: large ? 240 : 140)
            VStack(alignment: .leading, spacing: 4) {
                Text(program.title.withoutProgramMarks)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(large ? 4 : 2)
                Text(program.channelAndDate)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(large ? 3 : 1)
                if !program.description.isEmpty {
                    Text(program.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }
}

/// 見出しとその横に並ぶカードの段 (ビデオのホームなど)。
struct Shelf<Content: View>: View {
    let title: String
    var destination: Route?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let destination {
                    NavigationLink(value: destination) {
                        HStack(spacing: 6) {
                            Text(title)
                            Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title)
                }
            }
            .font(.title2.bold())
            .padding(.horizontal)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .scrollTargetLayout()
                    .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// 番組名から外した記号を、意味の分かる言葉で出す。
struct ProgramMarkLine: View {
    let title: String

    var body: some View {
        let marks = ProgramMarks.split(title).marks
        if !marks.isEmpty { Text(marks.joined(separator: "・")).font(.footnote).foregroundStyle(.secondary) }
    }
}

extension String {
    /// URL を開けるリンクにする。
    var linked: AttributedString {
        var out = AttributedString(self)
        guard contains("http"), let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        for m in d.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let url = m.url, url.scheme?.hasPrefix("http") == true, let r = Range(m.range, in: self),
                  let a = AttributedString.Index(r.lowerBound, within: out), let b = AttributedString.Index(r.upperBound, within: out) else { continue }
            out[a..<b].link = url
        }
        return out
    }
}

// MARK: - ジャンルの色

extension GenreMajor {
    var color: Color {
        switch self {
        case .news: .blue
        case .sports: .green
        case .information: .teal
        case .drama: .pink
        case .music: .purple
        case .variety: .orange
        case .movie: .red
        case .anime: .yellow
        case .documentary: .indigo
        case .theater: .brown
        case .hobby: .mint
        case .welfare: .cyan
        case .other: .gray
        }
    }
}
