import Foundation

public struct ScriptStore: Sendable {
    // Compact JSON leaves room for 100,000 events, escaped text and document metadata.
    static let maximumBytes = 32 * 1024 * 1024
    static let maximumTextBytes = 8 * 1024 * 1024
    public let directory: URL
    public init(
        directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MetalCast/autoclick")
    ) {
        self.directory = directory
    }
    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    public func load() throws -> (documents: [AutoScriptDocument], errors: [String]) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var docs: [AutoScriptDocument] = []
        var errors: [String] = []
        for file in files where file.pathExtension == "json" {
            do {
                let doc = try read(file)
                guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) == doc.id else {
                    throw ScriptError("文件名与脚本 ID 不符")
                }
                docs.append(doc)
            } catch { errors.append("\(file.lastPathComponent)：\(error.localizedDescription)") }
        }
        return (docs.sorted { $0.updatedAt > $1.updatedAt }, errors)
    }
    public func read(_ file: URL) throws -> AutoScriptDocument {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let limit = Self.maximumBytes
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ScriptError("脚本超过 32 MiB") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let doc = try decoder.decode(AutoScriptDocument.self, from: data)
        _ = try doc.script(orientation: .portrait)
        return doc
    }
    public func save(_ doc: AutoScriptDocument, to destination: URL? = nil) throws {
        _ = try doc.script(orientation: .portrait)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(doc)
        guard data.count <= Self.maximumBytes else { throw ScriptError("脚本超过 32 MiB") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: destination ?? url(doc.id), options: .atomic)
    }
    public func remove(_ id: UUID) throws { try FileManager.default.removeItem(at: url(id)) }
}
