import Foundation
import MLXLMCommon

/// Предлагает 3-7 культовых/узнаваемых моментов фильма локальной LLM (Director) строго под
/// утверждённую тему эссе. Промпт и парсинг живут здесь, сам вызов модели зеркалит
/// MomentFinderService.analyzeActDescriptors. При любом сбое возвращает [] — незаметная
/// деградация без LLM. Никаких захардкоженных названий фильмов.
struct CultMomentProposalService: Sendable {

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
        - Каждый момент должен работать на выбранную тему: объясни, как именно он её усиливает.
        - quoteFragments: 2-4 варианта одной и той же ключевой фразы по 2-6 слов, как она могла прозвучать \
        в русском дубляже фильма. Варианты нужны из-за ошибок автоматического распознавания речи: \
        дай близкие написания (с опечатками распознавания, другим порядком слов, частичными совпадениями).
        - rationale: почему этот момент культовый или виральный (1-2 предложения).
        - thesisRelevance: как именно момент усиливает тему эссе (1-2 предложения).

        ФОРМАТ ВЫВОДА:
        Ответь СТРОГО валидным JSON-массивом объектов без markdown-обёрток, без комментариев и без текста до или после массива:
        [
          {
            "quoteFragments": ["вариант фразы 1", "вариант фразы 2"],
            "rationale": "почему момент культовый/виральный",
            "thesisRelevance": "как усиливает тему эссе"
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
        promptParts.append("Предложи от 3 до 7 культовых/узнаваемых моментов фильма, которые усиливают выбранную тему. Верни СТРОГО валидный JSON-массив:")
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
                Self.log("proposeMoments FAILED: \(type(of: error)) — \(error.localizedDescription)")
                return []
            }
            Self.log("proposeMoments output (attempt \(attempt), \(raw.count) chars)")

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
            guard !fragments.isEmpty else { return nil }
            return CultMoment(
                quoteFragments: fragments,
                rationale: item.rationale?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                thesisRelevance: item.thesisRelevance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        }
        guard !parsed.isEmpty else { return [] }
        return Array(parsed.prefix(7))
    }

    // MARK: - Helpers

    private func sampleForPrompt(_ sample: String) -> String {
        guard sample.count > Self.maxContextChars else { return sample }
        let lines = sample.components(separatedBy: "\n")
        let targetLines = max(1, lines.count * Self.maxContextChars / sample.count)
        let step = max(1, lines.count / targetLines)
        let sampled = stride(from: 0, to: lines.count, by: step).map { lines[$0] }
        return String(sampled.joined(separator: "\n").prefix(Self.maxContextChars))
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("[shortcast/cult-moments] \(message)\n".utf8))
    }
}
