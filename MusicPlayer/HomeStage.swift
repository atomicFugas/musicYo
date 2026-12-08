import AppKit
import CryptoKit
import SwiftUI

struct HomeStage<Actions: View>: View {
    let library: LibraryModel
    let playback: Playback
    let yandex: YandexMusic
    let isVisible: Bool
    let allowsAudioVisualization: Bool
    let carouselSettings: HomeCarouselSettings
    @Binding var showCarouselEditor: Bool
    let openAccounts: () -> Void
    let playLibrary: () -> Void
    let expand: () -> Void
    let openQueue: () -> Void
    let openEqualizer: () -> Void
    let lyricsIsOpen: Bool
    let toggleLyrics: () -> Void
    let playWave: () -> Void
    let playMoodWave: (YandexMusicAPI.MoodWave) -> Void
    let waveForCurrent: (Track) -> Void
    let playRecommendation: (YandexMusicAPI.Recommendation) -> Void
    let openRecommendation: (YandexMusicAPI.Recommendation) -> Void
    let playArtist: (YandexMusicAPI.SearchArtist) -> Void
    let openArtist: (YandexMusicAPI.SearchArtist) -> Void
    let playLocalShortcut: ([Track], Bool) -> Void
    let openPlaylist: (UUID) -> Void
    let openFavorites: () -> Void
    @ViewBuilder let trackActions: (Track) -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opensAccountsAfterEditor = false
    private let carouselSpacing: CGFloat = 3
    private let carouselPadding: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let localItems = shortcuts.filter { !carouselSettings.hiddenLocal.contains($0.id) }
            let defaultServiceItems = recommendationShortcuts
            let serviceItems = serviceShortcuts(defaults: defaultServiceItems)
            let laneCount = (localItems.isEmpty ? 0 : 1) + (serviceItems.isEmpty ? 0 : 1)
            let laneWidth = max(1, (min(size.width * 0.42, 282) - 2 * carouselPadding - carouselSpacing) / 2)
            let sidebarWidth = laneCount == 0 ? 0 : CGFloat(laneCount) * laneWidth
                + CGFloat(laneCount - 1) * carouselSpacing + 2 * carouselPadding
            let layout = HomeTrackLayout(width: size.width - sidebarWidth, height: size.height)
            HStack(spacing: 0) {
                HomeCarousels(localItems: localItems, serviceItems: serviceItems, laneWidth: laneWidth,
                              gap: carouselSpacing, isVisible: isVisible,
                              allowsAutoScroll: allowsAudioVisualization, playback: playback)
                    .padding(.horizontal, laneCount == 0 ? 0 : carouselPadding)
                    .frame(width: sidebarWidth)

                player(layout: layout)
                    .frame(width: layout.width, height: size.height)
                    .overlay(alignment: .topLeading) {
                        if yandex.account != nil, serviceItems.isEmpty, defaultServiceItems.isEmpty {
                            recommendationsStatus.padding(14)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        utilities.padding(15)
                    }
            }
            .background {
                HomeLightField(playback: playback, allowsAnimation: allowsAudioVisualization,
                               centerX: (sidebarWidth + layout.width / 2) / max(1, size.width),
                               radius: layout.waveRadius, artworkCenterLift: layout.artworkCenterLift)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 25))
            .animation(reduceMotion || !isVisible ? nil : .smooth(duration: 0.42), value: laneCount)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(reduceMotion || !isVisible ? nil : .smooth(duration: 0.54), value: playback.current != nil)
        .sheet(isPresented: $showCarouselEditor, onDismiss: {
            if opensAccountsAfterEditor {
                opensAccountsAfterEditor = false
                openAccounts()
            }
        }) {
            HomeCarouselEditor(settings: carouselSettings, yandex: yandex, localItems: shortcuts,
                               automaticItems: recommendationShortcuts, libraryLoading: library.loading,
                               openAccounts: {
                                   opensAccountsAfterEditor = true
                                   showCarouselEditor = false
                               }, close: { showCarouselEditor = false })
        }
    }

    private func player(layout: HomeTrackLayout) -> some View {
        let artworkSize = layout.artworkSize
        let canStart = !library.tracks.isEmpty

        return VStack(spacing: 0) {
            if let track = playback.current {
                VStack(spacing: 0) {
                    Button(action: expand) {
                        TrackArtwork(track: track, cornerRadius: 13, placeholderSize: artworkSize * 0.33)
                            .frame(width: artworkSize, height: artworkSize)
                            .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
                    }
                    .buttonStyle(PlayerPressStyle())
                    .help("Открыть «Сейчас играет»")
                    .accessibilityLabel("Открыть «Сейчас играет»")
                    .accessibilityIdentifier("nowPlaying.expand")
                    .padding(.bottom, HomeTrackLayout.artworkSpacing)

                    trackInfo(track)
                        .frame(height: HomeTrackLayout.metadataHeight)
                        .padding(.bottom, HomeTrackLayout.timeSpacing)

                    RailPlaceholder()
                        .frame(maxWidth: .infinity)
                }
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 14)))

                TransportControls(playback: playback, playLibrary: playLibrary, fillsWidth: true,
                                  inMusicBar: layout.controlsWidth >= 160)
                    .frame(height: HomeTrackLayout.transportHeight)
            } else if canStart {
                TransportControls(playback: playback, large: true, playLibrary: playLibrary,
                                  singlePlayButton: true)
                    .frame(height: 112)
                    .transition(.opacity)
            } else {
                emptyState
            }

            Button(action: playWave) {
                HStack(spacing: 10) {
                    if yandex.openingWave {
                        ProgressView().controlSize(.small).frame(width: 26)
                    } else {
                        Image(systemName: "waveform").font(.system(size: 25, weight: .medium))
                    }
                    Text("Моя волна").font(.system(size: 23, weight: .semibold))
                }
                .frame(height: HomeTrackLayout.waveButtonHeight)
                .padding(.horizontal, 10)
                .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .disabled(yandex.openingWave)
            .help("Яндекс Радио · Моя волна")
            .padding(.top, HomeTrackLayout.waveButtonSpacing)
        }
        .frame(width: layout.controlsWidth)
        .foregroundStyle(.primary)
    }

    private var recommendationsStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            if yandex.loadingRecommendations {
                ProgressView().controlSize(.small).accessibilityLabel("Загрузка рекомендаций")
            } else if let error = yandex.recommendationsError {
                Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(error)
                Button("Повторить", action: reloadServiceItems)
            } else {
                Button("Обновить рекомендации", action: reloadServiceItems)
            }
        }
    }

    private func reloadServiceItems() {
        Task { await yandex.loadRecommendations() }
        Task { await yandex.loadMoodWaves() }
    }

    private func trackInfo(_ track: Track) -> some View {
        HStack(spacing: 6) {
            Button(action: expand) {
                NowPlayingTrackInfo(track: track, compact: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .help("Открыть «Сейчас играет»")

            LyricsButton(active: lyricsIsOpen, action: toggleLyrics)
            FavoriteButton(track: track, library: library)
            TrackActionsMenu { trackActions(track) }
        }
    }

    private var utilities: some View {
        HStack(spacing: 3) {
            if playback.current != nil {
                PlayerIcon(symbol: "list.bullet", title: "Открыть очередь", action: openQueue)
                PlayerIcon(symbol: "slider.vertical.3", title: "Эквалайзер",
                           active: playback.equalizerEnabled, action: openEqualizer)
                VolumeButton(playback: playback, arrowEdge: .bottom)
            }
            PlaybackQualityMenu(playback: playback)
            PlayerIcon(symbol: "rectangle.3.group", title: "Редактор каруселей") {
                showCarouselEditor = true
            }
            .accessibilityIdentifier("home.carouselEditor")
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if library.loading {
                ProgressView().controlSize(.small)
                Text("Читаем папку музыки…")
            } else {
                Text(library.error ?? "Здесь пока нет музыки")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Button("Выбрать папку…", action: library.pickFolder)
                    .buttonStyle(.glass)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var shortcuts: [HomeShortcut] {
        var items: [HomeShortcut] = []
        let favoriteTracks = yandex.favoriteTracks(in: library)
        if !favoriteTracks.isEmpty {
            items.append(shortcut(id: .favorites, title: "Избранное", symbol: "star.fill",
                                  tracks: favoriteTracks, shuffled: false, preview: openFavorites))
        }

        let playlists = library.playlists.compactMap { playlist -> HomeShortcut? in
            let tracks = playlist.trackIDs.compactMap { library.byID[$0] }
            guard !tracks.isEmpty else { return nil }
            return shortcut(id: .playlist(playlist.id), title: playlist.name, category: "Плейлист",
                            symbol: "music.note.list", artwork: library.playlistCovers[playlist.id],
                            tracks: tracks, shuffled: false, preview: { openPlaylist(playlist.id) })
        }
        let tracksByGenre = Dictionary(grouping: library.tracks, by: \.genre)
        let genres = library.genres.compactMap { genre -> HomeShortcut? in
            guard let tracks = tracksByGenre[genre] else { return nil }
            let digest = SHA256.hash(data: Data(genre.precomposedStringWithCanonicalMapping.utf8))
            let hash = digest.prefix(4).reduce(UInt32(0)) {
                ($0 << 8) | UInt32($1)
            }
            let hue = Double(hash) / (Double(UInt32.max) + 1)
            return shortcut(id: .genre(genre), title: genre, category: "Жанр", symbol: "waveform",
                            hue: hue, tracks: tracks, shuffled: true)
        }
        let albums = TrackCollection.group(library.tracks.filter { !$0.album.isEmpty }, byArtist: false)
            .map { album in
                shortcut(id: .collection(album.id), title: album.title,
                         category: "Альбом", symbol: "square.stack.fill", artwork: library.albumArtwork(for: album.tracks),
                         tracks: album.tracks, shuffled: false)
            }
        let artists = TrackCollection.group(library.tracks.filter { !$0.artist.isEmpty }, byArtist: true)
            .map { artist in
                shortcut(id: .collection(artist.id), title: artist.title, category: "Артист",
                         symbol: "music.microphone", artwork: library.customArtwork(for: .artist(artist.id.artist)),
                         circular: true, tracks: artist.tracks, shuffled: true)
            }
        for index in 0..<max(playlists.count, genres.count, albums.count, artists.count) {
            if playlists.indices.contains(index) { items.append(playlists[index]) }
            if genres.indices.contains(index) { items.append(genres[index]) }
            if albums.indices.contains(index) { items.append(albums[index]) }
            if artists.indices.contains(index) { items.append(artists[index]) }
        }
        return items
    }

    private var recommendationShortcuts: [HomeShortcut] {
        guard yandex.account != nil else { return [] }
        let playlists = yandex.recommendations.map { playlistShortcut($0, category: "Подборка Яндекса") }
        let moodCovers = yandex.moodWaves.map(HomeMoodCover.init)
        let assignedCovers = Set(moodCovers.compactMap { $0 })
        let unusedCovers = HomeMoodCover.fallbacks.filter { !assignedCovers.contains($0) }
        let candidates = unusedCovers.isEmpty ? HomeMoodCover.fallbacks : unusedCovers
        var nextFallback = 0
        let moods = zip(yandex.moodWaves, moodCovers).map { mood, matchedCover in
            let cover = matchedCover ?? {
                defer { nextFallback += 1 }
                return candidates[nextFallback % candidates.count]
            }()
            return HomeShortcut(id: .moodWave(mood.id), title: mood.title, category: "Волна по настроению",
                                symbol: "waveform", moodCover: cover,
                                hue: nil, circular: false) { playMoodWave(mood) }
        }
        var recommendations: [HomeShortcut] = []
        for index in 0..<max(playlists.count, moods.count) {
            if moods.indices.contains(index) { recommendations.append(moods[index]) }
            if playlists.indices.contains(index) { recommendations.append(playlists[index]) }
        }
        guard !recommendations.isEmpty else { return [] }
        if let track = playback.current {
            recommendations.insert(HomeShortcut(id: .trackWave, title: "Волна по треку",
                                                 category: track.title, symbol: "waveform",
                                                 artwork: track.artwork, coverURL: track.stream?.coverURL,
                                                 hue: nil, circular: false) { waveForCurrent(track) }, at: 0)
        }
        return recommendations
    }

    private func serviceShortcuts(defaults: [HomeShortcut]) -> [HomeShortcut] {
        guard let uid = yandex.account?.uid else { return [] }
        let selection = carouselSettings.yandexSelection(for: uid)
        var seen = Set<HomeShortcut.ID>()
        let artists = selection.artists.map { artist in
            HomeShortcut(id: .yandexArtist(artist.id), title: artist.name, category: "Артист",
                         symbol: "music.microphone", coverURL: artist.coverURL,
                         hue: nil, circular: true, preview: { openArtist(artist) }) { playArtist(artist) }
        }
        let playlists = selection.playlists.map { playlistShortcut($0, category: "Плейлист") }
        return (defaults + artists + playlists).filter {
            !selection.hidden.contains($0.id) && seen.insert($0.id).inserted
        }
    }

    private func playlistShortcut(_ item: YandexMusicAPI.Recommendation, category: String) -> HomeShortcut {
        HomeShortcut(id: .recommendation(item.id), title: item.title, category: category,
                     symbol: "music.note.list", coverURL: item.coverURL,
                     hue: nil, circular: false, preview: { openRecommendation(item) }) { playRecommendation(item) }
    }

    private func shortcut(id: HomeShortcut.ID, title: String, category: String? = nil, symbol: String, artwork: Data? = nil,
                          hue: Double? = nil, circular: Bool = false, tracks: [Track], shuffled: Bool,
                          preview: (() -> Void)? = nil) -> HomeShortcut {
        HomeShortcut(id: id, title: title, category: category, symbol: symbol,
                     artwork: hue == nil ? artwork ?? tracks.first(where: { $0.artwork != nil })?.artwork : nil,
                     hue: hue, circular: circular, preview: preview) {
            playLocalShortcut(tracks, shuffled)
        }
    }
}

struct HomeShortcut: Identifiable {
    enum ID: Codable, Hashable {
        case favorites, playlist(UUID), genre(String), collection(TrackCollection.Key)
        case recommendation(String), trackWave, moodWave(String), yandexArtist(String)
    }

    let id: ID
    let title: String
    var category: String?
    let symbol: String
    var artwork: Data?
    var coverURL: URL?
    var moodCover: HomeMoodCover?
    let hue: Double?
    let circular: Bool
    var preview: (() -> Void)?
    let action: () -> Void
}

enum HomeMoodCover: String {
    case calm = "MoodCalm"
    case energetic = "MoodEnergetic"
    case cheerful = "MoodCheerful"
    case sad = "MoodSad"
    case romantic = "MoodRomantic"
    case nostalgic = "MoodNostalgic"
    case bright = "MoodBright"
    case dreamy = "MoodDreamy"
    case rhythmic = "MoodRhythmic"

    static let fallbacks: [Self] = [
        .bright, .nostalgic, .dreamy, .rhythmic, .romantic, .calm, .energetic, .cheerful, .sad
    ]

    init?(_ mood: YandexMusicAPI.MoodWave) {
        switch mood.tag.lowercased() {
        case "calm": self = .calm
        case "active", "energetic", "energy": self = .energetic
        case "fun", "cheerful", "happy": self = .cheerful
        case "sad", "melancholy": self = .sad
        case "romantic": self = .romantic
        default:
            switch mood.title.lowercased().replacingOccurrences(of: "ё", with: "е") {
            case "спокойное": self = .calm
            case "энергичное": self = .energetic
            case "веселое", "радостное", "позитивное": self = .cheerful
            case "грустное", "меланхоличное": self = .sad
            case "романтичное", "романтическое": self = .romantic
            default: return nil
            }
        }
    }
}

private struct HomeCarousels: View {
    let localItems: [HomeShortcut]
    let serviceItems: [HomeShortcut]
    let laneWidth: CGFloat
    let gap: CGFloat
    let isVisible: Bool
    let allowsAutoScroll: Bool
    let playback: Playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredLane: Int?
    @State private var draggedLane: Int?
    private var activeLane: Int? { draggedLane ?? hoveredLane }
    private var hasBothLanes: Bool { !localItems.isEmpty && !serviceItems.isEmpty }

    var body: some View {
        let firstWidth = hasBothLanes ? laneWidth * (activeLane == 0 ? 1.4 : activeLane == 1 ? 0.6 : 1) : laneWidth
        let secondWidth = hasBothLanes ? 2 * laneWidth - firstWidth : laneWidth
        let serviceOffset = !localItems.isEmpty ? firstWidth + gap : 0
        let thumbnail = max(1, min(68, laneWidth - 20))
        let curveTravel = activeLane == nil ? min(28, max(0, laneWidth - thumbnail - 12)) : 14

        ZStack(alignment: .topLeading) {
            ZStack(alignment: .leading) {
                if !serviceItems.isEmpty {
                    lane(serviceItems, index: 1, thumbnail: thumbnail, curveTravel: curveTravel)
                        .frame(width: secondWidth)
                        .transition(reduceMotion ? .identity : .offset(x: -max(serviceOffset, secondWidth)))
                }
            }
            .frame(width: serviceItems.isEmpty ? 0 : secondWidth, alignment: .leading)
            .clipped()
            .offset(x: serviceOffset)
            if !localItems.isEmpty {
                lane(localItems, index: 0, thumbnail: thumbnail, curveTravel: curveTravel)
                    .frame(width: firstWidth)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(.rect)
        .allowsHitTesting(isVisible)
        .onContinuousHover { phase in
            guard isVisible else { return }
            switch phase {
            case .active(let point):
                if hasBothLanes {
                    hoveredLane = point.x < firstWidth + gap / 2 ? 0 : 1
                } else {
                    hoveredLane = !localItems.isEmpty ? 0 : serviceItems.isEmpty ? nil : 1
                }
            case .ended:
                hoveredLane = nil
            }
        }
        .animation(reduceMotion || !isVisible ? nil : .smooth(duration: 0.25), value: activeLane)
        .onChange(of: isVisible) {
            if !isVisible {
                hoveredLane = nil
                draggedLane = nil
            }
        }
        .onChange(of: serviceItems.isEmpty) { _, isEmpty in
            if isEmpty {
                if hoveredLane == 1 { hoveredLane = nil }
                if draggedLane == 1 { draggedLane = nil }
            }
        }
    }

    private func lane(_ items: [HomeShortcut], index: Int, thumbnail: CGFloat, curveTravel: CGFloat) -> some View {
        let dimmed = hasBothLanes && activeLane != nil && activeLane != index
        return HomeCarouselLane(items: items, laneIndex: index, isVisible: isVisible, playback: playback,
                                allowsAutoScroll: allowsAutoScroll,
                                isFocused: activeLane == index, thumbnail: thumbnail, curveTravel: curveTravel) { dragging in
            if dragging {
                draggedLane = index
            } else if draggedLane == index {
                draggedLane = nil
            }
        }
        .blur(radius: dimmed ? 3.8 : 0)
        .opacity(dimmed ? 0.53 : 1)
    }
}

private struct HomeCarouselLane: View {
    let items: [HomeShortcut]
    let laneIndex: Int
    let isVisible: Bool
    let playback: Playback
    let allowsAutoScroll: Bool
    let isFocused: Bool
    let thumbnail: CGFloat
    let curveTravel: CGFloat
    let onDragChange: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = ShortcutMotion()
    @State private var dragOrigin: CGFloat?
    @GestureState private var isDragging = false
    @State private var suppressClickUntil = Date.distantPast

    private var speed: CGFloat {
        guard isVisible, allowsAutoScroll, !isFocused, !items.isEmpty, playback.isPlaying else { return 0 }
        return laneIndex == 0 ? 26 : -30
    }

    var body: some View {
        let isMoving = isVisible && (motion.speed != 0 || motion.momentum != 0)
        let momentumStart = isVisible && motion.momentum != 0 ? motion.date : nil
        let frameInterval = momentumStart == nil ? 1.0 / 20 : 1.0 / 60
        GeometryReader { geometry in
            let size = geometry.size
            let width = cardWidth(in: size.width)
            Group {
                if reduceMotion {
                    ScrollView {
                        LazyVStack(spacing: 15) {
                            ForEach(items) { item in card(item, width: width) }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .scrollIndicators(.hidden)
                } else if !items.isEmpty {
                    TimelineView(.animation(minimumInterval: frameInterval, paused: !isMoving)) { context in
                        movingCards(size: size, cardWidth: width,
                                    distance: motion.position(at: max(context.date, motion.date)))
                    }
                    .simultaneousGesture(drag)
                    .background {
                        if isVisible { ShortcutScrollInput(onScroll: scroll) }
                    }
                    .accessibilityRepresentation {
                        VStack {
                            ForEach(items) { item in
                                Button(item.title, action: item.action)
                                    .accessibilityAction(named: Text("Показать треки")) { item.preview?() }
                            }
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 20))
            .contentShape(.rect(cornerRadius: 20))
            .allowsHitTesting(!items.isEmpty)
        }
        .onChange(of: speed, initial: true) { _, nextSpeed in
            guard dragOrigin == nil else { return }
            let now = Date()
            motion = ShortcutMotion(distance: motion.position(at: now), date: now, speed: nextSpeed)
        }
        .onChange(of: isVisible) { _, visible in
            if !visible { motion = ShortcutMotion(distance: motion.position(at: Date())) }
        }
        .task(id: momentumStart) {
            guard momentumStart != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            let now = Date()
            motion = ShortcutMotion(distance: motion.position(at: now), date: now, speed: speed)
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging {
                onDragChange(false)
                guard dragOrigin != nil else { return }
                let now = Date()
                motion = ShortcutMotion(distance: motion.position(at: now), date: now, speed: speed)
                dragOrigin = nil
                suppressClickUntil = now.addingTimeInterval(0.12)
            }
        }
    }

    private func cardWidth(in width: CGFloat) -> CGFloat {
        let available = width - curveTravel - 12
        return max(1, isFocused ? available - 3 : min(thumbnail, available))
    }

    private func movingCards(size: CGSize, cardWidth: CGFloat, distance: CGFloat) -> some View {
        let spacing = thumbnail + 18
        let shift = distance + (laneIndex == 0 ? spacing * 0.48 : 0)
        let inset = cardWidth / 2 + 6
        let centerX = laneIndex == 0 ? size.width - inset : inset + curveTravel
        let first = Int((-shift / spacing).rounded(.down)) - 1
        let last = first + Int((size.height / spacing).rounded(.up)) + 3
        return ZStack {
            ForEach(first...last, id: \.self) { index in
                let item = items[(index % items.count + items.count) % items.count]
                let y = CGFloat(index) * spacing + shift
                let vertical = min(1, abs(2 * y / max(1, size.height) - 1))
                let arc = sqrt(max(0, 1 - vertical * vertical))
                let x = centerX - curveTravel * (1 - arc)
                let visibility = max(0, min(1, y / 36, (size.height - y) / 36))
                card(item, width: cardWidth)
                    .scaleEffect(1 - 0.11 * (1 - arc))
                    .opacity(visibility)
                    .allowsHitTesting(visibility > 0.35)
                    .position(x: x, y: y)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(.rect)
    }

    @ViewBuilder private func card(_ item: HomeShortcut, width: CGFloat) -> some View {
        let imageSize = isFocused ? min(thumbnail, max(1, width * 0.35)) : width
        let label = HStack(spacing: isFocused ? 8 : 0) {
            HomeShortcutArtwork(item: item, size: imageSize)
            if isFocused {
                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: width, height: thumbnail, alignment: .leading)
        .contentShape(.rect(cornerRadius: 13))

        if let open = item.preview {
            label
                .gesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 8)
                    .exclusively(before: TapGesture())
                    .onEnded { result in
                        guard canActivateCard else { return }
                        switch result {
                        case .first: open()
                        case .second: item.action()
                        }
                    })
                .contextMenu {
                    Button("Воспроизвести", action: item.action)
                    Button("Показать треки", action: open)
                }
                .help("\(item.title) · Удерживайте, чтобы открыть список треков")
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { item.action() }
                .accessibilityAction(named: Text("Показать треки"), open)
        } else {
            Button {
                if canActivateCard { item.action() }
            } label: { label }
                .buttonStyle(PlayerPressStyle())
                .help(item.category.map { "\($0) · \(item.title)" } ?? item.title)
                .accessibilityLabel(item.title)
        }
    }

    private var canActivateCard: Bool { dragOrigin == nil && Date() >= suppressClickUntil }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = motion.position(at: value.time)
                    onDragChange(true)
                }
                motion = ShortcutMotion(distance: (dragOrigin ?? 0) + value.translation.height, date: value.time)
            }
            .onEnded { value in
                let throwDistance = value.predictedEndTranslation.height - value.translation.height
                motion = ShortcutMotion(distance: motion.position(at: value.time), date: value.time,
                                        speed: speed, momentum: min(210, max(-210, throwDistance)))
                dragOrigin = nil
                suppressClickUntil = value.time.addingTimeInterval(0.12)
            }
    }

    private func scroll(_ delta: CGFloat) {
        guard dragOrigin == nil else { return }
        let now = Date()
        motion = ShortcutMotion(distance: motion.position(at: now) + delta, date: now, speed: speed)
    }
}

struct HomeShortcutArtwork: View {
    let item: HomeShortcut
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint = item.hue.map {
            Color(hue: $0, saturation: 0.7, brightness: colorScheme == .dark ? 1 : 0.64)
        }
        let corner = item.circular ? size / 2 : min(13, size / 4)
        Group {
            if let moodCover = item.moodCover {
                Image(moodCover.rawValue)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.rect(cornerRadius: corner))
            } else if let artwork = item.artwork {
                ArtworkView(data: artwork, cornerRadius: corner)
            } else if let url = item.coverURL {
                ServiceArtwork(url: url, cornerRadius: corner)
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(tint ?? Color.secondary)
                    .shadow(color: tint?.opacity(0.58) ?? .clear, radius: 12)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct ShortcutMotion {
    var distance: CGFloat = 0
    var date = Date()
    var speed: CGFloat = 0
    var momentum: CGFloat = 0

    func position(at time: Date) -> CGFloat {
        let elapsed = max(0, time.timeIntervalSince(date))
        return distance + speed * elapsed + momentum * (1 - exp(-elapsed / 0.32))
    }
}

private struct ShortcutScrollInput: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollViewProbe { ScrollViewProbe() }

    func updateNSView(_ view: ScrollViewProbe, context: Context) {
        view.onScroll = onScroll
    }

    static func dismantleNSView(_ view: ScrollViewProbe, coordinator: ()) { view.stopMonitoring() }

    final class ScrollViewProbe: NSView {
        var onScroll: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window, let onScroll,
                      bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                let delta = abs(dy) >= abs(dx) ? dy : dx
                if delta != 0 { onScroll(delta * (event.hasPreciseScrollingDeltas ? 1 : 12)) }
                return nil
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

struct HomeTrackLayout {
    let width: CGFloat
    let height: CGFloat
    static let artworkSpacing: CGFloat = 14
    static let metadataHeight: CGFloat = 37
    static let timeSpacing: CGFloat = 3
    static let transportHeight: CGFloat = 36
    static let waveButtonHeight: CGFloat = 47
    static let waveButtonSpacing: CGFloat = 8

    var artworkSize: CGFloat { max(1, min(178, height * 0.34, width - 50)) }
    var waveRadius: CGFloat { artworkSize * 0.56 }
    var controlsWidth: CGFloat { min(256, max(1, width - 26)) }
    var artworkCenterLift: CGFloat {
        (Self.artworkSpacing + Self.metadataHeight + Self.timeSpacing + RailPlaceholder.height + Self.transportHeight
            + Self.waveButtonHeight + Self.waveButtonSpacing) / 2
    }
}
