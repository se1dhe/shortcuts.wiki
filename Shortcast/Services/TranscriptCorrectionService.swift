import Foundation
import MLXLMCommon
import OSLog

private typealias CorrectionResult = (transcript: Transcript, applied: [(original: String, corrected: String)])

/// Локальная LLM-правка подозрительных сегментов транскрипта Whisper — полностью офлайн.
/// Паттерн сессии зеркалит MomentFinderService (ChatSession + streamResponse + ретраи
/// невалидного JSON), гонка с таймаутом — LongformActNamingService. Любой сбой, таймаут
/// или отсутствие изменений → исходный транскрипт и пустой список правок: деградация
/// незаметна, как будто коррекции не было (SOLID: один сервис — одна ответственность).
actor TranscriptCorrectionService {

    private static let requestTimeoutSeconds: TimeInterval = 120
    /// Верхняя граница чанка в символах: сегмент + соседи ±1 должны влезать в контекст.
    private static let maxChunkChars = 8000

    struct SegmentCorrection: Equatable, Sendable {
        let id: Int
        let text: String
    }

    /// Один проход: подозрительные сегменты → LLM → исправленный транскрипт + список
    /// применённых пар (wiring-агент копит их в CorrectionGlossary фильма).
    /// nonisolated: тело опирается только на параметры и статики; в изолированном методе
    /// sending-llm, захваченный замыканием addTask, считался бы гонкой с контекстом актора.
    nonisolated func corrected(
        _ transcript: Transcript,
        movieTitle: String?,
        glossary: CorrectionGlossary,
        llm: sending ChatSession
    ) async -> (transcript: Transcript, applied: [(original: String, corrected: String)]) {
        let suspicious = transcript.segments.indices.filter {
            TranscriptSuspicion.isSuspicious(transcript.segments[$0])
        }
        guard !suspicious.isEmpty else { return (transcript, []) }

        // nonisolated(unsafe): sending-параметр, переданный в sending-замыкание addTask,
        // иначе считается гонкой с контекстом (RegionIsolation) — двойной sending-hop
        // компилятор не доказывает. Безопасно: после захвата сессию здесь не трогаем,
        // владение целиком переходит в correctChunks (единственный вызов streamResponse).
        nonisolated(unsafe) let session = llm
        let outcome: CorrectionResult? = await withTaskGroup(of: CorrectionResult?.self) { group in
            group.addTask {
                await Self.correctChunks(
                    transcript, suspicious: suspicious,
                    movieTitle: movieTitle, glossary: glossary, llm: session)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        return outcome ?? (transcript, [])
    }

    // MARK: - LLM pass

    /// Правка чанков подряд; nil при любом сбое (вызывающий вернёт исходный транскрипт).
    /// static, чтобы отправлять в sending-замыкание таймаута без захвата изолированного self.
    private static func correctChunks(
        _ transcript: Transcript,
        suspicious: [Int],
        movieTitle: String?,
        glossary: CorrectionGlossary,
        llm: sending ChatSession
    ) async -> CorrectionResult? {
        // Правка — задача с одним верным ответом: низкая температура и скромный бюджет токенов.
        var params = llm.generateParameters
        params.maxTokens = 2048
        params.temperature = 0.2
        llm.generateParameters = params

        var allCorrections: [SegmentCorrection] = []
        for chunk in Self.chunks(segments: transcript.segments, suspicious: suspicious) {
            let prompt = Self.userPrompt(
                chunk: chunk, segments: transcript.segments,
                movieTitle: movieTitle, glossary: glossary)
            guard let batch = await Self.correctionsBatch(for: prompt, llm: llm) else { return nil }
            allCorrections.append(contentsOf: batch)
        }
        return Self.apply(allCorrections, to: transcript)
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

    private struct Chunk {
        var indices: [Int] = []
        var suspicious: Set<Int> = []
        var chars = 0
    }

    /// Группирует подозрительные сегменты (каждый с соседями ±1 для контекста) в чанки
    /// ≤ maxChunkChars; соседние подозрительные сегменты с общими соседями склеиваются.
    private static func chunks(segments: [TranscriptSegment], suspicious: [Int]) -> [Chunk] {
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
