import Testing
import Foundation
@testable import Shortcast

/// A2 — интро-тезис: отдельная строка на экран (о чём эссе и почему это важно), рядом с
/// дословной интро-репликой, которая кормит только описание YouTube. Тестируются чистые
/// статики: гейты `checkIntroThesis`, деградация `fallbackIntroThesis`, развязка путей
/// `resolvedIntroThesis`, парсер одного LLM-вызова и перепроверка после правок ревью.
/// LLM в этих тестах не вызывается, per-film таблиц нет — все пороги формальные.
@Suite("Essay Intro Thesis Grounding Tests")
struct EssayTextGroundingTests {

    /// Готовый монтаж из четырёх реальных реплик: на нём проверяются и опора тезиса на
    /// монтаж, и лексема темы, и то, что дословная строка фильма — не причина браковки
    private func makeTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 80.0, end: 95.0,
                                  text: "Каждая иллюзия держится ровно до того момента, пока в неё удобно верить."),
                TranscriptSegment(start: 1600.0, end: 1640.0,
                                  text: "Ты назвал это любовью, а я назвал это слепотой."),
                TranscriptSegment(start: 2400.0, end: 2450.0,
                                  text: "Реальность не спрашивает, готова ли ты её увидеть."),
                TranscriptSegment(start: 3200.0, end: 3245.0,
                                  text: "Теперь я вижу правду и больше не боюсь её.")
            ],
            language: "ru"
        )
    }

    /// Монтаж живого эссе: три акта собраны длинными репликами, и единственный акт,
    /// подтверждающий тезис, — четвёртый. Одноблочная склейка материала до него не доходит
    private func makeLongTranscript() -> Transcript {
        let long = String(repeating: "Долгий спор о цене ошибки и о том, кто платит за неё ",
                          count: 60).trimmed
        return Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 1500.0, text: long),
                TranscriptSegment(start: 1600.0, end: 3000.0, text: long),
                TranscriptSegment(start: 3100.0, end: 4500.0, text: long),
                TranscriptSegment(start: 7000.0, end: 7045.0,
                                  text: "Иллюзия веры рушится, когда реальность требует увидеть правду.")
            ],
            language: "ru"
        )
    }

    /// Тема «Иллюзия»: её лексемы (`extractThematicKeywords`) заведомо есть в принятых
    /// строках и заведомо нет в бракуемой — словарь темы у директора, не список фильмов
    private func makeConcept(premise: String = "Иллюзия контроля удерживает человека до первого удара судьбы.")
        -> ThematicConcept {
        ThematicConcept(
            word: "Иллюзия",
            tagline: "Мы верим тому, чего нет.",
            philosophicalPremise: premise,
            suggestedTitle: "Ты когда-нибудь задумывался, почему так легко обмануть себя?"
        )
    }

    /// Сцены, вошедшие в эссе: ровно по одной на реплику монтажа
    private var essaySegments: [TimeSegment] {
        makeTranscript().segments.map { TimeSegment(start: $0.start, end: $0.end) }
    }

    /// Материал всего монтажа — тот же, что гейт видит в `apply`
    private func makeMaterial(wordlessSpans: [TimeSegment] = []) -> String {
        EssayTextGroundingService.montageMaterial(segments: essaySegments, transcript: makeTranscript(),
                                                  wordlessSpans: wordlessSpans)
    }

    /// Арка из четырёх актов (по сегменту на акт): стадия заземления работает только с ней
    private func makeArc(concept: ThematicConcept, transcript: Transcript, textsGrounded: Bool = false,
                         introQuote: String? = nil, introThesis: String? = nil, actCount: Int = 4)
        -> LongformNarrativeArc {
        let types = LongformActType.allCases
        let acts = transcript.segments.prefix(actCount).enumerated().map { index, segment in
            LongformAct(type: types[index], title: types[index].rawValue, dramaticBeat: segment.text,
                        segments: [TimeSegment(start: segment.start, end: segment.end)])
        }
        return LongformNarrativeArc(
            movieTitle: "Несуществующий Фильм",
            concept: concept,
            acts: Array(acts),
            summary: "Сквозная арка",
            introQuote: introQuote,
            introThesis: introThesis,
            textsGrounded: textsGrounded
        )
    }

    /// Парафраз: такой строки в фильме нет, но её слова — из монтажа, и лексема темы на месте
    private var paraphrase: String {
        "Иллюзия веры разрушается, когда реальность требует увидеть правду."
    }

    @Test("интро-тезис принимает парафраз, но требует опору на монтаж")
    func testThesisAcceptsParaphraseButRequiresMontage() throws {
        let concept = makeConcept()
        let material = makeMaterial()

        #expect(!makeTranscript().fullText.contains(paraphrase))
        #expect(EssayTextGroundingService.checkIntroThesis(paraphrase, actMaterial: material, concept: concept)
                == .accepted(text: paraphrase))

        // та же форма, та же лексема темы — и ни одного общего стема с монтажом: парафраз
        // без опоры на смонтированные сцены это лозунг не о фильме, а не «не нашлось в транскрипте»
        let ungrounded = "Иллюзия веры рушится, а будущее просит иного ответа."
        let rejection = try #require(
            EssayTextGroundingService.thesisRejection(ungrounded, actMaterial: material, concept: concept))
        if case .weakMontage(_, let shared, let thesisWords, let materialWords) = rejection {
            #expect(shared < EssayTextGroundingService.thesisMinSharedStems)
            #expect(thesisWords > 0 && materialWords > 0)
        } else {
            Issue.record("ожидался отказ по опоре на монтаж, получен \(rejection)")
        }

        // материал пуст — отдельная причина: проверять опору было нечем, это не «1 из 2 стемов»
        #expect(EssayTextGroundingService.thesisRejection(paraphrase, actMaterial: "", concept: concept)
                == .emptyMaterial(words: 8))
        // служебный заголовок блока («АКТ I (Хук и Тезис):») не даёт опору: слово «тезис»
        // из названия типа акта подтверждением строки считаться не может
        let headerOnly = "АКТ I (Хук и Тезис):\n" + EssayTextGroundingService.wordlessMarker
        #expect(EssayTextGroundingService.thesisRejection(paraphrase, actMaterial: headerOnly, concept: concept)
                == .emptyMaterial(words: 8))
    }

    @Test("тезис короче 6 слов или без терминальной пунктуации бракуется")
    func testThesisFormGates() {
        let concept = makeConcept()
        let material = makeMaterial()

        #expect(EssayTextGroundingService.thesisRejection("Иллюзия веры рушится.", actMaterial: material,
                                                          concept: concept) == .tooShort(words: 3))
        #expect(EssayTextGroundingService.thesisRejection("   ", actMaterial: material, concept: concept)
                == .tooShort(words: 0))
        // та же принятая строка без точки на конце — обрывок мысли, а не тезис
        #expect(EssayTextGroundingService.thesisRejection(
            String(paraphrase.dropLast()), actMaterial: material, concept: concept)
            == .noTerminalPunctuation(words: 8))
        // вопрос карточка не задаёт: «?» терминальной пунктуацией не считается
        #expect(EssayTextGroundingService.hasTerminalPunctuation("Иллюзия веры рушится?") == false)
        #expect(EssayTextGroundingService.hasTerminalPunctuation("Иллюзия веры рушится…") == true)
        #expect(EssayTextGroundingService.hasTerminalPunctuation("«Иллюзия веры рушится!»") == true)

        // 16 слов при каппе 14: хвост добавлен ровно для порога слов, до каппы символов не доходит
        let verbose = paraphrase + " А слепота добавляет ещё один длинный лишний хвост."
        #expect(EssayTextGroundingService.thesisRejection(verbose, actMaterial: material, concept: concept)
                == .tooLong(words: 16))

        // зонд каппы символов: 12 слов (≤ 14) и заведомо больше 160 символов — каппа
        // проверяется ДО гейтов темы и монтажа, поэтому причина именно `tooManyChars`
        let capProbe = "Иллюзия первоначальности самоуверенности человеческой непреодолимости "
            + "ответственности разочарованности самонадеянности непредсказуемости непостижимости "
            + "окончательной разрушается."
        #expect(capProbe.count > EssayTextGroundingService.maxIntroThesisChars)
        #expect(EssayTextGroundingService.thesisRejection(capProbe, actMaterial: material, concept: concept)
                == .tooManyChars(chars: capProbe.count))

        // форма соблюдена, лексемы темы нет — строка не об этой речи вовсе
        let offTheme = "Свобода выбора неизбежно оборачивается звенящей пустотой в финале."
        #expect(EssayTextGroundingService.thesisRejection(offTheme, actMaterial: material, concept: concept)
                == .noThematicKeyword(words: 8))
    }

    @Test("дословная строка монтажа проходит гейт тезиса: парафраз не обязан быть новым")
    func testThesisDoesNotRejectVerbatimLine() {
        let concept = makeConcept()
        let material = makeMaterial()
        let transcript = makeTranscript()

        // браковка дословного совпадения была бы регрессией: пользователь разрешил парафраз,
        // а не запретил цитату — честность держится гейтами темы и опоры на монтаж
        let verbatim = transcript.segments[2].text
        #expect(EssayTextGroundingService.checkIntroThesis(verbatim, actMaterial: material, concept: concept)
                == .accepted(text: verbatim))
        #expect(transcript.fullText.contains(verbatim))
    }

    @Test("тезис, подтверждённый только финальным актом, проходит гейт монтажа")
    func testThesisGroundedOnlyByFinalActPassesPerActGate() throws {
        let transcript = makeLongTranscript()
        let concept = makeConcept()
        let thesis = transcript.segments[3].text
        let segments = transcript.segments.map { TimeSegment(start: $0.start, end: $0.end) }

        // материал гейта собирается по блокам актов — теми же `actMaterialBlock` с тем же
        // капом на акт, что уходят в промпт: промпт финальный акт видел всегда
        let perAct = EssayTextGroundingService.montageMaterial(acts: makeArc(concept: concept,
                                                                             transcript: transcript).acts,
                                                              transcript: transcript)
        #expect(perAct.contains("реальность"))
        #expect(EssayTextGroundingService.thesisRejection(thesis, actMaterial: perAct, concept: concept) == nil)

        // прежняя склейка всех интервалов одним блоком по `thesisMaterialCapChars` показывала
        // гейту только начало монтажа: тот же честный парафраз браковался как `.weakMontage`
        let legacy = EssayTextGroundingService.montageMaterial(segments: segments, transcript: transcript)
        #expect(!legacy.contains("реальность"))
        let rejection = try #require(
            EssayTextGroundingService.thesisRejection(thesis, actMaterial: legacy, concept: concept))
        if case .weakMontage(_, let shared, _, _) = rejection {
            #expect(shared < EssayTextGroundingService.thesisMinSharedStems)
        } else {
            Issue.record("ожидался отказ по опоре на монтаж, получен \(rejection)")
        }

        // перепроверка после правок ревью меряется тем же материалом, иначе тезис, принятый
        // на сборке, исчезал бы с экрана при первом же drop'е клипа
        let checked = EssayTextGroundingService.recheckTexts(
            afterMutation: makeArc(concept: concept, transcript: transcript, textsGrounded: true,
                                   introThesis: thesis),
            transcript: transcript)
        #expect(checked.introThesis == thesis)
    }

    @Test("без LLM интро берёт philosophicalPremise по границе слова")
    func testFallbackThesisTakesPremiseAtWordBoundary() async throws {
        let transcript = makeTranscript()
        let concept = makeConcept()

        let plain = try #require(EssayTextGroundingService.fallbackIntroThesis(
            concept: concept, actSegments: essaySegments, transcript: transcript))
        #expect(plain.text == concept.philosophicalPremise)
        #expect(plain.truncated == false)
        #expect(plain.source.contains("philosophicalPremise"))

        // деградация обязана быть читаемой: длинный тезис концепта режется по границе СЛОВА,
        // а не посреди буквы, и укорочение честно отмечается многоточием
        let longPremise = "Иллюзия контроля удерживает человека ровно до того момента, когда реальность "
            + "забирает то, что ты считал своим, и тогда остаётся только признать, что слепота была "
            + "безопаснее правды."
        #expect(longPremise.count > EssayTextGroundingService.maxIntroThesisChars)
        let capped = try #require(EssayTextGroundingService.fallbackIntroThesis(
            concept: makeConcept(premise: longPremise), actSegments: essaySegments, transcript: transcript))
        #expect(capped.truncated == true)
        #expect(capped.text.count <= EssayTextGroundingService.maxIntroThesisChars)
        #expect(capped.text.hasSuffix("…"))
        let body = String(capped.text.dropLast())
        #expect(longPremise.hasPrefix(body))
        let boundary = longPremise.index(longPremise.startIndex, offsetBy: body.count)
        #expect(boundary < longPremise.endIndex && longPremise[boundary].isWhitespace)

        // пустой тезис концепта — это слоган того же концепта, а не выдуманная строка
        let fromTagline = EssayTextGroundingService.fallbackIntroThesis(
            concept: makeConcept(premise: ""), actSegments: essaySegments, transcript: transcript)
        #expect(fromTagline?.source.contains("tagline") == true)
        #expect(fromTagline?.text == "Мы верим тому, чего нет.")
        let silent = ThematicConcept(word: "Иллюзия", tagline: "", philosophicalPremise: "",
                                     suggestedTitle: "")
        #expect(EssayTextGroundingService.fallbackIntroThesis(concept: silent, actSegments: essaySegments,
                                                              transcript: transcript) == nil)

        // стадия без LLM: обе интро-строки на месте и не подменяют друг друга
        let grounded = await EssayTextGroundingService.apply(
            to: makeArc(concept: concept, transcript: transcript), transcript: transcript,
            movieTitle: "Несуществующий Фильм", llm: nil)
        #expect(grounded.textsGrounded == true)
        #expect(grounded.introQuote == transcript.segments[0].text)
        #expect(grounded.introThesis == concept.philosophicalPremise)
        #expect(grounded.introThesis != grounded.introQuote)
    }

    @Test("тезис принят и тезис отвергнут читаются в логе раздельно, всегда с числами")
    func testThesisNoticesAreSeparateFromQuoteNotices() throws {
        let rejections: [EssayTextGroundingService.ThesisRejection] = [
            .tooShort(words: 3),
            .tooLong(words: 16),
            .tooManyChars(chars: 184),
            .noTerminalPunctuation(words: 8),
            .noThematicKeyword(words: 8),
            .emptyMaterial(words: 8),
            .weakMontage(words: 8, shared: 1, thesisWords: 7, materialWords: 41)
        ]
        let candidate = paraphrase
        for rejection in rejections {
            let notice = EssayTextGroundingService.thesisRejectionNotice(candidate: candidate,
                                                                        rejection: rejection)
            // тип причин ОТДЕЛЬНЫЙ от IntroRejection: у тезиса нет и не может быть
            // «поиска по транскрипту», иначе две ветки интро слились бы в одну строку лога
            #expect(notice.hasPrefix("интро-тезис отвергнут:"))
            #expect(notice.contains("\(candidate.count) симв."))
            #expect(!notice.contains("поиск"))
            #expect(!notice.contains("транскрипт"))
        }
        let weak = EssayTextGroundingService.thesisRejectionNotice(
            candidate: candidate,
            rejection: .weakMontage(words: 8, shared: 1, thesisWords: 7, materialWords: 41))
        #expect(weak.contains("общих стемов с монтажом 1 из 7"))
        #expect(weak.contains("при пороге \(EssayTextGroundingService.thesisMinSharedStems)"))
        #expect(weak.contains("слов в материале: 41"))

        let outcome = EssayTextGroundingService.thesisOutcomeText(
            EssayTextGroundingService.IntroThesis(text: paraphrase, source: "тест", truncated: false,
                                                  sharedStems: 4))
        #expect(outcome.contains("тест — \(paraphrase.count) симв."))
        #expect(outcome.contains("опорных стемов монтажа 4"))
        #expect(EssayTextGroundingService.thesisOutcomeText(nil).contains("источника нет"))

        // notice реплики — своя, с другим префиксом: один и тот же случай не печатается дважды
        let quoteNotice = EssayTextGroundingService.introRejectionNotice(candidate: candidate,
                                                                        rejection: .tooLong(words: 16))
        #expect(quoteNotice.hasPrefix("интро-кандидат LLM отвергнут:"))
    }

    @Test("один вызов LLM возвращает обе интро-строки: парсер читает introThesis из того же JSON")
    func testParserReadsIntroThesisFromSinglePayload() throws {
        let json = """
        {"acts": [
          {"type": "hook", "title": "Зарождение", "dramaticBeat": "Первый слом.", "tagline": "Точка опоры"},
          {"type": "downfall", "title": "Ночлег", "dramaticBeat": "Дно отчаяния."},
          {"type": "struggle", "title": "Бег", "dramaticBeat": "Последний шанс.", "tagline": "Наперегонки"},
          {"type": "catharsis", "title": "Слезы", "dramaticBeat": "Триумф.", "tagline": " "}
        ], "introQuote": "в любой игре всегда есть соперник", "introThesis": "\(paraphrase)"}
        """
        let parsed = try #require(EssayTextGroundingService.parseEssayTexts(from: json))
        #expect(parsed.acts.count == 4)
        #expect(parsed.introQuote == "в любой игре всегда есть соперник")
        #expect(parsed.introThesis == paraphrase)
        #expect(parsed.taglines[0] == "Точка опоры")
        #expect(parsed.taglines[3] == nil)

        // поля нет — nil: стадия честно уйдёт в деградацию по тезису концепта
        let noThesis = """
        {"acts": [
          {"type": "hook", "title": "А", "dramaticBeat": "Б"},
          {"type": "downfall", "title": "В", "dramaticBeat": "Г"},
          {"type": "struggle", "title": "Д", "dramaticBeat": "Е"},
          {"type": "catharsis", "title": "Ж", "dramaticBeat": "З"}
        ], "introQuote": "реплика", "introThesis": "  "}
        """
        #expect(EssayTextGroundingService.parseEssayTexts(from: noThesis)?.introThesis == nil)

        // обрыв потока: 4 акта спасаются из массива, интро-полей там физически нет
        let arrayOnly = """
        [{"type":"hook","title":"А","dramaticBeat":"Б"},{"type":"downfall","title":"В","dramaticBeat":"Г"},
         {"type":"struggle","title":"Д","dramaticBeat":"Е"},{"type":"catharsis","title":"Ж","dramaticBeat":"З"}]
        """
        let salvaged = try #require(EssayTextGroundingService.parseEssayTexts(from: arrayOnly))
        #expect(salvaged.acts.count == 4)
        #expect(salvaged.introQuote == nil)
        #expect(salvaged.introThesis == nil)

        // второй вызов не появляется: в ФОРМАТе промпта ровно одно поле "introThesis"
        let prompt = EssayTextGroundingService.essayTextsSystemPrompt(movieTitle: "Несуществующий Фильм",
                                                                      concept: makeConcept(),
                                                                      actsMaterial: "материал")
        let format = try #require(prompt.components(separatedBy: "ФОРМАТ").last)
        #expect(format.components(separatedBy: "\"introThesis\"").count - 1 == 1)
        #expect(format.components(separatedBy: "\"introQuote\"").count - 1 == 1)
        #expect(prompt.contains("Перефраз РАЗРЕШЁН"))
        #expect(EssayTextGroundingService.essayTextsUserPrompt().contains("\"introThesis\""))
    }

    @Test("после правок ревью неподтверждённый тезис уступает тезису концепта, а не пустоте")
    func testRecheckReplacesUngroundedThesisAfterMutation() throws {
        let transcript = makeTranscript()
        let concept = makeConcept()
        var arc = makeArc(concept: concept, transcript: transcript, textsGrounded: true,
                          introQuote: transcript.segments[0].text, introThesis: paraphrase)
        // до правки опора на монтаж есть: тезис подтверждён всем монтажом
        #expect(EssayTextGroundingService.thesisRejection(paraphrase, actMaterial: makeMaterial(),
                                                          concept: concept) == nil)

        // правка ревью вырезает акты III–IV: строки, которыми подтверждался тезис, ушли из эфира
        arc.acts = Array(arc.acts.prefix(2))
        let checked = EssayTextGroundingService.recheckTexts(afterMutation: arc, transcript: transcript)
        #expect(checked.introThesis == concept.philosophicalPremise)
        #expect(checked.introThesis != paraphrase)
        // дословная реплика из оставшейся сцены на месте: её снимать не за что
        #expect(checked.introQuote == transcript.segments[0].text)

        // легаси-архив без поля: правка ревью — единственный шанс карточки получить тезис
        let legacy = makeArc(concept: concept, transcript: transcript, textsGrounded: true,
                             introQuote: transcript.segments[0].text)
        #expect(legacy.introThesis == nil)
        let restored = EssayTextGroundingService.recheckTexts(afterMutation: legacy, transcript: transcript)
        #expect(restored.introThesis == concept.philosophicalPremise)
    }

    @Test("лог перепроверки тезиса молчит, когда экран не изменился, и говорит, когда изменился")
    func testThesisRecheckNoticeMatchesTheActualScreen() throws {
        let transcript = makeTranscript()
        let longPremise = "Иллюзия контроля удерживает человека ровно до того момента, когда реальность "
            + "забирает то, что ты считал своим, и тогда остаётся только признать, что слепота была "
            + "безопаснее правды."
        let concept = makeConcept(premise: longPremise)
        let material = makeMaterial()
        let stored = try #require(EssayTextGroundingService.fallbackIntroThesis(
            concept: concept, actSegments: essaySegments, transcript: transcript))
        // строку фолбэка формальный гейт бракует всегда (слов больше каппы): `arc.introThesis`
        // хранит только текст, поэтому после каждого репересбора отказ повторялся бы,
        // а экрана событие не касалось — notice на пустом месте лгала бы про деградацию
        let rejection = try #require(
            EssayTextGroundingService.thesisRejection(stored.text, actMaterial: material, concept: concept))
        #expect(EssayTextGroundingService.thesisRecheckNotice(before: stored.text, rejection: rejection,
                                                             after: stored) == nil)
        #expect(EssayTextGroundingService.recheckTexts(
            afterMutation: makeArc(concept: concept, transcript: transcript, textsGrounded: true,
                                   introThesis: stored.text),
            transcript: transcript).introThesis == stored.text)

        // тезиса на экране не было вовсе — печатать «отвергнут» не про что
        #expect(EssayTextGroundingService.thesisRecheckNotice(before: nil, rejection: rejection,
                                                             after: stored) == nil)
        #expect(EssayTextGroundingService.thesisRecheckNotice(before: "   ", rejection: rejection,
                                                             after: stored) == nil)
        // гейт применился — событие не деградация
        #expect(EssayTextGroundingService.thesisRecheckNotice(before: paraphrase, rejection: nil,
                                                             after: stored) == nil)

        // а здесь карточка действительно меняет строку: лог обязан назвать и причину, и итог
        let moved = try #require(EssayTextGroundingService.thesisRecheckNotice(
            before: paraphrase,
            rejection: .weakMontage(words: 8, shared: 1, thesisWords: 8, materialWords: 41),
            after: stored))
        #expect(moved.contains("интро-тезис отвергнут:"))
        #expect(moved.contains("общих стемов с монтажом 1 из 8"))
        #expect(moved.contains("после правок ревью"))
        #expect(moved.contains("philosophicalPremise концепта — \(stored.text.count) симв."))
    }

    @Test("развязка путей: кандидат модели принят — он и на экран, отвергнут — тезис концепта")
    func testResolvedThesisPrefersAcceptedCandidate() throws {
        let transcript = makeTranscript()
        let concept = makeConcept()
        let material = makeMaterial()

        let accepted = EssayTextGroundingService.resolvedIntroThesis(
            candidate: paraphrase, concept: concept, actSegments: essaySegments, transcript: transcript,
            wordlessSpans: [], material: material)
        #expect(accepted.rejection == nil)
        #expect(accepted.thesis?.text == paraphrase)
        #expect((accepted.thesis?.sharedStems ?? 0) >= EssayTextGroundingService.thesisMinSharedStems)

        let degraded = EssayTextGroundingService.resolvedIntroThesis(
            candidate: "Иллюзия веры рушится, а будущее просит иного ответа.",
            concept: concept, actSegments: essaySegments, transcript: transcript,
            wordlessSpans: [], material: material)
        #expect(degraded.rejection != nil)
        #expect(degraded.thesis?.text == concept.philosophicalPremise)

        // кандидата нет (LLM молчит) — это не отказ, а штатная деградация без notice-причины
        let absent = EssayTextGroundingService.resolvedIntroThesis(
            candidate: nil, concept: concept, actSegments: essaySegments, transcript: transcript,
            wordlessSpans: [], material: material)
        #expect(absent.rejection == nil)
        #expect(absent.thesis?.text == concept.philosophicalPremise)
    }

    @Test("ручная правка актов и сохранение арки не затирают интро-тезис")
    func testManualEditsPreserveThesis() {
        let transcript = makeTranscript()
        let concept = makeConcept()
        let arc = makeArc(concept: concept, transcript: transcript, textsGrounded: true,
                          introQuote: transcript.segments[0].text, introThesis: paraphrase)
        let editedActs = arc.acts.map { act in
            LongformAct(type: act.type, title: "Мое название", dramaticBeat: "Мой бит",
                        segments: act.segments)
        }
        let edited = EssayTextGroundingService.applyingManualActEdits(editedActs, to: arc)
        #expect(edited.introThesis == paraphrase)
        #expect(edited.introQuote == transcript.segments[0].text)
        #expect(edited.textsGrounded == true)
        #expect(edited.acts.map(\.title) == ["Мое название", "Мое название", "Мое название", "Мое название"])
    }

    @Test("capToWordBoundary — общий internal static: тем же срезом Batch 2 режет таглайны")
    func testCapToWordBoundaryIsSharedStatic() {
        let cut = EssayTextGroundingService.capToWordBoundary("раз два три четыре пять", limit: 12)
        #expect(cut.truncated == true)
        // Срез строго по границе слова: head из 12 символов — «раз два три », следующее
        // слово («четыре») в каппу не входит целиком и потому отброшено полностью.
        #expect(cut.text == "раз два три")
        let midWord = EssayTextGroundingService.capToWordBoundary("раз два три", limit: 9)
        #expect(midWord.text == "раз два")
        #expect(midWord.truncated == true)
        let whole = EssayTextGroundingService.capToWordBoundary("раз два", limit: 12)
        #expect(whole.text == "раз два")
        #expect(whole.truncated == false)
        // каппа интро-реплики и интро-тезиса — одно число: карточка и описание не расходятся
        #expect(EssayTextGroundingService.maxIntroThesisChars == EssayTextGroundingService.maxIntroQuoteChars)
    }
}
