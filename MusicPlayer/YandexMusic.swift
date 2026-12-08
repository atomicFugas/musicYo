import Foundation
import Observation
import Security

@MainActor
@Observable
final class YandexMusic {
    private static let accountKey = "yandexMusicAccount"
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var accountWasChanged = false
    private(set) var account: YandexMusicAPI.Account?
    private(set) var connecting = false
    private(set) var recommendations: [YandexMusicAPI.Recommendation] = []
    private(set) var loadingRecommendations = false
    private(set) var recommendationsError: String?
    private(set) var moodWaves: [YandexMusicAPI.MoodWave] = []
    @ObservationIgnored private var loadingMoodWaves = false
    private(set) var albums: [YandexMusicAPI.AccountAlbum] = []
    private(set) var loadingAlbums = false
    private(set) var albumsError: String?
    private var accountFavorites: YandexMusicAPI.Favorites?
    private var refreshedFavorites = false
    @ObservationIgnored private var favoriteSession = UUID()
    @ObservationIgnored private var favoritesRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var minimumFavoriteRevision: Int64?
    private(set) var loadingFavorites = false
    private(set) var favoritesError: String?
    private(set) var updatingFavorites: Set<String> = []
    private(set) var dislikedIDs: Set<String> = []
    @ObservationIgnored private var loadingDislikes = false
    @ObservationIgnored private var dislikeVersion = 0
    @ObservationIgnored private var favoriteInvalidation = 0
    var favoriteEditError: String?
    @ObservationIgnored var prepareWaveFeedback: ((String, Playback.WaveContinuation.Reaction) -> (() -> Void)?)?
    var accountFavoriteCount: Int? { accountFavorites?.ids.count }
    private(set) var savedTracks: [Track] = []
    private(set) var downloading: Set<String> = []
    private(set) var openingWave = false
    var accountError: String?

    init() {
        Task { [weak self] in
            // The keychain can ask the user to approve access after an app update.
            let storedToken = await Task.detached(priority: .userInitiated) { try? Self.readToken() }.value
            guard let self, let storedToken, !accountWasChanged else { return }
            token = storedToken
            if let data = UserDefaults.standard.data(forKey: Self.accountKey) {
                account = try? JSONDecoder().decode(YandexMusicAPI.Account.self, from: data)
                loadSavedTracks()
                loadFavoriteCache()
            }
        }
    }

    private var api: YandexMusicAPI? { token.map(YandexMusicAPI.init(token:)) }

    func connect(_ input: String) async -> Bool {
        guard !connecting else { return false }
        let candidate = Self.parseToken(input)
        guard !candidate.isEmpty, candidate.utf8.count <= 4096,
              candidate.utf8.allSatisfy({ (33...126).contains($0) }) else {
            accountError = "Вставьте OAuth-токен или адрес после входа в Яндекс."
            return false
        }
        connecting = true
        accountError = nil
        defer { connecting = false }
        do {
            let verified = try await YandexMusicAPI(token: candidate).account()
            try Task.checkCancellation()
            try Self.writeToken(candidate)
            accountWasChanged = true
            token = candidate
            if account?.uid != verified.uid {
                albums = []
                albumsError = nil
                loadingAlbums = false
                recommendations = []
                recommendationsError = nil
                loadingRecommendations = false
                moodWaves = []
                loadingMoodWaves = false
            }
            account = verified
            resetFavoriteSync()
            UserDefaults.standard.set(try? JSONEncoder().encode(verified), forKey: Self.accountKey)
            loadSavedTracks()
            loadFavoriteCache()
            return true
        } catch {
            if !Task.isCancelled { accountError = error.localizedDescription }
            return false
        }
    }

    func connect(config file: URL) async -> Bool {
        struct ScriptConfig: Decodable { let token: String }
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        do {
            let config = try JSONDecoder().decode(ScriptConfig.self, from: Data(contentsOf: file))
            return await connect(config.token)
        } catch {
            accountError = "Не удалось прочитать токен из выбранного config.json."
            return false
        }
    }

    func disconnect() throws {
        try Self.writeToken(nil)
        accountWasChanged = true
        token = nil
        account = nil
        recommendations = []
        recommendationsError = nil
        loadingRecommendations = false
        moodWaves = []
        loadingMoodWaves = false
        albums = []
        albumsError = nil
        loadingAlbums = false
        resetFavoriteSync()
        savedTracks = []
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
    }

