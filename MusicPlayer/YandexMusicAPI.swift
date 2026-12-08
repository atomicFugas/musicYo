import CryptoKit
import Foundation

enum YandexPlaybackQuality: String, CaseIterable, Sendable {
    case economy
    case best

    var title: String {
        switch self {
        case .economy: "Эконом"
        case .best: "Лучшее"
        }
    }
}

struct YandexMusicAPI: Sendable {
    static let website = URL(string: "https://music.yandex.ru")!
    private static let api = URL(string: "https://api.music.yandex.net")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    let token: String

    struct Account: Codable, Sendable {
        let uid: Int64
        let login: String?
        let displayName: String?
        var name: String { [displayName, login].compactMap { $0 }.first { !$0.isEmpty } ?? "Яндекс ID" }
    }

    struct Recommendation: Codable, Identifiable, Sendable {
        let owner: Int64
        let kind: Int
        let title: String
        let coverURL: URL?
        var playlistUuid: UUID? = nil
        var chartID: String? = nil
        var chartTracks: [Track]? = nil
        var id: String { chartID ?? "\(owner):\(kind)" }
    }

    struct AccountAlbum: Identifiable, Sendable {
        let id: Int
        let title: String
        let artist: String
        let coverURL: URL?
    }

    struct SearchArtist: Codable, Identifiable, Sendable {
        let id: String
        let name: String
        let coverURL: URL?
    }

    struct SearchResults: Sendable {
        let playlists: [Recommendation]
        let artists: [SearchArtist]
        let tracks: [Track]
        var isEmpty: Bool { playlists.isEmpty && artists.isEmpty && tracks.isEmpty }
    }

    struct Favorites: Codable, Sendable {
        let ids: [String]
        let tracks: [Track]
        let revision: Int64?
    }

    struct Wave: Decodable, Sendable {
        let radioSessionId: String?
        let batchId: String?
        let sequence: [WrappedTrack]?
        let unknownSession: Bool?
        let terminated: Bool?
        var tracks: [Track] { sequence?.compactMap { $0.track?.localMusicTrack } ?? [] }
    }

    struct MoodWave: Identifiable, Sendable {
        let tag: String
        let title: String
        let coverURL: URL?
        var id: String { "mood:\(tag)" }
    }

    struct WaveFeedback: Encodable, Sendable {
        struct Event: Encodable, Sendable {
            let type: String
            let timestamp: Date
            var trackId: String? = nil
            var totalPlayedSeconds: Double? = nil
        }
        let event: Event
        let batchId: String?
    }

    enum Failure: LocalizedError {
        case authorization, denied, unavailable, invalidResponse, empty, keychain

        var errorDescription: String? {
            switch self {
            case .authorization: "Яндекс отклонил токен. Подключите аккаунт заново."
            case .denied: "Яндекс Музыка не дала доступ. Проверьте подписку и доступность трека."
            case .unavailable: "Для этого трека Яндекс Музыка не предоставила полный MP3."
            case .invalidResponse: "Получен неожиданный ответ Яндекс Музыки."
            case .empty: "Яндекс Музыка не вернула доступные треки."
            case .keychain: "Не удалось обновить Связку ключей macOS."
            }
        }
    }

    func account() async throws -> Account {
        struct Status: Decodable { let account: Account }
        let status: Status = try await request("account/status")
        guard status.account.uid > 0 else { throw Failure.authorization }
        return status.account
    }

    func recommendations() async throws -> [Recommendation] {
        async let personal = personalRecommendations()
        async let editorial = editorialRecommendations()
        async let charts = chartRecommendations()
        let featured = ((try? await editorial) ?? []) + (await charts)
        let generated: [Recommendation]
        do { generated = try await personal }
        catch {
            if featured.isEmpty { throw error }
            return featured
        }
        var seen = Set<String>()
        return (generated + featured).filter { seen.insert($0.id).inserted }
    }

