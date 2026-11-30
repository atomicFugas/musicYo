import Foundation

enum FLACArtwork {
    static func read(_ url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard (try? file.read(upToCount: 4)) == Data("fLaC".utf8) else { return nil }
        var fallback: Data?
        for _ in 0..<256 {
            guard let header = try? file.read(upToCount: 4), header.count == 4 else { break }
            let kind = header[0] & 0x7f
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            if kind == 6, let block = try? file.read(upToCount: length), block.count == length,
               let picture = picture(in: block) {
                if picture.type == 3 { return picture.data }
                if fallback == nil { fallback = picture.data }
            } else if kind != 6 {
                guard let offset = try? file.offset(),
                      (try? file.seek(toOffset: offset + UInt64(length))) != nil else { break }
            }
            if header[0] & 0x80 != 0 { break }
        }
        return fallback
    }

    private static func picture(in block: Data) -> (type: Int, data: Data)? {
        var offset = block.startIndex
        func range(_ count: Int) -> Range<Int>? {
            guard count <= block.endIndex - offset else { return nil }
            let result = offset..<(offset + count)
            offset += count
            return result
        }
        func integer() -> Int? {
            range(4).map { block[$0].reduce(0) { ($0 << 8) | Int($1) } }
        }
        guard let type = integer(), let mimeSize = integer(), let mime = range(mimeSize),
              block[mime] != Data("-->".utf8), let descriptionSize = integer(),
              range(descriptionSize) != nil, range(16) != nil,
              let size = integer(), size > 0, let image = range(size) else { return nil }
        return (type, block.subdata(in: image))
    }
}
