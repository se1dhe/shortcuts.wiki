import Testing
import Foundation
@testable import Shortcast

@Suite("ThematicParsing Tests")
struct ThematicParsingTests {

    @Test("parseThematicAnalysis parses structured JSON with primary concept, reasoning and alternatives")
    func testParseStructuredAnalysis() {
        let json = """
        ```json
        {
          "primaryConcept": {
            "word": "Эго",
            "tagline": "Твой главный враг прячется там, где ты меньше всего будешь его искать — в твоей голове.",
            "philosophicalPremise": "Единственный способ победить внутреннего врага — перестать кормить собственную гордость.",
            "suggestedTitle": "Этот фильм уничтожит твою гордость. Философия Револьвера",
            "accentColorHex": "#F5D020"
          },
          "aiReasoning": "В диалогах Джейка Грина ключевой конфликт строится вокруг борьбы с внутренним голосом («твой лучший разводчик — это твой голос в голове»). Это смысловое ядро фильма.",
          "alternativeConcepts": [
            {
              "word": "Обман",
              "tagline": "Единственный способ стать умнее — играть с более умным противником.",
              "philosophicalPremise": "Первое правило шахмат: защищай свои интересы.",
              "suggestedTitle": "Ты проиграешь, если не поймешь эту разводку.",
              "accentColorHex": "#F5D020"
            },
            {
              "word": "Страх",
              "tagline": "Страх потери контроля разрушает человека быстрее любой пули.",
              "philosophicalPremise": "Пока ты боишься потерять то, чем дорожишь — тобой управляет кто-то другой.",
              "suggestedTitle": "Твой главный страх управляет каждым твоим решением.",
              "accentColorHex": "#E50914"
            }
          ]
        }
        ```
        """

        let result = LongformThematicService.parseThematicAnalysis(from: json)
        #expect(result != nil)
        #expect(result?.primaryConcept.word == "Эго")
        #expect(result?.primaryConcept.isPrimaryChoice == true)
        #expect(result?.aiReasoning.contains("Джейка Грина") == true)
        #expect(result?.alternativeConcepts.count == 2)
        #expect(result?.allConcepts.count == 3)
        #expect(result?.allConcepts.first?.word == "Эго")
    }

    @Test("parseThematicAnalysis gracefully converts legacy array format to structured result")
    func testParseLegacyArrayFallback() {
        let json = """
        [
          {
            "word": "Характер",
            "tagline": "Способность стоять до конца.",
            "philosophicalPremise": "Истинная сила проявляется в испытаниях.",
            "suggestedTitle": "В этом мире нельзя быть слабым.",
            "accentColorHex": "#F5D020"
          },
          {
            "word": "Терпение",
            "tagline": "Выдержка определяет победителя.",
            "philosophicalPremise": "Большинство сдается за шаг до победы.",
            "suggestedTitle": "Ты никогда не узнаешь, насколько был близок!",
            "accentColorHex": "#F5D020"
          }
        ]
        """

        let result = LongformThematicService.parseThematicAnalysis(from: json)
        #expect(result != nil)
        #expect(result?.primaryConcept.word == "Характер")
        #expect(result?.primaryConcept.isPrimaryChoice == true)
        #expect(result?.alternativeConcepts.count == 1)
        #expect(result?.alternativeConcepts.first?.word == "Терпение")
        #expect(result?.allConcepts.count == 2)
    }

    @Test("stratifiedThematicSample covers the whole transcript with compressed timecoded lines")
    func testStratifiedSampleCoversAllActs() {
        var segments: [TranscriptSegment] = []
        for i in 0..<200 {
            let start = Double(i) * 30.0
            let end = start + 25.0
            segments.append(
                TranscriptSegment(
                    start: start,
                    end: end,
                    text: "Реплика номер \(i) в ключевом диалоге сцены",
                    words: []
                )
            )
        }

        let transcript = Transcript(
            segments: segments,
            language: "ru"
        )

        let sample = LongformThematicService.stratifiedThematicSample(from: transcript)
        // First scene (00:00) and last scene (~99:30) must both be present —
        // i.e. the sample spans the entire film, not just a prefix.
        #expect(sample.contains("[00:00]"))
        #expect(sample.contains("Реплика номер 0 "))
        #expect(sample.contains("Реплика номер 199 "))
        #expect(sample.count > 1000)
    }

