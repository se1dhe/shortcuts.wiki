import Foundation
import MLXLMCommon
import OSLog

/// Бит-карта фильма от локальной LLM: 4-6 крупных драматургических битов в % хронометража.
/// Промпт-билдеры и парсер — чистые статики (тестируются без LLM); async-метод только
/// гоняет таймаут-гонку и зовёт статики. LLM приходит как `ModelContainer?` на входе
/// (nil → тихий фолбэк, паттерн CultMomentProposalService).
struct EssayBeatMapService: Sendable {

    /// Общий бюджет стадии: 3 попытки внутри обязаны уложиться (TaskGroup-гонка).
    static let requestTimeoutSeconds: TimeInterval = 180
    static let maxTranscriptChars = 9_000
    static let maxDossierChars = 2_500

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayBeatMap")

    private static let maxAttempts = 3
    /// Каноничный суффикс повтора (паттерн MomentFinderService/TranscriptCorrectionService),
    /// адаптированный под объектный ответ этой стадии.
    private static let invalidJSONRetrySuffix =
        "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-объектом без markdown, без пояснений и без текста до или после объекта."

    // MARK: - Промпты (статики)

    static func beatMapSystemPrompt(movieTitle: String, concept: ThematicConcept) -> String {
        """
        Ты — драматург Shortcast Cinema. Разбей фильм «\(movieTitle)» на 4-6 крупных драматургических битов \
        вокруг темы эссе «\(concept.word)» (\(concept.tagline) / \(concept.philosophicalPremise)).
        ТРЕБОВАНИЯ:
        - positionPercentStart/End — целые 0-100 (доля фильма; 0 = первый кадр, 100 = самый конец).
        - Биты идут хронологически; стыкуются вплотную или перекрываются не более чем на 10%.
        - name — 2-4 слова; oneLine — что происходит (1 предложение, ≤ 140 символов).
        - Используй ТОЛЬКО имена, события и реплики из среза диалогов и справки. Не выдумывай \
        персонажей, сцены и цитаты, которых там нет.
        - Сначала думай: в поле "analysis" разбей драматургию фильма (3-5 предложений), \
        и только затем фиксируй биты.
        ФОРМАТ — СТРОГО валидный JSON без markdown:
        {"analysis": "...", "beats": [{"name": "...", "positionPercentStart": 0, "positionPercentEnd": 22, "oneLine": "..."}]}
        """
    }

    static func beatMapUserPrompt(movieTitle: String, concept: ThematicConcept,
                                   transcriptSample: String, dossier: FilmDossier?) -> String {
        var parts: [String] = []
        parts.append("Фильм: «\(movieTitle)»")
        parts.append("Тема эссе: «\(concept.word)»")
        parts.append("Слоган: \(concept.tagline)")
        parts.append("Философский тезис: \(concept.philosophicalPremise)")
        if let dossier {
            parts.append(Self.dossierSection(dossier))
        }
        parts.append("Срез ключевых диалогов фильма (распознан автоматически, возможны ошибки):\n\"\"\"\n\(Self.cappedSample(transcriptSample))\n\"\"\"")
        parts.append("Разбей фильм на 4-6 крупных драматургических битов вокруг темы эссе. Верни СТРОГО валидный JSON-объект с полем \"analysis\" и массивом \"beats\".")
        return parts.joined(separator: "\n\n")
    }

    /// Секция «СПРАВКА О ФИЛЬМЕ» — тот же 2-частный блок, что в MomentFinderService.dossierPromptSection
    /// (тот метод MainActor-изолирован — здесь инлайн-копия приёма), но вся секция ≤ maxDossierChars.
    private static func dossierSection(_ dossier: FilmDossier) -> String {
        var parts: [String] = []
        if !dossier.tmdbKeywords.isEmpty {
            parts.append("Ключевые слова: \(dossier.tmdbKeywords.prefix(30).joined(separator: ", "))")
        }
        if !dossier.wikiExtract.isEmpty {
            parts.append(String(dossier.wikiExtract.prefix(3000)))
        }
        return String("""
        СПРАВКА О ФИЛЬМЕ (может содержать спойлеры; материал для ориентира, не для цитирования):
        \(parts.joined(separator: "\n"))
        """.prefix(maxDossierChars))
    }

