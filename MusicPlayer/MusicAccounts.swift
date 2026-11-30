import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MusicAccounts: View {
    @Bindable var yandex: YandexMusic
    let playback: Playback
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var input = ""
    @State private var showImport = false
    @State private var showToken = false
    @State private var loginAttempt: UUID?
    @State private var loginCode: YandexDeviceLogin.Code?

    var body: some View {
        Form {
            Section(MusicService.yandex.name) {
                if let account = yandex.account {
                    LabeledContent("Подключён", value: account.name)
                    Button("Отключить аккаунт", role: .destructive) {
                        do {
                            try yandex.disconnect()
                            playback.disconnect(.yandex)
                            yandex.accountError = nil
                        } catch {
                            yandex.accountError = error.localizedDescription
                        }
                    }
                } else {
                    if loginAttempt != nil {
                        deviceLogin
                    } else {
                        if YandexDeviceLogin.isConfigured {
                            Button("Войти через Яндекс", systemImage: "arrow.up.right.square") {
                                yandex.accountError = nil
                                loginAttempt = UUID()
                            }
                        }
                        Button("Выбрать config.json из YmusicLikeTaker…", systemImage: "document") { showImport = true }
                        if showToken {
                            SecureField("OAuth-токен", text: $input).onSubmit(connect)
                            Button("Подключить", action: connect)
                                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else {
                            Button("У меня уже есть токен") { showToken = true }
                        }
                    }
                }
                if yandex.connecting { ProgressView("Проверяем аккаунт…").controlSize(.small) }
                if let error = yandex.accountError { Text(error).foregroundStyle(.red) }
            }
            .disabled(yandex.connecting)

            Section("Другие сервисы") {
                LabeledContent(MusicService.spotify.name, value: "Пока недоступен")
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(18)
        }
        .frame(width: 475)
        .padding(.top, 12)
        .task(id: loginAttempt) {
            if let attempt = loginAttempt { await signIn(attempt) }
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { Task { _ = await yandex.connect(config: url) } }
        }
    }

    @ViewBuilder private var deviceLogin: some View {
        if let loginCode {
            LabeledContent("Одноразовый код") {
                Text(loginCode.userCode).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
            }
            Text("Введите этот код на странице Яндекса. После подтверждения плеер подключится автоматически.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Открыть страницу Яндекса", systemImage: "arrow.up.right.square") {
                openURL(loginCode.verificationUrl)
            }
            Button("Скопировать код") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(loginCode.userCode, forType: .string)
            }
        } else {
            ProgressView("Запрашиваем код у Яндекса…").controlSize(.small)
        }
        Button("Отменить вход", role: .cancel) {
            loginAttempt = nil
            loginCode = nil
        }
    }

    private func signIn(_ attempt: UUID) async {
        do {
            let code = try await YandexDeviceLogin.requestCode()
            try Task.checkCancellation()
            loginCode = code
            let token = try await YandexDeviceLogin.waitForToken(code)
            try Task.checkCancellation()
            _ = await yandex.connect(token)
        } catch {
            if !Task.isCancelled { yandex.accountError = error.localizedDescription }
        }
        if loginAttempt == attempt {
            loginCode = nil
            loginAttempt = nil
        }
    }

    private func connect() {
        let token = input
        input = ""
        Task { _ = await yandex.connect(token) }
    }
}
