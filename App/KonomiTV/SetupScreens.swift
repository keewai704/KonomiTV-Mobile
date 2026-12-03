import KonomiCore
import SwiftUI

/// 初回起動時: サーバーの URL を入れて接続する。
struct SetupScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("recentServers") private var recentData = Data()
    @State private var input = ""
    @State private var connecting = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var recents: [String] { (try? JSONDecoder().decode([String].self, from: recentData)) ?? [] }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "tv")
                            .font(.system(size: 44, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 88, height: 88)
                            .background(Color.accentColor.gradient, in: .rect(cornerRadius: 22))
                        Text("KonomiTV に接続")
                            .font(.title.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField("https://192-168-1-20.local.konomi.tv:7000", text: $input)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(connect)
                } header: {
                    Text("サーバーの URL")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                if !recents.isEmpty {
                    Section("最近接続したサーバー") {
                        ForEach(recents, id: \.self) { s in
                            Button {
                                input = s
                                connect()
                            } label: {
                                Label(s, systemImage: "server.rack")
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: connect) {
                    Group {
                        if connecting { ProgressView() } else { Text("接続") }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || connecting)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
        }
    }

    private func connect() {
        guard !connecting else { return }
        focused = false
        connecting = true
        error = nil
        Task {
            defer { connecting = false }
            do {
                try await model.connect(to: input)
                if let s = model.serverURL?.absoluteString {
                    let list = [s] + recents.filter { $0 != s }
                    recentData = (try? JSONEncoder().encode(Array(list.prefix(5)))) ?? Data()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// ログイン (シートで開く)。アカウントの作成もここから。
struct LoginScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var creating = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("ユーザー名") {
                        TextField("ユーザー名", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("パスワード") {
                        SecureField("パスワード", text: $password)
                            .textContentType(creating ? .newPassword : .password)
                            .multilineTextAlignment(.trailing)
                            .onSubmit(submit)
                    }
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button(creating ? "既存のアカウントでログイン" : "アカウントを作成…") {
                        withAnimation { creating.toggle() }
                    }
                } footer: {
                    Text("ログインすると、設定やマイリスト・視聴履歴をデバイス間で同期できます。最初に作成したアカウントが管理者になります。")
                }
            }
            .navigationTitle(creating ? "アカウント作成" : "ログイン")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(creating ? "作成" : "ログイン", action: submit)
                        .buttonStyle(.glassProminent)
                        .disabled(username.isEmpty || password.isEmpty || busy)
                }
            }
        }
    }

    private func submit() {
        guard !username.isEmpty, !password.isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if creating { try await model.register(username: username, password: password) }
                else { try await model.login(username: username, password: password) }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
