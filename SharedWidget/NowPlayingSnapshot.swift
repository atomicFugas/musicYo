import AppIntents
import Foundation
import WidgetKit

struct NowPlayingSnapshot: Codable {
    let title: String
    let subtitle: String
    let artwork: Data?

    static let kind = "dev.localmusic.now-playing"
    static let appURL = URL(string: "localmusic://now-playing")!

    private static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "LocalMusicWidgetGroup") as? String,
              !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "now-playing.json")
    }

    static func load() -> Self? {
        guard let file, let bytes = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }

    static func publish(_ state: Self?) {
        guard let file, let bytes = try? JSONEncoder().encode(state) else { return }
        do {
            try bytes.write(to: file, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        } catch {
            NSLog("LocalMusic: Widget state could not be written: %@", error.localizedDescription)
        }
    }
}

enum TrackDirection: String, AppEnum {
    case previous, next

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Направление" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.previous: "Предыдущий", .next: "Следующий"]
    }
}

@MainActor
enum WidgetActions {
    static var skip: ((TrackDirection) -> Void)?
}

struct SkipTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Переключить трек" }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Направление")
    var direction: TrackDirection

    init() {}

    init(_ direction: TrackDirection) {
        self.direction = direction
    }

    @MainActor func perform() async throws -> some IntentResult {
        WidgetActions.skip?(direction)
        return .result()
    }
}
