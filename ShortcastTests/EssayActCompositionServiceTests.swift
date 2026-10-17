import Testing
import Foundation
@testable import Shortcast

@Suite("EssayActCompositionService: окна, меню, валидатор, парсер (§2b + §3)")
struct EssayActCompositionServiceTests {

    // MARK: - Хелперы

    private func beat(_ name: String, _ s: Double, _ e: Double) -> FilmBeat {
        FilmBeat(name: name, positionPercentStart: s, positionPercentEnd: e, oneLine: "Сцена")
    }

    private func candidate(_ id: Int, _ start: Double, _ end: Double,
                           score: Double = 50, cult: [Int] = [], isCult: Bool = false,
                           preview: String = "Текст сцены.") -> SceneCandidate {
        SceneCandidate(
            id: id,
            range: TimeSegment(start: start, end: end),
            duration: end - start,
            wordsPerSecond: 1.4,
            preview: preview,
            cultMomentIndexes: cult,
            score: score,
            isCultExpansion: isCult)
    }

    private func moment(_ start: Double, _ end: Double, fragment: String = "фрагмент",
                        relevance: String = "Момент усиливает тему.") -> CultMoment {
        CultMoment(
            quoteFragments: [fragment],
            rationale: "Почему культовый",
            thesisRelevance: relevance,
            matchedRange: TimeRange(start: start, end: end),
            matchScore: 0.9,
            positionHint: nil,
            positionPercent: nil,
            matchedByPosition: false)
    }

    // MARK: - actWindows

    @Test("4 бита: границы групп ± 10% фильма, акт 1 от нуля, акт 4 до конца + 10с")
    func fourBeatsExactWindows() {
        let beats = [
            beat("A", 0, 12), beat("B", 12, 45), beat("C", 45, 80), beat("D", 80, 100)
        ]
        let windows = EssayActCompositionService.actWindows(from: beats, totalMovieDuration: 1000, filmDuration: nil)
        #expect(windows != nil)
        let w = windows!
        #expect(w.count == 4)
        #expect(abs(w[0].lowerBound - 0.0) < 0.01)
        #expect(abs(w[0].upperBound - 220.0) < 0.01)
        #expect(abs(w[1].lowerBound - 20.0) < 0.01)
        #expect(abs(w[1].upperBound - 550.0) < 0.01)
        #expect(abs(w[2].lowerBound - 350.0) < 0.01)
        #expect(abs(w[2].upperBound - 900.0) < 0.01)
        #expect(abs(w[3].lowerBound - 700.0) < 0.01)
        #expect(abs(w[3].upperBound - 1010.0) < 0.01)
    }

    @Test("5 битов: лучший из C(4,3) раскладов по каноническим долям актов")
    func fiveBeatsPickBestSplit() {
        let beats = [
            beat("A", 0, 10), beat("B", 10, 30), beat("C", 30, 55), beat("D", 55, 80), beat("E", 80, 100)
        ]
        // лучший сплит (1,3,4): группы 10%/45%/25%/20%, счёт 0.24 — ближе всех к канону
        let windows = EssayActCompositionService.actWindows(from: beats, totalMovieDuration: 2000, filmDuration: 2000)
        let w = windows!
        #expect(w.count == 4)
        #expect(abs(w[0].upperBound - 400.0) < 0.01)
        #expect(abs(w[1].lowerBound - 0.0) < 0.01)
        #expect(abs(w[1].upperBound - 1300.0) < 0.01)
        #expect(abs(w[2].lowerBound - 900.0) < 0.01)
        #expect(abs(w[2].upperBound - 1800.0) < 0.01)
        #expect(abs(w[3].lowerBound - 1400.0) < 0.01)
        #expect(abs(w[3].upperBound - 2010.0) < 0.01)
    }

