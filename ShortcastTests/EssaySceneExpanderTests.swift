import Testing
import Foundation
@testable import Shortcast

@Suite("Essay Scene Expander Tests")
struct EssaySceneExpanderTests {

    // MARK: - Фикстуры

    private func seg(_ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text, words: [])
    }

    private func moment(at start: Double, _ end: Double, positionAnchored: Bool = false) -> CultMoment {
        CultMoment(
            quoteFragments: ["фрагмент культовой цитаты"],
            rationale: "Культовая реплика",
            thesisRelevance: "Усиливает тему",
            matchedRange: TimeRange(start: start, end: end),
            matchScore: 90.0,
            matchedByPosition: positionAnchored
        )
    }

    /// Непрерывный диалог 0-438с: реплики по 18с с паузами 2с (все «предложения»)
    private func makeContinuousSegments(
        incompleteAtIndex18: Bool = false
    ) -> [TranscriptSegment] {
        (0...21).map { i in
            let start = Double(i) * 20.0
            let text: String
            if i == 18 {
                // Пауза рвёт «предложение» без знака препинания — незавершённая мысль
                text = incompleteAtIndex18 ? "Волна шла к берегу без остановки" : "Волна шла к берегу с упорством и терпением."
            } else if i == 19, incompleteAtIndex18 {
                text = "и море снова стало спокойным."
            } else {
                text = "Волна шла к берегу с упорством и терпением."
            }
            return seg(start, start + 18.0, text)
        }
    }

    // MARK: - Рост по maxSceneGap + снап границ

    @Test("Рост вперёд останавливается на паузе > maxSceneGap, границы снапятся к предложениям")
    func testForwardGrowthStopAndSnap() {
        let segments = [
            seg(100.0, 120.0, "Море вернулось к берегу с первым светом дня."),
            seg(124.0, 140.0, "Волны снова шли к старым камням молча."),
            seg(200.0, 220.0, "Совсем другой эпизод фильма без всякой связи с морем.")
        ]
        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [moment(at: 105.0, 115.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        #expect(candidates.count == 1)
        let candidate = candidates[0]
        // Пауза 140→200 (60с) не преодолена: сцена кончается на второй реплике
        #expect(abs(candidate.range.start - 99.5) < 0.01)   // 100 − headPadding 0.5
        #expect(abs(candidate.range.end - 140.85) < 0.01)   // 140 + tailPadding 0.85
        #expect(abs(candidate.duration - 41.35) < 0.01)
        #expect(candidate.id == 1)
        #expect(candidate.score == 60.0)
        #expect(candidate.isCultExpansion == true)
        #expect(candidate.cultMomentIndexes == [0])
        #expect(candidate.preview == "Море вернулось к берегу с первым светом дня. Волны снова шли к старым камням молча.")
        // 15 слов двух реплик / длительность сцены
        #expect(abs(candidate.wordsPerSecond - 15.0 / candidate.duration) < 1e-9)
    }

    @Test("Рост назад проходит паузу 8с и останавливается на паузе 20с")
    func testBackwardGrowth() {
        let segments = [
            seg(40.0, 50.0, "Отрывок задолго до нужной сцены фильма."),
            seg(70.0, 80.0, "Реплика прямо перед началом сцены у воды."),
            seg(88.0, 98.0, "Первые слова сцены у самого берега."),
            seg(100.0, 120.0, "Море вернулось к берегу с первым светом дня."),
            seg(124.0, 140.0, "Волны снова шли к старым камням молча.")
        ]
        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [moment(at: 110.0, 118.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        #expect(candidates.count == 1)
        // Сиды — реплики в [80, 148]; рост назад захватывает 70-80 (пауза 8с),
        // но не 40-50 (пауза 20с)
        #expect(abs(candidates[0].range.start - 69.5) < 0.01)
        #expect(abs(candidates[0].range.end - 140.85) < 0.01)
    }

    @Test("Гэп 9с преодолевается для downfall (10с), но не для hook (8с)")
    func testHookVsDownfallGapRule() {
        // Вторая реплика вне сид-радиуса (30с от цитаты): попадание в сцену
        // решает только правило пауз роста, различное для hook и остальных актов
        let segments = [
            seg(100.0, 137.0, "Правила этой игры просты и честны всегда."),
            seg(146.0, 167.0, "Победитель получает всё а проигравший уходит домой.")
        ]
        let expander = EssaySceneExpander()

        let hookScenes = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .hook,
            usedRanges: [],
            startingID: 1
        )
        #expect(hookScenes.count == 1)
        // hook: рост остановлен гэпом 9с > 8с; headPadding хука = 3.0
        #expect(abs(hookScenes[0].range.start - 97.0) < 0.01)
        #expect(abs(hookScenes[0].range.end - 137.85) < 0.01)

        let downfallScenes = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )
        #expect(downfallScenes.count == 1)
        // downfall: гэп 9с ≤ 10с — вторая реплика в сцене
        #expect(abs(downfallScenes[0].range.end - 167.85) < 0.01)
    }

    // MARK: - Кап 90с центром на цитате

    @Test("Сцена длиннее 90с подрезается под-диапазоном с центром на цитате")
    func testNinetySecondCap() {
        let segments = makeContinuousSegments()
        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [moment(at: 345.0, 355.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        #expect(candidates.count == 1)
        let scene = candidates[0].range
        // Без капа grown-диапазон был бы [0, 438]
        #expect(scene.duration > 60.0)
        #expect(scene.duration < 90.5)
        // Цитата целиком внутри сцены, центр под-диапазона у середины цитаты (350)
        #expect(scene.start <= 345.0 && scene.end >= 355.0)
        #expect(scene.start >= 295.0)
        #expect(scene.end <= 385.0)
        #expect(abs(((scene.start + scene.end) / 2.0) - 350.0) < 15.0)
    }

    // MARK: - Довалидация конца (ThoughtCompletionScorer)

    @Test("Незавершённая финальная реплика вытягивается вперёд до завершённой")
    func testEndCompletionExtension() {
        let segments = makeContinuousSegments(incompleteAtIndex18: true)
        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [moment(at: 345.0, 355.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        #expect(candidates.count == 1)
        let scene = candidates[0].range
        // Кап оставил конец на реплике «…без остановки» (нет точки) → экспансия
        // дотянулась до следующей реплики с завершённой мыслью (сегмент 380-398)
        #expect(abs(scene.start - 299.5) < 0.01)
        #expect(abs(scene.end - 398.85) < 0.01)
        #expect(scene.duration > 90.0)
    }

    @Test("Если завершить мысль нельзя (пауза > гэпа) — кандидат остаётся как есть")
    func testEndCompletionGiveUp() {
        let segments = [
            seg(100.0, 120.0, "Море вернулось к берегу снова и снова."),
            seg(124.0, 140.0, "Волны били в камни всю ночь, потому что"),
            seg(200.0, 220.0, "Прилив не отступал ни на минуту никогда.")
        ]
        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [moment(at: 130.0, 138.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        // Финальная реплика обрывается на союзе «что», но следующая за паузой 60с —
        // экспансия сдаётся, кандидат не выбрасывается и не прыгает к 200с
        #expect(candidates.count == 1)
        #expect(abs(candidates[0].range.start - 99.5) < 0.01)
        #expect(abs(candidates[0].range.end - 140.85) < 0.01)
    }

    // MARK: - Скипы

    @Test("Позиционные, неподтверждённые и внеокнопные моменты пропускаются")
    func testSkips() {
        let segments = [
            seg(100.0, 120.0, "Море вернулось к берегу с первым светом дня."),
            seg(124.0, 140.0, "Волны снова шли к старым камням молча.")
        ]
        let positionAnchored = CultMoment(
            quoteFragments: [], rationale: "Безмолвный финал", thesisRelevance: "Тема",
            matchedRange: TimeRange(start: 1905.0, end: 1950.0), matchScore: 50.0,
            positionHint: "финал", positionPercent: 97.0, matchedByPosition: true
        )
        let unmatched = CultMoment(
            quoteFragments: ["этой фразы нет в транскрипте"],
            rationale: "Неподтверждённая цитата",
            thesisRelevance: "Тема"
        )
        let outsideWindow = moment(at: 5000.0, 5010.0)
        let valid = moment(at: 105.0, 115.0)

        let candidates = EssaySceneExpander().cultSceneCandidates(
            for: [positionAnchored, unmatched, outsideWindow, valid],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )

        #expect(candidates.count == 1)
        #expect(candidates[0].cultMomentIndexes == [3])
        #expect(candidates[0].range.start <= 105.0 && candidates[0].range.end >= 115.0)
    }

    @Test("Quote-диапазон обязан пересекать окно акта")
    func testWindowIntersection() {
        let segments = [
            seg(100.0, 120.0, "Море вернулось к берегу с первым светом дня."),
            seg(124.0, 140.0, "Волны снова шли к старым камням молча.")
        ]
        let expander = EssaySceneExpander()

        // Частичное пересечение с окном достаточно
        let touching = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0)],
            in: 0.0 ... 110.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )
        #expect(touching.count == 1)

        let disjoint = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0)],
            in: 0.0 ... 100.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )
        #expect(disjoint.isEmpty)
    }

    @Test("Пересечение с usedRanges или уже построенной экспансией — скип, id без дырок")
    func testUsedRangesAndMutualOverlapSkip() {
        let segments = [
            seg(100.0, 120.0, "Море вернулось к берегу с первым светом дня."),
            seg(124.0, 140.0, "Волны снова шли к старым камням молча."),
            seg(600.0, 620.0, "Второй эпизод у маяка с видом на море."),
            seg(624.0, 640.0, "Смотритель зажигает огонь каждую ночь.")
        ]
        let expander = EssaySceneExpander()

        // Кластер 1 занят usedRanges — остаётся только кластер 2
        let filtered = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0), moment(at: 605.0, 615.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [TimeSegment(start: 95.0, end: 120.0)],
            startingID: 1
        )
        #expect(filtered.count == 1)
        #expect(filtered[0].range.start > 500.0)

        // Третий момент в том же кластере, что первый — дубликат скипается,
        // выжившие получают последовательные id
        let deduplicated = expander.cultSceneCandidates(
            for: [moment(at: 105.0, 115.0), moment(at: 128.0, 136.0), moment(at: 605.0, 615.0)],
            in: 0.0 ... 1000.0,
            segments: segments,
            actType: .downfall,
            usedRanges: [],
            startingID: 1
        )
        #expect(deduplicated.count == 2)
        #expect(deduplicated.map(\.id) == [1, 2])
        #expect(deduplicated.allSatisfy { $0.isCultExpansion && $0.score == 60.0 })
    }
}