    func loadRecommendations() async {
        guard let api, !loadingRecommendations, recommendations.isEmpty else { return }
        loadingRecommendations = true
        recommendationsError = nil
        defer {
            if token == api.token { loadingRecommendations = false }
        }
        do {
            let items = try await api.recommendations()
            if token == api.token, !Task.isCancelled { recommendations = items }
        } catch {
            if token == api.token, !Task.isCancelled { recommendationsError = error.localizedDescription }
        }
    }

    func search(_ term: String) async throws -> [Track] {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        return try await api.search(term)
    }

    func loadMoodWaves() async {
        guard let api, account != nil, moodWaves.isEmpty, !loadingMoodWaves else { return }
        loadingMoodWaves = true
        defer { if token == api.token { loadingMoodWaves = false } }
        do {
            let moods = try await api.moodWaves()
            guard token == api.token, !Task.isCancelled else { return }
            moodWaves = moods
        } catch { }
    }

    func searchAll(_ term: String) async throws -> YandexMusicAPI.SearchResults {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let results = try await api.searchAll(term)
        guard token == api.token else { throw CancellationError() }
        return results
    }

    func tracks(for artist: YandexMusicAPI.SearchArtist) async throws -> [Track] {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let tracks = try await api.tracks(for: artist)
        guard token == api.token else { throw CancellationError() }
        guard !tracks.isEmpty else { throw YandexMusicAPI.Failure.empty }
        return tracks
    }

    func metadata(forTrackID id: String) async throws
        -> (artists: [YandexMusicAPI.SearchArtist], albums: [YandexMusicAPI.AccountAlbum]) {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let metadata = try await api.metadata(forTrackID: id)
        guard token == api.token else { throw CancellationError() }
        return metadata
    }

    func accountArtists() async throws -> [YandexMusicAPI.SearchArtist] {
        guard let api, let account else { throw YandexMusicAPI.Failure.authorization }
        let artists = try await api.accountArtists(account.uid)
        guard token == api.token, account.uid == self.account?.uid else { throw CancellationError() }
        return artists
    }

    func accountPlaylists(liked: Bool) async throws -> [YandexMusicAPI.Recommendation] {
        guard let api, let account else { throw YandexMusicAPI.Failure.authorization }
        let playlists = try await api.accountPlaylists(account.uid, liked: liked)
        guard token == api.token, account.uid == self.account?.uid else { throw CancellationError() }
        return playlists
    }

    func loadFavorites(force: Bool = false) async {
        if let running = favoritesRefreshTask {
            await running.value
            return
        }
        guard let api, let account, force || !refreshedFavorites else { return }
        let session = favoriteSession
        let invalidation = favoriteInvalidation
        let previous = accountFavorites
        loadingFavorites = true
        favoritesError = nil
        let work = Task { [weak self] in
            defer {
                if let self, favoriteSession == session {
                    favoritesRefreshTask = nil
                    loadingFavorites = false
                }
            }
            do {
                let favorites = try await api.favorites(account.uid, previous: previous)
                guard let self, favoriteSession == session, favoriteInvalidation == invalidation, !Task.isCancelled else { return }
                // A read started before a write may still contain the previous revision.
                if let minimumFavoriteRevision, (favorites.revision ?? 0) < minimumFavoriteRevision { return }
                accountFavorites = favorites
                refreshedFavorites = true
                minimumFavoriteRevision = favorites.revision
                persistFavorites(uid: account.uid)
            } catch {
                if let self, favoriteSession == session, !Task.isCancelled { favoritesError = error.localizedDescription }
            }
        }
        favoritesRefreshTask = work
        await work.value
    }

    func isFavorite(_ id: String) -> Bool { accountFavorites?.ids.contains(id) == true }

