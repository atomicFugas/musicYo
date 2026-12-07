import AppKit
import SwiftUI

@main
struct LocalMusicApp: App {
    @State private var library = LibraryModel()
    @State private var carouselSettings = HomeCarouselSettings()
    @State private var yandex: YandexMusic
    @State private var playback: Playback
    @AppStorage("compactPlayer") private var compactPlayer = false

    init() {
        let player = Playback()
        let service = YandexMusic()
        service.prepareWaveFeedback = { [weak player] trackID, reaction in
            player?.prepareWaveFeedback(trackID: trackID, reaction: reaction)
        }
        _yandex = State(initialValue: service)
        player.enableSystemMediaControls()
        _playback = State(initialValue: player)
        WidgetActions.skip = { [weak player] direction in
            guard let player, player.current != nil else { return }
            switch direction {
            case .next: player.next()
            case .previous: player.skipBack()
            }
        }
        player.onChange = { track in
            NowPlayingSnapshot.publish(track.map {
                NowPlayingSnapshot(title: $0.title, subtitle: $0.subtitle, artwork: $0.artwork)
            })
        }
        NowPlayingSnapshot.publish(nil)
    }

    var body: some Scene {
        WindowGroup("Главная") {
            PlayerWindow(library: library, playback: playback, yandex: yandex, carouselSettings: carouselSettings,
                         prefersCompactPlayer: compactPlayer)
                .frame(minWidth: 320, minHeight: 235)
                .onOpenURL { _ in }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    NowPlayingSnapshot.publish(nil)
                }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .toolbar) {
                Toggle("Компактный плеер", isOn: $compactPlayer)
            }
            CommandMenu("Воспроизведение") {
                Button(playback.isPlaying ? "Пауза" : "Воспроизвести") {
                    playback.playOrPauseLibrary(library.tracks)
                }
                .disabled(playback.current == nil && library.tracks.isEmpty)
                Button("Следующий трек") { playback.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!playback.hasNext)
                Button("Предыдущий трек") { playback.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(playback.current == nil)
                Divider()
                Button("Перечитать папку музыки") { library.refresh() }
            }
        }
        Settings {
            PlayerSettings(library: library, playback: playback, yandex: yandex)
        }
    }
}

struct PlayerSettings: View {
    let library: LibraryModel
    @Bindable var playback: Playback
    let yandex: YandexMusic
    @State private var showAccounts = false

    var body: some View {
        Form {
            Section("Медиатека") {
                LabeledContent("Папка") {
                    Text(library.folder.path).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Выбрать папку…", action: library.pickFolder)
                    Button("Системная папка") { library.setFolder(LibraryModel.defaultFolder) }
                    Button("Обновить", action: library.refresh)
                }
                if library.unreadable > 0 {
                    Text("Не удалось открыть файлов: \(library.unreadable)")
                        .foregroundStyle(.secondary)
                }
                if library.hasExcludedTracks {
                    Button("Вернуть исключённые треки", action: library.restoreExcludedTracks)
                }
            }
            Section("Воспроизведение") {
                Toggle("Плавный переход между треками", isOn: $playback.crossfade)
                Text("До 3 секунд наложения при автоматической смене трека.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Аудиовыход", value: "Как в настройках macOS")
            }
            Section("Потоковые сервисы") {
                LabeledContent(yandex.account?.name ?? "Аккаунты") {
                    Button("Подключение аккаунтов…") { showAccounts = true }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 530)
        .sheet(isPresented: $showAccounts) { MusicAccounts(yandex: yandex, playback: playback) }
    }
}
