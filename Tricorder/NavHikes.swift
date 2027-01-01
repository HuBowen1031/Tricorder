import Foundation

struct Hike: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    let created: Date
    var finished = false
    var distance = 0.0
    var marks = 0
    var points = 0
    var markNames: [Int: String]?

    func markTitle(_ number: Int) -> String {
        let id = "M\(number)"
        return markNames?[number].map { id + " · " + $0 } ?? id
    }

    mutating func summarize(_ trail: Trail) {
        distance = trail.distance
        marks = trail.marks.count
        points = trail.samples.count
    }
}

// The legacy log keeps its exact bytes and becomes the first hike in place.
// Only the active log is read on launch. Index updates are atomic, never on
// each GPS sample. Opening the active log repairs a stale summary after a crash.
struct HikeArchive {
    private struct Index: Codable {
        var entries: [Hike] = []
        var selected: UUID?
        var legacy: UUID?
    }
    private var index = Index()
    private let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("hikes.json") }
    private var legacyURL: URL { folder.appendingPathComponent("current.jsonl") }
    var hikes: [Hike] { index.entries }
    var selected: Hike? { hikes.first { $0.id == index.selected } }
    private var files: FileManager { .default }

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Tricorder/Navigation")) {
        self.folder = folder
    }

    private func log(_ id: UUID) -> TrailLog {
        TrailLog(file: id == index.legacy ? legacyURL : folder.appendingPathComponent(id.uuidString + ".jsonl"))
    }

    private mutating func commit(_ next: Index) throws {
        try JSONEncoder().encode(next).write(to: indexURL, options: .atomic)
        index = next
    }

    mutating func load() throws -> Trail {
        var root = folder
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        if files.fileExists(atPath: indexURL.path) {
            index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
        } else {
            var initial = Index()
            if files.fileExists(atPath: legacyURL.path) {
                let original = try TrailLog(file: legacyURL).read()
                let date = original.samples.first?.date ?? original.marks.first?.date ?? Date()
                var hike = Hike(id: UUID(), name: "Saved hike", created: date)
                hike.summarize(original)
                initial.entries = [hike]
                initial.selected = hike.id
                initial.legacy = hike.id
            }
            try commit(initial)
        }
        guard let id = index.selected else { return Trail() }
        return try open(id)
    }

    mutating func create(_ name: String, now: Date = Date()) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hike = Hike(id: UUID(), name: title.isEmpty ? now.formatted(date: .abbreviated, time: .shortened) : title,
                        created: now)
        var next = index
        next.entries.insert(hike, at: 0)
        next.selected = hike.id
        try commit(next)
    }

    mutating func open(_ id: UUID) throws -> Trail {
        guard let i = hikes.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let source = log(id)
        if hikes[i].points + hikes[i].marks > 0 && !files.fileExists(atPath: source.file.path) {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let trail = try source.read()
        var next = index
        next.selected = id
        next.entries[i].summarize(trail)
        if next.selected != index.selected || next.entries[i] != hikes[i] { try commit(next) }
        return trail
    }

    func append(_ sample: NavFix) throws {
        guard let selected, !selected.finished else { throw CocoaError(.fileWriteNoPermission) }
        try log(selected.id).add(sample)
    }

    mutating func update(_ trail: Trail, name: String? = nil, finished: Bool? = nil) throws {
        guard let i = hikes.firstIndex(where: { $0.id == index.selected }) else { return }
        var next = index
        next.entries[i].summarize(trail)
        if let title = name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            next.entries[i].name = title
        }
        if let finished { next.entries[i].finished = finished }
        if next.entries[i] != hikes[i] { try commit(next) }
    }

    mutating func renameMark(_ number: Int, to name: String) throws {
        guard let i = hikes.firstIndex(where: { $0.id == index.selected }) else { return }
        var next = index
        var names = hikes[i].markNames ?? [:]
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[number] = value.isEmpty ? nil : String(value.prefix(36))
        next.entries[i].markNames = names
        try commit(next)
    }

    mutating func deleteSelected() throws {
        guard let id = index.selected else { return }
        let source = log(id)
        var next = index
        next.entries.removeAll { $0.id == id }
        next.selected = nil
        if next.legacy == id { next.legacy = nil }
        let previous = index
        try commit(next)
        do { try source.clear() }
        catch { try commit(previous); throw error }
    }
}