    @Test("6 битов: монотонные окна, акт 1 от нуля, акт 4 до конца")
    func sixBeatsSaneWindows() {
        let beats = [
            beat("A", 0, 5), beat("B", 5, 20), beat("C", 20, 40),
            beat("D", 40, 60), beat("E", 60, 85), beat("F", 85, 100)
        ]
        let w = EssayActCompositionService.actWindows(from: beats, totalMovieDuration: 6000, filmDuration: nil)!
        #expect(w.count == 4)
        #expect(w[0].lowerBound == 0.0)
        #expect(abs(w[3].upperBound - 6010.0) < 0.01)
        for index in 1..<4 {
            #expect(w[index].lowerBound >= w[index - 1].lowerBound - 0.01)
            #expect(w[index].upperBound >= w[index - 1].upperBound - 0.01)
        }
        let minWidths = [LongformActType.hook, .downfall, .struggle, .catharsis]
            .map { max(120.0, 780.0 * $0.targetDurationRatio * 1.5) }
        for index in 0..<4 {
            #expect(w[index].upperBound - w[index].lowerBound >= minWidths[index] - 0.01)
        }
    }

    @Test("кластер битов у старта: min-ширина расширения, монотонность")
    func clusteredBeatsEnforceMinWidth() {
        let beats = [beat("A", 0, 2), beat("B", 1, 3), beat("C", 2, 5), beat("D", 3, 8)]
        let w = EssayActCompositionService.actWindows(from: beats, totalMovieDuration: 1000, filmDuration: nil)!
        #expect(w[0].lowerBound == 0.0)
        #expect(abs(w[3].upperBound - 1010.0) < 0.01)
        #expect(w[0].upperBound - w[0].lowerBound >= 140.4 - 0.01)
        #expect(w[1].upperBound - w[1].lowerBound >= 386.1 - 0.01)
        #expect(w[2].upperBound - w[2].lowerBound >= 409.5 - 0.01)
        for index in 1..<4 {
            #expect(w[index].lowerBound >= w[index - 1].lowerBound - 0.01)
            #expect(w[index].upperBound >= w[index - 1].upperBound - 0.01)
        }
    }

