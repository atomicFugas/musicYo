import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Track: Identifiable, Codable, Sendable {
    let url: URL
    let title: String
    let artist: String
    let album: String
    let genre: String?
    let disc: Int
    let number: Int
    let duration: Double
    let codec: String?
    var artwork: Data?
    var stream: MusicStream? = nil

    var id: String { stream?.id ?? url.path }
    var format: String { codec ?? url.pathExtension.uppercased() }
    var subtitle: String { [artist, album].filter { !$0.isEmpty }.joined(separator: " · ") }

    func matches(_ query: String) -> Bool {
        [title, artist, album, genre ?? "", url.deletingPathExtension().lastPathComponent]
            .contains { $0.localizedStandardContains(query) }
    }
}

enum MusicService: String, Codable, Sendable {
    case yandex, spotify

    var name: String {
        switch self {
        case .yandex: "Яндекс Музыка"
        case .spotify: "Spotify"
        }
    }
}

struct MusicStream: Codable, Sendable {
    let service: MusicService
    let trackID: String
    let coverURL: URL?

    var id: String { "\(service.rawValue):\(trackID)" }
}

struct Playlist: Identifiable, Codable {
    var id = UUID()
    var name: String
    var trackIDs: [String] = []
}

enum SearchSelection: Identifiable, Codable {
    case track(String)
    case artist(String)
    case playlist(UUID)
    case yandexTrack(Track)
    case yandexArtist(YandexMusicAPI.SearchArtist)
    case yandexPlaylist(YandexMusicAPI.Recommendation)

    var id: String {
        switch self {
        case .track(let path):
            OfflineTracks.yandexTrackID(at: URL(fileURLWithPath: path)).map { "track:yandex:\($0)" } ?? "track:\(path)"
        case .artist(let name): "artist:\(name)"
        case .playlist(let id): "playlist:\(id)"
        case .yandexTrack(let track): "track:\(track.id)"
        case .yandexArtist(let artist): "yandex-artist:\(artist.id)"
        case .yandexPlaylist(let playlist): "yandex-playlist:\(playlist.id)"
        }
    }
}

enum ArtworkTarget: Hashable, Sendable {
    case track(String)
    case artist(String)
}

struct LibraryScan: Sendable {
    let tracks: [Track]
    let unreadable: Int
}

enum LibraryIndexer {
    private static let extensions: Set<String> = ["mp3", "aac", "m4a", "alac", "flac", "wav", "aiff", "aif", "aifc", "caf"]
    private static let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey]

    static func scan(_ folder: URL) async throws -> LibraryScan {
        let manager = FileManager.default
        guard let children = manager.enumerator(
            at: folder, includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { throw CocoaError(.fileReadNoPermission) }
        var tracks: [Track] = []
        var unreadable = 0
        while let url = children.nextObject() as? URL {
            try Task.checkCancellation()
            guard extensions.contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: resourceKeys).isRegularFile) == true else { continue }
            if let track = await read(url) {
                tracks.append(track)
            } else {
                unreadable += 1
            }
        }
        return LibraryScan(tracks: tracks.sorted {
            let comparison = $0.title.localizedStandardCompare($1.title)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }, unreadable: unreadable)
    }

    static func read(_ url: URL) async -> Track? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.metadata)) ?? []
        let common = (try? await asset.load(.commonMetadata)) ?? []
        let title = await string(in: common, matching: [.commonIdentifierTitle])
        let artist = await string(in: common, matching: [.commonIdentifierArtist, .commonIdentifierCreator])
        let album = await string(in: common, matching: [.commonIdentifierAlbumName])
        let genre = await string(in: metadata, matching: [
            .id3MetadataContentType, .iTunesMetadataUserGenre, .quickTimeMetadataGenre
        ])
        let number = await string(in: metadata, matching: [.id3MetadataTrackNumber])
        let disc = await string(in: metadata, matching: [.id3MetadataPartOfASet])
        let commonArtwork = try? await common.first { $0.commonKey == .commonKeyArtwork }?.load(.dataValue)
        let rawArtwork = commonArtwork ?? (url.pathExtension.lowercased() == "flac" ? FLACArtwork.read(url) : nil)
        let artwork = rawArtwork.flatMap { thumbnail($0) }
        let containerTags = AudioFileTags.read(url)
        return Track(
            url: url, title: title ?? containerTags.title ?? url.deletingPathExtension().lastPathComponent,
            artist: artist ?? containerTags.artist ?? "", album: album ?? containerTags.album ?? "",
            genre: genre ?? containerTags.genre,
            disc: partNumber(disc ?? containerTags.disc) ?? 1,
            number: partNumber(number ?? containerTags.track) ?? Int.max,
            duration: Double(file.length) / file.processingFormat.sampleRate,
            codec: codecName(file.fileFormat.streamDescription.pointee.mFormatID),
            artwork: artwork
        )
    }

    static func lyrics(for url: URL) async -> String? {
        let textURL = url.deletingPathExtension().appendingPathExtension("txt")
        if let text = try? String(contentsOf: textURL, encoding: .utf8) {
            let lyrics = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !lyrics.isEmpty { return lyrics }
        }

        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.metadata)) ?? []
        return await string(in: metadata, matching: [.id3MetadataUnsynchronizedLyric, .iTunesMetadataLyrics])
    }

    private static func string(in metadata: [AVMetadataItem], matching identifiers: [AVMetadataIdentifier]) async -> String? {
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                if let value = try? await item.load(.stringValue) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                    if !trimmed.isEmpty { return trimmed }
                }
            }
        }
        return nil
    }

    private static func partNumber(_ value: String?) -> Int? {
        value?.split(separator: "/").first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func codecName(_ id: AudioFormatID) -> String? {
        switch id {
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "AAC"
        case kAudioFormatMPEGLayer3: "MP3"
        default: nil
        }
    }

    static func thumbnail(_ data: Data, maxSize: Int = 320) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSize,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return encoded as Data
    }
}
