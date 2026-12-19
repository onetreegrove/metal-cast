import Foundation

/// Pure-Swift APK icon extractor using `adb exec-out unzip -p` so we never
/// pull full multi-hundred-MB APKs and work cleanly with obfuscated resource names.
public enum APKIconParser {
    private struct Reader {
        let data: Data
        let base: Int
        var offset: Int

        init(_ data: Data, base: Int = 0) {
            self.data = data
            self.base = base
            self.offset = base
        }

        var remaining: Int { max(0, data.count - offset) }

        func u8(at pos: Int) -> UInt8? {
            guard pos >= 0, pos < data.count else { return nil }
            return data[data.startIndex + pos]
        }

        func u16(at pos: Int) -> UInt16? {
            guard pos >= 0, pos + 2 <= data.count else { return nil }
            return UInt16(data[data.startIndex + pos])
                | (UInt16(data[data.startIndex + pos + 1]) << 8)
        }

        func u32(at pos: Int) -> UInt32? {
            guard pos >= 0, pos + 4 <= data.count else { return nil }
            return UInt32(data[data.startIndex + pos])
                | (UInt32(data[data.startIndex + pos + 1]) << 8)
                | (UInt32(data[data.startIndex + pos + 2]) << 16)
                | (UInt32(data[data.startIndex + pos + 3]) << 24)
        }

        func slice(at pos: Int, count: Int) -> Data? {
            guard pos >= 0, count >= 0, pos + count <= data.count else { return nil }
            return data[(data.startIndex + pos)..<(data.startIndex + pos + count)]
        }
    }

    private struct StringPool {
        let strings: [String]

        static func parse(data: Data, chunkStart: Int) -> StringPool? {
            let r = Reader(data, base: chunkStart)
            guard let type = r.u16(at: chunkStart), type == 0x0001,
                  let headerSize = r.u16(at: chunkStart + 2), headerSize >= 28,
                  let chunkSize = r.u32(at: chunkStart + 4), chunkSize >= UInt32(headerSize),
                  let stringCount = r.u32(at: chunkStart + 8),
                  let flags = r.u32(at: chunkStart + 16),
                  let stringsStart = r.u32(at: chunkStart + 20) else { return nil }

            let count = Int(min(stringCount, 200_000))
            let isUTF8 = (flags & 0x0000_0100) != 0
            let offsetsBase = chunkStart + Int(headerSize)
            let poolDataBase = chunkStart + Int(stringsStart)
            let chunkEnd = min(data.count, chunkStart + Int(chunkSize))
            guard offsetsBase + count * 4 <= chunkEnd, poolDataBase <= chunkEnd else { return nil }

            var out: [String] = []
            out.reserveCapacity(count)
            for i in 0..<count {
                guard let rel = r.u32(at: offsetsBase + i * 4) else { out.append(""); continue }
                let pos = poolDataBase + Int(rel)
                if isUTF8 {
                    var p = pos
                    guard let b0 = r.u8(at: p) else { out.append(""); continue }
                    p += (b0 & 0x80) != 0 ? 2 : 1 // skip utf16 len
                    guard let l0 = r.u8(at: p) else { out.append(""); continue }
                    let byteLen: Int
                    if (l0 & 0x80) != 0, let l1 = r.u8(at: p + 1) {
                        byteLen = ((Int(l0) & 0x7F) << 8) | Int(l1)
                        p += 2
                    } else {
                        byteLen = Int(l0)
                        p += 1
                    }
                    if let bytes = r.slice(at: p, count: byteLen), let s = String(data: bytes, encoding: .utf8) {
                        out.append(s)
                    } else {
                        out.append("")
                    }
                } else {
                    var p = pos
                    guard let u0 = r.u16(at: p) else { out.append(""); continue }
                    let charLen: Int
                    if (u0 & 0x8000) != 0, let u1 = r.u16(at: p + 2) {
                        charLen = ((Int(u0) & 0x7FFF) << 16) | Int(u1)
                        p += 4
                    } else {
                        charLen = Int(u0)
                        p += 2
                    }
                    let byteLen = charLen * 2
                    if let bytes = r.slice(at: p, count: byteLen), let s = String(data: bytes, encoding: .utf16LittleEndian) {
                        out.append(s)
                    } else {
                        out.append("")
                    }
                }
            }
            return StringPool(strings: out)
        }
    }

