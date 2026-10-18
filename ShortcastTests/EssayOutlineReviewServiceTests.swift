import Testing
import Foundation
@testable import Shortcast

@Suite("EssayOutlineReviewService: аутлайн, парсер ревью, применение правок (§2c + §3)")
struct EssayOutlineReviewServiceTests {

    // MARK: - Хелперы

    private let concept = ThematicConcept(
        word: "Эго", tagline: "Тег", philosophicalPremise: "Тезис",
        suggestedTitle: "Ты играешь в игру", accentColorHex: "#F5D020")

    private func seg(_ start: Double, _ end: Double) -> TimeSegment {
        TimeSegment(start: start, end: end)
    }

    private func candidate(_ id: Int, _ start: Double, _ end: Double,
                           score: Double, preview: String) -> SceneCandidate {
        SceneCandidate(
            id: id,
            range: TimeSegment(start: start, end: end),
            duration: end - start,
            wordsPerSecond: 1.4,
            preview: preview,
            cultMomentIndexes: [],
            score: score,
            isCultExpansion: false)
    }

    private func moment(_ start: Double, _ end: Double, fragment: String) -> CultMoment {
        CultMoment(
            quoteFragments: [fragment],
            rationale: "Почему культовый",
            thesisRelevance: "Момент усиливает тему",
            matchedRange: TimeRange(start: start, end: end),
            matchScore: 0.9,
            positionHint: nil,
            positionPercent: nil,
            matchedByPosition: false)
    }

    /// 4 акта, 9 сцен (S1...S9), терминал S9, культ-момент поверх S3.
    private func makeArc() -> LongformNarrativeArc {
        LongformNarrativeArc(
            movieTitle: "Револьвер",
            concept: concept,
            acts: [
                LongformAct(type: .hook, title: "Хук", dramaticBeat: "Старт",
                            tagline: "Завязка на месте",
                            segments: [seg(100, 160), seg(300, 360)]),
                LongformAct(type: .downfall, title: "Падение", dramaticBeat: "Провал",
                            segments: [seg(500, 560), seg(700, 760), seg(900, 960)]),
                LongformAct(type: .struggle, title: "Борьба", dramaticBeat: "Отпуск",
                            segments: [seg(1100, 1160), seg(1300, 1360)]),
                LongformAct(type: .catharsis, title: "Катарсис", dramaticBeat: "Прорыв",
                            segments: [seg(1500, 1560), seg(1800, 1860)])
            ],
            summary: "Саммари",
            mood: "dramatic",
            cultMoments: [moment(510, 530, fragment: "правила игры")])
    }

    /// Резерв только в акте II: R1 (валидный свап), R2, R3 (пересекает S5),
    /// R4 (раздувает бюджет); терминал S9 в actBudgets не входит.
    private func makeReport() -> EssayCompositionReport {
        EssayCompositionReport(
            actOutcomes: [
                ActCompositionOutcome(actType: .hook, segments: [seg(100, 160), seg(300, 360)],
                                      tagline: "Завязка на месте", source: .llm,
                                      droppedInvalidIDs: 0, filledPercent: 1.0),
                ActCompositionOutcome(actType: .downfall,
                                      segments: [seg(500, 560), seg(700, 760), seg(900, 960)],
                                      tagline: nil, source: .llm,
                                      droppedInvalidIDs: 0, filledPercent: 1.0),
                ActCompositionOutcome(actType: .struggle, segments: [seg(1100, 1160), seg(1300, 1360)],
                                      tagline: nil, source: .heuristic,
                                      droppedInvalidIDs: 0, filledPercent: 0.9),
                ActCompositionOutcome(actType: .catharsis, segments: [seg(1500, 1560), seg(1800, 1860)],
                                      tagline: nil, source: .llm,
                                      droppedInvalidIDs: 1, filledPercent: 1.0)
            ],
            actWindows: [0.0...200.0, 100.0...800.0, 600.0...1200.0, 1000.0...1900.0],
            usedBeatMap: true,
            actBudgets: [93.6, 257.4, 273.0, 156.0],
            reserveByAct: [
                [],
                [
                    candidate(21, 1000, 1060, score: 50, preview: "Резервный кандидат А"),
                    candidate(22, 2100, 2160, score: 40, preview: "Резервный кандидат Б"),
                    candidate(23, 880, 940, score: 30, preview: "Пересекающийся резерв"),
                    candidate(24, 985, 1085, score: 20, preview: String(repeating: "р", count: 80))
                ],
                [],
                []
            ],
            terminalClips: [seg(1800, 1860)])
    }

    private func makeTranscript() -> Transcript {
        Transcript(segments: [
            TranscriptSegment(start: 100, end: 160, text: "Сначала был хук. Дальше больше."),
            TranscriptSegment(start: 300, end: 360, text: "Второй сегмент хука."),
            TranscriptSegment(start: 500, end: 560, text: "Начало падения героя. Продолжение."),
            TranscriptSegment(start: 700, end: 760, text: "Середина падения."),
            TranscriptSegment(start: 900, end: 960, text: "Дно падения."),
            TranscriptSegment(start: 1100, end: 1160, text: "Начало борьбы."),
            TranscriptSegment(start: 1300, end: 1360, text: "Успех борьбы."),
            TranscriptSegment(start: 1500, end: 1560, text: "Прорыв случился.")
        ], language: "ru")
    }