    /// Прореживание строк равномерно по хронологии (техника MomentFinderService.analyzeThematicCore):
    /// целый фильм в ~9k симв ≈ 6k токенов + 1024 выхода — в пределах maxKVSize 8192.
    private static func cappedSample(_ sample: String) -> String {
        guard sample.count > maxTranscriptChars else { return sample }
        let lines = sample.components(separatedBy: "\n")
        let targetLines = max(1, lines.count * maxTranscriptChars / sample.count)
        let step = max(1, lines.count / targetLines)
        let sampled = stride(from: 0, to: lines.count, by: step).map { lines[$0] }
        return String(sampled.joined(separator: "\n").prefix(maxTranscriptChars))
    }

    // MARK: - Парсер (статик)

    /// Правила §2a: фенсы; `{"analysis":…,"beats":[…]}` / `{"beats":[…]}` / голый массив;
    /// клэмп перцентов 0-100; пустые name — вон; end≤start → swap, потом дроп; сортировка по start;
    /// дедуп стартов <2%; <4 битов → nil; >6 → 6 крупнейших по размаху.
    static func parseBeatMap(from jsonText: String, conceptWord: String, movieTitle: String) -> FilmBeatMap? {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            clean = lines
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        struct RawBeat: Decodable {
            let name: String?
            let positionPercentStart: LenientNumber?
            let positionPercentEnd: LenientNumber?
            let oneLine: String?
        }
        struct RawBeatsResponse: Decodable {
            let beats: [RawBeat]?
        }

        var rawBeats: [RawBeat]?
        // Форма-объект: {"analysis": …, "beats": […]} или {"beats": […]}
        if let startObj = clean.range(of: "{"),
           let endObj = clean.range(of: "}", options: .backwards),
           startObj.lowerBound <= endObj.lowerBound,
           let data = String(clean[startObj.lowerBound..<endObj.upperBound]).data(using: .utf8) {
            rawBeats = (try? JSONDecoder().decode(RawBeatsResponse.self, from: data))?.beats
        }
        // Форма-массив: голый […]
        if rawBeats == nil,
           let startArr = clean.range(of: "["),
           let endArr = clean.range(of: "]", options: .backwards),
           startArr.lowerBound <= endArr.lowerBound,
           let data = String(clean[startArr.lowerBound..<endArr.upperBound]).data(using: .utf8) {
            rawBeats = try? JSONDecoder().decode([RawBeat].self, from: data)
        }
        guard let rawBeats else { return nil }

        var beats: [FilmBeat] = []
        for raw in rawBeats {
            let name = raw.name?.trimmed ?? ""
            guard !name.isEmpty else { continue }
            guard let rawStart = raw.positionPercentStart?.value, rawStart.isFinite,
                  let rawEnd = raw.positionPercentEnd?.value, rawEnd.isFinite else { continue }
            var start = min(max(rawStart, 0.0), 100.0)
            var end = min(max(rawEnd, 0.0), 100.0)
            if end <= start {
                swap(&start, &end)
                if end <= start { continue }
            }
            beats.append(FilmBeat(
                name: name,
                positionPercentStart: start,
                positionPercentEnd: end,
                oneLine: raw.oneLine?.trimmed ?? ""))
        }

        beats.sort {
            ($0.positionPercentStart, $0.positionPercentEnd)
                < ($1.positionPercentStart, $1.positionPercentEnd)
        }

        // Дедуп стартов <2%: при почти совпадающих стартах живёт более ранний бит
        var deduped: [FilmBeat] = []
        for beat in beats {
            if let last = deduped.last,
               abs(beat.positionPercentStart - last.positionPercentStart) < 2.0 { continue }
            deduped.append(beat)
        }

        guard deduped.count >= 4 else { return nil }

        if deduped.count > 6 {
            // 6 крупнейших по размаху (end−start); при равном размахе — более ранний
            let ranked = deduped.sorted {
                let span0 = $0.positionPercentEnd - $0.positionPercentStart
                let span1 = $1.positionPercentEnd - $1.positionPercentStart
                if span0 != span1 { return span0 > span1 }
                return $0.positionPercentStart < $1.positionPercentStart
            }
            deduped = Array(ranked.prefix(6))
            deduped.sort {
                ($0.positionPercentStart, $0.positionPercentEnd)
                    < ($1.positionPercentStart, $1.positionPercentEnd)
            }
        }

        return FilmBeatMap(conceptWord: conceptWord, movieTitle: movieTitle, beats: deduped)
    }