    /// Finds the `@drawable`/`@mipmap` resource ID from `<application android:icon>` (or `roundIcon`).
    public static func parseApplicationIconResID(manifestData: Data) -> UInt32? {
        parseAXMLResourceRef(data: manifestData, targetElement: "application", attrIDs: [0x0101_0002, 0x0101_052c], attrNames: ["icon", "roundIcon"])
    }

    /// Finds the foreground drawable/mipmap resource ID from an Adaptive Icon XML.
    public static func parseAdaptiveIconForegroundResID(xmlData: Data) -> UInt32? {
        parseAXMLResourceRef(data: xmlData, targetElement: "foreground", attrIDs: [0x0101_0199], attrNames: ["drawable"])
    }

    private static func parseAXMLResourceRef(
        data: Data,
        targetElement: String,
        attrIDs: [UInt32],
        attrNames: [String]
    ) -> UInt32? {
        let r = Reader(data)
        guard let rootType = r.u16(at: 0), rootType == 0x0003,
              let rootHeader = r.u16(at: 2),
              let totalSize = r.u32(at: 4) else { return nil }
        let limit = min(data.count, Int(totalSize))
        var offset = Int(rootHeader)
        var pool: StringPool?
        var resMap: [UInt32] = []
        var bestByPriority: [Int: UInt32] = [:]

        while offset + 8 <= limit {
            guard let type = r.u16(at: offset),
                  let headerSize = r.u16(at: offset + 2),
                  let chunkSize = r.u32(at: offset + 4),
                  chunkSize >= 8 else { break }
            let nextOffset = offset + Int(chunkSize)
            if nextOffset > limit { break }

            if type == 0x0001 {
                pool = StringPool.parse(data: data, chunkStart: offset)
            } else if type == 0x0180 {
                let count = (Int(chunkSize) - Int(headerSize)) / 4
                resMap = (0..<max(0, count)).compactMap { r.u32(at: offset + Int(headerSize) + $0 * 4) }
            } else if type == 0x0102, let pool {
                // RES_XML_START_ELEMENT_TYPE
                let attrStartOffset = offset + Int(headerSize)
                guard let nameIdx = r.u32(at: offset + 20),
                      let attrStart = r.u16(at: offset + 24),
                      let attrSize = r.u16(at: offset + 26),
                      let attrCount = r.u16(at: offset + 28),
                      attrSize >= 20 else { offset = nextOffset; continue }
                let elemName = Int(nameIdx) < pool.strings.count ? pool.strings[Int(nameIdx)] : ""
                if elemName == targetElement {
                    let base = offset + 16 + Int(attrStart)
                    _ = attrStartOffset
                    for i in 0..<Int(attrCount) {
                        let ap = base + i * Int(attrSize)
                        guard ap + 20 <= nextOffset,
                              let aNameIdx = r.u32(at: ap + 4),
                              let valueType = r.u8(at: ap + 15),
                              let valueData = r.u32(at: ap + 16) else { continue }
                        guard valueType == 0x01, valueData != 0 else { continue } // TYPE_REFERENCE
                        let mappedID = Int(aNameIdx) < resMap.count ? resMap[Int(aNameIdx)] : 0
                        let attrName = Int(aNameIdx) < pool.strings.count ? pool.strings[Int(aNameIdx)] : ""
                        if let prio = attrIDs.firstIndex(of: mappedID) {
                            bestByPriority[prio] = valueData
                        } else if let prio = attrNames.firstIndex(of: attrName) {
                            if bestByPriority[prio] == nil { bestByPriority[prio] = valueData }
                        }
                    }
                    if let first = bestByPriority.keys.sorted().first, let ref = bestByPriority[first] {
                        return ref
                    }
                }
            }
            offset = nextOffset
        }
        return nil
    }

