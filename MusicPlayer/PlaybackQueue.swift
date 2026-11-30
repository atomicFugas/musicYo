import Foundation

enum RepeatMode: CaseIterable {
    case off, all, one

    var symbol: String { self == .one ? "repeat.1" : "repeat" }
    var label: String {
        switch self {
        case .off: "Повтор выключен"
        case .all: "Повтор очереди"
        case .one: "Повтор трека"
        }
    }

    mutating func cycle() {
        switch self {
        case .off: self = .all
        case .all: self = .one
        case .one: self = .off
        }
    }
}

struct PlaybackQueue {
    private(set) var source: [Track] = []
    private(set) var shuffle = false
    private var displayOrder: [String] = []
    private var forward: [String] = []
    private var priority: [String] = []
    private var history: [String] = []
    private var currentID: String?
    private var lookup: [String: Track] = [:]

    mutating func start(_ tracks: [Track], at track: Track, shuffled: Bool) {
        source = tracks
        lookup = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { track, _ in track })
        currentID = track.id
        history = []
        priority = []
        shuffle = shuffled
        rebuildForward()
        rebuildDisplayOrder()
    }

    mutating func toggleShuffle() {
        shuffle.toggle()
        rebuildForward()
        rebuildDisplayOrder()
    }

    @discardableResult
    mutating func append(_ tracks: [Track]) -> Bool {
        var ids: [String] = []
        for track in tracks where lookup[track.id] == nil {
            lookup[track.id] = track
            source.append(track)
            ids.append(track.id)
        }
        displayOrder.append(contentsOf: ids)
        forward.insert(contentsOf: ids.reversed(), at: 0)
        return !ids.isEmpty
    }

    mutating func trimHistory(keeping count: Int) {
        let keep = Set(history.suffix(count)).union(forward).union(priority).union([currentID].compactMap { $0 })
        history = Array(history.suffix(count))
        source.removeAll { !keep.contains($0.id) }
        displayOrder.removeAll { !keep.contains($0) }
        lookup = lookup.filter { keep.contains($0.key) }
    }

    var next: Track? { (priority.last ?? forward.last).flatMap { lookup[$0] } }
    var previous: Track? { history.last.flatMap { lookup[$0] } }
    var tracks: [Track] { displayOrder.compactMap { lookup[$0] } }

    mutating func updateArtwork(from tracks: [String: Track]) {
        // Order, history and priority are stored as track identifiers.
        for id in Array(lookup.keys) {
            if let track = tracks[id] { lookup[id]?.artwork = track.artwork }
        }
    }

    func next(repeating: Bool) -> Track? {
        if let next { return next }
        guard repeating else { return nil }
        return repeatOrder.first.flatMap { lookup[$0] }
    }

    mutating func playNext(_ track: Track) {
        guard track.id != currentID else { return }
        lookup[track.id] = track
        priority.removeAll { $0 == track.id }
        forward.removeAll { $0 == track.id }
        priority.append(track.id)
        displayOrder.removeAll { $0 == track.id }
        let index = currentID.flatMap { displayOrder.firstIndex(of: $0) }
        displayOrder.insert(track.id, at: index.map { $0 + 1 } ?? 0)
    }

    mutating func select(_ track: Track) {
        guard let index = displayOrder.firstIndex(of: track.id), track.id != currentID else { return }
        rememberCurrent()
        currentID = track.id
        priority.removeAll { $0 == track.id }
        let prioritized = Set(priority)
        forward = displayOrder.dropFirst(index + 1).filter { !prioritized.contains($0) }.reversed()
    }

    @discardableResult
    mutating func advance(repeating: Bool = false) -> Track? {
        guard let track = next(repeating: repeating) else { return nil }
        let wrapped = forward.isEmpty && priority.isEmpty
        if !priority.isEmpty { priority.removeLast() }
        else if !forward.isEmpty { forward.removeLast() }
        if wrapped {
            history = Array(history.suffix(source.count))
            forward = Array(repeatOrder.dropFirst().reversed())
        }
        if currentID != track.id { rememberCurrent() }
        currentID = track.id
        return track
    }

    mutating func advanceToAutoplay(_ track: Track) {
        guard track.id != currentID else { return }
        lookup[track.id] = track
        if !displayOrder.contains(track.id) { displayOrder.append(track.id) }
        rememberCurrent()
        currentID = track.id
        history = Array(history.suffix(100))
    }

    mutating func remove(_ id: String) {
        source.removeAll { $0.id == id }
        displayOrder.removeAll { $0 == id }
        forward.removeAll { $0 == id }
        priority.removeAll { $0 == id }
        history.removeAll { $0 == id }
        lookup.removeValue(forKey: id)
    }

    mutating func rewind() {
        guard let id = history.popLast() else { return }
        if let currentID, lookup[currentID] != nil {
            forward.removeAll { $0 == currentID }
            priority.removeAll { $0 == currentID }
            priority.append(currentID)
        }
        currentID = id
    }

    private var repeatOrder: [String] {
        let sourceIDs = source.map(\.id)
        guard shuffle else { return sourceIDs }
        let included = Set(sourceIDs)
        let sequence = displayOrder.filter { included.contains($0) }
        if sequence.count > 1, sequence.first == currentID {
            return Array(sequence.dropFirst()) + Array(sequence.prefix(1))
        }
        return sequence
    }

    private mutating func rememberCurrent() {
        if let currentID, lookup[currentID] != nil { history.append(currentID) }
    }

    private mutating func rebuildDisplayOrder() {
        let sourceIDs = source.map(\.id)
        let remaining = Set(forward).union(priority)
        let fixedOrder = shuffle ? (displayOrder + sourceIDs).filter { !remaining.contains($0) }
                                 : sourceIDs + displayOrder
        displayOrder = fixedOrder + forward.reversed()
        displayOrder.removeAll { priority.contains($0) }
        let index = currentID.flatMap { displayOrder.firstIndex(of: $0) }
        displayOrder.insert(contentsOf: priority.reversed(), at: index.map { $0 + 1 } ?? 0)
        var seen = Set<String>()
        displayOrder = displayOrder.filter { seen.insert($0).inserted }
    }

    private mutating func rebuildForward() {
        guard let currentID else { return }
        let ids = source.map(\.id)
        if shuffle {
            let played = Set(history).union(priority).union([currentID])
            forward = ids.filter { !played.contains($0) }.shuffled()
        } else {
            let anchor = ids.firstIndex(of: currentID) ?? history.reversed().compactMap { ids.firstIndex(of: $0) }.first
            forward = ids.dropFirst(anchor.map { $0 + 1 } ?? 0).filter { !priority.contains($0) }.reversed()
        }
    }
}