    @discardableResult
    func setFavorite(_ track: Track, liked: Bool) async throws -> Bool {
        guard let api, let account, let id = Self.waveID(track) else { throw YandexMusicAPI.Failure.authorization }
        guard updatingFavorites.insert(id).inserted else { return false }
        let session = favoriteSession
        defer { if favoriteSession == session { updatingFavorites.remove(id) } }
        let reportToWave = prepareWaveFeedback?(id, liked ? .like : .unlike)

        let revision = try await api.setFavorite(liked, trackID: id, accountID: account.uid)
        guard favoriteSession == session else { return false }
        reportToWave?()
        if liked {
            dislikeVersion &+= 1
            dislikedIDs.remove(id)
        }
        minimumFavoriteRevision = max(minimumFavoriteRevision ?? revision, revision)

        if (accountFavorites?.revision ?? -1) < revision {
            let previous = accountFavorites
            var ids = previous?.ids ?? []
            var tracks = previous?.tracks ?? []
            ids.removeAll { $0 == id }
            tracks.removeAll { $0.stream?.trackID == id }
            if liked {
                ids.insert(id, at: 0)
                if track.stream?.service == .yandex {
                    var entry = track
                    entry.artwork = nil
                    tracks.append(entry)
                }
            }
            accountFavorites = .init(ids: ids, tracks: tracks, revision: previous?.revision)
            persistFavorites(uid: account.uid)
        }

        refreshFavorites(after: session)
        return true
    }

    func loadDislikes() async {
        guard let api, let account, !loadingDislikes else { return }
        let session = favoriteSession
        loadingDislikes = true
        defer { if favoriteSession == session { loadingDislikes = false } }
        while favoriteSession == session, !Task.isCancelled {
            let version = dislikeVersion
            guard let ids = try? await api.dislikedTrackIDs(account.uid), favoriteSession == session,
                  !Task.isCancelled else { return }
            if version == dislikeVersion {
                dislikedIDs = ids
                return
            }
        }
    }

    func setDisliked(_ id: String, disliked: Bool) async throws {
        guard let api, let account else { throw YandexMusicAPI.Failure.authorization }
        guard updatingFavorites.insert(id).inserted else { return }
        let session = favoriteSession
        defer { if favoriteSession == session { updatingFavorites.remove(id) } }
        let reportToWave = prepareWaveFeedback?(id, disliked ? .dislike : .undislike)
        try await api.setDisliked(disliked, trackID: id, accountID: account.uid)
        guard favoriteSession == session else { return }
        reportToWave?()
        dislikeVersion &+= 1
        if disliked {
            dislikedIDs.insert(id)
            favoriteInvalidation &+= 1
            if let previous = accountFavorites, previous.ids.contains(id) {
                accountFavorites = .init(ids: previous.ids.filter { $0 != id },
                                         tracks: previous.tracks.filter { $0.stream?.trackID != id }, revision: nil)
                persistFavorites(uid: account.uid)
            }
            refreshFavorites(after: session)
        } else {
            dislikedIDs.remove(id)
        }
    }

    private func refreshFavorites(after session: UUID) {
        Task { [weak self] in
            guard let self, favoriteSession == session else { return }
            if let running = favoritesRefreshTask { await running.value }
            if favoriteSession == session { await loadFavorites(force: true) }
        }
    }

    private func resetFavoriteSync() {
        favoriteSession = UUID()
        favoritesRefreshTask?.cancel()
        favoritesRefreshTask = nil
        minimumFavoriteRevision = nil
        accountFavorites = nil
        refreshedFavorites = false
        loadingFavorites = false
        favoritesError = nil
        updatingFavorites = []
        dislikedIDs = []
        loadingDislikes = false
        dislikeVersion = 0
        favoriteInvalidation = 0
        favoriteEditError = nil
    }