    private func makeOutline() -> EssayOutlineModel {
        EssayOutlineReviewService.buildOutline(
            arc: makeArc(), report: makeReport(), transcript: makeTranscript())
    }

    private func fix(_ action: OutlineFix.Action, scene: String? = nil, act: Int? = nil,
                     scenes: [String]? = nil, candidate: String? = nil) -> OutlineFix {
        OutlineFix(action: action, sceneID: scene, actIndex: act,
                   orderedSceneIDs: scenes, candidateID: candidate)
    }

    // MARK: - buildOutline

    @Test("buildOutline: глобальные S/R-id, КУЛЬТ-маркер, терминал, резерв по скору desc")
    func buildOutlineSerializesStructure() {
        let outline = EssayOutlineReviewService.buildOutline(
            arc: makeArc(), report: makeReport(), transcript: makeTranscript())

        let expected = [
            "ЭССЕ «Эго» по фильму «Револьвер» — общая длительность 09:00.",
            "АКТ I «Хук» — Завязка на месте — бюджет 94с, собрано 120с (128%), озвучено 120с (128%), сцены S1,S2",
            "  S1 [01:40-02:40] (60с) Сначала был хук.",
            "  S2 [05:00-06:00] (60с) Второй сегмент хука.",
            "АКТ II «Падение» — бюджет 257с, собрано 180с (70%), озвучено 180с (70%), сцены S3,S4,S5",
            "  S3 [08:20-09:20] (60с) Начало падения героя. КУЛЬТ K1 «правила игры»",
            "  S4 [11:40-12:40] (60с) Середина падения.",
            "  S5 [15:00-16:00] (60с) Дно падения.",
            "АКТ III «Борьба» — бюджет 273с, собрано 120с (44%), озвучено 120с (44%), сцены S6,S7",
            "  S6 [18:20-19:20] (60с) Начало борьбы.",
            "  S7 [21:40-22:40] (60с) Успех борьбы.",
            "АКТ IV «Катарсис» — бюджет 156с, собрано 120с (77%), озвучено 60с (38%), сцены S8,S9",
            "  S8 [25:00-26:00] (60с) Прорыв случился.",
            "  S9 [30:00-31:00] (60с) БЕЗМОЛВНЫЙ КУЛЬТОВЫЙ ФИНАЛ",
            "РЕЗЕРВ (сцены, не вошедшие в монтаж):",
            "  АКТ II: R1 [16:40-17:40] (60с) Резервный кандидат А",
            "  АКТ II: R2 [35:00-36:00] (60с) Резервный кандидат Б",
            "  АКТ II: R3 [14:40-15:40] (60с) Пересекающийся резерв",
            "  АКТ II: R4 [16:25-18:05] (100с) " + String(repeating: "р", count: 60) + "…"
        ].joined(separator: "\n")
        #expect(outline.text == expected)

        // B2/H7: критик обязан ВИДЕТЬ, что акт уже собран ниже пола, и что молчаливый футаж
        // не кормит бюджет: акт IV — 120с кадра (77% бюджета) против 60с озвучки (38%)
        #expect(outline.text.contains(
            "АКТ IV «Катарсис» — бюджет 156с, собрано 120с (77%), озвучено 60с (38%), сцены S8,S9"))

        #expect(outline.scenes.count == 9)
        #expect(outline.scenes[0] == EssayOutlineModel.SceneRef(
            id: "S1", actIndex: 0, segmentIndex: 0, isTerminalClip: false))
        #expect(outline.scenes[3] == EssayOutlineModel.SceneRef(
            id: "S4", actIndex: 1, segmentIndex: 1, isTerminalClip: false))
        #expect(outline.scenes[8] == EssayOutlineModel.SceneRef(
            id: "S9", actIndex: 3, segmentIndex: 1, isTerminalClip: true))

        #expect(outline.reserve.count == 4)
        #expect(outline.reserve[0].id == "R1")
        #expect(outline.reserve[0].actIndex == 1)
        #expect(outline.reserve[0].candidate.id == 21)
        #expect(outline.reserve[3].id == "R4")
        #expect(outline.reserve[3].candidate.id == 24)
    }

    @Test("buildOutline: детерминизм — повторная сборка байт-в-байт")
    func buildOutlineIsDeterministic() {
        let first = EssayOutlineReviewService.buildOutline(
            arc: makeArc(), report: makeReport(), transcript: makeTranscript())
        let second = EssayOutlineReviewService.buildOutline(
            arc: makeArc(), report: makeReport(), transcript: makeTranscript())
        #expect(first == second)
    }

    @Test("buildOutline: резерва ≤ 5 на акт по скору desc; пустой срез → «(без диалогов)»")
    func buildOutlineCapsReservePerAct() {
        var reserve: [SceneCandidate] = []
        for index in 1...7 {
            reserve.append(candidate(index, Double(index) * 100, Double(index) * 100 + 50,
                                    score: Double(index) * 10, preview: "Резерв \(index)"))
        }
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер", concept: concept,
            acts: [LongformAct(type: .hook, title: "Хук", dramaticBeat: "Старт",
                               segments: [seg(0, 60)])],
            summary: "Саммари")
        let report = EssayCompositionReport(
            actOutcomes: [ActCompositionOutcome(actType: .hook, segments: [seg(0, 60)],
                                                tagline: nil, source: .llm,
                                                droppedInvalidIDs: 0, filledPercent: 1.0)],
            actWindows: [0.0...100.0],
            usedBeatMap: false,
            actBudgets: [93.6],
            reserveByAct: [reserve, [], [], []],
            terminalClips: [])
        let outline = EssayOutlineReviewService.buildOutline(
            arc: arc, report: report, transcript: Transcript(segments: [], language: nil))

        #expect(outline.reserve.count == 5)
        #expect(outline.reserve.map { $0.candidate.id } == [7, 6, 5, 4, 3])
        #expect(outline.text.contains("  S1 [00:00-01:00] (60с) (без диалогов)"))
        #expect(outline.text.contains("  АКТ I: R1 [11:40-12:30] (50с) Резерв 7"))
        #expect(!outline.text.contains("Резерв 1"))
        #expect(!outline.text.contains("Резерв 2"))
    }

    @Test("buildOutline: HH:MM:SS при конце ≥ 3600с; шапка — по общей длительности")
    func buildOutlineUsesHoursWhenLong() {
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер", concept: concept,
            acts: [LongformAct(type: .hook, title: "Хук", dramaticBeat: "Старт",
                               segments: [seg(3700, 3800)])],
            summary: "Саммари")
        let report = EssayCompositionReport(
            actOutcomes: [ActCompositionOutcome(actType: .hook, segments: [seg(3700, 3800)],
                                                tagline: nil, source: .llm,
                                                droppedInvalidIDs: 0, filledPercent: 1.0)],
            actWindows: [3600.0...3900.0],
            usedBeatMap: false,
            actBudgets: [93.6],
            reserveByAct: [[], [], [], []],
            terminalClips: [])
        let transcript = Transcript(
            segments: [TranscriptSegment(start: 3700, end: 3800, text: "Часовой формат.")],
            language: nil)
        let outline = EssayOutlineReviewService.buildOutline(
            arc: arc, report: report, transcript: transcript)
        #expect(outline.text.contains("общая длительность 01:40."))
        #expect(outline.text.contains("  S1 [01:01:40-01:03:20] (100с) Часовой формат."))
    }

    // MARK: - parseReview

    @Test("parseReview: все три формы правок, act 1-based → 0-based, id в верхний регистр")
    func parseReviewFullForm() {
        let json = """
        {"reasoning": "Тема держится, финал слабый.", "rating": 6, "fixes": [
            {"action": "drop", "scene": "S4"},
            {"action": "reorder", "act": 2, "scenes": ["S5", "S3", "S4"]},
            {"action": "swap", "sceneID": "s9", "candidateID": "r1"}
        ]}
        """
        let result = EssayOutlineReviewService.parseReview(from: json)
        #expect(result != nil)
        #expect(abs((result?.rating ?? -1) - 6.0) < 0.001)
        #expect(result?.reasoning == "Тема держится, финал слабый.")
        #expect(result?.fixes.count == 3)
        #expect(result?.fixes[0].action == .drop)
        #expect(result?.fixes[0].sceneID == "S4")
        #expect(result?.fixes[1].action == .reorder)
        #expect(result?.fixes[1].actIndex == 1)
        #expect(result?.fixes[1].orderedSceneIDs == ["S5", "S3", "S4"])
        #expect(result?.fixes[2].action == .swap)
        #expect(result?.fixes[2].sceneID == "S9")
        #expect(result?.fixes[2].candidateID == "R1")
    }

    @Test("parseReview: rating клэмпится 0-10, числа-строки разбираются снисходительно")
    func parseReviewClampsRating() {
        let high = EssayOutlineReviewService.parseReview(from: #"{"rating": 12, "fixes": []}"#)
        #expect(abs((high?.rating ?? -1) - 10.0) < 0.001)
        let low = EssayOutlineReviewService.parseReview(from: #"{"rating": -3, "fixes": []}"#)
        #expect(abs((low?.rating ?? -1) - 0.0) < 0.001)
        let lenient = EssayOutlineReviewService.parseReview(
            from: #"{"rating": "8,5", "reasoning": "ок"}"#)
        #expect(abs((lenient?.rating ?? -1) - 8.5) < 0.001)
    }

    @Test("parseReview: без rating / мусорный rating / не-JSON → nil")
    func parseReviewRejects() {
        #expect(EssayOutlineReviewService.parseReview(
            from: #"{"reasoning": "x", "fixes": []}"#) == nil)
        #expect(EssayOutlineReviewService.parseReview(
            from: #"{"rating": "высокая"}"#) == nil)
        #expect(EssayOutlineReviewService.parseReview(from: "никакого JSON тут нет") == nil)
    }

    @Test("parseReview: фенсы снимаются, null и неизвестные action пропускаются")
    func parseReviewSkipsUnknownFixes() {
        let fenced = """
        ```json
        {"rating": 5, "fixes": [null, {"action": "cut", "scene": "S1"}, {"action": "DROP", "sceneID": "s4"}]}
        ```
        """
        let result = EssayOutlineReviewService.parseReview(from: fenced)
        #expect(abs((result?.rating ?? -1) - 5.0) < 0.001)
        #expect(result?.fixes.count == 1)
        #expect(result?.fixes[0].action == .drop)
        #expect(result?.fixes[0].sceneID == "S4")
    }

    // MARK: - applyFixes (§3)

    @Test("applyFixes: drop удаляет сцену, остальные акты и метаданные арки не трогаются")
    func applyFixesDropsScene() {
        let arc = makeArc()
        // D16: дроп обязан оставить акт в ≥80% бюджета; при канонических 257.4с акта II
        // (180с футажа) дроп — это 47% бюджета, поэтому фикстура получает честные сытные бюджеты
        let updated = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4")], to: arc, outline: makeOutline(),
            actBudgets: [120, 140, 120, 120])
        #expect(updated != nil)
        #expect(updated?.acts[1].segments == [seg(500, 560), seg(900, 960)])
        #expect(updated?.acts[0].segments == arc.acts[0].segments)
        #expect(updated?.acts[2].segments == arc.acts[2].segments)
        #expect(updated?.acts[3].segments == arc.acts[3].segments)
        #expect(updated?.id == arc.id)
        #expect(updated?.summary == arc.summary)
        #expect(updated?.cultMoments.count == 1)
        #expect(updated?.acts[1].title == "Падение")
    }

    @Test("applyFixes: повторный drop, опустошение акта и неизвестный id отклоняются")
    func applyFixesRejectsBadDrops() {
        let repeated = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4"), fix(.drop, scene: "S4")],
            to: makeArc(), outline: makeOutline(), actBudgets: [120, 140, 120, 120])
        #expect(repeated?.acts[1].segments == [seg(500, 560), seg(900, 960)])

        // акт III: 120с футажа при бюджете 70с — один drop оставляет 60с ≥ 80% (56с),
        // второй блокируется правилом «акт не может остаться без сцен»
        let emptying = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S6"), fix(.drop, scene: "S7")],
            to: makeArc(), outline: makeOutline(), actBudgets: [120, 140, 70, 120])
        #expect(emptying?.acts[2].segments == [seg(1300, 1360)])

        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S99")], to: makeArc(), outline: makeOutline(),
            actBudgets: [120, 140, 70, 120]) == nil)
    }

    @Test("applyFixes: drop не оставляет акт ниже 80% его бюджета (D16)")
    func testDropRespectsBudgetFloor() {
        // акт II = 180с футажа при каноническом бюджете 257.4с: после дропа 120с = 47% бюджета
        let starved = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4")], to: makeArc(), outline: makeOutline(),
            actBudgets: [93.6, 257.4, 273.0, 156.0])
        #expect(starved == nil)
        // тот же drop при сытном бюджете 140с: 120с = 86% ≥ пола 80% — применён
        let fed = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4")], to: makeArc(), outline: makeOutline(),
            actBudgets: [120, 140, 120, 120])
        #expect(fed?.acts[1].segments == [seg(500, 560), seg(900, 960)])
        // граница пола 80%: бюджет 149с → пол 119.2с ≤ остатка 120с (применён),
        // бюджет 151с → пол 120.8с > остатка (отклонён)
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4")], to: makeArc(), outline: makeOutline(),
            actBudgets: [149, 149, 149, 149])?.acts[1].segments
            == [seg(500, 560), seg(900, 960)])
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S4")], to: makeArc(), outline: makeOutline(),
            actBudgets: [151, 151, 151, 151]) == nil)
    }

    @Test("applyFixes: drop не сжимает эссе ниже 85% исходного хронометража (D16)")
    func testDropRespectsEssayFloor() {
        // эссе 12 сцен по 60с = 720с, пол 85% = 612с. Каждый акт-двойка сытный
        // (240с футажа после дропа ≥ 80% от бюджета 290с) — связывает именно пол эссе
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер", concept: concept,
            acts: [
                LongformAct(
                    type: .hook, title: "Хук", dramaticBeat: "Старт",
                    segments: (0..<5).map { seg(100.0 + Double($0) * 200, 160.0 + Double($0) * 200) }),
                LongformAct(
                    type: .downfall, title: "Падение", dramaticBeat: "Провал",
                    segments: (0..<5).map { seg(1100.0 + Double($0) * 200, 1160.0 + Double($0) * 200) }),
                LongformAct(type: .struggle, title: "Борьба", dramaticBeat: "Отпуск",
                            segments: [seg(2100, 2160)]),
                LongformAct(type: .catharsis, title: "Катарсис", dramaticBeat: "Прорыв",
                            segments: [seg(2300, 2360)])
            ],
            summary: "Саммари")
        let budgets: [Double] = [290, 290, 60, 60]
        var refs: [EssayOutlineModel.SceneRef] = []
        for (actIndex, act) in arc.acts.enumerated() {
            for segmentIndex in act.segments.indices {
                refs.append(EssayOutlineModel.SceneRef(
                    id: "S\(refs.count + 1)", actIndex: actIndex, segmentIndex: segmentIndex,
                    isTerminalClip: false))
            }
        }
        let outline = EssayOutlineModel(text: "заглушка", scenes: refs, reserve: [])
        let actIWithoutFirst = (1..<5).map { seg(100.0 + Double($0) * 200, 160.0 + Double($0) * 200) }
        // первый drop: акт I 300→240с (83% бюджета), эссе 720→660с (92%) — применён
        let one = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S1")], to: arc, outline: outline, actBudgets: budgets)
        #expect(one?.acts[0].segments == actIWithoutFirst)
        // второй drop из другого акта: акт II остался бы в 83% бюджета, но эссе упало бы
        // до 600с = 83% < 85% — правка отклоняется
        let two = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S1"), fix(.drop, scene: "S6")],
            to: arc, outline: outline, actBudgets: budgets)
        #expect(two?.acts[0].segments == actIWithoutFirst)
        #expect(two?.acts[1].segments == arc.acts[1].segments)
    }

    @Test("applyFixes: reorder принимает только хронологичный ряд, перемотку отклоняет числом")
    func applyFixesReordersAct() {
        // акт II = S3 500с, S4 700с, S5 900с. Обратный ряд — это перемотка эфира: правка
        // отклоняется на входе (F3), а не применяется и потом не режет материал огибающей.
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 1, scenes: ["S5", "S3", "S4"])],
            to: makeArc(), outline: makeOutline()) == nil)
        // хронологичный ряд применяется и остаётся рядом именно этой перестановки: акт III
        // (S6 1100с, S7 1300с) в обратном порядке — перемотка, в прямом — тот же монтаж.
        let chronological = EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 2, scenes: ["S6", "S7"])],
            to: makeArc(), outline: makeOutline())
        #expect(chronological?.acts[2].segments == [seg(1100, 1160), seg(1300, 1360)])
    }

    @Test("applyFixes: безмолвный терминал остаётся последним, даже если LLM поставил его первым")
    func applyFixesKeepsTerminalsLast() {
        let updated = EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 3, scenes: ["S9", "S8"])],
            to: makeArc(), outline: makeOutline())
        #expect(updated != nil)
        #expect(updated?.acts[3].segments == [seg(1500, 1560), seg(1800, 1860)])
    }

    @Test("applyFixes: не-перестановки, чужие акты, дубли и выход за границы отклоняются")
    func applyFixesRejectsBadReorders() {
        let arc = makeArc()
        let outline = makeOutline()
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 1, scenes: ["S3", "S4"])], to: arc, outline: outline) == nil)
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 0, scenes: ["S3", "S4", "S5"])], to: arc, outline: outline) == nil)
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 1, scenes: ["S3", "S3", "S5"])], to: arc, outline: outline) == nil)
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 9, scenes: ["S3", "S4", "S5"])], to: arc, outline: outline) == nil)
    }

    @Test("applyFixes: swap заменяет сцену резервом того же акта в рамках бюджета")
    func applyFixesSwapsScene() {
        let updated = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R1")],
            to: makeArc(), outline: makeOutline(),
            actBudgets: [120, 180, 120, 120])
        #expect(updated?.acts[1].segments == [seg(500, 560), seg(900, 960), seg(1000, 1060)])
    }

    @Test("applyFixes: swap отклоняется — чужой акт, пересечение 25с, перебор 110%; недобор клампится (B2)")
    func applyFixesRejectsBadSwaps() {
        let arc = makeArc()
        let outline = makeOutline()
        let budgets: [Double] = [120, 180, 120, 120]
        // R1 лежит в акте II — нельзя втащить в акт I
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S1", candidate: "R1")], to: arc, outline: outline,
            actBudgets: budgets) == nil)
        // R3 (880-940) пересекается с S5 (900-960) с буфером 25с
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R3")], to: arc, outline: outline,
            actBudgets: budgets) == nil)
        // B2/H7: раньше этот свап отклонялся «недобрами» (180с акта против 80% от канонических
        // 257.4с = 205.9с) — ровно та арифметика, из-за которой прогон 2026-10-18 применил 0
        // из 3 правок. Пол свапа клампится фактическим хронометражем акта, поэтому равная
        // замена (60с ↔ 60с) теперь применима: критик получил обещанную замену недопустимому drop
        let clampedFloor = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R1")], to: arc, outline: outline)
        #expect(clampedFloor?.acts[1].segments == [seg(500, 560), seg(900, 960), seg(1000, 1060)])
        // но ПОТОЛОК остаётся жёстким от бюджета акта: тот же R4 (100с) раздувает акт II до
        // 220с при бюджете 180с (потолок 198с) — отказ. Клампится только пол, не потолок.
        let inflated = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R4")], to: arc, outline: outline,
            actBudgets: budgets)
        #expect(inflated == nil)
    }

    @Test("applyFixes: свап в акте IV сверяется с бюджетом сцен, безмолвный терминал не считается")
    func applyFixesSwapInActIVExcludesTerminal() {
        // Акт IV: S8 = 60с сцена + S9 = 60с безмолвный терминал. Бюджет акта урезан
        // под терминал, поэтому тотал сравнивается только по не-терминальным слотам.
        let arc = makeArc()
        let base = makeReport()
        let report = EssayCompositionReport(
            actOutcomes: base.actOutcomes,
            actWindows: base.actWindows,
            usedBeatMap: true,
            actBudgets: [93.6, 257.4, 273.0, 75.0],
            reserveByAct: [[], [], [],
                           [candidate(31, 1650, 1715, score: 55, preview: "Финальная реплика"),
                            candidate(32, 2100, 2350, score: 45, preview: "Длинный резерв")]],
            terminalClips: [seg(1800, 1860)])
        let outline = EssayOutlineReviewService.buildOutline(
            arc: arc, report: report, transcript: makeTranscript())

        // 65с сцен = 87% бюджета 75с — свап применён. С терминалом тотал был бы
        // 125с = 167% и правка отклонялась бы как выход за 80–110%.
        let swapped = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S8", candidate: "R1")], to: arc, outline: outline,
            actBudgets: report.actBudgets)
        #expect(swapped?.acts[3].segments == [seg(1650, 1715), seg(1800, 1860)])

        // R2 (250с) — уже genuine-переполнение бюджета сцен: 250 > 1.1 × 75
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S8", candidate: "R2")], to: arc, outline: outline,
            actBudgets: report.actBudgets) == nil)

        // Безмолвный финал S9 неприкосновенен для обеих механических правок
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S9", candidate: "R1")], to: arc, outline: outline,
            actBudgets: report.actBudgets) == nil)
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S9")], to: arc, outline: outline,
            actBudgets: report.actBudgets) == nil)
    }

    @Test("applyFixes: резерв тратится один раз; заменённая свапом сцена больше не адресуется")
    func applyFixesSwapSemantics() {
        let arc = makeArc()
        let outline = makeOutline()
        let budgets: [Double] = [120, 180, 120, 120]

        let reused = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R1"),
             fix(.swap, scene: "S3", candidate: "R1")],
            to: arc, outline: outline, actBudgets: budgets)
        #expect(reused?.acts[1].segments == [seg(500, 560), seg(900, 960), seg(1000, 1060)])

        let readdressed = EssayOutlineReviewService.applyFixes(
            [fix(.swap, scene: "S4", candidate: "R1"),
             fix(.drop, scene: "S4")],
            to: arc, outline: outline, actBudgets: budgets)
        #expect(readdressed?.acts[1].segments == [seg(500, 560), seg(900, 960), seg(1000, 1060)])
    }

    @Test("applyFixes: правки резолвятся против ИСХОДНОЙ нумерации аутлайна")
    func applyFixesResolvesAgainstOriginalNumbering() {
        // Акт II намеренно хранит слоты НЕ по хронометражу ([700, 500, 900]), чтобы
        // перестановка была легальной и ПРИ ЭТОМ сдвигала позиции: S3=700, S4=500, S5=900,
        // а ряд ["S4","S3","S5"] ⇒ [500,700,900] — хронологичен, значит принят.
        // Дальнейший drop «S4» обязан снять ИСХОДНЫЙ S4 (500–560), а не слот, ставший
        // четвёртым в новой нумерации (700–760): иначе вторая правка бьёт не по тому клипу.
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер",
            concept: concept,
            acts: [
                LongformAct(type: .hook, title: "Хук", dramaticBeat: "Старт",
                            tagline: "Завязка на месте",
                            segments: [seg(100, 160), seg(300, 360)]),
                LongformAct(type: .downfall, title: "Падение", dramaticBeat: "Провал",
                            segments: [seg(700, 760), seg(500, 560), seg(900, 960)]),
                LongformAct(type: .struggle, title: "Борьба", dramaticBeat: "Отпуск",
                            segments: [seg(1100, 1160), seg(1300, 1360)]),
                LongformAct(type: .catharsis, title: "Катарсис", dramaticBeat: "Прорыв",
                            segments: [seg(1500, 1560), seg(1800, 1860)])
            ],
            summary: "Саммари",
            mood: "dramatic",
            cultMoments: [moment(510, 530, fragment: "правила игры")])
        let outline = EssayOutlineReviewService.buildOutline(
            arc: arc, report: makeReport(), transcript: makeTranscript())
        #expect(outline.text.contains("  S3 [11:40-12:40] (60с) Середина падения."))
        #expect(outline.text.contains("  S4 [08:20-09:20] (60с) Начало падения героя."))

        let updated = EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 1, scenes: ["S4", "S3", "S5"]),
             fix(.drop, scene: "S4")],
            to: arc, outline: outline, actBudgets: [120, 120, 120, 120])
        #expect(updated?.acts[1].segments == [seg(700, 760), seg(900, 960)])
    }

    @Test("applyFixes: не больше 5 применённых правок за раунд")
    func applyFixesCapsAtFive() {
        // D16: пять шестидесятисекундных дропов съели бы 62% эссе — первые пять сцен
        // фикстуры укорочены до 1с, чтобы потолок правок (5) остался единственным ограничителем
        let acts = [LongformAct(
            type: .hook, title: "Хук", dramaticBeat: "Старт",
            segments: (0..<8).map { seg(Double($0) * 100, Double($0) * 100 + ($0 < 5 ? 1 : 60)) })]
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер", concept: concept, acts: acts, summary: "Саммари")
        let outline = EssayOutlineModel(
            text: "заглушка",
            scenes: (0..<8).map {
                EssayOutlineModel.SceneRef(
                    id: "S\($0 + 1)", actIndex: 0, segmentIndex: $0, isTerminalClip: false)
            },
            reserve: [])
        let fixes = (1...6).map { fix(.drop, scene: "S\($0)") }
        let updated = EssayOutlineReviewService.applyFixes(fixes, to: arc, outline: outline)
        #expect(updated != nil)
        #expect(updated?.acts[0].segments == [seg(500, 560), seg(600, 660), seg(700, 760)])
    }

    @Test("applyFixes: пустой список правок → nil")
    func applyFixesEmptyReturnsNil() {
        #expect(EssayOutlineReviewService.applyFixes(
            [], to: makeArc(), outline: makeOutline()) == nil)
    }

    // MARK: - B2/H7: арифметика по озвучке, достижимые пороги, итог ревью

    @Test("measuredDuration (B2): с транскриптом — озвученные секунды, без него — сырой таймкод")
    func measuredDurationUsesVoicedSeconds() {
        let transcript = makeTranscript()
        let actIV = [seg(1500, 1560), seg(1800, 1860)]
        // S8 целиком покрыт репликой, S9 — безмолвный финал: 120с кадра против 60с озвучки
        #expect(abs(EssayOutlineReviewService.measuredDuration(of: actIV, transcript: nil) - 120.0) < 0.01)
        #expect(abs(EssayOutlineReviewService.measuredDuration(of: actIV, transcript: transcript) - 60.0) < 0.01)
        // клип, покрытый репликой наполовину, считает ровно половину
        #expect(abs(EssayOutlineReviewService.measuredDuration(
            of: [seg(1470, 1530)], transcript: transcript) - 30.0) < 0.01)
        #expect(EssayOutlineReviewService.measuredDuration(of: [], transcript: transcript) == 0)
        #expect(EssayOutlineReviewService.measuredDuration(of: [], transcript: nil) == 0)
    }

    @Test("applyFixes (B2/H7): дроп молчаливого футажа из голодного акта стал применим")
    func dropFloorIsClampedAndCountsVoiced() {
        // акт IV прогона 2026-10-18 стоял на 20% бюджета, и «80% бюджета» делал каждую правку
        // арифметически недостижимой: 3 предложено, 0 применено. Здесь 25с речи + 10с тишины
        let arc = LongformNarrativeArc(
            movieTitle: "Револьвер", concept: concept,
            acts: [
                LongformAct(type: .hook, title: "Хук", dramaticBeat: "Старт",
                            segments: [seg(100, 160)]),
                LongformAct(type: .downfall, title: "Падение", dramaticBeat: "Провал",
                            segments: [seg(500, 560), seg(700, 760), seg(900, 960)]),
                LongformAct(type: .struggle, title: "Борьба", dramaticBeat: "Отпуск",
                            segments: [seg(1100, 1160)]),
                LongformAct(type: .catharsis, title: "Катарсис", dramaticBeat: "Прорыв",
                            segments: [seg(1500, 1525), seg(1800, 1810)])
            ],
            summary: "Саммари")
        let budgets: [Double] = [93.6, 257.4, 273.0, 156.0]
        let base = makeReport()
        let report = EssayCompositionReport(
            actOutcomes: base.actOutcomes, actWindows: base.actWindows, usedBeatMap: true,
            actBudgets: budgets, reserveByAct: [[], [], [], []], terminalClips: [])
        let outline = EssayOutlineReviewService.buildOutline(
            arc: arc, report: report, transcript: makeTranscript())
        // критик видит дефицит глазами, а не догадывается: 35с кадра (22%) против 25с озвучки (16%)
        #expect(outline.text.contains(
            "АКТ IV «Катарсис» — бюджет 156с, собрано 35с (22%), озвучено 25с (16%), сцены S6,S7"))

        // пол = min(156, 25 озвученных) × 0.8 = 20с, остаток после дропа тишины = 25с → применён.
        // Без клампа (0.8 × 156 = 124.8с) эта правка была бы невозможна в точности как в прогоне
        let dropped = EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S7")], to: arc, outline: outline,
            actBudgets: budgets, transcript: makeTranscript())
        #expect(dropped?.acts[3].segments == [seg(1500, 1525)])
        // тот же drop без транскрипта меряется сырым таймкодом: 35с → пол 28с, остаток 25с ниже
        // пола — молчание по-прежнему держит бюджет, и правка отклоняется
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S7")], to: arc, outline: outline, actBudgets: budgets) == nil)
        // речевую сцену голодный акт не отдаёт: остаток 0с < пола 20с
        #expect(EssayOutlineReviewService.applyFixes(
            [fix(.drop, scene: "S6")], to: arc, outline: outline,
            actBudgets: budgets, transcript: makeTranscript()) == nil)
    }

    @Test("H7: живой текст отказа drop воспроизводится байт-в-байт (прогон 2026-10-18)")
    func dropRejectionReasonReproducesLiveString() {
        #expect(EssayOutlineReviewService.dropRejectionReason(
            actIndex: 3, actPercent: 20.0, essayPercent: 84.0)
            == "drop выводит акт ниже 80% бюджета или эссе ниже 85% — акт IV: 20%, эссе: 84%")
        // проценты округляются, акт нумеруется римской цифрой
        #expect(EssayOutlineReviewService.dropRejectionReason(
            actIndex: 0, actPercent: 79.6, essayPercent: 84.9)
            == "drop выводит акт ниже 80% бюджета или эссе ниже 85% — акт I: 80%, эссе: 85%")
        #expect(EssayOutlineReviewService.dropRejectionReason(
            actIndex: 1, actPercent: 47.0, essayPercent: 83.0).contains("акт II: 47%"))
    }

    @Test("H7: итоговая строка ревью печатает рейтинг, число правок и применение (в т.ч. нуль)")
    func reviewSummaryNoticeCarriesAllThreeNumbers() {
        #expect(EssayOutlineReviewService.reviewSummaryNotice(rating: 6.0, proposed: 3, applied: 0)
                == "ревью: рейтинг 6.0, правок 3, применено 0")
        #expect(EssayOutlineReviewService.reviewSummaryNotice(rating: 8.5, proposed: 1, applied: 1)
                == "ревью: рейтинг 8.5, правок 1, применено 1")
        // легаси-вызов без рейтинга не печатает выдуманное число, но правки видеть обязан
        #expect(EssayOutlineReviewService.reviewSummaryNotice(rating: nil, proposed: 2, applied: 2)
                == "ревью: рейтинг не передан, правок 2, применено 2")
    }

    @Test("applyFixes (B2): интро-тезис и интро-реплика переживают правки ревью")
    func applyFixesPreservesIntroThesis() {
        var arc = makeArc()
        arc.introThesis = "Эго проигрывает не в игре, а в самом себе"
        arc.introQuote = "Здесь нет правил, есть только игра и эго."
        let updated = EssayOutlineReviewService.applyFixes(
            [fix(.reorder, act: 1, scenes: ["S5", "S3", "S4"]), fix(.drop, scene: "S4")],
            to: arc, outline: makeOutline(), actBudgets: [120, 140, 120, 120])
        #expect(updated != nil)
        #expect(updated?.introThesis == arc.introThesis)
        #expect(updated?.introQuote == arc.introQuote)
        #expect(updated?.wordlessSpans == arc.wordlessSpans)
        // F3: нехронологичный reorder («S5,S3,S4» = перемотка 900с → 500с) отклонён, поэтому
        // от правок остался только drop S4 — ряд актa II остаётся хронологичным.
        #expect(updated?.acts[1].segments == [seg(500, 560), seg(900, 960)])
    }

    // MARK: - Промпты ревью

    @Test("промпты ревью: критерии, формы правок, лимит 5, подстановка аутлайна")
    func reviewPromptsContent() {
        let system = EssayOutlineReviewService.reviewSystemPrompt(concept: concept)
        #expect(system.contains("Оцени rating от 0 до 10"))
        #expect(system.contains("Не более 5 правок"))
        #expect(system.contains("«Эго»"))
        #expect(system.contains(#"{"action": "drop", "scene": "S12"}"#))
        #expect(system.contains(#"{"action": "reorder", "act": 2, "scenes": ["S7", "S5", "S9"]}"#))
        #expect(system.contains(#"{"action": "swap", "scene": "S11", "candidate": "R3"}"#))
        #expect(system.contains("«БЕЗМОЛВНЫЙ КУЛЬТОВЫЙ ФИНАЛ» не убирай и не заменяй"))
        // B2/H7: критик обязан знать, что в шапке напечатаны бюджет/озвучка с процентами, и что
        // в уже голодном акте drop неприменим арифметически — вместо него нужен swap
        #expect(system.contains("бюджет и фактические «собрано/озвучено» с процентами"))
        #expect(system.contains("если акт УЖЕ собран ниже 80%"))
        #expect(system.contains("вместо него предлагай swap с кандидатом РЕЗЕРВА того же акта"))

        let user = EssayOutlineReviewService.reviewUserPrompt(outlineText: "АУТЛАЙН ЭССЕ")
        #expect(user.contains("АУТЛАЙН ЭССЕ"))
        #expect(user.contains("Оцени целостность эссе"))
    }
}