    @Test("промпт требует дословные evidenceQuotes и запрещает выдуманные события")
    func testPromptRequiresEvidenceQuotes() {
        let prompt = LongformThematicService.thematicSystemPrompt(movieTitle: "Тестовый фильм", genres: ["драма"])
        #expect(prompt.contains("evidenceQuotes"))
        #expect(prompt.contains("2–3 КОРОТКИЕ ДОСЛОВНЫЕ реплики (2–8 слов)"))
        #expect(prompt.contains("придуманные реплики = брак ответа"))
        #expect(prompt.contains("не приписывай фильму событий, которых в срезе нет"))
        // поле обязаны оба объекта FORMAT-блока: primaryConcept и alternativeConcepts
        #expect(prompt.components(separatedBy: "\"evidenceQuotes\"").count - 1 >= 2)
    }

    @Test("parseThematicAnalysis декодирует evidenceQuotes снисходительно")
    func testParseEvidenceQuotesTolerant() {
        let json = """
        {
          "primaryConcept": {
            "word": "Время",
            "tagline": "Слоган темы.",
            "evidenceQuotes": ["опоздали на секунду", "", "   ", "ждём звонка", "в", "пятая реплика", "это очень длинная реплика из девяти слов ровно", "шестая реплика"]
          },
          "aiReasoning": "Разбор диалогов...",
          "alternativeConcepts": [
            { "word": "Судьба", "tagline": "Слоган2.", "evidenceQuotes": "одна строка вместо массива" },
            { "word": "Память", "tagline": "Слоган3." }
          ]
        }
        """

        let result = LongformThematicService.parseThematicAnalysis(from: json)
        #expect(result != nil)
        // пустые строки вырезаны, количество ограничено эталонными тремя
        #expect(result?.primaryConcept.evidenceQuotes == ["опоздали на секунду", "ждём звонка", "пятая реплика"])
        // одиночная строка вместо массива не убивает ответ
        #expect(result?.alternativeConcepts.first?.evidenceQuotes == ["одна строка вместо массива"])
        // отсутствие поля = пустой список, а не отказ парсинга
        #expect(result?.alternativeConcepts.last?.evidenceQuotes == [])
    }

    @Test("правило 6 (2–8 слов) проверяется механически, а не на слово модели")
    func testSanitizedEvidenceQuotesEnforcesWordBounds() {
        let longQuote = (1...9).map { "слово\($0)" }.joined(separator: " ")
        let cleaned = LongformThematicService.sanitizedEvidenceQuotes([
            "в",                       // одно слово набирает порог через contains — не реплика
            "  ",
            "два слова",
            longQuote,                 // 9 слов — пересказ, а не дословная короткая реплика
            "реплика из трёх слов"
        ])
        #expect(cleaned == ["два слова", "реплика из трёх слов"])

        let parsed = LongformThematicService.parseThematicAnalysis(from: """
        { "primaryConcept": { "word": "Власть", "tagline": "Т.", "evidenceQuotes": ["в", "\(longQuote)", "нормальная реплика из двух"] } }
        """)
        #expect(parsed?.primaryConcept.evidenceQuotes == ["нормальная реплика из двух"])
    }

