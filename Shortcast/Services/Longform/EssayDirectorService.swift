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

    /// D1/D6: насколько разрешено тянуть доборку назад, в хвост окна предыдущего акта.
    static let starvedWidenBackwardSeconds: Double = 240.0
    /// Окно «разреженное», если реплики покрывают меньше этой доли его хронометража.
    static let starvedSpeechCoverage = 0.25
    /// D17: отступ от титров и коридор длины механического финального клипа.
    static let wordlessTailMargin: Double = 8.0
    static let wordlessClipMinDuration: Double = 20.0
    static let wordlessClipMaxDuration: Double = 45.0
    /// Плотность речи ниже этой границы = кадр без осмысленного диалога.
    static let wordlessDensityThreshold: Double = 0.5
    /// Акт IV уже «дошёл до финала» — якорь не нужен.
    static let filmEndReachedFraction = 0.90

    /// Полная композиция 4-актного эссе. Прогресс: 0.06 старт → 0.10/0.14/0.18/0.22 акты →
    /// 0.24 схема готова (дальше рендер-пайплайн занимает 0.25-0.95).
    func composeArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        beats: [FilmBeat]?,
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
            let beatCount = beats?.count ?? 0
            Self.logger.notice("composeArc: бит-карта не дала окон (\(beatCount, privacy: .public) битов) — легаси-окна по фильму \(Int(total), privacy: .public)с")
        }

        // (3) Терминальные безмолвные финалы: бюджет акта 4 урезается ЗАРАНЕЕ (паритет :109-111)
        let terminalCandidates = LongformNarrativeDirector.terminalCandidates(from: cultMoments)
        let terminalClipTotal = terminalCandidates.reduce(0.0) { $0 + $1.clip.duration }
        var budgets = Self.canonicalOrder.map { clampedTarget * $0.targetDurationRatio }
        budgets[3] = max(30.0, budgets[3] - terminalClipTotal)

        // Названия/задачи актов нужны уже промптам композиции — резолвим один раз. До монтажа
        // описывать сцены нечем, поэтому это типы актов без битов; тексты пишет пост-монтажная
        // стадия заземления.
        let descriptors = LongformNarrativeDirector.honestActDescriptors(
            acts: [], transcript: Transcript(segments: [], language: nil))

        let director = LongformNarrativeDirector()
        let expander = EssaySceneExpander()
        let composition = EssayActCompositionService()

        var usedRanges: [TimeSegment] = []
        var lastActEnd: Double = 0.0
        var actSegmentsByIndex: [[TimeSegment]] = []
        var actMenusByIndex: [[SceneCandidate]] = []
        var outcomes: [ActCompositionOutcome] = []
        var appendedTerminalClips: [TimeSegment] = []
        var wordlessSpans: [TimeSegment] = []
        var takenTaglines: Set<String> = []

        // (4) Поктовая композиция по актам в каноническом порядке
        for (actIndex, actType) in Self.canonicalOrder.enumerated() {
            progress(Self.actProgressFractions[actIndex],
                     "Композиция акта \(Self.romanNumeral(actIndex)) — \(actType.rawValue) (ИИ)...")

            let window = windows[actIndex]
            let budget = budgets[actIndex]
            let minStart = max(window.lowerBound, lastActEnd + 1.0)
            // F2: одно измерение голода хвоста на весь акт — его же читают ветка D6 и доборка D1.
            // Замер 2026-10-18: акт III закончился на 8366с при окне акта IV 7287–9837с →
            // хвост 0.027 покрытия → 0 кандидатов меню → эвристика 68% и пустой запас для ревью.
            let tailStarved = Self.isWindowStarved(segments: segments, window: window,
                                                   minStart: minStart)
            let menuStart = Self.menuMinStart(window: window, minStart: minStart,
                                              tailStarved: tailStarved)
            let menuRelaxed = menuStart < minStart

            // Культ-моменты окна (не терминальные якоря): их индексы = K-иды меню и валидатора
            let actCultMoments = cultMoments.filter { moment in
                guard let matched = moment.matchedRange, !moment.matchedByPosition else { return false }
                return min(matched.end, window.upperBound) > max(matched.start, window.lowerBound)
            }

            // D7: кандидат ≈ бюджет/3, а не целый акт — иначе акт из 5 выбранных LLM-сцен
            // схлопывался в одну при сносе переполнения
            let sceneTarget = Self.sceneTargetDuration(budget: budget)
            let menu = director.candidateSceneMenu(
                from: segments,
                in: window,
                minStartTime: menuStart,
                usedRanges: usedRanges,
                sceneTargetDuration: sceneTarget,
                concept: concept,
                actType: actType,
                cultMoments: actCultMoments,
                maxCandidates: EssayActCompositionService.maxMenuCandidates)
            // Экспандер сознательно не знает про minStart: его пол — нижняя граница окна, а от
            // дублей его защищает usedRanges (буфер 25с), поэтому ослабление F2 к нему
            // применяется само собой и плотные окна не сужаются.
            let expansions = expander.cultSceneCandidates(
                for: actCultMoments,
                in: window,
                segments: segments,
                actType: actType,
                usedRanges: usedRanges,
                startingID: menu.count + 1)
            var mergedMenu = Self.mergedMenu(menu: menu, expansions: expansions)

            // D6: пустое меню на разреженном окне = LLM-вызов впустую (модели нечего выбирать).
            // Одно перестроение на окне, расширенном назад; minStart обычного LLM-меню
            // остаётся хронологичным (:95), здесь назад тянет именно reconstruct.
            // F2: если старт уже ослаблен до границы окна, окно исследовано целиком
            // (widenedStarvedWindow при lastActEnd внутри окна отодвигает пол максимум на 1с),
            // поэтому повторный проход запрещён — он вторым notice печатал бы ту же деградацию.
            var menuWindow = window
            if mergedMenu.isEmpty, !menuRelaxed, tailStarved {
                let widened = Self.widenedStarvedWindow(window: window, lastActEnd: lastActEnd)
                if widened != window {
                    let retryMenu = director.candidateSceneMenu(
                        from: segments,
                        in: widened,
                        minStartTime: widened.lowerBound,
                        usedRanges: usedRanges,
                        sceneTargetDuration: sceneTarget,
                        concept: concept,
                        actType: actType,
                        cultMoments: actCultMoments,
                        maxCandidates: EssayActCompositionService.maxMenuCandidates)
                    let retryExpansions = expander.cultSceneCandidates(
                        for: actCultMoments,
                        in: widened,
                        segments: segments,
                        actType: actType,
                        usedRanges: usedRanges,
                        startingID: retryMenu.count + 1)
                    let retry = Self.mergedMenu(menu: retryMenu, expansions: retryExpansions)
                    if !retry.isEmpty {
                        mergedMenu = retry
                        menuWindow = widened
                        Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): меню пустое в окне \(Int(window.lowerBound), privacy: .public)–\(Int(window.upperBound), privacy: .public)с — перестроено на расширенном назад \(Int(widened.lowerBound), privacy: .public)–\(Int(widened.upperBound), privacy: .public)с, кандидатов \(retry.count, privacy: .public)")
                    } else {
                        Self.logger.notice("\(Self.emptyMenuNotice(actType: actType, window: window, widened: widened, candidates: retry.count), privacy: .public)")
                    }
                } else {
                    Self.logger.notice("\(Self.emptyMenuNotice(actType: actType, window: window, widened: nil, candidates: 0), privacy: .public)")
                }
            }
            if menuRelaxed {
                // Единственный notice на эту деградацию: ветки D6 ниже при menuRelaxed не
                // выполняются, а без этой строки голодное окно снова молчало бы
                let notice = Self.relaxedMenuNotice(actType: actType, window: window, minStart: minStart,
                                                    menuStart: menuStart, candidates: mergedMenu.count)
                Self.logger.notice("\(notice, privacy: .public)")
            }
            actMenusByIndex.append(mergedMenu)

            let windowContext = Self.cappedContext(
                LongformThematicService.stratifiedThematicSample(from: transcript, in: menuWindow),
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
                llm: llm,
                hasCultMoments: !actCultMoments.isEmpty)
            let validated = EssayActCompositionService.validate(
                selection: selection, candidates: mergedMenu, cultMoments: actCultMoments,
                budget: budget, actType: actType, sceneTexts: sceneTexts,
                conceptTagline: concept.tagline, takenTaglines: takenTaglines)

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
                // мерж через тот же дедуп 25с; что осталось — принимается и логируется.
                // D1: на разреженном окне добор идёт в окне, расширенном назад (иначе
                // акту нечем закрывать бюджет — 12% заполнения в прогоне «Идентичность»).
                let llmTotal = actSegments.reduce(0.0) { $0 + $1.duration }
                if llmTotal < budget * EssayActCompositionService.budgetFillMinimum {
                    let topUpWindow = tailStarved
                        ? Self.widenedStarvedWindow(window: window, lastActEnd: lastActEnd)
                        : window
                    let topUp = director.heuristicActSegments(
                        from: segments,
                        in: topUpWindow,
                        minStartTime: tailStarved ? topUpWindow.lowerBound : minStart,
                        usedRanges: usedRanges + actSegments,
                        targetDuration: max(0.0, budget - llmTotal),
                        concept: concept,
                        actType: actType,
                        chainCeiling: chainCeiling,
                        cultMoments: actCultMoments)
                    let topped = Self.applyTopUp(
                        into: actSegments, additions: topUp, actType: actType, starved: tailStarved,
                        deficitPercent: 100 - Int((llmTotal / budget * 100).rounded()),
                        widenedLowerBound: topUpWindow.lowerBound)
                    actSegments = topped.segments
                    filledPercent = actSegments.reduce(0.0) { $0 + $1.duration } / budget
                    Self.logger.notice("\(topped.notice, privacy: .public)")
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
                    Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): эвристика пуста — синтетический сегмент \(Int(start), privacy: .public)–\(Int(synthetic.end), privacy: .public)с из бюджета \(Int(budget), privacy: .public)с")
                }
            }

            // Акт 4: свободные терминальные клипы хвостом, хронологически (паритет :136-141)
            if actType == .catharsis {
                for candidate in terminalCandidates
                where !Self.overlaps(candidate.range, with: usedRanges + actSegments) {
                    actSegments.append(candidate.clip)
                    appendedTerminalClips.append(candidate.clip)
                }
                // D17: механический якорь финала. Терминальные культ-клипы зависят от
                // подтверждённых моментов (D2 их убивал), а последние ~17% плёнок скорер по
                // диалогам не достает — без этого акта IV заканчивался на 82% хронометража.
                let coveredUntil = actSegments.map(\.end).max() ?? lastActEnd
                if let anchor = Self.wordlessEndingClip(
                    filmDuration: filmDuration ?? total,
                    transcriptSegments: segments,
                    coveredUntil: coveredUntil,
                    reservedBy: usedRanges + actSegments) {
                    actSegments.append(anchor.clip)
                    // wordless ⇒ «БЕЗМОЛВНЫЙ КУЛЬТОВЫЙ ФИНАЛ» для ревью (не дропается/не свапается)
                    // + глушение субтитров в рендере; плотная чистая речь остаётся обычным футажем
                    if anchor.wordless {
                        appendedTerminalClips.append(anchor.clip)
                        wordlessSpans.append(anchor.clip)
                    }
                }
            }

            if let tagline { takenTaglines.insert(tagline) }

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
            // D8: сколько модель просила и сколько отброшено — иначе схлопование акта
            // в один футаж (D7) было видно только ручным свериванием «сцены …» с «N сегм.»
            let askedCount = selection?.orderedSceneIDs.count ?? 0
            Self.logger.notice("composeArc \(actType.rawValue, privacy: .public): \(actSegments.count, privacy: .public) сегм., источник \(source.rawValue, privacy: .public), заполнение \(Int(filledPercent * 100), privacy: .public)%, LLM просил \(askedCount, privacy: .public), отброшено невалидных id \(droppedInvalidIDs, privacy: .public)")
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
            cultMoments: cultMoments,
            wordlessSpans: wordlessSpans)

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

    // MARK: - Механика окон и финала (чистые статики, тестируются без модели)

    /// D7: ширина одного кандидата меню. Акт обязан держаться на 3–5 сценах, а не на одном
    /// куске на весь бюджет; коридор 24–60с не даёт ни дробления, ни монолита.
    static func sceneTargetDuration(budget: Double) -> Double {
        min(max(budget / 3.0, 24.0), 60.0)
    }

    /// D1/D6: «разреженное» окно — после minStart реплики покрывают меньше
    /// starvedSpeechCoverage его хронометража (хвост фильма с Whisper-мусором именно такое).
    static func isWindowStarved(segments: [TranscriptSegment], window: ClosedRange<Double>,
                                minStart: Double) -> Bool {
        let lower = max(window.lowerBound, minStart)
        let upper = window.upperBound
        guard upper > lower else { return true }
        let covered = segments.reduce(0.0) { total, segment in
            let hi = min(segment.end, upper)
            let lo = max(segment.start, lower)
            return hi > lo ? total + (hi - lo) : total
        }
        return covered / (upper - lower) < Self.starvedSpeechCoverage
    }

    /// F2: старт поиска кандидатов меню акта. Обычно это хронологичный minStart; если же
    /// часть окна акта после minStart голодает (реплики покрывают меньше
    /// starvedSpeechCoverage — `tailStarved` считается один раз на акт и оттуда же кормятся
    /// ветка D6 и доборка D1), меню строится от нижней границы окна: окна актов перекрываются
    /// на ±10% фильма, и предыдущий акт, взявший материал из перекрытия, не обязан лишать
    /// следующий акта кандидатов вовсе — дубли отсекает usedRanges с буфером 25с внутри
    /// скорера. Плотные окна (и случаи, когда minStart уже не ниже границы окна) остаются
    /// строго хронологичными.
    static func menuMinStart(window: ClosedRange<Double>, minStart: Double,
                             tailStarved: Bool) -> Double {
        guard minStart > window.lowerBound, tailStarved else { return minStart }
        return window.lowerBound
    }

    /// D1: добор/перестроение меню разрешено тянуть назад, но не раньше конца предыдущего
    /// акта (иначе акт начнётся материалом, уже показанным выше по хронометражу) и никогда
    /// не сужает окно снизу.
    static func widenedStarvedWindow(window: ClosedRange<Double>, lastActEnd: Double,
                                     backward: Double = starvedWidenBackwardSeconds) -> ClosedRange<Double> {
        let floor = max(0.0, lastActEnd)
        let lower = min(window.lowerBound, max(window.lowerBound - backward, floor))
        return lower...window.upperBound
    }

    /// D1: доборка недобранного акта. Акт 4 сохраняет опору «финал замыкает акт» (правило 6):
    /// предфинальный ряд вместе с доборкой сортируется хронологически, финал остаётся последним.
    /// Акты I–III после правила 8 валидатора монтируются хронологически, поэтому доборка
    /// вставляется в общий хронологический ряд, а не перед «последним» сегментом — этим после
    /// сортировки оказывается самая поздняя сцена акта. Строка деградации возвращается всегда, в том
    /// числе при нуле добавленных сегментов — замеренный голодный акт IV молчал именно там.
    static func applyTopUp(into segments: [TimeSegment], additions: [TimeSegment],
                           actType: LongformActType, starved: Bool, deficitPercent: Int,
                           widenedLowerBound: Double) -> (segments: [TimeSegment], notice: String) {
        var accepted: [TimeSegment] = []
        for addition in additions.sorted(by: Self.isEarlier)
        where !Self.overlaps(addition, with: segments + accepted,
                             buffer: EssayActCompositionService.overlapBufferSeconds) {
            accepted.append(addition)
        }
        let merged: [TimeSegment]
        if accepted.isEmpty {
            merged = segments
        } else if actType == .catharsis {
            // финал правила 6 замыкает акт, а предфинальный ряд (вместе с доборкой) идёт по
            // хронометражу: доборка ищется в окне, расширенном назад, и вставка «кучей перед
            // финалом» возвращала бы ровно тот back-jump, который правило 8 убирает
            if let finale = segments.last {
                merged = (Array(segments.dropLast()) + accepted).sorted(by: Self.isEarlier) + [finale]
            } else {
                merged = accepted
            }
        } else {
            merged = (segments + accepted).sorted(by: Self.isEarlier)
        }
        let head = "composeArc \(actType.rawValue)"
        let notice = starved
            ? "\(head): акт недобран \(deficitPercent)% — добор расширен назад до \(Int(widenedLowerBound))с, добавлено \(accepted.count) сегм."
            : "\(head): недобор \(deficitPercent)% — эвристикой добавлено \(accepted.count) сегм."
        return (merged, notice)
    }

    /// Детерминизм: при равных стартах порядок решают концы сегментов.
    private static func isEarlier(_ left: TimeSegment, _ right: TimeSegment) -> Bool {
        if left.start != right.start { return left.start < right.start }
        return left.end < right.end
    }

    /// D6: пустое меню на разреженном окне обязано быть видно и когда перестроенное назад
    /// меню тоже пусто, и когда расширять некуда (обе ветки раньше молчали).
    static func emptyMenuNotice(actType: LongformActType, window: ClosedRange<Double>,
                                widened: ClosedRange<Double>?, candidates: Int) -> String {
        let head = "composeArc \(actType.rawValue): меню пустое в окне \(Int(window.lowerBound))–\(Int(window.upperBound))с"
        guard let widened, widened != window else {
            return "\(head) — назад расширить некуда, кандидатов \(candidates)"
        }
        return "\(head) — перестроено на расширенном назад \(Int(widened.lowerBound))–\(Int(widened.upperBound))с, кандидатов тоже \(candidates)"
    }

    /// F2: деградация «меню голодает за предыдущим актом» обязана быть видна с числами: границы
    /// окна, хронологичный minStart, ослабленный старт и итоговое число кандидатов (0 — тоже
    /// легальный ответ, он отличается от «меню собран, но LLM молчит»). «Перестроено» — потому
    /// что меню при нуле кандидатов не собрано вовсе, а переворот хвоста в обратную сторону
    /// интервала печатал бы бессмыслицу.
    static func relaxedMenuNotice(actType: LongformActType, window: ClosedRange<Double>,
                                  minStart: Double, menuStart: Double,
                                  candidates: Int) -> String {
        let hunger = minStart <= window.upperBound
            ? "хвост окна \(Int(minStart))–\(Int(window.upperBound))с голодает"
            : "после хронологичного старта \(Int(minStart))с окна не остаётся (конец \(Int(window.upperBound))с)"
        return "composeArc \(actType.rawValue): \(hunger) — меню перестроено на границу окна \(Int(window.lowerBound))–\(Int(window.upperBound))с, старт поиска \(Int(minStart))→\(Int(menuStart))с, кандидатов \(candidates)"
    }

    /// D17: механический якорь финала — последние кадры плёнки, которые скорер по диалогам
    /// достать не может (минимальная длина сцены + гейт завершённой мысли). Каждый отказ
    /// обязан быть виден в логе: безмолвная деградация запрещена.
    static func wordlessEndingClip(filmDuration: Double, transcriptSegments: [TranscriptSegment],
                                   coveredUntil: Double, reservedBy: [TimeSegment])
        -> (clip: TimeSegment, wordless: Bool)? {
        guard filmDuration > Self.wordlessTailMargin else {
            Self.logger.notice("финальный якорь не взят: хронометраж плёнки \(Int(filmDuration), privacy: .public)с ≤ отступа от титров \(Int(Self.wordlessTailMargin), privacy: .public)с")
            return nil
        }
        guard coveredUntil < filmDuration * Self.filmEndReachedFraction else {
            Self.logger.notice("финальный якорь не взят: акт IV уже дошёл до \(Int((coveredUntil / filmDuration * 100).rounded()), privacy: .public)% плёнки (порог \(Int(Self.filmEndReachedFraction * 100), privacy: .public)%)")
            return nil
        }
        let end = filmDuration - Self.wordlessTailMargin
        let duration = min(Self.wordlessClipMaxDuration, max(0.0, end - coveredUntil))
        guard duration >= Self.wordlessClipMinDuration else {
            Self.logger.notice("финальный якорь не взят: от \(Int(coveredUntil), privacy: .public)с до \(Int(end), privacy: .public)с остаётся \(Int(duration), privacy: .public)с < минимума \(Int(Self.wordlessClipMinDuration), privacy: .public)с")
            return nil
        }
        let clip = TimeSegment(start: end - duration, end: end)
        guard !Self.overlaps(clip, with: reservedBy,
                             buffer: EssayActCompositionService.overlapBufferSeconds) else {
            Self.logger.notice("финальный якорь не взят: \(Int(clip.start), privacy: .public)–\(Int(clip.end), privacy: .public)с пересекается с занятным в буфере \(Int(EssayActCompositionService.overlapBufferSeconds), privacy: .public)с")
            return nil
        }

        let inside = transcriptSegments.filter { $0.end > clip.start && $0.start < clip.end }
        let words = inside.reduce(0) { total, segment in
            total + (segment.words.count > 0
                     ? segment.words.count
                     : segment.text.split(whereSeparator: { $0.isWhitespace }).count)
        }
        let density = clip.duration > 0 ? Double(words) / clip.duration : 0.0
        let suspicious = inside.filter { TranscriptSuspicion.isSuspicious($0) }
        if density >= Self.wordlessDensityThreshold, !suspicious.isEmpty {
            Self.logger.notice("финал не взят: хвост плёнки — мусор распознавания (\(suspicious.count, privacy: .public) подозрительных сегментов из \(inside.count, privacy: .public), плотность \(String(format: "%.2f", density), privacy: .public) сл/с)")
            return nil
        }
        let wordless = density < Self.wordlessDensityThreshold
        if !wordless {
            Self.logger.notice("финальный якорь взят с речью: \(inside.count, privacy: .public) сегм., плотность \(String(format: "%.2f", density), privacy: .public) сл/с, подозрительных 0 — субтитры остаются")
        }
        return (clip, wordless)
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
