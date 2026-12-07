import AppKit
import SwiftUI

struct ArtworkView: View {
    let data: Data?
    var cornerRadius: CGFloat = 10
    var placeholderTint: Color?
    var placeholderSize: CGFloat?
    var placeholderSymbol = "music.note"

    private static let images: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    var body: some View {
        Rectangle().fill(.clear)
            .overlay {
                if let data, let image = Self.image(for: data) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    if let placeholderTint {
                        Rectangle().fill(LinearGradient(colors: [
                            placeholderTint.opacity(0.67), placeholderTint.opacity(0.19)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                    Image(systemName: placeholderSymbol)
                        .font(placeholderSize.map { .system(size: $0, weight: .medium) } ?? .title3)
                        .foregroundStyle(placeholderTint == nil ? .secondary : .primary)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }

    private static func image(for data: Data) -> NSImage? {
        let key = data as NSData
        if let image = images.object(forKey: key) { return image }
        guard let image = NSImage(data: data) else { return nil }
        let bytes = image.representations.reduce(data.count) { count, representation in
            count + representation.pixelsWide * representation.pixelsHigh * 4
        }
        images.setObject(image, forKey: key, cost: bytes)
        return image
    }
}

struct RoundSectionButton: View {
    let symbol: String
    let title: String
    let size: CGFloat
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundSectionIcon(symbol: symbol, size: size, prominent: prominent)
        }
        .buttonStyle(PlayerPressStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

struct RoundSectionIcon: View {
    let symbol: String
    let size: CGFloat
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: prominent ? 15 : 12, weight: .semibold))
            .offset(x: symbol == "play.fill" ? 1 : 0)
            .foregroundStyle(prominent ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .frame(width: size, height: size)
            .background(prominent ? Color.accentColor : Color.primary.opacity(0.07), in: .circle)
            .overlay { Circle().strokeBorder(.primary.opacity(0.08)) }
            .contentShape(.circle)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct TrackRow<Actions: View>: View {
    let track: Track
    let library: LibraryModel
    let active: Bool
    let playing: Bool
    let play: () -> Void
    @ViewBuilder let menu: () -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    TrackArtwork(track: track, cornerRadius: 8)
                        .frame(width: 46, height: 46)
                        .overlay {
                            if active {
                                RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.45))
                                PlayingMeter(isPlaying: playing).foregroundStyle(.white)
                            }
                        }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.headline).lineLimit(1)
                        Text(track.subtitle.isEmpty ? "Неизвестный исполнитель" : track.subtitle)
                            .foregroundStyle(.secondary).font(.subheadline).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let service = track.stream?.service {
                        Text(service.name)
                            .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.quaternary, in: .capsule)
                    } else {
                        Text(track.format).foregroundStyle(.tertiary).font(.caption2)
                    }
                    Text(clockLabel(track.duration)).foregroundStyle(.secondary).font(.caption.monospacedDigit())
                        .frame(width: 43, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(PlayerPressStyle())
            if YandexMusic.waveID(track) != nil {
                FavoriteButton(track: track, library: library)
            }
            TrackActionsMenu(actions: menu)
        }
        .padding(.vertical, 5).padding(.horizontal, 9)
        .background(active ? Color.accentColor.opacity(0.13) : .clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .animation(reduceMotion ? nil : PlayerMotion.feedback, value: active)
        .contextMenu(menuItems: menu)
    }
}

struct TrackArtwork: View {
    let track: Track?
    let cornerRadius: CGFloat
    var placeholderSize: CGFloat?

    var body: some View {
        if track?.artwork == nil, let url = track?.stream?.coverURL {
            ServiceArtwork(url: url, cornerRadius: cornerRadius, placeholderSize: placeholderSize)
        } else {
            ArtworkView(data: track?.artwork, cornerRadius: cornerRadius, placeholderSize: placeholderSize)
        }
    }
}

struct ServiceArtwork: View {
    let url: URL
    let cornerRadius: CGFloat
    var placeholderSize: CGFloat?
    @State private var loaded: (url: URL, data: Data)?

    private static let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    var body: some View {
        let data = loaded?.url == url ? loaded?.data : Self.cache.object(forKey: url as NSURL) as Data?
        ArtworkView(data: data, cornerRadius: cornerRadius, placeholderSize: placeholderSize)
            .task(id: url) {
                if let cached = Self.cache.object(forKey: url as NSURL) {
                    loaded = (url, cached as Data)
                } else if let image = try? await YandexMusicAPI.artwork(url), !Task.isCancelled {
                    Self.cache.setObject(image as NSData, forKey: url as NSURL, cost: image.count)
                    loaded = (url, image)
                }
            }
    }
}

struct TrackActionsMenu<Actions: View>: View {
    var iconSize: CGFloat = 13
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu(content: actions) {
            Image(systemName: "ellipsis")
                .font(.system(size: iconSize, weight: .semibold))
                .accessibilityLabel("Действия с треком")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct TrackDetails: View {
    private enum Page: String, CaseIterable {
        case information = "Трек"
        case file = "Файл"
    }

    let original: Track
    let library: LibraryModel
    let playback: Playback
    let openArtist: (YandexMusicAPI.SearchArtist) -> Void
    let openAlbum: (YandexMusicAPI.AccountAlbum) -> Void
    let openLocalAlbum: (TrackCollection.Key) -> Void
    let close: () -> Void
    @Environment(YandexMusic.self) private var yandex
    @State private var page = Page.information
    @State private var artworkError = false
    @State private var artists: [YandexMusicAPI.SearchArtist] = []
    @State private var albums: [YandexMusicAPI.AccountAlbum] = []
    @State private var loadingMetadata = false
    @State private var metadataError: String?

    private var track: Track { library.byID[original.id] ?? original }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.system(size: 25, weight: .bold))
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Text(track.subtitle.isEmpty ? "Неизвестный исполнитель" : track.subtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                FavoriteButton(track: track, library: library, size: 17)
            }

            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackArtwork(track: track, cornerRadius: 14, placeholderSize: 39)
                        .frame(width: 146, height: 146)
                    if track.url.isFileURL {
                        imageMenu("Обложка трека", symbol: "photo", target: .track(track.id))
                        if !track.artist.isEmpty {
                            imageMenu("Фото артиста", symbol: "person.crop.circle", target: .artist(track.artist))
                        }
                    }
                }
                .frame(width: 146, alignment: .leading)

                VStack(alignment: .leading, spacing: 12) {
                    if track.url.isFileURL {
                        Picker("Сведения", selection: $page) {
                            ForEach(Page.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if page == .information {
                                field("Название", value: track.title)
                                artistField
                                albumField
                                if loadingMetadata {
                                    ProgressView("Загружаем артистов и альбомы…").controlSize(.small)
                                } else if let metadataError {
                                    Text(metadataError).font(.caption).foregroundStyle(.secondary)
                                }
                                field("Жанр", value: track.genre ?? "")
                                if track.number != Int.max { field("Номер трека", value: String(track.number)) }
                                field("Диск", value: String(track.disc))
                                field("Длительность", value: clockLabel(track.duration))
                            } else {
                                field("Формат", value: track.format)
                                field("Имя файла", value: track.url.lastPathComponent)
                                field("Расположение", value: track.url.deletingLastPathComponent().path)
                                Button("Показать в Finder", systemImage: "folder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([track.url])
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Готово", action: close)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(23)
        .frame(width: 590, height: 370)
        .task(id: yandex.account?.uid) { await loadMetadata() }
        .alert("Не удалось изменить изображение", isPresented: $artworkError) {
            Button("ОК", role: .cancel) {}
        }
    }

    @ViewBuilder private var artistField: some View {
        if artists.isEmpty {
            field("Артист", value: track.artist)
        } else {
            field(artists.count == 1 ? "Артист" : "Артисты") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(artists) { artist in
                        Button(artist.name, systemImage: "chevron.right") { openArtist(artist) }
                            .buttonStyle(.link)
                            .help("Открыть карточку артиста")
                    }
                }
            }
        }
    }

    @ViewBuilder private var albumField: some View {
        let availableAlbums = yandex.account == nil ? [] : trackAlbums
        if !availableAlbums.isEmpty {
            field(availableAlbums.count == 1 ? "Альбом" : "Альбомы") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(availableAlbums) { album in
                        Button(album.title, systemImage: "chevron.right") { openAlbum(album) }
                            .buttonStyle(.link)
                            .help("Открыть альбом")
                    }
                }
            }
        } else if track.url.isFileURL, !track.album.isEmpty, library.byID[track.id] != nil {
            field("Альбом") {
                Button(track.album, systemImage: "chevron.right") {
                    openLocalAlbum(TrackCollection.Key(artist: track.artist, album: track.album))
                }
                .buttonStyle(.link)
                .help("Открыть альбом")
            }
        } else {
            field("Альбом", value: track.album)
        }
    }

    private var trackAlbums: [YandexMusicAPI.AccountAlbum] {
        guard let id = YandexMusic.albumID(for: track), !track.album.isEmpty else { return albums }
        let current = albums.first(where: { $0.id == id })
            ?? YandexMusicAPI.AccountAlbum(id: id, title: track.album, artist: track.artist, coverURL: track.stream?.coverURL)
        return [current] + albums.filter { $0.id != id }
    }

    private func loadMetadata() async {
        artists = []
        albums = []
        metadataError = nil
        loadingMetadata = false
        guard let id = YandexMusic.waveID(track), let accountID = yandex.account?.uid else { return }
        loadingMetadata = true
        defer { if !Task.isCancelled, yandex.account?.uid == accountID { loadingMetadata = false } }
        do {
            let loaded = try await yandex.metadata(forTrackID: id)
            guard !Task.isCancelled, yandex.account?.uid == accountID else { return }
            artists = loaded.artists
            albums = loaded.albums
        } catch {
            if !Task.isCancelled, yandex.account?.uid == accountID {
                metadataError = "Не удалось загрузить артистов и альбомы. \(error.localizedDescription)"
            }
        }
    }

    private func field(_ label: String, value: String) -> some View {
        field(label) {
            Text(value.isEmpty ? "—" : value)
                .textSelection(.enabled)
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 106, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }

    private func imageMenu(_ title: String, symbol: String, target: ArtworkTarget) -> some View {
        Menu {
            Button("Выбрать изображение…", systemImage: "photo") {
                if let url = LibraryModel.pickImage(title: title) { changeArtwork(target, url: url) }
            }
            if library.customArtwork(for: target) != nil {
                Button("Убрать изображение", systemImage: "xmark.circle") { changeArtwork(target, url: nil) }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .menuStyle(.borderlessButton)
        .font(.callout)
    }

    private func changeArtwork(_ target: ArtworkTarget, url: URL?) {
        do {
            try library.setArtwork(for: target, from: url)
            playback.updateArtwork(from: library.byID)
        } catch {
            artworkError = true
        }
    }
}

struct PlayingMeter: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !isPlaying || reduceMotion)) { frame in
            let time = frame.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4) { index in
                    let phase = Double(index)
                    let level = isPlaying && !reduceMotion ? 7 + 4.5 * sin(time * (9 + phase) + phase * 1.5) : 3
                    Capsule().fill(.foreground).frame(width: 2, height: level)
                }
            }
            .frame(width: 16, height: 14)
        }
        .accessibilityHidden(true)
    }
}

func clockLabel(_ time: Double) -> String {
    let seconds = max(0, Int(time.isFinite ? time : 0))
    return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
}
