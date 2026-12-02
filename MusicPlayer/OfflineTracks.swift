import Foundation

enum OfflineTracks {
    static let folder = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "dev.localmusic.player", directoryHint: .isDirectory)
        .appending(path: "Downloads", directoryHint: .isDirectory)

    static func url(for stream: MusicStream) -> URL {
        folder.appending(path: "\(stream.service.rawValue)-\(stream.trackID).mp3", directoryHint: .notDirectory)
    }

    static func owns(_ url: URL) -> Bool {
        url.isFileURL && url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
    }

    static func yandexTrackID(at url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent
        let prefix = "yandex-"
        guard name.hasPrefix(prefix), owns(url) else { return nil }
        let id = String(name.dropFirst(prefix.count))
        return YandexMusicAPI.isTrackID(id) ? id : nil
    }

    static func save(_ track: Track, from audioURL: URL, api: YandexMusicAPI) async throws -> Track {
        guard let stream = track.stream else { throw CocoaError(.fileWriteInvalidFileName) }
        async let cover = loadCover(stream.coverURL)
        async let lyrics = try? api.lyrics(for: stream.trackID)
        let (download, response) = try await YandexMusicAPI.downloadAudio(audioURL)
        defer { try? FileManager.default.removeItem(at: download) }
        try YandexMusicAPI.check(response)
        let artwork = try await cover
        let songText = await lyrics
        try Task.checkCancellation()

        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appending(path: ".\(UUID().uuidString).mp3")
        defer { try? manager.removeItem(at: temporary) }
        try writeMP3(from: download, to: temporary, track: track, artwork: artwork, lyrics: songText)
        guard let saved = await LibraryIndexer.read(temporary), saved.codec == "MP3" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        let destination = url(for: stream)
        do { try manager.moveItem(at: temporary, to: destination) }
        catch CocoaError.fileWriteFileExists {
            guard let existing = await LibraryIndexer.read(destination) else { throw CocoaError(.fileReadCorruptFile) }
            return existing
        }
        return Track(url: destination, title: saved.title, artist: saved.artist, album: saved.album, genre: saved.genre,
                     disc: saved.disc, number: saved.number, duration: saved.duration, codec: saved.codec,
                     artwork: saved.artwork)
    }

    private static func loadCover(_ url: URL?) async throws -> Data? {
        guard let url else { return nil }
        return try await YandexMusicAPI.artwork(url, size: 600)
    }

    static func writeMP3(from source: URL, to destination: URL, track: Track, artwork: Data?, lyrics: String?) throws {
        var tags = Data()
        func utf16(_ value: String) -> Data {
            Data([0xff, 0xfe]) + Data(value.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
        }
        func text(_ name: String, _ value: String) {
            guard !value.isEmpty else { return }
            appendFrame(name, Data([1]) + utf16(value), to: &tags)
        }
        text("TIT2", track.title)
        text("TPE1", track.artist)
        text("TALB", track.album)
        text("TCON", track.genre ?? "")
        if track.number != Int.max { text("TRCK", String(track.number)) }
        if track.disc > 0 { text("TPOS", String(track.disc)) }
        if let lyrics, !lyrics.isEmpty {
            let payload = Data([1]) + Data("und".utf8) + utf16("") + Data([0, 0]) + utf16(lyrics)
            appendFrame("USLT", payload, to: &tags)
        }
        if let artwork {
            let picture = Data([0]) + Data("image/jpeg".utf8) + Data([0, 3, 0]) + artwork
            appendFrame("APIC", picture, to: &tags)
        }
        var header = Data([0x49, 0x44, 0x33, 3, 0, 0])
        header.append(contentsOf: [21, 14, 7, 0].map { UInt8((tags.count >> $0) & 0x7f) })

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let first = [UInt8](try input.read(upToCount: 10) ?? Data())
        var skip = 0
        if first.count == 10, first.prefix(3).elementsEqual([0x49, 0x44, 0x33]) {
            guard first[6...9].allSatisfy({ $0 < 0x80 }) else { throw CocoaError(.fileReadCorruptFile) }
            skip = 10 + first[6...9].reduce(0) { ($0 << 7) | Int($1) }
            if first[3] == 4, first[5] & 0x10 != 0 { skip += 10 }
        }
        guard UInt64(skip) < size else { throw CocoaError(.fileReadCorruptFile) }
        try input.seek(toOffset: UInt64(skip))

        try header.write(to: destination, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        try output.write(contentsOf: tags)
        while let bytes = try input.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: bytes)
        }
    }

    private static func appendFrame(_ id: String, _ payload: Data, to tags: inout Data) {
        tags.append(contentsOf: id.utf8)
        tags.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: payload.count >> $0) })
        tags.append(contentsOf: [0, 0])
        tags.append(payload)
    }
}
