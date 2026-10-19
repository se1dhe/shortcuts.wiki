import Foundation

/// Диалог фильма берётся из авторовой текстовой дорожки самого контейнера, а не из
/// Whisper-расшифровки: в mkv уже лежит точный текст с точными таймингами, которые
/// соответствуют звучащему дабляжу, — а Whisper по русскому дабляжу галлюцинирует
/// реплики, которых в фильме нет. Извлечение дорожки — секунды ffmpeg.
///
/// Всё, что решается без плёнки, вынесено в чистые `nonisolated static` функции:
/// выбор дорожки, гейт «это диалоги, а не форсированные вставки», синтез пословных
/// таймингов. Логирование — исключительно у вызывающего (`TranscriptionService`),
/// чтобы на каждый случай деградации приходила ровно одна `.notice` с числами.
enum EmbeddedSubtitleService {

    /// Текстовая дорожка контейнера, как её отдаёт ffprobe.
    struct TextTrackInfo: Sendable, Equatable {
        /// Stream index в контейнере (например 5 у дорожки #0:5) — для ffmpeg `-map 0:<id>`.
        let id: Int
        /// ffprobe tag language — сырой код из контейнера («rus», «eng», …).
        let language: String?
        /// ffprobe tag title («Форсированные», «Полные», …).
        let title: String?
        /// Диспозиция forced: дорожка-вставка, диалогов на ней нет.
        let isForced: Bool
        /// Диспозиция default: дорожка, которую проигрыватель включает по умолчанию.
        let isDefault: Bool
        /// Кодек дорожки («subrip», «ass», «mov_text», …).
        let codec: String
    }

    // MARK: - Пороги гейта (по замеру живого фильма)

    /// Полная дорожка диалогов 9827.9 с фильма — 972 кью; форсированная — 55.
    nonisolated static let minCueCount: Int = 60
    /// Покрытие речью: 24.1% у полной дорожки против 1.4% у форсированной.
    nonisolated static let minCoverage: Double = 0.05
    /// Медиана длительности кью: 2.21 с у полной дорожки, 6.51 с максимум.
    nonisolated static let medianCueWindow: ClosedRange<Double> = 0.5...8.0
    /// Последняя кью обязана доставать хотя бы до половины хронометража
    /// (иначе это дорожка из начала фильма: 9153.1 с из 9827.9 с = 93.1%).
    nonisolated static let minTailRatio: Double = 0.5

    /// ISO 639-2/B (и остальные трёхбуквенные формы из ffprobe) → ISO 639-1.
    /// ffprobe пишет трёхбуквенные коды, остальной конвейер оперирует двухбуквенными.
    /// Это перевод метаданных контейнера, а не данных о конкретном фильме.
    private nonisolated static let iso639To1: [String: String] = [
        "rus": "ru", "ukr": "uk", "eng": "en", "deu": "de", "ger": "de",
        "fra": "fr", "fre": "fr", "spa": "es", "ita": "it", "por": "pt",
        "jpn": "ja", "kor": "ko", "zho": "zh", "chi": "zh",
    ]

    /// Маркеры форсированной дорожки в title. Диспозиция `forced` в живых релизах
    /// часто пустая (в «Бегущем по лезвию 2049» у дорожки «Форсированные» её нет),
    /// поэтому forced считается по метаданным, а не по списку фильмов.
    private nonisolated static let forcedTitleMarkers: [String] = ["forced", "форсированн", "принудительн"]

    // MARK: - ffprobe: список текстовых дорожек

    /// ffprobe по `codec_type == "subtitle"` — копия формы
    /// `MediaExtractor.inspectAudioTracks`, бинарник и запуск общие с проектом.
    static func inspectTextTracks(sourceURL: URL, ffprobe: URL) async -> [TextTrackInfo] {
        let args = [
            "-v", "error",
            "-show_entries", "stream=index,codec_type,codec_name,disposition:stream_tags=title,language",
            "-of", "json",
            sourceURL.path,
        ]
        guard let result = try? await ProcessRunner.shared.run(executableURL: ffprobe, arguments: args),
              result.isSuccess,
              let data = result.standardOutput.data(using: .utf8) else {
            return []
        }
        return parseTrackList(data: data)
    }

