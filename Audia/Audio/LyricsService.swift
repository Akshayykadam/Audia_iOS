//
//  LyricsService.swift
//  Audia
//

import Foundation
import NaturalLanguage

struct LyricLine: Identifiable, Equatable, Sendable, Codable {
    let id: Int
    let time: TimeInterval?
    let text: String
    var romanizedText: String?
}

struct LyricsResult: Equatable, Sendable, Codable {
    var lines: [LyricLine]
    let isSynced: Bool
}

actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: LyricsResult] = [:]
    private var romanizationCache: [String: [Int: String]] = [:]

    private var diskCacheDir: URL {
        let dir = AudiaStorage.dataDirectory.appendingPathComponent("LyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func diskURL(for videoId: String) -> URL {
        let safe = videoId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return diskCacheDir.appendingPathComponent("\(safe).json")
    }

    private func loadFromDisk(videoId: String) -> LyricsResult? {
        let url = diskURL(for: videoId)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LyricsResult.self, from: data),
              !decoded.lines.isEmpty else {
            return nil
        }
        return decoded
    }

    private func saveToDisk(_ result: LyricsResult, videoId: String) {
        let url = diskURL(for: videoId)
        guard let data = try? JSONEncoder().encode(result) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func fetchLyrics(videoId: String, title: String, artist: String, duration: TimeInterval) async -> LyricsResult? {
        if let cached = cache[videoId] {
            return cached
        }
        if let diskCached = loadFromDisk(videoId: videoId) {
            cache[videoId] = diskCached
            return diskCached
        }

        let cleanTitle = cleanQueryTitle(title)
        let cleanArtist = cleanQueryArtist(artist)

        // 1. Exact match via LRCLIB /api/get
        if let result = await fetchLRCLibGet(title: cleanTitle, artist: cleanArtist, duration: duration) {
            cache[videoId] = result
            saveToDisk(result, videoId: videoId)
            return result
        }

        // 2. Search fallback via LRCLIB /api/search
        let query = [cleanArtist, cleanTitle].filter { !$0.isEmpty }.joined(separator: " ")
        if !query.isEmpty, let result = await fetchLRCLibSearch(query: query, targetDuration: duration) {
            cache[videoId] = result
            saveToDisk(result, videoId: videoId)
            return result
        }

        // 3. Title-only search fallback
        if !cleanTitle.isEmpty, cleanTitle != query,
           let result = await fetchLRCLibSearch(query: cleanTitle, targetDuration: duration) {
            cache[videoId] = result
            saveToDisk(result, videoId: videoId)
            return result
        }

        return nil
    }

    /// Prefetches lyrics (and romanization when non-Latin) so downloaded tracks work offline.
    func prefetchForOffline(videoId: String, title: String, artist: String, duration: TimeInterval) async {
        guard let result = await fetchLyrics(videoId: videoId, title: title, artist: artist, duration: duration) else {
            return
        }
        let romanizedLines = await romanizeLines(videoId: videoId, lines: result.lines)
        if romanizedLines != result.lines {
            let enriched = LyricsResult(lines: romanizedLines, isSynced: result.isSynced)
            cache[videoId] = enriched
            saveToDisk(enriched, videoId: videoId)
        }
    }

    func removeCachedLyrics(for videoId: String) {
        cache.removeValue(forKey: videoId)
        romanizationCache.removeValue(forKey: videoId)
        try? FileManager.default.removeItem(at: diskURL(for: videoId))
    }

    func cachedLyricsByteCount() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: diskCacheDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        return files.reduce(0) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    func romanizeLines(videoId: String, lines: [LyricLine]) async -> [LyricLine] {
        if let cachedMap = romanizationCache[videoId] {
            return lines.map { line in
                var copy = line
                copy.romanizedText = cachedMap[line.id]
                return copy
            }
        }

        let targetLines = lines.filter {
            let trimmed = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && Self.containsNonLatinLetters(trimmed)
        }
        guard !targetLines.isEmpty else {
            romanizationCache[videoId] = [:]
            return lines
        }

        let sample = targetLines.prefix(8).map(\.text).joined(separator: "\n")
        let hasKana = targetLines.contains { Self.containsJapaneseKana($0.text) }
        let isJapaneseSong = hasKana || NLLanguageRecognizer.dominantLanguage(for: sample) == .japanese

        var map: [Int: String] = [:]
        if isJapaneseSong {
            for line in targetLines {
                let romanized = Self.romanizeJapanese(line.text)
                if !romanized.isEmpty,
                   romanized.caseInsensitiveCompare(line.text.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame {
                    map[line.id] = romanized
                }
            }
        } else {
            // Chunk requests so long songs stay well within URL query limits.
            let chunkSize = 25
            for start in stride(from: 0, to: targetLines.count, by: chunkSize) {
                let chunk = Array(targetLines[start..<min(start + chunkSize, targetLines.count)])
                if let chunkResults = await fetchGoogleRomanizationChunk(chunk) {
                    for (idx, line) in chunk.enumerated() where idx < chunkResults.count {
                        let romanized = chunkResults[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                        let original = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !romanized.isEmpty, romanized.caseInsensitiveCompare(original) != .orderedSame {
                            map[line.id] = romanized
                        }
                    }
                } else {
                    for line in chunk {
                        let romanized = Self.localRomanize(line.text)
                        let original = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !romanized.isEmpty, romanized.caseInsensitiveCompare(original) != .orderedSame {
                            map[line.id] = romanized
                        }
                    }
                }
            }
        }

        romanizationCache[videoId] = map
        let enrichedLines = lines.map { line in
            var copy = line
            copy.romanizedText = map[line.id]
            return copy
        }
        if let existing = cache[videoId], existing.lines.count == enrichedLines.count {
            let updated = LyricsResult(lines: enrichedLines, isSynced: existing.isSynced)
            cache[videoId] = updated
            saveToDisk(updated, videoId: videoId)
        }
        return enrichedLines
    }

    private func fetchGoogleRomanizationChunk(_ chunk: [LyricLine]) async -> [String]? {
        let joined = chunk.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
        guard let encoded = joined.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=en&dt=rm&q=\(encoded)") else {
            return nil
        }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                  let segments = json.first as? [[Any]] else {
                return nil
            }

            let fullRomanized = segments.compactMap { $0.count > 3 ? ($0[3] as? String) : nil }.joined()
            let parts = fullRomanized.components(separatedBy: "\n")
            guard parts.count == chunk.count else { return nil }
            return parts
        } catch {
            return nil
        }
    }

    private static func containsNonLatinLetters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            guard CharacterSet.letters.contains(scalar) else { continue }
            if !isLatinLetter(scalar) {
                return true
            }
        }
        return false
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0041...0x005A, // Basic Latin A-Z
             0x0061...0x007A, // Basic Latin a-z
             0x00C0...0x024F, // Latin-1 Supplement .. Latin Extended-B
             0x1E00...0x1EFF, // Latin Extended Additional
             0x2C60...0x2C7F, // Latin Extended-C
             0xA720...0xA7FF, // Latin Extended-D
             0xAB30...0xAB6F: // Latin Extended-E
            return true
        default:
            return false
        }
    }

    private static func containsJapaneseKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
    }

    private static func localRomanize(_ text: String) -> String {
        if containsJapaneseKana(text) {
            return romanizeJapanese(text)
        }
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        return (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func romanizeJapanese(_ text: String) -> String {
        let cfText = text as CFString
        let totalLen = CFStringGetLength(cfText)
        let locale = Locale(identifier: "ja") as CFLocale
        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            cfText,
            CFRangeMake(0, totalLen),
            kCFStringTokenizerUnitWord,
            locale
        )
        var parts: [String] = []
        var cursor = 0
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if range.location > cursor,
               let gap = CFStringCreateWithSubstring(
                   kCFAllocatorDefault,
                   cfText,
                   CFRangeMake(cursor, range.location - cursor)
               ) as String? {
                parts.append(gap)
            }
            if let attr = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String, !attr.isEmpty {
                if let last = parts.last,
                   let lastScalar = last.unicodeScalars.last,
                   CharacterSet.letters.contains(lastScalar) {
                    parts.append(" ")
                }
                parts.append(attr)
            } else if let token = CFStringCreateWithSubstring(kCFAllocatorDefault, cfText, range) as String? {
                parts.append(token)
            }
            cursor = range.location + range.length
        }
        if cursor < totalLen,
           let tail = CFStringCreateWithSubstring(
               kCFAllocatorDefault,
               cfText,
               CFRangeMake(cursor, totalLen - cursor)
           ) as String? {
            parts.append(tail)
        }
        return parts.joined()
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - LRCLIB

    private func fetchLRCLibGet(title: String, artist: String, duration: TimeInterval) async -> LyricsResult? {
        guard !title.isEmpty,
              var components = URLComponents(string: "https://lrclib.net/api/get") else {
            return nil
        }
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: artist))
        }
        if duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(round(duration)))))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("Audia/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return parseLRCLibRecord(dict)
        } catch {
            return nil
        }
    }

    private func fetchLRCLibSearch(query: String, targetDuration: TimeInterval) async -> LyricsResult? {
        guard var components = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { return nil }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("Audia/1.0", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !array.isEmpty else {
                return nil
            }

            // Prefer synced lyrics and closest duration
            let sorted = array.sorted { a, b in
                let aSynced = (a["syncedLyrics"] as? String)?.isEmpty == false
                let bSynced = (b["syncedLyrics"] as? String)?.isEmpty == false
                if aSynced != bSynced { return aSynced }
                if targetDuration > 0 {
                    let aDur = abs((a["duration"] as? Double ?? targetDuration) - targetDuration)
                    let bDur = abs((b["duration"] as? Double ?? targetDuration) - targetDuration)
                    return aDur < bDur
                }
                return false
            }

            for record in sorted {
                if let parsed = parseLRCLibRecord(record) {
                    return parsed
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    private func parseLRCLibRecord(_ dict: [String: Any]) -> LyricsResult? {
        if let synced = dict["syncedLyrics"] as? String, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty {
                return LyricsResult(lines: lines, isSynced: true)
            }
        }
        if let plain = dict["plainLyrics"] as? String, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rawLines = plain.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let lines = rawLines.enumerated().map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
            if !lines.isEmpty {
                return LyricsResult(lines: lines, isSynced: false)
            }
        }
        return nil
    }

    private func parseLRC(_ lrc: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var parsed: [(time: TimeInterval, text: String)] = []
        for rawLine in lrc.components(separatedBy: .newlines) {
            let nsLine = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.upperBound
            let text = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                let fracRange = match.range(at: 3)
                var frac: TimeInterval = 0
                if fracRange.location != NSNotFound {
                    let fracStr = nsLine.substring(with: fracRange)
                    let val = Double(fracStr) ?? 0
                    frac = fracStr.count == 3 ? val / 1000.0 : val / 100.0
                }
                let time = (Double(minStr) ?? 0) * 60.0 + (Double(secStr) ?? 0) + frac
                parsed.append((time: time, text: text))
            }
        }

        parsed.sort { $0.time < $1.time }
        return parsed.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
    }

    private func cleanQueryTitle(_ title: String) -> String {
        var cleaned = title
        let patterns = [
            #"[\(\[]\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics?|visualizer|official|audio|video|hd|4k|remix|remastered)\s*[\)\]]"#,
            #"[\(\[]\s*(?:feat\.?|ft\.?)\s+[^\)\]]+[\)\]]"#,
            #"\|\s*.*$"#
        ]
        for p in patterns {
            cleaned = cleaned.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cleanQueryArtist(_ artist: String) -> String {
        let first = artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first ?? artist
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
