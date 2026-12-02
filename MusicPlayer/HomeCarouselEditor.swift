import Observation
import SwiftUI

@MainActor
@Observable
final class HomeCarouselSettings {
    struct YandexSelection: Codable {
        var hidden: Set<HomeShortcut.ID> = []
        var artists: [YandexMusicAPI.SearchArtist] = []
        var playlists: [YandexMusicAPI.Recommendation] = []
    }

    private static let localKey = "homeCarousel.hiddenLocal"
    private static let yandexKey = "homeCarousel.yandexAccounts"

    private(set) var hiddenLocal = HomeCarouselSettings.load(Set<HomeShortcut.ID>.self, key: localKey) ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(hiddenLocal), forKey: Self.localKey) }
    }
    private var accounts = HomeCarouselSettings.load([Int64: YandexSelection].self, key: yandexKey) ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: Self.yandexKey) }
    }

    func toggleLocal(_ id: HomeShortcut.ID) {
        if hiddenLocal.contains(id) { hiddenLocal.remove(id) }
        else { hiddenLocal.insert(id) }
    }

    func yandexSelection(for uid: Int64) -> YandexSelection { accounts[uid] ?? YandexSelection() }

    func editYandex(for uid: Int64, _ edit: (inout YandexSelection) -> Void) {
        edit(&accounts[uid, default: YandexSelection()])
    }

    private static func load<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

struct HomeCarouselEditor: View {
    private enum Carousel: String, CaseIterable {
        case local = "Медиатека"
        case yandex = "Яндекс Музыка"
    }

