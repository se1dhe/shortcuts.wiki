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

    // MARK: - resolveActDescriptors

    @Test("resolveActDescriptors предпочитает валидные LLM-названия, мусор → адаптивный фолбэк")
    func testResolveActDescriptors() {
        let concept = makeConcept()
        let llmActs: [LongformActDescriptor] = [
            LongformActDescriptor(type: .hook, title: "Зов глубины", beat: "Завязка у воды"),
            LongformActDescriptor(type: .downfall, title: "Первый шторм", beat: "Падение"),
            LongformActDescriptor(type: .struggle, title: "Против течения", beat: "Борьба"),
            LongformActDescriptor(type: .catharsis, title: "Тихий берег", beat: "Катарсис")
        ]
        let resolved = LongformNarrativeDirector.resolveActDescriptors(
            llmActs: llmActs, concept: concept, movieTitle: "Несуществующий Фильм"
        )
        #expect(resolved.map(\.title) == ["Зов глубины", "Первый шторм", "Против течения", "Тихий берег"])
        #expect(resolved.map(\.beat) == ["Завязка у воды", "Падение", "Борьба", "Катарсис"])

        // Невалидный набор (не канонический порядок типов) → адаптивный фолбэк
        let broken: [LongformActDescriptor] = [
            LongformActDescriptor(type: .downfall, title: "Не тот порядок", beat: "Бит"),
            LongformActDescriptor(type: .hook, title: "Б", beat: "Бит"),
            LongformActDescriptor(type: .struggle, title: "В", beat: "Бит"),
            LongformActDescriptor(type: .catharsis, title: "Г", beat: "Бит")
        ]
        let adaptive = LongformNarrativeDirector.resolveActDescriptors(
            llmActs: broken, concept: concept, movieTitle: "Несуществующий Фильм"
        )
        #expect(adaptive.count == 4)
        #expect(adaptive.allSatisfy { !$0.title.isEmpty && !$0.beat.isEmpty })
        #expect(adaptive[0].title != "Не тот порядок")

        let nilResolved = LongformNarrativeDirector.resolveActDescriptors(
            llmActs: nil, concept: concept, movieTitle: "Несуществующий Фильм"
        )
        #expect(nilResolved.count == 4)
        #expect(nilResolved.allSatisfy { !$0.title.isEmpty })
    }
}
