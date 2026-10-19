import Testing
import Foundation
@testable import Shortcast

@Suite("Essay Scene Candidate Menu Tests")
struct EssaySceneCandidateMenuTests {

    // MARK: - Фикстуры

    /// 4 изолированных диалоговых кластера (паузы 150с+ между ними) — по одному
    /// кандидату на кластер; кластер 4 с длинными текстами > 200 символов
    private func makeMenuTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 122.0, text: "Море учит терпению каждую долгую минуту шторма.", words: []),
                TranscriptSegment(start: 126.0, end: 150.0, text: "Волны снова идут к берегу с упорством и верой.", words: []),
                TranscriptSegment(start: 300.0, end: 325.0, text: "Море требует выдержки и полной отдачи сил.", words: []),
                TranscriptSegment(start: 330.0, end: 355.0, text: "Борьба с стихией закаляет характер моряка.", words: []),
                TranscriptSegment(start: 600.0, end: 625.0, text: "Море вознаграждает только тех кто не сдался.", words: []),
                TranscriptSegment(start: 630.0, end: 655.0, text: "Упорство важнее таланта в любом начинании.", words: []),
                TranscriptSegment(start: 800.0, end: 830.0, text: "Море молчит когда все слова уже сказаны и остаётся только слушать ровное дыхание прибоя уходящее вдаль за горизонт.", words: []),
                TranscriptSegment(start: 834.0, end: 860.0, text: "Тишина прибоя говорит громче любого крика потому что в ней слышен весь путь который прошли эти волны до самого берега.", words: [])
            ],
            language: "ru"
        )
    }

    /// Экранизация ~1875с (полный фильм): кластеры реплик в зонах всех четырёх актов
    private func makeParityTranscript() -> Transcript {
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

    private func makeConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Море",
            tagline: "Море и терпение",
            philosophicalPremise: "Море учит выдержке",
            suggestedTitle: "Море",
            accentColorHex: "#F5D020"
        )
    }

    private func candidate(intersecting range: ClosedRange<Double>, in menu: [SceneCandidate]) -> SceneCandidate? {
        menu.first { max($0.range.start, range.lowerBound) < min($0.range.end, range.upperBound) }
    }

    /// Три плотных 60-секундных кластера, разнесённых на 640с: цепочка обязана остановиться
    /// на горизонте 180с, а не дотягиваться до следующего кластера через всю тишину фильма.
    private func makeScatteredTranscript() -> Transcript {
        var segments: [TranscriptSegment] = []
        // Острова речи по 30с через разрыв 205с: дальше строгого горизонта цепочки (180с),
        // но внутри предела разброса (`chainRestartHorizonSeconds` = 240с). Fixture с разрывом
        // 640с проверяла «дальше предела» вместо «дальше предпочтения».
        for base in [100.0, 335.0, 570.0] {
            segments.append(TranscriptSegment(
                start: base, end: base + 13.0,
                text: "Море учит терпению каждую долгую минуту шторма ровно здесь.", words: []))
            segments.append(TranscriptSegment(
                start: base + 15.0, end: base + 30.0,
                text: "Волны снова идут к берегу с упорством и верой без единого лишнего слова.", words: []))
        }
        return Transcript(segments: segments, language: "ru")
    }

    private func overlapsWithBuffer(_ a: TimeSegment, _ b: TimeSegment, buffer: Double = 25.0) -> Bool {
        max(a.start - buffer, b.start) < min(a.end + buffer, b.end)
    }

    // MARK: - candidateSceneMenu: механика меню

    @Test("Меню даёт по кандидату на кластер, взаимно непересекающихся с буфером 25с")
    func testMenuClustersNonOverlapAndBounds() {
        let director = LongformNarrativeDirector()
        let transcript = makeMenuTranscript()
        let concept = makeConcept()

        let menu = director.candidateSceneMenu(
            from: transcript.segments,
            in: 50.0 ... 900.0,
            minStartTime: 50.0,
            usedRanges: [],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: []
        )

        // 4 кластера → 4 кандидата, затем отбор пустеет и цикл останавливается
        #expect(menu.count == 4)
        #expect(menu.map(\.id) == [1, 2, 3, 4])
        #expect(menu.allSatisfy { !$0.isCultExpansion })

        for candidate in menu {
            // Старт внутри окна (снап головы может отступить не дальше headPadding)
            #expect(candidate.range.start >= 50.0 - 5.0)
            #expect(candidate.range.start <= 900.0)
            // Пол отбора: не короче 10с, не длиннее роста скорера ×2.2 (+ паддинги)
            #expect(candidate.duration >= 10.0)
            #expect(candidate.duration <= 40.0 * 2.2 + 1.0)
            #expect(candidate.range.duration == candidate.duration)
        }

        // Взаимное непересечение с буфером 25с
        for i in 0..<menu.count {
            for j in (i + 1)..<menu.count {
                #expect(!overlapsWithBuffer(menu[i].range, menu[j].range))
            }
        }
    }

    @Test("Меню не показывает молчаливые шоты: кластер с речью ниже пола отсеян гейтом (B1.2)")
    func testMenuGatesLowCoverageClusters() {
        let director = LongformNarrativeDirector()
        let concept = makeConcept()
        // Плотный кластер 100–150 + разреженный 400–447: реплики по 2с через 13–15с пауз,
        // то есть любой легальный по длительности диапазон (≥12с) захватывает не больше одной
        // реплики — 2–4с речи на 12–47с (17–24%) — весь кластер ниже пола 35%.
        let sparse = Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 122.0, text: "Море учит терпению каждую долгую минуту шторма.", words: []),
                TranscriptSegment(start: 126.0, end: 150.0, text: "Волны снова идут к берегу с упорством и верой.", words: []),
                TranscriptSegment(start: 400.0, end: 402.0, text: "Раз.", words: []),
                TranscriptSegment(start: 415.0, end: 417.0, text: "Два.", words: []),
                TranscriptSegment(start: 430.0, end: 432.0, text: "Три.", words: []),
                TranscriptSegment(start: 445.0, end: 447.0, text: "Четыре.", words: [])
            ],
            language: "ru"
        )
        let menu = director.candidateSceneMenu(
            from: sparse.segments, in: 50.0 ... 900.0, minStartTime: 50.0, usedRanges: [],
            sceneTargetDuration: 40.0, concept: concept, actType: .struggle, cultMoments: []
        )
        #expect(menu.count == 1)
        #expect(candidate(intersecting: 400.0 ... 447.0, in: menu) == nil)
        #expect(menu.allSatisfy { $0.speechCoverage >= LongformNarrativeDirector.minClipSpeechCoverage })

        // контроль: тот же хронометраж, но реплики идут подряд (95% речи) — кластер в меню
        let dense = Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 122.0, text: "Море учит терпению каждую долгую минуту шторма.", words: []),
                TranscriptSegment(start: 126.0, end: 150.0, text: "Волны снова идут к берегу с упорством и верой.", words: []),
                TranscriptSegment(start: 400.0, end: 413.0, text: "Раз море требует выдержки и полной отдачи сил.", words: []),
                TranscriptSegment(start: 414.0, end: 427.0, text: "Два море вознаграждает только тех кто не сдался.", words: []),
                TranscriptSegment(start: 428.0, end: 441.0, text: "Три море молчит когда все слова уже сказаны.", words: []),
                TranscriptSegment(start: 442.0, end: 455.0, text: "Четыре волны снова идут к берегу с упорством.", words: [])
            ],
            language: "ru"
        )
        let control = director.candidateSceneMenu(
            from: dense.segments, in: 50.0 ... 900.0, minStartTime: 50.0, usedRanges: [],
            sceneTargetDuration: 40.0, concept: concept, actType: .struggle, cultMoments: []
        )
        #expect(candidate(intersecting: 400.0 ... 455.0, in: control) != nil)
        #expect(control.allSatisfy { $0.speechCoverage >= LongformNarrativeDirector.minClipSpeechCoverage })
    }

    @Test("Гейт речи не живлокирует меню: молчаливое окно даёт пустое меню, а не вечный цикл")
    func testMenuStopsOnSilentWindowInsteadOfLivelocking() {
        let director = LongformNarrativeDirector()
        // Реплики по 2с через 23с пауз: любой легальный по длительности диапазон (≥12с)
        // даёт 2–4с речи на 12–77с (≤25%) — по длительности кандидаты проходят, но снимаются
        // гейтом речи. Меню обязано остановиться, а не крутить i до бесконечности и не
        // выдавать молчаливый футаж.
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 102.0, text: "Раз.", words: []),
                TranscriptSegment(start: 125.0, end: 127.0, text: "Два.", words: []),
                TranscriptSegment(start: 150.0, end: 152.0, text: "Три.", words: []),
                TranscriptSegment(start: 175.0, end: 177.0, text: "Четыре.", words: [])
            ],
            language: "ru"
        )
        let menu = director.candidateSceneMenu(
            from: transcript.segments, in: 0.0 ... 800.0, minStartTime: 0.0, usedRanges: [],
            sceneTargetDuration: 400.0, concept: makeConcept(), actType: .downfall, cultMoments: []
        )
        #expect(menu.isEmpty)
    }

    @Test("Горизонт чейнинга 180с: сытой акт не докупает удалённый кластер (B1.5)")
    func testChainHorizonStopsBeforeDistantCluster() {
        let director = LongformNarrativeDirector()
        let transcript = makeScatteredTranscript()
        // Бюджет 45с при 30с кластерах: акт НЕ голодный (30 ≥ 0.6×45), но и не добраный
        // (30 < 0.95×45), поэтому цепочка пытается доbrać и натыкается на строгий горизонт:
        // ближайший кластер через 205с тишины. Прежний потолок (3 дистанции либо бюджет)
        // плюс цикл horizonRetries прицепляли его в акт.
        let segments = director.heuristicActSegments(
            from: transcript.segments, in: 0.0 ... 2000.0, minStartTime: 0.0, usedRanges: [],
            targetDuration: 45.0, concept: makeConcept(), actType: .downfall,
            chainCeiling: .infinity, cultMoments: []
        )
        #expect(segments.count == 1)
        let chosen = segments[0]
        #expect(chosen.duration >= 25.0)
        #expect(chosen.duration <= 45.0 * 2.2 + 1.0)
        #expect(TranscriptMetrics.coverage(segments: transcript.segments, in: chosen.start ... chosen.end)
                >= LongformNarrativeDirector.minClipSpeechCoverage)
    }

    @Test("Голодный акт прыгает шире горизонта ОДИН раз и добирает бюджет (chainRestart)")
    func testStarvingActTakesOneWideHop() {
        let director = LongformNarrativeDirector()
        let transcript = makeScatteredTranscript()
        // Бюджет 60с при 30с кластерах: после первой сцены акт на 50% бюджета ⇒ голодный,
        // и ему разрешён прыжок до предела разброса (`chainRestartHorizonSeconds`): без него
        // фильм с островами речи через 205с собирал акт из одной сцены.
        let segments = director.heuristicActSegments(
            from: transcript.segments, in: 0.0 ... 2000.0, minStartTime: 0.0, usedRanges: [],
            targetDuration: 60.0, concept: makeConcept(), actType: .downfall,
            chainCeiling: .infinity, cultMoments: []
        )
        #expect(segments.count == 2)
        let hops = zip(segments.dropFirst(), segments).map { $0.start - $1.end }
        #expect(hops.allSatisfy { $0 <= LongformNarrativeDirector.chainRestartHorizonSeconds })
        #expect(segments.reduce(0.0) { $0 + $1.duration } >= 60.0 * 0.9)
    }

    @Test("Добор НАЗАД: якорь у края окна не оставляет акт из одной сцены")
    func testChainBackwardPickupFillsStarvedAct() {
        let director = LongformNarrativeDirector()
        let transcript = makeScatteredTranscript()
        // minStartTime 500с ⇒ меню видит только кластер 570с, а весь материал до якоря
        // был недостижим: чисто forward-обход останавливался на «недобор 68%», и акт
        // выходил в одну сцену вместо бюджета.
        let segments = director.heuristicActSegments(
            from: transcript.segments, in: 0.0 ... 2000.0, minStartTime: 500.0, usedRanges: [],
            targetDuration: 60.0, concept: makeConcept(), actType: .downfall,
            chainCeiling: .infinity, cultMoments: []
        )
        #expect(segments.count == 2)
        // ряд остаётся хронологичным: добор вставлен ПЕРЕД якорем, а не догнан хвостом
        #expect(segments == segments.sorted { $0.start < $1.start })
        // взят средний кластер (335с), а не соседний с якорем (100с) и не сам якорь;
        // полосы с запасом по краям: границы клипа рафинируются детектором предложений
        #expect(segments[0].start >= 250.0 && segments[0].start < 450.0)
        #expect(segments[1].start >= 500.0 && segments[1].start < 700.0)
        // добор шёл НАЗАД через разрыв больше строгого горизонта: forward-полоса от конца
        // якоря пуста, и без backward-полосы акт остался бы в одну сцену
        let gap = segments[1].start - segments[0].end
        #expect(gap > LongformNarrativeDirector.chainHorizonSeconds)
        #expect(gap <= LongformNarrativeDirector.chainRestartHorizonSeconds)
        for segment in segments {
            #expect(TranscriptMetrics.coverage(segments: transcript.segments,
                                               in: segment.start ... segment.end)
                    >= LongformNarrativeDirector.minClipSpeechCoverage)
        }
        #expect(segments.reduce(0.0) { $0 + $1.duration } >= 60.0 * 0.9)
    }

    @Test("Цепочка добирает сцену внутри горизонта (предел не режет легальных соседей)")
    func testChainCollectsWithinHorizon() {
        let director = LongformNarrativeDirector()
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 100.0, end: 128.0, text: "Море учит терпению каждую долгую минуту шторма ровно здесь.", words: []),
                TranscriptSegment(start: 130.0, end: 160.0, text: "Волны снова идут к берегу с упорством и верой без слова.", words: []),
                TranscriptSegment(start: 250.0, end: 278.0, text: "Море требует выдержки и полной отдачи сил в каждом новом приливе.", words: []),
                TranscriptSegment(start: 280.0, end: 310.0, text: "Упорство важнее таланта в любом морском начинании без исключений.", words: [])
            ],
            language: "ru"
        )
        let segments = director.heuristicActSegments(
            from: transcript.segments, in: 0.0 ... 900.0, minStartTime: 0.0, usedRanges: [],
            targetDuration: 120.0, concept: makeConcept(), actType: .downfall,
            chainCeiling: .infinity, cultMoments: []
        )
        // вторая сцена стартует через 90с после конца первой — внутри горизонта 180с
        #expect(segments.count == 2)
        let gap = segments[1].start - segments[0].end
        #expect(gap <= LongformNarrativeDirector.chainHorizonSeconds)
        #expect(TranscriptMetrics.coverage(segments: transcript.segments, in: segments[0].start ... segments[1].end)
                >= LongformNarrativeDirector.minClipSpeechCoverage)
    }

    @Test("pickSelected: без якоря — первый строгий максимум, с якорем — ближайший в пределах 40 очков")
    func testPickSelectedTieBreakByAnchor() {
        let scored = [
            LongformNarrativeDirector.ScoredScene(score: 100, startIndex: 0, length: 2, startSeconds: 900),
            LongformNarrativeDirector.ScoredScene(score: 95, startIndex: 1, length: 2, startSeconds: 200),
            LongformNarrativeDirector.ScoredScene(score: 60, startIndex: 2, length: 2, startSeconds: 210)
        ]
        #expect(LongformNarrativeDirector.pickSelected(from: scored, anchorEnd: nil, tolerance: 40)?.startIndex == 0)
        #expect(LongformNarrativeDirector.pickSelected(from: scored, anchorEnd: 200, tolerance: 40)?.startIndex == 1)
        // +41 очков разрыва — близость скор не покупает
        let distant = [
            LongformNarrativeDirector.ScoredScene(score: 100, startIndex: 0, length: 2, startSeconds: 900),
            LongformNarrativeDirector.ScoredScene(score: 59, startIndex: 1, length: 2, startSeconds: 200)
        ]
        #expect(LongformNarrativeDirector.pickSelected(from: distant, anchorEnd: 200, tolerance: 40)?.startIndex == 0)
        #expect(LongformNarrativeDirector.pickSelected(from: [], anchorEnd: 200, tolerance: 40) == nil)
    }

    @Test("rankedPicks: ряд пробуемых сцен — якорь впереди, остальные по скору")
    func testRankedPicksOrdering() {
        let scored = [
            LongformNarrativeDirector.ScoredScene(score: 100, startIndex: 0, length: 2, startSeconds: 900),
            LongformNarrativeDirector.ScoredScene(score: 95, startIndex: 1, length: 2, startSeconds: 200),
            LongformNarrativeDirector.ScoredScene(score: 60, startIndex: 2, length: 2, startSeconds: 210)
        ]
        // Без якоря — строгий порядок скора: голова ряда = прежний победитель.
        let plain = LongformNarrativeDirector.rankedPicks(from: scored, anchorEnd: nil, tolerance: 40)
        #expect(plain.map(\.startIndex) == [0, 1, 2])
        #expect(plain.first == LongformNarrativeDirector.pickSelected(from: scored, anchorEnd: nil, tolerance: 40))
        // С якорем: сначала допуск 40 очков по близости к якорю, затем ВСЁ остальное — иначе
        // отвергнутый привязкой лидер уносил бы с собой весь акт.
        let anchored = LongformNarrativeDirector.rankedPicks(from: scored, anchorEnd: 210, tolerance: 40)
        #expect(anchored.first?.startIndex == 2)
        #expect(anchored.map(\.startIndex) == [2, 1, 0])
        #expect(anchored.count == scored.count)
        #expect(LongformNarrativeDirector.rankedPicks(from: [], anchorEnd: 210, tolerance: 40).isEmpty)
    }

    @Test("Notice деградаций называют реальные числа (B1.4, B1.5)")
    func testDegradationNoticesCarryNumbers() {
        let stop = LongformNarrativeDirector.chainStopNotice(anchor: 500, nearestStart: 2100,
                                                             horizon: LongformNarrativeDirector.chainHorizonSeconds,
                                                             deficitPercent: 37)
        #expect(stop.contains("ближайший кандидат через 1600с > горизонта 180с"))
        #expect(stop.contains("недобор 37%"))
        #expect(LongformNarrativeDirector.chainStopNotice(anchor: 500, nearestStart: nil, horizon: 180,
                                                          deficitPercent: 12).contains("за горизонтом 180с"))
        #expect(LongformNarrativeDirector.chainExhaustedNotice(anchor: 500, horizon: 180, deficitPercent: 8)
                .contains("не прошёл"))
        let unfilled = LongformNarrativeDirector.unfilledActNotice(
            actType: .catharsis, window: 100.0 ... 400.0, minStartTime: 120, segmentsInWindow: 3,
            windowCoverage: 0.04, targetDuration: 156, minSpeechCoverage: 0.35,
            funnel: LongformNarrativeDirector.SceneFunnel(
                starts: 30, belowDuration: 11, incompleteThought: 4, belowSpeech: 7,
                overlapping: 2, belowRefine: 3),
            stage: "эвристика/добор акта"
        )
        #expect(unfilled.contains("окно 100–400с"))
        #expect(unfilled.contains("речь окна 4%"))
        #expect(unfilled.contains("порог речи 35%"))
        // Каждая причина снятия названа числом: «гейт отсеял 7» без остальных счётчиков
        // выглядел правдоподобно и уводил расследование не туда.
        #expect(unfilled.contains("речь 7"))
        #expect(unfilled.contains("длительность 11"))
        #expect(unfilled.contains("привязка границ 3"))
        #expect(unfilled.contains("годных 3 из 30"))
        #expect(unfilled.contains("синтетический молчаливый блок запрещён"))
    }

    @Test("Поля кандидата: превью, плотность речи и культ-индексы считаются по диапазону")
    func testMenuCandidateFields() {
        let director = LongformNarrativeDirector()
        let transcript = makeMenuTranscript()
        let concept = makeConcept()
        let cultMoment = CultMoment(
            quoteFragments: ["учит терпению"],
            rationale: "Культовая реплика о терпении",
            thesisRelevance: "Усиливает тему",
            matchedRange: TimeRange(start: 105.0, end: 115.0),
            matchScore: 90.0
        )

        let menu = director.candidateSceneMenu(
            from: transcript.segments,
            in: 50.0 ... 900.0,
            minStartTime: 50.0,
            usedRanges: [],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: [cultMoment]
        )

        // Кандидат кластера 1: превью — склейка текстов перекрывающихся сегментов
        let cluster1 = candidate(intersecting: 100.0 ... 150.0, in: menu)
        #expect(cluster1 != nil)
        if let first = cluster1 {
            let expectedPreview = "Море учит терпению каждую долгую минуту шторма. Волны снова идут к берегу с упорством и верой."
            #expect(first.preview == expectedPreview)
            // 16 слов двух реплик / длительность сцены
            #expect(abs(first.wordsPerSecond - 16.0 / first.duration) < 1e-9)
            // Диапазон культ-момента пересекает сцену → его индекс в кандидате
            #expect(first.cultMomentIndexes == [0])
            #expect(first.score != 0.0)
            // Доля речи считается в make по ВСЕМУ транскрипту (молчание остаётся в
            // знаменателе) и совпадает с прямым вызовом TranscriptMetrics.coverage
            #expect(first.speechCoverage >= LongformNarrativeDirector.minClipSpeechCoverage)
            #expect(first.speechCoverage <= 1.0)
            #expect(abs(first.speechCoverage
                        - TranscriptMetrics.coverage(segments: transcript.segments,
                                                     in: first.range.start ... first.range.end)) < 1e-9)
        }

        // Остальные кластеры момент не пересекают
        let others = menu.filter { $0.id != cluster1?.id }
        #expect(others.allSatisfy { $0.cultMomentIndexes.isEmpty })

        // Кластер 4: суммарный текст > 200 символов → превью обрезано с «…»
        let cluster4 = candidate(intersecting: 800.0 ... 860.0, in: menu)
        #expect(cluster4 != nil)
        if let long = cluster4 {
            let joined = "Море молчит когда все слова уже сказаны и остаётся только слушать ровное дыхание прибоя уходящее вдаль за горизонт. "
                + "Тишина прибоя говорит громче любого крика потому что в ней слышен весь путь который прошли эти волны до самого берега."
            #expect(long.preview == String(joined.prefix(200)) + "…")
            #expect(long.preview.count == 201)
        }
    }

    @Test("Меню исключает кластеры, занятые usedRanges, и уважает minStartTime")
    func testMenuUsedRangesAndMinStartTime() {
        let director = LongformNarrativeDirector()
        let transcript = makeMenuTranscript()
        let concept = makeConcept()

        // Кластер 3 (600-655) занят целиком — с буфером 25с недоступен для отбора
        let filtered = director.candidateSceneMenu(
            from: transcript.segments,
            in: 50.0 ... 900.0,
            minStartTime: 50.0,
            usedRanges: [TimeSegment(start: 590.0, end: 670.0)],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: []
        )
        #expect(filtered.count == 3)
        #expect(filtered.allSatisfy { !overlapsWithBuffer($0.range, TimeSegment(start: 590.0, end: 670.0)) })

        // minStartTime отрезает всё до 700с — остаётся только кластер 4
        let lateOnly = director.candidateSceneMenu(
            from: transcript.segments,
            in: 50.0 ... 900.0,
            minStartTime: 700.0,
            usedRanges: [],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: []
        )
        #expect(lateOnly.count == 1)
        #expect(lateOnly[0].range.start >= 700.0 - 5.0)

        // Пустое окно → пустое меню (стоп по пустому результату скорера)
        let empty = director.candidateSceneMenu(
            from: transcript.segments,
            in: 5000.0 ... 6000.0,
            minStartTime: 5000.0,
            usedRanges: [],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: []
        )
        #expect(empty.isEmpty)
    }

    @Test("maxCandidates ограничивает размер меню")
    func testMenuMaxCandidatesCap() {
        let director = LongformNarrativeDirector()
        let transcript = makeMenuTranscript()
        let concept = makeConcept()

        let capped = director.candidateSceneMenu(
            from: transcript.segments,
            in: 50.0 ... 900.0,
            minStartTime: 50.0,
            usedRanges: [],
            sceneTargetDuration: 40.0,
            concept: concept,
            actType: .struggle,
            cultMoments: [],
            maxCandidates: 2
        )
        #expect(capped.count == 2)
        #expect(capped.map(\.id) == [1, 2])
    }

    // MARK: - heuristicActSegments: паритет с buildArc

    @Test("heuristicActSegments повторяет per-act отбор buildArc на тех же входах")
    func testHeuristicActSegmentsParityWithBuildArc() async throws {
        let director = LongformNarrativeDirector()
        let transcript = makeParityTranscript()
        let concept = makeConcept()

        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 480.0
        )

        let total = transcript.segments.last?.end ?? 480.0
        let isFullMovie = total > 900.0
        let chainCeiling = max(0.0, total - 2.0 * 480.0 * LongformActType.catharsis.targetDurationRatio)

        // Акт 1: окно первой трети, пустой usedRanges — как в buildArc
        let act1Window: ClosedRange<Double> = 0.0 ... (isFullMovie ? total * 0.35 : total * 0.25)
        let act1 = director.heuristicActSegments(
            from: transcript.segments,
            in: act1Window,
            minStartTime: 0.0,
            usedRanges: [],
            targetDuration: 480.0 * LongformActType.hook.targetDurationRatio,
            concept: concept,
            actType: .hook,
            chainCeiling: chainCeiling,
            cultMoments: []
        )
        #expect(act1 == arc.acts[0].segments)

        // Акт 2: окно и minStartTime пересчитаны из фактического конца акта 1 — как в buildArc
        let lastActEnd = arc.acts[0].segments.map(\.end).max() ?? 0.0
        let durAct2 = 480.0 * LongformActType.downfall.targetDurationRatio
        let act2Min = max(lastActEnd + 2.0, isFullMovie ? (total * 0.15) : (total * 0.20))
        let act2Max = max(act2Min + durAct2 * 1.5, isFullMovie ? (total * 0.60) : (total * 0.50))
        let act2 = director.heuristicActSegments(
            from: transcript.segments,
            in: act2Min ... act2Max,
            minStartTime: lastActEnd + 1.0,
            usedRanges: arc.acts[0].segments,
            targetDuration: durAct2,
            concept: concept,
            actType: .downfall,
            chainCeiling: chainCeiling,
            cultMoments: []
        )
        #expect(act2 == arc.acts[1].segments)
    }

    // MARK: - terminalCandidates: паритет вынесенного кода

    @Test("terminalCandidates извлекает безмолвные клипы 20-50с в хронологическом порядке")
    func testTerminalCandidatesExtraction() {
        let exact = CultMoment(
            quoteFragments: [], rationale: "Безмолвный финал", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 1000.0, end: 1045.0), matchScore: 50.0,
            positionHint: "финал", positionPercent: 95.0, matchedByPosition: true
        )
        let huge = CultMoment(
            quoteFragments: [], rationale: "Безмолвный финал", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 2000.0, end: 2080.0), matchScore: 50.0,
            positionHint: "финал", positionPercent: 98.0, matchedByPosition: true
        )
        let tiny = CultMoment(
            quoteFragments: [], rationale: "Слишком короткий", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 3000.0, end: 3015.0), matchScore: 50.0,
            positionHint: "финал", positionPercent: 99.0, matchedByPosition: true
        )
        let quoted = CultMoment(
            quoteFragments: ["море"], rationale: "Цитатный момент", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 500.0, end: 560.0), matchScore: 90.0
        )
        let unmatched = CultMoment(
            quoteFragments: [], rationale: "Позиция без диапазона", thesisRelevance: "Тема",
            positionHint: "финал", matchedByPosition: true
        )

        let candidates = LongformNarrativeDirector.terminalCandidates(
            from: [tiny, quoted, exact, unmatched, huge]
        )

        // Короткие (<20с), цитатные и без matchedRange отбрасываются; сортировка по clip.start
        #expect(candidates.count == 2)
        #expect(candidates[0].range == TimeSegment(start: 1000.0, end: 1045.0))
        #expect(candidates[0].clip == TimeSegment(start: 1000.0, end: 1045.0))
        #expect(candidates[1].range == TimeSegment(start: 2000.0, end: 2080.0))
        // «Последние ≤50с с сохранением конца диапазона»
        #expect(candidates[1].clip == TimeSegment(start: 2030.0, end: 2080.0))
    }

    @Test("buildArc прикрепляет свободные клипы из terminalCandidates хвостом акта 4")
    func testTerminalCandidatesBuildArcParity() async throws {
        let director = LongformNarrativeDirector()
        let transcript = makeParityTranscript()
        let concept = makeConcept()
        // Безмолвный финал за пределами транскрипта (последняя реплика в 1875с)
        let wordless = CultMoment(
            quoteFragments: [], rationale: "Безмолвный финал: герой уходит в снегу", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 1905.0, end: 1950.0), matchScore: 50.0,
            positionHint: "финал", positionPercent: 97.0, matchedByPosition: true
        )

        let terminals = LongformNarrativeDirector.terminalCandidates(from: [wordless])
        #expect(terminals.count == 1)
        #expect(terminals[0].clip == TimeSegment(start: 1905.0, end: 1950.0))

        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 480.0,
            cultMoments: [wordless]
        )
        // Свободный клип — самый хвост акта 4, тем же TimeSegment, что даёт метод
        #expect(Array(arc.acts[3].segments.suffix(terminals.count)) == terminals.map(\.clip))
    }

    // MARK: - honestActDescriptors

    @Test("До монтажа биты пустые: название = тип акта, ноль заглушек-прозы")
    func testHonestActDescriptorsBeforeMontage() {
        let unmonted = LongformActType.allCases.map {
            LongformAct(type: $0, title: "", dramaticBeat: "", segments: [])
        }
        let descriptors = LongformNarrativeDirector.honestActDescriptors(
            acts: unmonted, transcript: makeMenuTranscript()
        )
        #expect(descriptors.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(descriptors.allSatisfy { $0.beat.isEmpty })
    }

    @Test("После монтажа бит = первое предложение реальной реплики, безмолвный акт — заглушка")
    func testHonestActDescriptorsFromMontagedActs() {
        let transcript = makeMenuTranscript()
        let acts = [
            LongformAct(type: .hook, title: "", dramaticBeat: "", segments: [TimeSegment(start: 100.0, end: 150.0)]),
            LongformAct(type: .downfall, title: "", dramaticBeat: "", segments: [TimeSegment(start: 300.0, end: 355.0)]),
            LongformAct(type: .struggle, title: "", dramaticBeat: "", segments: [TimeSegment(start: 700.0, end: 760.0)]),
            LongformAct(type: .catharsis, title: "", dramaticBeat: "", segments: [TimeSegment(start: 800.0, end: 860.0)])
        ]
        let descriptors = LongformNarrativeDirector.honestActDescriptors(
            acts: acts, transcript: transcript
        )

        #expect(descriptors.map(\.title) == LongformActType.allCases.map(\.rawValue))
        #expect(descriptors[0].beat == "Море учит терпению каждую долгую минуту шторма.")
        #expect(descriptors[1].beat == "Море требует выдержки и полной отдачи сил.")
        #expect(descriptors[3].beat.hasPrefix("Море молчит"))
        // Акт без реплики в первом сегменте не получает выдуманной прозы
        #expect(descriptors[2].beat == LongformNarrativeDirector.silentActBeat)
        #expect(LongformNarrativeDirector.unvoicedActCount(descriptors) == 1)
    }
}
