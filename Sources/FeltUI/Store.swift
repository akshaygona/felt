import Foundation
import Observation
import PokerKit

/// Everything the app remembers, kept as JSON files in the app's Documents folder. The folder is visible in the
/// Files app, so copying it is a full backup.
@MainActor @Observable
public final class Store {
    public private(set) var presets: [TableSetup] = []
    /// Newest first.
    public private(set) var sessions: [Session] = []
    /// Every graded practice decision, oldest first.
    public private(set) var answers: [Answer] = []
    /// Set when a file could not be read or written, so a screen can say so.
    public var problem: String?

    private let folder: URL
    private var sessionFolder: URL { folder.appending(path: "sessions") }
    private var presetFile: URL { folder.appending(path: "presets.json") }
    private var answerFile: URL { folder.appending(path: "practice.jsonl") }

    public init(folder: URL = .documentsDirectory) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: sessionFolder, withIntermediateDirectories: true)
        presets = read(presetFile) ?? []
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionFolder, includingPropertiesForKeys: nil)) ?? []
        sessions = files.filter { $0.pathExtension == "json" }.compactMap { read($0) }.sorted { $0.start > $1.start }
        let decoder = JSONDecoder()
        answers = ((try? Data(contentsOf: answerFile)) ?? Data()).split(separator: UInt8(ascii: "\n"))
            .compactMap { try? decoder.decode(Answer.self, from: Data($0)) }
    }

    public func save(_ preset: TableSetup) {
        if let index = presets.firstIndex(where: { $0.id == preset.id }) { presets[index] = preset } else { presets.append(preset) }
        write(presets, to: presetFile)
    }

    public func delete(_ preset: TableSetup) {
        presets.removeAll { $0.id == preset.id }
        write(presets, to: presetFile)
    }

    public func save(_ session: Session) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) { sessions[index] = session } else { sessions.append(session) }
        sessions.sort { $0.start > $1.start }
        write(session, to: file(session))
    }

    public func delete(_ session: Session) {
        sessions.removeAll { $0.id == session.id }
        attempt { try FileManager.default.removeItem(at: file(session)) }
    }

    public func add(_ answer: Answer) {
        answers.append(answer)
        attempt {
            let line = try JSONEncoder().encode(answer) + Data("\n".utf8)
            try? Data().write(to: answerFile, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: answerFile)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        }
    }

    private func file(_ session: Session) -> URL { sessionFolder.appending(path: "\(session.id).json") }

    private func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            // Keep the unreadable file under another name instead of overwriting it on the next save.
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable"))
            problem = "\(url.lastPathComponent) could not be read. It was kept as \(url.lastPathComponent).unreadable."
            return nil
        }
    }

    private func write(_ value: some Encodable, to url: URL) {
        attempt { try JSONEncoder().encode(value).write(to: url, options: .atomic) }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = "Could not save: \(error.localizedDescription)" }
    }
}
