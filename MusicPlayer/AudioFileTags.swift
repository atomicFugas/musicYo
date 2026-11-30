import AudioToolbox
import Foundation

struct AudioFileTags {
    var title: String?
    var artist: String?
    var album: String?
    var genre: String?
    var track: String?
    var disc: String?

    static func read(_ url: URL) -> Self {
        var audioFile: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile) == noErr,
              let audioFile else { return Self() }
        defer { AudioFileClose(audioFile) }
        var storage: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout.size(ofValue: storage))
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyInfoDictionary, &size, &storage) == noErr,
              let tags = storage?.takeRetainedValue() as? [String: Any] else { return Self() }
        func value(_ name: String) -> String? {
            let raw = tags[name]
            let result = (raw as? String ?? (raw as? NSNumber)?.stringValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return result?.isEmpty == false ? result : nil
        }
        return Self(title: value(kAFInfoDictionary_Title), artist: value(kAFInfoDictionary_Artist),
                    album: value(kAFInfoDictionary_Album), genre: value(kAFInfoDictionary_Genre),
                    track: value(kAFInfoDictionary_TrackNumber), disc: value("disc number"))
    }
}
