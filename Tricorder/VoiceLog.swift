import Foundation
import AVFoundation

struct VoiceLine: Codable, Equatable {
    let start: Double
    var end: Double
    var text: String

    static func group(_ words: [VoiceLine]) -> [VoiceLine] {
        var lines: [VoiceLine] = []
        for word in words where word.start.isFinite && word.end.isFinite && word.start >= 0 && word.end >= word.start {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = lines.last, word.start > last.start,
               word.start - last.end < 0.85, word.start - last.start < 5,
               last.text.count < 65, !".?!。！？".contains(last.text.last ?? " ") {
                let separator = word.text.first?.isWhitespace == true ? " " : ""
                lines[lines.count - 1].text += separator + text
                lines[lines.count - 1].end = max(last.end, word.end)
            } else if let last = lines.last, last.start == word.start {
                lines[lines.count - 1].text += word.text
                lines[lines.count - 1].end = max(last.end, word.end)
            } else {
                lines.append(VoiceLine(start: word.start, end: word.end, text: text))
            }
        }
        return lines
    }

    static func index(at time: Double, in lines: [VoiceLine]) -> Int? {
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : nil
    }
}

struct VoiceClip: Identifiable, Codable {
    let id: UUID
    let date: Date
    let duration: Double
    var language: String
    var lines: [VoiceLine] = []

    var title: String { date.formatted(date: .abbreviated, time: .standard) }
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

struct VoiceLibrary {
    let folder: URL

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Tricorder/Voice", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    func prepare() throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
    }

    func audio(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".m4a") }
    private func metadata(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    func store(_ clip: VoiceClip) throws {
        try JSONEncoder().encode(clip).write(to: metadata(clip.id), options: .atomic)
    }

    func load() throws -> [VoiceClip] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
        return urls.compactMap { url -> VoiceClip? in
            guard url.pathExtension == "m4a",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            if let data = try? Data(contentsOf: metadata(id)),
               let clip = try? JSONDecoder().decode(VoiceClip.self, from: data), clip.id == id { return clip }
            // Retain playable audio even if the app was interrupted before writing its index.
            guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
            let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            return VoiceClip(id: id, date: date ?? Date(), duration: Double(file.length) / file.processingFormat.sampleRate,
                             language: VoiceLanguage.preferred)
        }.sorted { $0.date > $1.date }
    }

    func remove(_ id: UUID) throws {
        let files = FileManager.default
        if files.fileExists(atPath: metadata(id).path) { try files.removeItem(at: metadata(id)) }
        try files.removeItem(at: audio(id))
    }
}

enum VoiceLanguage {
    static let choices = [("en-US", "English (US)"), ("zh-CN", "普通话"), ("en-GB", "English (UK)"),
                          ("zh-HK", "粵語"), ("ja-JP", "日本語"), ("ko-KR", "한국어"), ("fr-FR", "Français"),
                          ("de-DE", "Deutsch"), ("es-ES", "Español")]
    static var preferred: String {
        let language = Locale.preferredLanguages.first ?? "en-US"
        if language.hasPrefix("zh-Hant-HK") { return "zh-HK" }
        return choices.first { language.hasPrefix($0.0) }?.0 ??
            choices.first { language.prefix(2) == $0.0.prefix(2) }?.0 ?? "en-US"
    }
}