    // MARK: - LLM

    /// Бит-карта одним вызовом; nil → вызывающий код уходит на легаси-окна (тихий фолбэк).
    func proposeBeatMap(movieTitle: String,
                        concept: ThematicConcept,
                        transcriptSample: String,
                        dossier: FilmDossier?,
                        llm: ModelContainer?) async -> FilmBeatMap? {
        guard let llm else { return nil }
        let sample = transcriptSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }

        return await withTaskGroup(of: FilmBeatMap?.self) { group in
            group.addTask {
                await self.generate(movieTitle: movieTitle,
                                    concept: concept,
                                    transcriptSample: sample,
                                    dossier: dossier,
                                    llm: llm)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? nil
        }
    }

    /// 3 попытки со свежим ChatSession на каждую (паттерн findMoments/CultMomentProposalService).
    private func generate(movieTitle: String,
                          concept: ThematicConcept,
                          transcriptSample: String,
                          dossier: FilmDossier?,
                          llm: ModelContainer) async -> FilmBeatMap? {
        // Thinking OFF везде: в maxKVSize 8192 нет места под thinking-токены поверх ~6k префилла;
        // обязательное поле "analysis" даёт модели явное рассуждение «в полосе».
        let params = GenerateParameters(
            maxTokens: 1024,
            temperature: 0.5,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05)

        let instructions = Self.beatMapSystemPrompt(movieTitle: movieTitle, concept: concept)
        let userPrompt = Self.beatMapUserPrompt(
            movieTitle: movieTitle, concept: concept,
            transcriptSample: transcriptSample, dossier: dossier)

        for attempt in 1...Self.maxAttempts {
            let prompt = attempt == 1 ? userPrompt : userPrompt + Self.invalidJSONRetrySuffix
            let session = ChatSession(
                llm,
                instructions: instructions,
                generateParameters: params,
                additionalContext: ["enable_thinking": false])

            var raw = ""
            do {
                for try await token in session.streamResponse(to: prompt) {
                    raw += token
                }
            } catch {
                Self.logger.warning("proposeBeatMap stream FAILED: \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
                return nil
            }
            Self.logger.notice("proposeBeatMap output (attempt \(attempt), \(raw.count) chars)")

            if let map = Self.parseBeatMap(from: raw, conceptWord: concept.word, movieTitle: movieTitle) {
                let splits = map.beats.map { String(Int($0.positionPercentStart)) }.joined(separator: ", ")
                Self.logger.notice("beat map: \(map.beats.count) beats, splits at \(splits, privacy: .public)")
                return map
            }
        }
        Self.logger.notice("proposeBeatMap: все \(Self.maxAttempts) попытки дали невалидный JSON — фолбэк на легаси-окна")
        return nil
    }

    // MARK: - Helpers

    /// Снисходительный разбор числа из ответа LLM: Double, Int или строка ("22", "22%", "22,5");
    /// нечисловое и NaN отбрасываются исключением → бит дропается на этапе валидации полей.
    fileprivate struct LenientNumber: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let double = try? container.decode(Double.self) { value = double; return }
            if let int = try? container.decode(Int.self) { value = Double(int); return }
            if let string = try? container.decode(String.self) {
                let cleaned = string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .replacingOccurrences(of: ",", with: ".")
                if let double = Double(cleaned), double.isFinite { value = double; return }
            }
            value = nil
        }
    }
}
