import KonomiCore
import SwiftUI

enum PanelTab: Hashable {
    case program, channel, series, comment, social

    init(_ t: TVPanelTab) {
        self = switch t {
        case .program: .program
        case .channel: .channel
        case .comment: .comment
        case .twitter: .social
        }
    }

    init(_ t: VideoPanelTab) {
        self = switch t {
        case .recordedProgram: .program
        case .series: .series
        case .comment: .comment
        case .twitter: .social
        }
    }

    var label: String {
        switch self {
        case .program: "番組情報"
        case .channel: "チャンネル"
        case .series: "シリーズ"
        case .comment: "コメント"
        case .social: "Twitter"
        }
    }
}

/// 映像の下か横に出すパネル。
struct PlayerPanel: View {
    let session: PlayerSession
    @Binding var tab: PanelTab

    private var tabs: [PanelTab] {
        session.isLive ? [.program, .channel, .comment, .social]
            : session.video?.seriesID != nil ? [.program, .series, .comment, .social] : [.program, .comment, .social]
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("表示する内容", selection: $tab) {
                ForEach(tabs, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Group {
                switch tab {
                case .program:
                    ScrollView {
                        Group {
                            if let p = session.video { VideoInfoView(program: p, inPlayer: true) }
                            else if let c = session.channel { LiveProgramInfo(channel: c) }
                        }
                        .padding()
                    }
                case .channel: ChannelListPanel(session: session)
                case .series:
                    ScrollView {
                        if let p = session.video, let s = p.seriesID { SeriesEpisodes(id: s, current: p.id).padding() }
                    }
                case .comment: CommentPanel(session: session)
                case .social: SocialPanel(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 放送中の番組

private struct LiveProgramInfo: View {
    let channel: LiveChannel
    @Environment(AppModel.self) private var model
    @State private var reservedCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ChannelLogo(channel: channel.channel, height: 28)
                Text("\(channel.channel.numberLabel)  \(channel.channel.name)").font(.subheadline).foregroundStyle(.secondary)
            }
            if let p = channel.programPresent {
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.title.withoutProgramMarks).font(.title3.bold()).textSelection(.enabled)
                    Text("\(p.startTime.monthDayWeekday) \(p.timeRange) (\(Format.duration(p.duration)))")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(stats).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                ProgramProgress(program: p)
                HStack(spacing: 8) {
                    if model.isEDCB { RecordButton(program: p) }
                    NavigationLink(value: Route.programCaptures(
                        .init(networkID: p.networkID, serviceID: p.serviceID, eventID: p.eventID, startTime: p.startTime), p.title)) {
                        Label("キャプチャ", systemImage: "photo.on.rectangle").lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                }
                ProgramMarkLine(title: p.title)
                ProgramDescription(description: p.description, detail: p.detail, genres: p.genres)
            } else {
                Text("放送休止").font(.title3.bold())
            }
            if let n = channel.programFollowing {
                Divider()
                NavigationLink(value: Route.program(n)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("次の番組", systemImage: "forward.fill").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        Text(n.title.withoutProgramMarks).font(.callout.weight(.semibold)).multilineTextAlignment(.leading)
                        Text("\(n.timeRange) (\(Format.duration(n.duration)))").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: channel.programPresent?.id) {
            reservedCount = nil
            guard let id = channel.programPresent?.id else { return }
            reservedCount = (try? await model.client?.toruCounts())?[id]?.count
        }
    }

    private var stats: String {
        [channel.channel.jikkyoForce.map { "実況 \(Format.count($0)) コメント/分" }, reservedCount.map { "予約 \(Format.count($0))" },
         channel.viewerCount > 0 ? "視聴中 \(Format.count(channel.viewerCount)) 人" : nil].compactMap { $0 }.joined(separator: "・")
    }
}

/// 放送中の番組の録画を始める・止める。
private struct RecordButton: View {
    let program: Program
    @Environment(AppModel.self) private var model
    @State private var reservation: Reservation?
    @State private var busy = false
    @State private var confirmsStop = false
    @State private var error: String?

    var body: some View {
        Button {
            if reservation == nil { Task { await start() } } else { confirmsStop = true }
        } label: {
            Group {
                if busy { ProgressView() } else {
                    Label(reservation == nil ? "録画開始" : reservation?.isRecordingInProgress == true ? "録画中" : "録画開始中…",
                          systemImage: reservation == nil ? "record.circle" : "record.circle.fill")
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .disabled(busy)
        .task(id: program.id) {
            reservation = nil
            while !Task.isCancelled {
                await refresh()
                // 録画が始まるのを待っている間だけ短い間隔で確かめる
                try? await Task.sleep(for: .seconds(reservation?.isRecordingInProgress == false ? 3 : 60))
            }
        }
        .confirmationDialog("録画を停止しますか？", isPresented: $confirmsStop, titleVisibility: .visible) {
            Button("録画を停止", role: .destructive) { Task { await stop() } }
        } message: {
            Text("ここまでの録画は残ります。")
        }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {}
    }

    private func refresh() async {
        guard let r = try? await model.client?.reservations(), !Task.isCancelled else { return }
        reservation = r.reservations.first { $0.program.id == program.id }
    }

    private func start() async {
        guard let c = model.client else { return }
        guard program.duration > 0 else { error = "放送時間が未定のため、録画予約できません。"; return }
        busy = true
        defer { busy = false }
        do { try await c.addReservation(programID: program.id, settings: await c.defaultRecordSettings()) }
        catch { self.error = error.localizedDescription }
        await refresh()
    }

    private func stop() async {
        guard let c = model.client, let id = reservation?.id else { return }
        busy = true
        defer { busy = false }
        do { try await c.deleteReservation(id); reservation = nil } catch { self.error = error.localizedDescription }
    }
}

// MARK: - チャンネル

/// 見ながらほかのチャンネルに変える一覧。
private struct ChannelListPanel: View {
    let session: PlayerSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var filter: String?

    var body: some View {
        let lists = channelLists(session.channels, settings: settings.synced)
        let selected = filter ?? session.channel?.channel.type.rawValue ?? "GR"
        VStack(spacing: 0) {
            if lists.count > 1 {
                FilterChips(items: lists.map { (id: $0.id, label: $0.label) }, selection: Binding(get: { selected }, set: { filter = $0 }))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(lists.first { $0.id == selected }?.channels ?? []) { c in
                            let current = c.id == session.channel?.id
                            Button { model.playing = .live(c) } label: {
                                ChannelRowContent(channel: c)
                                    .padding(10)
                                    .background(current ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.fill.quaternary),
                                                in: .rect(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(current ? .isSelected : [])
                            .id(c.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .onChange(of: session.channels != nil, initial: true) {
                    if let id = session.channel?.id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .overlay { if session.channels == nil { ProgressView() } }
        }
    }
}
