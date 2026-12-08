import AppKit
import SwiftUI

struct PlayerWindow: View {
    private enum Destination: Hashable {
        case home, search, artists, albums, songs, favorites, playlist(UUID)

        var title: String {
            switch self {
            case .home: "Главная"
            case .search: ""
            case .artists: "Артисты"
            case .albums: "Альбомы"
            case .songs: "Песни"
            case .favorites: "Избранное"
            case .playlist: "Плейлисты"
            }
        }
    }

    private enum NameAction {
        case create(Track?)
        case rename(UUID)
    }

    let library: LibraryModel
    let playback: Playback
    let yandex: YandexMusic
    let carouselSettings: HomeCarouselSettings
    let prefersCompactPlayer: Bool
    @State private var destination: Destination = .home
    @State private var openedCollection: TrackCollection.Key?
    @State private var query = ""
    @State private var name = ""
    @State private var nameAction: NameAction?
    @State private var showNamePrompt = false
    @State private var deletePlaylist: UUID?
    @State private var showDeletePrompt = false
    @State private var libraryEditError: String?
    @State private var showEqualizer = false
    @State private var showNowPlaying = false
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var glassScrubberIsEngaged = false
    @State private var didScan = false
    @State private var inspectedTrack: Track?
    @State private var removedTrack: Track?
    @State private var removedDownload: Track?
    @State private var showAccounts = false
    @State private var showCarouselEditor = false
    @State private var yandexSearchResults: YandexMusicAPI.SearchResults?
    @State private var yandexSearchKey: String?
    @State private var yandexSearchError: String?
    @State private var searchingYandex = false
    @State private var openedRecommendation: RecommendationTracks?
    @State private var recommendationRequest: UUID?
    @State private var recommendationPlayback: Task<Void, Never>?
    @State private var albumDownloads: [Int: Int] = [:]
    @State private var windowIsVisible = false
    @State private var windowIsKey = false
    @State private var windowIsCompact = false
    @State private var regularColumns = NavigationSplitViewVisibility.automatic
    @State private var audioAnalysisID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private let collectionSpacing: CGFloat = 18
    private let collectionPadding: CGFloat = 25
    private var playerBottomClearance: CGFloat {
        windowIsCompact ? CompactPlayerLayout.bottomClearance : MusicBarLayout.bottomClearance
    }

    private var homeIsVisible: Bool { windowIsVisible && destination == .home && !showNowPlaying && !showCarouselEditor }
    private var allowsAudioVisualization: Bool {
        homeIsVisible && windowIsKey && !windowIsCompact && !prefersCompactPlayer && scenePhase == .active && !reduceMotion
            && !showEqualizer && !showAccounts && inspectedTrack == nil && openedRecommendation == nil
    }

