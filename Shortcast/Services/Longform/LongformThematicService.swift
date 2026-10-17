import Foundation
import MLXLMCommon
import OSLog

/// Реализация ThematicConceptDiscovering для выявления тем Shortcast Cinema (SOLID)
final class LongformThematicService: ThematicConceptDiscovering, Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "Thematic")

    /// Максимум реплик-свидетелей, которые оставляем у одной темы (2–3 по промпту)
    static let maxEvidenceQuotes = 3

    /// Границы правила 6 промпта: 2–8 слов — иначе одинокая «в» набирает порог через `contains`
    static let minEvidenceQuoteWords = 2
    static let maxEvidenceQuoteWords = 8

    /// Короче 3 букв полное совпадение ловит служебные слова («в», «он») — не заземляем
    static let minThemeWordChars = 3

    /// 5 букв — морфологический запас стемма: «правд» ловит «правду», но не «правильно»
    static let minThemeStemChars = 5

    /// Подтверждением темы считаются минимум два РАЗНЫХ дословных носителя слова темы
    static let minThemeWordCarriers = 2

    /// Подсказка для LLM в роли сценариста-философа и вирусного YouTube-режиссера
    static func thematicSystemPrompt(movieTitle: String, genres: [String] = []) -> String {
        let genreContext: String
        if !genres.isEmpty {
            let genreList = genres.joined(separator: ", ")
            genreContext = """

            КРИТИЧЕСКИ ВАЖНО — ЖАНРОВЫЙ КОНТЕКСТ:
            Жанры фильма: \(genreList).
            Темы эссе ОБЯЗАНЫ строго отражать жанр и эмоциональную тональность фильма «\(movieTitle)».
            - Для романтических картин и мелодрам ЗАПРЕЩЕНЫ слоганы о криминальной силе, власти, преступности, подавлении. Исследуй: время, разлуку, судьбу, память, близость, ожидание, веру, прощение.
            - Для комедий и мюзиклов ЗАПРЕЩЕНЫ мрачные криминальные формулы. Исследуй: абсурд, искренность, мечту, хаос, дружбу, маску, свободу.
            - Для ужасов исследуй: страх, изоляцию, грех, одержимость, жертвоприношение.
            - Для боевиков исследуй: мужество, долг, братство, месть, цену победы.
            - Для научной фантастики исследуй: реальность, человечность, границу, память, свободу.
            - Для криминальных фильмов допустимы темы власти, лояльности, обмана, расплаты.
            - Для драм исследуй: выбор, жертву, правду, семью, достоинство.
            Темы ДОЛЖНЫ быть уникальными и адаптивными под КОНКРЕТНЫЙ фильм и его сюжет.
            """
        } else {
            genreContext = ""
        }

        return """
        Ты — элитный кинорежиссер, драматург и автор глубоких философских видео-эссе на YouTube для Shortcast Cinema.
        Твоя задача — проанализировать полный хронологический срез сценария фильма «\(movieTitle)», глубоко понять скрытый психологический и экзистенциальный конфликт героев и САМОСТОЯТЕЛЬНО ВЫБРАТЬ И ПРЕДЛОЖИТЬ ОДНУ ГЛАВНУЮ ТЕМУ ЭССЕ — фундаментальное ядро, которое ты извлёк из диалогов и жанровой тональности.
        \(genreContext)
        Требования к анализу:
        1. Выяви ОДНО мощное якорное слово темы (word) с большой буквы — оно ДОЛЖНО отражать жанр и эмоциональное ядро фильма.
        2. Сформулируй глубокий драматургический разбор сценария (aiReasoning): объясни автору эссе, почему именно эта тема является скрытым двигателем сюжета, как она раскрывается в поступках героев и почему зритель будет поражен этим смыслом.
        3. Предложи хлесткий слоган (tagline, 1 предложение), философский тезис о цене выбора/успеха (philosophicalPremise) и вирусный YouTube-заголовок (suggestedTitle) — хук-интригу от 2-го лица, ОБЯЗАТЕЛЬНО с названием фильма «\(movieTitle)», НЕ длиннее 100 символов, строго в формате «Хук | «Фильм»»; не приписывай фильму событий, которых в срезе нет.
        4. Предложи от 3 до 5 альтернативных граней фильма (alternativeConcepts), если автор захочет смонтировать ролик с другим смысловым акцентом.
        5. Не выдумывай имена, события и цитаты: используй ТОЛЬКО имена и факты из среза диалогов и справки о фильме.
        6. Для каждой темы верни evidenceQuotes — 2–3 КОРОТКИЕ ДОСЛОВНЫЕ реплики (2–8 слов) только из приведённого среза диалогов, в которых тема реально проявляется; придуманные реплики = брак ответа.

        ФОРМАТ ВЫВОДА:
        Ответь СТРОГО валидным JSON-объектом без лишних предисловий и комментариев:
        {
          "primaryConcept": {
            "word": "Время",
            "tagline": "Любовь, которой не страшно расстояние, но страшно опоздать на одну секунду.",
            "philosophicalPremise": "Время — единственный враг, которого невозможно победить, но можно обмануть, если успеешь сказать главное.",
            "suggestedTitle": "Эта история докажет: опоздать на минуту — значит потерять целую жизнь | «В погоне за счастьем».",
            "accentColorHex": "#F5D020",
            "evidenceQuotes": ["мы опоздали на одну секунду", "позвони мне завтра"]
          },
          "aiReasoning": "Глубокий разбор диалогов выявил центральный конфликт фильма...",
          "alternativeConcepts": [
            {
              "word": "Судьба",
              "tagline": "Случайных писем не бывает.",
              "philosophicalPremise": "Каждый выбор, который мы считаем случайным, — ответ на вопрос, который ещё не задан.",
              "suggestedTitle": "Ты когда-нибудь задумывался, что твоя жизнь — это чей-то ответ на молитву | «Дом у озера».",
              "accentColorHex": "#E8A0BF",
              "evidenceQuotes": ["случайных писем не бывает"]
            }
          ]
        }
        """
    }

    /// Сжимает ВЕСЬ транскрипт в хронологический срез для LLM: соседние реплики
    /// одной сцены (пауза < 0.8с) сливаются в одну строку с таймкодом начала.
    /// Формат `[MM:SS] текст` без дробных секунд и пустых строк — максимум
    /// покрытия сюжета при минимуме символов. `targetSegmentsCount` больше не
    /// используется как квота (оставлен для совместимости сигнатуры).
    static func stratifiedThematicSample(from transcript: Transcript, targetSegmentsCount: Int = 0) -> String {
        let segments = transcript.segments.filter { seg in
            !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !segments.isEmpty else { return "" }

        var lines: [String] = []
        var sceneStart = segments[0].start
        var sceneEnd = segments[0].end
        var sceneText = segments[0].text.trimmingCharacters(in: .whitespacesAndNewlines)

        for seg in segments.dropFirst() {
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let gap = seg.start - sceneEnd
            if gap < 0.8 {
                sceneText += " " + text
                sceneEnd = seg.end
            } else {
                lines.append(formatCompressedLine(start: sceneStart, text: sceneText))
                sceneStart = seg.start
                sceneEnd = seg.end
                sceneText = text
            }
        }
        lines.append(formatCompressedLine(start: sceneStart, text: sceneText))

        return lines.joined(separator: "\n")
    }

    /// Оконная версия того же среза (для контекста окна акта в AI-режиссёре): фильтр
    /// сегментов, пересекающих окно, затем тот же мердж реплик с паузой < 0.8с.
    /// Прореживание до символьного бюджета — задача вызывающего кода (line-stride).
    static func stratifiedThematicSample(from transcript: Transcript, in window: ClosedRange<Double>) -> String {
        let segments = transcript.segments.filter { seg in
            !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seg.end > window.lowerBound
                && seg.start < window.upperBound
        }
        guard !segments.isEmpty else { return "" }

        var lines: [String] = []
        var sceneStart = segments[0].start
        var sceneEnd = segments[0].end
        var sceneText = segments[0].text.trimmingCharacters(in: .whitespacesAndNewlines)

        for seg in segments.dropFirst() {
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let gap = seg.start - sceneEnd
            if gap < 0.8 {
                sceneText += " " + text
                sceneEnd = seg.end
            } else {
                lines.append(formatCompressedLine(start: sceneStart, text: sceneText))
                sceneStart = seg.start
                sceneEnd = seg.end
                sceneText = text
            }
        }
        lines.append(formatCompressedLine(start: sceneStart, text: sceneText))

        return lines.joined(separator: "\n")
    }

    private static func formatCompressedLine(start: Double, text: String) -> String {
        let minutes = Int(start) / 60
        let seconds = Int(start) % 60
        return String(format: "[%02d:%02d] %@", minutes, seconds, text)
    }

    private static func formatSegmentForPrompt(_ seg: TranscriptSegment) -> String {
        formatCompressedLine(start: seg.start, text: seg.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Глубоко анализирует полный сценарий фильма и возвращает структурированный результат с ОДНОЙ главной темой
    func discoverThematicAnalysis(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String? = nil,
        genres: [String] = [],
        modelManager: ModelManager? = nil
    ) async throws -> ThematicAnalysisResult {
        try await discoverThematicAnalysis(
            from: transcript,
            movieTitle: movieTitle,
            movieOverview: movieOverview,
            genres: genres,
            modelManager: modelManager,
            dossier: nil
        )
    }

    /// То же анализ, но с интернет-досье фильма (Википедия + ключевые слова TMDB) в промпте модели
    func discoverThematicAnalysis(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String? = nil,
        genres: [String] = [],
        modelManager: ModelManager? = nil,
        dossier: FilmDossier?
    ) async throws -> ThematicAnalysisResult {
        let sampleText = Self.stratifiedThematicSample(from: transcript)
        let search = TranscriptMomentSearchService()

        // 1. Всегда запускаем Director LLM на реальном транскрипте Whisper, если доступен modelManager
        if let mm = modelManager, !sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await mm.prepareDirectorIfNeeded()
            if let aiResult = await mm.momentFinder.analyzeThematicCore(
                transcriptSample: sampleText,
                movieTitle: movieTitle,
                movieOverview: movieOverview,
                genres: genres,
                dossier: dossier
            ) {
                // Тема обязана подтвердиться дословными репликами из транскрипта; выдуманные — брак
                let grounded = Self.ground(aiResult.allConcepts, in: transcript, search: search)
                if let head = grounded.first {
                    let reasoning: String
                    if head.word.caseInsensitiveCompare(aiResult.primaryConcept.word) == .orderedSame {
                        reasoning = head.aiReasoning ?? aiResult.aiReasoning
                    } else {
                        // разбор модели написан про свергнутую тему — поднятой не приписываем
                        reasoning = head.aiReasoning ?? Self.demotionReasoning(
                            promoted: head,
                            demoted: aiResult.primaryConcept
                        )
                    }
                    return ThematicAnalysisResult(
                        primaryConcept: head,
                        aiReasoning: Self.withNothingGroundedNotice(reasoning, concepts: grounded),
                        alternativeConcepts: Array(grounded.dropFirst())
                    )
                }
            }
        }

        // 2. Жанровая матрица: её темы заземляются по слову темы и помечаются как замена,
        //    а не как проверка реплик модели
        let degradation: String
        if modelManager == nil {
            degradation = "модель недоступна"
        } else if sampleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            degradation = "срез диалогов пуст"
        } else {
            degradation = "LLM не вернул структуру"
        }
        Self.logger.notice("Темы: жанровый фолбэк (\(degradation, privacy: .public)) — транскрипт \(transcript.segments.count, privacy: .public) реплик, срез \(sampleText.count, privacy: .public) символов")
        let fallbacks = Self.ground(
            fallbackConcepts(genres: genres),
            in: transcript,
            search: search,
            taxonomyFallback: true
        )
        return Self.fallbackAnalysis(movieTitle: movieTitle, transcript: transcript, concepts: fallbacks)
    }

    func discoverConcepts(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String? = nil,
        genres: [String] = [],
        forceAI: Bool = false,
        modelManager: ModelManager? = nil
    ) async throws -> [ThematicConcept] {
        let result = try await discoverThematicAnalysis(
            from: transcript,
            movieTitle: movieTitle,
            movieOverview: movieOverview,
            genres: genres,
            modelManager: modelManager
        )
        return result.allConcepts
    }

    /// Парсит структурированный ответ модели в ThematicAnalysisResult
    static func parseThematicAnalysis(from jsonText: String) -> ThematicAnalysisResult? {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Снимаем markdown обертки ```json ... ```
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
            clean = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 1. Попытка распарсить как объект { "primaryConcept": ..., "aiReasoning": ..., "alternativeConcepts": ... }
        if let startObj = clean.range(of: "{"),
           let endObj = clean.range(of: "}", options: .backwards),
           startObj.lowerBound <= endObj.lowerBound {
            let objJSON = String(clean[startObj.lowerBound..<endObj.upperBound])
            if let data = objJSON.data(using: .utf8) {
                struct RawObjectResponse: Decodable {
                    let primaryConcept: RawThematicConcept?
                    let aiReasoning: String?
                    let alternativeConcepts: [RawThematicConcept]?
                }

                if let parsed = try? JSONDecoder().decode(RawObjectResponse.self, from: data),
                   let p = parsed.primaryConcept,
                   let w = p.word?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty,
                   let tag = p.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
                    
                    let reasoning = parsed.aiReasoning?.trimmingCharacters(in: .whitespacesAndNewlines)
                        ?? "Сценарий раскрывает этот концепт как центральную философскую мысль картины."

                    let primaryConcept = ThematicConcept(
                        word: w,
                        tagline: tag,
                        philosophicalPremise: p.philosophicalPremise?.trimmingCharacters(in: .whitespacesAndNewlines) ?? tag,
                        suggestedTitle: p.suggestedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Этот фильм изменит твоё восприятие.",
                        accentColorHex: p.accentColorHex ?? "#F5D020",
                        isPrimaryChoice: true,
                        aiReasoning: reasoning,
                        evidenceQuotes: Self.sanitizedEvidenceQuotes(p.evidenceQuotes)
                    )

                    let alts = (parsed.alternativeConcepts ?? []).compactMap { item -> ThematicConcept? in
                        guard let iw = item.word?.trimmingCharacters(in: .whitespacesAndNewlines), !iw.isEmpty,
                              let itag = item.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !itag.isEmpty else { return nil }
                        return ThematicConcept(
                            word: iw,
                            tagline: itag,
                            philosophicalPremise: item.philosophicalPremise?.trimmingCharacters(in: .whitespacesAndNewlines) ?? itag,
                            suggestedTitle: item.suggestedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Правда, которую скрывает этот фильм.",
                            accentColorHex: item.accentColorHex ?? "#F5D020",
                            isPrimaryChoice: false,
                            aiReasoning: nil,
                            evidenceQuotes: Self.sanitizedEvidenceQuotes(item.evidenceQuotes)
                        )
                    }

                    return ThematicAnalysisResult(
                        primaryConcept: primaryConcept,
                        aiReasoning: reasoning,
                        alternativeConcepts: alts
                    )
                }
            }
        }

        // 2. Фолбэк на массив [ ... ] если модель вернула legacy формат
        let legacyList = parseConcepts(from: clean)
        if let first = legacyList.first {
            var primary = first
            primary.isPrimaryChoice = true
            let reasoning = "Анализ диалогов фильма выявил «\(first.word)» как определяющий конфликт сценария."
            primary.aiReasoning = reasoning
            let alts = Array(legacyList.dropFirst())
            return ThematicAnalysisResult(
                primaryConcept: primary,
                aiReasoning: reasoning,
                alternativeConcepts: alts
            )
        }

        return nil
    }

    /// Парсит структурированный ответ модели в список ThematicConcept (для совместимости)
    static func parseConcepts(from jsonText: String) -> [ThematicConcept] {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = clean.range(of: "["),
           let end = clean.range(of: "]", options: .backwards),
           start.lowerBound <= end.lowerBound {
            clean = String(clean[start.lowerBound..<end.upperBound])
        }

        if let data = clean.data(using: .utf8),
           let rawList = try? JSONDecoder().decode([RawThematicConcept].self, from: data) {
            let parsed = rawList.compactMap { item -> ThematicConcept? in
                guard let w = item.word?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty,
                      let tag = item.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty,
                      let prem = item.philosophicalPremise?.trimmingCharacters(in: .whitespacesAndNewlines), !prem.isEmpty,
                      let title = item.suggestedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
                else { return nil }
                return ThematicConcept(
                    word: w,
                    tagline: tag,
                    philosophicalPremise: prem,
                    suggestedTitle: title,
                    accentColorHex: item.accentColorHex ?? "#F5D020",
                    evidenceQuotes: Self.sanitizedEvidenceQuotes(item.evidenceQuotes)
                )
            }
            if !parsed.isEmpty {
                return parsed
            }
        }

        return []
    }

    /// Сырой концепт из ответа модели: `evidenceQuotes` декодируется снисходительно
    /// (массив, одиночная строка или отсутствие поля), чтобы кривое поле не убивало весь ответ
    private struct RawThematicConcept: Decodable {
        let word: String?
        let tagline: String?
        let philosophicalPremise: String?
        let suggestedTitle: String?
        let accentColorHex: String?
        let evidenceQuotes: [String]

        enum CodingKeys: String, CodingKey {
            case word, tagline, philosophicalPremise, suggestedTitle, accentColorHex, evidenceQuotes
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            word = try container.decodeIfPresent(String.self, forKey: .word)
            tagline = try container.decodeIfPresent(String.self, forKey: .tagline)
            philosophicalPremise = try container.decodeIfPresent(String.self, forKey: .philosophicalPremise)
            suggestedTitle = try container.decodeIfPresent(String.self, forKey: .suggestedTitle)
            accentColorHex = try container.decodeIfPresent(String.self, forKey: .accentColorHex)
            if let list = try? container.decode([String].self, forKey: .evidenceQuotes) {
                evidenceQuotes = list
            } else if let single = try? container.decode(String.self, forKey: .evidenceQuotes) {
                evidenceQuotes = [single]
            } else {
                evidenceQuotes = []
            }
        }
    }

    /// Чистые реплики-свидетели: без пустых строк, механически в границах правила 6
    /// (2–8 слов — одиночная «в» и десятисловный пересказ не доказательства) и не больше трёх
    static func sanitizedEvidenceQuotes(_ raw: [String]) -> [String] {
        raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
           .filter { quote in
               let words = quote.split(whereSeparator: { $0.isWhitespace }).count
               return words >= minEvidenceQuoteWords && words <= maxEvidenceQuoteWords
           }
           .prefix(maxEvidenceQuotes)
           .map { $0 }
    }

    /// Адаптивный фолбэк на основе жанровой семантической матрицы (SOLID: OCP).
    /// Per-film таблиц больше нет: одна и та же комбинация жанров даёт одни и те же
    /// темы независимо от названия фильма — привязка к материалу происходит в `ground`.
    func fallbackConcepts(genres: [String] = []) -> [ThematicConcept] {
        if !genres.isEmpty {
            return GenreThematicTaxonomy.synthesizeAdaptiveConcepts(genres: genres)
        }
        return GenreThematicTaxonomy.concepts(for: .universal)
    }

    // MARK: - Заземление тем транскриптом

    /// Подтверждает темы реальными строками транскрипта.
    /// Реплики модели: оставляем только те `evidenceQuotes`, которые `locateQuote` нашёл
    /// не ниже `momentMatchThreshold` (40), и храним ДОСЛОВНЫЙ текст найденного интервала,
    /// а не формулировку модели с её опечатками.
    /// Темы без реплик от модели заземляем словом темы — это замена: она помечена
    /// `quoteSource == .themeWordRescue` и залогирована отдельно, а не как подтверждение.
    /// Тема с нулём подтверждений уступает главную любой подтверждённой альтернативе; если
    /// не подтверждена ни одна, главной остаётся первая по порядку — и говорит об этом прямо.
    static func ground(
        _ concepts: [ThematicConcept],
        in transcript: Transcript,
        search: TranscriptMomentSearchService,
        taxonomyFallback: Bool = false
    ) -> [ThematicConcept] {
        var grounded: [ThematicConcept] = []
        grounded.reserveCapacity(concepts.count)

        for concept in concepts {
            var result = concept
            if concept.evidenceQuotes.isEmpty {
                let carriers = themeWordCarriers(of: concept.word, in: transcript)
                let lines = verbatimLines(from: carriers, limit: maxEvidenceQuotes)
                // один и тот же текст в трёх сегментах — не три свидетельства
                let confirmed = lines.count >= minThemeWordCarriers
                result.groundedQuotes = confirmed ? lines : []
                result.quoteSource = confirmed ? .themeWordRescue : .notGrounded
                if confirmed {
                    let origin = taxonomyFallback
                        ? "жанровая матрица, реплик от модели нет"
                        : "модель не вернула evidenceQuotes"
                    Self.logger.notice("Тема «\(concept.word, privacy: .public)»: \(origin, privacy: .public) — заземление по слову темы, строк \(lines.count, privacy: .public) из носителей \(carriers.count, privacy: .public); это замена репликам модели, а не подтверждение")
                }
            } else {
                var kept: [String] = []
                var seen: Set<String> = []
                for quote in concept.evidenceQuotes {
                    guard let line = verifiedVerbatimQuote(quote, in: transcript, search: search) else { continue }
                    let key = normalized(line)
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)
                    kept.append(line)
                    if kept.count >= maxEvidenceQuotes { break }
                }
                // выдуманные моделью реплики стеммом не спасаем: они обязаны умереть
                result.groundedQuotes = kept
                result.quoteSource = kept.isEmpty ? .notGrounded : .modelQuote
            }
            grounded.append(result)
        }
        guard !grounded.isEmpty else { return [] }

        if grounded[0].groundedQuotes.isEmpty {
            let demoted = grounded[0]
            var promoteIndex: Int?
            for i in 1..<grounded.count {
                if let best = promoteIndex {
                    if groundingRank(grounded[i]) > groundingRank(grounded[best]) { promoteIndex = i }
                } else if !grounded[i].groundedQuotes.isEmpty {
                    promoteIndex = i
                }
            }
            if let i = promoteIndex {
                var promoted = grounded.remove(at: i)
                // обоснование модели написано про брошенную тему — поднятой не приписываем
                if promoted.aiReasoning == nil || promoted.aiReasoning == demoted.aiReasoning {
                    promoted.aiReasoning = Self.demotionReasoning(promoted: promoted, demoted: demoted)
                }
                grounded.insert(promoted, at: 0)
                Self.logger.notice("Тема «\(demoted.word, privacy: .public)» не подтверждена ни одной репликой (0 из \(demoted.evidenceQuotes.count, privacy: .public)) — главной поднята «\(promoted.word, privacy: .public)»: подтверждённых строк \(promoted.groundedQuotes.count, privacy: .public), источник \(promoted.quoteSource.rawValue, privacy: .public)")
            } else {
                Self.logger.notice("Тема «\(demoted.word, privacy: .public)» не подтверждена (0 из \(demoted.evidenceQuotes.count, privacy: .public)) — среди \(grounded.count, privacy: .public) тем подтверждённых нет, главной остаётся незаземлённая «\(demoted.word, privacy: .public)»")
            }
        }

        // Флаг главной живёт только у index 0: свергнутая тема его теряет
        for i in 1..<grounded.count {
            grounded[i].isPrimaryChoice = false
        }

        if grounded[0].quoteSource == .modelQuote {
            Self.logger.notice("Тема «\(grounded[0].word, privacy: .public)» подтверждена \(grounded[0].groundedQuotes.count, privacy: .public) дословными строками транскрипта")
        }
        return grounded
    }

    /// Ранжирование кандидатов на повышение: проверенные реплики модели важнее замены
    /// по слову темы, при равном источнике — больше строк
    private static func groundingRank(_ concept: ThematicConcept) -> (Int, Int) {
        (concept.quoteSource == .modelQuote ? 1 : 0, concept.groundedQuotes.count)
    }

    /// Проверка реплики модели и возврат ДОСЛОВНОЙ строки транскрипта, а не её формулировки
    private static func verifiedVerbatimQuote(
        _ quote: String,
        in transcript: Transcript,
        search: TranscriptMomentSearchService
    ) -> String? {
        let clean = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard let located = search.locateQuote(clean, in: transcript),
              located.1 >= TranscriptMomentSearchService.momentMatchThreshold else { return nil }
        let slice = transcript.slice(start: located.0.lowerBound, end: located.0.upperBound)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slice.isEmpty else { return nil }
        return verbatimPrefix(of: slice, maxWords: maxEvidenceQuoteWords)
    }

    /// Обоснование жанрового фолбэка: только реальные счётчики лексики темы в транскрипте
    /// и честная пометка источника строк — никакой выдуманной пересказной прозы
    static func fallbackReasoning(
        movieTitle: String,
        concept: ThematicConcept,
        transcript: Transcript,
        origin: String = "жанровой матрицы"
    ) -> String {
        let sourceClause: String
        switch concept.quoteSource {
        case .modelQuote:
            sourceClause = " — дословные реплики модели, найденные в транскрипте"
        case .themeWordRescue:
            sourceClause = " — реплик от модели нет, это строки по слову темы (замена, не проверка реплик)"
        case .notGrounded:
            sourceClause = " — ни одной строкой тема не подтверждена"
        }
        return "Тема «\(concept.word)» взята из \(origin) — LLM-разбор «\(movieTitle)» был недоступен. "
            + "\(themeWordSummary(of: concept.word, in: transcript)); "
            + "подтверждено \(concept.groundedQuotes.count) реальными строками транскрипта\(sourceClause)."
    }

    /// Что нашлось по слову темы: формулировка обязана соответствовать реальному числу
    /// носителей — при нуле нельзя писать «формы найдены»
    static func themeWordSummary(of word: String, in transcript: Transcript) -> String {
        let total = transcript.segments.count
        guard let rule = themeWordRule(of: word) else {
            return "Слово темы короче \(minThemeWordChars) букв — сверять его нечем (реплик: \(total))"
        }
        let hits = themeWordCarriers(of: word, in: transcript).count
        if hits == 0 {
            return "Слово темы (\(rule.label)) не найдено ни в одной реплике из \(total)"
        }
        return "Слово темы (\(rule.label)) найдено в \(hits) репликах из \(total)"
    }

    /// Сборка фолбэк-результата: голова списка тем либо честная страховка, когда списка нет.
    /// Чистая функция: обе ветки проверяются тестами без модели (production-вход — матрица).
    static func fallbackAnalysis(
        movieTitle: String,
        transcript: Transcript,
        concepts: [ThematicConcept]
    ) -> ThematicAnalysisResult {
        let primary = concepts.first ?? Self.ungroundedConcept(movieTitle: movieTitle, transcript: transcript)
        let reasoning = Self.withNothingGroundedNotice(
            Self.fallbackReasoning(
                movieTitle: movieTitle,
                concept: primary,
                transcript: transcript,
                origin: concepts.isEmpty ? "страховки пустого списка тем" : "жанровой матрицы"
            ),
            concepts: concepts
        )
        var head = primary
        head.aiReasoning = reasoning
        return ThematicAnalysisResult(
            primaryConcept: head,
            aiReasoning: reasoning,
            alternativeConcepts: Array(concepts.dropFirst())
        )
    }

    /// Голова без подтверждений остаётся главной только по порядку — причина выбора обязана это говорить
    static func nothingGroundedNotice(_ concepts: [ThematicConcept]) -> String? {
        guard let head = concepts.first, concepts.allSatisfy({ $0.groundedQuotes.isEmpty }) else { return nil }
        return "Ни одна из \(concepts.count) тем не подтверждена ни одной дословной строкой транскрипта — "
            + "главной осталась «\(head.word)» по порядку, а не по доказательствам."
    }

    static func withNothingGroundedNotice(_ reasoning: String, concepts: [ThematicConcept]) -> String {
        guard let notice = nothingGroundedNotice(concepts) else { return reasoning }
        return reasoning.isEmpty ? notice : reasoning + "\n" + notice
    }

    /// Нижняя страховка «подтвердить нечем»: текст выводится из реальных счётчиков транскрипта
    static func ungroundedConcept(movieTitle: String, transcript: Transcript) -> ThematicConcept {
        ThematicConcept(
            word: "Молчание",
            tagline: "В транскрипте фильма \(transcript.segments.count) реплик — тему заявить нечем.",
            philosophicalPremise: "Ни одна тема не подтверждена ни одной реальной строкой транскрипта.",
            suggestedTitle: "Фильм без единой подтверждённой реплики | «\(movieTitle)»"
        )
    }

    /// Обоснование повышения альтернативы: только реальные счётчики обеих тем
    static func demotionReasoning(promoted: ThematicConcept, demoted: ThematicConcept) -> String {
        let basis = promoted.quoteSource == .modelQuote
            ? "дословные реплики модели"
            : "строки по слову темы вместо реплик модели"
        return "Тема «\(promoted.word)» поднята главной: у «\(demoted.word)» не подтверждена ни одна из "
            + "\(demoted.evidenceQuotes.count) реплик, а у «\(promoted.word)» подтверждено строк: "
            + "\(promoted.groundedQuotes.count) (источник: \(basis))."
    }

    /// Сегменты-носители слова темы: полное совпадение для коротких слов и 5-буквенный стемм
    /// для длинных — без `contains`-ветки `wordsMatch`, ловящей предлог «в» внутри слова
    static func themeWordCarriers(of word: String, in transcript: Transcript) -> [TranscriptSegment] {
        guard let rule = themeWordRule(of: word) else { return [] }
        var hits: [(segment: TranscriptSegment, matches: Int)] = []
        for seg in transcript.segments {
            // галлюцинации Whisper и однословные обрывки тему подтвердить не могут
            guard !TranscriptSuspicion.isSuspicious(seg) else { continue }
            let tokens = normalized(seg.text).split(separator: " ").map(String.init)
            guard tokens.count >= minEvidenceQuoteWords else { continue }
            let matches = tokens.filter { rule.exact ? $0 == rule.pattern : $0.hasPrefix(rule.pattern) }.count
            guard matches > 0 else { continue }
            hits.append((seg, matches))
        }
        // сильные носители раньше, при равной силе — хронология фильма
        hits.sort {
            if $0.matches != $1.matches { return $0.matches > $1.matches }
            return $0.segment.start < $1.segment.start
        }
        return hits.map(\.segment)
    }

    /// Чем сверяем слово темы: короче стемма — целиком, иначе префикс ловит чужие слова
    /// («долг»→«долгий», «цена»→«центр»), а тема из 3 букв («Эго») не получала носителей вовсе
    private static func themeWordRule(of word: String) -> ThemeWordRule? {
        guard let first = normalized(word).split(separator: " ").first.map(String.init),
              first.count >= minThemeWordChars else { return nil }
        if first.count < minThemeStemChars {
            return ThemeWordRule(pattern: first, exact: true)
        }
        return ThemeWordRule(pattern: String(first.prefix(minThemeStemChars)), exact: false)
    }

    private struct ThemeWordRule {
        let pattern: String
        let exact: Bool
        var label: String { exact ? "полное совпадение «\(pattern)»" : "стемм «\(pattern)»" }
    }

    /// Дословные строки носителей: не длиннее 8 слов, без повторов
    private static func verbatimLines(from segments: [TranscriptSegment], limit: Int) -> [String] {
        var lines: [String] = []
        var seen: Set<String> = []
        for seg in segments {
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let line = verbatimPrefix(of: text, maxWords: maxEvidenceQuoteWords)
            guard !line.isEmpty else { continue }
            let key = normalized(line)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            lines.append(line)
            if lines.count >= limit { break }
        }
        return lines
    }

    /// Дословный префикс строки транскрипта: обрезаем по оригинальным символам,
    /// сохраняя знаки препинания, — хранимое остаётся цитатой из транскрипта
    private static func verbatimPrefix(of text: String, maxWords: Int) -> String {
        let tokens = text.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count > maxWords else { return text }
        return String(text[..<tokens[maxWords - 1].endIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Нормализация нужна для ключей дедупликации и разбивки слова темы; совпадение
    /// реплик модели ищет TranscriptMomentSearchService.locateQuote, не второй матчер
    private static func normalized(_ text: String) -> String {
        var result = ""
        for char in text.lowercased() {
            result.append(char.isLetter || char.isNumber ? char : " ")
        }
        return result.split(separator: " ").joined(separator: " ")
    }
}
