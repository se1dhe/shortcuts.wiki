import Foundation
import MLXLMCommon
import OSLog

/// Предлагает 3-7 культовых/узнаваемых моментов фильма локальной LLM (Director) строго под
/// утверждённую тему эссе. Промпт и парсинг живут здесь, сам вызов модели зеркалит
/// MomentFinderService.analyzeActDescriptors. При любом сбое возвращает [] — незаметная
/// деградация без LLM. Никаких захардкоженных названий фильмов.
struct CultMomentProposalService: Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "CultMoments")

    private static let requestTimeoutSeconds: TimeInterval = 60
    private static let maxContextChars = 6_000
    private static let maxDossierChars = 4_000

    /// Подсказка для LLM в роли киноведа: культовые моменты, усиливающие ВЫБРАННУЮ тему
    static func cultMomentsSystemPrompt(movieTitle: String, year: Int?, concept: ThematicConcept) -> String {
        let yearPart = year.map { " (\($0))" } ?? ""
        return """
        Ты — элитный киновед, драматург и автор глубоких философских видео-эссе на YouTube для Shortcast Cinema.
        Твоя задача — предложить от 3 до 7 культовых, узнаваемых или виральных моментов фильма «\(movieTitle)»\(yearPart), \
        которые КОНКРЕТНО УСИЛИВАЮТ уже выбранную тему эссе. Тему менять нельзя — моменты подбираются ПОД неё.

        ТЕМА ЭССЕ (утверждена автором):
        Слово-лейтмотив: «\(concept.word)»
        Слоган: \(concept.tagline)
        Философский тезис: \(concept.philosophicalPremise)

        ТРЕБОВАНИЯ:
        - Предлагай только РЕАЛЬНЫЕ знаменитые моменты этого фильма (иконические реплики, монологи, сцены-откровения). Не выдумывай.
        - Используй ТОЛЬКО имена героев и события из транскрипта и досье; не добавляй персонажей и сцены, которых нет в фильме.
        - Каждый момент должен работать на выбранную тему: объясни, как именно он её усиливает.
        - quoteFragments: 2-4 варианта одной и той же ключевой фразы по 2-6 слов, как она могла прозвучать \
        в русском дубляже фильма. Варианты нужны из-за ошибок автоматического распознавания речи: \
        дай близкие написания (с опечатками распознавания, другим порядком слов, частичными совпадениями).
        - position: одно слово из «начало», «первая треть», «середина», «финал» — где в фильме находится момент.
        - positionPercent: целое число 0-100 — твоя лучшая оценка позиции момента в фильме \
        (0 = самый первый кадр, 100 = самый конец; приблизительно, это нормально).
        - ВАЖНО: некоторые культовые моменты почти не содержат слов (например, безмолвный финал). \
        Для них НЕ выдумывай цитаты: выведи "quoteFragments": [] и укажи позицию; \
        rationale опиши визуально (что происходит в кадре).
        - rationale: почему этот момент культовый или виральный (1-2 предложения).
        - thesisRelevance: как именно момент усиливает тему эссе (1-2 предложения).

        ФОРМАТ ВЫВОДА:
        Ответь СТРОГО валидным JSON-массивом объектов без markdown-обёрток, без комментариев и без текста до или после массива:
        [
          {
            "quoteFragments": ["вариант фразы 1", "вариант фразы 2"],
            "rationale": "почему момент культовый/виральный",
            "thesisRelevance": "как усиливает тему эссе",
            "position": "середина",
            "positionPercent": 50
          },
          {
            "quoteFragments": [],
            "rationale": "визуальное описание безмолвной культовой сцены",
            "thesisRelevance": "как усиливает тему эссе",
            "position": "финал",
            "positionPercent": 96
          }
        ]
        """
    }

    /// Запрашивает моменты у Director-модели с таймаутом; при любом сбое возвращает []
    func proposeMoments(
        movieTitle: String,
        year: Int? = nil,
        concept: ThematicConcept,
        transcriptSample: String,
        dossier: FilmDossier? = nil,
        llm: ModelContainer?
    ) async -> [CultMoment] {
        guard let llm else { return [] }
        let sample = transcriptSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return [] }

        return await withTaskGroup(of: [CultMoment]?.self) { group in
            group.addTask {
                await self.generate(
                    movieTitle: movieTitle,
                    year: year,
                    concept: concept,
                    transcriptSample: sample,
                    dossier: dossier,
                    llm: llm
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? []
        }
    }

    // MARK: - Generation (зеркало MomentFinderService.analyzeActDescriptors)

    private func generate(
        movieTitle: String,
        year: Int?,
        concept: ThematicConcept,
        transcriptSample: String,
        dossier: FilmDossier?,
        llm: ModelContainer
    ) async -> [CultMoment] {
        let params = GenerateParameters(
            maxTokens: 2048,
            temperature: 0.4,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05
        )

        let instructions = Self.cultMomentsSystemPrompt(movieTitle: movieTitle, year: year, concept: concept)

        var promptParts: [String] = []
        let yearPart = year.map { " (\($0))" } ?? ""
        promptParts.append("Фильм: «\(movieTitle)»\(yearPart)")
        promptParts.append("Тема эссе: «\(concept.word)»")
        promptParts.append("Слоган: \(concept.tagline)")
        promptParts.append("Философский тезис: \(concept.philosophicalPremise)")
        if let dossier {
            var dossierText = "ДОСЬЕ ФИЛЬМА (справочный материал из открытых источников; может содержать спойлеры сюжета — используй его только как опору, не пересказывай):\n"
            if !dossier.tmdbKeywords.isEmpty {
                dossierText += "Ключевые слова: \(dossier.tmdbKeywords.prefix(30).joined(separator: ", "))\n"
            }
            if !dossier.wikiExtract.isEmpty {
                dossierText += String(dossier.wikiExtract.prefix(Self.maxDossierChars))
            }
            promptParts.append(dossierText)
        }
        let cappedSample = sampleForPrompt(transcriptSample)
        promptParts.append("Срез ключевых диалогов фильма (распознан автоматически, возможны ошибки):\n\"\"\"\n\(cappedSample)\n\"\"\"")
        promptParts.append("Предложи от 3 до 7 культовых/узнаваемых моментов фильма, которые усиливают выбранную тему. Для каждого момента верни quoteFragments (пустой массив для безмолвных сцен), rationale, thesisRelevance, position и positionPercent. Верни СТРОГО валидный JSON-массив:")
        let userPrompt = promptParts.joined(separator: "\n\n")

        // Модель периодически возвращает битый JSON или прозу — повторяем до 2 раз с уточнением
        var moments: [CultMoment] = []
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            let prompt = attempt == 1
                ? userPrompt
                : userPrompt + "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-массивом объектов без markdown, без пояснений и без текста до или после массива."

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
                Self.logger.warning("proposeMoments FAILED: \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
                return []
            }
            Self.logger.notice("proposeMoments output (attempt \(attempt), \(raw.count) chars)")

            moments = Self.parseMoments(from: raw)
            if !moments.isEmpty { break }
        }
        return moments
    }

    // MARK: - Parsing

    /// Парсит строгий JSON-массив моментов; принимает как чистый массив [...], так и объект {"moments": [...]}
    static func parseMoments(from jsonText: String) -> [CultMoment] {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)

        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
            clean = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        struct RawMoment: Decodable {
            let quoteFragments: [String]?
            let rationale: String?
            let thesisRelevance: String?
            let position: String?
            let positionPercent: Double?

            // У локального типа компилятор не синтезирует CodingKeys под кастомный init
            enum CodingKeys: String, CodingKey {
                case quoteFragments, rationale, thesisRelevance, position, positionPercent
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                quoteFragments = try container.decodeIfPresent([String].self, forKey: .quoteFragments)
                rationale = try container.decodeIfPresent(String.self, forKey: .rationale)
                thesisRelevance = try container.decodeIfPresent(String.self, forKey: .thesisRelevance)
                position = try container.decodeIfPresent(String.self, forKey: .position)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // LLM может выдать 96, "96" или "96%" — парсим снисходительно, мусор → nil
                let rawPercent = try? container.decodeIfPresent(LenientNumber.self, forKey: .positionPercent)
                positionPercent = CultMomentProposalService.clampedPositionPercent(rawPercent?.value)
            }
        }
        struct RawMomentsResponse: Decodable {
            let moments: [RawMoment]?
        }

        let rawMoments: [RawMoment]?
        if let startArr = clean.range(of: "["),
           let endArr = clean.range(of: "]", options: .backwards),
           startArr.lowerBound <= endArr.lowerBound,
           let data = String(clean[startArr.lowerBound..<endArr.upperBound]).data(using: .utf8) {
            rawMoments = try? JSONDecoder().decode([RawMoment].self, from: data)
        } else if let data = clean.data(using: .utf8) {
            rawMoments = (try? JSONDecoder().decode(RawMomentsResponse.self, from: data))?.moments
        } else {
            rawMoments = nil
        }

        guard let rawMoments else { return [] }

        let parsed = rawMoments.compactMap { item -> CultMoment? in
            let fragments = (item.quoteFragments ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let hint = (item.position?.isEmpty == false) ? item.position : nil
            // Безмолвные моменты (пустые quoteFragments) оставляем при наличии позиции:
            // их подтвердит якорь по позиции в TranscriptMomentSearchService.validateMoments
            guard !fragments.isEmpty || hint != nil || item.positionPercent != nil else { return nil }
            return CultMoment(
                quoteFragments: fragments,
                rationale: item.rationale?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                thesisRelevance: item.thesisRelevance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                positionHint: hint,
                positionPercent: item.positionPercent
            )
        }
        guard !parsed.isEmpty else { return [] }
        return Array(parsed.prefix(7))
    }

    // MARK: - Helpers

    /// Снисходительный разбор числа из ответа LLM: Double, Int или строка ("96", "96%",
    /// "96,5"); любой мусор отбрасывается исключением → позиция станет nil
    private struct LenientNumber: Decodable {
        let value: Double

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let double = try? container.decode(Double.self) { value = double; return }
            if let int = try? container.decode(Int.self) { value = Double(int); return }
            if let string = try? container.decode(String.self) {
                let cleaned = string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .replacingOccurrences(of: ",", with: ".")
                if let double = Double(cleaned) { value = double; return }
            }
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Неразборчивое число positionPercent"
            ))
        }
    }

    /// Зажимает позицию 0-100; nil и нечисловые значения проходят как nil
    private static func clampedPositionPercent(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite else { return nil }
        return min(max(raw, 0.0), 100.0)
    }

    private func sampleForPrompt(_ sample: String) -> String {
        guard sample.count > Self.maxContextChars else { return sample }
        let lines = sample.components(separatedBy: "\n")
        let targetLines = max(1, lines.count * Self.maxContextChars / sample.count)
        let step = max(1, lines.count / targetLines)
        let sampled = stride(from: 0, to: lines.count, by: step).map { lines[$0] }
        return String(sampled.joined(separator: "\n").prefix(Self.maxContextChars))
    }
}