    /// Resolves candidate APK entry paths (e.g. `res/mipmap-xxxhdpi/ic_launcher.png` or obfuscated `res/W5.png`)
    /// from `resources.arsc`, ordered best-first (raster high density before XML).
    public static func resolveResourcePaths(arscData: Data, resID: UInt32) -> [String] {
        let targetPkg = resID >> 24
        let targetType = UInt8((resID >> 16) & 0xFF)
        let targetEntry = Int(resID & 0xFFFF)

        let r = Reader(arscData)
        guard let tableType = r.u16(at: 0), tableType == 0x0002,
              let tableHeader = r.u16(at: 2),
              let tableSize = r.u32(at: 4) else { return [] }
        let limit = min(arscData.count, Int(tableSize))
        var offset = Int(tableHeader)
        var globalStrings: StringPool?
        var candidates: [(score: Int, path: String)] = []

        while offset + 8 <= limit {
            guard let type = r.u16(at: offset),
                  let headerSize = r.u16(at: offset + 2),
                  let chunkSize = r.u32(at: offset + 4),
                  chunkSize >= 8 else { break }
            let nextOffset = offset + Int(chunkSize)
            if nextOffset > limit { break }

            if type == 0x0001 {
                globalStrings = StringPool.parse(data: arscData, chunkStart: offset)
            } else if type == 0x0200, let globalStrings {
                guard let pkgID = r.u32(at: offset + 8), pkgID == targetPkg else {
                    offset = nextOffset
                    continue
                }
                var sub = offset + Int(headerSize)
                while sub + 8 <= nextOffset {
                    guard let st = r.u16(at: sub),
                          let sh = r.u16(at: sub + 2),
                          let sc = r.u32(at: sub + 4),
                          sc >= 8 else { break }
                    let subEnd = sub + Int(sc)
                    if subEnd > nextOffset { break }

                    if st == 0x0201, sh >= 28 {
                        guard let typeID = r.u8(at: sub + 8), typeID == targetType,
                              let entryCount = r.u32(at: sub + 12),
                              let entriesStart = r.u32(at: sub + 16),
                              targetEntry < Int(entryCount) else {
                            sub = subEnd
                            continue
                        }
                        let density = r.u16(at: sub + 20 + 16).map(Int.init) ?? 0
                        let entryIndexOffset = sub + Int(sh) + targetEntry * 4
                        let flags = r.u8(at: sub + 9) ?? 0
                        let isSparse = (flags & 0x01) != 0
                        let isOffset16 = (flags & 0x02) != 0
                        let entryRelOffset: Int?
                        if isSparse {
                            entryRelOffset = nil
                        } else if isOffset16, let v = r.u16(at: sub + Int(sh) + targetEntry * 2), v != 0xFFFF {
                            entryRelOffset = Int(v) * 4
                        } else if let v = r.u32(at: entryIndexOffset), v != 0xFFFF_FFFF {
                            entryRelOffset = Int(v)
                        } else {
                            entryRelOffset = nil
                        }
                        if let entryRelOffset {
                            let ep = sub + Int(entriesStart) + entryRelOffset
                            if ep + 16 <= subEnd,
                               let entrySize = r.u16(at: ep), entrySize >= 8,
                               let entryFlags = r.u16(at: ep + 2), (entryFlags & 0x0001) == 0 {
                                // Simple Res_value follows ResTable_entry
                                let vp = ep + Int(entrySize)
                                if vp + 8 <= subEnd,
                                   let vType = r.u8(at: vp + 3), vType == 0x03, // TYPE_STRING
                                   let strIdx = r.u32(at: vp + 4),
                                   Int(strIdx) < globalStrings.strings.count {
                                    let path = globalStrings.strings[Int(strIdx)]
                                    let lower = path.lowercased()
                                    if lower.hasSuffix(".png") || lower.hasSuffix(".webp") || lower.hasSuffix(".xml") {
                                        let isRaster = !lower.hasSuffix(".xml")
                                        let score = (isRaster ? 100_000 : 0) + densityScore(density)
                                        candidates.append((score, path))
                                    }
                                }
                            }
                        }
                    }
                    sub = subEnd
                }
            }
            offset = nextOffset
        }

        var seen = Set<String>()
        return candidates
            .sorted { $0.score > $1.score }
            .map(\.path)
            .filter { seen.insert($0).inserted }
    }

