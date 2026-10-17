import Foundation
import MLXLMCommon
import OSLog

/// Оркестратор стадий AI-режиссёра: окна актов (бит-карта или легаси) → меню кандидатов
/// директора + культ-расширения → поктовая LLM-композиция → жёсткая валидация → сборка арки
/// с отчётом композиции. НИКОГДА не бросает: каждый провал деградирует до эвристики акта,
/// синтетического сегмента или легаси-окон — сборка эссе не падает целиком.
struct EssayDirectorService: Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayDirector")

    private static let canonicalOrder: [LongformActType] = [.hook, .downfall, .struggle, .catharsis]
    private static let actProgressFractions: [Double] = [0.10, 0.14, 0.18, 0.22]

    /// Полная композиция 4-актного эссе. Прогресс: 0.06 старт → 0.10/0.14/0.18/0.22 акты →
    /// 0.24 схема готова (дальше рендер-пайплайн занимает 0.25-0.95).
    func composeArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        beats: [FilmBeat]?,
        llmActs: [LongformActDescriptor]?,
        cultMoments: [CultMoment],
        filmDuration: Double?,
        targetDuration: Double,
        llm: ModelContainer?,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async -> EssayCompositionResult {
        progress(0.06, "Драматургический разбор фильма (ИИ)...")

        // (1) Бюджеты и контекст фильма (паритет с buildArc :29-43)
        let clampedTarget = min(max(targetDuration, 480.0), 900.0)
        let segments = transcript.segments
        let total = segments.last?.end ?? clampedTarget
        let isFullMovie = total > 900.0
        let chainCeiling = max(
            0.0,
            total - 2.0 * clampedTarget * LongformActType.catharsis.targetDurationRatio)

        // (2) Окна актов: бит-карта → легаси-фолбэк (байт-в-байт окна сегодняшнего монтажа)
        let llmWindows = EssayActCompositionService.actWindows(
            from: beats ?? [], totalMovieDuration: total, filmDuration: filmDuration)
        let windows = llmWindows
            ?? EssayActCompositionService.legacyActWindows(
                totalMovieDuration: total, isFullMovie: isFullMovie)
        let usedBeatMap = llmWindows != nil
        if !usedBeatMap {
            Self.logger.notice("composeArc: бит-карта не дала окон — работаем на легаси-окнах")
        }

        // (3) Терминальные безмолвные финалы: бюджет акта 4 урезается ЗАРАНЕЕ (паритет :109-111)
        let terminalCandidates = LongformNarrativeDirector.terminalCandidates(from: cultMoments)
        let terminalClipTotal = terminalCandidates.reduce(0.0) { $0 + $1.clip.duration }
        var budgets = Self.canonicalOrder.map { clampedTarget * $0.targetDurationRatio }
        budgets[3] = max(30.0, budgets[3] - terminalClipTotal)

        // Названия/задачи актов нужны уже промптам композиции — резолвим один раз
        let descriptors = LongformNarrativeDirector.resolveActDescriptors(
            llmActs: llmActs, concept: concept, movieTitle: movieTitle)

        let director = LongformNarrativeDirector()
        let expander = EssaySceneExpander()
        let composition = EssayActCompositionService()

        var usedRanges: [TimeSegment] = []
        var lastActEnd: Double = 0.0
        var actSegmentsByIndex: [[TimeSegment]] = []
        var actMenusByIndex: [[SceneCandidate]] = []
        var outcomes: [ActCompositionOutcome] = []
        var appendedTerminalClips: [TimeSegment] = []

        // (4) Поктовая композиция по актам в каноническом порядке
        for (actIndex, actType) in Self.canonicalOrder.enumerated() {
            progress(Self.actProgressFractions[actIndex],
                     "Композиция акта \(Self.romanNumeral(actIndex)) — \(actType.rawValue) (ИИ)...")

            let window = windows[actIndex]
            let budget = budgets[actIndex]
            let minStart = max(window.lowerBound, lastActEnd + 1.0)

            // Культ-моменты окна (не терминальные якоря): их индексы = K-иды меню и валидатора
            let actCultMoments = cultMoments.filter { moment in
                guard let matched = moment.matchedRange, !moment.matchedByPosition else { return false }
                return min(matched.end, window.upperBound) > max(matched.start, window.lowerBound)
            }

            let menu = director.candidateSceneMenu(
                from: segments,
                in: window,
                minStartTime: minStart,
                usedRanges: usedRanges,
                sceneTargetDuration: min(budget, 85.0),
                concept: concept,
                actType: actType,
                cultMoments: actCultMoments,
                maxCandidates: EssayActCompositionService.maxMenuCandidates)
            let expansions = expander.cultSceneCandidates(
                for: actCultMoments,
                in: window,
                segments: segments,
                actType: actType,
                usedRanges: usedRanges,
                startingID: menu.count + 1)
            let mergedMenu = Self.mergedMenu(menu: menu, expansions: expansions)
            actMenusByIndex.append(mergedMenu)

            let windowContext = Self.cappedContext(
                LongformThematicService.stratifiedThematicSample(from: transcript, in: window),
                limit: EssayActCompositionService.windowedContextChars)
            let menuText = EssayActCompositionService.serializeMenu(
                candidates: mergedMenu, cultMoments: actCultMoments, actType: actType, budget: budget)

            // Полные тексты сцен для правила завершённости финала (превью обрезано на 200)
            let sceneTexts = mergedMenu.reduce(into: [Int: String]()) { map, candidate in
                map[candidate.id] = transcript.slice(
                    start: candidate.range.start, end: candidate.range.end)
            }

            // Пустое меню (разреженный транскрипт) — LLM-вызов не имеет смысла: в промпте
            // нет ни одного id, модель ответит пустотой или галлюцинацией за 3 попытки.
            // nil корректно уводит validate на эвристику акта.
            let selection = mergedMenu.isEmpty ? nil : await composition.composeAct(
                actType: actType,
                actTitle: descriptors[actIndex].title,
                actBeat: descriptors[actIndex].beat,
                movieTitle: movieTitle,
                concept: concept,
                menuText: menuText,
                windowContext: windowContext,
                budget: budget,
                llm: llm)
            let validated = EssayActCompositionService.validate(
                selection: selection, candidates: mergedMenu, cultMoments: actCultMoments,
                budget: budget, actType: actType, sceneTexts: sceneTexts)

            var actSegments: [TimeSegment]
            var tagline: String?
            var source: EssayActSource
            var droppedInvalidIDs: Int
            var filledPercent: Double

            if let validated {
                actSegments = validated.segments
                tagline = validated.tagline
                source = .llm
                droppedInvalidIDs = validated.dropped
                filledPercent = validated.filledPercent

                // Недобор < 85%: один эвристический chaining-проход на остаток бюджета,
                // мерж через тот же дедуп 25с; что осталось — принимается и логируется
                let llmTotal = actSegments.reduce(0.0) { $0 + $1.duration }
                if llmTotal < budget * EssayActCompositionService.budgetFillMinimum {
                    let topUp = director.heuristicActSegments(
                        from: segments,
                        in: window,
                        minStartTime: minStart,
                        usedRanges: usedRanges + actSegments,
                        targetDuration: max(0.0, budget - llmTotal),
                        concept: concept,
                        actType: actType,
                        chainCeiling: chainCeiling,
                        cultMoments: actCultMoments)
                    let merged = Self.mergeWithoutOverlaps(into: actSegments, additions: topUp)
                    let addedCount = merged.count - actSegments.count
                    if addedCount > 0 {
                        actSegments = merged
                        filledPercent = actSegments.reduce(0.0) { $0 + $1.duration } / budget
                        Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): недобор закрыт эвристикой (+\(addedCount, privacy: .public) сегм.)")
                    }
                }
            } else {
                // LLM-путь не дал сцен — эвристика акта (цепочкой, как сегодняшний монтаж)
                let heuristic = director.heuristicActSegments(
                    from: segments,
                    in: window,
                    minStartTime: minStart,
                    usedRanges: usedRanges,
                    targetDuration: budget,
                    concept: concept,
                    actType: actType,
                    chainCeiling: chainCeiling,
                    cultMoments: actCultMoments)
                if !heuristic.isEmpty {
                    actSegments = heuristic
                    tagline = nil
                    source = .heuristic
                    droppedInvalidIDs = 0
                    filledPercent = heuristic.reduce(0.0) { $0 + $1.duration } / budget
                } else {
                    // И эвристика пуста — синтетический сегмент окна (фолбэк скорера)
                    let start = max(window.lowerBound, minStart)
                    let synthetic = TimeSegment(start: start, end: start + budget)
                    actSegments = [synthetic]
                    tagline = nil
                    source = .synthetic
                    droppedInvalidIDs = 0
                    filledPercent = 1.0
                    Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): эвристика пуста — синтетический сегмент")
                }
            }

            // Акт 4: свободные терминальные клипы хвостом, хронологически (паритет :136-141)
            if actType == .catharsis {
                for candidate in terminalCandidates
                where !Self.overlaps(candidate.range, with: usedRanges + actSegments) {
                    actSegments.append(candidate.clip)
                    appendedTerminalClips.append(candidate.clip)
                }
            }

            usedRanges.append(contentsOf: actSegments)
            lastActEnd = actSegments.map(\.end).max() ?? lastActEnd
            actSegmentsByIndex.append(actSegments)
            outcomes.append(ActCompositionOutcome(
                actType: actType,
                segments: actSegments,
                tagline: tagline,
                source: source,
                droppedInvalidIDs: droppedInvalidIDs,
                filledPercent: filledPercent))
            Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): \(actSegments.count) сегм., источник \(source.rawValue, privacy: .public), заполнение \(Int(filledPercent * 100), privacy: .public)%")
        }

        // Резерв для ревью-свапов: топ-5 невыбранных кандидатов акта без пересечений
        // с его сценами и с терминальными клипами
        let reserveByAct = (0..<Self.canonicalOrder.count).map { actIndex in
            Self.actReserve(
                candidates: actMenusByIndex[actIndex],
                actSegments: actSegmentsByIndex[actIndex],
                terminalClips: appendedTerminalClips)
        }

        // (5) Арка: дескрипторы актов, тэглайны от LLM-композиции, паритет summary/mood с buildArc
        let acts = Self.canonicalOrder.enumerated().map { actIndex, actType in
            LongformAct(
                type: actType,
                title: descriptors[actIndex].title,
                dramaticBeat: descriptors[actIndex].beat,
                tagline: outcomes[actIndex].tagline,
                segments: actSegmentsByIndex[actIndex])
        }
        let arc = LongformNarrativeArc(
            movieTitle: movieTitle,
            concept: concept,
            acts: acts,
            summary: "Сквозное 4-актное эссе «\(concept.word)» по фильму «\(movieTitle)»",
            mood: "dramatic",
            cultMoments: cultMoments)

        let report = EssayCompositionReport(
            actOutcomes: outcomes,
            actWindows: windows,
            usedBeatMap: usedBeatMap,
            actBudgets: budgets,
            reserveByAct: reserveByAct,
            terminalClips: appendedTerminalClips)

        progress(0.24, "Схема монтажа готова...")
        return EssayCompositionResult(arc: arc, report: report)
    }

    // MARK: - Приватная механика

    /// Слияние меню директора с культ-расширениями: культ побеждает при пересечении (25с),
    /// пол ≥ 10с, потолок maxMenuCandidates + 4 (жертвуем низкоскоринговыми не-культовыми),
    /// хронологический порядок и сквозная перенумерация id 1...N.
    private static func mergedMenu(menu: [SceneCandidate], expansions: [SceneCandidate]) -> [SceneCandidate] {
        var merged = menu.filter { candidate in
            !expansions.contains { expansion in
                overlaps(candidate.range, with: [expansion.range], buffer: EssayActCompositionService.overlapBufferSeconds)
            }
        }
        merged.append(contentsOf: expansions)
        merged.removeAll { $0.duration < 10.0 }

        let ceiling = EssayActCompositionService.maxMenuCandidates + 4
        while merged.count > ceiling,
              let victim = merged.indices
                .filter({ !merged[$0].isCultExpansion })
                .min(by: {
                    if merged[$0].score != merged[$1].score { return merged[$0].score < merged[$1].score }
                    return merged[$0].id > merged[$1].id
                }) {
            merged.remove(at: victim)
        }

        merged.sort { $0.range.start < $1.range.start }
        return merged.enumerated().map { index, candidate in
            var renumbered = candidate
            renumbered.id = index + 1
            return renumbered
        }
    }

    /// Мерж эвристической докидки в LLM-сегменты акта через тот же дедуп 25с.
    private static func mergeWithoutOverlaps(into segments: [TimeSegment], additions: [TimeSegment]) -> [TimeSegment] {
        var result = segments
        for addition in additions
        where !overlaps(addition, with: result, buffer: EssayActCompositionService.overlapBufferSeconds) {
            result.append(addition)
        }
        return result
    }

    private static func actReserve(candidates: [SceneCandidate], actSegments: [TimeSegment],
                                   terminalClips: [TimeSegment]) -> [SceneCandidate] {
        candidates
            .filter { candidate in
                !overlaps(candidate.range, with: actSegments + terminalClips,
                          buffer: EssayActCompositionService.overlapBufferSeconds)
            }
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.id < $1.id
            }
            .prefix(EssayOutlineReviewService.maxReservePerAct)
            .map { $0 }
    }

    /// Пересечение с буфером — паритет LongformNarrativeDirector.overlapsAny (:274-278).
    private static func overlaps(_ range: TimeSegment, with used: [TimeSegment],
                                 buffer: Double = 25.0) -> Bool {
        used.contains { existing in
            max(existing.start - buffer, range.start) < min(existing.end + buffer, range.end)
        }
    }

    /// Прореживание строк равномерно по хронологии (техника MomentFinderService.analyzeThematicCore):
    /// оконный срез до ≤ 2000 симв, чтобы меню + контекст акта влезли в maxKVSize 8192.
    private static func cappedContext(_ sample: String, limit: Int) -> String {
        guard sample.count > limit else { return sample }
        let lines = sample.components(separatedBy: "\n")
        let targetLines = max(1, lines.count * limit / sample.count)
        let step = max(1, lines.count / targetLines)
        let sampled = stride(from: 0, to: lines.count, by: step).map { lines[$0] }
        return String(sampled.joined(separator: "\n").prefix(limit))
    }

    private static func romanNumeral(_ actIndex: Int) -> String {
        ["I", "II", "III", "IV"][min(max(actIndex, 0), 3)]
    }
}
