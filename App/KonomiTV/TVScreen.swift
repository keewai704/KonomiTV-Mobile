import KonomiCore
import SwiftUI

/// 一覧に出すチャンネルを、ピン留めと放送波ごとに分ける。
func channelLists(_ channels: LiveChannels?, settings: ClientSettings) -> [(id: String, label: String, channels: [LiveChannel])] {
    guard let channels else { return [] }
    var out: [(id: String, label: String, channels: [LiveChannel])] = []
    let byID = Dictionary(channels.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let pinned = settings.pinnedChannelIDs.compactMap { byID[$0] }
    if !pinned.isEmpty { out.append((id: "pinned", label: "ピン留め", channels: pinned)) }
    for t in channels.availableTypes {
        var list = channels[t].filter(\.isDisplay)
        if settings.sortsChannelsByJikkyoForce {
            list = list.enumerated().sorted {
                let (x, y) = ($0.element.channel.jikkyoForce ?? -1, $1.element.channel.jikkyoForce ?? -1)
                return x != y ? x > y : $0.offset < $1.offset
            }.map(\.element)
        }
        out.append((id: t.rawValue, label: t.label, channels: list))
    }
    return out
}

/// テレビ: 放送波ごとのチャンネル一覧と放送中の番組。
struct TVScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var channels: LiveChannels?
    @State private var error: String?
    @SceneStorage("tv.filter") private var filter = "pinned"
    @State private var reordering = false

    var body: some View {
        let lists = channelLists(channels, settings: settings.synced)
        let current = lists.contains { $0.id == filter } ? filter : lists.first?.id ?? ""
        let rows = lists.first { $0.id == current }?.channels ?? []
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(rows) { ChannelRow(channel: $0) }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaBar(edge: .top, spacing: 0) {
            if lists.count > 1 {
                FilterChips(items: lists.map { (id: $0.id, label: $0.label) }, selection: Binding(get: { current }, set: { filter = $0 }))
            }
        }
        .overlay {
            if channels == nil {
                if let error {
                    ContentUnavailableView {
                        Label("サーバーに接続できません", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("再読み込み") { Task { await load() } }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView().controlSize(.large)
                }
            } else if rows.isEmpty {
                ContentUnavailableView("チャンネルがありません", systemImage: "tv.slash")
            }
        }
        .navigationTitle("テレビ")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    @Bindable var settings = settings
                    Picker("並び順", selection: $settings.synced.sortsChannelsByJikkyoForce) {
                        Label("チャンネル順", systemImage: "number").tag(false)
                        Label("ニコニコ実況の勢い順", systemImage: "flame").tag(true)
                    }
                    if !settings.synced.pinnedChannelIDs.isEmpty {
                        Button("ピン留めを並び替え", systemImage: "arrow.up.arrow.down") { reordering = true }
                    }
                } label: {
                    Label("並び順", systemImage: "arrow.up.arrow.down")
                }
                .tint(.primary)
            }
        }
        .menuToolbar()
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .sheet(isPresented: $reordering) { PinnedOrderSheet(channels: channels?.all ?? []) }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            channels = try await client.channels()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct FilterChips: View {
    let items: [(id: String, label: String)]
    @Binding var selection: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.id) { item in
                        let selected = item.id == selection
                        Button {
                            withAnimation(.snappy) { selection = item.id }
                        } label: {
                            Text(item.label)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .foregroundStyle(selected ? Color(.systemBackground) : .primary)
                                .background(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.fill.tertiary), in: .capsule)
                                // 見た目は小さくても、押せる高さは 44 pt にする
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .scrollIndicators(.hidden)
            .onChange(of: selection) { _, id in withAnimation { proxy.scrollTo(id) } }
        }
    }
}

