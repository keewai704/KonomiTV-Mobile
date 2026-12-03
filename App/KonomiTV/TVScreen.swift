import KonomiCore
import SwiftUI

/// テレビ: 放送波ごとのチャンネル一覧と放送中の番組。
struct TVScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var channels: LiveChannels?
    @State private var error: String?
    @SceneStorage("tv.filter") private var filter = "pinned"
    @State private var sortsByViewers = false
    @State private var reordering = false

    private var filters: [(id: String, label: String)] {
        var f: [(id: String, label: String)] = []
        if !settings.pinnedChannelIDs.isEmpty { f.append((id: "pinned", label: "ピン留め")) }
        f += (channels?.availableTypes ?? []).map { (id: $0.rawValue, label: $0.label) }
        return f
    }

    private var current: String {
        filters.contains { $0.id == filter } ? filter : (filters.first?.id ?? "GR")
    }

    private var rows: [LiveChannel] {
        guard let channels else { return [] }
        var list: [LiveChannel]
        if current == "pinned" {
            let all = Dictionary(channels.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            list = settings.pinnedChannelIDs.compactMap { all[$0] }
        } else {
            list = ChannelType(rawValue: current).map { channels[$0].filter(\.isDisplay) } ?? []
        }
        if sortsByViewers { list.sort { $0.viewerCount > $1.viewerCount } }
        return list
    }

    var body: some View {
        List {
            if channels != nil {
                Section {
                    ForEach(rows) { ch in
                        ChannelRow(channel: ch)
                    }
                } header: {
                    FilterChips(items: filters, selection: Binding(get: { current }, set: { filter = $0 }))
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if channels == nil {
                if let error {
                    ContentUnavailableView {
                        Label("サーバーに接続できません", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("再読み込み") { Task { await load() } }.buttonStyle(.glass)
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
                    Picker("並び順", selection: $sortsByViewers) {
                        Label("チャンネル順", systemImage: "number").tag(false)
                        Label("視聴者数順", systemImage: "person.2").tag(true)
                    }
                    if current == "pinned" {
                        Button("ピン留めを並び替え", systemImage: "arrow.up.arrow.down") { reordering = true }
                    }
                } label: {
                    Label("並び順", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .accountToolbar()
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
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }
}

struct ChannelRow: View {
    let channel: LiveChannel
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var shownProgram: Program?

    var body: some View {
        let pinned = settings.pinnedChannelIDs.contains(channel.id)
        Button {
            model.playing = .live(channel)
        } label: {
            HStack(spacing: 14) {
                ChannelLogo(channel: channel.channel, height: 40)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("\(channel.channel.numberLabel)  \(channel.channel.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        ViewerCount(count: channel.viewerCount)
                    }
                    Text(channel.programPresent?.title ?? "放送休止")
                        .font(.headline)
                        .lineLimit(1)
                    if let p = channel.programPresent {
                        HStack(spacing: 10) {
                            Text(p.timeRange)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            ProgramProgress(program: p)
                            if pinned {
                                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
        .swipeActions(edge: .trailing) {
            Button(pinned ? "外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") {
                settings.togglePin(channel.id)
            }
            .tint(.orange)
        }
        .sheet(item: $shownProgram) { p in
            NavigationStack { ProgramDetailScreen(program: p, channel: channel.channel) }
                .presentationDetents([.medium, .large])
        }
    }
}

struct ViewerCount: View {
    let count: Int

    var body: some View {
        let color: Color = count >= 200 ? .red : count >= 50 ? .orange : .secondary
        Label(Format.count(count), systemImage: "bubble.left.and.bubble.right.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .accessibilityLabel("視聴者 \(count) 人")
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
                Text(p.title).font(.headline)
                Text(p.timeRange).font(.caption).foregroundStyle(.secondary)
                Text(p.description).font(.callout).lineLimit(6)
            }
            if let n = channel.programFollowing {
                Divider()
                Text("次: \(n.startTime.hourMinute) \(n.title)").font(.caption).foregroundStyle(.secondary)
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
                ForEach(settings.pinnedChannelIDs, id: \.self) { id in
                    HStack(spacing: 12) {
                        if let ch = byID[id] {
                            ChannelLogo(channel: ch.channel, height: 28)
                            Text(ch.channel.name)
                        } else {
                            Text(id).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { settings.pinnedChannelIDs.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { settings.pinnedChannelIDs.remove(atOffsets: $0) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("ピン留めの並び替え")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}
