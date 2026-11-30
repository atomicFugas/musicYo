import Foundation

@MainActor
final class YandexWaveSession {
    private struct TrackBatch {
        let sessionID: String
        let batchID: String?
    }

    private let api: YandexMusicAPI
    private let seed: String
    private let isAuthorized: () -> Bool
    private let onTrackStarted: (String) -> Void
    private var sessionID: String?
    private var recent: [String]
    private var batches: [String: TrackBatch] = [:]
    private var startedSessions: Set<String> = []
    private var feedbackTask: Task<Void, Never>?

    init(api: YandexMusicAPI, seed: String, recent: [String],
         isAuthorized: @escaping () -> Bool, onTrackStarted: @escaping (String) -> Void) {
        self.api = api
        self.seed = seed
        self.isAuthorized = isAuthorized
        self.onTrackStarted = onTrackStarted
        var seen: Set<String> = []
        self.recent = Array(recent.reversed().filter { seen.insert($0).inserted }.prefix(50).reversed())
    }

    var continuation: Playback.WaveContinuation {
        Playback.WaveContinuation(next: { try await self.next() }, report: { self.report($0) })
    }

    func next(allowRepeats: Bool = false) async throws -> [Track] {
        await feedbackTask?.value
        var fallback: (YandexMusicAPI.Wave, String)?
        for _ in 0..<3 {
            try Task.checkCancellation()
            guard isAuthorized() else { throw YandexMusicAPI.Failure.authorization }
            let batch: YandexMusicAPI.Wave
            do {
                if let sessionID {
                    batch = try await api.nextWave(sessionID: sessionID, recent: recent)
                } else {
                    batch = try await api.wave(seed: seed, recent: recent)
                }
            } catch {
                if fallback != nil { break }
                throw error
            }

            try Task.checkCancellation()
            guard isAuthorized() else { throw YandexMusicAPI.Failure.authorization }
            if batch.unknownSession == true || batch.terminated == true {
                sessionID = nil
                continue
            }
            sessionID = batch.radioSessionId ?? sessionID
            guard let sessionID else { continue }
            var seen = Set(recent)
            let fresh = batch.tracks.filter { track in
                track.stream.map { seen.insert($0.trackID).inserted } == true
            }
            if !fresh.isEmpty { return accept(fresh, batch: batch, sessionID: sessionID) }
            if allowRepeats, fallback == nil, !batch.tracks.isEmpty { fallback = (batch, sessionID) }
        }

        try Task.checkCancellation()
        guard isAuthorized() else { throw YandexMusicAPI.Failure.authorization }
        if let (batch, fallbackSessionID) = fallback {
            sessionID = fallbackSessionID
            var seen: Set<String> = []
            let tracks = batch.tracks.filter { $0.stream.map { seen.insert($0.trackID).inserted } == true }
            return accept(tracks, batch: batch, sessionID: fallbackSessionID)
        }
        throw YandexMusicAPI.Failure.empty
    }

    private func accept(_ tracks: [Track], batch: YandexMusicAPI.Wave, sessionID: String) -> [Track] {
        let ids = tracks.compactMap { $0.stream?.trackID }
        let newIDs = Set(ids)
        recent = Array((recent.filter { !newIDs.contains($0) } + ids).suffix(50))
        for id in ids { batches[id] = TrackBatch(sessionID: sessionID, batchID: batch.batchId) }
        let retainedIDs = Set(recent)
        batches = batches.filter { retainedIDs.contains($0.key) || newIDs.contains($0.key) }
        return tracks
    }

    private func report(_ event: Playback.WaveContinuation.Event) {
        let now = Date()
        switch event {
        case .started(let track):
            guard let id = YandexMusic.waveID(track), let batch = batches[id], isAuthorized() else { return }
            onTrackStarted(id)
            var events: [YandexMusicAPI.WaveFeedback] = []
            if startedSessions.insert(batch.sessionID).inserted {
                events.append(.init(event: .init(type: "radioStarted", timestamp: now), batchId: batch.batchID))
            }
            events.append(.init(event: .init(type: "trackStarted", timestamp: now, trackId: id), batchId: batch.batchID))
            send(events, sessionID: batch.sessionID)
        case .ended(let track, let seconds, let completed):
            guard let id = YandexMusic.waveID(track), let batch = batches[id], isAuthorized() else { return }
            let feedback = YandexMusicAPI.WaveFeedback.Event(type: completed ? "trackFinished" : "skip",
                                                            timestamp: now, trackId: id, totalPlayedSeconds: seconds)
            send([.init(event: feedback, batchId: batch.batchID)], sessionID: batch.sessionID)
        case .reaction(let track, let reaction, let seconds):
            guard let id = YandexMusic.waveID(track), let batch = batches[id], isAuthorized() else { return }
            let feedback = YandexMusicAPI.WaveFeedback.Event(type: reaction.rawValue, timestamp: now,
                                                            trackId: id, totalPlayedSeconds: seconds)
            send([.init(event: feedback, batchId: batch.batchID)], sessionID: batch.sessionID)
        }
    }

    private func send(_ events: [YandexMusicAPI.WaveFeedback], sessionID: String) {
        let previous = feedbackTask
        let api = api
        let isAuthorized = isAuthorized
        feedbackTask = Task {
            await previous?.value
            guard isAuthorized() else { return }
            try? await api.reportWave(sessionID: sessionID, events: events)
        }
    }
}