    let settings: HomeCarouselSettings
    let yandex: YandexMusic
    let localItems: [HomeShortcut]
    let automaticItems: [HomeShortcut]
    let libraryLoading: Bool
    let openAccounts: () -> Void
    let close: () -> Void
    @State private var carousel = Carousel.local
    @State private var localQuery = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Редактор каруселей").font(.title2.weight(.semibold))
                Spacer()
                Button("Готово", action: close).keyboardShortcut(.cancelAction)
            }
            Picker("Карусель", selection: $carousel) {
                ForEach(Carousel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch carousel {
            case .local:
                localCatalog
            case .yandex:
                if let uid = yandex.account?.uid {
                    YandexCarouselCatalog(uid: uid, yandex: yandex, settings: settings, automaticItems: automaticItems)
                        .id(uid)
                } else {
                    ContentUnavailableView {
                        Label("Подключите Яндекс Музыку", systemImage: "music.note")
                    } actions: {
                        Button("Подключить аккаунт…", action: openAccounts)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 600, height: 475)
    }

    private var localCatalog: some View {
        let term = localQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = localItems.filter { term.isEmpty || $0.title.localizedStandardContains(term) }
        let groups = Dictionary(grouping: matches, by: \.category)
        return VStack(spacing: 12) {
            TextField("Поиск по медиатеке", text: $localQuery)
                .textFieldStyle(.roundedBorder)
            if matches.isEmpty {
                if libraryLoading {
                    ProgressView("Читаем папку музыки…").frame(maxHeight: .infinity)
                } else {
                    ContentUnavailableView(term.isEmpty ? "В медиатеке пока нет музыки" : "Ничего не найдено",
                                           systemImage: term.isEmpty ? "music.note" : "magnifyingglass")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        localGroup("Избранное", items: groups[nil])
                        localGroup("Артисты", items: groups["Артист"])
                        localGroup("Плейлисты", items: groups["Плейлист"])
                        localGroup("Альбомы", items: groups["Альбом"])
                        localGroup("Жанры", items: groups["Жанр"])
                    }
                    .padding(.trailing, 8)
                }
                .defaultScrollAnchor(.top, for: .sizeChanges)
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private func localGroup(_ title: String, items: [HomeShortcut]?) -> some View {
        if let items {
            CarouselEditorGroup(title: title) {
                ForEach(items) { item in
                    CarouselEditorRow(title: item.title, included: !settings.hiddenLocal.contains(item.id),
                                      toggle: { settings.toggleLocal(item.id) }) {
                        HomeShortcutArtwork(item: item, size: 34)
                    }
                }
            }
        }
    }
}

private struct YandexCarouselCatalog: View {
    private enum Section: String, CaseIterable {
        case artists = "Артисты"
        case playlists = "Плейлисты"
        case recommendations = "Подборки"
        case automatic = "Случайные карточки"

        var canSearch: Bool { self == .artists || self == .playlists }
    }

    private struct Catalog<Item> {
        var items: [Item] = []
        var loading = true
        var error: String?
    }

    let uid: Int64
    let yandex: YandexMusic
    let settings: HomeCarouselSettings
    let automaticItems: [HomeShortcut]
    @State private var section = Section.artists
    @State private var query = ""
    @State private var artists = Catalog<YandexMusicAPI.SearchArtist>()
    @State private var playlists = Catalog<YandexMusicAPI.Recommendation>()
    @State private var likedPlaylists = Catalog<YandexMusicAPI.Recommendation>()
    @State private var catalogRequest = UUID()
    @State private var searchRequest = UUID()
    @State private var searchResults: YandexMusicAPI.SearchResults?
    @State private var searchKey: String?
    @State private var searchError: String?
    @State private var searching = false

    private var term: String {
        section.canSearch ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Раздел Яндекс Музыки", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if section.canSearch {
                TextField("Поиск артистов и плейлистов в Яндекс Музыке", text: $query)
                    .textFieldStyle(.roundedBorder)
                if !term.isEmpty {
                    if searchKey != term || searching {
                        ProgressView("Ищем в Яндекс Музыке…").controlSize(.small)
                    } else if let searchError {
                        loadError(searchError) { searchRequest = UUID() }
                    }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    rows
                }
                .padding(.trailing, 8)
            }
            .id(section)
            .defaultScrollAnchor(.top, for: .sizeChanges)
        }
        .task(id: catalogRequest) { await loadCatalog($artists) { try await yandex.accountArtists() } }
        .task(id: catalogRequest) { await loadCatalog($playlists) { try await yandex.accountPlaylists(liked: false) } }
        .task(id: catalogRequest) { await loadCatalog($likedPlaylists) { try await yandex.accountPlaylists(liked: true) } }
        .task(id: "\(searchRequest):\(term)") { await search(term) }
    }

    private var recommendations: [HomeShortcut] {
        automaticItems.filter { if case .recommendation = $0.id { true } else { false } }
    }

    @ViewBuilder private var rows: some View {
        let selection = settings.yandexSelection(for: uid)
        let online = searchKey == term ? searchResults : nil
        switch section {
        case .artists:
            let items = unique((artists.items + selection.artists).filter { matches($0.name) } + (online?.artists ?? []))
            let selectedIDs = Set(selection.artists.map(\.id))
            ForEach(items) { artist in
                let included = selectedIDs.contains(artist.id)
                remoteRow(artist.name, cover: artist.coverURL, symbol: "music.microphone",
                          circular: true, included: included) {
                    settings.editYandex(for: uid) {
                        if included { $0.artists.removeAll { $0.id == artist.id } }
                        else { $0.artists.append(artist) }
                    }
                }
            }
            catalogStatus(loading: artists.loading, errors: [artists.error], empty: items.isEmpty,
                          emptyMessage: "Найдите артиста через поиск.")
        case .playlists:
            let recommendationIDs = Set(recommendations.map(\.id))
            let selectedIDs = Set(selection.playlists.map(\.id))
            let catalog = playlists.items + likedPlaylists.items + selection.playlists
            let items = unique(catalog.filter { matches($0.title) } + (online?.playlists ?? []))
                .filter { !recommendationIDs.contains(.recommendation($0.id)) }
            ForEach(items) { playlist in
                let included = selectedIDs.contains(playlist.id)
                remoteRow(playlist.title, cover: playlist.coverURL, symbol: "music.note.list", included: included) {
                    settings.editYandex(for: uid) {
                        if included { $0.playlists.removeAll { $0.id == playlist.id } }
                        else {
                            $0.hidden.remove(.recommendation(playlist.id))
                            $0.playlists.append(playlist)
                        }
                    }
                }
            }
            catalogStatus(loading: playlists.loading || likedPlaylists.loading,
                          errors: [playlists.error, likedPlaylists.error], empty: items.isEmpty,
                          emptyMessage: "Найдите плейлист через поиск.")
        case .recommendations:
            let items = recommendations
            automaticRows(items, selection: selection)
            if yandex.loadingRecommendations {
                ProgressView("Загружаем подборки…").controlSize(.small)
            } else if let error = yandex.recommendationsError {
                loadError(error) { Task { await yandex.loadRecommendations() } }
            } else if items.isEmpty {
                emptyText("Подборок пока нет.")
            }
        case .automatic:
            let items = automaticItems.filter { if case .recommendation = $0.id { false } else { true } }
            automaticRows(items, selection: selection)
            if items.isEmpty { emptyText("Карточки пока недоступны.") }
        }
    }

    private func automaticRows(_ items: [HomeShortcut], selection: HomeCarouselSettings.YandexSelection) -> some View {
        ForEach(items) { item in
            let included = !selection.hidden.contains(item.id)
            CarouselEditorRow(title: item.title, included: included, toggle: {
                settings.editYandex(for: uid) {
                    if included {
                        $0.hidden.insert(item.id)
                        if case let .recommendation(id) = item.id { $0.playlists.removeAll { $0.id == id } }
                    } else {
                        $0.hidden.remove(item.id)
                    }
                }
            }) {
                HomeShortcutArtwork(item: item, size: 34)
            }
        }
    }

    private func remoteRow(_ title: String, cover: URL?, symbol: String, circular: Bool = false,
                           included: Bool, toggle: @escaping () -> Void) -> some View {
        let radius: CGFloat = circular ? 17 : 7
        return CarouselEditorRow(title: title, included: included, toggle: toggle) {
            Group {
                if let cover { ServiceArtwork(url: cover, cornerRadius: radius) }
                else { ArtworkView(data: nil, cornerRadius: radius, placeholderSymbol: symbol) }
            }
            .frame(width: 34, height: 34)
        }
    }

    @ViewBuilder private func catalogStatus(loading: Bool, errors: [String?], empty: Bool, emptyMessage: String) -> some View {
        if loading {
            ProgressView().controlSize(.small).accessibilityLabel("Загружаем медиатеку Яндекса")
        } else if let error = errors.compactMap({ $0 }).first {
            loadError(error) { catalogRequest = UUID() }
        } else if empty {
            emptyText(term.isEmpty ? emptyMessage : "Ничего не найдено.")
        }
    }

    private func loadError(_ error: String, retry: @escaping () -> Void) -> some View {
        HStack {
            emptyText(error)
            Button("Повторить", action: retry)
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func matches(_ title: String) -> Bool { term.isEmpty || title.localizedStandardContains(term) }

    private func unique<Item: Identifiable>(_ items: [Item]) -> [Item] {
        var seen = Set<Item.ID>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private func loadCatalog<Item>(_ catalog: Binding<Catalog<Item>>, load: () async throws -> [Item]) async {
        catalog.wrappedValue.loading = true
        catalog.wrappedValue.error = nil
        do {
            let items = try await load()
            try Task.checkCancellation()
            catalog.wrappedValue = Catalog(items: items, loading: false)
        } catch {
            guard !Task.isCancelled else { return }
            catalog.wrappedValue.loading = false
            catalog.wrappedValue.error = error.localizedDescription
        }
    }

    private func search(_ term: String) async {
        searchKey = term
        searchResults = nil
        searchError = nil
        searching = !term.isEmpty
        guard !term.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let results = try await yandex.searchAll(term)
            try Task.checkCancellation()
            guard self.term == term else { return }
            searchResults = results
            searching = false
        } catch {
            guard !Task.isCancelled, self.term == term else { return }
            searchError = error.localizedDescription
            searching = false
        }
    }
}

private struct CarouselEditorGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct CarouselEditorRow<Artwork: View>: View {
    let title: String
    let included: Bool
    let toggle: () -> Void
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        HStack(spacing: 10) {
            artwork().accessibilityHidden(true)
            Text(title).lineLimit(1).help(title)
            Spacer()
            Button(included ? "Убрать из карусели" : "Добавить в карусель",
                   systemImage: included ? "minus.circle" : "plus.circle", action: toggle)
                .controlSize(.small)
                .accessibilityLabel(included ? "Убрать «\(title)» из карусели" : "Добавить «\(title)» в карусель")
        }
        .padding(5)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 9))
    }
}
