import Testing
import Foundation
@testable import Shortcast

@Suite("Longform Act Naming Tests")
struct LongformActNamingTests {

    @Test("Parser accepts canonical JSON array of 4 acts")
    func testParseValidArray() {
        let json = """
        [
          {"type": "hook", "title": "Точка слома", "dramaticBeat": "Герой теряет опору."},
          {"type": "downfall", "title": "Ночлег в метро", "dramaticBeat": "Дно отчаяния."},
          {"type": "struggle", "title": "Бег наперегонки", "dramaticBeat": "Последний шанс."},
          {"type": "catharsis", "title": "Слезы победы", "dramaticBeat": "Триумф над судьбой."}
        ]
        """
        let descriptors = LongformActNamingService.parseActDescriptors(from: json)
        #expect(descriptors?.count == 4)
        #expect(descriptors?[0].type == .hook)
        #expect(descriptors?[0].title == "Точка слома")
        #expect(descriptors?[3].type == .catharsis)
        #expect(descriptors?[3].beat == "Триумф над судьбой.")
    }

    @Test("Parser tolerates markdown wrapper, object envelope and missing dramaticBeat")
    func testParseTolerantForms() {
        let wrapped = """
        ```json
        {"acts": [
          {"type": "hook", "title": "Х"},
          {"type": "downfall", "title": "Y"},
          {"type": "struggle", "title": "Z"},
          {"type": "catharsis", "title": "W", "dramaticBeat": "Финал."}
        ]}
        ```
        """
        let descriptors = LongformActNamingService.parseActDescriptors(from: wrapped)
        #expect(descriptors?.count == 4)
        #expect(descriptors?[0].beat == "")
        #expect(descriptors?[3].beat == "Финал.")
    }

    @Test("Parser accepts Russian rawValue act types")
    func testParseRussianTypes() {
        let json = """
        [
          {"type": "Хук и Тезис", "title": "Х"},
          {"type": "Падение и Испытание", "title": "Y"},
          {"type": "Борьба и Упорство", "title": "Z"},
          {"type": "Катарсис и Прорыв", "title": "W"}
        ]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: json)?.count == 4)
    }

    @Test("Parser rejects wrong order, missing titles, wrong count and garbage")
    func testParseInvalid() {
        let wrongOrder = """
        [{"type":"downfall","title":"A"},{"type":"hook","title":"B"},{"type":"struggle","title":"C"},{"type":"catharsis","title":"D"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: wrongOrder) == nil)

        let missingTitle = """
        [{"type":"hook","title":" "},{"type":"downfall","title":"B"},{"type":"struggle","title":"C"},{"type":"catharsis","title":"D"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: missingTitle) == nil)

        let tooFew = """
        [{"type":"hook","title":"A"},{"type":"downfall","title":"B"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: tooFew) == nil)

        #expect(LongformActNamingService.parseActDescriptors(from: "не json") == nil)
    }

