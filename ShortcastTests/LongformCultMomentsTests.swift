import Testing
import Foundation
@testable import Shortcast

@Suite("Longform Cult Moments Tests")
struct LongformCultMomentsTests {

    // MARK: - FilmDossier

    @Test("FilmDossier decodes from trimmed real-shape Wikipedia action=query payload")
    func testFilmDossierFromWikiPayload() throws {
        let wikiJSON = """
        {
          "batchcomplete": "",
          "query": {
            "pages": {
              "8323": {
                "pageid": 8323,
                "ns": 0,
                "title": "Бегущий по лезвию (фильм, 1982)",
                "extract": "«Бегущий по лезвию» (англ. Blade Runner) — американский фантастический фильм-нуар режиссёра Ридли Скотта, вышедший в 1982 году."
              }
            }
          }
        }
        """
        let extract = FilmKnowledgeService.parseWikiExtract(from: Data(wikiJSON.utf8))
        #expect(extract != nil)
        #expect(extract?.contains("Бегущий по лезвию") == true)

        let dossier = FilmDossier(
            sourceTitle: "Бегущий по лезвию",
            wikiExtract: extract ?? "",
            tmdbKeywords: ["киберпанк", "нео-нуар"],
            fetchedAt: 1_700_000_000
        )
        let roundtripped = try JSONDecoder().decode(FilmDossier.self, from: JSONEncoder().encode(dossier))
        #expect(roundtripped == dossier)
        #expect(roundtripped.tmdbKeywords == ["киберпанк", "нео-нуар"])
    }

    @Test("parseWikiExtract returns nil for missing pages")
    func testParseWikiExtractMissing() {
        let missingJSON = #"{"query": {"pages": {"999": {"pageid": 999, "missing": ""}}}}"#
        #expect(FilmKnowledgeService.parseWikiExtract(from: Data(missingJSON.utf8)) == nil)
    }

    // MARK: - locateQuote