    private func persistFavorites(uid: Int64) {
        guard let accountFavorites, let data = try? JSONEncoder().encode(accountFavorites) else { return }
        let file = Self.favoriteCacheURL(uid: uid)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func favoriteTracks(in library: LibraryModel) -> [Track] {
        var tracks = library.tracks.filter { library.favorites.contains($0.id) }
        guard let accountFavorites else { return tracks }
        let remote = Dictionary(accountFavorites.tracks.compactMap { track -> (String, Track)? in
            track.stream.map { ($0.trackID, track) }
        }, uniquingKeysWith: { first, _ in first })
        var seen = Set(tracks.map(\.id))
        for id in accountFavorites.ids where YandexMusicAPI.isTrackID(id) {
            let reference = MusicStream(service: .yandex, trackID: id, coverURL: nil)
            if let track = library.offlineCopy(for: reference) ?? remote[id], seen.insert(track.id).inserted {
                tracks.append(track)
            }
        }
        return tracks
    }

    private func loadFavoriteCache() {
        accountFavorites = account.flatMap { account in
            guard let data = try? Data(contentsOf: Self.favoriteCacheURL(uid: account.uid)) else { return nil }
            return try? JSONDecoder().decode(YandexMusicAPI.Favorites.self, from: data)
        }
        minimumFavoriteRevision = accountFavorites?.revision
    }

    private static func favoriteCacheURL(uid: Int64) -> URL {
        LibraryModel.dataFolder.appending(path: "Yandex Favorites", directoryHint: .isDirectory)
            .appending(path: "\(uid).json", directoryHint: .notDirectory)
    }

    func loadAlbums() async {
        guard let api, let account, !loadingAlbums else { return }
        loadingAlbums = true
        albumsError = nil
        defer { if token == api.token { loadingAlbums = false } }
        do {
            let result = try await api.accountAlbums(account.uid)
            if token == api.token, !Task.isCancelled { albums = result }
        } catch {
            if token == api.token, !Task.isCancelled { albumsError = error.localizedDescription }
        }
    }

    func tracks(in album: YandexMusicAPI.AccountAlbum) async throws -> [Track] {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let tracks = try await api.tracks(in: album)
        guard token == api.token else { throw CancellationError() }
        guard !tracks.isEmpty else { throw YandexMusicAPI.Failure.empty }
        return tracks
    }

    func tracks(in recommendation: YandexMusicAPI.Recommendation) async throws -> [Track] {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let tracks = try await api.tracks(in: recommendation)
        guard token == api.token else { throw CancellationError() }
        guard !tracks.isEmpty else { throw YandexMusicAPI.Failure.empty }
        return tracks
    }

    func audioURL(for stream: MusicStream, quality: YandexPlaybackQuality) async throws -> URL {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let url = try await api.audioURL(stream, quality: quality)
        try Task.checkCancellation()
        guard token == api.token else { throw CancellationError() }
        return url
    }

    func lyrics(for trackID: String) async throws -> String? {
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let lyrics = try await api.lyrics(for: trackID)
        guard token == api.token else { throw CancellationError() }
        return lyrics
    }

    func playWave(using playback: Playback, mood: YandexMusicAPI.MoodWave? = nil) async throws {
        guard account != nil, !openingWave else { return }
        openingWave = true
        defer { openingWave = false }
        let wave = try await loadWave(seed: mood?.id ?? "user:onyourwave")
        playback.start(wave.tracks, shuffled: false, continuation: wave.continuation)
    }

    func loadWave(seed: String) async throws -> (tracks: [Track], continuation: Playback.WaveContinuation) {
        guard let api, let account else { throw YandexMusicAPI.Failure.authorization }
        let session = waveSession(api: api, uid: account.uid, seed: seed, recent: waveHistory(for: account.uid).map(\.id))
        let tracks = try await session.next(allowRepeats: true)
        try Task.checkCancellation()
        return (tracks, session.continuation)
    }

    func waveSource(for track: Track) async throws -> String {
        if let id = Self.waveID(track) { return id }
        let query = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " ")
        let matches = try await search(query)
        guard !track.artist.isEmpty, let match = matches.first(where: {
            $0.title.localizedCaseInsensitiveCompare(track.title) == .orderedSame &&
            $0.artist.localizedCaseInsensitiveCompare(track.artist) == .orderedSame
        }), let id = match.stream?.trackID else { throw YandexMusicAPI.Failure.empty }
        return id
    }

    static func waveID(_ track: Track) -> String? {
        if let stream = track.stream, stream.service == .yandex { return stream.trackID }
        return OfflineTracks.yandexTrackID(at: track.url)
    }

    static func shareURL(for track: Track) -> URL? {
        guard let id = waveID(track), YandexMusicAPI.isTrackID(id) else { return nil }
        return YandexMusicAPI.trackPageURL(id, albumID: albumID(for: track))
    }

    static func albumID(for track: Track) -> Int? {
        let path = track.url.pathComponents
        guard track.stream?.service == .yandex, path.count == 5, path[1] == "album",
              let id = Int(path[2]), id > 0, path[3] == "track", path[4] == track.stream?.trackID else { return nil }
        return id
    }

