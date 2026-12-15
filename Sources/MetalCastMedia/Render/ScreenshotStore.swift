import Foundation

public enum ScreenshotStore {
    public static func write(_ png: Data, to directory: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "MetalCast_\(formatter.string(from: date))"
        for index in 1...999 {
            let suffix = index == 1 ? "" : " (\(index))"
            let url = directory.appendingPathComponent("\(name)\(suffix).png")
            do {
                try png.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