    private func makeTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 80.0, end: 95.0, text: "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.", words: []),
                TranscriptSegment(start: 1600.0, end: 1640.0, text: "Это была роковая ошибка. Я потерял все деньги и контроль.", words: []),
                TranscriptSegment(start: 2400.0, end: 2450.0, text: "Мы должны бороться и выстоять против всех правил.", words: []),
                TranscriptSegment(start: 3200.0, end: 3245.0, text: "Теперь я свободен от иллюзии и понимаю правду.", words: [])
            ],
            language: "ru"
        )
    }

    private func makeConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Судьба",
            tagline: "Случайных встреч не бывает.",
            philosophicalPremise: "Каждый выбор, который кажется случайным, предопределён.",
            suggestedTitle: "Ты когда-нибудь задумывался, что твоя жизнь — это чей-то ответ?",
            accentColorHex: "#F5D020"
        )
    }

    @Test("buildArc: тексты актов выводятся из смонтированных сцен — предмонтажных текстов в контракте нет")
    func testBuildArcDerivesTextsFromMontage() async throws {
        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0
        )

        // название = тип акта, бит = дословная первая реплика акта: ни одной написанной заранее фразы
        #expect(arc.acts.map(\.title) == LongformActType.allCases.map(\.rawValue))
        let transcriptText = makeTranscript().fullText
        #expect(arc.acts.allSatisfy { act in
            act.dramaticBeat == LongformNarrativeDirector.silentActBeat || transcriptText.contains(act.dramaticBeat)
        })
    }

    @Test("buildArc по пустому транскрипту: синтетическая арка не выдумывает биты")
    func testSyntheticArcHasNoInventedBeat() async throws {
        let arc = try await LongformNarrativeDirector().buildArc(
            from: Transcript(segments: [], language: "ru"),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0
        )

        #expect(arc.acts.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(arc.acts.allSatisfy { $0.dramaticBeat.isEmpty })
        #expect(arc.totalDuration > 0)
    }

    @Test("buildArc остаётся заземлённым при повторном вызове и на разреженном транскрипте")
    func testBuildArcFallsBack() async throws {
        let director = LongformNarrativeDirector()

        let arcWithoutMaterial = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0
        )
        // Фолбэк выводится из реального монтажа: название = тип акта, бит = строка транскрипта
        #expect(arcWithoutMaterial.acts.map(\.title) == LongformActType.allCases.map(\.rawValue))
        let transcriptText = makeTranscript().fullText
        #expect(arcWithoutMaterial.acts.allSatisfy { act in
            act.dramaticBeat == LongformNarrativeDirector.silentActBeat || transcriptText.contains(act.dramaticBeat)
        })

        // детерминированность: тот же транскрипт даёт те же тексты (никаких LLM-заголовков дословно)
        let repeated = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0
        )
        #expect(repeated.acts.map(\.title) == arcWithoutMaterial.acts.map(\.title))
        #expect(repeated.acts.map(\.dramaticBeat) == arcWithoutMaterial.acts.map(\.dramaticBeat))
    }

    // MARK: - Заземление текстов по готовому монтажу (WP-C)

    @Test("honestActDescriptors: без таблицы про конкретные фильмы, бит из первой реплики акта")
    func testHonestActDescriptorsHaveNoFilmTable() {
        let transcript = makeTranscript()
        let acts = [
            LongformAct(type: .hook, title: "", dramaticBeat: "", segments: [TimeSegment(start: 80.0, end: 95.0)]),
            LongformAct(type: .downfall, title: "", dramaticBeat: "", segments: [TimeSegment(start: 1600.0, end: 1640.0)]),
            LongformAct(type: .struggle, title: "", dramaticBeat: "", segments: [TimeSegment(start: 2400.0, end: 2450.0)]),
            // интервал без реплик транскрипта — честная пометка, а не чужая киноцитата
            LongformAct(type: .catharsis, title: "", dramaticBeat: "", segments: [TimeSegment(start: 4000.0, end: 4020.0)])
        ]

        let descriptors = LongformNarrativeDirector.honestActDescriptors(
            acts: acts, transcript: transcript)

        #expect(descriptors.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(descriptors[0].beat == "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.")
        #expect(descriptors[1].beat == "Это была роковая ошибка.")
        #expect(descriptors[3].beat == LongformNarrativeDirector.silentActBeat)
        // заглушка посчитана, но НЕ залогирована: чистый расчёт, notice печатает только
        // тот, кто отдаёт тексты на экран (иначе каждое здоровое эссе лгало бы о фолбэке)
        #expect(LongformNarrativeDirector.unvoicedActCount(descriptors) == 1)

        for forbidden in ["Зарождение", "Катарсис: Правда о себе", "Мы встретились в странный период",
                          "Точка слома", "Ночлег в метро", "Проект «Разгром»"] {
            #expect(!descriptors.contains { $0.title.contains(forbidden) || $0.beat.contains(forbidden) },
                    "Фолбэк не должен возвращать строку из заранее написанной таблицы")
        }
        #expect(descriptors.allSatisfy { $0.beat.count <= 140 })
        #expect(descriptors[1].beat.isEmpty == false)
    }

    @Test("honestActDescriptors: бит не берётся из оглушённого безмолвного окна монтажа")
    func testHonestActDescriptorsSkipWordlessSpans() {
        let transcript = makeTranscript()
        let acts = [
            LongformAct(type: .hook, title: "", dramaticBeat: "", segments: [TimeSegment(start: 80.0, end: 95.0)]),
            LongformAct(type: .downfall, title: "", dramaticBeat: "",
                        segments: [TimeSegment(start: 1600.0, end: 1640.0), TimeSegment(start: 2400.0, end: 2450.0)]),
            LongformAct(type: .struggle, title: "", dramaticBeat: "", segments: [TimeSegment(start: 2400.0, end: 2450.0)]),
            LongformAct(type: .catharsis, title: "", dramaticBeat: "", segments: [TimeSegment(start: 1600.0, end: 1620.0)])
        ]
        let wordless = [TimeSegment(start: 1600.0, end: 1640.0)]

        let muted = LongformNarrativeDirector.honestActDescriptors(
            acts: acts, transcript: transcript, wordlessSpans: wordless)
        // оглушённая первая реплика не блокирует акт: бит берётся из следующей слышимой
        #expect(muted[1].beat == "Мы должны бороться и выстоять против всех правил.")
        // акт, единственный кадр которого целиком оглушён, получает заглушку, а не неслышанную строку
        #expect(muted[3].beat == LongformNarrativeDirector.silentActBeat)
        #expect(LongformNarrativeDirector.unvoicedActCount(muted) == 1)

        // без окон глушения — прежнее поведение: первая реплика акта
        let plain = LongformNarrativeDirector.honestActDescriptors(acts: acts, transcript: transcript)
        #expect(plain[1].beat == "Это была роковая ошибка.")
        #expect(plain[3].beat.hasPrefix("Это была роковая ошибка."))
    }

    @Test("actMaterialBlock: дословные реплики монтажа, « / » и пометка безмолвных кадров")
    func testActMaterialBlockUsesTranscript() {
        // третья реплика попала в тот же интервал, что и безмолвный интервал: срезается
        // пересечение, а не весь сегмент (иначе анкор, задевший хвост реплики, терял бы её)
        let transcript = Transcript(
            segments: makeTranscript().segments + [
                TranscriptSegment(start: 121.0, end: 128.0, text: "Мост закрыли на ночь.", words: [])
            ],
            language: "ru"
        )
        let act = LongformAct(
            type: .hook,
            title: "Х",
            dramaticBeat: "Б",
            segments: [TimeSegment(start: 80.0, end: 95.0), TimeSegment(start: 100.0, end: 130.0)]
        )

        let block = EssayTextGroundingService.actMaterialBlock(
            actIndex: 0, act: act, transcript: transcript,
            wordlessSpans: [TimeSegment(start: 105.0, end: 120.0)])

        #expect(block.contains("За последние семь лет я твердо усвоил одну вещь"))
        // заглушённый интервал вырезан, а реплика после него осталась в материале
        #expect(block.contains("Мост закрыли на ночь."))
        #expect(!block.contains("(кадры без диалогов)"))
        #expect(block.contains(" / "))
        // actIndex задаёт порядок актов в блоке — модель обязана видеть, какой это акт
        #expect(block.hasPrefix("АКТ I (Хук и Тезис):"))
        let downfallAct = LongformAct(type: .downfall, title: "Х", dramaticBeat: "Б", segments: act.segments)
        let second = EssayTextGroundingService.actMaterialBlock(
            actIndex: 1, act: downfallAct, transcript: transcript, wordlessSpans: [])
        #expect(second.hasPrefix("АКТ II (Падение и Испытание):"))

        let capped = EssayTextGroundingService.actMaterialBlock(
            actIndex: 0, act: act, transcript: transcript, wordlessSpans: [], cap: 20)
        #expect(capped.count <= 20)

        // сегмент, закрытый безмолвным интервалом целиком, помечается пометкой, а не репликой
        let wordlessOnly = EssayTextGroundingService.actMaterialBlock(
            actIndex: 0,
            act: LongformAct(type: .hook, title: "Х", dramaticBeat: "Б",
                             segments: [TimeSegment(start: 500.0, end: 540.0)]),
            transcript: transcript,
            wordlessSpans: [TimeSegment(start: 495.0, end: 545.0)])
        #expect(wordlessOnly.contains("(кадры без диалогов)"))

        // частичное заглушение без слышимых реплик в остатке — материала нет, врать нечем
        let partialSilence = EssayTextGroundingService.actMaterialBlock(
            actIndex: 0,
            act: LongformAct(type: .hook, title: "Х", dramaticBeat: "Б",
                             segments: [TimeSegment(start: 500.0, end: 540.0)]),
            transcript: transcript,
            wordlessSpans: [TimeSegment(start: 505.0, end: 535.0)])
        #expect(partialSilence.contains("(реплик нет)"))

        // audibleRanges — чистая математика окна: только не заглушенные части сегмента
        let audible = EssayTextGroundingService.audibleRanges(
            of: TimeSegment(start: 100.0, end: 130.0),
            wordlessSpans: [TimeSegment(start: 105.0, end: 120.0)])
        #expect(audible == [(100.0 ... 105.0), (120.0 ... 130.0)])
        #expect(EssayTextGroundingService.audibleRanges(
            of: TimeSegment(start: 100.0, end: 130.0),
            wordlessSpans: [TimeSegment(start: 90.0, end: 200.0)]).isEmpty)

        // блоки по актам — один источник и для промпта, и для гейта «бит из сцен акта»
        let acts = [act, downfallAct]
        let materials = EssayTextGroundingService.actMaterials(
            acts: acts, transcript: transcript, wordlessSpans: [TimeSegment(start: 105.0, end: 120.0)])
        #expect(materials.count == 2)
        #expect(materials[1].hasPrefix("АКТ II "))
        #expect(materials[0] == block)
    }

    @Test("verifyIntroQuote: выдумка → nil, дословная внутри эссе → кортеж, дословная вне эссе → nil")
    func testVerifyIntroQuoteRejectsInvention() {
        let transcript = makeTranscript()
        let essay = [TimeSegment(start: 80.0, end: 95.0)]

        // 1. Таких слов в фильме нет — кандидат отбраковывается
        #expect(EssayTextGroundingService.verifyIntroQuote(
            "Вечеринка закончилась поздно", transcript: transcript, essaySegments: essay) == nil)

        // 2. Дословная реплика Акта I → возвращена СТРОКА ТРАНСКРИПТА, а не текст кандидата
        let verified = EssayTextGroundingService.verifyIntroQuote(
            "в любой игре всегда есть соперник", transcript: transcript, essaySegments: essay)
        #expect(verified?.text == "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.")
        #expect(verified?.range == (80.0 ... 95.0))

        // 3. Дословная, но из сцены, которая в эссе не монтировалась
        #expect(EssayTextGroundingService.verifyIntroQuote(
            "Теперь я свободен от иллюзии", transcript: transcript, essaySegments: essay) == nil)

        // 4. Слишком длинно (больше maxIntroQuoteWords слов) — не интро-строка
        #expect(EssayTextGroundingService.verifyIntroQuote(
            "за последние семь лет я твердо усвоил одну вещь в любой игре всегда есть соперник и это правда",
            transcript: transcript, essaySegments: essay) == nil)
    }

    @Test("fallbackIntroQuote возвращает дословную строку транскрипта Акта I")
    func testFallbackIntroQuoteIsVerbatimTranscriptLine() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 13.0, text: "Случайных встреч не бывает.", words: []),
                TranscriptSegment(start: 13.5, end: 16.0, text: "Я просто устал.", words: []),
                TranscriptSegment(start: 40.0, end: 44.0, text: "Судьба приводит нас снова.", words: [])
            ],
            language: "ru"
        )

        let picked = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 10.0, end: 16.0)],
            transcript: transcript,
            concept: makeConcept())

        #expect(picked?.text == "Случайных встреч не бывает.")
        #expect(picked?.range == (10.0 ... 13.0))
        // деградация заземлена: строка существует в транскрипте дословно
        #expect(transcript.segments.contains { $0.text == picked?.text })
        // вне первых сегментов Акта I скан не берёт реплику
        #expect(picked?.text != "Судьба приводит нас снова.")

        #expect(EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [], transcript: transcript, concept: makeConcept()) == nil)
    }

    @Test("parseEssayTexts переиспользует парсер актов и дочитывает tagline/introQuote")
    func testParseEssayTextsReusesActDescriptorParser() {
        let json = """
        {"acts":[
          {"type":"hook","title":"Первый шаг","dramaticBeat":"Бит 1","tagline":"Под 1"},
          {"type":"downfall","title":"Тяжёлый выбор","dramaticBeat":"Бит 2","tagline":"Под 2"},
          {"type":"struggle","title":"Борьба","dramaticBeat":"Бит 3"},
          {"type":"catharsis","title":"Финал","dramaticBeat":"Бит 4","tagline":"   "}
        ],"introQuote":"  в любой игре всегда есть соперник  "}
        """
        let parsed = EssayTextGroundingService.parseEssayTexts(from: json)
        #expect(parsed?.acts.count == 4)
        #expect(parsed?.acts.first?.type == .hook)
        #expect(parsed?.taglines[0] == "Под 1")
        #expect(parsed?.taglines[1] == "Под 2")
        #expect(parsed?.taglines[2] == nil)
        #expect(parsed?.taglines[3] == nil)
        #expect(parsed?.introQuote == "в любой игре всегда есть соперник")

        // без валидных 4 актов ответ не принимается целиком — второй копии парсера нет
        #expect(EssayTextGroundingService.parseEssayTexts(from: #"{"introQuote":"x"}"#) == nil)
        #expect(EssayTextGroundingService.parseEssayTexts(from: "не json") == nil)

        // массив без "introQuote": акты парсятся, интро-кандидата нет
        let arrayForm = """
        [
          {"type":"hook","title":"А","dramaticBeat":"Б"},
          {"type":"downfall","title":"В","dramaticBeat":"Г"},
          {"type":"struggle","title":"Д","dramaticBeat":"Е"},
          {"type":"catharsis","title":"Ж","dramaticBeat":"З"}
        ]
        """
        #expect(EssayTextGroundingService.parseEssayTexts(from: arrayForm)?.acts.count == 4)
        #expect(EssayTextGroundingService.parseEssayTexts(from: arrayForm)?.introQuote == nil)
    }

    @Test("sanitizeActTexts режет «Акт N», 6-словные titles, длинные биты и копии слогана")
    func testSanitizeActTextsMechanicalChecks() {
        let descriptors = [
            LongformActDescriptor(type: .hook, title: "Акт I", beat: String(repeating: "а", count: 200)),
            LongformActDescriptor(type: .downfall, title: " «Тяжёлый выбор» ", beat: ""),
            LongformActDescriptor(type: .struggle, title: "раз два три четыре пять шесть", beat: "Бит 3"),
            LongformActDescriptor(type: .catharsis, title: "Финал фильма", beat: "Бит 4")
        ]
        let taglines: [String?] = [
            "Случайных встреч не бывает",   // копия слогана темы
            "Первый подзаголовок акта",
            "Первый подзаголовок акта",     // дубль предыдущего акта
            nil
        ]
        let texts = EssayTextGroundingService.sanitizeActTexts(
            descriptors: descriptors, taglines: taglines, concept: makeConcept(),
            existingBeats: ["", "реальный бит из монтажа", "", ""])

        #expect(texts[0].title == LongformActType.hook.rawValue)
        #expect(texts[0].beat.count == EssayTextGroundingService.maxBeatChars)
        #expect(texts[1].title == "Тяжёлый выбор")
        #expect(texts[1].beat == "реальный бит из монтажа")
        #expect(texts[2].title == LongformActType.struggle.rawValue)
        #expect(texts[3].title == "Финал фильма")
        #expect(texts[0].tagline == nil)
        #expect(texts[1].tagline == "Первый подзаголовок акта")
        #expect(texts[2].tagline == nil)
        #expect(texts[3].tagline == nil)
    }

    @Test("apply без LLM: тексты и интро выводятся из готового монтажа, стадию повтор не трогает")
    func testApplyWithoutLLMStaysGroundedInMontage() async {
        let transcript = makeTranscript()
        let arc = LongformNarrativeArc(
            movieTitle: "Несуществующий Фильм",
            concept: makeConcept(),
            acts: [
                LongformAct(type: .hook, title: "Зарождение «Судьба»", dramaticBeat: "Заранее написанная проза",
                            segments: [TimeSegment(start: 80.0, end: 95.0)]),
                LongformAct(type: .downfall, title: "Ночлег в метро", dramaticBeat: "Чужая киноцитата",
                            segments: [TimeSegment(start: 1600.0, end: 1640.0)]),
                LongformAct(type: .struggle, title: "Проект «Разгром»", dramaticBeat: "Тоже выдумка",
                            segments: [TimeSegment(start: 2400.0, end: 2450.0)]),
                LongformAct(type: .catharsis, title: "Катарсис: Правда о себе", dramaticBeat: "И снова выдумка",
                            segments: [TimeSegment(start: 4000.0, end: 4020.0)])
            ],
            summary: "Сквозная арка"
        )

        let grounded = await EssayTextGroundingService.apply(
            to: arc, transcript: transcript, movieTitle: "Несуществующий Фильм", llm: nil)

        #expect(grounded.textsGrounded == true)
        // ни один pre-montage текст не выживает: названия = типы актов, биты = реальные реплики
        #expect(grounded.acts.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(grounded.acts[0].dramaticBeat == "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.")
        #expect(grounded.acts[3].dramaticBeat == "(визуальный финал без реплик)")
        // интро — дословная строка транскрипта Акта I, а не написанная проза
        #expect(grounded.introQuote == transcript.segments.first?.text)
    }

    @Test("apply пропускает арку не из 4 актов и пустой транскрипт, помечая стадию пройденной")
    func testApplySkipsWithoutMaterial() async {
        let concept = makeConcept()
        let shortArc = LongformNarrativeArc(
            movieTitle: "Фильм", concept: concept,
            acts: [LongformAct(type: .hook, title: "Т", dramaticBeat: "Б",
                               segments: [TimeSegment(start: 0.0, end: 10.0)])],
            summary: "С")
        let shortGrounded = await EssayTextGroundingService.apply(to: shortArc, transcript: makeTranscript(),
                                                                  movieTitle: "Фильм", llm: nil)
        #expect(shortGrounded.textsGrounded == true)
        #expect(shortGrounded.acts.map(\.dramaticBeat) == ["Б"])

        let emptyTranscript = Transcript(segments: [], language: nil)
        let fourActs = LongformNarrativeArc(
            movieTitle: "Фильм", concept: concept,
            acts: LongformActType.allCases.map { LongformAct(type: $0, title: $0.rawValue,
                                                             dramaticBeat: "смонтажировано", segments: []) },
            summary: "С")
        let skipped = await EssayTextGroundingService.apply(to: fourActs, transcript: emptyTranscript,
                                                            movieTitle: "Фильм", llm: nil)
        #expect(skipped.textsGrounded == true)
        // без транскрипта переписывать нечем — тексты остаются как смонтированы
        #expect(skipped.acts.map(\.dramaticBeat) == ["смонтажировано", "смонтажировано", "смонтажировано", "смонтажировано"])
    }

    // MARK: - Раунд 1 (дефекты, найденные ревью)

    @Test("до монтажа бит пустой: ни заранее написанной прозы, ни ложной деградации")
    func testPreMontageDescriptorsHaveNoInventedBeat() {
        let emptyTranscript = Transcript(segments: [], language: nil)

        let noMaterial = LongformNarrativeDirector.honestActDescriptors(acts: [], transcript: emptyTranscript)
        #expect(noMaterial.count == 4)
        #expect(noMaterial.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(noMaterial.allSatisfy { $0.beat.isEmpty })
        // контракт пред-монтажного резолва (EssayDirectorService.composeArc): пустые биты,
        // ноль заглушек — значит и ложная строка «взят честный фолбэк» тут невозможна
        #expect(LongformNarrativeDirector.unvoicedActCount(noMaterial) == 0)

        // акт из 4 сцен без единого сегмента — материала тоже нет, «визуального финала» выдумывать нельзя
        let actsWithoutSegments = LongformActType.allCases.map {
            LongformAct(type: $0, title: "", dramaticBeat: "", segments: [])
        }
        let noSegments = LongformNarrativeDirector.honestActDescriptors(
            acts: actsWithoutSegments, transcript: makeTranscript())
        #expect(noSegments.allSatisfy { $0.beat.isEmpty })
    }

    @Test("интро-скан берёт реплику только из смонтированных интервалов, а не из разрыва между ними")
    func testFallbackIntroQuoteSkipsLinesFromTheGap() {
        let transcript = Transcript(
            segments: [
                // в монтаже только эти два интервала; между ними — разрыв, звука в котором нет
                TranscriptSegment(start: 10.0, end: 10.9, text: "Нет.", words: []),
                TranscriptSegment(start: 20.0, end: 24.0, text: "Случайных встреч не бывает.", words: []),
                TranscriptSegment(start: 40.0, end: 43.5, text: "Судьба приводит нас на тот же мост.", words: [])
            ],
            language: "ru"
        )
        let concept = makeConcept()

        // старое окно (first.start ..< max(prefix(2).end)) хватало реплику из разрыва 11–45 с
        let gapOnly = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 10.0, end: 11.0), TimeSegment(start: 45.0, end: 46.0)],
            transcript: transcript, concept: concept)
        #expect(gapOnly == nil)

        // та же реплика внутри смонтированной сцены — берётся, интервал = пересечению с монтажом
        let inside = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 5.0, end: 9.0), TimeSegment(start: 20.0, end: 30.0)],
            transcript: transcript, concept: concept)
        #expect(inside?.text == "Случайных встреч не бывает.")
        #expect(inside?.range == (20.0 ... 24.0))
        // реплика второго смонтированного интервала тоже доступна (скан = prefix(2) интервалов)
        let secondWindow = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 5.0, end: 9.0), TimeSegment(start: 40.0, end: 44.0)],
            transcript: transcript, concept: concept)
        #expect(secondWindow?.text == "Судьба приводит нас на тот же мост.")
    }

    @Test("интро-скан не берёт реплику из безмолвного интервала — там только Whisper-мусор")
    func testFallbackIntroQuoteSkipsWordlessSpan() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 14.0, text: "Случайных встреч не бывает.", words: []),
                TranscriptSegment(start: 30.0, end: 35.0, text: "Судьба приводит нас на тот же мост.", words: [])
            ],
            language: "ru"
        )
        let act = [TimeSegment(start: 5.0, end: 20.0)]

        // тот же интервал, помеченный безмолвным финалом, не даёт интро-реплику
        #expect(EssayTextGroundingService.fallbackIntroQuote(
            actSegments: act, transcript: transcript, concept: makeConcept(),
            wordlessSpans: [TimeSegment(start: 8.0, end: 18.0)]) == nil)
        // без пометки реплика берётся дословно
        #expect(EssayTextGroundingService.fallbackIntroQuote(
            actSegments: act, transcript: transcript, concept: makeConcept())?.text
            == "Случайных встреч не бывает.")
    }

    @Test("verifyIntroQuote режет кластер поиска по монтажу и каппу символов")
    func testVerifyIntroQuoteClippedToMontage() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 20.0, text: "Мы снова встречаемся на мосту, где всё началось когда-то.", words: []),
                TranscriptSegment(start: 20.5, end: 30.0, text: "И каждый раз я понимаю, что прошлого уже не вернуть.", words: [])
            ],
            language: "ru"
        )

        // кластер нечёткого поиска охватывает обе реплики, в монтаже — только первая
        let clipped = EssayTextGroundingService.montageClippedRange(10.0 ... 30.0,
                                                                    essaySegments: [TimeSegment(start: 10.0, end: 20.0)])
        #expect(clipped?.range == (10.0 ... 20.0))
        #expect(clipped?.shrunk == true)
        #expect(EssayTextGroundingService.montageClippedRange(10.0 ... 20.0,
                                                              essaySegments: [TimeSegment(start: 10.0, end: 20.0)])?
            .shrunk == false)
        #expect(EssayTextGroundingService.montageClippedRange(100.0 ... 120.0,
                                                              essaySegments: [TimeSegment(start: 10.0, end: 20.0)]) == nil)

        let inMontage = EssayTextGroundingService.verifiedIntroQuote(
            "началось когда-то и каждый раз", transcript: transcript,
            essaySegments: [TimeSegment(start: 10.0, end: 20.0)])
        #expect(inMontage?.text.contains("прошлого") == false)
        #expect(inMontage?.range == (10.0 ... 20.0))
        #expect((inMontage?.text.count ?? 0) <= EssayTextGroundingService.maxIntroQuoteChars)

        // капп режет по границе слова и оставляет дословное начало строки
        let long = String(repeating: "слово ", count: 40).trimmingCharacters(in: .whitespaces)
        let capped = EssayTextGroundingService.capIntroQuote(long)
        #expect(capped.truncated == true)
        #expect(capped.text.count <= EssayTextGroundingService.maxIntroQuoteChars)
        #expect(long.hasPrefix(capped.text))
        #expect(capped.text.last != " ")
        #expect(EssayTextGroundingService.capIntroQuote("короткая реплика").truncated == false)
    }

    @Test("sanitizeActTexts: бит не из материала акта отклонён, бит из материала принят")
    func testSanitizeActTextsRejectsBeatOutsideMontage() {
        let concept = makeConcept()
        let materials = [
            "АКТ I (Хук и Тезис):\nВ любой игре всегда есть соперник, а не правила.",
            "АКТ II (Падение и Испытание):\nЯ потерял все деньги и контроль над сценарием.",
            "АКТ III (Борьба и Упорство):\nДержимся до последнего рассвета.",
            "АКТ IV (Катарсис и Прорыв):\n(кадры без диалогов)"
        ]
        let honestBeats = ["Честный бит монтажа один.", "Честный бит монтажа два.",
                           "Честный бит монтажа три.", LongformNarrativeDirector.silentActBeat]
        let descriptors = [
            // бит дословно опирается на реплику акта — остаётся
            LongformActDescriptor(type: .hook, title: "Игра без правил",
                                  beat: "Соперник появляется в любой игре."),
            // выдуманный сюжет: ни одного значимого слова из материала акта
            LongformActDescriptor(type: .downfall, title: "Ставка на ноль", beat: "Герой продаёт душу за время."),
            LongformActDescriptor(type: .struggle, title: "Рассвет над рекой", beat: "Держимся до последнего рассвета."),
            // акт без реплик: любой рассказ о событиях — выдумка
            LongformActDescriptor(type: .catharsis, title: "Тихий финал", beat: "Гибнут все в финале.")
        ]
        let texts = EssayTextGroundingService.sanitizeActTexts(
            descriptors: descriptors, taglines: [nil, nil, nil, nil], concept: concept,
            existingBeats: ["", "", "", ""], actMaterials: materials, honestBeats: honestBeats)

        #expect(texts[0].beat == "Соперник появляется в любой игре.")
        #expect(texts[1].beat == "Честный бит монтажа два.")
        #expect(texts[2].beat == "Держимся до последнего рассвета.")
        #expect(texts[3].beat == LongformNarrativeDirector.silentActBeat)

        // числа notice гейта: сколько значимых слов бита и сколько из них прозвучало в материале
        let groundedGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Соперник появляется в любой игре.", material: materials[0])
        #expect(groundedGate.shared >= EssayTextGroundingService.beatMinSharedWords)
        // значимых слов три, а не четыре: «любой» — служебное слово и подтверждением не считается
        #expect(groundedGate.beatWords == 3)
        #expect(EssayTextGroundingService.isGroundedBeat(groundedGate))
        // акт без реплик: материала для проверки нет → любое утверждение о событиях = выдумка
        let wordlessGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Гибнут все в финале.", material: materials[3])
        #expect(wordlessGate.shared == 0)
        #expect(wordlessGate.materialWords == 0)
        #expect(!EssayTextGroundingService.isGroundedBeat(wordlessGate))

        // без материалов гейт молчит (легаси-вызовы и пред-монтаж не имеют права резать биты)
        let ungated = EssayTextGroundingService.sanitizeActTexts(
            descriptors: descriptors, taglines: [nil, nil, nil, nil], concept: concept, existingBeats: ["", "", "", ""])
        #expect(ungated[1].beat == "Герой продаёт душу за время.")
    }

    @Test("гейт бита: одно значимое слово и служебные слова не открывают дверь выдуманной прозе")
    func testBeatGateRejectsSingleWordAndStopwordOverlap() {
        let material = "АКТ I (Хук и Тезис):\nЭто была роковая ошибка, и всё кончено."

        // единственное совпавшее значимое слово — раньше этого хватало, теперь бит отвергнут
        let oneWord = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Ошибка уводит героя в тишину.", material: material)
        #expect(oneWord.shared == 1)
        #expect(oneWord.beatWords == 4)
        #expect(!EssayTextGroundingService.isGroundedBeat(oneWord))

        // совпадение только по служебным словам («это», «всё», «он») — нулевое: они не подтверждение
        let stopWordsOnly = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Он ждал этого весь вечер.", material: material)
        #expect(stopWordsOnly.shared == 0)
        #expect(!EssayTextGroundingService.isGroundedBeat(stopWordsOnly))

        // короткий выдуманный бит из одного служебного слова тоже не проходит (нет минимума слов)
        #expect(!EssayTextGroundingService.isGroundedBeat(
            EssayTextGroundingService.beatMaterialOverlap(beat: "Это.", material: material)))

        // бит, собранный из реплик монтажа, проходит: все три значимых слова прозвучали
        // в материале («которой» — служебная словоформа, она в счёт не идёт)
        let grounded = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Роковая ошибка, после которой всё кончено.", material: material)
        #expect(grounded.shared == 3)
        #expect(grounded.beatWords == 3)
        #expect(EssayTextGroundingService.isGroundedBeat(grounded))

        // notice гейта содержит числа и название стадии — один формат для обеих стадий
        let notice = EssayTextGroundingService.beatRejectionNotice(
            index: 1, beat: "Ошибка уводит героя в тишину.", gate: oneWord, stage: "по готовому монтажу")
        #expect(notice.contains("акта 2"))
        #expect(notice.contains("по готовому монтажу"))
        #expect(notice.contains("общих слов с материалом: 1 из 4"))
    }

    @Test("sanitizeActTexts берёт правило таглайна у композиции: кусок слогана темы отвергнут")
    func testSanitizeActTextsRejectsTaglineFragmentOfConcept() {
        // Jaccard куска длинного слогана = 0.33 и проходил; включение-подобие (4 из 4 слов) — нет
        let concept = ThematicConcept(
            word: "Судьба",
            tagline: "Случайных встреч в этом городе не бывает никогда, если ты умеешь ждать.",
            philosophicalPremise: "Каждый выбор, который кажется случайным, предопределён.",
            suggestedTitle: "Ты когда-нибудь задумывался?")
        let materials = [
            "АКТ I (Хук и Тезис):\nДержимся до последнего рассвета, касса закрыта.",
            "АКТ II (Падение и Испытание):\nДержимся до последнего рассвета на пустой площади.",
            "АКТ III (Борьба и Упорство):\nДержимся до последнего рассвета, один шаг до границы.",
            "АКТ IV (Катарсис и Прорыв):\nДержимся до последнего рассвета, свет возвращается."
        ]
        let descriptors = LongformActType.allCases.enumerated().map { index, type in
            LongformActDescriptor(type: type, title: "Название \(index)", beat: "Держимся до последнего рассвета.")
        }
        let taglines: [String?] = [
            "Случайных встреч не бывает",      // кусок слогана темы: Jaccard 0.33, containment 1.0
            "Касса закрыта на эту ночь",
            "Касса закрыта на эту ночь",       // дубль предыдущего акта
            nil
        ]
        let texts = EssayTextGroundingService.sanitizeActTexts(
            descriptors: descriptors, taglines: taglines, concept: concept,
            existingBeats: ["", "", "", ""], actMaterials: materials)

        #expect(texts[0].tagline == nil)
        #expect(texts[1].tagline == "Касса закрыта на эту ночь")
        #expect(texts[2].tagline == nil)
        #expect(texts[3].tagline == nil)
        // бит подтверждён материалом всех четырёх блоков — выдумки не осталось
        #expect(texts.allSatisfy { $0.beat == "Держимся до последнего рассвета." })
    }

    @Test("parseEssayTexts спасает массив актов, обрезанный таймаутом стадии")
    func testParseEssayTextsSalvagesTruncatedArray() {
        // поток оборвался на середине 5-го объекта: закрывающей "]" нет, но 4 акта целые
        let truncated = """
        {"acts":[{"type":"hook","title":"Первый шаг","dramaticBeat":"Бит 1","tagline":"Под 1"},\
        {"type":"downfall","title":"Тяжёлый выбор","dramaticBeat":"Бит 2","tagline":"Под 2"},\
        {"type":"struggle","title":"Борьба","dramaticBeat":"Бит 3","tagline":"Под 3"},\
        {"type":"catharsis","title":"Финал","dramaticBeat":"Бит 4","tagline":"Под 4"},{"type":"cat
        """
        let parsed = EssayTextGroundingService.parseEssayTexts(from: truncated)
        #expect(parsed?.acts.count == 4)
        #expect(parsed?.acts.map(\.title) == ["Первый шаг", "Тяжёлый выбор", "Борьба", "Финал"])
        // интро-кандидат из оборванного хвоста не выдумывается: его нет
        #expect(parsed?.introQuote == nil)

        // огрызок без единого целого объекта остаётся невалидным
        #expect(EssayTextGroundingService.parseEssayTexts(from: "{\"acts\":[{\"type\":\"hook\"") == nil)
    }

    @Test("ручная правка сегментов срезает безмолвные окна до фактического монтажа")
    func testManualActEditsClipWordlessSpansToSegments() {
        let spans = [TimeSegment(start: 300.0, end: 360.0), TimeSegment(start: 600.0, end: 640.0)]
        let kept = [TimeSegment(start: 330.0, end: 400.0)]

        let clipped = EssayTextGroundingService.clippedWordlessSpans(spans, to: kept)
        #expect(clipped == [TimeSegment(start: 330.0, end: 360.0)])
        // окно глушения вне монтажа исчезает целиком: там нечего глушить
        #expect(EssayTextGroundingService.clippedWordlessSpans(spans, to: []).isEmpty)

        let acts = LongformActType.allCases.enumerated().map { index, type in
            LongformAct(type: type, title: "Т\(index)", dramaticBeat: "Б\(index)",
                        segments: index == 3 ? [TimeSegment(start: 330.0, end: 400.0)]
                                             : [TimeSegment(start: Double(index) * 100.0,
                                                             end: Double(index) * 100.0 + 60.0)])
        }
        var grounded = LongformNarrativeArc(
            movieTitle: "Несуществующий Фильм", concept: makeConcept(), acts: acts,
            summary: "Сквозная арка")
        grounded.wordlessSpans = spans
        grounded.textsGrounded = true

        let updated = EssayTextGroundingService.applyingManualActEdits(acts, to: grounded)
        #expect(updated.wordlessSpans == [TimeSegment(start: 330.0, end: 360.0)])
    }

    @Test("ручная правка актов сохраняет заземление текстов")
    func testManualActEditsPreserveGrounding() {
        let acts = LongformActType.allCases.enumerated().map { index, type in
            LongformAct(type: type, title: "Текст пользователя \(index)",
                        dramaticBeat: "Бит пользователя \(index)", tagline: "Под \(index)",
                        segments: [TimeSegment(start: Double(index) * 100.0, end: Double(index) * 100.0 + 60.0)])
        }
        var grounded = LongformNarrativeArc(
            movieTitle: "Несуществующий Фильм", concept: makeConcept(), acts: acts,
            summary: "Сквозная арка", mood: "dramatic",
            cultMoments: [CultMoment(quoteFragments: ["мост"], rationale: "причина", thesisRelevance: "тема")]
        )
        grounded.introQuote = "В любой игре всегда есть соперник."
        grounded.wordlessSpans = [TimeSegment(start: 300.0, end: 360.0)]
        grounded.textsGrounded = true

        // как редактор: тот же порядок актов, только подрезанные интервалы
        let edited = grounded.acts.map { act in
            LongformAct(type: act.type, title: act.title, dramaticBeat: act.dramaticBeat, tagline: act.tagline,
                        segments: act.segments.map { TimeSegment(start: $0.start, end: $0.end - 5.0) })
        }
        let updated = EssayTextGroundingService.applyingManualActEdits(edited, to: grounded)

        #expect(updated.acts == edited)
        #expect(updated.textsGrounded == true)
        #expect(updated.introQuote == grounded.introQuote)
        // Окно глушения живёт только там, где кадры остались в монтаже: клип подрезан на 5с
        #expect(updated.wordlessSpans == [TimeSegment(start: 300.0, end: 355.0)])
        #expect(updated.cultMoments == grounded.cultMoments)
        #expect(updated.id == grounded.id)
        #expect(updated.concept == grounded.concept)

        // Вырезанный безмолвный клип не имеет права оставлять висящее окно глушения субтитров
        var stripped = edited
        stripped[3] = LongformAct(type: stripped[3].type, title: stripped[3].title,
                                  dramaticBeat: stripped[3].dramaticBeat, tagline: stripped[3].tagline,
                                  segments: [])
        #expect(EssayTextGroundingService.applyingManualActEdits(stripped, to: grounded).wordlessSpans.isEmpty)

        // регресс-страховка: «свежая» пересборка арки (как было в редакторе) заземление теряет
        let rebuilt = LongformNarrativeArc(
            id: grounded.id, movieTitle: grounded.movieTitle, concept: grounded.concept,
            acts: edited, summary: grounded.summary, mood: grounded.mood, cultMoments: grounded.cultMoments)
        #expect(rebuilt.textsGrounded == false)
        #expect(rebuilt.introQuote == nil)
        #expect(rebuilt.wordlessSpans.isEmpty)
    }

    // MARK: - Раунд 2 (F3: стемминг гейта битов, F4: причина браковки и качество интро-строки)

    @Test("гейт бита: та же лексема в другом падеже подтверждает бит, выдумка — по-прежнему нет")
    func testBeatGateAcceptsInflectedMaterialMatch() {
        let material = "АКТ I (Хук и Тезис):\nВ архиве воспоминания подделаны, а личность собирают из идентичных отчётов."

        // пересказ модели своими словами и в других формах: «подделаны»→«поддельное»,
        // «воспоминания»→«воспоминание», «идентичных»→«идентичность»
        let inflected = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Поддельное воспоминание выдаёт чужую идентичность.", material: material)
        #expect(inflected.shared == 3)
        #expect(inflected.beatWords == 5)
        #expect(inflected.materialWords == 7)
        #expect(EssayTextGroundingService.isGroundedBeat(inflected))

        // выдуманный сюжет (другие лексемы) бракуется ровно как раньше
        let invented = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Гонка на скорость спасает тонущий корабль.", material: material)
        #expect(invented.shared == 0)
        #expect(invented.beatWords == 5)
        #expect(!EssayTextGroundingService.isGroundedBeat(invented))

        // допуск окончаний не открывает дверь трёхбуквенным огрызкам: «мир» ⊄ «вымирает»
        let noise = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Мир рушится.", material: "АКТ I (Хук и Тезис):\nОна вымирает тихо.")
        #expect(noise.shared == 0)
        #expect(!EssayTextGroundingService.isGroundedBeat(noise))

        // notice гейта продолжает описывать то, что реально сравнивалось
        let notice = EssayTextGroundingService.beatRejectionNotice(
            index: 0, beat: "Гонка на скорость спасает тонущий корабль.", gate: invented,
            stage: "по готовому монтажу")
        #expect(notice.contains("общих слов с материалом: 0 из 5"))
        #expect(notice.contains("при пороге 2"))
        #expect(notice.contains("слов в материале: 7"))
        #expect(notice.contains("с учётом окончаний"))
    }

    @Test("sanitizeActTexts: бит модели в другой словоформе доживает до экрана")
    func testSanitizeActTextsKeepsInflectedLLMBeat() {
        let materials = [
            "АКТ I (Хук и Тезис):\nВ архиве воспоминания подделаны, а личность собирают из идентичных отчётов.",
            "АКТ II (Падение и Испытание):\nЯ потерял все деньги и контроль над сценарием.",
            "АКТ III (Борьба и Упорство):\nДержимся до последнего рассвета.",
            "АКТ IV (Катарсис и Прорыв):\nСвет возвращается, зал замолкает."
        ]
        let honest = ["Честный бит монтажа один.", "Честный бит монтажа два.",
                      "Честный бит монтажа три.", "Честный бит монтажа четыре."]
        let descriptors = [
            // ни одного дословного совпадения с материалом — только словоформы
            LongformActDescriptor(type: .hook, title: "Архив",
                                  beat: "Поддельное воспоминание выдаёт чужую идентичность."),
            LongformActDescriptor(type: .downfall, title: "Ставка", beat: "Герой продаёт душу за время."),
            LongformActDescriptor(type: .struggle, title: "Рассвет", beat: "Держимся до последнего рассвета."),
            LongformActDescriptor(type: .catharsis, title: "Тихий зал", beat: "Свет возвращается в зал.")
        ]
        let texts = EssayTextGroundingService.sanitizeActTexts(
            descriptors: descriptors, taglines: [nil, nil, nil, nil], concept: makeConcept(),
            existingBeats: ["", "", "", ""], actMaterials: materials, honestBeats: honest)

        #expect(texts[0].beat == "Поддельное воспоминание выдаёт чужую идентичность.")
        #expect(texts[2].beat == "Держимся до последнего рассвета.")
        #expect(texts[3].beat == "Свет возвращается в зал.")
        // выдумка по-прежнему уступает честному биту монтажа
        #expect(texts[1].beat == "Честный бит монтажа два.")
    }

    @Test("fallbackIntroQuote: содержательная реплика бьёт трёхсловесную выбросышку, начавшуюся раньше")
    func testFallbackIntroQuotePrefersSubstantiveLineOverThrowaway() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 12.0, text: "Ну всё, готово.", words: []),
                TranscriptSegment(start: 13.0, end: 19.0, text: "Мы прощаем то, что помним годами.", words: []),
                TranscriptSegment(start: 21.0, end: 25.0, text: "Случайных встреч не бывает.", words: [])
            ],
            language: "ru"
        )
        let concept = makeConcept()
        // обе первые реплики не содержат ни одной лексемы темы → счёт 0:0, и раньше
        // исход решала хронология: на экран шло «Ну всё, готово.»
        let throwawayFirst = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 10.0, end: 20.0)], transcript: transcript, concept: concept)
        #expect(throwawayFirst?.text == "Мы прощаем то, что помним годами.")
        #expect(throwawayFirst?.range == (13.0 ... 19.0))
        // деградация остаётся дословной строкой транскрипта, а не прозой
        #expect(transcript.segments.contains { $0.text == throwawayFirst?.text })

        // лексемы темы первичны и не размыты: с ними берётся даже более поздняя реплика
        let thematic = EssayTextGroundingService.fallbackIntroQuote(
            actSegments: [TimeSegment(start: 10.0, end: 26.0)], transcript: transcript, concept: concept)
        #expect(thematic?.text == "Случайных встреч не бывает.")
    }

    @Test("интро-кандидат: одна notice с числовой причиной отказа, подтверждённый кандидат молчит")
    func testIntroRejectionNoticeNamesReasonWithNumbers() throws {
        let transcript = makeTranscript()
        let essay = [TimeSegment(start: 80.0, end: 95.0)]

        // 1. Подтверждён — причины нет, значит и строки в логе нет
        let good = "в любой игре всегда есть соперник"
        #expect(EssayTextGroundingService.introRejection(good, transcript: transcript,
                                                        essaySegments: essay) == nil)
        #expect(EssayTextGroundingService.verifiedIntroQuote(good, transcript: transcript,
                                                             essaySegments: essay) != nil)

        // 2. Сверх каппы слов
        let long = "за последние семь лет я твердо усвоил одну вещь в любой игре всегда есть соперник и это правда"
        #expect(EssayTextGroundingService.introRejection(long, transcript: transcript,
                                                         essaySegments: essay) == .tooLong(words: 18))
        let longNotice = EssayTextGroundingService.introRejectionNotice(candidate: long,
                                                                        rejection: .tooLong(words: 18))
        #expect(longNotice.contains("интро-кандидат LLM отвергнут"))
        #expect(longNotice.contains("\(long.count) симв."))
        #expect(longNotice.contains("слов 18"))
        #expect(longNotice.contains("сверх каппы \(EssayTextGroundingService.maxIntroQuoteWords)"))

        // 3. Дословная реплика фильма, но из сцены, которая в эссе не монтировалась
        let outside = "Теперь я свободен от иллюзии"
        let outsideRejection = try #require(EssayTextGroundingService.introRejection(
            outside, transcript: transcript, essaySegments: essay))
        let outsideNotice = EssayTextGroundingService.introRejectionNotice(
            candidate: outside, rejection: outsideRejection)
        #expect(outsideNotice.contains("оценка поиска 106"))
        #expect(outsideNotice.contains("не пересекает монтаж из 1 сегм."))
        #expect(outsideNotice.contains("слов 5"))

        // 4. Нечёткий поиск не нашёл ничего: пустой транскрипт
        let nothing = EssayTextGroundingService.introRejection(
            good, transcript: Transcript(segments: [], language: "ru"), essaySegments: essay)
        #expect(nothing == .notLocated(words: 6))
        #expect(EssayTextGroundingService.introRejectionNotice(candidate: good, rejection: .notLocated(words: 6))
            .contains("не нашёл"))

        // 5. Нашёл, но ниже порога подтверждения
        let invented = "Вечеринка закончилась поздно"
        let weak = try #require(EssayTextGroundingService.introRejection(
            invented, transcript: transcript, essaySegments: essay))
        let weakNotice = EssayTextGroundingService.introRejectionNotice(candidate: invented, rejection: weak)
        #expect(weakNotice.contains("ниже порога"))
        #expect(weakNotice.contains("\(invented.count) симв."))
        #expect(EssayTextGroundingService.verifiedIntroQuote(invented, transcript: transcript,
                                                             essaySegments: essay) == nil)
    }

    // MARK: - Раунд 3 (служебные словоформы исключаются стемом, а не дословной формой)

    @Test("гейт бита: три служебные словоформы не заземляют бит, две лексемы в другой форме — заземляют")
    func testBeatGateExcludesServiceWordParadigmsByStem() {
        // материал содержит РОВНО те же словоформы: пока служебные слова отсекались дословно,
        // такой бит давал 3 совпадения из 3 значимых слов и проходил как «подтверждённый
        // монтажом», оставаясь чистой выдумкой
        let serviceMaterial = "АКТ I (Хук и Тезис):\nКоторый других самых не назвал."
        let serviceGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Который других самых.", material: serviceMaterial)
        #expect(serviceGate.beatWords == 0)
        #expect(serviceGate.shared == 0)
        #expect(!EssayTextGroundingService.isGroundedBeat(serviceGate))

        // тот же разбор на другом кластере парадигм («любого», «каждого», «даже»)
        let otherMaterial = "АКТ II (Падение и Испытание):\nЛюбого каждого даже не спросили."
        let otherGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Любого каждого даже.", material: otherMaterial)
        #expect(otherGate.beatWords == 0)
        #expect(otherGate.shared == 0)
        #expect(!EssayTextGroundingService.isGroundedBeat(otherGate))

        // обратная сторона: стембовое исключение съедает только служебное. Бит из трёх
        // реальных лексем, две из которых стоят в ДРУГОЙ словоформе («надежду»→«надежда»,
        // «встречал»→«встречала»), по-прежнему заземлён, а «которая» в счёт значимых слов
        // не входит ни в бите, ни в материале
        let realMaterial = "АКТ II (Падение и Испытание):\nОн терял всякую надежду, но встречал рассвет."
        let realGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Которая надежда встречала рассвет.", material: realMaterial)
        #expect(realGate.beatWords == 3)
        #expect(realGate.shared == 3)
        #expect(realGate.materialWords == 4)
        #expect(EssayTextGroundingService.isGroundedBeat(realGate))

        // бит, где служебные формы перемешаны с лексемами, теряет только служебные
        let mixedGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Которая надежда теряла всякую силу.", material: realMaterial)
        #expect(mixedGate.beatWords == 3)
        #expect(mixedGate.shared == 2)
        #expect(EssayTextGroundingService.isGroundedBeat(mixedGate))

        // обратная сторона того же правила: исключение сверяет НАЧАЛО слова, а не ветку
        // «одна форма внутри другой» — иначе из гейта выпадали бы содержательные слова,
        // целиком содержащие служебные («буду»⊂«будущее», «после»⊂«последний»,
        // «есть»⊂«шесть»), и здоровый бит снова браковался бы
        let protectedMaterial = "АКТ III (Борьба и Упорство):\nБудущее, последняя любовь, шесть и самолёт."
        let protectedGate = EssayTextGroundingService.beatMaterialOverlap(
            beat: "Последние друзья, будущее, любовь, шесть, самолёт.", material: protectedMaterial)
        #expect(protectedGate.beatWords == 6)
        #expect(protectedGate.shared == 5)
        #expect(EssayTextGroundingService.isGroundedBeat(protectedGate))
    }
}