/// チャンネルと放送中の番組。一覧とプレーヤーのパネルで使う。
struct ChannelRowContent: View {
    let channel: LiveChannel
    @Environment(AppSettings.self) private var settings
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // 大きな文字では、横に並べると名前も時刻も切れるので縦に積む
        let large = typeSize.isAccessibilitySize
        let outer = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        let time = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        outer {
            ChannelLogo(channel: channel.channel, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                if large { name }
                HStack(spacing: 8) {
                    if !large { name }
                    if settings.synced.pinnedChannelIDs.contains(channel.id) {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary).accessibilityLabel("ピン留め")
                    }
                    Spacer(minLength: 0)
                    // 0 は見る手がかりにならないので出さない
                    if let f = channel.channel.jikkyoForce, f > 0 { JikkyoForce(force: f) }
                    if channel.viewerCount > 0 {
                        Label(Format.count(channel.viewerCount), systemImage: "eye")
                            .labelStyle(CountLabelStyle())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("視聴者 \(channel.viewerCount) 人")
                    }
                }
                Text(channel.programPresent?.title.withoutProgramMarks ?? "放送休止").font(.subheadline.weight(.semibold)).lineLimit(large ? 3 : 1)
                if let p = channel.programPresent {
                    time {
                        Text(p.timeRange).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                        ProgramProgress(program: p)
                    }
                }
                if let n = channel.programFollowing {
                    Text("次 \(n.startTime.hourMinute)  \(n.title.withoutProgramMarks)").font(.caption).foregroundStyle(.secondary).lineLimit(large ? 2 : 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var name: some View {
        Text("\(channel.channel.numberLabel)  \(channel.channel.name)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }
}

/// アイコンと数を詰めて並べる。
struct CountLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }.font(.caption2.weight(.semibold).monospacedDigit()).fixedSize()
    }
}

/// ニコニコ実況の勢い (1 分あたりのコメント数)。色の境目は WebUI と同じ。
struct JikkyoForce: View {
    let force: Int?

    var body: some View {
        if let force {
            let color: Color = force >= 500 ? .purple : force >= 200 ? .red : force >= 100 ? .orange : .secondary
            Label(Format.count(force), systemImage: "flame.fill")
                .labelStyle(CountLabelStyle())
                .foregroundStyle(color)
                .accessibilityLabel("勢い 1 分あたり \(force) コメント")
        }
    }
}

struct ChannelRow: View {
    let channel: LiveChannel
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var shownProgram: Program?

    var body: some View {
        let pinned = settings.synced.pinnedChannelIDs.contains(channel.id)
        Button {
            model.playing = .live(channel)
        } label: {
            ChannelRowContent(channel: channel)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .contextMenu {
            Button(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") {
                settings.togglePin(channel.id)
            }
            if let p = channel.programPresent {
                Button("番組の詳細", systemImage: "info.circle") { shownProgram = p }
            }
            if let p = channel.programFollowing {
                Button("次の番組: \(p.title)", systemImage: "forward") { shownProgram = p }
            }
        } preview: {
            ProgramPreview(channel: channel)
        }
        .sheet(item: $shownProgram) { p in
            NavigationStack { ProgramDetailScreen(program: p, channel: channel.channel).withRoutes() }
                .presentationDetents([.medium, .large])
        }
    }
}

private struct ProgramPreview: View {
    let channel: LiveChannel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ChannelLogo(channel: channel.channel, height: 28)
                Text(channel.channel.name).font(.subheadline.weight(.semibold))
            }
            if let p = channel.programPresent {
                Text(p.title.withoutProgramMarks).font(.headline)
                Text(p.timeRange).font(.caption).foregroundStyle(.secondary)
                Text(p.description).font(.callout).lineLimit(6)
            }
            if let n = channel.programFollowing {
                Divider()
                Text("次: \(n.startTime.hourMinute) \(n.title.withoutProgramMarks)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(width: 340, alignment: .leading)
    }
}

/// ピン留めしたチャンネルの並び替え。
struct PinnedOrderSheet: View {
    let channels: [LiveChannel]
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        NavigationStack {
            List {
                ForEach(settings.synced.pinnedChannelIDs, id: \.self) { id in
                    HStack(spacing: 12) {
                        if let ch = byID[id] {
                            ChannelLogo(channel: ch.channel, height: 28)
                            Text(ch.channel.name)
                        } else {
                            Text(id).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { settings.synced.pinnedChannelIDs.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { settings.synced.pinnedChannelIDs.remove(atOffsets: $0) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("ピン留めの並び替え")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
            }
        }
    }
}