    private func personalRecommendations() async throws -> [Recommendation] {
        struct Generated: Decodable { let ready: Bool?; let type: String?; let data: PlaylistData? }
        struct Feed: Decodable { let generatedPlaylists: [Generated]? }
        let feed: Feed? = try? await request("feed")
        let generated = (feed?.generatedPlaylists ?? []).compactMap { item -> Recommendation? in
            guard item.ready != false, item.type != "podcasts" else { return nil }
            return item.data?.recommendation
        }
        let routes = ["daily", "missedLikes", "recentTracks", "neverHeard", "origin"]
        let additional = await withTaskGroup(of: (Int, Recommendation?).self) { group in
            for (index, route) in routes.enumerated() {
                group.addTask {
                    let result: Generated? = try? await request("playlists/personal/\(route)")
                    guard let result, result.ready != false else { return (index, nil) }
                    return (index, result.data?.recommendation)
                }
            }
            var items: [(Int, Recommendation)] = []
            for await (index, item) in group { if let item { items.append((index, item)) } }
            return items.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if feed == nil, additional.isEmpty { throw Failure.invalidResponse }
        return generated + additional
    }

    private func chartRecommendations() async -> [Recommendation] {
        struct Chart: Decodable { let title: String?; let chart: PlaylistData? }
        func load(_ region: String) async -> Recommendation? {
            let result: Chart? = try? await request("landing3/chart/\(region)")
            guard let result, let chart = result.chart else { return nil }
            if let recommendation = chart.recommendation { return recommendation }
            let tracks = unique(chart.tracks?.compactMap { $0.track?.localMusicTrack } ?? [])
            guard let title = chart.title ?? result.title, !tracks.isEmpty else { return nil }
            return Recommendation(owner: 0, kind: 0, title: title, coverURL: Self.coverURL(chart.cover?.uri),
                                  chartID: "chart:\(region)", chartTracks: tracks)
        }
        async let russia = load("russia")
        async let world = load("world")
        return await [russia, world].compactMap { $0 }
    }

    private func editorialRecommendations() async throws -> [Recommendation] {
        struct PlaylistID: Decodable { let uid: Int64; let kind: Int }
        struct Landing: Decodable { let newPlaylists: [PlaylistID]? }
        struct Playlists: Decodable { let playlists: [PlaylistData]? }
        let landing: Landing = try await request("landing3/new-playlists")
        let ids = (landing.newPlaylists ?? []).prefix(18).map { "\($0.uid):\($0.kind)" }
        guard !ids.isEmpty else { return [] }
        let list: Playlists = try await request("playlists", query: [.init(name: "playlistIds", value: ids.joined(separator: ","))])
        let byID = Dictionary((list.playlists ?? []).compactMap(\.recommendation).map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    func accountAlbums(_ uid: Int64) async throws -> [AccountAlbum] {
        struct Like: Decodable { let album: AlbumData? }
        let likes: [Like] = try await request("users/\(uid)/likes/albums", query: [.init(name: "rich", value: "true")])
        var seen = Set<Int>()
        return likes.compactMap { like in
            guard let album = like.album, let id = album.id, let title = album.title,
                  !title.isEmpty, seen.insert(id).inserted else { return nil }
            return AccountAlbum(id: id, title: title, artist: album.artists?.compactMap(\.name).joined(separator: ", ") ?? "",
                                coverURL: Self.coverURL(album.coverUri))
        }
    }

    func accountArtists(_ uid: Int64) async throws -> [SearchArtist] {
        struct Like: Decodable { let artist: ServiceTrack.Artist? }
        let likes: [Like] = try await request("users/\(uid)/likes/artists", query: [
            .init(name: "with-timestamps", value: "true")
        ])
        return likes.compactMap { $0.artist?.searchArtist }
    }

    func accountPlaylists(_ uid: Int64, liked: Bool) async throws -> [Recommendation] {
        if liked {
            struct Like: Decodable { let playlist: PlaylistData? }
            let likes: [Like] = try await request("users/\(uid)/likes/playlists")
            return likes.compactMap { $0.playlist?.recommendation }
        }
        let playlists: [PlaylistData] = try await request("users/\(uid)/playlists/list")
        return playlists.compactMap { $0.recommendation(defaultOwner: uid) }
    }

    func favorites(_ uid: Int64, previous: Favorites?) async throws -> Favorites {
        struct Favorite: Decodable { let id: TrackID; let albumId: TrackID? }
        struct Library: Decodable { let revision: Int64; let tracks: [Favorite] }
        struct Likes: Decodable { let library: Library }

        let likes: Likes = try await request("users/\(uid)/likes/tracks", query: [
            .init(name: "if-modified-since-revision", value: "0")
        ], cachePolicy: .reloadIgnoringLocalCacheData)
        if let previous, previous.revision == likes.library.revision { return previous }
        var seen = Set<String>()
        let favorites = likes.library.tracks.filter { Self.isTrackID($0.id.value) && seen.insert($0.id.value).inserted }
        var tracks: [Track] = []
        let batchSize = 100
        for offset in stride(from: 0, to: favorites.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = favorites[offset..<min(offset + batchSize, favorites.count)]
            var form = URLComponents()
            form.queryItems = batch.map { item in
                let trackID = item.id.value
                let albumID = item.albumId?.value
                return .init(name: "track-ids", value: albumID.flatMap { Self.isTrackID($0) ? "\(trackID):\($0)" : nil } ?? trackID)
            }
            let response: [ServiceTrack] = try await request("tracks", body: Data((form.percentEncodedQuery ?? "").utf8),
                                                            contentType: "application/x-www-form-urlencoded")
            tracks.append(contentsOf: response.compactMap(\.localMusicTrack))
        }
        return Favorites(ids: favorites.map { $0.id.value }, tracks: unique(tracks), revision: likes.library.revision)
    }

    func setFavorite(_ liked: Bool, trackID: String, accountID: Int64) async throws -> Int64 {
        try await setTrackMark(liked, list: "likes", trackID: trackID, accountID: accountID)
    }

    func dislikedTrackIDs(_ accountID: Int64) async throws -> Set<String> {
        struct Entry: Decodable { let id: TrackID }
        struct Library: Decodable { let tracks: [Entry] }
        struct Dislikes: Decodable { let library: Library }
        let result: Dislikes = try await request("users/\(accountID)/dislikes/tracks", query: [
            .init(name: "if-modified-since-revision", value: "0")
        ], cachePolicy: .reloadIgnoringLocalCacheData)
        return Set(result.library.tracks.map(\.id.value).filter(Self.isTrackID))
    }

    func setDisliked(_ disliked: Bool, trackID: String, accountID: Int64) async throws {
        _ = try await setTrackMark(disliked, list: "dislikes", trackID: trackID, accountID: accountID)
    }

    private func setTrackMark(_ enabled: Bool, list: String, trackID: String, accountID: Int64) async throws -> Int64 {
        struct Result: Decodable { let revision: Int64 }
        guard Self.isTrackID(trackID) else { throw Failure.invalidResponse }
        let action = enabled ? "add-multiple" : "remove"
        let result: Result = try await request("users/\(accountID)/\(list)/tracks/\(action)",
                                              body: Data("track-ids=\(trackID)".utf8),
                                              contentType: "application/x-www-form-urlencoded")
        return result.revision
    }

    func tracks(in album: AccountAlbum) async throws -> [Track] {
        let details: AlbumData = try await request("albums/\(album.id)/with-tracks")
        let tracks = (details.volumes ?? []).enumerated().flatMap { disc, volume in
            volume.enumerated().compactMap { index, entry -> Track? in
                guard let track = entry.localMusicTrack, let stream = track.stream else { return nil }
                return Track(url: Self.website.appending(path: "album/\(album.id)/track/\(stream.trackID)"),
                             title: track.title, artist: track.artist, album: details.title ?? album.title,
                             genre: details.genre ?? track.genre, disc: disc + 1, number: index + 1,
                             duration: track.duration, codec: track.codec, artwork: nil,
                             stream: MusicStream(service: .yandex, trackID: stream.trackID,
                                                 coverURL: stream.coverURL ?? album.coverURL))
            }
        }
        return unique(tracks)
    }

    func tracks(in item: Recommendation) async throws -> [Track] {
        if let tracks = item.chartTracks { return tracks }
        let playlist: PlaylistData = try await request("users/\(item.owner)/playlists/\(item.kind)")
        return unique(playlist.tracks?.compactMap { $0.track?.localMusicTrack } ?? [])
    }

    func search(_ term: String) async throws -> [Track] {
        let result = try await searchResponse(term, type: "track")
        return unique(result.tracks?.results?.compactMap(\.localMusicTrack) ?? [])
    }

    func searchAll(_ term: String) async throws -> SearchResults {
        let result = try await searchResponse(term, type: "all")
        var playlistIDs = Set<String>()
        let playlists = (result.playlists?.results ?? []).compactMap(\.recommendation)
            .filter { playlistIDs.insert($0.id).inserted }
        var artistIDs = Set<String>()
        let artists = (result.artists?.results ?? []).compactMap(\.searchArtist)
            .filter { artistIDs.insert($0.id).inserted }
        return SearchResults(playlists: playlists, artists: artists,
                             tracks: unique(result.tracks?.results?.compactMap(\.localMusicTrack) ?? []))
    }

    func tracks(for artist: SearchArtist) async throws -> [Track] {
        struct Page: Decodable { let tracks: [ServiceTrack] }
        guard Self.isTrackID(artist.id) else { throw Failure.invalidResponse }
        let page: Page = try await request("artists/\(artist.id)/tracks", query: [
            .init(name: "page", value: "0"), .init(name: "page-size", value: "50")
        ])
        return unique(page.tracks.compactMap(\.localMusicTrack))
    }

    func metadata(forTrackID id: String) async throws -> (artists: [SearchArtist], albums: [AccountAlbum]) {
        guard Self.isTrackID(id) else { throw Failure.invalidResponse }
        let tracks: [ServiceTrack] = try await request("tracks/\(id)")
        guard let track = tracks.first(where: { $0.id?.value == id }) else { return ([], []) }
        var artistIDs = Set<String>()
        let artists = (track.artists ?? []).compactMap(\.searchArtist).filter { artistIDs.insert($0.id).inserted }
        var albumIDs = Set<Int>()
        let artistName = (track.artists ?? []).compactMap(\.name).joined(separator: ", ")
        let albums = (track.albums ?? []).compactMap { album -> AccountAlbum? in
            guard let id = album.id, id > 0, let title = album.title, !title.isEmpty,
                  albumIDs.insert(id).inserted else { return nil }
            return AccountAlbum(id: id, title: title, artist: artistName, coverURL: Self.coverURL(album.coverUri))
        }
        return (artists, albums)
    }

    private struct SearchResponse: Decodable {
        struct Group<Item: Decodable>: Decodable { let results: [Item]? }
        let tracks: Group<ServiceTrack>?
        let artists: Group<ServiceTrack.Artist>?
        let playlists: Group<PlaylistData>?
    }

    private func searchResponse(_ term: String, type: String) async throws -> SearchResponse {
        try await request("search", query: [
            .init(name: "text", value: term), .init(name: "type", value: type), .init(name: "page", value: "0")
        ])
    }

    func moodWaves() async throws -> [MoodWave] {
        struct Station: Decodable {
            struct ID: Decodable { let type: String; let tag: String }
            struct Icon: Decodable { let imageUrl: String? }
            let id: ID?
            let name: String?
            let fullImageUrl: String?
            let icon: Icon?
        }
        struct Entry: Decodable { let station: Station? }
        let list: [Entry] = try await request("rotor/stations/list", query: [.init(name: "language", value: "ru")])
        var seen = Set<String>()
        let moods = list.compactMap { entry -> MoodWave? in
            guard let station = entry.station, let id = station.id, id.type == "mood", !id.tag.isEmpty,
                  let title = station.name, !title.isEmpty, seen.insert(id.tag).inserted else { return nil }
            return MoodWave(tag: id.tag, title: title,
                            coverURL: Self.coverURL(station.fullImageUrl) ?? Self.coverURL(station.icon?.imageUrl))
        }
        return moods
    }

    func wave(seed: String = "user:onyourwave", recent: [String] = []) async throws -> Wave {
        struct Body: Encodable {
            let seeds: [String]
            let queue: [String]
            let includeTracksInResponse = true
            let interactive = true
        }
        return try await request("rotor/session/new", body: JSONEncoder().encode(
            Body(seeds: [seed], queue: recent)))
    }

    func nextWave(sessionID: String, recent: [String]) async throws -> Wave {
        struct Body: Encodable { let queue: [String] }
        guard sessionID.utf8.allSatisfy(Self.isPathCharacter) else { throw Failure.invalidResponse }
        return try await request("rotor/session/\(sessionID)/tracks", body: JSONEncoder().encode(Body(queue: recent)))
    }

    func reportWave(sessionID: String, events: [WaveFeedback]) async throws {
        struct Body: Encodable { let feedbacks: [WaveFeedback] }
        struct Acknowledgement: Decodable {}
        guard !sessionID.isEmpty, sessionID.utf8.allSatisfy(Self.isPathCharacter) else { throw Failure.invalidResponse }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let _: Acknowledgement = try await request("rotor/session/\(sessionID)/feedbacks",
                                                    body: encoder.encode(Body(feedbacks: events)), timeout: 3)
    }

    func audioURL(_ track: MusicStream, quality: YandexPlaybackQuality = .best) async throws -> URL {
        struct Option: Decodable {
            let codec: String
            let bitrateInKbps: Int
            let preview: Bool
            let downloadInfoUrl: URL
        }
        guard track.service == .yandex, Self.isTrackID(track.trackID) else { throw Failure.unavailable }
        let options: [Option] = try await request("tracks/\(track.trackID)/download-info")
        let streams = options.filter {
            $0.codec == "mp3" && !$0.preview && $0.bitrateInKbps > 0 && Self.isYandexAsset($0.downloadInfoUrl)
        }
        let option = switch quality {
        case .economy: streams.min { $0.bitrateInKbps < $1.bitrateInKbps }
        case .best: streams.max { $0.bitrateInKbps < $1.bitrateInKbps }
        }
        guard let option else { throw Failure.unavailable }

        // The legacy full MP3 response supplies a short-lived CDN ticket for this track.
        let (data, response) = try await Self.session.data(from: option.downloadInfoUrl)
        try Self.check(response)
        if response.mimeType == "audio/mpeg" { return option.downloadInfoUrl }
        let fields = DownloadTicket()
        let parser = XMLParser(data: data)
        parser.delegate = fields
        guard parser.parse(), let host = fields.values["host"], let path = fields.values["path"],
              path.hasPrefix("/"), let ts = fields.values["ts"], let ticket = fields.values["s"] else {
            throw Failure.unavailable
        }
        let digest = Insecure.MD5.hash(data: Data(("XGRlBW9FXlekgbPrRHuSiA" + path.dropFirst() + ticket).utf8))
            .map { String(format: "%02x", $0) }.joined()
        var address = URLComponents()
        address.scheme = "https"
        address.host = host
        address.path = "/get-mp3/\(digest)/\(ts)\(path)"
        guard let url = address.url, Self.isYandexAsset(url) else { throw Failure.unavailable }
        return url
    }

    func lyrics(for trackID: String) async throws -> String? {
        struct LyricsLink: Decodable { let downloadUrl: URL }
        guard Self.isTrackID(trackID) else { throw Failure.invalidResponse }
        let timestamp = String(Int64(Date().timeIntervalSince1970))
        // The lyrics endpoint signs the track ID and Unix timestamp, as in yandex-music-api.
        let key = SymmetricKey(data: Data("p93jhgh689SBReK6ghtw62".utf8))
        let signature = HMAC<SHA256>.authenticationCode(for: Data((trackID + timestamp).utf8), using: key)
        let query = [URLQueryItem(name: "format", value: "TEXT"),
                     URLQueryItem(name: "timeStamp", value: timestamp),
                     URLQueryItem(name: "sign", value: Data(signature).base64EncodedString())]

        let link: LyricsLink?
        do {
            link = try await request("tracks/\(trackID)/lyrics", query: query, timeout: 8)
        } catch Failure.unavailable {
            return nil
        }
        guard let link else { return nil }
        guard Self.isYandexAsset(link.downloadUrl) else { throw Failure.invalidResponse }

        let (data, response) = try await Self.session.data(for: URLRequest(url: link.downloadUrl, timeoutInterval: 8))
        try Self.check(response)
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalidResponse }
        let lyrics = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return lyrics.isEmpty ? nil : lyrics
    }

    static func artwork(_ url: URL, size: Int = 320) async throws -> Data {
        guard isYandexAsset(url) else { throw Failure.invalidResponse }
        let (data, response) = try await session.data(from: url)
        try check(response)
        guard let image = LibraryIndexer.thumbnail(data, maxSize: size) else { throw Failure.invalidResponse }
        return image
    }

    static func downloadAudio(_ url: URL) async throws -> (URL, URLResponse) {
        guard isYandexAsset(url) else { throw Failure.unavailable }
        return try await session.download(from: url)
    }

    private struct Envelope<Value: Decodable>: Decodable { let result: Value }

    private func request<T: Decodable>(_ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                                       contentType: String = "application/json",
                                       cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
                                       timeout: TimeInterval = 20) async throws -> T {
        var url = URLComponents(url: Self.api.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            url.queryItems = query
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var request = URLRequest(url: url.url!, cachePolicy: cachePolicy, timeoutInterval: timeout)
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("ru", forHTTPHeaderField: "Accept-Language")
        request.setValue("LocalMusic", forHTTPHeaderField: "User-Agent")
        request.setValue("YandexMusicAndroid/24023621", forHTTPHeaderField: "X-Yandex-Music-Client")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        try Self.check(response)
        let decoder = JSONDecoder()
        if let wrapped = try? decoder.decode(Envelope<T>.self, from: data) { return wrapped.result }
        guard let response = try? decoder.decode(T.self, from: data) else { throw Failure.invalidResponse }
        return response
    }

    static func check(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.invalidResponse }
        switch status {
        case 200..<300: return
        case 401: throw Failure.authorization
        case 403, 451: throw Failure.denied
        case 404, 410: throw Failure.unavailable
        default: throw Failure.invalidResponse
        }
    }

    private static func coverURL(_ uri: String?) -> URL? {
        guard let uri, !uri.isEmpty else { return nil }
        let path = uri.replacingOccurrences(of: "%%", with: "600x600")
        guard let url = URL(string: path.hasPrefix("https://") ? path : "https://\(path)"),
              isYandexAsset(url) else { return nil }
        return url
    }

    private static func isYandexAsset(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host(), url.user == nil, url.password == nil else { return false }
        return ["yandex.net", "yandex.ru", "yandexmusic.net", "yandex.st", "yastatic.net", "storage.yandexcloud.net"]
            .contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    static func isTrackID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 20 && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func trackPageURL(_ id: String, albumID: Int? = nil) -> URL {
        let page = albumID.map { website.appending(path: "album/\($0)") } ?? website
        return page.appending(path: "track/\(id)")
    }

    private static func isPathCharacter(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [45, 95, 46, 58, 61].contains(byte)
    }

    private func unique(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.id).inserted }
    }

    struct WrappedTrack: Decodable, Sendable { let track: ServiceTrack? }

    struct ServiceTrack: Decodable, Sendable {
        struct Artist: Decodable, Sendable {
            struct Cover: Decodable, Sendable { let uri: String? }

            let id: TrackID?
            let name: String?
            let cover: Cover?
            let ogImage: String?

            var searchArtist: SearchArtist? {
                guard let id = id?.value, YandexMusicAPI.isTrackID(id), let name, !name.isEmpty else { return nil }
                return SearchArtist(id: id, name: name, coverURL: YandexMusicAPI.coverURL(cover?.uri ?? ogImage))
            }
        }

        struct Album: Decodable, Sendable {
            struct Position: Decodable, Sendable { let volume: Int?; let index: Int? }
            let id: Int?
            let title: String?
            let genre: String?
            let coverUri: String?
            let trackPosition: Position?
        }

        let id: TrackID?
        let title: String?
        let version: String?
        let artists: [Artist]?
        let albums: [Album]?
        let durationMs: Double?
        let coverUri: String?
        let available: Bool?

        var localMusicTrack: Track? {
            guard let id, let title, !title.isEmpty, available != false,
                  YandexMusicAPI.isTrackID(id.value) else { return nil }
            let album = albums?.first
            let titleWithVersion = version.flatMap { $0.isEmpty ? nil : "\(title) (\($0))" } ?? title
            return Track(url: YandexMusicAPI.trackPageURL(id.value, albumID: album?.id), title: titleWithVersion,
                         artist: (artists ?? []).compactMap(\.name).joined(separator: ", "),
                         album: album?.title ?? "", genre: album?.genre,
                         disc: album?.trackPosition?.volume ?? 1,
                         number: album?.trackPosition?.index ?? Int.max,
                         duration: max(0, (durationMs ?? 0) / 1000), codec: nil, artwork: nil,
                         stream: MusicStream(service: .yandex, trackID: id.value,
                                             coverURL: YandexMusicAPI.coverURL(coverUri ?? album?.coverUri)))
        }

    }

    struct TrackID: Decodable, Sendable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) { value = string }
            else { value = String(try container.decode(Int64.self)) }
        }
    }

    private struct PlaylistData: Decodable {
        struct Cover: Decodable { let uri: String? }
        struct Owner: Decodable { let uid: Int64? }
        let owner: Owner?
        let kind: Int?
        let playlistUuid: String?
        let title: String?
        let cover: Cover?
        let tracks: [WrappedTrack]?

        var recommendation: Recommendation? { recommendation(defaultOwner: nil) }

        func recommendation(defaultOwner: Int64?) -> Recommendation? {
            guard let owner = owner?.uid ?? defaultOwner, let kind, let title, !title.isEmpty else { return nil }
            return Recommendation(owner: owner, kind: kind, title: title, coverURL: YandexMusicAPI.coverURL(cover?.uri),
                                  playlistUuid: playlistUuid.flatMap(UUID.init(uuidString:)))
        }
    }

    private struct AlbumData: Decodable {
        let id: Int?
        let title: String?
        let genre: String?
        let artists: [ServiceTrack.Artist]?
        let coverUri: String?
        let volumes: [[ServiceTrack]]?
    }

    private final class DownloadTicket: NSObject, XMLParserDelegate {
        var values: [String: String] = [:]
        private var key: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if ["host", "path", "ts", "s"].contains(elementName) { key = elementName }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if let key { values[key, default: ""] += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if key == elementName { key = nil }
        }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = newRequest.url, isYandexAsset(url) else { return completionHandler(nil) }
            var request = newRequest
            if url.host() != api.host() {
                request.setValue(nil, forHTTPHeaderField: "Authorization")
                request.setValue(nil, forHTTPHeaderField: "X-Yandex-Music-Client")
            }
            completionHandler(request)
        }
    }
}