    func trackWave(_ seed: String, initial: [Track]) -> Playback.WaveContinuation? {
        guard let api, let account else { return nil }
        return waveSession(api: api, uid: account.uid, seed: "track:\(seed)",
                           recent: initial.compactMap(Self.waveID) + [seed]).continuation
    }

    private func waveSession(api: YandexMusicAPI, uid: Int64, seed: String, recent: [String]) -> YandexWaveSession {
        YandexWaveSession(api: api, seed: seed, recent: recent, isAuthorized: { [weak self] in
            self?.token == api.token && self?.account?.uid == uid
        }, onTrackStarted: { [weak self] id in
            self?.rememberWaveTrack(id, uid: uid)
        })
    }

    private struct WavePlay: Codable {
        let id: String
        let date: Date
    }

    private func waveHistory(for uid: Int64) -> [WavePlay] {
        let data = UserDefaults.standard.data(forKey: "yandexWaveHistory.\(uid)") ?? Data()
        let history = (try? JSONDecoder().decode([WavePlay].self, from: data)) ?? []
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        return history.filter { $0.date > cutoff }
    }

    private func rememberWaveTrack(_ id: String, uid: Int64) {
        let history = waveHistory(for: uid).filter { $0.id != id } + [WavePlay(id: id, date: .now)]
        if let data = try? JSONEncoder().encode(Array(history.suffix(20))) {
            UserDefaults.standard.set(data, forKey: "yandexWaveHistory.\(uid)")
        }
    }

    func toggleSaved(_ track: Track) {
        guard let account, track.stream?.service == .yandex else { return }
        if savedTracks.contains(where: { $0.id == track.id }) {
            savedTracks.removeAll { $0.id == track.id }
        } else {
            var record = track
            record.artwork = nil
            savedTracks.append(record)
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(savedTracks), forKey: savedKey(for: account))
    }

    func download(_ track: Track, into library: LibraryModel) async throws {
        guard let stream = track.stream, downloading.insert(track.id).inserted else { return }
        defer { downloading.remove(track.id) }
        if let existing = await LibraryIndexer.read(OfflineTracks.url(for: stream)) {
            library.addDownload(existing)
            return
        }
        guard let api else { throw YandexMusicAPI.Failure.authorization }
        let url = try await api.audioURL(stream)
        let saved = try await OfflineTracks.save(track, from: url, api: api)
        library.addDownload(saved)
    }

    private func savedKey(for account: YandexMusicAPI.Account) -> String { "yandexCatalog.\(account.uid)" }

    private func loadSavedTracks() {
        guard let account, let data = UserDefaults.standard.data(forKey: savedKey(for: account)) else {
            savedTracks = []
            return
        }
        savedTracks = (try? JSONDecoder().decode([Track].self, from: data)) ?? []
    }

    static func parseToken(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let callback = URLComponents(string: text), callback.scheme != nil {
            guard callback.scheme == "https", ["music.yandex.ru", "oauth.yandex.ru"].contains(callback.host) else {
                return ""
            }
            let fragment = callback.percentEncodedFragment.flatMap { URLComponents(string: "?\($0)")?.queryItems }
            return (fragment ?? callback.queryItems)?.first { $0.name == "access_token" }?.value ?? ""
        }
        return text
    }

    private nonisolated static let keychainQuery: [String: String] = [
        kSecClass as String: kSecClassGenericPassword as String,
        kSecAttrService as String: "dev.localmusic.player.accounts",
        kSecAttrAccount as String: "yandex"
    ]

    private nonisolated static func readToken() throws -> String? {
        var query: [String: Any] = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw YandexMusicAPI.Failure.keychain }
        return String(data: data, encoding: .utf8)
    }

    private static func writeToken(_ token: String?) throws {
        let query = keychainQuery as CFDictionary
        guard let token else {
            let status = SecItemDelete(query)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw YandexMusicAPI.Failure.keychain }
            return
        }
        let changes = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item: [String: Any] = keychainQuery
            item.merge(changes) { _, value in value }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw YandexMusicAPI.Failure.keychain }
        } else if status != errSecSuccess {
            throw YandexMusicAPI.Failure.keychain
        }
    }
}
