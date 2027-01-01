import KonomiCore
import SwiftUI

/// 録画番組の操作 (マイリスト・オフライン保存・ファイル情報など)。長押しのメニューと「その他」で同じ中身を出す。
struct VideoMenuItems: View {
    let program: RecordedProgram
    @Binding var sheet: VideoSheet?
    var showsDetailLink = true
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.openURL) private var openURL

    var body: some View {
        let inList = settings.isInMyList(.video, program.id)
        let store = OfflineVideoStore.shared
        let saved = store.items.first { $0.id == program.id }
        Section {
            Button(inList ? "マイリストから削除" : "マイリストに追加", systemImage: inList ? "star.slash" : "star") {
                settings.toggleMyList(.video, program.id)
            }
            if showsDetailLink {
                NavigationLink(value: Route.video(program)) { Label("番組の詳細", systemImage: "info.circle") }
            }
            if let s = program.seriesID {
                NavigationLink(value: Route.series(s)) { Label("シリーズを表示", systemImage: "square.stack") }
            }
            NavigationLink(value: Route.recordedCaptures(program.id, program.title)) {
                Label("この番組のキャプチャ", systemImage: "photo.on.rectangle")
            }
        }
        Section {
            switch saved?.state {
            case .waiting, .downloading:
                Button("オフライン保存を中止…", systemImage: "xmark.circle") { sheet = .cancelOffline }
            case .done:
                Button("オフライン保存を削除…", systemImage: "trash.slash") { sheet = .deleteOffline }
            case .failed, nil:
                Button("オフライン保存…", systemImage: "arrow.down.circle") { sheet = .offline }.disabled(program.isRecording)
            }
            Button("録画ファイルをダウンロード (\(Format.bytes(program.recordedVideo.fileSize)))", systemImage: "square.and.arrow.down") {
                if let u = model.client?.downloadURL(program.id) { openURL(u) }
            }
            .disabled(program.isRecording)
            Button("録画ファイルの情報", systemImage: "doc.text.magnifyingglass") { sheet = .fileInfo }
        }
        Section {
            Button("メタデータを再解析", systemImage: "arrow.clockwise") {
                run("再解析しています。数分かかることがあります。", "再解析が終わりました。") { try await $0.reanalyzeVideo(program.id) }
            }
            .disabled(program.isRecording)
            Button("サムネイルを再作成", systemImage: "photo.badge.arrow.down") {
                run("サムネイルを作り直しています。数分かかります。", "サムネイルを作り直しました。") { try await $0.regenerateThumbnail(program.id) }
            }
            .disabled(program.isRecording)
            if settings.position(for: program.id) != nil {
                Button("視聴履歴から削除", systemImage: "clock.badge.xmark") {
                    settings.synced.history.removeAll { $0.videoID == program.id }
                }
            }
            if model.isAdmin {
                Button("録画ファイルを削除…", systemImage: "trash", role: .destructive) { sheet = .delete }.disabled(program.isRecording)
            }
        }
    }

    private func run(_ started: String, _ finished: String, _ f: @escaping (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        model.show(started)
        Task {
            do {
                try await f(c)
                await ImageLoader.shared.remove(c.thumbnailURL(program.id))
                model.show(finished)
            } catch { model.show(error.localizedDescription) }
        }
    }
}

enum VideoSheet: Identifiable {
    case fileInfo, offline, delete, cancelOffline, deleteOffline
    var id: Self { self }
    /// シートではなく確認で出すもの。
    var isConfirmation: Bool { self != .fileInfo && self != .offline }
}

extension View {
    /// `VideoMenuItems` から開くシートと確認。
    func videoSheets(_ program: RecordedProgram, sheet: Binding<VideoSheet?>, onDelete: @escaping () -> Void = {}) -> some View {
        modifier(VideoSheets(program: program, sheet: sheet, onDelete: onDelete))
    }
}

private struct VideoSheets: ViewModifier {
    let program: RecordedProgram
    @Binding var sheet: VideoSheet?
    let onDelete: () -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { sheet?.isConfirmation == true ? nil : sheet }, set: { sheet = $0 })) { s in
                if s == .offline { OfflineDownloadSheet(program: program) } else { FileInfoSheet(program: program) }
            }
            .confirmationDialog(sheet == .cancelOffline ? "オフライン保存を中止しますか？" : "オフライン保存を削除しますか？",
                                isPresented: Binding(get: { sheet == .cancelOffline || sheet == .deleteOffline }, set: { if !$0 { sheet = nil } }),
                                titleVisibility: .visible) {
                Button(sheet == .cancelOffline ? "保存を中止" : "削除", role: .destructive) { OfflineVideoStore.shared.delete(program.id) }
            } message: {
                Text(sheet == .cancelOffline ? "ここまで保存した分は消えます。" : "この端末に保存した分だけを消します。サーバーの録画番組は残ります。")
            }
            .confirmationDialog("「\(program.title)」の録画ファイルを削除しますか？",
                                isPresented: Binding(get: { sheet == .delete }, set: { if !$0 { sheet = nil } }), titleVisibility: .visible) {
                Button("録画ファイルを削除", role: .destructive) {
                    Task {
                        do {
                            try await model.client?.deleteVideo(program.id)
                            model.show("録画ファイルを削除しました。")
                            model.libraryVersion += 1
                            onDelete()
                        } catch { model.show(error.localizedDescription) }
                    }
                }
            } message: {
                Text("\(program.recordedVideo.filePath)\n\nサムネイルや .program.txt などの付属ファイルも削除されます。元に戻せません。")
            }
    }
}

/// オフライン保存の画質を選ぶ。
struct OfflineDownloadSheet: View {
    let program: RecordedProgram
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var quality = VideoQuality.q720p
    @State private var hevc = false
    @State private var film = false

    var body: some View {
        let need = quality.estimatedBytes(duration: program.recordedVideo.duration, hevc: hevc)
        let free = (try? OfflineVideoStore.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { Int($0) }
        NavigationStack {
            Form {
                Section {
                    Picker("画質", selection: $quality) {
                        ForEach(VideoQuality.encoded) { Text($0.label).tag($0) }
                    }
                    Toggle("HEVC で保存", isOn: $hevc)
                    Toggle("24fps で保存 (映画・アニメ向け)", isOn: $film).disabled(quality == .q1080p60)
                }
                Section {
                    LabeledContent("容量の目安", value: "約 \(Format.bytes(need))")
                    if let free { LabeledContent("空き容量", value: Format.bytes(free)) }
                } footer: {
                    if let free, need > free {
                        Text("空き容量が足りません。画質を下げるか、保存した番組を削除してください。").foregroundStyle(.red)
                    } else {
                        Text("サーバーで変換しながら保存します。アプリを離れても保存は続き、進み具合は\(OfflineVideoStore.progressPlace)で確かめられます。")
                    }
                }
            }
            .navigationTitle("オフライン保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        OfflineVideoStore.shared.download(program, client: model.client, quality: quality.path(hevc: hevc, film: film))
                        model.show(OfflineVideoStore.shared.continuesInBackground ? "オフライン保存を始めました。"
                                   : "オフライン保存を始めました。終わるまでアプリを開いたままにしてください。")
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(free.map { need > $0 } ?? false)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            let s = settings.stream
            quality = s.video == .original ? .q1080p60 : s.video
            hevc = s.videoHEVC
            film = s.videoFilm
        }
    }
}