    @Test("меньше 4 битов → nil (легаси-окна у вызывающего кода)")
    func degenerateBeatsReturnNil() {
        #expect(EssayActCompositionService.actWindows(from: [], totalMovieDuration: 1000, filmDuration: nil) == nil)
        #expect(EssayActCompositionService.actWindows(
            from: [beat("A", 0, 50), beat("B", 50, 100), beat("C", 10, 40)],
            totalMovieDuration: 1000, filmDuration: nil) == nil)
        #expect(EssayActCompositionService.actWindows(
            from: [beat("A", 0, 100)],
            totalMovieDuration: 1000, filmDuration: nil) == nil)
        #expect(EssayActCompositionService.actWindows(
            from: [beat("A", 0, 25), beat("B", 25, 50), beat("C", 50, 75), beat("D", 75, 100)],
            totalMovieDuration: 0, filmDuration: nil) == nil)
    }

    // MARK: - legacyActWindows (паритет с формулами директора)

    @Test("легаси-окна: полный фильм T=3000 — точные дроби директора")
    func legacyWindowsFullMovie() {
        let w = EssayActCompositionService.legacyActWindows(totalMovieDuration: 3000, isFullMovie: true)
        #expect(abs(w[0].lowerBound - 0.0) < 0.01)
        #expect(abs(w[0].upperBound - 1050.0) < 0.01)
        #expect(abs(w[1].lowerBound - 450.0) < 0.01)
        #expect(abs(w[1].upperBound - 1800.0) < 0.01)
        #expect(abs(w[2].lowerBound - 1500.0) < 0.01)
        #expect(abs(w[2].upperBound - 2460.0) < 0.01)
        #expect(abs(w[3].lowerBound - 2100.0) < 0.01)
        #expect(abs(w[3].upperBound - 3010.0) < 0.01)
    }

    @Test("легаси-окна: короткий фильм T=900 — варианты 0.25/0.20/0.50/0.50/0.80/0.75")
    func legacyWindowsShortMovie() {
        let w = EssayActCompositionService.legacyActWindows(totalMovieDuration: 900, isFullMovie: false)
        #expect(abs(w[0].upperBound - 225.0) < 0.01)
        #expect(abs(w[1].lowerBound - 180.0) < 0.01)
        #expect(abs(w[1].upperBound - 566.1) < 0.01)
        #expect(abs(w[2].lowerBound - 450.0) < 0.01)
        #expect(abs(w[2].upperBound - 859.5) < 0.01)
        #expect(abs(w[3].lowerBound - 675.0) < 0.01)
        #expect(abs(w[3].upperBound - 910.0) < 0.01)
    }

    // MARK: - serializeMenu

    @Test("меню: формат строк, сл/с, КУЛЬТ-маркеры и секция культ-моментов окна")
    func serializeMenuFormat() {
        let candidates = [
            candidate(1, 750, 835, score: 50, preview: "Слушай, правила здесь простые: сначала предлагающий…"),
            candidate(2, 902, 970, score: 40, cult: [0], isCult: true,
                      preview: "Ты думаешь, что контролируешь игру…")
        ]
        let moments = [
            moment(910, 930, fragment: "правила игры", relevance: "Правила игры — центральная метафора фильма"),
            moment(5000, 5050, fragment: "иллюзия контроля", relevance: "Иллюзия контроля рушится")
        ]
        let text = EssayActCompositionService.serializeMenu(
            candidates: candidates, cultMoments: moments, actType: .downfall, budget: 250)
        #expect(text.contains("КАНДИДАТЫ СЦЕН (выбирай ТОЛЬКО по id из этого списка):"))
        #expect(text.contains("[1] [12:30-13:55] (85с, 1.4 сл/с) Слушай, правила здесь простые: сначала предлагающий…"))
        #expect(text.contains("[2] [15:02-16:10] (68с, 1.4 сл/с) Ты думаешь, что контролируешь игру… КУЛЬТ K1"))
        #expect(text.contains("КУЛЬТОВЫЕ МОМЕНТЫ ОКНА:"))
        #expect(text.contains("K1 «правила игры» — Правила игры — центральная метафора фильма (в кандидате [2])"))
        #expect(text.contains("K2 «иллюзия контроля» — Иллюзия контроля рушится (кандидата в окне нет)"))
    }

    @Test("меню: таймкоды HH:MM:SS, когда конец фильма ≥ 3600с")
    func serializeMenuHours() {
        let candidates = [candidate(1, 750, 835), candidate(2, 4000, 4100)]
        let text = EssayActCompositionService.serializeMenu(
            candidates: candidates, cultMoments: [], actType: .hook, budget: 90)
        #expect(text.contains("[00:12:30-00:13:55]"))
        #expect(text.contains("[01:06:40-01:08:20]"))
        #expect(!text.contains("КУЛЬТОВЫЕ МОМЕНТЫ ОКНА:"))
    }

    @Test("меню: превью длиннее 200 символов обрезается с многоточием")
    func serializeMenuPreviewCap() {
        let long = String(repeating: "а", count: 250) + "КОНЕЦ"
        let text = EssayActCompositionService.serializeMenu(
            candidates: [candidate(1, 100, 200, preview: long)],
            cultMoments: [], actType: .struggle, budget: 200)
        #expect(text.contains("…"))
        #expect(!text.contains("КОНЕЦ"))
    }

    @Test("меню: потолок 6500 симв — вылетает низкоскоринговый не-культовый кандидат")
    func serializeMenuCharGuard() {
        var candidates: [SceneCandidate] = []
        for index in 1...40 {
            // паддинг id в маркере: иначе "id01" — подстрока выживающих "id14"..."id19"
            let preview = String(repeating: "с", count: 190) + String(format: " id%02d", index)
            candidates.append(candidate(index, Double(index) * 100, Double(index) * 100 + 80,
                                        score: Double(index), preview: preview))
        }
        let text = EssayActCompositionService.serializeMenu(
            candidates: candidates, cultMoments: [], actType: .downfall, budget: 250)
        #expect(text.count <= EssayActCompositionService.menuCharBudget)
        #expect(!text.contains("id01"))    // минимальный скор вылетел первым
        #expect(text.contains("id40"))     // максимальный остался
    }

    // MARK: - validate (§3)

    @Test("validate: неизвестные id и дубликаты считаются в dropped, живёт первое вхождение")
    func validateDropsUnknownAndDuplicates() {
        let candidates = [candidate(1, 100, 200), candidate(2, 300, 400), candidate(3, 500, 600)]
        let selection = ActCompositionSelection(orderedSceneIDs: [1, 99, 2, 2], cultMomentIDs: [], tagline: nil)
        // бюджет 250: докидка правила 5 не может добавить c3 (200+100 > 250) — проверяем чистый счёт dropped
        let result = EssayActCompositionService.validate(
            selection: selection, candidates: candidates, cultMoments: [],
            budget: 250, actType: .hook)
        #expect(result != nil)
        #expect(result?.dropped == 2)
        #expect(result?.segments == [TimeSegment(start: 100, end: 200), TimeSegment(start: 300, end: 400)])
        #expect(abs((result?.filledPercent ?? 0) - 0.8) < 0.001)
    }

    @Test("validate: пересечение с буфером 25с — живёт более ранний в порядке LLM")
    func validateOverlapDedupe() {
        let candidates = [candidate(1, 100, 200), candidate(2, 210, 300)]
        let selection = ActCompositionSelection(orderedSceneIDs: [1, 2], cultMomentIDs: [], tagline: nil)
        let result = EssayActCompositionService.validate(
            selection: selection, candidates: candidates, cultMoments: [],
            budget: 1000, actType: .downfall)
        #expect(result?.segments == [TimeSegment(start: 100, end: 200)])
        #expect(result?.dropped == 0)

        let far = [candidate(1, 100, 200), candidate(2, 400, 500)]
        let resultFar = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2], cultMomentIDs: [], tagline: nil),
            candidates: far, cultMoments: [], budget: 1000, actType: .downfall)
        #expect(resultFar?.segments.count == 2)
    }

    @Test("validate: переполнение > 100% — снос с конца порядка LLM")
    func validateOverfillDropsFromEnd() {
        let candidates = [candidate(1, 100, 160), candidate(2, 300, 360)]
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 100, actType: .struggle)
        #expect(result?.segments == [TimeSegment(start: 100, end: 160)])
        #expect(abs((result?.filledPercent ?? 0) - 0.6) < 0.001)

        // одиночная сцена больше бюджета — дропается тоже, валидация даёт nil
        let huge = [candidate(1, 100, 250)]
        #expect(EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [], tagline: nil),
            candidates: huge, cultMoments: [], budget: 100, actType: .struggle) == nil)
    }

    @Test("validate: недобор < 85% — докидка по score desc, пока не достигнут порог")
    func validateUnderfillTopUpByScore() {
        let candidates = [
            candidate(1, 100, 160, score: 50),      // выбрана LLM (60с)
            candidate(2, 900, 1000, score: 10),     // 100с — не влезет после вставки
            candidate(3, 700, 810, score: 55),      // 110с — вставится (итог 170 = 85%)
            candidate(4, 1200, 1400, score: 99)     // 200с — не влезет целиком
        ]
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 200, actType: .downfall)
        #expect(result?.segments ==
                [TimeSegment(start: 100, end: 160), TimeSegment(start: 700, end: 810)])
        #expect(abs((result?.filledPercent ?? 0) - 0.85) < 0.001)
    }

    @Test("validate: культ-флаг вставляет расширение хронологически, если влезает в бюджет")
    func validateCultInsertion() {
        let candidates = [
            candidate(1, 100, 160, score: 50),
            candidate(2, 400, 450, score: 60, cult: [0], isCult: true)
        ]
        let moments = [moment(410, 440)]
        let fits = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [1], tagline: nil),
            candidates: candidates, cultMoments: moments, budget: 200, actType: .downfall)
        #expect(fits?.segments ==
                [TimeSegment(start: 100, end: 160), TimeSegment(start: 400, end: 450)])

        // не влезает — флаг сбрасывается, сцена не вставляется
        let doesntFit = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [1], tagline: nil),
            candidates: candidates, cultMoments: moments, budget: 100, actType: .downfall)
        #expect(doesntFit?.segments == [TimeSegment(start: 100, end: 160)])
    }

    @Test("validate: финал акта 4 — завершённая мысль двигается в конец")
    func validateActFourFinaleReorder() {
        let candidates = [
            candidate(1, 100, 160, score: 50, preview: "Обрыв"),
            candidate(2, 600, 660, score: 80, preview: "Финал")
        ]
        let sceneTexts = [
            1: "Я так и не понял, куда всё это",
            2: "Я наконец понял смысл своей жизни."
        ]
        // порядок LLM: [2, 1] — последняя сцена не завершает мысль
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [2, 1], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .catharsis,
            sceneTexts: sceneTexts)
        #expect(result?.segments.last == TimeSegment(start: 600, end: 660))
        #expect(result?.segments.first == TimeSegment(start: 100, end: 160))
    }

    @Test("validate: пустой выбор и nil → nil; тэглайн обрезается до 60 символов")
    func validateEdgeCases() {
        let candidates = [candidate(1, 100, 200)]
        #expect(EssayActCompositionService.validate(
            selection: nil, candidates: candidates, cultMoments: [], budget: 1000, actType: .hook) == nil)
        #expect(EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook) == nil)
        let longTagline = String(repeating: "т", count: 80)
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [], tagline: longTagline),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook)
        #expect(result?.tagline?.count == 60)
    }

    // MARK: - parseSelection

    @Test("parseSelection: инт-иды, фенсы, толерантные строки и вложенная форма")
    func parseSelectionTolerantForms() {
        let strict = EssayActCompositionService.parseSelection(
            from: "{\"reasoning\": \"ок\", \"scenes\": [2, 1, 5], \"cultMoments\": [1], \"tagline\": \"Падение героя\"}")
        #expect(strict?.orderedSceneIDs == [2, 1, 5])
        #expect(strict?.cultMomentIDs == [1])
        #expect(strict?.tagline == "Падение героя")

        let fenced = EssayActCompositionService.parseSelection(
            from: "```json\n{\"scenes\": [2, \"3\", 5.0]}\n```")
        #expect(fenced?.orderedSceneIDs == [2, 3, 5])
        #expect(fenced?.cultMomentIDs == [])
        #expect(fenced?.tagline == nil)

        let nested = EssayActCompositionService.parseSelection(
            from: "{\"selection\": {\"scenes\": [4, 2], \"cultMoments\": [1], \"tagline\": \"x\"}}")
        #expect(nested?.orderedSceneIDs == [4, 2])

        let tagline = EssayActCompositionService.parseSelection(
            from: String(repeating: "{\"tagline\": \"\(String(repeating: "т", count: 80))\", \"scenes\": [1]}", count: 1))
        #expect(tagline?.tagline?.count == 60)
    }

    @Test("parseSelection: пустые/отсутствующие scenes и мусор → nil")
    func parseSelectionRejects() {
        #expect(EssayActCompositionService.parseSelection(from: "{\"scenes\": []}") == nil)
        #expect(EssayActCompositionService.parseSelection(from: "{\"cultMoments\": [1]}") == nil)
        #expect(EssayActCompositionService.parseSelection(from: "никакого JSON тут нет") == nil)
    }

    // MARK: - Промпт composeAct

    @Test("промпт composeAct: акт римскими, бюджет, анти-галлюцинационная строка")
    func composeActPromptContent() {
        let concept = ThematicConcept(
            word: "Эго", tagline: "Тег", philosophicalPremise: "Тезис",
            suggestedTitle: "Хук | «Револьвер»", accentColorHex: "#F5D020")
        let prompt = EssayActCompositionService.composeActSystemPrompt(
            actType: .downfall, actTitle: "Падение героя", actBeat: "Герой теряет контроль",
            movieTitle: "Револьвер", concept: concept, budget: 250,
            menuText: "КАНДИДАТЫ СЦЕН (выбирай ТОЛЬКО по id из этого списка):\n[1] …",
            windowContext: "срез окна")
        #expect(prompt.contains("АКТ II «Падение героя»"))
        #expect(prompt.contains("эссе «Эго» по фильму «Револьвер»"))
        #expect(prompt.contains("БЮДЖЕТ АКТА: ≈250с"))
        #expect(prompt.contains("85–100% бюджета (213–250с)"))
        #expect(prompt.contains("Не выдумывай id, таймкоды, имена"))
        #expect(prompt.contains("\"scenes\": [2, 1, 5]"))
    }
}