    private static func densityScore(_ raw: Int) -> Int {
        switch raw {
        case 640: return 900 // xxxhdpi
        case 480: return 850 // xxhdpi
        case 320: return 800 // xhdpi
        case 240: return 700 // hdpi
        case 160: return 600 // mdpi
        case 0: return 500
        case 65535: return 100 // anydpi
        case 65534: return 400 // nodpi
        default: return min(820, max(200, raw))
        }
    }
}

extension ADBManager {
    /// Extracts the launcher icon raster bytes (`png`/`webp`) for an installed package without pulling the whole APK.
    public func extractAppIconData(package: String, user: Int, on device: ADBDevice) async -> Data? {
        guard AndroidTask.isValidPackage(package),
              let tid = device.transportId, !tid.isEmpty else { return nil }
        guard let rawPath = try? await appCommand(device, ["shell", "pm", "path", "--user", String(user), package], timeout: 5) else {
            return nil
        }
        guard let apkPath = rawPath
            .split(whereSeparator: \.isNewline)
            .first(where: { $0.hasPrefix("package:") })
            .map({ String($0.dropFirst("package:".count)).trimmingCharacters(in: .whitespaces) }),
              apkPath.hasPrefix("/"),
              !apkPath.contains("'"),
              !apkPath.contains("\n") else { return nil }

        guard let manifest = await runBinaryUnzip(tid: tid, apkPath: apkPath, entry: "AndroidManifest.xml", maxBytes: 4 * 1024 * 1024),
              let iconResID = APKIconParser.parseApplicationIconResID(manifestData: manifest),
              let arsc = await runBinaryUnzip(tid: tid, apkPath: apkPath, entry: "resources.arsc", maxBytes: 16 * 1024 * 1024) else {
            return nil
        }

        let candidates = APKIconParser.resolveResourcePaths(arscData: arsc, resID: iconResID)
        for path in candidates where !path.lowercased().hasSuffix(".xml") {
            if let img = await runBinaryUnzip(tid: tid, apkPath: apkPath, entry: path, maxBytes: 2 * 1024 * 1024),
               !img.isEmpty {
                return img
            }
        }
        for path in candidates where path.lowercased().hasSuffix(".xml") {
            guard let xml = await runBinaryUnzip(tid: tid, apkPath: apkPath, entry: path, maxBytes: 128 * 1024),
                  let fgResID = APKIconParser.parseAdaptiveIconForegroundResID(xmlData: xml) else { continue }
            let fgCandidates = APKIconParser.resolveResourcePaths(arscData: arsc, resID: fgResID)
            for fgPath in fgCandidates where !fgPath.lowercased().hasSuffix(".xml") {
                if let img = await runBinaryUnzip(tid: tid, apkPath: apkPath, entry: fgPath, maxBytes: 2 * 1024 * 1024),
                   !img.isEmpty {
                    return img
                }
            }
        }
        return nil
    }

    private func runBinaryUnzip(tid: String, apkPath: String, entry: String, maxBytes: Int) async -> Data? {
        guard !entry.contains("'"), !entry.contains("\n"),
              let adbURL = try? ADBProcessRunner.shared.resolveExecutableAdbURL() else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = adbURL
                proc.arguments = ["-t", tid, "exec-out", "unzip", "-p", apkPath, entry]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + 8)
                timer.setEventHandler { if proc.isRunning { proc.terminate() } }
                timer.resume()
                defer { timer.cancel() }
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let handle = pipe.fileHandleForReading
                var collected = Data()
                while true {
                    let chunk = handle.readData(ofLength: 65_536)
                    if chunk.isEmpty { break }
                    collected.append(chunk)
                    if collected.count > maxBytes {
                        if proc.isRunning { proc.terminate() }
                        continuation.resume(returning: nil)
                        return
                    }
                }
                proc.waitUntilExit()
                guard proc.terminationStatus == 0, !collected.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: collected)
            }
        }
    }
}