    /// То же, но ffprobe ищется через `BinaryDownloadService` (как в MediaExtractor).
    static func inspectTextTracks(
        sourceURL: URL,
        workingDirectory: URL?
    ) async -> [TextTrackInfo] {
        guard let ffprobe = try? await BinaryDownloadService.ensureAvailable(.ffprobe, workingDirectory: workingDirectory) else {
            return []
        }
        return await inspectTextTracks(sourceURL: sourceURL, ffprobe: ffprobe)
    }

    /// Разбор JSON ffprobe в дорожки: только `codec_type == "subtitle"`, порядок контейнера.
    nonisolated static func parseTrackList(data: Data) -> [TextTrackInfo] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]] else {
            return []
        }
        return streams.compactMap(textTrack(from:))
    }

    /// Одна строка ffprobe → `TextTrackInfo`. Nil — если это не текстовая дорожка
    /// или у неё нет индекса.
    nonisolated static func textTrack(from stream: [String: Any]) -> TextTrackInfo? {
        guard (stream["codec_type"] as? String) == "subtitle", let index = stream["index"] as? Int else {
            return nil
        }
        let tags = stream["tags"] as? [String: Any]
        let disposition = stream["disposition"] as? [String: Any]
        return TextTrackInfo(
            id: index,
            language: tags?["language"] as? String,
            title: tags?["title"] as? String,
            isForced: (disposition?["forced"] as? Int) == 1 || looksForced(title: tags?["title"] as? String),
            isDefault: (disposition?["default"] as? Int) == 1,
            codec: (stream["codec_name"] as? String) ?? "unknown"
        )
    }

    /// Forced по диспозиции ИЛИ по маркеру в title: пустая диспозиция — норма живых релизов
    /// (в «Бегущем по лезвию 2049» дорожка «Форсированные» идёт с нулевыми диспозициями).
    nonisolated static func looksForced(title: String?) -> Bool {
        guard let t = title?.trimmed.lowercased(), !t.isEmpty else { return false }
        return forcedTitleMarkers.contains { t.contains($0) }
    }

    /// Единственный источник правды «эта дорожка — форсированные вставки»: считается и при
    /// разборе ffprobe, и при ранжировании, чтобы выбор не зависел от того, откуда взялась
    /// структура (из пробы контейнера или напрямую из теста).
    nonisolated static func isForcedTrack(_ track: TextTrackInfo) -> Bool {
        track.isForced || looksForced(title: track.title)
    }

    // MARK: - Языки

    /// ISO 639-2/B → 639-1: «rus» → «ru». Двухбуквенный код возвращается как есть,
    /// неизвестный трёхбуквенный — без изменения (совпадения с аудио он не даст).
    nonisolated static func normalizeLanguageCode(_ raw: String?) -> String? {
        guard let value = raw?.trimmed.lowercased(), !value.isEmpty else { return nil }
        let base = value.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? value
        if base.count == 2 { return base }
        return iso639To1[base] ?? base
    }

    /// Языки аудиодорожек в порядке предпочтения (порядок контейнера), уже нормализованные:
    /// текстовая дорожка обязана соответствовать тому, что реально звучит.
    nonisolated static func audioLanguages(of tracks: [AudioTrackInfo]) -> [String] {
        tracks.compactMap { normalizeLanguageCode($0.language) }
    }

    // MARK: - Выбор дорожки

    /// Чистый выбор дорожки: совпадение с языком аудио (в порядке предпочтения) →
    /// НЕ forced → default → совпадение с hint. Совпадений нет — nil, и молча идём Whisper:
    /// русские субтитры на английскую звуковую дорожку на экран попасть не должны.
    nonisolated static func pick(
        candidates: [TextTrackInfo],
        audioLanguages: [String],
        hint: String
    ) -> TextTrackInfo? {
        ranked(candidates: candidates, audioLanguages: audioLanguages, hint: hint).first
    }

    /// Тот же критерий, но списком — порядок, в котором дорожки стоило бы пробовать.
    nonisolated static func ranked(
        candidates: [TextTrackInfo],
        audioLanguages: [String],
        hint: String
    ) -> [TextTrackInfo] {
        let audioCodes = audioLanguages.compactMap { normalizeLanguageCode($0) }
        let hintCode = normalizeLanguageCode(hint)
        let ranked = candidates.enumerated().compactMap { offset, track -> (Int, Int, Int, Int, Int, TextTrackInfo)? in
            guard let code = normalizeLanguageCode(track.language) else { return nil }
            let audioRank = audioCodes.firstIndex(of: code) ?? Int.max
            let hintRank = (hintCode != nil && hintCode == code) ? 0 : 1
            // «совпадений нет» — дорожка без языка аудио и без запроса пользователя не годится
            guard audioRank != Int.max || hintRank == 0 else { return nil }
            return (
                audioRank,
                isForcedTrack(track) ? 1 : 0,
                track.isDefault ? 0 : 1,
                hintRank,
                offset,
                track
            )
        }
        return ranked.sorted { lhs, rhs in
            for (a, b) in [(lhs.0, rhs.0), (lhs.1, rhs.1), (lhs.2, rhs.2), (lhs.3, rhs.3), (lhs.4, rhs.4)] {
                if a != b { return a < b }
            }
            return false
        }.map(\.5)
    }

    // MARK: - Извлечение

    /// Аргументы ffmpeg: тихий префикс как `MediaExtractor.ffmpegQuietPrefix`, карта по
    /// абсолютному индексу потока (`-map 0:<id>`) — форма `-map 0:s:<id>` считает индекс
    /// внутри текстовых дорожек и на контейнере, где субтитры не первые потоки, мимо идёт.
    nonisolated static func extractArguments(
        sourceURL: URL,
        track: TextTrackInfo,
        output: URL
    ) -> [String] {
        [
            "-hide_banner", "-nostdin", "-nostats", "-loglevel", "error", "-y",
            "-i", sourceURL.path,
            "-map", "0:\(track.id)",
            output.path,
        ]
    }

    /// Извлечение дорожки в `.srt` и разбор единственным SRT-парсером проекта
    /// (`TranscriptionService.parseSubtitles`). Не удалось вытащить или распарсить — nil,
    /// и конвейер идёт штатным путём; живого ffmpeg в юнит-тестах нет.
    static func extract(sourceURL: URL, track: TextTrackInfo, ffmpeg: URL) async -> Transcript? {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcast-embedded-\(UUID().uuidString).srt")
        let arguments = extractArguments(sourceURL: sourceURL, track: track, output: output)
        defer { try? FileManager.default.removeItem(at: output) }

        guard let result = try? await ProcessRunner.shared.run(executableURL: ffmpeg, arguments: arguments),
              result.isSuccess,
              let parsed = TranscriptionService.parseSubtitles(at: output),
              !parsed.segments.isEmpty else {
            return nil
        }
        // Язык — из метаданных контейнера, а не автоопределение по 30-секундному окну.
        return Transcript(
            segments: parsed.segments,
            language: normalizeLanguageCode(track.language) ?? parsed.language
        )
    }

    // MARK: - Гейт «это дорожка диалогов»

    /// Гейт «это дорожка диалогов, а не форсированные вставки и не песни».
    /// Покрытие считается `TranscriptMetrics.coverage(segments:in:)` — не своя арифметика.
    nonisolated static func dialogueGate(_ transcript: Transcript, filmDuration: Double) -> (accepted: Bool, report: String) {
        let cues = transcript.segments.count
        guard filmDuration > 0 else {
            return (false, "кью \(cues), хронометраж недоступен (0.00 с) — гейт не запускается")
        }
        let coverage = TranscriptMetrics.coverage(segments: transcript.segments, in: 0...filmDuration)
        let median = medianCueDuration(of: transcript.segments)
        let tail = transcript.segments.map(\.end).max() ?? 0

        let report = "кью \(cues), покрытие \(percent(coverage)), медиана кью \(seconds(median)) с, "
            + "хвост \(seconds(tail)) с из \(seconds(filmDuration)) с (\(percent(tail / filmDuration)) хронометража)"

        var failures: [String] = []
        if cues < minCueCount { failures.append("кью \(cues) при пороге \(minCueCount)") }
        if coverage < minCoverage { failures.append("покрытие \(percent(coverage)) при пороге \(percent(minCoverage))") }
        if !medianCueWindow.contains(median) {
            failures.append("медиана кью \(seconds(median)) с вне коридора \(seconds(medianCueWindow.lowerBound))…\(seconds(medianCueWindow.upperBound)) с")
        }
        if tail < minTailRatio * filmDuration {
            failures.append("хвост \(seconds(tail)) с при пороге \(seconds(minTailRatio * filmDuration)) с")
        }
        guard failures.isEmpty else {
            return (false, report + " — отвергнуто: " + failures.joined(separator: ", "))
        }
        return (true, report)
    }

    /// Медиана длительности кью: у чётного числа — среднее двух средних значений.
    nonisolated static func medianCueDuration(of segments: [TranscriptSegment]) -> Double {
        guard !segments.isEmpty else { return 0 }
        let durations = segments.map { max(0, $0.end - $0.start) }.sorted()
        let middle = durations.count / 2
        if durations.count.isMultiple(of: 2), middle > 0 {
            return (durations[middle - 1] + durations[middle]) / 2
        }
        return durations[middle]
    }

    // MARK: - Синтез пословных таймингов

    /// Синтез пословных таймингов из интервала кью (у SRT слов нет, а `TranscriptMetrics
    /// .normalizeTimings` чинит тайминги только умея резать по `words`). Детерминированный:
    /// вес слова = число символов, границы пропорциональные и монотонные, внутри кью,
    /// последнее слово кончается ровно на `segment.end` (иначе хвост фразы режется рендером).
    /// Текст, границы кью и nil-вероятности не тронуты.
    nonisolated static func synthesizeWordTimings(_ transcript: Transcript) -> Transcript {
        Transcript(
            segments: transcript.segments.map(synthesizedCue(_:)),
            language: transcript.language
        )
    }

    /// Одна кью: слова по пробельным токенам текста, разложенные по символ-весам
    /// внутри `[start, end]`. Пустой текст или вырожденная кью остаются без слов.
    nonisolated static func synthesizedCue(_ segment: TranscriptSegment) -> TranscriptSegment {
        let tokens = segment.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let span = segment.end - segment.start
        guard !tokens.isEmpty, span > 0 else { return segment }

        let weights = tokens.map { Swift.max(1, $0.count) }
        let totalWeight = Double(weights.reduce(0, +))

        var words: [WordTimestamp] = []
        words.reserveCapacity(tokens.count)
        var consumedWeight = 0
        var previousEnd = segment.start
        for (index, token) in tokens.enumerated() {
            consumedWeight += weights[index]
            let start = previousEnd
            let rawEnd = index == tokens.count - 1
                ? segment.end
                : segment.start + span * Double(consumedWeight) / totalWeight
            let end = Swift.min(Swift.max(rawEnd, start), segment.end)
            words.append(WordTimestamp(word: token, start: start, end: end))
            previousEnd = end
        }

        return TranscriptSegment(
            start: segment.start,
            end: segment.end,
            text: segment.text,
            words: words,
            avgLogprob: segment.avgLogprob,
            noSpeechProb: segment.noSpeechProb
        )
    }

    // MARK: - Исходный контейнер для извлечения

    /// Имя прокси-контейнера: нормализация идёт с `-sn -dn`, поэтому встроенные субтитры
    /// в прокси ВЫРЕЗАНЫ — читать дорожку можно только из исходника.
    nonisolated static func projectSourceURL(projectSource: URL?, proxyURL: URL) -> URL? {
        guard let projectSource, projectSource != proxyURL,
              FileManager.default.fileExists(atPath: projectSource.path) else {
            return nil
        }
        return projectSource
    }

    // MARK: - Форматирование чисел в отчётах

    nonisolated static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    nonisolated static func seconds(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