    var body: some View {
        responsiveBrowser
        .background(PlayerWindowObserver(onMinimize: {
            showQueue = false
            showNowPlaying = false
        }, onVisibilityChange: { visible, key in
            windowIsVisible = visible
            windowIsKey = key
        }, onPlaybackKey: handlePlaybackKey))
        .onChange(of: allowsAudioVisualization, initial: true) { _, enabled in
            playback.setAudioAnalysis(enabled, for: audioAnalysisID)
        }
        .onDisappear { playback.setAudioAnalysis(false, for: audioAnalysisID) }
        .sheet(isPresented: $showEqualizer) {
            EqualizerPanel(playback: playback, close: { showEqualizer = false })
        }
        .sheet(isPresented: $showAccounts) { MusicAccounts(yandex: yandex, playback: playback) }
        .sheet(isPresented: Binding(
            get: { inspectedTrack != nil || openedRecommendation != nil },
            set: { presented in
                if !presented {
                    inspectedTrack = nil
                    openedRecommendation = nil
                }
            }
        )) {
            if let track = inspectedTrack {
                TrackDetails(original: track, library: library, playback: playback,
                             openArtist: { artist in
                                 openArtist(artist)
                                 inspectedTrack = nil
                             }, openAlbum: { album in
                                 openAlbum(album)
                                 inspectedTrack = nil
                             }, openLocalAlbum: { key in
                                 select(.albums)
                                 openedCollection = key
                                 openedRecommendation = nil
                                 inspectedTrack = nil
                             }, close: { inspectedTrack = nil })
                    .id(track.id)
            } else if let item = openedRecommendation {
                recommendationSheet(item)
            }
        }
        .alert("Удалить скачанный трек?", isPresented: Binding(
            get: { removedDownload != nil }, set: { if !$0 { removedDownload = nil } }
        ), presenting: removedDownload) { track in
            Button("Переместить в Корзину", role: .destructive) {
                do {
                    try library.trashDownload(track)
                    playback.removeFromQueue(track)
                } catch {
                    libraryEditError = error.localizedDescription
                }
                removedDownload = nil
            }
            Button("Отмена", role: .cancel) {}
        } message: { track in
            Text("Офлайн-копия «\(track.title)» будет перемещена в Корзину.")
        }
        .alert("Удалить из медиатеки?", isPresented: Binding(
            get: { removedTrack != nil }, set: { if !$0 { removedTrack = nil } }
        ), presenting: removedTrack) { track in
            Button("Удалить из медиатеки", role: .destructive) {
                library.removeFromLibrary(track)
                playback.removeFromQueue(track)
                removedTrack = nil
            }
            Button("Отмена", role: .cancel) {}
        } message: { track in
            Text("«\(track.title)» исчезнет из плеера. Файл останется на диске; трек можно вернуть в настройках.")
        }
        .onChange(of: playback.current?.id) { _, id in
            if id == nil, showNowPlaying { presentNowPlaying(false) }
        }
        .onChange(of: yandex.account?.uid) { _, id in
            recommendationPlayback?.cancel()
            if id == nil {
                recommendationRequest = nil
                openedRecommendation = nil
            }
        }
        .task(id: yandex.account?.uid) { await yandex.loadRecommendations() }
        .task(id: yandex.account?.uid) { await yandex.loadMoodWaves() }
        .task(id: yandex.account?.uid) { await yandex.loadFavorites() }
        .task(id: yandex.account?.uid) { await yandex.loadDislikes() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await yandex.loadFavorites(force: true) }
                Task { await yandex.loadDislikes() }
                Task { await yandex.loadMoodWaves() }
            }
        }
        .alert("Яндекс Музыка", isPresented: Binding(
            get: { yandex.favoriteEditError != nil }, set: { if !$0 { yandex.favoriteEditError = nil } }
        )) {
            Button("ОК") { yandex.favoriteEditError = nil }
        } message: {
            Text(yandex.favoriteEditError ?? "")
        }
        .environment(yandex)
    }

    private func presentNowPlaying(_ presented: Bool) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : PlayerMotion.selection) {
            showNowPlaying = presented
            if !presented { showQueue = false }
        }
    }

    private func openQueue() {
        guard playback.current != nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : PlayerMotion.selection) {
            showNowPlaying = true
            showQueue = true
            showLyrics = false
        }
    }

    private func toggleQueue() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : PlayerMotion.transition) {
            showQueue.toggle()
            if showQueue { showLyrics = false }
        }
    }

    private func toggleLyrics() {
        withAnimation(reduceMotion ? nil : PlayerMotion.transition) {
            showLyrics.toggle()
            if showLyrics { showQueue = false }
        }
    }

    private var responsiveBrowser: some View {
        GeometryReader { window in
            let compact = prefersCompactPlayer || window.size.width < 760 || window.size.height < 500
            browser
                .task(id: compact) {
                    // Let AppKit finish laying out the resized window before changing its sidebar.
                    await Task.yield()
                    guard !Task.isCancelled, windowIsCompact != compact else { return }
                    windowIsCompact = compact
                    if compact {
                        showNowPlaying = false
                        showQueue = false
                        showLyrics = false
                        glassScrubberIsEngaged = false
                    }
                }
        }
        .task {
            guard !didScan else { return }
            didScan = true
            playback.autoplayTracks = { [weak library] in library?.tracks ?? [] }
            playback.localCopy = { [weak library] in library?.offlineCopy(for: $0) }
            playback.resolveStream = { [weak yandex] stream, quality in
                guard let yandex else { throw YandexMusicAPI.Failure.authorization }
                return try await yandex.audioURL(for: stream, quality: quality)
            }
            library.refresh()
        }
        .alert("Название плейлиста", isPresented: $showNamePrompt) {
            TextField("Название", text: $name)
            Button("Отмена", role: .cancel) {}
            Button("Сохранить", action: saveName)
        }
        .confirmationDialog("Удалить плейлист?", isPresented: $showDeletePrompt, titleVisibility: .visible) {
            Button("Удалить плейлист", role: .destructive) {
                guard let id = deletePlaylist else { return }
                do {
                    try library.removePlaylist(id)
                    if destination == .playlist(id) { select(.home) }
                } catch {
                    libraryEditError = "Не удалось удалить плейлист."
                }
            }
        } message: {
            Text("Файлы и песни в медиатеке останутся на месте.")
        }
        .alert("Воспроизведение", isPresented: Binding(
            get: { playback.error != nil },
            set: { if !$0 { playback.error = nil } }
        )) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(playback.error ?? "")
        }
        .alert("Медиатека", isPresented: Binding(
            get: { libraryEditError != nil },
            set: { if !$0 { libraryEditError = nil } }
        )) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(libraryEditError ?? "")
        }
    }

    private var browser: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { windowIsCompact ? .detailOnly : regularColumns },
            set: { if !windowIsCompact { regularColumns = $0 } }
        )) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 255)
                .toolbar(removing: windowIsCompact ? .sidebarToggle : nil)
        } detail: {
            Group {
                if windowIsCompact {
                    GeometryReader { detail in compactBrowser(size: detail.size) }
                } else {
                    PlayerDetailMotion(expansion: showNowPlaying ? 1 : 0, queueReveal: showQueue ? 1 : 0,
                                       lyricsReveal: showLyrics ? 1 : 0, lyricsIsOpen: showLyrics) { expansion, queueReveal, lyricsReveal in
                        playerDetail(expansion: expansion, queueReveal: queueReveal, lyricsReveal: lyricsReveal)
                    }
                }
            }
            .navigationTitle(destination.title)
            .toolbar(removing: destination == .search ? .title : nil)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }

    private func compactBrowser(size: CGSize) -> some View {
        let isHome = destination == .home
        let artworkSize = isHome ? min(156, size.width * 0.30, size.height * 0.36) : 34
        let columns = max(1, Int((size.width - 2 * collectionPadding + collectionSpacing) / 160))
        let player = CompactPlayer(playback: playback, library: library, artworkSize: artworkSize,
                                   isHome: isHome, openingWave: yandex.openingWave,
                                   playLibrary: playLibrary, playWave: { playWave() },
                                   openEqualizer: { showEqualizer = true }) { track in
            trackMenu(track)
        }
        .frame(maxWidth: 540)
        .padding(.horizontal, 12)

        return VStack(spacing: 0) {
            compactNavigation
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
            if isHome {
                Spacer(minLength: 0)
                player
                Spacer(minLength: 0)
            } else {
                content(collectionColumns: columns)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(.background)
                            .frame(height: CompactPlayerLayout.bottomClearance + 24)
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.90), location: 0.30),
                                    .init(color: .black, location: 1)
                                ], startPoint: .top, endPoint: .bottom)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .overlay(alignment: .bottom) {
                        player.padding(.bottom, CompactPlayerLayout.bottomInset)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isHome {
                HomeLightField(playback: playback, allowsAnimation: false, centerX: 0.5,
                               radius: artworkSize, artworkCenterLift: artworkSize * 0.25, showsWave: false)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            } else {
                Rectangle().fill(.background)
            }
        }
    }

    private var compactNavigation: some View {
        Menu {
            Button("Главная", systemImage: "house") { select(.home) }
            Button("Поиск", systemImage: "magnifyingglass") { select(.search) }
            Divider()
            Button("Песни", systemImage: "music.note") { select(.songs) }
            Button("Избранное", systemImage: "star") { select(.favorites) }
            Button("Артисты", systemImage: "music.microphone") { select(.artists) }
            Button("Альбомы", systemImage: "square.stack") { select(.albums) }
            if !library.playlists.isEmpty {
                Divider()
                ForEach(library.playlists) { playlist in
                    Button(playlist.name, systemImage: "music.note.list") { select(.playlist(playlist.id)) }
                }
            }
            Button("Новый плейлист…", systemImage: "text.badge.plus") { askName(.create(nil)) }
        } label: {
            Label("Медиатека", systemImage: "sidebar.left")
        }
        .fixedSize()
        .accessibilityIdentifier("compact.library")
    }

    private func playerDetail(expansion: CGFloat, queueReveal: CGFloat, lyricsReveal: CGFloat) -> some View {
        GeometryReader { viewport in
            let panelWidth = min(320, viewport.size.width * 0.35)
            let lyricsWidth = panelWidth * lyricsReveal
            let mainWidth = max(0, viewport.size.width - lyricsWidth)
            let gridWidth = viewport.size.width - 2 * collectionPadding
            // Keep cards in the same rows while the lyrics panel takes up space.
            let fullColumns = Int((gridWidth + collectionSpacing) / (145 + collectionSpacing))
            let narrowColumns = Int((gridWidth - panelWidth + collectionSpacing) / (110 + collectionSpacing))
            let collectionColumns = max(1, min(fullColumns, narrowColumns))

            HStack(spacing: 0) {
                content(collectionColumns: collectionColumns)
                    .frame(width: mainWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .opacity(1 - expansion)
                    .allowsHitTesting(!showNowPlaying)
                    .accessibilityHidden(showNowPlaying)

                if showLyrics || lyricsWidth > 0 {
                    LyricsPanel(playback: playback, bottomClearance: destination == .home ? 0 : MusicBarLayout.bottomClearance,
                                close: toggleLyrics)
                        .frame(width: panelWidth)
                        .frame(width: lyricsWidth, alignment: .leading)
                        .clipped()
                        .allowsHitTesting(showLyrics)
                        .accessibilityHidden(!showLyrics)
                        .transition(.identity)
                }
            }
            .background(.background)
            .overlay(alignment: .bottom) {
                if destination != .home {
                    MusicBar(playback: playback, library: library, playLibrary: playLibrary,
                             expand: { presentNowPlaying(true) }, openEqualizer: { showEqualizer = true },
                             lyricsIsOpen: showLyrics, toggleLyrics: toggleLyrics,
                             openQueue: openQueue, scrubberIsEngaged: glassScrubberIsEngaged) { track in
                        trackMenu(track)
                    }
                    .padding(.horizontal, 16).padding(.bottom, MusicBarLayout.bottomInset)
                    .frame(maxWidth: .infinity)
                    .opacity(1 - expansion)
                    .allowsHitTesting(!showNowPlaying)
                    .accessibilityHidden(showNowPlaying)
                    .transition(.identity)
                }
            }
            .overlayPreferenceValue(PlaybackRailAnchor.self) { anchor in
                GeometryReader { geometry in
                    PlayerPresentation(playback: playback, library: library, size: geometry.size,
                                       collapsedRail: anchor.map { geometry[$0] } ?? .zero,
                                       hasCollapsedRail: anchor != nil, isExpanded: showNowPlaying,
                                       hasGlassBar: destination != .home,
                                       queueIsOpen: showQueue, lyricsIsOpen: showLyrics, expansion: expansion,
                                       queueReveal: queueReveal, lyricsWidth: lyricsWidth,
                                       close: { presentNowPlaying(false) },
                                       openEqualizer: { showEqualizer = true }, toggleQueue: toggleQueue,
                                       toggleLyrics: toggleLyrics,
                                       glassScrubberIsEngaged: $glassScrubberIsEngaged) { track in
                        trackMenu(track)
                    }
                }
            }
        }
    }

    private var sidebar: some View {
        List(selection: Binding<Destination?>(get: { destination }, set: { selection in
            if let selection { select(selection) }
        })) {
            Section {
                Label("Главная", systemImage: "house").tag(Destination.home)
                Label("Поиск", systemImage: "magnifyingglass").tag(Destination.search)
            }
            Section("Медиатека") {
                Label("Артисты", systemImage: "music.microphone").tag(Destination.artists)
                Label("Альбомы", systemImage: "square.stack").tag(Destination.albums)
                Label("Песни", systemImage: "music.note").tag(Destination.songs)
                Label("Избранное", systemImage: "star").tag(Destination.favorites)
            }
            Section("Плейлисты") {
                ForEach(library.playlists) { playlist in
                    Label {
                        Text(playlist.name)
                    } icon: {
                        if let cover = library.playlistCovers[playlist.id] {
                            ArtworkView(data: cover, cornerRadius: 4).frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "music.note.list")
                        }
                    }
                        .tag(Destination.playlist(playlist.id))
                        .dropDestination(for: String.self) { ids, _ in
                            var added = false
                            for id in ids { if library.add(id, to: playlist.id) { added = true } }
                            return added
                        }
                        .contextMenu {
                            Button("Переименовать") { askName(.rename(playlist.id), initial: playlist.name) }
                            playlistCoverActions(playlist.id)
                            Button("Удалить плейлист", role: .destructive) {
                                deletePlaylist = playlist.id
                                showDeletePrompt = true
                            }
                        }
                }
                Button { askName(.create(nil)) } label: {
                    Label("Новый плейлист…", systemImage: "text.badge.plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.sidebar)
        .transaction { $0.animation = nil }
    }

    @ViewBuilder private func content(collectionColumns: Int) -> some View {
        switch destination {
        case .home:
            HomeStage(library: library, playback: playback, yandex: yandex, isVisible: homeIsVisible,
                      allowsAudioVisualization: allowsAudioVisualization,
                      carouselSettings: carouselSettings, showCarouselEditor: $showCarouselEditor,
                      openAccounts: { showAccounts = true },
                      playLibrary: playLibrary, expand: { presentNowPlaying(true) },
                      openQueue: openQueue, openEqualizer: { showEqualizer = true },
                      lyricsIsOpen: showLyrics, toggleLyrics: toggleLyrics,
                      playWave: { playWave() }, playMoodWave: { playWave(mood: $0) }, waveForCurrent: waveForCurrent,
                      playRecommendation: playRecommendation, openRecommendation: openRecommendation,
                      playArtist: playArtist, openArtist: openArtist, playLocalShortcut: playLocalShortcut,
                      openPlaylist: { select(.playlist($0)) }, openFavorites: { select(.favorites) }) { track in
                trackMenu(track)
            }
        case .search:
            if let key = openedCollection, let artist = artists.first(where: { $0.id == key }) {
                collectionDetail(artist, isArtist: true)
            } else {
                searchPage
            }
        case .songs:
            trackPage(tracks: library.tracks + yandex.savedTracks.filter { library.offlineCopy(for: $0) == nil })
        case .favorites:
            favoritesPage
        case .artists:
            collectionPage(artists: true, columnCount: collectionColumns)
        case .albums:
            collectionPage(artists: false, columnCount: collectionColumns)
        case .playlist(let id):
            if let playlist = library.playlists.first(where: { $0.id == id }) {
                playlistPage(playlist)
            }
        }
    }

    private func playLibrary() {
        recommendationPlayback?.cancel()
        playback.start(library.tracks, shuffled: true)
    }

    private func playLocalShortcut(_ tracks: [Track], shuffled: Bool) {
        recommendationPlayback?.cancel()
        playback.start(tracks, shuffled: shuffled)
    }

    private func playWave(mood: YandexMusicAPI.MoodWave? = nil) {
        recommendationPlayback?.cancel()
        guard yandex.account != nil else { showAccounts = true; return }
        Task {
            do { try await yandex.playWave(using: playback, mood: mood) }
            catch { playback.error = error.localizedDescription }
        }
    }

    private func waveForCurrent(_ track: Track) {
        recommendationPlayback?.cancel()
        Task {
            do {
                let seed = try await yandex.waveSource(for: track)
                guard playback.current?.id == track.id,
                      let continuation = yandex.trackWave(seed, initial: [track]) else { return }
                playback.continueWithWave(after: track, continuation: continuation)
            } catch {
                playback.error = error.localizedDescription
            }
        }
    }

    private func playRecommendation(_ recommendation: YandexMusicAPI.Recommendation) {
        playRemoteCollection { try await yandex.tracks(in: recommendation) }
    }

    private func playArtist(_ artist: YandexMusicAPI.SearchArtist) {
        playRemoteCollection { try await yandex.tracks(for: artist) }
    }

    private func playRemoteCollection(_ load: @escaping () async throws -> [Track]) {
        recommendationPlayback?.cancel()
        let current = playback.current?.id
        recommendationPlayback = Task {
            do {
                let tracks = try await load()
                guard !Task.isCancelled, playback.current?.id == current else { return }
                playback.start(availableTracks(tracks), shuffled: false)
            } catch {
                if !Task.isCancelled { playback.error = error.localizedDescription }
            }
        }
    }

    private func openRecommendation(_ recommendation: YandexMusicAPI.Recommendation) {
        openRemoteCollection(title: recommendation.title) { try await yandex.tracks(in: recommendation) }
    }

    private func openArtist(_ artist: YandexMusicAPI.SearchArtist) {
        openRemoteCollection(title: artist.name, artist: artist, wave: true) { try await yandex.tracks(for: artist) }
    }

    private func playSearchWave(artist: YandexMusicAPI.SearchArtist) {
        playSearchWave(seed: "artist:\(artist.id)")
    }

    private func playSearchWave(playlist: YandexMusicAPI.Recommendation) {
        let id = playlist.playlistUuid?.uuidString.lowercased() ?? playlist.id
        playSearchWave(seed: "playlist:\(id)", playlistFallback: playlist)
    }

    private func playSearchWave(seed: String, playlistFallback: YandexMusicAPI.Recommendation? = nil) {
        recommendationPlayback?.cancel()
        guard yandex.account != nil else { showAccounts = true; return }
        let current = playback.current?.id
        recommendationPlayback = Task {
            do {
                let wave = try await yandex.loadWave(seed: seed)
                guard !Task.isCancelled, playback.current?.id == current else { return }
                playback.start(availableTracks(wave.tracks), shuffled: false, continuation: wave.continuation)
            } catch {
                guard !Task.isCancelled, playback.current?.id == current else { return }
                guard let playlistFallback else { playback.error = error.localizedDescription; return }
                do {
                    let tracks = availableTracks(try await yandex.tracks(in: playlistFallback))
                    guard !Task.isCancelled, playback.current?.id == current else { return }
                    let continuation = tracks.last.flatMap { YandexMusic.waveID($0) }
                        .flatMap { yandex.trackWave($0, initial: tracks) }
                    playback.start(tracks, shuffled: false, continuation: continuation)
                } catch {
                    if !Task.isCancelled { playback.error = error.localizedDescription }
                }
            }
        }
    }

    private func openAlbum(_ album: YandexMusicAPI.AccountAlbum) {
        openRemoteCollection(title: album.title, album: album, wave: true) { try await yandex.tracks(in: album) }
    }

    private func openRemoteCollection(title: String, album: YandexMusicAPI.AccountAlbum? = nil,
                                      artist: YandexMusicAPI.SearchArtist? = nil, wave: Bool = false,
                                      load: @escaping () async throws -> [Track]) {
        let request = UUID()
        recommendationRequest = request
        openedRecommendation = RecommendationTracks(title: title, album: album, artist: artist, wave: wave)
        Task {
            do {
                let tracks = try await load()
                guard recommendationRequest == request, openedRecommendation != nil else { return }
                openedRecommendation?.tracks = tracks
            } catch {
                guard recommendationRequest == request, openedRecommendation != nil else { return }
                openedRecommendation?.error = error.localizedDescription
            }
        }
    }

    private struct RecommendationTracks: Identifiable {
        let id = UUID()
        let title: String
        let album: YandexMusicAPI.AccountAlbum?
        let artist: YandexMusicAPI.SearchArtist?
        let wave: Bool
        var tracks: [Track]?
        var error: String?
    }

    private func recommendationSheet(_ item: RecommendationTracks) -> some View {
        let current = item
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                if let artist = current.artist {
                    Group {
                        if let cover = artist.coverURL { ServiceArtwork(url: cover, cornerRadius: 24) }
                        else { ArtworkView(data: nil, cornerRadius: 24, placeholderSymbol: "music.microphone") }
                    }
                    .frame(width: 48, height: 48)
                }
                Text(current.title).font(.title2.weight(.semibold))
                Spacer()
                if let artist = current.artist {
                    artistPlaybackMenu(artist, tracks: availableTracks(current.tracks ?? []))
                } else if let tracks = current.tracks {
                    if let album = current.album { albumDownloadButton(album: album, tracks: tracks) }
                    playButton(availableTracks(tracks), wave: current.wave)
                }
                Button("Готово") { openedRecommendation = nil }.keyboardShortcut(.cancelAction)
            }
            if let error = current.error {
                ContentUnavailableView("Не удалось открыть подборку", systemImage: "exclamationmark.circle",
                                       description: Text(error))
            } else if let tracks = current.tracks {
                let playable = availableTracks(tracks)
                ScrollView {
                    LazyVStack {
                        ForEach(playable) { trackRow($0, source: playable, shuffled: false, wave: current.wave) }
                    }
                }
            } else {
                ProgressView("Загружаем подборку…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(width: 590, height: 470)
    }

    @ViewBuilder private func albumDownloadButton(album: YandexMusicAPI.AccountAlbum, tracks: [Track]) -> some View {
        let missing = tracks.filter { library.offlineCopy(for: $0) == nil }
        if let progress = albumDownloads[album.id] {
            ProgressView(value: Double(progress), total: Double(tracks.count))
                .frame(width: 85)
                .accessibilityLabel("Скачивание альбома")
        } else if missing.isEmpty {
            Label("Скачано", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        } else {
            Button("Скачать альбом", systemImage: "arrow.down.circle") {
                albumDownloads[album.id] = tracks.count - missing.count
                Task {
                    defer { albumDownloads[album.id] = nil }
                    var failures = 0
                    var firstFailure: String?
                    for track in missing {
                        guard yandex.account != nil else { break }
                        do { try await yandex.download(track, into: library) }
                        catch {
                            failures += 1
                            if firstFailure == nil { firstFailure = error.localizedDescription }
                        }
                        albumDownloads[album.id, default: 0] += 1
                    }
                    if let firstFailure {
                        libraryEditError = "Не скачано треков: \(failures). \(firstFailure)"
                    }
                }
            }
        }
    }

    private func availableTracks(_ tracks: [Track]) -> [Track] {
        tracks.map { library.offlineCopy(for: $0) ?? $0 }
    }

    private func handlePlaybackKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty else {
            return false
        }
        if event.charactersIgnoringModifiers == " ", playback.current != nil || !library.tracks.isEmpty {
            if !event.isARepeat { playback.playOrPauseLibrary(library.tracks) }
            return true
        }
        if event.specialKey == .rightArrow, playback.current != nil, playback.hasNext {
            if !event.isARepeat { playback.next() }
            return true
        }
        if event.specialKey == .leftArrow, playback.current != nil {
            if !event.isARepeat { playback.previous() }
            return true
        }
        return false
    }

    private func select(_ selection: Destination) {
        guard destination != selection else { return }
        var transaction = Transaction(animation: nil)
        // Home and the other sections have separate collapsed scrubber anchors.
        transaction.disablesAnimations = destination == .home || selection == .home
        withTransaction(transaction) {
            openedCollection = nil
            showQueue = false
            showNowPlaying = false
            destination = selection
        }
    }

    private var artists: [TrackCollection] { TrackCollection.group(library.tracks, byArtist: true) }

    private var searchPage: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Плейлист, артист или трек", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Поиск музыки")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .help("Очистить поиск")
                    .accessibilityLabel("Очистить поиск")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))

            ScrollView {
                if term.isEmpty {
                    recentSearches
                } else {
                    searchResults(for: term)
                }
            }
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .contentMargins(.bottom, playerBottomClearance, for: .scrollContent)
        }
        .padding(.horizontal, collectionPadding)
        .padding(.top, 14)
        .task(id: searchKey(for: term)) { await runYandexSearch(term) }
    }

    private func searchKey(for term: String) -> String? {
        guard !term.isEmpty, let account = yandex.account else { return nil }
        return "\(account.uid):\(term)"
    }

    private func runYandexSearch(_ term: String) async {
        guard !Task.isCancelled else { return }
        let key = searchKey(for: term)
        yandexSearchKey = key
        yandexSearchResults = nil
        yandexSearchError = nil
        searchingYandex = key != nil
        guard searchingYandex else { return }
        defer { if !Task.isCancelled { searchingYandex = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let results = try await yandex.searchAll(term)
            try Task.checkCancellation()
            yandexSearchResults = results
        } catch {
            if !Task.isCancelled { yandexSearchError = error.localizedDescription }
        }
    }

    private var recentSearches: some View {
        let artistsByName = Dictionary(uniqueKeysWithValues: artists.map { ($0.id.artist, $0) })
        let playlistsByID = Dictionary(uniqueKeysWithValues: library.playlists.map { ($0.id, $0) })
        let visibleHistory = library.searchHistory.filter { selection in
            switch selection {
            case .track(let id): library.byID[id] != nil
            case .artist(let name): artistsByName[name] != nil
            case .playlist(let id): playlistsByID[id] != nil
            case .yandexTrack, .yandexArtist, .yandexPlaylist: true
            }
        }
        return LazyVStack(alignment: .leading, spacing: 3) {
            listHeading("Недавнее")
                .padding(.bottom, 7)
            if visibleHistory.isEmpty {
                Text("Здесь появятся последние пять треков, артистов и плейлистов, выбранных в поиске.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(visibleHistory) { selection in
                switch selection {
                case .track(let id):
                    if let track = library.byID[id] {
                        trackRow(track, source: library.tracks, shuffled: true, searchSelection: selection)
                    }
                case .artist(let name):
                    if let artist = artistsByName[name] {
                        searchArtistRow(artist, recent: true)
                    }
                case .playlist(let id):
                    if let playlist = playlistsByID[id] {
                        searchLocalPlaylistRow(playlist, recent: true)
                    }
                case .yandexTrack(let track):
                    let playable = library.offlineCopy(for: track) ?? track
                    trackRow(playable, source: [playable], shuffled: false, searchSelection: selection)
                case .yandexArtist(let artist):
                    searchYandexArtistRow(artist, recent: true)
                case .yandexPlaylist(let playlist):
                    searchYandexPlaylistRow(playlist, recent: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func searchResults(for term: String) -> some View {
        let playlists = library.playlists.filter { $0.name.localizedStandardContains(term) }
        let matchingArtists = artists.filter { $0.id.artist.localizedStandardContains(term) }
        let matchingTracks = library.tracks.filter { $0.matches(term) }
        let localIDs = Set(matchingTracks.map(\.id))
        let key = searchKey(for: term)
        let online = key != nil && key == yandexSearchKey ? yandexSearchResults : nil
        let onlineTracks = online?.tracks ?? []
        let onlineByPlayableID = Dictionary(onlineTracks.map { track in
            ((library.offlineCopy(for: track) ?? track).id, track)
        }, uniquingKeysWith: { first, _ in first })
        let remoteMatches = onlineTracks.filter { !localIDs.contains((library.offlineCopy(for: $0) ?? $0).id) }
        let remoteQueue = availableTracks(remoteMatches)
        let loading = key != nil && (key != yandexSearchKey || searchingYandex)
        let error = key != nil && key == yandexSearchKey ? yandexSearchError : nil

        return LazyVStack(alignment: .leading, spacing: 16) {
            if !playlists.isEmpty || online?.playlists.isEmpty == false {
                searchGroup("Плейлисты") {
                    ForEach(playlists) { searchLocalPlaylistRow($0) }
                    ForEach(online?.playlists ?? []) { searchYandexPlaylistRow($0) }
                }
            }
            if !matchingArtists.isEmpty || online?.artists.isEmpty == false {
                searchGroup("Артисты") {
                    ForEach(matchingArtists) { searchArtistRow($0) }
                    ForEach(online?.artists ?? []) { searchYandexArtistRow($0) }
                }
            }
            if !matchingTracks.isEmpty || !remoteMatches.isEmpty {
                searchGroup("Треки") {
                    ForEach(matchingTracks) { track in
                        trackRow(track, source: library.tracks, shuffled: true,
                                 searchSelection: onlineByPlayableID[track.id].map(SearchSelection.yandexTrack) ?? .track(track.id))
                    }
                    ForEach(remoteMatches) { track in
                        trackRow(library.offlineCopy(for: track) ?? track, source: remoteQueue, shuffled: false,
                                 searchSelection: .yandexTrack(track))
                    }
                }
            }
            if loading {
                ProgressView("Ищем в Яндекс Музыке…").controlSize(.small)
            } else if let error {
                Text("Яндекс Музыка: \(error)").foregroundStyle(.secondary)
            } else if playlists.isEmpty, matchingArtists.isEmpty, matchingTracks.isEmpty, online?.isEmpty != false {
                Text("Ничего не найдено").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func searchGroup<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        LazyVStack(alignment: .leading, spacing: 3) {
            listHeading(title).padding(.bottom, 7)
            rows()
        }
    }

    private func searchArtistRow(_ artist: TrackCollection, recent: Bool = false) -> some View {
        searchCollectionRow(title: artist.title, source: "Артист · Медиатека", artwork: artistArtwork(artist),
                            symbol: "music.microphone", rounded: true,
                            actionSymbol: recent ? "play.fill" : "chevron.right") {
            library.rememberSearchSelection(.artist(artist.id.artist))
            if recent { playLocalShortcut(artist.tracks, shuffled: false) }
            else { openedCollection = artist.id }
        }
        .contextMenu {
            if recent {
                Button("Открыть артиста") {
                    library.rememberSearchSelection(.artist(artist.id.artist))
                    openedCollection = artist.id
                }
            }
        }
    }

    private func searchLocalPlaylistRow(_ playlist: Playlist, recent: Bool = false) -> some View {
        searchCollectionRow(title: playlist.name, source: "Плейлист · Медиатека", artwork: library.playlistCovers[playlist.id],
                            symbol: "music.note.list", actionSymbol: recent ? "play.fill" : "chevron.right") {
            library.rememberSearchSelection(.playlist(playlist.id))
            let tracks = playlist.trackIDs.compactMap { library.byID[$0] }
            if recent, !tracks.isEmpty {
                playLocalShortcut(tracks, shuffled: false)
            } else {
                select(.playlist(playlist.id))
            }
        }
        .contextMenu {
            if recent {
                Button("Открыть плейлист") {
                    library.rememberSearchSelection(.playlist(playlist.id))
                    select(.playlist(playlist.id))
                }
            }
        }
    }

    private func searchYandexPlaylistRow(_ playlist: YandexMusicAPI.Recommendation, recent: Bool = false) -> some View {
        searchCollectionRow(title: playlist.title, source: recent ? "Волна по плейлисту" : MusicService.yandex.name,
                            cover: playlist.coverURL, symbol: "music.note.list",
                            actionSymbol: recent ? "waveform" : "chevron.right") {
            library.rememberSearchSelection(.yandexPlaylist(playlist))
            if recent { playSearchWave(playlist: playlist) }
            else { openRecommendation(playlist) }
        }
        .contextMenu {
            if recent {
                Button("Открыть плейлист") {
                    library.rememberSearchSelection(.yandexPlaylist(playlist))
                    if yandex.account != nil { openRecommendation(playlist) }
                    else { showAccounts = true }
                }
            }
            Button("Волна по плейлисту", systemImage: "waveform") {
                library.rememberSearchSelection(.yandexPlaylist(playlist))
                playSearchWave(playlist: playlist)
            }
        }
    }

    private func searchYandexArtistRow(_ artist: YandexMusicAPI.SearchArtist, recent: Bool = false) -> some View {
        searchCollectionRow(title: artist.name, source: recent ? "Волна по артисту" : MusicService.yandex.name,
                            cover: artist.coverURL, symbol: "music.microphone", rounded: true,
                            actionSymbol: recent ? "waveform" : "chevron.right") {
            library.rememberSearchSelection(.yandexArtist(artist))
            if recent { playSearchWave(artist: artist) }
            else { openArtist(artist) }
        }
        .contextMenu {
            if recent {
                Button("Открыть артиста") {
                    library.rememberSearchSelection(.yandexArtist(artist))
                    if yandex.account != nil { openArtist(artist) }
                    else { showAccounts = true }
                }
            }
            Button("Волна по артисту", systemImage: "waveform") {
                library.rememberSearchSelection(.yandexArtist(artist))
                playSearchWave(artist: artist)
            }
        }
    }

    private func searchCollectionRow(title: String, source: String, artwork: Data? = nil, cover: URL? = nil,
                                     symbol: String, rounded: Bool = false, actionSymbol: String = "chevron.right",
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let cover { ServiceArtwork(url: cover, cornerRadius: rounded ? 23 : 8) }
                    else { ArtworkView(data: artwork, cornerRadius: rounded ? 23 : 8, placeholderSymbol: symbol) }
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(source).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: actionSymbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 9)
            .contentShape(.rect)
        }
        .buttonStyle(PlayerPressStyle())
    }

    private func trackPage(tracks: [Track]) -> some View {
        trackList(tracks) {
            HStack {
                Text(trackCount(tracks)).foregroundStyle(.secondary)
                Spacer()
                playButton(tracks)
            }
        } empty: {
            emptyLibrary
        }
    }

    private var favoritesPage: some View {
        let tracks = yandex.favoriteTracks(in: library)
        return trackList(tracks, wave: false) {
            collectionHeader(title: "Любимые треки", details: trackCount(tracks),
                             artwork: nil, symbol: "star.fill", tint: .orange, artworkSize: 78, tracks: tracks) {
                if yandex.account != nil {
                    HStack(spacing: 8) {
                        Button("Обновить избранное из Яндекс Музыки", systemImage: "arrow.clockwise") {
                            Task { await yandex.loadFavorites(force: true) }
                        }
                        .labelStyle(.iconOnly)
                        .disabled(yandex.loadingFavorites)
                        if yandex.loadingFavorites {
                            ProgressView().controlSize(.small).accessibilityLabel("Загружаем избранное из Яндекса")
                        } else if let error = yandex.favoritesError {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                        } else if let count = yandex.accountFavoriteCount {
                            Text("Отметок в Яндекс Музыке: \(count)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } empty: {
            Text(library.loading ? "Читаем папку музыки…" : "Нажмите звёздочку в плеере или добавьте трек через его меню.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: yandex.account?.uid) { await yandex.loadFavorites(force: true) }
    }

    private func playlistPage(_ playlist: Playlist) -> some View {
        let tracks = playlist.trackIDs.compactMap { library.byID[$0] }
        let cover = library.playlistCovers[playlist.id]
        return trackList(tracks, playlist: playlist.id) {
            collectionHeader(title: playlist.name, details: trackCount(tracks),
                             artwork: cover ?? tracks.first(where: { $0.artwork != nil })?.artwork,
                             symbol: "music.note.list", tint: .accentColor, tracks: tracks) {
                Menu {
                    playlistCoverActions(playlist.id)
                    Button("Переименовать") { askName(.rename(playlist.id), initial: playlist.name) }
                } label: {
                    Label(cover == nil ? "Добавить обложку" : "Изменить обложку", systemImage: "photo")
                }
                .menuStyle(.borderlessButton)
            }
        } empty: {
            Text("Добавьте песню из медиатеки через её меню.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trackList<Header: View, Empty: View>(_ tracks: [Track], playlist: UUID? = nil, wave: Bool = true,
                                                     @ViewBuilder header: () -> Header,
                                                     @ViewBuilder empty: () -> Empty) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                header()
                if tracks.isEmpty {
                    empty()
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(tracks) { track in
                            trackRow(track, source: tracks, shuffled: false, playlist: playlist, wave: wave)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, collectionPadding)
            .padding(.vertical, 14)
        }
        .contentMargins(.bottom, playerBottomClearance, for: .scrollContent)
    }

    @ViewBuilder private func collectionPage(artists isArtist: Bool, columnCount: Int) -> some View {
        let collections = isArtist ? artists : TrackCollection.group(library.tracks, byArtist: false)
        let columns = Array(repeating: GridItem(.flexible(), spacing: collectionSpacing), count: columnCount)
        if let key = openedCollection, let collection = collections.first(where: { $0.id == key }) {
            collectionDetail(collection, isArtist: isArtist)
        } else {
            ScrollView {
                if !isArtist, yandex.account != nil {
                    yandexAlbums(columns: columns)
                }
                if collections.isEmpty, isArtist || yandex.account == nil { emptyLibrary }
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(collections) { collection in
                        Button { openedCollection = collection.id } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                ArtworkView(data: isArtist ? artistArtwork(collection) : library.albumArtwork(for: collection.tracks),
                                            cornerRadius: isArtist ? 1000 : 14,
                                            placeholderSymbol: isArtist ? "music.microphone" : "music.note")
                                    .aspectRatio(1, contentMode: .fit)
                                Text(collection.title).font(.headline).lineLimit(1)
                                Text(collection.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(PlayerPressStyle())
                        .help(collection.title)
                    }
                }
                .padding(.horizontal, collectionPadding)
                .padding(.vertical, 14)
            }
            .contentMargins(.bottom, playerBottomClearance, for: .scrollContent)
            .task(id: isArtist ? nil : yandex.account?.uid) {
                if !isArtist { await yandex.loadAlbums() }
            }
        }
    }

    private func yandexAlbums(columns: [GridItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                listHeading("Альбомы из Яндекс Музыки")
                Spacer()
                Button("Обновить", systemImage: "arrow.clockwise") { Task { await yandex.loadAlbums() } }
                    .labelStyle(.iconOnly)
                    .disabled(yandex.loadingAlbums)
            }
            if yandex.loadingAlbums, yandex.albums.isEmpty {
                ProgressView("Загружаем альбомы…").controlSize(.small)
            } else if let error = yandex.albumsError {
                Text(error).foregroundStyle(.secondary)
            } else if yandex.albums.isEmpty {
                Text("В аккаунте пока нет понравившихся альбомов.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(yandex.albums) { album in
                    Button { openAlbum(album) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Group {
                                if let cover = album.coverURL { ServiceArtwork(url: cover, cornerRadius: 14) }
                                else { ArtworkView(data: nil, cornerRadius: 14) }
                            }
                            .aspectRatio(1, contentMode: .fit)
                            Text(album.title).font(.headline).lineLimit(1)
                            Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PlayerPressStyle())
                }
            }
        }
        .padding(.horizontal, collectionPadding)
        .padding(.vertical, 14)
    }

    private func collectionDetail(_ collection: TrackCollection, isArtist: Bool) -> some View {
        let tracks = collection.tracks
        let albumCount = Set(tracks.map(\.album).filter { !$0.isEmpty }).count
        let context = isArtist ? (albumCount > 0 ? "Альбомов: \(albumCount)" : "") : collection.id.artist
        let details = [context, trackCount(tracks)].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            RoundSectionButton(symbol: "chevron.left", title: "Вернуться в раздел", size: 33) {
                openedCollection = nil
            }
            .padding(.leading, collectionPadding)
            .padding(.top, 10)

            trackList(tracks) {
                collectionHeader(title: collection.title, details: details,
                                 artwork: isArtist ? artistArtwork(collection) : library.albumArtwork(for: collection.tracks),
                                 symbol: isArtist ? "music.microphone" : "music.note",
                                 circularArtwork: isArtist, tracks: tracks) {
                    if isArtist, !collection.id.artist.isEmpty {
                        artistArtworkMenu(collection.id.artist)
                    }
                }
            } empty: {
                emptyLibrary
            }
        }
    }

    private func artistArtwork(_ collection: TrackCollection) -> Data? {
        library.customArtwork(for: .artist(collection.id.artist)) ?? collection.artwork
    }

    private func artistArtworkMenu(_ artist: String) -> some View {
        let target = ArtworkTarget.artist(artist)
        return Menu {
            Button("Выбрать изображение…", systemImage: "photo") {
                if let url = LibraryModel.pickImage(title: "Фото артиста") { setArtistArtwork(target, url: url) }
            }
            if library.customArtwork(for: target) != nil {
                Button("Убрать фото", systemImage: "xmark.circle") { setArtistArtwork(target, url: nil) }
            }
        } label: {
            Label("Фото артиста", systemImage: "person.crop.circle")
        }
        .menuStyle(.borderlessButton)
    }

    private func setArtistArtwork(_ target: ArtworkTarget, url: URL?) {
        do {
            try library.setArtwork(for: target, from: url)
            playback.updateArtwork(from: library.byID)
        } catch {
            libraryEditError = "Не удалось изменить фото артиста."
        }
    }

    private func collectionHeader(title: String, details: String, artwork: Data?, symbol: String,
                                  tint: Color? = nil, circularArtwork: Bool = false,
                                  artworkSize: CGFloat = 116, tracks: [Track]) -> some View {
        collectionHeader(title: title, details: details, artwork: artwork, symbol: symbol, tint: tint,
                         circularArtwork: circularArtwork, artworkSize: artworkSize, tracks: tracks) { EmptyView() }
    }

    private func collectionHeader<Actions: View>(title: String, details: String, artwork: Data?, symbol: String,
                                                 tint: Color? = nil, circularArtwork: Bool = false,
                                                 artworkSize: CGFloat = 116, tracks: [Track],
                                                 @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ArtworkView(data: artwork, cornerRadius: circularArtwork ? artworkSize / 2 : 15, placeholderTint: tint,
                        placeholderSize: 34, placeholderSymbol: symbol)
                .frame(width: artworkSize, height: artworkSize)

            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.system(size: 29, weight: .bold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                actions()
            }
            .frame(maxWidth: .infinity, minHeight: artworkSize, alignment: .leading)
            .layoutPriority(1)

            if !tracks.isEmpty { playButton(tracks) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trackCount(_ tracks: [Track]) -> String { "Треков: \(tracks.count)" }

    private func listHeading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func artistPlaybackMenu(_ artist: YandexMusicAPI.SearchArtist, tracks: [Track]) -> some View {
        Menu {
            Button("Играть", systemImage: "play.fill") { playCollection(tracks) }
                .disabled(tracks.isEmpty)
            Button("Волна по артисту", systemImage: "waveform") { playSearchWave(artist: artist) }
        } label: {
            RoundSectionIcon(symbol: "play.fill", size: 36, prominent: true)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Воспроизведение")
        .accessibilityLabel("Воспроизведение")
    }

    private func playButton(_ tracks: [Track], wave: Bool = false) -> some View {
        RoundSectionButton(symbol: "play.fill", title: "Играть", size: 42, prominent: true) {
            playCollection(tracks, wave: wave)
        }
        .disabled(tracks.isEmpty)
    }

    private func playCollection(_ tracks: [Track], wave: Bool = false) {
        recommendationPlayback?.cancel()
        let seed = wave ? tracks.last.flatMap { YandexMusic.waveID($0) } : nil
        playback.start(tracks, shuffled: false,
                       continuation: seed.flatMap { yandex.trackWave($0, initial: tracks) })
    }

    private func trackRow(_ track: Track, source: [Track], shuffled: Bool,
                          playlist: UUID? = nil, searchSelection: SearchSelection? = nil, wave: Bool = true) -> some View {
        TrackRow(track: track, library: library, active: playback.current?.id == track.id,
                 playing: playback.current?.id == track.id && playback.isPlaying) {
            if searchSelection != nil, track.stream?.service == .yandex, yandex.account == nil {
                showAccounts = true
                return
            }
            recommendationPlayback?.cancel()
            let seed = wave && playlist == nil ? track.stream?.trackID : nil
            let continuation = seed.flatMap { yandex.trackWave($0, initial: [track]) }
            let queue = continuation == nil ? source : [track]
            if playback.start(queue, at: track, shuffled: shuffled, continuation: continuation), let searchSelection {
                library.rememberSearchSelection(searchSelection)
            }
        } menu: {
            trackMenu(track, searchSelection: searchSelection)
            if let playlist {
                Button("Переместить выше") { move(track.id, by: -1, in: playlist) }
                Button("Переместить ниже") { move(track.id, by: 1, in: playlist) }
                Button("Убрать из плейлиста", role: .destructive) {
                    library.edit(playlist) { $0.trackIDs.removeAll { $0 == track.id } }
                }
            }
        }
        .draggable(track.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let playlist, let id = ids.first, id != track.id else { return false }
            reorder(id, before: track.id, in: playlist)
            return true
        }
    }

    @ViewBuilder private func trackMenu(_ track: Track, searchSelection: SearchSelection? = nil) -> some View {
        Button("Воспроизвести далее", systemImage: "text.insert", action: { playback.playNext(track) })
        FavoriteButton(track: track, library: library, inMenu: true)
        Button("Сведения", systemImage: "info.circle") {
            if let searchSelection { library.rememberSearchSelection(searchSelection) }
            inspectedTrack = track
        }
        if let url = YandexMusic.shareURL(for: track) {
            Button("Скопировать ссылку Яндекс Музыки", systemImage: "link") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(url.absoluteString, forType: .string)
            }
        }
        if yandex.account != nil, let id = YandexMusic.waveID(track) {
            let disliked = yandex.dislikedIDs.contains(id)
            Button(disliked ? "Снова рекомендовать" : "Не рекомендовать",
                   systemImage: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
                Task {
                    do { try await yandex.setDisliked(id, disliked: !disliked) }
                    catch { yandex.favoriteEditError = error.localizedDescription }
                }
            }
            .disabled(yandex.updatingFavorites.contains(id))
        }
        if let stream = track.stream {
            if stream.service == .yandex {
                Button("Волна по треку", systemImage: "waveform") {
                    if playback.current?.id == track.id { waveForCurrent(track) }
                    else { playback.start([track], shuffled: false,
                                          continuation: yandex.trackWave(stream.trackID, initial: [track])) }
                }
                let saved = yandex.savedTracks.contains { $0.id == track.id }
                Button(saved ? "Убрать из песен" : "Добавить в песни", systemImage: saved ? "minus" : "plus") {
                    yandex.toggleSaved(track)
                }
                if let local = library.offlineCopy(for: track) {
                    Button("Удалить скачанный файл…", systemImage: "trash", role: .destructive) { removedDownload = local }
                } else if yandex.downloading.contains(track.id) {
                    Button("Скачивается…") {}.disabled(true)
                } else {
                    Button("Скачать для офлайна", systemImage: "arrow.down.circle") {
                        Task {
                            do { try await yandex.download(track, into: library) }
                            catch { libraryEditError = error.localizedDescription }
                        }
                    }
                }
                Link("Открыть в Яндекс Музыке", destination: track.url)
            }
        } else {
            localTrackMenu(track)
        }
    }

    @ViewBuilder private func localTrackMenu(_ track: Track) -> some View {
        Menu("Добавить в плейлист") {
            Button("Новый плейлист…") { askName(.create(track)) }
            if !library.playlists.isEmpty { Divider() }
            ForEach(library.playlists) { target in
                Button(target.name) { _ = library.add(track.id, to: target.id) }
                    .disabled(target.trackIDs.contains(track.id))
            }
        }
        Divider()
        Button("Скопировать", systemImage: "document.on.document") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([track.url as NSURL])
        }
        Button("Показать в Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([track.url])
        }
        Divider()
        if OfflineTracks.owns(track.url) {
            Button("Удалить скачанный файл…", systemImage: "trash", role: .destructive) { removedDownload = track }
        } else {
            Button("Удалить из медиатеки", systemImage: "trash", role: .destructive) { removedTrack = track }
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 10) {
            if library.loading {
                ProgressView()
                Text("Читаем папку музыки…")
            } else {
                ContentUnavailableView(
                    library.error ?? "Здесь пока нет музыки", systemImage: "music.note.list",
                    description: Text("Добавьте аудиофайлы в «\(library.folder.lastPathComponent)» или выберите другую папку.")
                )
                Button("Выбрать папку…", action: library.pickFolder).buttonStyle(.glass)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 15)
    }

    @ViewBuilder private func playlistCoverActions(_ id: UUID) -> some View {
        Button("Выбрать изображение…", systemImage: "photo") { choosePlaylistCover(id) }
        if library.playlistCovers[id] != nil {
            Button("Убрать обложку", systemImage: "xmark.circle") {
                do {
                    try library.removePlaylistCover(id)
                } catch {
                    libraryEditError = "Не удалось убрать обложку."
                }
            }
        }
    }

    private func choosePlaylistCover(_ id: UUID) {
        guard let url = LibraryModel.pickImage(title: "Обложка плейлиста") else { return }
        do {
            try library.setPlaylistCover(id, from: url)
        } catch {
            libraryEditError = "Не удалось загрузить изображение."
        }
    }

    private func askName(_ action: NameAction, initial: String = "") {
        nameAction = action
        name = initial
        showNamePrompt = true
    }

    private func saveName() {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch nameAction {
        case .create(let track):
            if let id = library.addPlaylist(value, track: track) { select(.playlist(id)) }
        case .rename(let id):
            library.edit(id) { $0.name = value }
        case nil: break
        }
    }

    private func move(_ trackID: String, by offset: Int, in playlist: UUID) {
        library.edit(playlist) {
            guard let source = $0.trackIDs.firstIndex(of: trackID),
                  $0.trackIDs.indices.contains(source + offset) else { return }
            $0.trackIDs.swapAt(source, source + offset)
        }
    }

    private func reorder(_ trackID: String, before targetID: String, in playlist: UUID) {
        library.edit(playlist) {
            guard let index = $0.trackIDs.firstIndex(of: trackID), $0.trackIDs.contains(targetID) else { return }
            $0.trackIDs.remove(at: index)
            if let target = $0.trackIDs.firstIndex(of: targetID) { $0.trackIDs.insert(trackID, at: target) }
        }
    }
}

struct TrackCollection: Identifiable {
    struct Key: Codable, Hashable {
        let artist: String
        let album: String
    }

    let id: Key
    let title: String
    let subtitle: String
    let tracks: [Track]
    var artwork: Data? { tracks.first(where: { $0.artwork != nil })?.artwork }

    static func group(_ tracks: [Track], byArtist: Bool) -> [TrackCollection] {
        let grouped = Dictionary(grouping: tracks) {
            Key(artist: $0.artist, album: byArtist ? "" : $0.album)
        }
        return grouped.map { key, tracks in
            let title = byArtist ? key.artist : key.album
            let metadata = byArtist || key.artist.isEmpty ? "Треков: \(tracks.count)" : key.artist
            return TrackCollection(
                id: key, title: title.isEmpty ? (byArtist ? "Неизвестный артист" : "Без альбома") : title,
                subtitle: metadata, tracks: byArtist ? tracks : tracks.sorted {
                    ($0.disc, $0.number, $0.title) < ($1.disc, $1.number, $1.title)
                }
            )
        }.sorted {
            let result = $0.title.localizedStandardCompare($1.title)
            return result == .orderedSame ? $0.subtitle < $1.subtitle : result == .orderedAscending
        }
    }
}

private struct PlayerWindowObserver: NSViewRepresentable {
    let onMinimize: () -> Void
    let onVisibilityChange: (Bool, Bool) -> Void
    let onPlaybackKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onMinimize = onMinimize
        view.onVisibilityChange = onVisibilityChange
        view.onPlaybackKey = onPlaybackKey
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.stopMonitoringKeys()
        view.stopObservingWindow()
        view.onVisibilityChange = nil
    }

    final class ObserverView: NSView {
        var onMinimize: (() -> Void)?
        var onVisibilityChange: ((Bool, Bool) -> Void)?
        var onPlaybackKey: ((NSEvent) -> Bool)?
        private var keyMonitor: Any?
        private var isMiniaturizing = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stopMonitoringKeys()
            stopObservingWindow()
            isMiniaturizing = false
            if let newWindow {
                newWindow.titlebarSeparatorStyle = .none
                let center = NotificationCenter.default
                center.addObserver(self, selector: #selector(willMinimize),
                                   name: NSWindow.willMiniaturizeNotification, object: newWindow)
                center.addObserver(self, selector: #selector(didRestore),
                                   name: NSWindow.didDeminiaturizeNotification, object: newWindow)
                for event in [NSWindow.didChangeOcclusionStateNotification,
                              NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                    center.addObserver(self, selector: #selector(windowStateChanged), name: event, object: newWindow)
                }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in self?.reportVisibility() }
            guard window != nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = event.window, window === self.window,
                      window.attachedSheet == nil,
                      !(window.firstResponder is NSText),
                      !(window.firstResponder is NSSlider) else { return event }
                return self.onPlaybackKey?(event) == true ? nil : event
            }
        }

        func stopMonitoringKeys() {
            guard let keyMonitor else { return }
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }

        func stopObservingWindow() {
            NotificationCenter.default.removeObserver(self, name: nil, object: window)
        }

        @objc private func willMinimize(_ notification: Notification) {
            isMiniaturizing = true
            reportVisibility()
            onMinimize?()
        }

        @objc private func didRestore(_ notification: Notification) {
            isMiniaturizing = false
            reportVisibility()
        }

        @objc private func windowStateChanged(_ notification: Notification) {
            reportVisibility()
        }

        private func reportVisibility() {
            let visible = window.map {
                !isMiniaturizing && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
            } ?? false
            onVisibilityChange?(visible, window?.isKeyWindow == true)
        }
    }
}


private struct PlayerDetailMotion<Content: View>: View, Animatable {
    nonisolated var expansion: CGFloat
    nonisolated var queueReveal: CGFloat
    nonisolated var lyricsReveal: CGFloat
    let lyricsIsOpen: Bool
    @ViewBuilder let content: (CGFloat, CGFloat, CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(expansion, AnimatablePair(queueReveal, lyricsReveal)) }
        set { (expansion, queueReveal, lyricsReveal) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    var body: some View {
        let reveal = min(1, max(0, lyricsReveal))
        content(expansion, queueReveal, reveal)
            .transaction { transaction in
                // The sidebar and player already receive the same interpolated width.
                // Apply derived layout and scrubber changes in this frame.
                if reveal != (lyricsIsOpen ? 1 : 0) { transaction.animation = nil }
            }
    }
}
