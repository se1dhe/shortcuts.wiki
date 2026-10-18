import Testing
import Foundation
@testable import Shortcast

@Suite("EssayActCompositionService: окна, меню, валидатор, парсер (§2b + §3)")
struct EssayActCompositionServiceTests {

    // MARK: - Хелперы

    private func beat(_ name: String, _ s: Double, _ e: Double) -> FilmBeat {
        FilmBeat(name: name, positionPercentStart: s, positionPercentEnd: e, oneLine: "Сцена")
    }

    /// Кандидат меню: `coverage` — доля хронометража, покрытая речью. Дефолт 0.9 осознанный:
    /// настоящий кандидат всегда выше речевого пола (0.35), а тест молчаливых шотов обязан
    /// передавать значение явно, иначе проверка гейта превращается в проверку дефолта.
    private func candidate(_ id: Int, _ start: Double, _ end: Double,
                           score: Double = 50, cult: [Int] = [], isCult: Bool = false,
                           coverage: Double = 0.9,
                           preview: String = "Текст сцены.") -> SceneCandidate {
        SceneCandidate(
            id: id,
            range: TimeSegment(start: start, end: end),
            duration: end - start,
            wordsPerSecond: 1.4,
            speechCoverage: coverage,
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

    @Test("меню: формат строк, сл/с, доля речи, КУЛЬТ-маркеры и секция культ-моментов окна")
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
        #expect(text.contains("[1] [12:30-13:55] (85с, 1.4 сл/с, речь 90%) Слушай, правила здесь простые: сначала предлагающий…"))
        #expect(text.contains("[2] [15:02-16:10] (68с, 1.4 сл/с, речь 90%) Ты думаешь, что контролируешь игру… КУЛЬТ K1"))
        #expect(text.contains("КУЛЬТОВЫЕ МОМЕНТЫ ОКНА:"))
        #expect(text.contains("K1 «правила игры» — Правила игры — центральная метафора фильма (в кандидате [2])"))
        #expect(text.contains("K2 «иллюзия контроля» — Иллюзия контроля рушится (кандидата в окне нет)"))
    }

    @Test("меню: тишина видна модели — доля речи печатается числом (B1.6)")
    func serializeMenuShowsSpeechCoverage() {
        let silent = candidate(1, 100, 225, coverage: 0.02, preview: "(визуальный проход без реплик)")
        let text = EssayActCompositionService.serializeMenu(
            candidates: [silent], cultMoments: [], actType: .struggle, budget: 273)
        #expect(text.contains("(125с, 1.4 сл/с, речь 2%)"))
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

    @Test("validate: переполнение > 105% — снос с конца порядка LLM")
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

    @Test("validate: 100–105% бюджета легальны, > 105% сносится с конца (D8)")
    func validateOverfillUsesCeiling() {
        // дискретные футажи 60+45 = ровно 105% бюджета 100: переполнения нет, оба выживают
        let atCeiling = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2], cultMomentIDs: [], tagline: nil),
            candidates: [candidate(1, 100, 160), candidate(2, 300, 345)],
            cultMoments: [], budget: 100, actType: .struggle)
        #expect(atCeiling?.segments ==
                [TimeSegment(start: 100, end: 160), TimeSegment(start: 300, end: 345)])
        #expect(abs((atCeiling?.filledPercent ?? 0) - 1.05) < 0.001)

        // 125% — сносится последний в порядке LLM, а не все подряд
        let over = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2, 3], cultMomentIDs: [], tagline: nil),
            candidates: [candidate(1, 100, 160), candidate(2, 300, 345), candidate(3, 500, 520)],
            cultMoments: [], budget: 100, actType: .struggle)
        #expect(over?.segments ==
                [TimeSegment(start: 100, end: 160), TimeSegment(start: 300, end: 345)])
    }

    @Test("validate: переполнение не снимает единственного носителя запрошенного K-флага (D8)")
    func validateOverfillKeepsSoleCultCarrier() {
        let candidates = [
            candidate(1, 100, 160, score: 90),                          // незащищённый футаж
            candidate(2, 300, 380, score: 10, cult: [0], isCult: true)   // единственный носитель K1
        ]
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2], cultMomentIDs: [1], tagline: nil),
            candidates: candidates, cultMoments: [moment(310, 340)], budget: 100, actType: .downfall)
        // 140% бюджета: сносится [1], культ-якорь, который явно попросила модель, остаётся
        #expect(result?.segments == [TimeSegment(start: 300, end: 380)])
        #expect(abs((result?.filledPercent ?? 0) - 0.8) < 0.001)
    }

    @Test("validate: перелёт остаётся, когда снимать нечего, — единственный носитель K цел (D8)")
    func validateOverfillKeepsCarrierWhenNothingElseLeft() {
        let candidates = [candidate(1, 100, 200, cult: [0], isCult: true)]
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [1], tagline: nil),
            candidates: candidates, cultMoments: [moment(120, 150)], budget: 50, actType: .downfall)
        // 200% бюджета при потолке 105%: сносить нечего, поэтому культ-якорь, который
        // явно попросила модель, выживает — акт перекормлен, но не обездолен
        #expect(result?.segments == [TimeSegment(start: 100, end: 200)])
        #expect(abs((result?.filledPercent ?? 0) - 2.0) < 0.001)
    }

    @Test("overfillNotice: одна строка деградации с числами перелёта и потолка (D8)")
    func overfillNoticeCarriesItsNumbers() {
        // protected приходит из Set — сортировка id обязательна, иначе строка разъезжается
        let notice = EssayActCompositionService.overfillNotice(
            total: 200, budget: 100, protectedIDs: [7, 3])
        #expect(notice.contains("переполнение 200%"))
        #expect(notice.contains("при потолке 105%"))
        #expect(notice.contains("единственный носитель K [3,7] не снят"))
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

    @Test("validate: добор правила 5 не покупает тишину — кандидат под речевым полом не берётся")
    func validateTopUpRefusesSilentCandidates() {
        let candidates = [
            candidate(1, 100, 160, score: 50),                          // выбрана, 60с, речь 90%
            candidate(3, 700, 810, score: 55, coverage: 0.10)            // 110с, но 10% речи
        ]
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 200, actType: .downfall)
        // без гейда добор взял бы [3] и закрыл бюджет 85% — молчаливый шот в эссе тише,
        // чем честный недобор
        #expect(result?.segments == [TimeSegment(start: 100, end: 160)])
        #expect(abs((result?.filledPercent ?? 0) - 0.3) < 0.001)
    }

    // MARK: - Правило 10 (разброс) и правило 11 (тема)

    @Test("правило 10: разрыв > 240с снимает поздний клип, когда акт остаётся ≥ 85%")
    func dropScatteredScenesDropsAndKeepsByBudget() {
        let scenes = [
            candidate(1, 100, 160),     // 60с
            candidate(2, 500, 560),     // разрыв 340с > предела
            candidate(3, 700, 760)      // разрыв 140с — легален
        ]
        // бюджет 130: минимум 110.5с. Снятие [2] оставляет 120с ⇒ снятие легально;
        // после него [3] стоит через 540с от [1], но снятие [3] дало бы 60с ⇒ только лог.
        let result = EssayActCompositionService.dropScatteredScenes(scenes, budget: 130, actType: .struggle)
        #expect(result.kept.map(\.id) == [1, 3])
        #expect(result.dropped == 1)
        #expect(result.notices.count == 2)
        #expect(result.notices[0].contains("разрыв 340с > предела 240с"))
        #expect(result.notices[0].contains("кандидат [2] 500–560с снят"))
        #expect(result.notices[1].contains("разрыв 540с"))
        #expect(result.notices[1].contains("оставлен"))
    }

    @Test("правило 10: финал акта 4 не снимается, одиночный и пустой вход не трогаются")
    func dropScatteredScenesProtectsFinaleAndDegenerateInputs() {
        let withFinale = [candidate(1, 100, 160), candidate(2, 3000, 3060)]
        // акт IV: [2] — закреплённый финал правила 6, снимать его нельзя; тело = [[1]] без пар
        let protected = EssayActCompositionService.dropScatteredScenes(withFinale, budget: 130, actType: .catharsis)
        #expect(protected.kept.map(\.id) == [1, 2])
        #expect(protected.dropped == 0)
        #expect(protected.notices.isEmpty)

        // одиночный клип и пустой вход — правило не действует
        #expect(EssayActCompositionService.dropScatteredScenes([candidate(1, 100, 200)],
                                                               budget: 100,
                                                               actType: .hook).kept.count == 1)
        #expect(EssayActCompositionService.dropScatteredScenes([], budget: 100, actType: .hook).kept.isEmpty)
    }

    @Test("правило 11: лексема темы звучит в < 50% озвученных секунд — снимается самый короткий безтемный клип")
    func dropOffThemeScenesDropsLeastThematic() {
        let concept = ThematicConcept(
            word: "Молот", tagline: "Тег", philosophicalPremise: "Тезис",
            suggestedTitle: "Хук | «Револьвер»", accentColorHex: "#F5D020")
        let keywords = LongformNarrativeDirector.extractThematicKeywords(for: concept)
        let scenes = [
            candidate(1, 100, 200, preview: "молот"),
            candidate(2, 250, 350, preview: "дождь ветер"),
            candidate(3, 400, 460, preview: "туман туман"),
            candidate(4, 500, 540, preview: "дождь ветер туман")
        ]
        // Мера — ДОЛЯ ОЗВУЧЕННЫХ СЕКУНД, где лексема темы встречается ХОТЯ БЫ РАЗ: 100 из 300 ⇒ 33%
        // < порога 50%. Прежняя доля всех слов темы (52% против порога 60%) на живом фильме не
        // вычислялась ни для одного акта, поэтому правило не исполнялось вовсе.
        // Жертва — самый короткий клип без лексем темы [4] (40с): его снятие оставляет 260с при минимуме 255с.
        let result = EssayActCompositionService.dropOffThemeScenes(scenes, texts: [:], keywords: keywords,
                                                                   budget: 300, actType: .struggle)
        #expect(result.kept.map(\.id) == [1, 2, 3])
        #expect(result.dropped == 1)
        #expect(result.notices.count == 1)
        #expect(result.notices[0].contains("хотя бы раз в 33% озвученных секунд акта"))
        #expect(result.notices[0].contains("порог 50%"))
        #expect(result.notices[0].contains("[4] 500–540с"))

        // тот же акт при бюджете, где снимать нечего, — только одна notice без снятия
        let poor = EssayActCompositionService.dropOffThemeScenes(scenes, texts: [:], keywords: keywords,
                                                                 budget: 340, actType: .struggle)
        #expect(poor.dropped == 0)
        #expect(poor.kept.count == 4)
        #expect(poor.notices.count == 1)
        #expect(poor.notices[0].contains("оставлен"))
    }

    @Test("правило 11: молчание в знаменателе, пустые лексемы и акт без озвученных секунд не мерятся")
    func dropOffThemeScenesIgnoresUnmeasurableActs() {
        let keywords = ["молот"]
        // молчаливый акт: мерить тему нечем — это зона речевого гейта, не правила 11
        let silent = [candidate(1, 100, 200, coverage: 0.0, preview: "молот"),
                      candidate(2, 300, 400, coverage: 0.0, preview: "дождь")]
        #expect(EssayActCompositionService.dropOffThemeScenes(silent, texts: [:], keywords: keywords,
                                                              budget: 100, actType: .hook).notices.isEmpty)
        // без лексем темы правила нет (вызывающий код не передал концепт)
        let measured = [candidate(1, 100, 200, preview: "дождь"), candidate(2, 300, 400, preview: "ветер")]
        #expect(EssayActCompositionService.dropOffThemeScenes(measured, texts: [:], keywords: [],
                                                              budget: 100, actType: .hook).kept.count == 2)
        // стем бьёт по вхождению, а не по доле слов: «молот» ловит и «молоться», пустой текст — нет
        #expect(EssayActCompositionService.containsThemeLexeme(text: "молот и молот", keywords: keywords))
        #expect(EssayActCompositionService.containsThemeLexeme(text: "Молоться без слов", keywords: keywords))
        #expect(!EssayActCompositionService.containsThemeLexeme(text: "", keywords: keywords))
        #expect(!EssayActCompositionService.containsThemeLexeme(text: "дождь и ветер", keywords: keywords))
    }

    @Test("validate(theme:): правило 11 работает сквозь валидатор, без theme — молчит")
    func validateAppliesThemeRuleOnlyWithConcept() {
        let concept = ThematicConcept(
            word: "Молот", tagline: "Тег", philosophicalPremise: "Тезис",
            suggestedTitle: "Хук | «Револьвер»", accentColorHex: "#F5D020")
        // Лексема темы звучит только в [1]: 90 из 270 озвученных секунд = 33% < пола 50%,
        // поэтому снимается самый короткий безтемный клип [4]. Снятие засчитывается в
        // `droppedThemed`, а НЕ в `dropped`: несуществующих id здесь нет.
        let candidates = [
            candidate(1, 100, 200, preview: "молот"),
            candidate(2, 250, 350, preview: "дождь ветер"),
            candidate(3, 400, 460, preview: "дождь ветер туман"),
            candidate(4, 500, 540, preview: "туман")
        ]
        let selection = ActCompositionSelection(orderedSceneIDs: [1, 2, 3, 4], cultMomentIDs: [], tagline: nil)
        let withTheme = EssayActCompositionService.validate(
            selection: selection, candidates: candidates, cultMoments: [],
            budget: 300, actType: .struggle, theme: concept)
        #expect(withTheme?.segments.count == 3)
        #expect(withTheme?.dropped == 0)
        #expect(withTheme?.droppedThemed == 1)

        let withoutTheme = EssayActCompositionService.validate(
            selection: selection, candidates: candidates, cultMoments: [],
            budget: 300, actType: .struggle)
        #expect(withoutTheme?.segments.count == 4)
        #expect(withoutTheme?.dropped == 0)
        #expect(withoutTheme?.droppedThemed == 0)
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

    // MARK: - Хронология склейки внутри акта (правило 8, регресс прогона «Идентичность»)

    @Test("validate: акт III выдаёт сцены хронологически, а разорванный хвост снимает правило 10")
    func validateStruggleEmitsChronologicalSplice() {
        // 18 — сцена на 85% фильма (окно акта IV начинается с 7287с ⇒ спойлер), 4..13 — 5811–7740с.
        // Модель просила 18,4,5,10,11,12,13 ⇒ эссе открывалось фендором и откатывалось на 2500с назад.
        let candidates = [
            candidate(4, 5811, 5876, score: 70),
            candidate(5, 5930, 5996, score: 65),
            candidate(10, 7532, 7596, score: 60),
            candidate(11, 7621, 7657, score: 55),
            candidate(12, 7710, 7729, score: 50),
            candidate(13, 7700, 7740, score: 45),
            candidate(18, 8345, 8366, score: 80)
        ]
        let selection = ActCompositionSelection(orderedSceneIDs: [18, 4, 5, 10, 11, 12, 13],
                                                 cultMomentIDs: [], tagline: nil)
        // бюджет акта III = 780 × 0.35 = 273с; 271с отобранного = 99% ⇒ ни докидки, ни сноса перелёта;
        // [13] сносится дедупом правила 3 как пересечение с [12].
        // Правило 10 после хронологизации: дыра 5996→7532 (1536с) НЕ снимается — снятие [10]
        // уронило бы акт (207с) ниже 85% бюджета (232с), это только лог с числом.
        // А вот [18] через 616с после [12] акт может позволить себе потерять: 250с ≥ 232с.
        let result = EssayActCompositionService.validate(
            selection: selection, candidates: candidates, cultMoments: [],
            budget: 273, actType: .struggle)
        #expect(result?.segments == [
            TimeSegment(start: 5811, end: 5876), TimeSegment(start: 5930, end: 5996),
            TimeSegment(start: 7532, end: 7596), TimeSegment(start: 7621, end: 7657),
            TimeSegment(start: 7710, end: 7729)
        ])
        #expect(result?.segments.last != TimeSegment(start: 8345, end: 8366))
        // Три снятия — три РАЗНЫХ счётчика (F7): `dropped` считает только несуществующие и
        // повторяющиеся id, разброс живёт в `droppedScattered`, тема — в `droppedThemed`.
        // Дедуп правила 3 ([13] поверх [12]) отдельного счётчика не заводит: это не дефект модели.
        #expect(result?.dropped == 0)
        #expect(result?.droppedScattered == 1)
        #expect(abs((result?.filledPercent ?? 0) - 250.0 / 273.0) < 0.001)

        // книжка не тронута сортировкой: неизвестный id в перемешанном заказе считает dropped
        // по-прежнему и даёт тот же набор сегментов в том же хронологическом порядке
        let withInvalid = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [18, 4, 99, 5, 10, 11, 12, 13],
                                                 cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 273, actType: .struggle)
        #expect(withInvalid?.dropped == 1)
        #expect(withInvalid?.droppedScattered == 1)
        #expect(withInvalid?.segments == result?.segments)
    }

    @Test("validate: акт 4 — предфинальный материал хронологичен, финал правила 6 остаётся последним")
    func validateCatharsisSortsBodyAndKeepsFinaleLast() {
        let candidates = [
            candidate(1, 7621, 7657, score: 60, preview: "Я наконец понял смысл своей жизни."),
            candidate(2, 8345, 8366, score: 90, preview: "И что они бьют?"),
            candidate(3, 5811, 5876, score: 50, preview: "Его лучшая разводка заключалась в том, что...")
        ]
        let sceneTexts = [
            1: "Я наконец понял смысл своей жизни.",        // единственный завершённый кандидат в финал
            2: "И что они бьют?",
            3: "Его лучшая разводка заключалась в том, что..."
        ]
        // порядок модели: [1, 2, 3] — финал стоит первым, замыкает акт обрывок фразы
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1, 2, 3], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 130, actType: .catharsis,
            sceneTexts: sceneTexts)
        // 122с при бюджете 130 = 94% ⇒ ни докидки, ни сноса; правило 6 ставит [1] в хвост,
        // правило 8 сортирует остальное по старту: 5811 → 8345 → закреплённый финал 7621
        #expect(result?.segments == [
            TimeSegment(start: 5811, end: 5876),
            TimeSegment(start: 8345, end: 8366),
            TimeSegment(start: 7621, end: 7657)
        ])
        #expect(result?.segments.last == TimeSegment(start: 7621, end: 7657))
        #expect(result?.dropped == 0)
    }

    @Test("chronologicalSpliceOrder: тай-брейк по концу, финал акта 4 закреплён, пустой/одиночный вход не трогается")
    func chronologicalSpliceOrderTieBreaks() {
        // равные старты → порядок решают концы сегментов
        let sameStart = [candidate(7, 100, 260), candidate(3, 100, 180)]
        #expect(EssayActCompositionService.chronologicalSpliceOrder(sameStart, actType: .hook).map(\.id) == [3, 7])

        // акты I–III: полный хронологический порядок из скрембленного заказа модели
        let scrambled = [candidate(18, 8345, 8366), candidate(5, 5930, 5996), candidate(4, 5811, 5876)]
        #expect(EssayActCompositionService.chronologicalSpliceOrder(scrambled, actType: .struggle)
                    .map(\.id) == [4, 5, 18])

        // акт 4: закреплённый финал остаётся последним, даже когда его старт раньше всех
        let withFinale = scrambled + [candidate(2, 120, 180)]
        #expect(EssayActCompositionService.chronologicalSpliceOrder(withFinale, actType: .catharsis)
                    .map(\.id) == [4, 5, 18, 2])

        // вырожденные входы: один сегмент — он и есть финал, пустой вход не трогается
        #expect(EssayActCompositionService.chronologicalSpliceOrder([candidate(1, 100, 200)], actType: .catharsis)
                    .map(\.id) == [1])
        #expect(EssayActCompositionService.chronologicalSpliceOrder([], actType: .catharsis).isEmpty)
    }

    @Test("validate: пустой выбор и nil → nil; тэглайн режется по границе слова (H6)")
    func validateEdgeCases() {
        let candidates = [candidate(1, 100, 200)]
        #expect(EssayActCompositionService.validate(
            selection: nil, candidates: candidates, cultMoments: [], budget: 1000, actType: .hook) == nil)
        #expect(EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [], cultMomentIDs: [], tagline: nil),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook) == nil)
        // 65 символов: 60-й символ попадает внутрь слова «финалу» — именно этот обрыв
        // читался как выдумка модели. Капа обязана остановиться на целом слове.
        let longTagline = "Герой теряет контроль над игрой и каждый новый ход ведёт к финалу"
        let result = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [], tagline: longTagline),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook)
        let tagline = result?.tagline ?? ""
        let originalWords = longTagline.split(separator: " ").map(String.init)
        let cappedWords = tagline.split(separator: " ").map(String.init)
        #expect(!tagline.isEmpty)
        #expect(tagline.count <= EssayActCompositionService.taglineMaximumCharacters)
        #expect(cappedWords.count < originalWords.count)
        #expect(cappedWords.allSatisfy { originalWords.contains($0) })
        #expect(!tagline.contains("финал"))
    }

    // MARK: - Тэглайн акта (D9)

    @Test("sanitizeTagline: копия слогана темы (целиком, переставленная, по кускам) → nil")
    func sanitizeTaglineRejectsConceptCopy() {
        let concept = "Ты играешь в игру"
        #expect(EssayActCompositionService.sanitizeTagline(
            "Ты играешь в игру", conceptTagline: concept, taken: []) == nil)
        // переставленные слова — тот же набор: Jaccard 1.0
        #expect(EssayActCompositionService.sanitizeTagline(
            "В игру ты играешь", conceptTagline: concept, taken: []) == nil)
        // по кускам: 3 совпадения из 5_union = 0.6 ≥ порога 0.5
        #expect(EssayActCompositionService.sanitizeTagline(
            "Ты играешь в стол", conceptTagline: concept, taken: []) == nil)
        // тэглайн, описывающий сцены акта, живёт
        #expect(EssayActCompositionService.sanitizeTagline(
            "Стол помнит каждого игрока", conceptTagline: concept, taken: [])
            == "Стол помнит каждого игрока")
        #expect(EssayActCompositionService.sanitizeTagline(
            "Стол помнит каждого игрока", conceptTagline: nil, taken: [])
            == "Стол помнит каждого игрока")
    }

    @Test("sanitizeTagline: дубль подзаголовка другого акта → nil")
    func sanitizeTaglineRejectsCrossActDuplicate() {
        let taken: Set<String> = ["Хроника одного падения"]
        #expect(EssayActCompositionService.sanitizeTagline(
            "Хроника одного падения", conceptTagline: "Тег", taken: taken) == nil)
        #expect(EssayActCompositionService.sanitizeTagline(
            "Хроника одного провала", conceptTagline: "Тег", taken: taken) == nil)
        #expect(EssayActCompositionService.sanitizeTagline(
            "Дверь остаётся открытой", conceptTagline: "Тег", taken: taken)
            == "Дверь остаётся открытой")
    }

    @Test("sanitizeTagline: кусок длинного слогана (Jaccard 0.4) отвергнут включением-подобием (D9)")
    func sanitizeTaglineRejectsConceptFragment() {
        let concept = "Свет гаснет, и игра заканчивается раньше, чем ты успеешь заметить"
        // 4 слова акта все живут в 10-словном слогане: Jaccard 4/10 = 0.4 < порога 0.5,
        // containment 4/min(4,10) = 1.0 ≥ 0.5 — без второй меры кусок проходил
        #expect(EssayActCompositionService.sanitizeTagline(
            "Игра заканчивается раньше чем", conceptTagline: concept, taken: []) == nil)
        // тот же кусок переставленными словами
        #expect(EssayActCompositionService.sanitizeTagline(
            "Чем ты успеешь заметить", conceptTagline: concept, taken: []) == nil)
        // своя строка, описывающая сцены акта: 0 совпадений — живёт
        #expect(EssayActCompositionService.sanitizeTagline(
            "Пустой стол под снегом", conceptTagline: concept, taken: [])
            == "Пустой стол под снегом")
        // короткая копия подзаголовка соседнего акта — тоже включение (2/2), а не Jaccard (0.4)
        #expect(EssayActCompositionService.sanitizeTagline(
            "Игра заканчивается", conceptTagline: "Тег",
            taken: ["Свет гаснет, и игра заканчивается"]) == nil)
    }

    @Test("sanitizeTagline: потолок 60 символов по границе слова; пустое и пунктуация → nil")
    func sanitizeTaglineCapsAndRejectsEmpty() {
        #expect(EssayActCompositionService.sanitizeTagline(nil, conceptTagline: "Тег", taken: []) == nil)
        #expect(EssayActCompositionService.sanitizeTagline("   ", conceptTagline: "Тег", taken: []) == nil)
        #expect(EssayActCompositionService.sanitizeTagline("— … !", conceptTagline: "Тег", taken: []) == nil)
        // одно слово длиннее предела резать нечем по пробелу — остаётся ровно cap
        let capped = EssayActCompositionService.sanitizeTagline(
            String(repeating: "т", count: 80), conceptTagline: "Тег", taken: [])
        #expect(capped?.count == EssayActCompositionService.taglineMaximumCharacters)
        // фраза: граница слова раньше 60-го символа, обрыва не бывает (H6)
        let phrase = EssayActCompositionService.sanitizeTagline(
            "Герой теряет контроль над игрой и каждый новый ход ведёт к финалу",
            conceptTagline: nil, taken: [])
        #expect(phrase == "Герой теряет контроль над игрой и каждый новый ход ведёт к")
        #expect((phrase?.count ?? 0) < EssayActCompositionService.taglineMaximumCharacters)
    }

    @Test("validate: отвергнутый тэглайн не портит сцены; без новых параметров поведение прежнее")
    func validateRejectsTaglineWithoutTouchingSegments() {
        let candidates = [candidate(1, 100, 200)]
        let copy = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [],
                                               tagline: "Ты играешь в игру"),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook,
            conceptTagline: "Ты играешь в игру")
        #expect(copy?.tagline == nil)
        #expect(copy?.segments == [TimeSegment(start: 100, end: 200)])

        let duplicate = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [],
                                               tagline: "Дилер считает чужие страхи"),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook,
            conceptTagline: "Ты играешь в игру", takenTaglines: ["Дилер считает чужие страхи"])
        #expect(duplicate?.tagline == nil)

        let fresh = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [],
                                               tagline: "Дилер считает чужие страхи"),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook,
            conceptTagline: "Ты играешь в игру")
        #expect(fresh?.tagline == "Дилер считает чужие страхи")

        // 3-аргументные вызовы (дефолты параметров) остаются валидными
        let legacy = EssayActCompositionService.validate(
            selection: ActCompositionSelection(orderedSceneIDs: [1], cultMomentIDs: [],
                                               tagline: "Ты играешь в игру"),
            candidates: candidates, cultMoments: [], budget: 1000, actType: .hook)
        #expect(legacy?.tagline == "Ты играешь в игру")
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
            from: "{\"tagline\": \"Герой теряет контроль над игрой и каждый новый ход ведёт к финалу\", \"scenes\": [1]}")
        #expect(tagline?.tagline == "Герой теряет контроль над игрой и каждый новый ход ведёт к")
        #expect((tagline?.tagline?.count ?? 0) <= EssayActCompositionService.taglineMaximumCharacters)
    }

    @Test("parseSelection: пустые/отсутствующие scenes и мусор → nil")
    func parseSelectionRejects() {
        #expect(EssayActCompositionService.parseSelection(from: "{\"scenes\": []}") == nil)
        #expect(EssayActCompositionService.parseSelection(from: "{\"cultMoments\": [1]}") == nil)
        #expect(EssayActCompositionService.parseSelection(from: "никакого JSON тут нет") == nil)
    }

    // MARK: - Промпт composeAct

    /// Концепт и меню для проверок промпта: в меню нет ни одного КУЛЬТ-маркера, чтобы
    /// отсутствие «КУЛЬТ» в промпте означало именно правило D3, а не пустое меню.
    private func promptConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Эго", tagline: "Ты играешь в игру", philosophicalPremise: "Тезис",
            suggestedTitle: "Хук | «Револьвер»", accentColorHex: "#F5D020")
    }

    private func promptMenuText() -> String {
        "КАНДИДАТЫ СЦЕН (выбирай ТОЛЬКО по id из этого списка):\n[1] …\n[2] …"
    }

    private func actPrompt(hasCultMoments: Bool) -> String {
        EssayActCompositionService.composeActSystemPrompt(
            actType: .downfall, actTitle: "Падение героя", actBeat: "Герой теряет контроль",
            movieTitle: "Револьвер", concept: promptConcept(), budget: 250,
            menuText: promptMenuText(), windowContext: "срез окна",
            hasCultMoments: hasCultMoments)
    }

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
        // коридор промпта обязан совпадать с валидатором: budgetFillMaximum = 1.05,
        // «85–100%» звало модель в диапазон, который валидатор всё равно бы снёс
        #expect(prompt.contains("85–105% бюджета (213–263с)"))
        #expect(!prompt.contains("85–100%"))
        #expect(prompt.contains("Не выдумывай id, таймкоды, имена"))
        #expect(prompt.contains("\"scenes\": [2, 1, 5]"))
    }

    @Test("промпт акта: главная мысль, пол речи и предел разброса названы числами (B1.9)")
    func composeActPromptCarriesSpeechAndScatterLimits() {
        let prompt = actPrompt(hasCultMoments: true)
        // «ГЛАВНАЯ МЫСЛЬ» отдельной строкой дублировала philosophicalPremise из «ТЕМА:» и жрала
        // бюджет промпта; требование иллюстрировать тезис живёт одним блоком с темой.
        #expect(prompt.contains("философский тезис: Тезис"))
        #expect(prompt.contains("Каждая сцена обязана его иллюстрировать"))
        #expect(prompt.contains("сцены с речью < 35% не брать"))
        #expect(prompt.contains("разрыв ≤ 240 с"))
        // числа промпта обязан нести тот же код, что и валидатор/гейт, а не литерал теста
        #expect(prompt.contains("с речью < \(Int((LongformNarrativeDirector.minClipSpeechCoverage * 100).rounded()))%"))
        #expect(prompt.contains("разрыв ≤ \(Int(EssayActCompositionService.maxInterSceneGapSeconds)) с"))
        // обе меры названы СЕКУНДАМИ: модель видит длительности клипов, а не их речь
        #expect(prompt.contains("ОЗВУЧЕННЫЕ СЕКУНДЫ"))
        #expect(prompt.contains("не меньше \(Int((EssayActCompositionService.voicedFillMinimum * 100).rounded()))% бюджета"))
        // порядок блоков: тема с главным требованием — до меню, требования к речи — перед меню
        let themeRange = prompt.range(of: "ТЕМА:")?.lowerBound
        let speechRange = prompt.range(of: "РЕЧЬ И РАЗБРОС")?.lowerBound
        let menuRange = prompt.range(of: "КАНДИДАТЫ СЦЕН")?.lowerBound
        #expect(themeRange != nil && speechRange != nil && menuRange != nil)
        #expect(themeRange! < speechRange!)
        #expect(speechRange! < menuRange!)
        // orderRule правила 8 не тронут
        #expect(prompt.contains("Склейка акта идёт по хронометражу фильма"))
    }

    @Test("промпт без подтверждённых культ-моментов: ни слова «КУЛЬТ» и cultMoments: [] (D3)")
    func composeActPromptWithoutCultMoments() {
        let prompt = actPrompt(hasCultMoments: false)
        #expect(!prompt.contains("КУЛЬТ"))
        #expect(prompt.contains("Культ-моментов, подтверждённых транскриптом, в этом окне нет"))
        #expect(prompt.contains("верни \"cultMoments\": []"))
        #expect(prompt.contains("{\"reasoning\": \"...\", \"scenes\": [2, 1, 5], \"cultMoments\": [], \"tagline\""))

        // с подтверждёнными моментами правило и пример с [1] возвращаются
        let withCult = actPrompt(hasCultMoments: true)
        #expect(withCult.contains("Включай культовые сцены (КУЛЬТ), если не ломают ритм."))
        #expect(withCult.contains("\"cultMoments\": [1]"))
        #expect(!withCult.contains("\"cultMoments\": []"))
    }

    @Test("промпт акта: блок ТЭГЛАЙН АКТА с запретом копировать слоган темы и соседа (D9)")
    func composeActPromptForbidsTaglineCopy() throws {
        let prompt = actPrompt(hasCultMoments: true)
        #expect(prompt.contains("ТЭГЛАЙН АКТА"))
        #expect(prompt.contains("tagline ≤ 60 символов, обязан описывать СЦЕНЫ этого акта"))
        #expect(prompt.contains("ЗАПРЕЩЕНО повторять слоган темы «Ты играешь в игру» целиком, по кускам или переставленными словами"))
        #expect(prompt.contains("ЗАПРЕЩЕНО повторять подзаголовок другого акта"))
        // блок идёт сразу после задачи акта — до бюджета и меню
        let beatRange = try #require(prompt.range(of: "ЗАДАЧА АКТА"))
        let taglineRange = try #require(prompt.range(of: "ТЭГЛАЙН АКТА"))
        let budgetRange = try #require(prompt.range(of: "БЮДЖЕТ АКТА"))
        #expect(beatRange.lowerBound < taglineRange.lowerBound)
        #expect(taglineRange.lowerBound < budgetRange.lowerBound)
    }

    @Test("промпт акта с пустым dramaticBeat (резолв до монтажа): строки «ЗАДАЧА АКТА» нет вовсе")
    func composeActPromptOmitsEmptyActTask() throws {
        let prompt = EssayActCompositionService.composeActSystemPrompt(
            actType: .catharsis, actTitle: "Катарсис и Прорыв", actBeat: "",
            movieTitle: "Револьвер", concept: promptConcept(), budget: 156,
            menuText: promptMenuText(), windowContext: "срез окна", hasCultMoments: false)
        #expect(!prompt.contains("ЗАДАЧА АКТА"))
        #expect(!prompt.contains("dramaticBeat"))
        // заменяющую фразу на этапе промпта изобретать запрещено — порядок задают тип акта,
        // бюджет и окно, и всё это в промпте остаётся
        #expect(!prompt.contains("визуальный финал без реплик"))
        #expect(prompt.contains("АКТ IV «Катарсис и Прорыв»"))
        #expect(prompt.contains("БЮДЖЕТ АКТА: ≈156с"))
        #expect(prompt.contains("85–105% бюджета (133–164с)"))
        #expect(prompt.contains("КАНДИДАТЫ СЦЕН"))
        #expect(prompt.contains("КОНТЕКСТ ОКНА АКТА"))
        let themeRange = try #require(prompt.range(of: "ТЕМА:"))
        let taglineRange = try #require(prompt.range(of: "ТЭГЛАЙН АКТА"))
        #expect(themeRange.lowerBound < taglineRange.lowerBound)

        // биты из одних пробелов — та же тишина: пустая строка-заглушка не печатается
        let blank = EssayActCompositionService.composeActSystemPrompt(
            actType: .catharsis, actTitle: "Катарсис и Прорыв", actBeat: "   ",
            movieTitle: "Револьвер", concept: promptConcept(), budget: 156,
            menuText: promptMenuText(), windowContext: "срез окна", hasCultMoments: false)
        #expect(!blank.contains("ЗАДАЧА АКТА"))
    }

    @Test("промпт о порядке: склейка по хронометражу, финал pin'ится только в Акте IV")
    func composeActPromptOrderRuleIsHonestAndConditional() {
        // акт IV: пинованный validate'ом финал обязан быть обещан модели
        let catharsis = EssayActCompositionService.composeActSystemPrompt(
            actType: .catharsis, actTitle: "Катарсис и Прорыв", actBeat: "",
            movieTitle: "Револьвер", concept: promptConcept(), budget: 156,
            menuText: promptMenuText(), windowContext: "срез окна")
        #expect(catharsis.contains("Склейка акта идёт по хронометражу фильма"))
        #expect(catharsis.contains("Последним id поставь сцену-финал"))
        // порядок id честен: он решает только дедуп и переполнение, а не последовательность футажей
        #expect(catharsis.contains("дедупликацию пересечений и что отпадёт при переполнении бюджета"))
        #expect(!catharsis.contains("для Акта IV"))

        // акты I–III склеиваются строго по хронологии, поэтому просить у них финал-сцену —
        // обещать то, что валидатор всё равно переставит
        let downfall = EssayActCompositionService.composeActSystemPrompt(
            actType: .downfall, actTitle: "Падение героя", actBeat: "Герой теряет контроль",
            movieTitle: "Револьвер", concept: promptConcept(), budget: 250,
            menuText: promptMenuText(), windowContext: "срез окна")
        #expect(downfall.contains("Склейка акта идёт по хронометражу фильма"))
        #expect(!downfall.contains("сцену-финал"))
    }
}
