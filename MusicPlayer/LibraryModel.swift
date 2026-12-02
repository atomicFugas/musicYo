import AppKit
import CryptoKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class LibraryModel {
    static let dataFolder = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "dev.localmusic.player", directoryHint: .isDirectory)
    private static let coverFolder = dataFolder
        .appending(path: "Playlist Covers", directoryHint: .isDirectory)
    private static let artworkFolder = dataFolder
        .appending(path: "Library Artwork", directoryHint: .isDirectory)

    static var defaultFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Music", directoryHint: .isDirectory) }
    var folder = UserDefaults.standard.url(forKey: "musicFolder") ?? defaultFolder
    private(set) var tracks: [Track] = []
    private(set) var byID: [String: Track] = [:]
    private(set) var genres: [String] = []
    private var indexedTracks: [Track] = []
    private var downloadedTracks: [Track] = []
    private var embeddedArtworkByID: [String: Data] = [:]
    private var artworkOverrides: [ArtworkTarget: Data] = [:]
    private(set) var loading = false
    private(set) var unreadable = 0
    var error: String?
    private var scanTask: Task<Void, Never>?
    private var excluded = Set(UserDefaults.standard.stringArray(forKey: "excludedTracks") ?? [])
    private(set) var favorites = Set(UserDefaults.standard.stringArray(forKey: "favoriteTracks") ?? []) {
        didSet { UserDefaults.standard.set(favorites.sorted(), forKey: "favoriteTracks") }
    }
    private(set) var playlists: [Playlist] = (try? JSONDecoder().decode(
        [Playlist].self, from: UserDefaults.standard.data(forKey: "playlists") ?? Data()
    )) ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(playlists), forKey: "playlists") }
    }
    private(set) var playlistCovers: [UUID: Data] = [:]
    private(set) var searchHistory = Array(((try? JSONDecoder().decode(
        [SearchSelection].self, from: UserDefaults.standard.data(forKey: "searchHistory") ?? Data()
    )) ?? []).prefix(5)) {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(searchHistory), forKey: "searchHistory") }
    }

    init() {
        for playlist in playlists {
            playlistCovers[playlist.id] = try? Data(contentsOf: Self.coverURL(playlist.id))
        }
    }

    func rememberSearchSelection(_ selection: SearchSelection) {
        let id = selection.id
        var first = selection
        if case .track = selection,
           let previous = searchHistory.first(where: { $0.id == id }),
           case .yandexTrack = previous {
            first = previous
        }
        searchHistory = [first] + searchHistory.lazy.filter { $0.id != id }.prefix(4)
    }

    func refresh() {
        scanTask?.cancel()
        let folder = folder
        let work = Task.detached(priority: .utility) {
            async let downloaded = try? LibraryIndexer.scan(OfflineTracks.folder)
            let local = try? await LibraryIndexer.scan(folder)
            return (local, await downloaded)
        }
        loading = true
        error = nil
        scanTask = Task { [weak self] in
            let (local, downloaded) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            downloadedTracks = downloaded?.tracks ?? []
            if let result = local {
                indexedTracks = result.tracks
            } else {
                self.error = "Не удалось прочитать папку «\(folder.lastPathComponent)»."
            }
            updateArtworkIndex()
            loadArtworkOverrides()
            updateTracks()
            unreadable = (local?.unreadable ?? 0) + (downloaded?.unreadable ?? 0)
            loading = false
        }
    }

    func offlineCopy(for track: Track) -> Track? {
        guard let stream = track.stream else { return nil }
        return offlineCopy(for: stream)
    }

    func offlineCopy(for stream: MusicStream) -> Track? { byID[OfflineTracks.url(for: stream).path] }

    func addDownload(_ track: Track) {
        downloadedTracks.removeAll { $0.id == track.id }
        downloadedTracks.append(track)
        excluded.remove(track.id)
        UserDefaults.standard.set(excluded.sorted(), forKey: "excludedTracks")
        updateArtworkIndex()
        updateTracks()
        if loading { refresh() }
    }

    func trashDownload(_ track: Track) throws {
        guard OfflineTracks.owns(track.url) else { return }
        do { try FileManager.default.trashItem(at: track.url, resultingItemURL: nil) }
        catch CocoaError.fileNoSuchFile { }
        downloadedTracks.removeAll { $0.id == track.id }
        indexedTracks.removeAll { $0.id == track.id }
        updateArtworkIndex()
        updateTracks()
        if loading { refresh() }
    }

    func toggleFavorite(_ track: Track) {
        if !favorites.insert(track.id).inserted { favorites.remove(track.id) }
    }

    func removeFromLibrary(_ track: Track) {
        excluded.insert(track.id)
        UserDefaults.standard.set(excluded.sorted(), forKey: "excludedTracks")
        updateTracks()
    }

    func restoreExcludedTracks() {
        excluded.removeAll()
        UserDefaults.standard.removeObject(forKey: "excludedTracks")
        refresh()
    }

    var hasExcludedTracks: Bool { !excluded.isEmpty }

    private func updateTracks() {
        let combined = allIndexedTracks
        let ordered = downloadedTracks.isEmpty ? combined : combined.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        tracks = ordered.filter { !excluded.contains($0.id) }.map { track in
            var track = track
            track.artwork = artworkOverrides[.track(track.id)] ?? artworkOverrides[.artist(track.artist)] ?? track.artwork
            return track
        }
        byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        genres = Set(tracks.compactMap(\.genre)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var allIndexedTracks: [Track] {
        let managed = Set(downloadedTracks.map(\.id))
        return indexedTracks.filter { !managed.contains($0.id) } + downloadedTracks
    }

    private func updateArtworkIndex() {
        embeddedArtworkByID = Dictionary(uniqueKeysWithValues: allIndexedTracks.compactMap { track in
            track.artwork.map { (track.id, $0) }
        })
    }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.title = "Выбрать папку с музыкой"
        panel.directoryURL = folder
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url { setFolder(url) }
    }

    static func pickImage(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Выбрать"
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    func setFolder(_ url: URL) {
        guard folder != url else { return }
        folder = url
        UserDefaults.standard.set(url, forKey: "musicFolder")
        indexedTracks = []
        embeddedArtworkByID = [:]
        artworkOverrides = [:]
        updateTracks()
        refresh()
    }

    func addPlaylist(_ name: String, track: Track? = nil) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let playlist = Playlist(name: name, trackIDs: track.map { [$0.id] } ?? [])
        playlists.append(playlist)
        return playlist.id
    }

    func add(_ trackID: String, to id: UUID) -> Bool {
        guard byID[trackID] != nil, let index = playlists.firstIndex(where: { $0.id == id }),
              !playlists[index].trackIDs.contains(trackID) else { return false }
        playlists[index].trackIDs.append(trackID)
        return true
    }

    func edit(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[index])
    }

    func setPlaylistCover(_ id: UUID, from url: URL) throws {
        guard playlists.contains(where: { $0.id == id }) else { return }
        playlistCovers[id] = try Self.storeImage(from: url, at: Self.coverURL(id))
    }

    func customArtwork(for target: ArtworkTarget) -> Data? {
        artworkOverrides[target]
    }

    func albumArtwork(for tracks: [Track]) -> Data? {
        tracks.lazy.compactMap { self.embeddedArtworkByID[$0.id] }.first
            ?? tracks.lazy.compactMap(\.artwork).first
    }

    func setArtwork(for target: ArtworkTarget, from url: URL?) throws {
        let file = Self.artworkFolder.appending(path: Self.artworkName(target))
        if let url {
            artworkOverrides[target] = try Self.storeImage(from: url, at: file)
        } else {
            try Self.removeImage(at: file)
            artworkOverrides[target] = nil
        }
        updateTracks()
    }

    private func loadArtworkOverrides() {
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.artworkFolder.path)) ?? [])
        var overrides: [ArtworkTarget: Data] = [:]
        if !files.isEmpty {
            let tracks = allIndexedTracks
            var targets = Set(tracks.map { ArtworkTarget.track($0.id) })
            targets.formUnion(tracks.lazy.filter { !$0.artist.isEmpty }.map { .artist($0.artist) })
            for target in targets {
                let name = Self.artworkName(target)
                if files.contains(name) {
                    overrides[target] = try? Data(contentsOf: Self.artworkFolder.appending(path: name))
                }
            }
        }
        artworkOverrides = overrides
    }

    private static func artworkName(_ target: ArtworkTarget) -> String {
        let prefix: String
        let value: String
        switch target {
        case .track(let path): (prefix, value) = ("track", path)
        case .artist(let name): (prefix, value) = ("artist", name.precomposedStringWithCanonicalMapping)
        }
        let digits = Array("0123456789abcdef".utf8)
        let bytes = SHA256.hash(data: Data(value.utf8)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0xf)]] }
        let hash = String(decoding: bytes, as: UTF8.self)
        return "\(prefix)-\(hash).jpg"
    }

    private static func storeImage(from url: URL, at file: URL) throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 768
        ]
        let data = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.88
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cover = data as Data
        try cover.write(to: file, options: .atomic)
        return cover
    }

    func removePlaylistCover(_ id: UUID) throws {
        try Self.removeImage(at: Self.coverURL(id))
        playlistCovers[id] = nil
    }

    private static func removeImage(at file: URL) throws {
        do {
            try FileManager.default.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            // The file may already have been removed in Finder.
        }
    }

    func removePlaylist(_ id: UUID) throws {
        try removePlaylistCover(id)
        playlists.removeAll { $0.id == id }
    }

    private static func coverURL(_ id: UUID) -> URL {
        coverFolder.appending(path: id.uuidString + ".jpg")
    }
}