    private func makeQuoteTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 14.0, text: "Я видел кораббли, горящие над Орионом", words: []),
                TranscriptSegment(start: 40.0, end: 46.0, text: "Потом был обычный вечер без событий", words: [])
            ],
            language: "ru"
        )
    }

    @Test("locateQuote finds fragment with a one-word typo via 5-char stems")
    func testLocateQuoteToleratesTypo() {
        let service = TranscriptMomentSearchService()
        let located = service.locateQuote("я видел корабли", in: makeQuoteTranscript())
        #expect(located != nil)
        #expect((located?.1 ?? 0.0) >= TranscriptMomentSearchService.momentMatchThreshold)
        if let located {
            #expect(located.0.lowerBound <= 10.0)
            #expect(located.0.upperBound >= 14.0)
        }
    }

    @Test("locateQuote returns nil for unrelated text")
    func testLocateQuoteUnrelated() {
        let service = TranscriptMomentSearchService()
        #expect(service.locateQuote("абракадабра зюзель прибульба", in: makeQuoteTranscript()) == nil)
    }

    // MARK: - validateMoments

    @Test("validateMoments keeps matchable moment and drops unmatchable one")
    func testValidateMoments() {
        let service = TranscriptMomentSearchService()
        let matchable = CultMoment(
            quoteFragments: ["я видел корабли", "видел кораббли горящие"],
            rationale: "Культовая реплика финальной сцены",
            thesisRelevance: "Раскрывает тему памяти"
        )
        let unmatchable = CultMoment(
            quoteFragments: ["квакозябра мумбо юмбо"],
            rationale: "Несуществующая реплика",
            thesisRelevance: "Нет"
        )

        let validated = service.validateMoments([matchable, unmatchable], in: makeQuoteTranscript())
        #expect(validated.count == 1)
        #expect(validated[0].rationale == "Культовая реплика финальной сцены")
        #expect(validated[0].matchedRange != nil)
        #expect(validated[0].matchScore >= TranscriptMomentSearchService.momentMatchThreshold)
    }

    // MARK: - validateMoments: якорь по позиции (безмолвные моменты)

    @Test("validateMoments anchors wordless moment by position near the film's end")
    func testValidateMomentsPositionAnchorFinale() {
        let service = TranscriptMomentSearchService()
        // Безмолвный финал: пустые цитаты + слово-позиция (с пробелами и заглавной —
        // проверяем trim и регистронезависимость хинт-карты)
        let wordless = CultMoment(
            quoteFragments: [],
            rationale: "Безмолвный финал: герой умирает на ступенях в снегу",
            thesisRelevance: "Визуальный катарсис темы",
            positionHint: "  Финал  "
        )
        let junkQuoted = CultMoment(
            quoteFragments: ["этой фразы нет в транскрипте"],
            rationale: "Ещё один безмолвный момент с мусорной цитатой",
            thesisRelevance: "Тема",
            positionHint: "финал"
        )

        let validated = service.validateMoments([wordless, junkQuoted], in: makeQuoteTranscript(), filmDuration: 9828.0)
        #expect(validated.count == 2)

        // Математика якоря: t = 9828 × 0.96 = 9434.88 → диапазон [9389.88, 9434.88]
        let t = 9828.0 * 0.96
        for moment in validated {
            #expect(moment.matchedByPosition == true)
            #expect(moment.matchScore == 50.0)
            #expect(abs(moment.matchedRange!.start - (t - 45.0)) < 0.01)
            #expect(abs(moment.matchedRange!.end - t) < 0.01)
            #expect(moment.matchedRange!.end - moment.matchedRange!.start >= 20.0)
        }

        // Без длительности фильма якорь невозможен — момент отбрасывается
        #expect(service.validateMoments([wordless], in: makeQuoteTranscript()).isEmpty)
    }

    @Test("validateMoments anchors by positionPercent and clamps terminal percents to 0.985")
    func testValidateMomentsPositionPercent() {
        let service = TranscriptMomentSearchService()
        let midFilm = CultMoment(
            quoteFragments: ["несуществующая абракадабра"],
            rationale: "Сцена из середины",
            thesisRelevance: "Тема",
            positionPercent: 50.0
        )
        let mid = service.validateMoments([midFilm], in: makeQuoteTranscript(), filmDuration: 1000.0)
        #expect(mid.count == 1)
        #expect(mid[0].matchedByPosition == true)
        #expect(abs(mid[0].matchedRange!.start - 455.0) < 0.01)
        #expect(abs(mid[0].matchedRange!.end - 500.0) < 0.01)

        // percent = 100 — финальный якорь стягивается к 98.5% плёнки (титры за кадром)
        let overflowing = CultMoment(
            quoteFragments: ["несуществующая абракадабра"],
            rationale: "Самый последний кадр",
            thesisRelevance: "Тема",
            positionPercent: 100.0
        )
        let clamped = service.validateMoments([overflowing], in: makeQuoteTranscript(), filmDuration: 1000.0)
        #expect(clamped.count == 1)
        #expect(abs(clamped[0].matchedRange!.end - 985.0) < 0.01)
    }

    @Test("validateMoments drops moment with junk quotes and no position data")
    func testValidateMomentsDropsJunkWithoutPosition() {
        let service = TranscriptMomentSearchService()
        let junk = CultMoment(
            quoteFragments: ["квакозябра мумбо юмбо"],
            rationale: "Несуществующая реплика",
            thesisRelevance: "Нет"
        )
        // Длительность фильма известна, но позиции нет — подтверждать нечем
        #expect(service.validateMoments([junk], in: makeQuoteTranscript(), filmDuration: 9828.0).isEmpty)
    }

    // MARK: - CultMoment legacy Codable

    @Test("CultMoment decodes legacy JSON without position fields")
    func testCultMomentLegacyDecode() throws {
        let legacy = """
        {"quoteFragments":["я видел корабли"],"rationale":"Реплика","thesisRelevance":"Тема","matchedRange":{"start":10.0,"end":14.0},"matchScore":87.0}
        """
        let moment = try JSONDecoder().decode(CultMoment.self, from: Data(legacy.utf8))
        #expect(moment.positionHint == nil)
        #expect(moment.positionPercent == nil)
        #expect(moment.matchedByPosition == false)
        #expect(moment.matchScore == 87.0)
        let roundtripped = try JSONDecoder().decode(CultMoment.self, from: JSONEncoder().encode(moment))
        #expect(roundtripped == moment)
    }

    // MARK: - Гонка таймаута, обрыв потока и спасение обрезанного JSON (D2)

    /// runner подменяет модель: гонка, отмена и ранний выход проверяются без MLX-контейнера.
    @Test("Таймаут не молчит: timedOut и cut наблюдаемы, оборванный поток засчитан в 0 символов")
    func testTimeoutIsNotSilent() async {
        let outcome = await CultMomentProposalService.proposeWithRunner(
            movieTitle: "Несуществующий Фильм",
            concept: makeDirectorConcept(),
            transcriptSample: "Я видел корабли, горящие над Орионом",
            runner: { _, _ in
                try? await Task.sleep(nanoseconds: 1_000_000_000) // 1 с >> таймаута 0,1 с → гонку выигрывает таймаут
                return nil
            },
            timeout: 0.1)
        #expect(outcome.timedOut == true)
        // cut == true — наблюдаемый признак не-тишины: задача обрыва сама залогировала ОБРВAN
        #expect(outcome.cut == true)
        #expect(outcome.streamedChars == 0)
        #expect(outcome.moments.isEmpty)
    }

    /// Замеренный случай D2: поток обрван таймаутом посреди массива — спэйсэлл обязан
    /// отработать именно на этом пути, а не только на усечении по token limit.
    @Test("Обрыв потока таймаутом посреди массива: спасённые моменты доходят до вызывающего")
    func testSalvageWorksOnTimeoutCut() async {
        let truncated = """
        [
          {"quoteFragments": ["я видел корабли", "видел кораббли горящие"], "rationale": "Реплика", "thesisRelevance": "Тема", "position": "середина", "positionPercent": 48},
          {"quoteFragments": [], "rationale": "Безмолвный финал", "thesisRelevance": "Тема", "position": "финал", "positionPercent": "96"},
          {"quoteFragments": ["тут поток обрыва
        """
        let outcome = await CultMomentProposalService.proposeWithRunner(
            movieTitle: "Несуществующий Фильм",
            concept: makeDirectorConcept(),
            transcriptSample: "Я видел корабли, горящие над Орионом",
            runner: { _, meter in
                meter.add(truncated.count) // продакшн-раннер кормит метр по мере стрима токенов
                try? await Task.sleep(nanoseconds: 600_000_000) // 0,6 с >> таймаута 0,1 с → отмена наступает в стриме
                return truncated
            },
            timeout: 0.1)
        #expect(outcome.timedOut == true)
        #expect(outcome.cut == true)
        #expect(outcome.moments.count == 2)
        #expect(outcome.streamedChars == truncated.count)
    }

    @Test("Обрезанный посреди объекта JSON спасается: два целых момента вместо нуля")
    func testParseSalvagesTruncatedArray() throws {
        // Ровно форма огрызка из логов: третий объект оборван на середине строки
        let truncated = """
        [
          {"quoteFragments": ["я видел корабли", "видел кораббли горящие"], "rationale": "Реплика", "thesisRelevance": "Тема", "position": "середина", "positionPercent": 48},
          {"quoteFragments": [], "rationale": "Безмолвный финал", "thesisRelevance": "Тема", "position": "финал", "positionPercent": "96"},
          {"quoteFragments": ["тут поток обрыва
        """

        let prefix = try #require(CultMomentProposalService.balancedArrayPrefix(from: truncated))
        #expect(prefix.hasSuffix("]"))

        let moments = CultMomentProposalService.parseMoments(from: truncated)
        #expect(moments.count == 2)
        let first = try #require(moments.first)
        #expect(first.quoteFragments == ["я видел корабли", "видел кораббли горящие"])
        // Безмолвный момент (пустые цитаты) обязан выжить — его подтвердит якорь по позиции
        let second = try #require(moments.dropFirst().first)
        #expect(second.quoteFragments.isEmpty)
        #expect(second.positionHint == "финал")
        #expect(second.positionPercent == 96.0)

        // Целый массив спасатель не трогает (happy path прежний)
        let complete = """
        [{"quoteFragments": ["я видел корабли"], "rationale": "Р", "thesisRelevance": "Т", "positionPercent": 48},
         {"quoteFragments": [], "rationale": "Б", "thesisRelevance": "Т", "position": "финал"}]
        """
        #expect(CultMomentProposalService.parseMoments(from: complete).count == 2)

        // Мусор с собственной «]» ПОСЛЕ закрытого массива не должен терять валидный результат
        let junkAfter = #"[{"quoteFragments": ["я видел корабли"], "positionPercent": 48}] (см. также ]"#
        let closed = try #require(CultMomentProposalService.balancedArrayPrefix(from: junkAfter))
        #expect(closed == #"[{"quoteFragments": ["я видел корабли"], "positionPercent": 48}]"#)
        #expect(CultMomentProposalService.parseMoments(from: junkAfter).count == 1)

        // Проза/чекбоксы со своими скобками ПЕРЕД массивом не сбивают якорь спэйсэлла
        let proseBefore = """
        - [см. также]
        - [ ]
        [{"quoteFragments": ["я видел корабли"]}, {"quoteFragments
        """
        let anchored = try #require(CultMomentProposalService.balancedArrayPrefix(from: proseBefore))
        #expect(anchored == #"[{"quoteFragments": ["я видел корабли"]}]"#)

        // Спасать нечего: ни одного целого элемента массива
        #expect(CultMomentProposalService.balancedArrayPrefix(from: "[{\"quoteFragments\": [\"обрыв") == nil)
        #expect(CultMomentProposalService.balancedArrayPrefix(from: "проза без массива") == nil)
    }

    @Test("Первая попытка — проза, вторая (с суффиксом ВНИМАНИЕ) — валидный массив")
    func testSecondAttemptAccepted() async throws {
        let outcome = await CultMomentProposalService.proposeWithRunner(
            movieTitle: "Несуществующий Фильм",
            concept: makeDirectorConcept(),
            transcriptSample: "Я видел корабли, горящие над Орионом",
            runner: { prompt, meter in
                let text = prompt.contains("ВНИМАНИЕ")
                    ? #"[{"quoteFragments": ["я видел корабли"], "rationale": "Реплика", "thesisRelevance": "Тема"}]"#
                    : "Извините, вот описание культовой сцены: герой стоит под дождём."
                meter.add(text.count) // продакшн-раннер кормит метр по мере стрима токенов
                return text
            },
            timeout: 30)
        #expect(outcome.timedOut == false)
        #expect(outcome.cut == false)
        #expect(outcome.moments.count == 1)
        let moment = try #require(outcome.moments.first)
        #expect(moment.quoteFragments == ["я видел корабли"])
        #expect(outcome.streamedChars > 0)
    }

    /// Счётчик вызовов runner'а: все вызовы идут из одной задачи генерации — однопоточно.
    private final class AttemptCounter: @unchecked Sendable {
        private(set) var count = 0
        func record() { count += 1 }
    }

    @Test("Попытка 1 съела больше 0,6 бюджета стадии — попытки 2-3 не запускаются")
    func testEarlyOutWhenAttemptEatsBudget() async {
        let calls = AttemptCounter()
        let outcome = await CultMomentProposalService.proposeWithRunner(
            movieTitle: "Несуществующий Фильм",
            concept: makeDirectorConcept(),
            transcriptSample: "Я видел корабли, горящие над Орионом",
            runner: { _, meter in
                calls.record()
                let text = "проза вместо JSON"
                meter.add(text.count)
                try? await Task.sleep(nanoseconds: 700_000_000) // > 0,6 · 1 с накопленного бюджета стадии
                return text
            },
            timeout: 1.0,
            attempts: 3)
        // Ранний выход обязан сработать до истечения бюджета; если машина притормозит
        // и победит таймаут, попытки тоже не повторяются — поэтому timedOut не проверяем
        #expect(calls.count == 1)
        #expect(outcome.moments.isEmpty)
    }

    // MARK: - Director A/B

    private func makeDirectorTranscript() -> Transcript {
        // Экранизация полного фильма (~30 мин): бытовая сцена в окне акта 2, тихая сцена B в середине
        // и тематическая сцена A позже. Бытовая сцена — конкурент культовой в окне акта 2: без инъекции
        // моментов режиссёр выбирает её (сильнее по заполнению бюджета), с инъекцией стебли цитат
        // культового момента перевешивают в пользу сцены B.
        Transcript(
            segments: [
                TranscriptSegment(start: 60.0, end: 85.0, text: "Я долго думал о жизни и о своём решении в этот трудный час.", words: []),
                TranscriptSegment(start: 85.5, end: 125.0, text: "Каждый день я возвращался к этой мысли снова и снова, пока не понял её до конца.", words: []),
                TranscriptSegment(start: 200.0, end: 232.0, text: "Мы сидели за столом и говорили о пустяках весь долгий вечер.", words: []),
                TranscriptSegment(start: 232.5, end: 262.0, text: "Разговор был совершенно ни о чём.", words: []),
                TranscriptSegment(start: 300.0, end: 318.0, text: "Тишина! Весь зал замер в ожидании.", words: []),
                TranscriptSegment(start: 324.0, end: 340.0, text: "В этой тишине никто не дышал.", words: []),
                TranscriptSegment(start: 500.0, end: 530.0, text: "Это была моя ошибка, и я это признаю перед всеми.", words: []),
                TranscriptSegment(start: 530.5, end: 560.0, text: "Дальше мы просто молча смотрели друг на друга.", words: [])
            ],
            language: "ru"
        )
    }

    private func makeDirectorConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Море",
            tagline: "Волна.",
            philosophicalPremise: "Глубина.",
            suggestedTitle: "Глубина.",
            accentColorHex: "#F5D020"
        )
    }

    @Test("Культ-момент поднимает свою сцену в меню акта и доживает до смонтированного клипа")
    func testCultMomentBoostsMenuScoreAndSurvivesIntoArc() async throws {
        let director = LongformNarrativeDirector()
        let transcript = makeDirectorTranscript()
        let concept = makeDirectorConcept()
        // Подтверждённый вручную диапазон внутри тихой сцены (300–340)
        let moment = CultMoment(
            quoteFragments: ["тишина весь зал замер"],
            rationale: "Культовая сцена молчания зала",
            thesisRelevance: "Усиливает тему глубины",
            matchedRange: TimeRange(start: 304.0, end: 314.0),
            matchScore: 87.0
        )

        // A/B держим на МЕНЮ, а не на арке: цепочка добора достижима из любой точки окна,
        // поэтому на плотном коротком фильме она одинаково забирает обе сцены и с моментом,
        // и без него (замер 2026-10-19 после смягчения зазора цепочки до буфера дедупа).
        // Буст скорера виден ровно там, где он defined: в скорe и K-флаге кандидата.
        let window = 120.0 ... 400.0
        func menu(_ cultMoments: [CultMoment]) -> [SceneCandidate] {
            director.candidateSceneMenu(from: transcript.segments, in: window,
                                        minStartTime: window.lowerBound, usedRanges: [],
                                        sceneTargetDuration: 60.0, concept: concept,
                                        actType: .downfall, cultMoments: cultMoments)
        }
        func covering(_ candidates: [SceneCandidate]) -> SceneCandidate? {
            candidates.first { max($0.range.start, 304.0) < min($0.range.end, 314.0) }
        }
        let without = menu([])
        let with = menu([moment])
        guard let plain = covering(without), let boosted = covering(with) else {
            Issue.record("ни в одном меню нет кандидата, накрывающего 304–314с: \(without.count)/\(with.count)")
            return
        }
        #expect(plain.cultMomentIndexes.isEmpty)
        #expect(boosted.cultMomentIndexes == [0])
        #expect(boosted.score > plain.score)

        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            cultMoments: [moment]
        )
        #expect(arc.cultMoments.count == 1)
        #expect(arc.segments.contains { max($0.start, 304.0) < min($0.end, 314.0) })
    }

    // MARK: - Director: безмолвный терминальный клип

    private func makeWordlessEndingTranscript() -> Transcript {
        // Фильм ~2000с с безмолвным финалом: после 1875с реплик нет (Whisper там видит
        // только галлюцинации титров — санитайзер их выбрасывает). Культовый момент
        // подтверждён якорем по позиции и живёт за пределами транскрипта.
        Transcript(
            segments: [
                TranscriptSegment(start: 60.0, end: 85.0, text: "Я долго думал о жизни и о своём решении в этот трудный час.", words: []),
                TranscriptSegment(start: 85.5, end: 125.0, text: "Каждый день я возвращался к этой мысли снова и снова, пока не понял её до конца.", words: []),
                TranscriptSegment(start: 400.0, end: 430.0, text: "Мы сидели за столом и говорили о пустяках весь долгий вечер.", words: []),
                TranscriptSegment(start: 430.5, end: 455.0, text: "Разговор был совершенно ни о чём.", words: []),
                TranscriptSegment(start: 900.0, end: 925.0, text: "Это была моя ошибка, и я это признаю перед всеми.", words: []),
                TranscriptSegment(start: 925.5, end: 950.0, text: "Дальше мы просто молча смотрели друг на друга.", words: []),
                TranscriptSegment(start: 1400.0, end: 1420.0, text: "Тишина! Весь зал замер в ожидании.", words: []),
                TranscriptSegment(start: 1420.5, end: 1445.0, text: "В этой тишине никто не дышал.", words: []),
                TranscriptSegment(start: 1855.0, end: 1875.0, text: "Последние слова перед долгим молчанием.", words: [])
            ],
            language: "ru"
        )
    }

    @Test("buildArc appends position-anchored wordless moment as act 4's final clip")
    func testBuildArcWordlessTerminalClip() async throws {
        let director = LongformNarrativeDirector()
        let transcript = makeWordlessEndingTranscript()
        let concept = makeDirectorConcept()
        // Момент подтверждён якорем по позиции (финал ~97%): в транскрипте его нет
        let wordless = CultMoment(
            quoteFragments: [],
            rationale: "Безмолвный финал: герой умирает на ступенях в снегу",
            thesisRelevance: "Визуальный катарсис темы",
            matchedRange: TimeRange(start: 1905.0, end: 1950.0),
            matchScore: 50.0,
            positionHint: "финал",
            positionPercent: 97.0,
            matchedByPosition: true
        )

        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 480.0,
            cultMoments: [wordless]
        )

        // Терминальный клип — самый последний сегмент акта 4 (и всей арки):
        // последние ≤50с диапазона с сохранением конца (диапазон 45с → целиком)
        let terminal = try #require(arc.acts[3].segments.last)
        #expect(terminal == arc.segments.last)
        #expect(abs(terminal.start - 1905.0) < 0.01)
        #expect(abs(terminal.end - 1950.0) < 0.01)
        #expect(terminal.duration >= 20.0 && terminal.duration <= 50.0)

        // Клип не пересекается ни с одной другой сценой арки
        let others = arc.segments.filter { $0 != terminal }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { scene in
            max(scene.start, terminal.start) >= min(scene.end, terminal.end)
        })
    }

    // MARK: - Legacy FilmProject JSON

    @Test("Legacy FilmProject JSON without new fields still decodes")
    func testLegacyFilmProjectDecodes() throws {
        let legacy: [String: Any] = [
            "id": UUID().uuidString,
            "sourceMovieURL": "file:///tmp/old-film.mp4",
            "movieFileName": "old-film.mp4",
            "movieTitle": "Старый фильм",
            "durationSeconds": 120.0,
            "scenes": [],
            "discoveredConcepts": [],
            "candidates": [],
            "createdAt": Date().timeIntervalSinceReferenceDate,
            "updatedAt": Date().timeIntervalSinceReferenceDate
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let project = try JSONDecoder().decode(FilmProject.self, from: data)
        #expect(project.movieTitle == "Старый фильм")
        #expect(project.filmDossier == nil)
        #expect(project.cultMoments == nil)
        #expect(project.correctionGlossary == nil)
    }
}
