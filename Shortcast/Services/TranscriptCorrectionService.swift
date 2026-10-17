import Foundation
import MLXLMCommon
import OSLog

/// Локальная LLM-правка подозрительных сегментов транскрипта Whisper — полностью офлайн.
/// Паттерн сессии зеркалит MomentFinderService (ChatSession + streamResponse + ретраи
/// невалидного JSON). Гонка с таймаутом — пер-чанковая: один зависший чанк не сжигает
/// весь проход, правки предыдущих чанков сохраняются, а статус CorrectionOutcome даёт
/// вызывающему понять, можно ли фиксировать флаг «транскрипт скорректирован» (SOLID:
/// один сервис — одна ответственность).
actor TranscriptCorrectionService {

    /// Пер-чанковый бюджет гонки: зависший чанк обрезается таймаутом и не сжигает проход.
    static let perChunkTimeoutSeconds: TimeInterval = 100
    /// Верхняя граница чанка в символах: сегмент + соседи ±1 должны влезать в контекст.
    private static let maxChunkChars = 8000

    struct SegmentCorrection: Equatable, Sendable {
        let id: Int
        let text: String
    }

    /// Итог прохода коррекции. Статус отличает чистое завершение (флаг проекта можно
    /// фиксировать) от таймаута/сбоя чанка (флаг не ставим, следующий прогон ретраит);
    /// applied всегда несёт уже применённые частичные правки.
    struct CorrectionOutcome: Sendable {
        let transcript: Transcript
        let applied: [(original: String, corrected: String)]
        let status: Status

        enum Status: Sendable, Equatable {
            case completed
            case timedOut
            case failed
        }
    }

    /// Исход гонки одного чанка: nil-обёртка = первым тикнул таймаут (отличаем от .failed).
    private enum ChunkRun: Sendable {
        case completed([SegmentCorrection])
        case failed
    }

    /// Один проход: подозрительные сегменты → LLM → исход коррекции (исправленный
    /// транскрипт, применённые пары для CorrectionGlossary фильма, статус прохода).
    /// nonisolated: тело опирается только на параметры и статики; в изолированном методе
    /// sending-llm, захваченный замыканием-раннером, считался бы гонкой с контекстом актора.
    nonisolated func corrected(
        _ transcript: Transcript,
        movieTitle: String?,
        glossary: CorrectionGlossary,
        llm: sending ChatSession
    ) async -> CorrectionOutcome {
        let suspicious = transcript.segments.indices.filter {
            TranscriptSuspicion.isSuspicious(transcript.segments[$0])
        }
        guard !suspicious.isEmpty else {
            return CorrectionOutcome(transcript: transcript, applied: [], status: .completed)
        }

        // nonisolated(unsafe): sending-параметр, переданный в @Sendable-замыкание-раннер,
        // иначе считается гонкой с контекстом (RegionIsolation) — двойной sending-hop
        // компилятор не доказывает. Безопасно: после захвата сессию здесь не трогаем,
        // владение целиком переходит в замыкание (единственный вызов streamResponse).
        nonisolated(unsafe) let session = llm
        // Правка — задача с одним верным ответом: низкая температура и скромный бюджет токенов.
        var params = session.generateParameters
        params.maxTokens = 2048
        params.temperature = 0.2
        session.generateParameters = params

        let chunks = Self.chunks(segments: transcript.segments, suspicious: suspicious)
        let result = await Self.correctChunksWithRunner(
            transcript,
            chunks: chunks,
            runner: { prompt in await Self.correctionsBatch(for: prompt, llm: session) },
            movieTitle: movieTitle,
            glossary: glossary)
        let applied = Self.apply(result.corrections, to: transcript)
        return CorrectionOutcome(
            transcript: applied.transcript,
            applied: applied.applied,
            status: result.status)
    }

    // MARK: - LLM pass

    /// Правка чанков подряд с пер-чанковой гонкой таймаута. Таймаут/сбой одного чанка
    /// останавливает проход, но НЕ бросает: накопленные правки предыдущих чанков
    /// сохраняются и возвращаются со статусом .timedOut/.failed. static — можно
    /// отправлять в @Sendable-замыкания без захвата изолированного self; runner
    /// внедряется тестами (спящие/nil-варианты), продакшн передаёт обёртку батч-вызова.
    /// @escaping обязателен: group.addTask захватывает замыкание (единственное
    /// отклонение от сигнатуры в дизайне). movieTitle/glossary/timeout дефолтятся
    /// ради совместимости: продакшн передаёт явные значения, тестам хватает 3 аргументов.
    static func correctChunksWithRunner(
        _ transcript: Transcript,
        chunks: [Chunk],
        runner: @escaping @Sendable (String) async -> [SegmentCorrection]?,
        movieTitle: String? = nil,
        glossary: CorrectionGlossary = CorrectionGlossary(),
        timeout: TimeInterval = TranscriptCorrectionService.perChunkTimeoutSeconds
    ) async -> (corrections: [SegmentCorrection], status: CorrectionOutcome.Status) {
        guard !chunks.isEmpty else { return ([], .completed) }
        Self.log("correction pass: \(chunks.count) chunk(s) over \(transcript.segments.count) segment(s)")
        var allCorrections: [SegmentCorrection] = []
        for (index, chunk) in chunks.enumerated() {
            let prompt = Self.userPrompt(
                chunk: chunk, segments: transcript.segments,
                movieTitle: movieTitle, glossary: glossary)
            // Пер-чанковая гонка: nil-обёртка ChunkRun? = первым тикнул таймаут.
            let run: ChunkRun? = await withTaskGroup(of: ChunkRun?.self) { group in
                group.addTask {
                    if let batch = await runner(prompt) { return ChunkRun.completed(batch) }
                    return ChunkRun.failed
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            switch run {
            case .some(.completed(let batch)):
                allCorrections.append(contentsOf: batch)
                Self.log("chunk \(index + 1)/\(chunks.count): \(batch.count) correction(s)")
            case .some(.failed):
                Self.log("chunk \(index + 1)/\(chunks.count) failed, keeping \(allCorrections.count) correction(s) from earlier chunks")
                return (allCorrections, .failed)
            case .none:
                Self.log("chunk \(index + 1)/\(chunks.count) timed out after \(Int(timeout))s, keeping \(allCorrections.count) correction(s) from earlier chunks")
                return (allCorrections, .timedOut)
            }
        }
        return (allCorrections, .completed)
    }

    /// Один чанк → LLM → массив правок. Невалидный JSON → до 2 повторов со строгим
    /// напоминанием (паттерн findMoments); сбой стрима → nil без повторов.
    private static func correctionsBatch(for prompt: String, llm: ChatSession) async -> [SegmentCorrection]? {
        for attempt in 1...3 {
            let text = attempt == 1
                ? prompt
                : prompt + "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-массивом объектов без markdown, без пояснений и без текста до или после массива."
            do {
                var raw = ""
                for try await token in llm.streamResponse(to: text) {
                    raw += token
                }
                Self.log("raw output (attempt \(attempt), \(raw.count) chars)")
                if let parsed = Self.parseCorrections(from: raw) {
                    return parsed
                }
            } catch {
                Self.log("attempt \(attempt) failed: \(error.localizedDescription)")
                return nil
            }
        }
        return nil
    }

    // MARK: - Chunks + prompt

    struct Chunk: Sendable {
        var indices: [Int] = []
        var suspicious: Set<Int> = []
        var chars = 0
    }

    /// Группирует подозрительные сегменты (каждый с соседями ±1 для контекста) в чанки
    /// ≤ maxChunkChars; соседние подозрительные сегменты с общими соседями склеиваются.
    /// internal: тесты собирают чанки этим же кодом для correctChunksWithRunner.
    static func chunks(segments: [TranscriptSegment], suspicious: [Int]) -> [Chunk] {
        var chunks: [Chunk] = []
        var chunk = Chunk()
        var inChunk = Set<Int>()
        for index in suspicious {
            let window = [index - 1, index, index + 1].filter { segments.indices.contains($0) }
            let freshChars = window
                .filter { !inChunk.contains($0) }
                .reduce(0) { $0 + segments[$1].text.count }
            if !chunk.suspicious.isEmpty && chunk.chars + freshChars > maxChunkChars {
                chunks.append(chunk)
                chunk = Chunk()
                inChunk.removeAll()
            }
            for neighbor in window where inChunk.insert(neighbor).inserted {
                chunk.indices.append(neighbor)
                chunk.chars += segments[neighbor].text.count
            }
            chunk.suspicious.insert(index)
        }
        if !chunk.suspicious.isEmpty { chunks.append(chunk) }
        return chunks
    }

    /// Русский промпт в тоне киноведа (thematicSystemPrompt): правим только явные
    /// ошибки распознавания, стиль/язык/порядок фраз не трогаем.
    private static func userPrompt(
        chunk: Chunk,
        segments: [TranscriptSegment],
        movieTitle: String?,
        glossary: CorrectionGlossary
    ) -> String {
        let title = movieTitle?.trimmed ?? ""
        let filmLine = title.isEmpty ? "" : " «\(title)»"
        var parts: [String] = [
            """
            Вот фрагменты диалога фильма\(filmLine), распознанные автоматически. Исправь ТОЛЬКО явные ошибки распознавания (неверные слова, опечатки). Не переписывай стиль, не переводи, не сокращай, сохрани число и порядок фраз, сохрани язык оригинала.
            """
        ]
        let block = glossary.promptBlock()
        if !block.isEmpty {
            parts.append(
                """
                Терминология фильма (распознано→правильно):
                \(block)
                Примени эти соответствия как терминологию фильма.
                """)
        }
        var rows: [String] = []
        for index in chunk.indices.sorted() {
            let marker = chunk.suspicious.contains(index)
                ? "исправить"
                : "контекст (только для справки, НЕ исправлять)"
            rows.append("[\(index)] \(marker): \(segments[index].text)")
        }
        parts.append("Фрагменты:\n" + rows.joined(separator: "\n"))
        parts.append(
            """
            Ответ — СТРОГО валидный JSON без markdown и пояснений: [{"id": <индекс сегмента>, "text": "<исправленный текст>"}]. Включай ТОЛЬКО изменённые сегменты.
            """)
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Parse + apply (чистые статики — тестируются без LLM)

    /// Парсит [{"id": n, "text": "..."}] из ответа модели: снимает ```-обёртки и берёт
    /// первый "[" … последний "]" (паттерн parseActDescriptors). nil = невалидный JSON.
    static func parseCorrections(from jsonText: String) -> [SegmentCorrection]? {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            clean = lines
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        struct RawCorrection: Decodable {
            let id: Int?
            let text: String?
        }
        guard let startArray = clean.range(of: "["),
              let endArray = clean.range(of: "]", options: .backwards),
              startArray.lowerBound <= endArray.lowerBound,
              let data = String(clean[startArray.lowerBound..<endArray.upperBound]).data(using: .utf8),
              let raw = try? JSONDecoder().decode([RawCorrection].self, from: data) else {
            return nil
        }
        return raw.compactMap { item in
            guard let id = item.id, let text = item.text?.trimmed, !text.isEmpty else { return nil }
            return SegmentCorrection(id: id, text: text)
        }
    }

    /// Применяет правки к копии транскрипта: текст чистится через cleanedTranscriptText,
    /// число сегментов и тайминги не меняются; wordTimestamps сохраняются только при
    /// совпадении числа слов с оригиналом (иначе портится караоке-субтитры клипов).
    static func apply(
        _ corrections: [SegmentCorrection],
        to transcript: Transcript
    ) -> (transcript: Transcript, applied: [(original: String, corrected: String)]) {
        guard !corrections.isEmpty else { return (transcript, []) }
        var segments = transcript.segments
        var applied: [(original: String, corrected: String)] = []
        for correction in corrections where correction.id >= 0 && correction.id < segments.count {
            let original = segments[correction.id]
            let cleaned = correction.text.cleanedTranscriptText
            guard !cleaned.isEmpty, cleaned != original.text else { continue }
            let sameWordCount = cleaned.split(whereSeparator: { $0.isWhitespace }).count
                == original.text.split(whereSeparator: { $0.isWhitespace }).count
            segments[correction.id] = TranscriptSegment(
                start: original.start,
                end: original.end,
                text: cleaned,
                words: sameWordCount ? original.words : [],
                avgLogprob: original.avgLogprob,
                noSpeechProb: original.noSpeechProb)
            applied.append((original: original.text, corrected: cleaned))
        }
        return (Transcript(segments: segments, language: transcript.language), applied)
    }

    /// Парсинг + применение одним вызовом; невалидный payload → исходный транскрипт.
    static func applyPayload(
        _ jsonText: String,
        to transcript: Transcript
    ) -> (transcript: Transcript, applied: [(original: String, corrected: String)]) {
        guard let corrections = parseCorrections(from: jsonText) else { return (transcript, []) }
        return apply(corrections, to: transcript)
    }

    private static let logger = Logger(subsystem: "app.shortcast", category: "Correction")

    nonisolated static func log(_ message: String) {
        Self.logger.notice("\(message, privacy: .public)")
    }
}
