import AppKit
import CoreAudio
import SwiftUI

enum MusicBarLayout {
    static let height: CGFloat = 59
    static let bottomInset: CGFloat = 16
    static let bottomClearance: CGFloat = height + bottomInset + 8
}

enum CompactPlayerLayout {
    static let barHeight: CGFloat = 112
    static let bottomInset: CGFloat = 10
    static let bottomClearance: CGFloat = barHeight + bottomInset + 8
}

struct CompactPlayer<Actions: View>: View {
    let playback: Playback
    let library: LibraryModel
    let artworkSize: CGFloat
    let isHome: Bool
    let openingWave: Bool
    let playLibrary: () -> Void
    let playWave: () -> Void
    let openEqualizer: () -> Void
    @ViewBuilder let trackActions: (Track) -> Actions
    @State private var showsQueue = false
    @State private var showsLyrics = false

    var body: some View {
        Group {
            if isHome {
                VStack(spacing: 10) {
                    trackInfo.padding(.horizontal, 8)
                    controls.padding(8)
                }
            } else {
                VStack(spacing: 4) {
                    trackInfo
                    controls
                }
                .padding(.horizontal, 8)
                .frame(height: CompactPlayerLayout.barHeight)
                .background(.background, in: .rect(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.primary.opacity(0.10))
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Компактный плеер")
        .accessibilityIdentifier("compact.player")
    }

    private var trackInfo: some View {
        HStack(spacing: isHome ? 16 : 9) {
            TrackArtwork(track: playback.current, cornerRadius: isHome ? 12 : 6)
                .frame(width: artworkSize, height: artworkSize)
            NowPlayingTrackInfo(track: playback.current, compact: !isHome)
                .frame(maxWidth: .infinity, alignment: .leading)
            PlaybackQualityMenu(playback: playback)
            if let track = playback.current {
                if isHome { FavoriteButton(track: track, library: library) }
                TrackActionsMenu { trackActions(track) }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            TrackScrubber(playback: playback, expansion: 0, countersOnHover: false,
                          glassScrubberIsEngaged: .constant(false))

            HStack(spacing: 4) {
                HStack(spacing: 3) {
                    if isHome {
                        PlayerIcon(symbol: "waveform", title: "Моя волна", action: playWave)
                            .disabled(openingWave)
                        playbackOptions
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TransportControls(playback: playback, playLibrary: playLibrary, inMusicBar: isHome && artworkSize > 104)
                    .disabled(playback.current == nil && library.tracks.isEmpty)
                    .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 3) {
                    PlayerIcon(symbol: "list.bullet", title: "Открыть очередь", active: showsQueue) {
                        showsQueue.toggle()
                    }
                    .disabled(playback.current == nil)
                    .popover(isPresented: $showsQueue, arrowEdge: .top) {
                        QueuePanel(playback: playback, library: library)
                            .frame(width: 290, height: 310)
                    }
                    VolumeButton(playback: playback)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var playbackOptions: some View {
        Menu {
            Button("Текст песни", systemImage: "quote.bubble") { showsLyrics = true }
                .disabled(playback.current == nil)
            Button("Эквалайзер", systemImage: "slider.vertical.3", action: openEqualizer)
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(width: 25, height: 29)
                .accessibilityLabel("Настройки воспроизведения")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .popover(isPresented: $showsLyrics, arrowEdge: .top) {
            LyricsPanel(playback: playback, bottomClearance: 0, close: { showsLyrics = false })
                .frame(width: 290, height: 335)
        }
    }
}

struct MusicBar<Actions: View>: View {
    let playback: Playback
    let library: LibraryModel
    let playLibrary: () -> Void
    let expand: () -> Void
    let openEqualizer: () -> Void
    let lyricsIsOpen: Bool
    let toggleLyrics: () -> Void
    let openQueue: () -> Void
    let scrubberIsEngaged: Bool
    @ViewBuilder let trackActions: (Track) -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            TransportControls(playback: playback, playLibrary: playLibrary, inMusicBar: true)
                .fixedSize()
            HStack(spacing: 5) {
                trackInfo
                if let track = playback.current {
                    FavoriteButton(track: track, library: library, size: 16)
                }
            }
            .blur(radius: scrubberIsEngaged && !reduceMotion ? 3 : 0)
            .opacity(scrubberIsEngaged ? 0.32 : 1)
            .animation(reduceMotion ? nil : PlayerMotion.feedback, value: scrubberIsEngaged)
            .frame(maxWidth: 460, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) {
                RailPlaceholder().padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 3) {
                if let track = playback.current { TrackActionsMenu(iconSize: 16) { trackActions(track) } }
                LyricsButton(active: lyricsIsOpen, size: 17, action: toggleLyrics)
                PlayerIcon(symbol: "list.bullet", title: "Открыть очередь", size: 17, action: openQueue)
                    .disabled(playback.current == nil)
                PlayerIcon(symbol: "slider.vertical.3", title: "Эквалайзер", size: 17,
                           active: playback.equalizerEnabled, action: openEqualizer)
                PlaybackQualityMenu(playback: playback)
                AudioOutputButton(size: 17)
                VolumeButton(playback: playback)
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 880)
        .frame(height: MusicBarLayout.height)
        .glassEffect(.clear, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Панель воспроизведения")
    }

    private var trackInfo: some View {
        Button(action: expand) {
            HStack(spacing: 9) {
                TrackArtwork(track: playback.current, cornerRadius: 8)
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playback.current?.title ?? "Ничего не играет")
                        .font(.headline).lineLimit(1)
                    if let artist = playback.current?.artist, !artist.isEmpty {
                        Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PlayerPressStyle())
        .help("Открыть «Сейчас играет»")
        .accessibilityHint("Открывает крупную обложку и управление воспроизведением")
        .accessibilityIdentifier("nowPlaying.expand")
        .disabled(playback.current == nil)
        .frame(height: 39, alignment: .top)
        .padding(.top, 5)
    }
}

struct RailPlaceholder: View {
    nonisolated static let height = TrackScrubber.height

    var body: some View {
        Color.clear
            .frame(height: Self.height)
            .anchorPreference(key: PlaybackRailAnchor.self, value: .bounds) { $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PlaybackRailAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct PlayerPresentation<Actions: View>: View, Animatable {
    let playback: Playback
    let library: LibraryModel
    let size: CGSize
    nonisolated var collapsedRail: CGRect
    let hasCollapsedRail: Bool
    let isExpanded: Bool
    let hasGlassBar: Bool
    let queueIsOpen: Bool
    let lyricsIsOpen: Bool
    let expansion: CGFloat
    let queueReveal: CGFloat
    let lyricsWidth: CGFloat
    let close: () -> Void
    let openEqualizer: () -> Void
    let toggleQueue: () -> Void
    let toggleLyrics: () -> Void
    @Binding var glassScrubberIsEngaged: Bool
    @ViewBuilder let trackActions: (Track) -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    typealias RailPosition = AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>
    nonisolated var animatableData: RailPosition {
        get {
            AnimatablePair(collapsedRail.midX, AnimatablePair(collapsedRail.minY, collapsedRail.width))
        }
        set {
            let width = newValue.second.second
            collapsedRail = CGRect(x: newValue.first - width / 2, y: newValue.second.first,
                                   width: width, height: TrackScrubber.height)
        }
    }

    var body: some View {
        let playerWidth = max(0, size.width - lyricsWidth)
        let queueWidth = min(360, playerWidth * 0.46)
        let layout = NowPlayingLayout(size: CGSize(width: playerWidth, height: size.height),
                                      reservedWidth: queueWidth * queueReveal)
        let target = layout.rail
        let origin = hasCollapsedRail ? collapsedRail : target
        let stageWidth = max(1, mix(origin.width, target.width))
        let railCenter = mix(origin.midX, target.midX)
        let railTop = mix(origin.minY, target.minY)

        ZStack(alignment: .topLeading) {
            nowPlayingControls
                .padding(.horizontal, 20).padding(.top, 14)
                .frame(width: playerWidth)
                .opacity(expansion)
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)

            if isExpanded && (queueIsOpen || queueReveal > 0) {
                QueuePanel(playback: playback, library: library)
                    .frame(width: queueWidth, height: max(0, size.height - 78))
                    .offset(x: playerWidth - queueWidth, y: 64)
                    .opacity(queueReveal)
                    .allowsHitTesting(queueIsOpen)
                    .accessibilityHidden(!queueIsOpen)
            }

            NowPlayingStage(playback: playback, library: library, layout: layout, expansion: expansion,
                            isExpanded: isExpanded,
                            countersOnHover: hasGlassBar && !isExpanded,
                            lyricsIsOpen: lyricsIsOpen, toggleLyrics: toggleLyrics,
                            glassScrubberIsEngaged: $glassScrubberIsEngaged,
                            trackActions: trackActions)
                .frame(width: stageWidth, height: layout.contentHeight)
                .offset(x: railCenter - stageWidth / 2, y: railTop - layout.scrubberTop)
                .opacity(!hasCollapsedRail && !isExpanded ? 0 : 1)
                .allowsHitTesting(hasCollapsedRail || isExpanded)
                .accessibilityHidden(!hasCollapsedRail && !isExpanded)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    private var nowPlayingControls: some View {
        HStack(spacing: 8) {
            PlayerIcon(symbol: "list.bullet", title: queueIsOpen ? "Закрыть очередь" : "На очереди",
                       active: queueIsOpen, action: toggleQueue)
            PlayerIcon(symbol: "slider.vertical.3", title: "Эквалайзер", active: playback.equalizerEnabled,
                       action: openEqualizer)
            PlaybackQualityMenu(playback: playback)
            AudioOutputButton()
            VolumeButton(playback: playback, arrowEdge: .bottom)
            Spacer()
            PlayerChevron(symbol: "chevron.down", title: "Свернуть «Сейчас играет»", action: close)
                .keyboardShortcut(.cancelAction)
        }
    }

    private func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        guard !reduceMotion else { return isExpanded ? end : start }
        return start + (end - start) * expansion
    }
}

private struct NowPlayingLayout {
    let size: CGSize
    let reservedWidth: CGFloat

    private var playerWidth: CGFloat { size.width - reservedWidth }
    private var trackLayout: HomeTrackLayout { HomeTrackLayout(width: playerWidth, height: size.height) }
    var artworkSize: CGFloat { trackLayout.artworkSize }
    var scrubberTop: CGFloat {
        artworkSize + HomeTrackLayout.artworkSpacing + HomeTrackLayout.metadataHeight + HomeTrackLayout.timeSpacing
    }
    var contentHeight: CGFloat { scrubberTop + TrackScrubber.height + HomeTrackLayout.transportHeight }
    var rail: CGRect {
        let width = trackLayout.controlsWidth
        return CGRect(x: (playerWidth - width) / 2,
                      y: (size.height - contentHeight) / 2 + scrubberTop,
                      width: width, height: TrackScrubber.height)
    }
}

private struct NowPlayingStage<Actions: View>: View {
    let playback: Playback
    let library: LibraryModel
    let layout: NowPlayingLayout
    let expansion: CGFloat
    let isExpanded: Bool
    let countersOnHover: Bool
    let lyricsIsOpen: Bool
    let toggleLyrics: () -> Void
    @Binding var glassScrubberIsEngaged: Bool
    @ViewBuilder let trackActions: (Track) -> Actions

    var body: some View {
        // The rail is in the same stack as the artwork and transport throughout the transition.
        VStack(spacing: 0) {
            VStack(spacing: HomeTrackLayout.artworkSpacing) {
                TrackArtwork(track: playback.current, cornerRadius: 13,
                            placeholderSize: layout.artworkSize * 0.33)
                    .frame(width: layout.artworkSize, height: layout.artworkSize)
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
                metadata
                    .frame(height: HomeTrackLayout.metadataHeight)
            }
            .padding(.bottom, HomeTrackLayout.timeSpacing)
            .opacity(expansion)
            .allowsHitTesting(isExpanded)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isExpanded)

            TrackScrubber(playback: playback, expansion: expansion, countersOnHover: countersOnHover,
                          glassScrubberIsEngaged: $glassScrubberIsEngaged)

            TransportControls(playback: playback, playLibrary: {}, fillsWidth: true,
                              inMusicBar: layout.rail.width >= 160)
                .frame(height: HomeTrackLayout.transportHeight)
                .opacity(expansion)
                .allowsHitTesting(isExpanded)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!isExpanded)
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            NowPlayingTrackInfo(track: playback.current, compact: true)
            Spacer(minLength: 6)
            if let track = playback.current {
                LyricsButton(active: lyricsIsOpen, action: toggleLyrics)
                FavoriteButton(track: track, library: library)
                TrackActionsMenu { trackActions(track) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct NowPlayingTrackInfo: View {
    let track: Track?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track?.title ?? "Ничего не играет")
                .font(compact ? .headline : .title2.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
            if let subtitle = track?.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(compact ? .caption : .callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct PlayerChevron: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(.circle)
        }
        .buttonStyle(PlayerPressStyle())
        .glassEffect(.regular.interactive(), in: .circle)
        .help(title)
        .accessibilityLabel(title)
    }
}

struct TransportControls: View {
    let playback: Playback
    var large = false
    let playLibrary: () -> Void
    var singlePlayButton = false
    var fillsWidth = false
    var inMusicBar = false

    var body: some View {
        HStack(spacing: large ? 10 : 3) {
            if !singlePlayButton {
                PlayerIcon(symbol: "shuffle", title: playback.shuffle ? "Выключить перемешивание" : "Включить перемешивание",
                           size: large ? 16 : inMusicBar ? 14 : 12, active: playback.shuffle, action: playback.toggleShuffle)
                    .disabled(playback.current == nil)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
                PlayerIcon(symbol: "backward.fill", title: "Предыдущий трек", size: large ? 22 : inMusicBar ? 17 : 14,
                           action: playback.previous)
                    .disabled(playback.current == nil)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
            }

            PlayerIcon(symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                       title: playback.isPlaying ? "Пауза" : "Играть",
                       size: large ? 27 : inMusicBar ? 23 : 19) {
                if playback.current == nil { playLibrary() } else { playback.togglePlayback() }
            }
            .scaleEffect(singlePlayButton ? 2.35 : 1)
            .padding(singlePlayButton ? 31 : 0)
            .accessibilityIdentifier(singlePlayButton ? "home.start" : "player.playPause")
            .frame(maxWidth: fillsWidth ? .infinity : nil)

            if !singlePlayButton {
                PlayerIcon(symbol: "forward.fill", title: "Следующий трек", size: large ? 22 : inMusicBar ? 17 : 14,
                           action: playback.next)
                    .disabled(!playback.hasNext)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
                PlayerIcon(symbol: playback.repeatMode.symbol, title: playback.repeatMode.label,
                           size: large ? 16 : inMusicBar ? 14 : 12,
                           active: playback.repeatMode != .off, action: playback.cycleRepeat)
                    .disabled(playback.current == nil)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
            }
        }
    }
}

struct PlayerIcon: View {
    let symbol: String
    let title: String
    var size: CGFloat = 15
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .symbolEffect(.bounce, options: .nonRepeating, value: !reduceMotion && active)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(Color.primary)
                .opacity(enabled ? 1 : 0.35)
                .frame(width: max(26, size + 12), height: max(29, size + 12))
                .background(Color.primary.opacity(active ? 0.13 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
                .animation(reduceMotion ? nil : PlayerMotion.feedback, value: active)
                .animation(reduceMotion ? nil : PlayerMotion.feedback, value: symbol)
        }
        .buttonStyle(PlayerPressStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

struct PlaybackQualityMenu: View {
    let playback: Playback

    var body: some View {
        Menu {
            Picker("Качество Яндекс Музыки", selection: Binding(
                get: { playback.yandexQuality },
                set: { playback.setYandexQuality($0) }
            )) {
                ForEach(YandexPlaybackQuality.allCases, id: \.self) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "waveform.path")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 27, height: 29)
                .accessibilityLabel("Качество Яндекс Музыки")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Качество Яндекс Музыки · \(playback.yandexQuality.title)")
        .accessibilityValue(playback.yandexQuality.title)
        .accessibilityIdentifier("player.quality")
    }
}

struct FavoriteButton: View {
    let track: Track
    let library: LibraryModel
    var size: CGFloat = 13
    var inMenu = false
    @Environment(YandexMusic.self) private var yandex

    var body: some View {
        let remoteID = yandex.account == nil ? nil : YandexMusic.waveID(track)
        let local = library.offlineCopy(for: track) ?? track
        if remoteID != nil || local.url.isFileURL {
            let isFavorite = library.favorites.contains(local.id) || remoteID.map(yandex.isFavorite) == true
            let title = isFavorite ? "Убрать из избранного" : "Добавить в избранное"
            let busy = remoteID.map { yandex.updatingFavorites.contains($0) } == true
            Group {
                if inMenu {
                    Button(title, systemImage: isFavorite ? "star.slash" : "star") {
                        toggle(liked: !isFavorite, synced: remoteID != nil, local: local)
                    }
                } else {
                    PlayerIcon(symbol: isFavorite ? "star.fill" : "star", title: title,
                               size: size, active: isFavorite) {
                        toggle(liked: !isFavorite, synced: remoteID != nil, local: local)
                    }
                }
            }
            .disabled(busy)
        }
    }

    private func toggle(liked: Bool, synced: Bool, local: Track) {
        guard synced else { library.toggleFavorite(local); return }
        Task {
            do {
                if try await yandex.setFavorite(track, liked: liked), !liked,
                   local.url.isFileURL, library.favorites.contains(local.id) {
                    library.toggleFavorite(local)
                }
            } catch {
                yandex.favoriteEditError = "Не удалось \(liked ? "добавить" : "убрать") «\(track.title)». \(error.localizedDescription)"
            }
        }
    }
}

private struct QueuePanel: View {
    let playback: Playback
    let library: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Очередь").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                PlayerIcon(symbol: "infinity", title: playback.autoplay ? "Выключить автоплей" : "Включить автоплей",
                           active: playback.autoplay) { playback.autoplay.toggle() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(playback.queuedTracks) { track in
                        row(track)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Очередь воспроизведения")
    }

    private func row(_ track: Track) -> some View {
        let current = playback.current?.id == track.id
        var artworkTrack = track
        artworkTrack.artwork = (current ? playback.current?.artwork : nil)
            ?? library.byID[track.id]?.artwork ?? library.offlineCopy(for: track)?.artwork ?? track.artwork
        return HStack(spacing: 9) {
            Button { playback.playFromQueue(track) } label: {
                HStack(spacing: 10) {
                    TrackArtwork(track: artworkTrack, cornerRadius: 7)
                        .frame(width: 36, height: 36)
                        .overlay {
                            if current {
                                RoundedRectangle(cornerRadius: 7).fill(.black.opacity(0.23))
                                PlayingMeter(isPlaying: playback.isPlaying).foregroundStyle(.white)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.callout.weight(.semibold)).lineLimit(1)
                        if !track.artist.isEmpty {
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("queue.track")
            FavoriteButton(track: track, library: library)
            Text(clockLabel(track.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 36, alignment: .trailing)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Color.primary.opacity(current ? 0.10 : 0), in: .rect(cornerRadius: 9))
    }
}

private struct AudioOutputButton: View {
    var size: CGFloat = 15
    @State private var isPresented = false

    var body: some View {
        PlayerIcon(symbol: "airplay.audio", title: "Выбрать аудиовыход", size: size, active: isPresented) {
            isPresented.toggle()
        }
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            AudioOutputPicker { isPresented = false }
        }
    }
}

private struct AudioOutputPicker: View {
    private struct Output: Identifiable {
        let device: AudioHardwareDevice
        let name: String
        var id: AudioObjectID { device.id }
    }

    let dismiss: () -> Void
    @State private var outputs: [Output] = []
    @State private var selectedID: AudioObjectID?
    @State private var message: String?
    private let hardware = AudioHardwareSystem.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Аудиовыход macOS")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            ForEach(outputs) { output in
                Button { select(output) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .frame(width: 14)
                            .opacity(output.id == selectedID ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(output.name)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(output.id == selectedID ? .isSelected : [])
            }

            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            Button("Настройки звука…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
                   NSWorkspace.shared.open(url) {
                    dismiss()
                } else {
                    message = "Не удалось открыть настройки звука."
                }
            }
        }
        .padding(14)
        .frame(width: 270)
        .onAppear(perform: reload)
    }

    private func reload() {
        selectedID = (try? hardware.defaultOutputDevice)?.id
        do {
            outputs = try hardware.devices.compactMap { device in
                guard device.id == selectedID || (try? device.canBeDefaultOutputDevice) == true,
                      let name = try? device.name else { return nil }
                return Output(device: device, name: name)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            message = outputs.isEmpty ? "Нет доступных устройств." : nil
        } catch {
            outputs = []
            message = "Не удалось получить список устройств."
        }
    }

    private func select(_ output: Output) {
        do {
            if (try hardware.defaultOutputDevice)?.id != output.id {
                try hardware.setDefaultOutputDevice(output.device)
            }
            dismiss()
        } catch {
            reload()
            message = "Не удалось выбрать «\(output.name)»."
        }
    }
}

struct VolumeButton: View {
    let playback: Playback
    var arrowEdge: Edge = .top
    @State private var isPresented = false

    var body: some View {
        PlayerIcon(symbol: "speaker.wave.2", title: "Громкость", size: 17, active: isPresented) {
            isPresented.toggle()
        }
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            VolumeControl(playback: playback, sliderWidth: 146)
                .padding(16)
        }
    }
}

struct VolumeControl: View {
    @Bindable var playback: Playback
    var sliderWidth: CGFloat = 100

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "speaker.wave.2").foregroundStyle(.secondary).accessibilityHidden(true)
            VolumeSlider(value: $playback.volume)
                .frame(width: sliderWidth)
                .frame(height: 23)
        }
        .fixedSize()
    }
}

private struct VolumeSlider: NSViewRepresentable {
    @Binding var value: Float

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(frame: .zero)
        slider.cell = VolumeSliderCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.floatValue = value
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changeVolume(_:))
        slider.isContinuous = true
        slider.setAccessibilityLabel("Громкость")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        slider.floatValue = value
    }

    @MainActor final class Coordinator: NSObject {
        var value: Binding<Float>

        init(value: Binding<Float>) { self.value = value }

        @objc func changeVolume(_ slider: NSSlider) {
            value.wrappedValue = slider.floatValue
        }
    }

    private final class VolumeSliderCell: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) {
            let bar = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
            NSColor.labelColor.withAlphaComponent(0.28).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()

            let width = min(bar.width, max(0, knobRect(flipped: flipped).midX - bar.minX))
            guard doubleValue > minValue, width > 0 else { return }
            NSColor.controlAccentColor.setFill()
            let fill = NSRect(x: bar.minX, y: bar.minY, width: width, height: bar.height)
            NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
        }

        override func drawKnob(_ rect: NSRect) {
            let diameter: CGFloat = 12
            let knob = NSRect(x: rect.midX - diameter / 2, y: rect.midY - diameter / 2,
                              width: diameter, height: diameter)
            NSColor.labelColor.setFill()
            NSBezierPath(ovalIn: knob).fill()
        }
    }
}

private struct TrackScrubber: View {
    nonisolated static let height: CGFloat = 26

    let playback: Playback
    let expansion: CGFloat
    let countersOnHover: Bool
    @Binding var glassScrubberIsEngaged: Bool
    @GestureState private var pressing = false
    @State private var preview: Double?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isEngaged: Bool { (hovering || pressing) && playback.current != nil }
    private var showsGlassCounters: Bool { countersOnHover && isEngaged }

    var body: some View {
        let position = preview ?? playback.elapsed
        let countersVisible = playback.current != nil && (!countersOnHover || isEngaged)
        VStack(spacing: 0) {
            HStack {
                counter(position)
                Spacer(minLength: 4)
                counter(playback.duration)
            }
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.primary.opacity(countersOnHover ? 1 : 0.76))
            .padding(.horizontal, countersOnHover ? 8 : 3)
            .frame(height: 12)
            .offset(y: countersOnHover ? 2 : 0)
            .opacity(countersVisible ? 1 : 0)
            .animation(reduceMotion ? nil : PlayerMotion.feedback, value: countersVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            rail(at: position)
        }
        .frame(height: Self.height)
        .onChange(of: showsGlassCounters, initial: true) { _, visible in
            glassScrubberIsEngaged = visible
        }
        .onChange(of: pressing) { _, value in
            if !value { preview = nil }
        }
        .onChange(of: playback.current?.id) { preview = nil }
    }

    private func counter(_ time: Double) -> some View {
        let seconds = time.isFinite ? max(0, time.rounded(.down)) : 0
        return Text(clockLabel(seconds))
            .contentTransition(reduceMotion ? .identity : .numericText(value: seconds))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: seconds)
    }

    private func rail(at position: Double) -> some View {
        GeometryReader { geometry in
            let travel = SliderTravel(length: geometry.size.width, inset: 3)
            let fraction = playback.duration > 0 ? min(1, max(0, position / playback.duration)) : 0
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size)
                let capsule = Capsule().path(in: bounds)
                let fill = CGRect(x: 0, y: 0, width: size.width * fraction, height: size.height)
                context.fill(capsule, with: .color(.primary.opacity(isEngaged ? 0.29 : 0.16)))
                var clipped = context
                clipped.clip(to: capsule)
                clipped.fill(Path(fill), with: .color(.primary.opacity(isEngaged ? 0.94 : 0.72)))
            }
            .frame(height: pressing ? 5 : isEngaged ? 4 : 1.5 + 0.75 * expansion)
            .animation(reduceMotion ? nil : PlayerMotion.feedback, value: pressing)
            .animation(reduceMotion ? nil : PlayerMotion.feedback, value: isEngaged)
                .padding(.horizontal, travel.inset)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, state, _ in state = true }
                    .onChanged { drag in
                        // Restore hover emphasis on the next entry, even if the mouse is released over the rail.
                        hovering = false
                        preview = playback.duration * travel.fraction(at: drag.location.x)
                    }
                    .onEnded { drag in
                        guard preview != nil else { return }
                        playback.seek(playback.duration * travel.fraction(at: drag.location.x))
                        preview = nil
                    })
        }
        .allowsHitTesting(playback.current != nil)
        .onHover { hovering = $0 && !pressing }
        .accessibilityLabel("Позиция воспроизведения")
        .accessibilityIdentifier("nowPlaying.scrubber")
        .accessibilityValue(clockLabel(position))
        .accessibilityHidden(playback.current == nil)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: playback.seek(min(playback.duration, position + 5))
            case .decrement: playback.seek(max(0, position - 5))
            @unknown default: break
            }
        }
    }
}
