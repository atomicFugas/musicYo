import SwiftUI

struct LyricsButton: View {
    let active: Bool
    var size: CGFloat = 15
    let action: () -> Void

    var body: some View {
        PlayerIcon(symbol: "quote.bubble", title: active ? "Скрыть текст песни" : "Текст песни",
                   size: size, active: active, action: action)
    }
}

struct LyricsPanel: View {
    @Environment(YandexMusic.self) private var yandex
    let playback: Playback
    var bottomClearance: CGFloat = 0
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Текст песни").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                PlayerIcon(symbol: "xmark", title: "Закрыть панель текста", action: close)
            }
            .padding(.horizontal, 16).padding(.top, 12)

            if let track = playback.current {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !track.artist.isEmpty {
                        Text(track.artist).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                let localURL = playback.localCopy?(track)?.url ?? (track.url.isFileURL ? track.url : nil)
                let yandexID = YandexMusic.waveID(track)
                let source = TrackLyrics.Source(localURL: localURL, yandexID: yandexID,
                                                accountID: yandexID == nil ? nil : yandex.account?.uid)
                TrackLyrics(source: source, bottomClearance: bottomClearance).id(source)
            } else {
                ContentUnavailableView("Нет текста", systemImage: "quote.bubble")
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .overlay(alignment: .leading) {
            Rectangle().fill(.primary.opacity(0.12)).frame(width: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Панель текста песни")
    }
}

private struct TrackLyrics: View {
    struct Source: Hashable {
        let localURL: URL?
        let yandexID: String?
        let accountID: Int64?
    }

    private enum LoadState {
        case loading, available(String), unavailable, failed(String)
    }

    @Environment(YandexMusic.self) private var yandex
    let source: Source
    let bottomClearance: CGFloat
    @State private var state = LoadState.loading

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().accessibilityLabel("Загрузка текста песни")
            case .available(let text):
                ScrollView {
                    Text(text)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .contentMargins(.bottom, bottomClearance, for: .scrollContent)
            case .unavailable:
                ContentUnavailableView("Нет текста", systemImage: "quote.bubble")
            case .failed(let message):
                ContentUnavailableView("Не удалось загрузить текст", systemImage: "quote.bubble",
                                       description: Text(message))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await load() }
    }

    private func load() async {
        do {
            if let url = source.localURL, let lyrics = await LibraryIndexer.lyrics(for: url) {
                try Task.checkCancellation()
                state = .available(lyrics)
                return
            }
            try Task.checkCancellation()
            let lyrics: String? = if let id = source.yandexID, source.accountID != nil {
                try await yandex.lyrics(for: id)
            } else {
                nil
            }
            try Task.checkCancellation()
            state = lyrics.map(LoadState.available) ?? .unavailable
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }
}
