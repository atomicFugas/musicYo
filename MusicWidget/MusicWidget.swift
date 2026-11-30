import AppKit
import SwiftUI
import WidgetKit

private struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let track: NowPlayingSnapshot?
}

private struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: .now, track: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(NowPlayingEntry(date: .now, track: NowPlayingSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        completion(Timeline(entries: [NowPlayingEntry(date: .now, track: NowPlayingSnapshot.load())], policy: .never))
    }
}

@main
struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NowPlayingSnapshot.kind, provider: NowPlayingProvider()) { entry in
            VStack(alignment: .leading, spacing: 5) {
                if let bytes = entry.track?.artwork, let image = NSImage(data: bytes) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: 53, height: 53).clipShape(.rect(cornerRadius: 7))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                        .frame(width: 53, height: 53)
                        .background(.quaternary, in: .rect(cornerRadius: 7))
                }
                Text(entry.track?.title ?? "Ничего не играет").font(.headline).lineLimit(1)
                if let subtitle = entry.track?.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                HStack {
                    Button(intent: SkipTrackIntent(.previous)) {
                        Image(systemName: "backward.fill").accessibilityLabel("Предыдущий трек")
                    }
                    Spacer()
                    Button(intent: SkipTrackIntent(.next)) {
                        Image(systemName: "forward.fill").accessibilityLabel("Следующий трек")
                    }
                }
                .buttonStyle(.plain)
                .disabled(entry.track == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .containerBackground(for: .widget) {
                LinearGradient(colors: [.purple.opacity(0.24), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .widgetURL(NowPlayingSnapshot.appURL)
        }
        .configurationDisplayName("Сейчас играет")
        .description("Обложка и переключение треков локальной медиатеки.")
        .supportedFamilies([.systemSmall])
    }
}