    @Test("ground хранит дословную строку транскрипта, а не опечатку модели; выдуманная реплика умирает")
    func testGroundStoresVerbatimTranscriptLineNotModelParaphrase() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 10.0, end: 14.0, text: "Ты не сможешь уйти от того, кто ты есть.", words: []),
            TranscriptSegment(start: 18.0, end: 21.0, text: "И это единственный выход.", words: [])
        ], language: "ru")

        let concept = ThematicConcept(
            word: "Идентичность",
            tagline: "Тезис о себе.",
            philosophicalPremise: "Тезис.",
            suggestedTitle: "Заголовок.",
            evidenceQuotes: [
                "не сможещь уйти от того кто ты",
                "звёзды шепчут твоё имя в темноте"
            ]
        )

        let grounded = LongformThematicService.ground([concept], in: transcript, search: TranscriptMomentSearchService())
        let quotes = grounded.first?.groundedQuotes ?? []
        // реплика с опечаткой распознавания подтвердилась — но храним текст транскрипта,
        // обрезанный по правилу 8 слов, а не формулировку модели
        #expect(quotes == ["Ты не сможешь уйти от того, кто ты"])
        #expect(transcript.fullText.contains(quotes.first ?? "") == true)
        #expect(grounded.first?.quoteSource == .modelQuote)
        #expect(grounded.first?.modelQuotesVerified == true)
        #expect(grounded.first?.evidenceQuotes.count == 2)
        #expect(grounded.first?.quoteGrounded == true)
    }

    @Test("концепт без подтверждённых реплик не становится главным и не получает чужое обоснование")
    func testUnconfirmedConceptIsNotPrimary() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 5.0, end: 9.0, text: "Я отдал за это всю свою жизнь.", words: []),
            TranscriptSegment(start: 12.0, end: 16.0, text: "Больше выбирать не придётся.", words: [])
        ], language: "ru")

        let invented = ThematicConcept(
            word: "Эго",
            tagline: "Слоган про гордость.",
            philosophicalPremise: "Тезис.",
            suggestedTitle: "Заголовок.",
            aiReasoning: "Разбор модели написан про гордость",
            evidenceQuotes: ["выдуманный хлыст о гордости", "ещё одна несуществующая реплика"]
        )
        let groundedAlt = ThematicConcept(
            word: "Жертва",
            tagline: "Слоган про цену.",
            philosophicalPremise: "Тезис.",
            suggestedTitle: "Заголовок.",
            evidenceQuotes: ["я отдал за это всю жизнь"]
        )

        let grounded = LongformThematicService.ground([invented, groundedAlt], in: transcript, search: TranscriptMomentSearchService())
        #expect(grounded.first?.word == "Жертва")
        #expect(grounded.first?.groundedQuotes == ["Я отдал за это всю свою жизнь."])
        #expect(grounded.first?.quoteSource == .modelQuote)
        #expect(grounded.first?.isPrimaryChoice == false)
        // обоснование брошенной темы не переезжает к поднятой
        let promotedReasoning = grounded.first?.aiReasoning ?? ""
        #expect(!promotedReasoning.contains("Разбор модели написан про гордость"))
        #expect(promotedReasoning.contains("не подтверждена ни одна из 2 реплик"))
        #expect(grounded.last?.word == "Эго")
        #expect(grounded.last?.groundedQuotes.isEmpty == true)
        #expect(grounded.last?.quoteSource == .notGrounded)
        #expect(grounded.last?.quoteGrounded == false)
        #expect(grounded.last?.aiReasoning == "Разбор модели написан про гордость")
    }

    @Test("жанровая тема без реплик модели получает дословные строки транскрипта как ЗАМЕНУ")
    func testGroundStemFallbackForGenreConcept() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 6.0, text: "Это настоящая свобода, о которой мы говорили.", words: []),
            TranscriptSegment(start: 8.0, end: 11.0, text: "Свободы в этом городе больше нет.", words: []),
            TranscriptSegment(start: 13.0, end: 17.0, text: "Каждый выбирает сам.", words: [])
        ], language: "ru")

        let concept = ThematicConcept(
            word: "Свобода",
            tagline: "Слоган из матрицы.",
            philosophicalPremise: "Тезис из матрицы.",
            suggestedTitle: "Заголовок из матрицы."
        )

        let grounded = LongformThematicService.ground([concept], in: transcript, search: TranscriptMomentSearchService())
        let quotes = grounded.first?.groundedQuotes ?? []
        #expect(quotes.count == 2)
        // хранимое — дословные строки транскрипта
        #expect(transcript.fullText.contains(quotes.first ?? "") == true)
        #expect(grounded.first?.quoteSource == .themeWordRescue)
        #expect(grounded.first?.modelQuotesVerified == false)
        // строки обязаны быть дословными фрагментами транскрипта — их находит locateQuote
        let search = TranscriptMomentSearchService()
        for quote in quotes {
            guard let located = search.locateQuote(quote, in: transcript) else {
                Issue.record("реплика фолбэка не найдена в транскрипте: «\(quote)»")
                continue
            }
            #expect(located.1 >= TranscriptMomentSearchService.momentMatchThreshold)
        }
    }

    @Test("стемм из 4 букв больше не подтверждает тему: правда≠правильно, цена≠центр, маска≠масштаб")
    func testShortStemFalsePositivesDoNotConfirmTheme() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 8.0, text: "Ты всё сделал правильно, мы говорим правильно.", words: []),
            TranscriptSegment(start: 10.0, end: 16.0, text: "Наш центральный офис в центре квартала.", words: []),
            TranscriptSegment(start: 18.0, end: 24.0, text: "Это масштабный проект, а не маски-шоу.", words: []),
            TranscriptSegment(start: 26.0, end: 32.0, text: "Мы должны ему доллары, почти два доллара.", words: [])
        ], language: "ru")

        let concepts = ["Правда", "Цена", "Маска", "Долг"].map {
            ThematicConcept(word: $0, tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        }
        // ложные стеммы отвергает само правило сверки: кандидатов ноль, а не «мало»
        #expect(LongformThematicService.themeWordCarriers(of: "Правда", in: transcript).isEmpty)
        #expect(LongformThematicService.themeWordCarriers(of: "Цена", in: transcript).isEmpty)
        #expect(LongformThematicService.themeWordCarriers(of: "Маска", in: transcript).isEmpty)
        #expect(LongformThematicService.themeWordCarriers(of: "Долг", in: transcript).isEmpty)

        let grounded = LongformThematicService.ground(concepts, in: transcript, search: TranscriptMomentSearchService())
        for concept in grounded {
            #expect(concept.groundedQuotes.isEmpty, "«\(concept.word)» подтверждён ложной строкой: \(concept.groundedQuotes)")
            #expect(concept.quoteSource == .notGrounded)
            #expect(concept.quoteGrounded == false)
        }

        // та же тема подтверждается, когда слово темы звучит по-настоящему
        let realTranscript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 8.0, text: "Такова правда этого дома, вся правда.", words: []),
            TranscriptSegment(start: 10.0, end: 16.0, text: "Правду ты услышишь позже, не раньше.", words: [])
        ], language: "ru")
        #expect(LongformThematicService.themeWordCarriers(of: "Правда", in: realTranscript).count == 2)
        let truth = ThematicConcept(word: "Правда", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let rescued = LongformThematicService.ground([truth], in: realTranscript, search: TranscriptMomentSearchService())
        #expect(rescued.first?.groundedQuotes.count == 2)
    }

    @Test("одиночное ложное совпадение отвергает правило стемма, а не гейт «≥2 носителя»")
    func testFalseStemMatchIsRejectedByStemRuleNotByCarrierGate() {
        let transcript = Transcript(segments: [
            // настоящая тема: два носителя → заземляется
            TranscriptSegment(start: 2.0, end: 8.0, text: "Такова правда этого дома, вся правда.", words: []),
            TranscriptSegment(start: 10.0, end: 16.0, text: "Правду ты услышишь позже, не раньше.", words: []),
            // чужие слова на «долг»: их ТРИ, поэтому гейт «≥2» тут ни при чём —
            // короткое слово темы сверяется целиком и носителей даёт ноль
            TranscriptSegment(start: 18.0, end: 24.0, text: "Это был долгий разговор, очень долгий.", words: []),
            TranscriptSegment(start: 26.0, end: 32.0, text: "Долгими были только часы в пустом коридоре.", words: []),
            TranscriptSegment(start: 34.0, end: 40.0, text: "Мы говорили долго и правильно весь вечер.", words: [])
        ], language: "ru")

        #expect(LongformThematicService.themeWordCarriers(of: "Долг", in: transcript).isEmpty)
        #expect(LongformThematicService.themeWordCarriers(of: "Правда", in: transcript).count == 2)

        let debt = ThematicConcept(word: "Долг", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let truth = ThematicConcept(word: "Правда", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let grounded = LongformThematicService.ground([debt, truth], in: transcript, search: TranscriptMomentSearchService())
        #expect(grounded.first?.word == "Правда")
        #expect(grounded.first?.quoteSource == .themeWordRescue)
        #expect(grounded.first?.groundedQuotes.count == 2)
        #expect(grounded.last?.word == "Долг")
        #expect(grounded.last?.groundedQuotes.isEmpty == true)
        #expect(grounded.last?.quoteSource == .notGrounded)
        for line in grounded.first?.groundedQuotes ?? [] {
            #expect(transcript.fullText.contains(line), "строка не из транскрипта: «\(line)»")
        }
    }

    @Test("3-буквенная тема сверяется полным словом: счётчик в обосновании не врёт")
    func testFallbackReasoningCountsThreeLetterThemeWord() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 6.0, text: "Твоё эго мешает тебе слышать других.", words: []),
            TranscriptSegment(start: 8.0, end: 12.0, text: "Эго — единственная ставка в этой игре.", words: []),
            // «эгоизм» — не полное совпадение: носителей два, а не три
            TranscriptSegment(start: 14.0, end: 18.0, text: "Твой эгоизм не имеет границ, запомни.", words: []),
            TranscriptSegment(start: 20.0, end: 24.0, text: "Ну что, договорились наконец?", words: [])
        ], language: "ru")

        #expect(LongformThematicService.themeWordCarriers(of: "Эго", in: transcript).count == 2)

        let concept = ThematicConcept(word: "Эго", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let grounded = LongformThematicService.ground([concept], in: transcript, search: TranscriptMomentSearchService())
        #expect(grounded.first?.quoteSource == .themeWordRescue)
        #expect(grounded.first?.groundedQuotes.count == 2)

        let reasoning = LongformThematicService.fallbackReasoning(
            movieTitle: "Фильм",
            concept: grounded.first ?? concept,
            transcript: transcript
        )
        #expect(reasoning.contains("Слово темы (полное совпадение «эго») найдено в 2 репликах из 4"))
        #expect(!reasoning.contains("0 репликах"))
        #expect(reasoning.contains("подтверждено 2 реальными строками"))
    }

    @Test("один верный носитель тему не подтверждает, а слово короче порога само об этом пишет")
    func testSingleCarrierAndLengthFloorReportHonestCounts() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 6.0, text: "Око видит только тьму впереди.", words: []),
            TranscriptSegment(start: 8.0, end: 12.0, text: "Мы идём в темноту, только в темноту.", words: [])
        ], language: "ru")

        // единственное верное совпадение = один носитель: гейт «≥2» его отвергает
        #expect(LongformThematicService.themeWordCarriers(of: "Око", in: transcript).count == 1)
        let eye = ThematicConcept(word: "Око", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let grounded = LongformThematicService.ground([eye], in: transcript, search: TranscriptMomentSearchService())
        #expect(grounded.first?.groundedQuotes.isEmpty == true)
        #expect(grounded.first?.quoteSource == .notGrounded)

        // слово короче 3 букв не заземляется вовсе — и текст не обещает «найденные формы»
        #expect(LongformThematicService.themeWordCarriers(of: "Ок", in: transcript).isEmpty)
        let tiny = ThematicConcept(word: "Ок", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let reasoning = LongformThematicService.fallbackReasoning(
            movieTitle: "Фильм",
            concept: tiny,
            transcript: transcript
        )
        #expect(reasoning.contains("Слово темы короче 3 букв"))
        #expect(!reasoning.contains("формы найдены"))
    }

    @Test("ни одна тема не подтверждена: причина выбора говорит об этом, а не молчит")
    func testNothingGroundedNoticeIsHonest() {
        let choice = ThematicConcept(word: "Выбор", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let sacrifice = ThematicConcept(word: "Жертва", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let notice = LongformThematicService.nothingGroundedNotice([choice, sacrifice])
        #expect(notice?.contains("Ни одна из 2 тем не подтверждена ни одной дословной строкой транскрипта") == true)
        #expect(notice?.contains("главной осталась «Выбор» по порядку, а не по доказательствам") == true)

        // подтверждена хотя бы одна тема — фраза про «ни одну» запрещена
        let grounded = ThematicConcept(
            word: "Власть",
            tagline: "Т.",
            philosophicalPremise: "П.",
            suggestedTitle: "З.",
            groundedQuotes: ["Власть не терпит соперников, запомни это."],
            quoteSource: .themeWordRescue
        )
        #expect(LongformThematicService.nothingGroundedNotice([grounded, choice]) == nil)
        #expect(LongformThematicService.nothingGroundedNotice([]) == nil)
        #expect(LongformThematicService.withNothingGroundedNotice("Разбор.", concepts: [grounded]) == "Разбор.")
        let appended = LongformThematicService.withNothingGroundedNotice("Разбор.", concepts: [choice])
        #expect(appended.contains("\nНи одна из 1 тем не подтверждена"))
        #expect(appended.hasPrefix("Разбор."))
    }

    @Test("сборка фолбэка: обе ветки — голова матрицы и страховка пустого списка — проходимы")
    func testFallbackAnalysisCoversHeadAndInsuranceArms() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 1.0, end: 4.0, text: "Ни одной реплики о теме.", words: []),
            TranscriptSegment(start: 6.0, end: 9.0, text: "Тишина в этом пустом зале.", words: [])
        ], language: "ru")

        // ветка страховки: список тем пуст → текст обязан называть реальные счётчики
        let empty = LongformThematicService.fallbackAnalysis(movieTitle: "Фильм", transcript: transcript, concepts: [])
        #expect(empty.primaryConcept.word == "Молчание")
        #expect(empty.primaryConcept.isPrimaryChoice == true)
        #expect(empty.primaryConcept.quoteGrounded == false)
        #expect(empty.alternativeConcepts.isEmpty)
        #expect(empty.aiReasoning.contains("страховки пустого списка тем"))
        #expect(empty.aiReasoning.contains("подтверждено 0 реальными строками"))

        // ветка головы матрицы: тема с заменой вместо реплик модели
        let head = ThematicConcept(
            word: "Власть",
            tagline: "Т.",
            philosophicalPremise: "П.",
            suggestedTitle: "З.",
            groundedQuotes: ["Власть не терпит соперников, запомни это."],
            quoteSource: .themeWordRescue
        )
        let withHead = LongformThematicService.fallbackAnalysis(
            movieTitle: "Фильм",
            transcript: transcript,
            concepts: [head, ThematicConcept(word: "Выбор", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")]
        )
        #expect(withHead.primaryConcept.word == "Власть")
        #expect(withHead.primaryConcept.isPrimaryChoice == true)
        #expect(withHead.alternativeConcepts.map { $0.word } == ["Выбор"])
        #expect(withHead.aiReasoning.contains("жанровой матрицы"))
        #expect(withHead.aiReasoning.contains("реплик от модели нет"))
        // одна тема подтверждена → врать про «ни одна» нельзя
        #expect(!withHead.aiReasoning.contains("Ни одна из"))
    }

    @Test("дедупликация строк и отказ подозрительным сегментам Whisper")
    func testThemeWordRescueDedupsAndSkipsSuspiciousSegments() {
        let loopedLine = "Свобода без границ — это просто хаос."
        let transcript = Transcript(segments: [
            // галлюцинация Whisper: низкая уверенность — не свидетель
            TranscriptSegment(start: 1.0, end: 5.0, text: "Свобода это иллюзия выбора.", words: [], avgLogprob: -2.5),
            // одно и то же титр-повторение в двух сегментах — не два свидетельства
            TranscriptSegment(start: 6.0, end: 10.0, text: loopedLine, words: []),
            TranscriptSegment(start: 12.0, end: 16.0, text: loopedLine, words: []),
            TranscriptSegment(start: 18.0, end: 22.0, text: "Ты называешь свободой то, что боишься.", words: [])
        ], language: "ru")

        let concept = ThematicConcept(word: "Свобода", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let grounded = LongformThematicService.ground([concept], in: transcript, search: TranscriptMomentSearchService())
        let quotes = grounded.first?.groundedQuotes ?? []
        #expect(Set(quotes).count == quotes.count)
        #expect(quotes.count == 2)
        #expect(quotes.contains(loopedLine))
        #expect(quotes.contains("Ты называешь свободой то, что боишься."))
        #expect(!quotes.contains(where: { $0.contains("иллюзия") }))
    }

    @Test("одна зациклленная строка не считается двумя подтверждениями")
    func testSingleRepeatedCarrierTextIsNotConfirmation() {
        let loopedLine = "Свобода без границ — это просто хаос."
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 6.0, end: 10.0, text: loopedLine, words: []),
            TranscriptSegment(start: 12.0, end: 16.0, text: loopedLine, words: []),
            TranscriptSegment(start: 20.0, end: 24.0, text: "Ну что, договорились?", words: [])
        ], language: "ru")

        let concept = ThematicConcept(word: "Свобода", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let grounded = LongformThematicService.ground([concept], in: transcript, search: TranscriptMomentSearchService())
        #expect(grounded.first?.groundedQuotes.isEmpty == true)
        #expect(grounded.first?.quoteSource == .notGrounded)
    }

    @Test("фолбэк-путь не спасает стеммом тему, чьи реплики модели не подтвердились")
    func testTaxonomyPathDoesNotRescueConceptWithFailedQuotes() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 8.0, text: "Здесь говорит свобода, только свобода.", words: []),
            TranscriptSegment(start: 10.0, end: 16.0, text: "Свобода измеряется ценой, которую платишь.", words: [])
        ], language: "ru")

        let concept = ThematicConcept(
            word: "Свобода",
            tagline: "Т.",
            philosophicalPremise: "П.",
            suggestedTitle: "З.",
            evidenceQuotes: ["выдуманная реплика про свободу слова"]
        )
        let grounded = LongformThematicService.ground(
            [concept],
            in: transcript,
            search: TranscriptMomentSearchService(),
            taxonomyFallback: true
        )
        #expect(grounded.first?.groundedQuotes.isEmpty == true)
        #expect(grounded.first?.quoteSource == .notGrounded)
    }

    @Test("reasoning фолбэка цитирует реальные счётчики и источник строк")
    func testFallbackReasoningQuotesRealCounts() {
        var segments: [TranscriptSegment] = [
            TranscriptSegment(start: 2.0, end: 6.0, text: "Это настоящая свобода, о которой мы говорили.", words: []),
            TranscriptSegment(start: 8.0, end: 11.0, text: "Свободы в этом городе больше нет.", words: []),
            TranscriptSegment(start: 13.0, end: 17.0, text: "Свобода измеряется ценой, которую платишь.", words: [])
        ]
        for i in 0..<7 {
            segments.append(TranscriptSegment(start: Double(20 + i * 5), end: Double(23 + i * 5), text: "Ну что, договорились?", words: []))
        }
        let transcript = Transcript(segments: segments, language: "ru")

        let concept = ThematicConcept(word: "Свобода", tagline: "Т.", philosophicalPremise: "П.", suggestedTitle: "З.")
        let reasoning = LongformThematicService.fallbackReasoning(movieTitle: "Фильм", concept: concept, transcript: transcript)
        #expect(reasoning.contains("Слово темы (стемм «свобо») найдено в 3 репликах из 10"))
        #expect(reasoning.contains("в 3 репликах из 10"))
        #expect(reasoning.contains("подтверждено 0 реальными строками"))
        #expect(reasoning.contains("жанровой матрицы"))
        // незаземлённая тема не имеет права звучать как подтверждение
        #expect(reasoning.contains("ни одной строкой тема не подтверждена"))

        let rescued = ThematicConcept(
            word: "Свобода",
            tagline: "Т.",
            philosophicalPremise: "П.",
            suggestedTitle: "З.",
            groundedQuotes: ["Свободы в этом городе больше нет.", "Свобода измеряется ценой, которую платишь."],
            quoteSource: .themeWordRescue
        )
        let rescueReasoning = LongformThematicService.fallbackReasoning(movieTitle: "Фильм", concept: rescued, transcript: transcript)
        #expect(rescueReasoning.contains("подтверждено 2 реальными строками"))
        #expect(rescueReasoning.contains("реплик от модели нет"))
        #expect(rescueReasoning.contains("не проверка реплик"))
    }

    @Test("страховка пустого списка тем называет реальные счётчики, а не выдуманную прозу")
    func testUngroundedInsuranceIsHonest() {
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 1.0, end: 4.0, text: "Ни одной реплики о теме.", words: [])
        ], language: "ru")
        let concept = LongformThematicService.ungroundedConcept(movieTitle: "Фильм", transcript: transcript)
        #expect(concept.tagline.contains("1 реплик"))
        #expect(concept.quoteSource == .notGrounded)
        #expect(concept.quoteGrounded == false)
    }

    @Test("старый JSON концепта без новых полей декодируется, пустые массивы не пишутся")
    func testConceptCodableToleratesOldJSON() throws {
        let legacyJSON = """
        {"word":"Эго","tagline":"Тег","philosophicalPremise":"Тезис","suggestedTitle":"Заголовок","accentColorHex":"#E50914","isPrimaryChoice":true,"aiReasoning":"Разбор"}
        """
        let decoded = try JSONDecoder().decode(ThematicConcept.self, from: Data(legacyJSON.utf8))
        #expect(decoded.evidenceQuotes.isEmpty)
        #expect(decoded.groundedQuotes.isEmpty)
        #expect(decoded.quoteSource == .notGrounded)
        #expect(decoded.quoteGrounded == false)
        #expect(decoded.isPrimaryChoice == true)
        #expect(decoded.accentColorHex == "#E50914")
        #expect(decoded.aiReasoning == "Разбор")

        // пустые массивы не пишутся — форма JSON старых концептов не меняется
        let plain = try JSONEncoder().encode(decoded)
        let plainText = String(decoding: plain, as: UTF8.self)
        #expect(!plainText.contains("evidenceQuotes"))
        #expect(!plainText.contains("quoteSource"))

        var withQuotes = decoded
        withQuotes.evidenceQuotes = ["реплика раз", "реплика два"]
        withQuotes.groundedQuotes = ["реплика раз"]
        withQuotes.quoteSource = .modelQuote
        let restored = try JSONDecoder().decode(ThematicConcept.self, from: try JSONEncoder().encode(withQuotes))
        #expect(restored.evidenceQuotes == ["реплика раз", "реплика два"])
        #expect(restored.groundedQuotes == ["реплика раз"])
        #expect(restored.quoteSource == .modelQuote)
        #expect(restored.quoteGrounded == true)

        // JSON прошлых версий: непустые groundedQuotes без источника не получают
        // ярлык «проверенные реплики модели»
        let legacyGrounded = try JSONDecoder().decode(ThematicConcept.self, from: Data("""
        {"word":"Эго","tagline":"Тег","philosophicalPremise":"Тезис","suggestedTitle":"Заголовок","groundedQuotes":["реплика раз"]}
        """.utf8))
        #expect(legacyGrounded.quoteSource == .themeWordRescue)
    }
}
