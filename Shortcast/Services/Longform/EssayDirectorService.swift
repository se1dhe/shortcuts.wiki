import Foundation
import MLXLMCommon
import OSLog

/// Оркестратор стадий AI-режиссёра: окна актов (бит-карта или легаси) → меню кандидатов
/// директора + культ-расширения → поктовая LLM-композиция → жёсткая валидация → сборка арки
/// с отчётом композиции. НИКОГДА не бросает: каждый провал деградирует до эвристики акта или
/// легаси-окон — сборка эссе не падает целиком.
/// B2: три сквозных правила оркестратора. (1) Ход только вперёд: пол поиска кандидатов —
/// хронологичный старт акта, релаксация двигает ТОЛЬКО верх окна, а `monotonicEnvelope` снимает
/// любой сегмент, начавшийся раньше конца предыдущего акта. (2) Бюджет акта считают
/// `voicedDuration` — озвученные секунды; молчание больше не закрывает `voicedFillMinimum`
/// (F4: у СЫРОГО хронометража свой коридор `budgetFillMinimum`–`budgetFillMaximum`, меры
/// не взаимозаменяемы). (3) Синтетического молчаливого сегмента нет: пустой акт остаётся пустым.
/// F6: на акт — РОВНО ОДНА `.notice` (`actReportNotice`), промежуточные деградации становятся её
/// «причинами». F3: огибающая — последний механический этап, и резерв ревью заперт её же
/// коридором (`actCorridor`), чтобы снятая перемотка не вернулась через swap.
struct EssayDirectorService: Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayDirector")

    private static let canonicalOrder: [LongformActType] = [.hook, .downfall, .struggle, .catharsis]
    private static let actProgressFractions: [Double] = [0.10, 0.14, 0.18, 0.22]

    /// D1/B2: насколько разрешено тянуть доборку и перестройку меню ВПЕРЁД от хронологичного
    /// старта акта. Назад — никогда: откат нижней границы окна назад начинал акт IV на
    /// 7349.4с после конца акта III на 8046.8с (прогон 2026-10-18, −697с).
    static let starvedWidenForwardSeconds: Double = 240.0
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
    /// Z2: потолок БЕЗМОЛВНОГО эфира посреди эссе, доля целевой длительности. Молчаливый
    /// материал приходит только из терминальных путей (`terminalClip` 20–50с и механический
    /// якорь D17 20–45с): он минует гейт речи `minClipSpeechCoverage` и не считается ни в
    /// `voicedDuration`, ни в `filledPercent` — то есть бюджетная арифметика его не ограничивает
    /// вовсе. Замер прогона 2026-10-18: 511с клипов с нулевой речью, 240с из них — внутри акта.
    /// 6% от 780с = 46.8с, то есть ровно один механический якорь (`wordlessClipMaxDuration` 45с)
    /// с запасом на границу — нормальный финальный приём в потолок не попадает и снят быть не
    /// может; снимается именно избыток посреди эссе.
    static let midEssaySilentCapFraction: Double = 0.06
    /// Z2: сколько безмолвных клипов разрешено ВТЕМНУЮ эссе (без финального приёма). Число —
    /// 1: второй глухой кусок рядом с первым зритель читает как сбой монтажа, а не как приём.
    static let midEssaySilentClipCap: Int = 1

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
        // B2: реальный конец плёнки — потолок форвард-релаксации и фильтр кандидата-спасителя
        let filmEnd = filmDuration ?? total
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
            // F2/B2: одно измерение голода хвоста на весь акт — его же читают ленивая
            // форвард-релаксация D6 и доборка D1, поэтому «разреженное окно» и «добор вперёд»
            // не разъезжаются в числа. Замер 2026-10-18: акт III закончился на 8366с при окне
            // акта IV 7287–9837с → хвост 0.027 покрытия → 0 кандидатов меню → пустой акт IV.
            let tailStarved = Self.isWindowStarved(segments: segments, window: window,
                                                   minStart: minStart)
            // B2: пол поиска кандидатов — хронологичный старт акта. Ветка «потянуть назад до
            // границы окна» удалена: именно она делала перемотку −697с штатной механикой.
            let menuStart = Self.menuMinStart(window: window, minStart: minStart)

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
            // Экспандер сознательно не знает про minStart: его пол — нижняя граница переданного
            // окна, а от дублей его защищает usedRanges (буфер 25с), поэтому форвард-релаксация
            // доходит до него сама (в повторном проходе окно уже сдвинуто вперёд) и плотные окна
            // не сужаются.
            let expansions = expander.cultSceneCandidates(
                for: actCultMoments,
                in: window,
                segments: segments,
                actType: actType,
                usedRanges: usedRanges,
                startingID: menu.count + 1)
            var mergedMenu = Self.mergedMenu(menu: menu, expansions: expansions)

            // B2/D6: релаксация ленивая и ТОЛЬКО вперёд. Строгое меню из хронологичного пола
            // строится всегда первым; форвард-окно разбираем лишь когда строгий проход не дал
            // ни одного кандидата — иначе плотный акт тасовался бы материалом хвоста, а пустой
            // хвост всё равно оставался бы пустым.
            // F6: РОВНО ОДНА `.notice` на акт. Деградации (пустое/перестроенное меню, доборка,
            // спасение) не печатаются по пути, а собираются в «причины» итоговой строки акта —
            // прежде на голодном акте про один дефект выходило 3–4 строки.
            var actReasons: [String] = []
            var menuWindow = window
            if mergedMenu.isEmpty {
                let relaxed = Self.forwardRelaxedWindow(window: window, minStart: menuStart,
                                                        budget: budget, filmEnd: filmEnd)
                if relaxed.upperBound > relaxed.lowerBound, relaxed != window {
                    let retryMenu = director.candidateSceneMenu(
                        from: segments,
                        in: relaxed,
                        minStartTime: relaxed.lowerBound,
                        usedRanges: usedRanges,
                        sceneTargetDuration: sceneTarget,
                        concept: concept,
                        actType: actType,
                        cultMoments: actCultMoments,
                        maxCandidates: EssayActCompositionService.maxMenuCandidates)
                    let retryExpansions = expander.cultSceneCandidates(
                        for: actCultMoments,
                        in: relaxed,
                        segments: segments,
                        actType: actType,
                        usedRanges: usedRanges,
                        startingID: retryMenu.count + 1)
                    let retry = Self.mergedMenu(menu: retryMenu, expansions: retryExpansions)
                    if !retry.isEmpty {
                        mergedMenu = retry
                        menuWindow = relaxed
                        // F6: не печатается сразу — строка уходит в «причины» итога акта
                        actReasons.append(Self.relaxedMenuNotice(
                            actType: actType, window: window, minStart: minStart,
                            menuStart: menuStart, relaxed: relaxed, candidates: retry.count))
                    } else {
                        actReasons.append(Self.emptyMenuNotice(
                            actType: actType, window: window, relaxed: relaxed, candidates: 0))
                    }
                } else {
                    actReasons.append(Self.emptyMenuNotice(
                        actType: actType, window: window, relaxed: nil, candidates: 0))
                }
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
                conceptTagline: concept.tagline, takenTaglines: takenTaglines,
                // F1: без `theme` правило 11 не исполнялось НИ РАЗУ в production (только в
                // прямых тестах валидатора); лексемы берутся из того же словаря директора.
                theme: concept)

            var actSegments: [TimeSegment]
            var tagline: String?
            var source: EssayActSource
            // F7: снятое считается РАЗНЫМИ причинами — мусорные id LLM, снятия правила 10
            // (разброс) и правила 11 (тема) не должны сливаться в «отброшено невалидных id».
            var droppedInvalidIDs = 0
            var droppedScattered = 0
            var droppedThemed = 0

            if let validated {
                actSegments = validated.segments
                tagline = validated.tagline
                source = .llm
                droppedInvalidIDs = validated.dropped
                droppedScattered = validated.droppedScattered
                droppedThemed = validated.droppedThemed

                // Недобор ниже `voicedFillMinimum` ОЗВУЧЕННЫХ секунд (B2: хронометраж молчаливого
                // футажа бюджет не закрывает; F4: у озвучки СВОЙ порог, а не пол сырого коридора
                // 85% — при гейте речи 0.35 «озвучка ≥ 85% бюджета» недостижима в принципе).
                // Доборка идёт вперёд — окно, расширенное назад, начинало акт
                // раньше конца предыдущего, ровно тот back-jump, который убивает огибающая.
                let llmVoiced = Self.voicedDuration(segments: actSegments, transcript: transcript)
                if llmVoiced < budget * EssayActCompositionService.voicedFillMinimum {
                    let topUpWindow = tailStarved
                        ? Self.forwardRelaxedWindow(window: window, minStart: minStart,
                                                    budget: budget, filmEnd: filmEnd)
                        : window
                    let topUp = director.heuristicActSegments(
                        from: segments,
                        in: topUpWindow,
                        minStartTime: minStart,
                        usedRanges: usedRanges + actSegments,
                        targetDuration: max(0.0, budget - llmVoiced),
                        concept: concept,
                        actType: actType,
                        chainCeiling: chainCeiling,
                        cultMoments: actCultMoments)
                    let topped = Self.applyTopUp(
                        into: actSegments, additions: topUp, actType: actType, starved: tailStarved,
                        deficitPercent: budget > 0
                            ? 100 - Int((llmVoiced / budget * 100).rounded()) : 100,
                        relaxedUpperBound: topUpWindow.upperBound)
                    actSegments = topped.segments
                    actReasons.append(topped.notice)
                    // Z1: доборка обязана пройти те же правила, что утвердил валидатор.
                    // Снятие применяется только пока акт остаётся ≥ `budgetFillMinimum`
                    // сырого хронометража — иначе остаётся добранним, а дефект виден числом.
                    if topped.segments.count != validated.segments.count {
                        let again = Self.revalidateAfterTopUp(
                            topped: actSegments, menu: mergedMenu, cues: segments,
                            budget: budget, actType: actType, theme: concept)
                        actSegments = again.segments
                        droppedScattered += again.droppedScattered
                        droppedThemed += again.droppedThemed
                        if let notice = again.notice { actReasons.append(notice) }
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
                actSegments = heuristic
                tagline = nil
                // B2: синтетический молчаливый блок удалён — директор больше не возвращает
                // таких сегментов (LongformNarrativeDirector :343 отдаёт []), а пустой акт
                // честнее 477с тишины: ниже одна `.notice` с числами и попытка спасения.
                source = .heuristic
            }

            // B2: гарантия непустого акта БЕЗ отката. Пусто после строгого и форвард-прохода —
            // берём один невспользованный кандидат с максимальным речевым покрытием в
            // [menuStart, filmEnd]. Кандидатов нет — акт остаётся пустым, и это видно.
            if actSegments.isEmpty {
                let pool = mergedMenu.isEmpty
                    ? director.candidateSceneMenu(
                        from: segments,
                        in: menuStart ... max(menuStart, filmEnd),
                        minStartTime: menuStart,
                        usedRanges: usedRanges,
                        sceneTargetDuration: sceneTarget,
                        concept: concept,
                        actType: actType,
                        cultMoments: actCultMoments,
                        maxCandidates: EssayActCompositionService.maxMenuCandidates)
                    : mergedMenu
                if let rescue = Self.rescueCandidate(from: pool, minStart: menuStart,
                                                      filmEnd: filmEnd, usedRanges: usedRanges) {
                    actSegments = [rescue.range]
                    tagline = nil
                    source = .heuristic
                    actReasons.append(Self.rescueNotice(
                        actType: actType, candidate: rescue, minStart: menuStart,
                        voiced: Self.voicedDuration(segments: actSegments, transcript: transcript),
                        budget: budget))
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
                    filmDuration: filmEnd,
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

            // B2/F7: ОДИН расчёт `filledPercent` на акт — озвученными секундами. Раньше та же
            // величина присваивалась пятью ветками (LLM, доборка, эвристика, спасение, итог) и
            // всё равно перезаписывалась последней; теперь ветки только меняют `actSegments`.
            // Молчаливый футаж (в том числе разрешённый безмолвный финал D17) бюджет не закрывает.
            let actVoiced = Self.voicedDuration(segments: actSegments, transcript: transcript)
            let actRaw = actSegments.reduce(0.0) { $0 + $1.duration }
            let filledPercent = budget > 0 ? actVoiced / budget : 0
            // F6: отдельный текст состояния акта нужен только одному случаю — акт пуст, а
            // объяснить его нечем (меню было, LLM и эвристика молчали, спасать нечего).
            if actSegments.isEmpty, actReasons.isEmpty {
                actReasons.append(Self.underfilledActNotice(actType: actType, budget: budget,
                                                            voiced: actVoiced, segments: 0))
            }

            // Z1: правило 10 исполняется валидатором ДО доборки и спасения, а эти две ветки
            // мутируют акт позже — удалённый «дальний» клип мог вернуться молча. Снимаем
            // остаток числом в строке акта: снимать его снова нельзя, это умножило бы недобор.
            let spread = Self.spreadReport(segments: actSegments)
            if spread.overLimit > 0 {
                actReasons.append(Self.residualSpreadNotice(
                    overLimit: spread.overLimit, maxGap: spread.maxGap))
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
            // D8+F6: одна строка на акт вместо прежних «итог акта + notice доборки + notice
            // пустого меню + notice директора». Числа те же, плюс снятое разными причинами.
            let report = Self.actReportNotice(
                actIndex: actIndex, actType: actType, source: source, segments: actSegments.count,
                voiced: actVoiced, raw: actRaw, budget: budget,
                asked: selection?.orderedSceneIDs.count ?? 0,
                droppedInvalidIDs: droppedInvalidIDs, droppedScattered: droppedScattered,
                droppedThemed: droppedThemed, reasons: actReasons)
            Self.logger.notice("\(report, privacy: .public)")
        }

        // (5) Арка: дескрипторы актов, тэглайны от LLM-композиции, паритет summary/mood с buildArc
        var acts = Self.canonicalOrder.enumerated().map { actIndex, actType in
            LongformAct(
                type: actType,
                title: descriptors[actIndex].title,
                dramaticBeat: descriptors[actIndex].beat,
                tagline: outcomes[actIndex].tagline,
                segments: actSegmentsByIndex[actIndex])
        }

        // B2: монотонная огибающая — последний механический страж порядка, после него
        // перемотка физически невозможна: ни один снятый сегмент не начинается раньше конца
        // уже принятого материала. Снятое видно одной строкой с числом и границами.
        let envelope = Self.monotonicEnvelope(acts: acts)
        acts = envelope.acts
        if let notice = envelope.notice {
            Self.logger.notice("\(notice, privacy: .public)")
        }
        // Z2: после огибающей по актам идёт единственный страж молчания: безмолвный футаж
        // сверх потолка снимается (финальный приём остаётся всегда), а снятое видно одной
        // строкой с числами. Терминальные и wordless-интервалы пересобираются из уже
        // урезанных актов ниже — футажа, которого в эссе нет, там остаться не может.
        let silence = Self.capSilentAirtime(acts: acts, transcript: transcript,
                                            targetDuration: clampedTarget)
        acts = silence.acts
        if let notice = silence.notice {
            Self.logger.notice("\(notice, privacy: .public)")
        }
        let alignedSegments = acts.map(\.segments)
        // Клипы, снятые огибающей, вычёркиваются из терминальных и wordless-интервалов:
        // рендер и ревью не должны видеть футажа, которого в эссе нет.
        appendedTerminalClips = appendedTerminalClips.filter { clip in
            alignedSegments.contains { segments in segments.contains(clip) }
        }
        wordlessSpans = wordlessSpans.filter { span in
            alignedSegments.contains { segments in segments.contains(span) }
        }
        actSegmentsByIndex = alignedSegments
        for actIndex in outcomes.indices {
            outcomes[actIndex].segments = alignedSegments[actIndex]
            let voiced = Self.voicedDuration(segments: alignedSegments[actIndex],
                                             transcript: transcript)
            outcomes[actIndex].filledPercent = budgets[actIndex] > 0
                ? voiced / budgets[actIndex] : 0
        }

        // Резерв для ревью-свапов: топ-5 невыбранных кандидатов акта без пересечений
        // с его сценами и с терминальными клипами (выровненными огибающей). F3: резерв
        // дополнительно заперт хронологическим коридором акта — кандидат, который огибающая
        // уже сняла как перемотку, не имеет права вернуться в монтаж через swap.
        let reserveByAct = (0..<Self.canonicalOrder.count).map { actIndex in
            Self.actReserve(
                candidates: actMenusByIndex[actIndex],
                actSegments: actSegmentsByIndex[actIndex],
                terminalClips: appendedTerminalClips,
                corridor: Self.actCorridor(actIndex: actIndex, acts: alignedSegments))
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

    /// D1/B2: «разреженное» окно — после хронологичного старта акта реплики покрывают меньше
    /// starvedSpeechCoverage его хронометража (хвост фильма с Whisper-мусором именно такое).
    /// Покрытие считает `TranscriptMetrics.coverage` — одна реализация на проект. Порог 0.25
    /// относится к окнам актов; `TranscriptMetrics.quietWindowCoverage` 0.1 — это другой тест
    /// (кью в тишине), их нельзя путать.
    static func isWindowStarved(segments: [TranscriptSegment], window: ClosedRange<Double>,
                                minStart: Double) -> Bool {
        let lower = max(window.lowerBound, minStart)
        let upper = window.upperBound
        guard upper > lower else { return true }
        return TranscriptMetrics.coverage(segments: segments, in: lower...upper)
            < Self.starvedSpeechCoverage
    }

    /// B2/F7: пол поиска кандидатов акта — строго хронологичный старт. В ветке вызова
    /// (`minStart` уже `max(window.lowerBound, lastActEnd + 1)`) это ИДЕНТИЧНОСТЬ: функция
    /// оставлена как точка нормализации для прямых тестов и как единственное место, где
    /// правило «назад никогда» высказано явно; новый путь обязан вызывать её, а не писать
    /// `max` на месте. Голодный хвост лечит только форвард-релаксация `forwardRelaxedWindow`.
    static func menuMinStart(window: ClosedRange<Double>, minStart: Double) -> Double {
        max(window.lowerBound, minStart)
    }

    /// B2: единственная разрешённая релаксация окна — ВПЕРЁД. Пол никогда не занижается
    /// (он равен хронологичному старту), потолок = max(границы окна, min(filmEnd, старт +
    /// 2·бюджета)) — бюджетный горизонт для плотных актов, и дополнительно `forward` секунд
    /// от старта для голодных хвостов; за реальный конец плёнки не выходим никогда.
    static func forwardRelaxedWindow(window: ClosedRange<Double>, minStart: Double, budget: Double,
                                     filmEnd: Double,
                                     forward: Double = starvedWidenForwardSeconds) -> ClosedRange<Double> {
        let lower = max(window.lowerBound, minStart)
        let briefUpper = max(window.upperBound, lower + 2.0 * max(budget, 0.0))
        let reachUpper = lower + max(forward, 0.0)
        // Потолок срезается реальным концом плёнки даже если само окно (бит-карта) за него
        // зашло: за 2010-й секундой 2000-секундной плёнки материала нет, и просить его нельзя.
        return lower...max(lower, min(filmEnd, max(briefUpper, reachUpper)))
    }

    /// B2: озвученные секунды монтажа: хронометраж клипа × доля речи внутри него. Бюджет акта
    /// и `filledPercent` считаются по этой величине, поэтому 477с молчаливого футажа прогона
    /// 2026-10-18 больше не выглядят как выполненный `budgetFillMinimum`. Безмолвный финал D17
    /// остаётся легальным кадром — просто он не кормит бюджет.
    static func voicedDuration(segments: [TimeSegment], transcript: Transcript) -> Double {
        let cues = transcript.segments
        return segments.reduce(0.0) { total, segment in
            guard segment.end > segment.start else { return total }
            let coverage = TranscriptMetrics.coverage(segments: cues, in: segment.start...segment.end)
            return total + segment.duration * coverage
        }
    }

    /// B2: кандидат-спаситель пустого акта — невспользованный кандидат с максимальным речевым
    /// покрытием в [minStart, filmEnd]. Старт не раньше пола, потолок — реальный конец плёнки,
    /// речь не ниже гейта директора, дубли отсекает тот же буфер 25с. Nil — кандидата нет, и
    /// акт честно остаётся пустым (пустой акт с `.notice` лучше молчаливой синтетики).
    static func rescueCandidate(from candidates: [SceneCandidate], minStart: Double,
                                filmEnd: Double, usedRanges: [TimeSegment],
                                speechFloor: Double = LongformNarrativeDirector.minClipSpeechCoverage)
        -> SceneCandidate? {
        candidates
            .filter { candidate in
                candidate.range.start >= minStart
                    && candidate.range.end <= filmEnd
                    && candidate.speechCoverage >= speechFloor
                    && !overlaps(candidate.range, with: usedRanges,
                                 buffer: EssayActCompositionService.overlapBufferSeconds)
            }
            .sorted { left, right in
                if left.speechCoverage != right.speechCoverage {
                    return left.speechCoverage > right.speechCoverage
                }
                if left.score != right.score { return left.score > right.score }
                if left.range.start != right.range.start { return left.range.start < right.range.start }
                return left.id < right.id
            }
            .first
    }

    /// B2: монотонная огибающая порядка эссе. Идём по каноническому порядку и держим бегущий
    /// максимум конца: любой сегмент, начавшийся раньше этой границы, снимается — внутриактная
    /// и межактная перемотка запрещены одинаково (инвариант: ∀ акт i>0 min(start) ≥ max(end)
    /// предыдущего). Снятое обязано быть видимым: одна строка с числом сегментов и границами,
    /// плюс отметка «акт опустел», если акт потерял последний сегмент.
    static func monotonicEnvelope(acts: [LongformAct])
        -> (acts: [LongformAct], dropped: [(actIndex: Int, segments: [TimeSegment], boundary: Double)],
            notice: String?) {
        var boundary = 0.0
        var aligned: [LongformAct] = []
        var drops: [(actIndex: Int, segments: [TimeSegment], boundary: Double)] = []
        for (actIndex, act) in acts.enumerated() {
            var kept: [TimeSegment] = []
            var removed: [TimeSegment] = []
            var removedAt: Double?
            for segment in act.segments {
                if segment.start >= boundary {
                    kept.append(segment)
                    boundary = max(boundary, segment.end)
                } else {
                    if removedAt == nil { removedAt = boundary }
                    removed.append(segment)
                }
            }
            if let gate = removedAt, !removed.isEmpty {
                drops.append((actIndex: actIndex, segments: removed, boundary: gate))
            }
            var corrected = act
            corrected.segments = kept
            aligned.append(corrected)
        }
        guard !drops.isEmpty else { return (aligned, [], nil) }

        let total = drops.reduce(0) { $0 + $1.segments.count }
        let details = drops.map { drop in
            let from = drop.segments.map(\.start).min() ?? 0.0
            let until = drop.segments.map(\.end).max() ?? 0.0
            let actType = aligned[drop.actIndex].type
            let emptied = aligned[drop.actIndex].segments.isEmpty ? " — акт опустел" : ""
            return "акт \(Self.romanNumeral(drop.actIndex)) «\(actType.rawValue)»: снято "
                + "\(drop.segments.count) сегм. \(Int(from))–\(Int(until))с раньше границы "
                + "\(Int(drop.boundary))с\(emptied)"
        }.joined(separator: "; ")
        let notice = "composeArc: порядок эссе выровнен по хронометражу — снято \(total) сегм. раньше "
            + "границ актов: \(details)"
        return (aligned, drops, notice)
    }

    /// Z2: потолок безмолвного эфира. Безмолвным считается клип с речевым покрытием ниже
    /// гейта `LongformNarrativeDirector.minClipSpeechCoverage`: выше этого пола материал в эссе
    /// не проходит (меню, чейнинг и доборка стоят на ОДНОМ гейте), поэтому «ниже пола» =
    /// терминальный путь — безмолвный культ-финал или механический якорь D17.
    /// Снимается именно избыток ПОСРЕДИ эссе: кандидаты на снятие идут от длинного к короткому,
    /// пока остаток не влезет в `midEssaySilentCapFraction` цели И в `midEssaySilentClipCap`
    /// клипов. Самый поздний по хронометражу безмолвный клип — финальный приём, согласованный
    /// пользователем раньше, — не снимается никогда. Ровно одна строка с числами
    /// «оставлено Nс из Mс»; вызывающий обязан напечатать её ОДНОЙ `.notice`.
    static func capSilentAirtime(acts: [LongformAct], transcript: Transcript,
                                 targetDuration: Double)
        -> (acts: [LongformAct], keptSilentSeconds: Double, silentSeconds: Double,
            removed: [TimeSegment], notice: String?) {
        struct SilentClip {
            let actIndex: Int
            let segmentIndex: Int
            let segment: TimeSegment
        }
        var silent: [SilentClip] = []
        for (actIndex, act) in acts.enumerated() {
            for (segmentIndex, segment) in act.segments.enumerated()
            where TranscriptMetrics.coverage(segments: transcript.segments,
                                             in: segment.start ... segment.end)
                    < LongformNarrativeDirector.minClipSpeechCoverage {
                silent.append(SilentClip(actIndex: actIndex, segmentIndex: segmentIndex,
                                         segment: segment))
            }
        }
        let silentSeconds = silent.reduce(0.0) { $0 + $1.segment.duration }
        guard let deviceIndex = silent.indices.max(by: { left, right in
            let a = silent[left].segment
            let b = silent[right].segment
            if a.start != b.start { return a.start < b.start }
            return a.end < b.end
        }) else { return (acts, 0.0, 0.0, [], nil) }

        let capSeconds = max(0.0, targetDuration) * Self.midEssaySilentCapFraction
        // Жертвуют сначала самым длинным: один длинный провал слышнее двух коротких.
        let victims = silent.indices.filter { $0 != deviceIndex }.sorted { left, right in
            let a = silent[left].segment
            let b = silent[right].segment
            if a.duration != b.duration { return a.duration > b.duration }
            if a.start != b.start { return a.start < b.start }
            return left < right
        }
        var dropped = Set<Int>()
        var midSeconds = victims.reduce(0.0) { $0 + silent[$1].segment.duration }
        var midCount = victims.count
        for index in victims {
            guard midSeconds > capSeconds || midCount > Self.midEssaySilentClipCap else { break }
            dropped.insert(index)
            midSeconds -= silent[index].segment.duration
            midCount -= 1
        }
        guard !dropped.isEmpty else { return (acts, silentSeconds, silentSeconds, [], nil) }

        var indicesByAct: [Int: Set<Int>] = [:]
        for index in dropped {
            indicesByAct[silent[index].actIndex, default: []].insert(silent[index].segmentIndex)
        }
        var capped = acts
        for (actIndex, indices) in indicesByAct {
            capped[actIndex].segments = acts[actIndex].segments.enumerated()
                .filter { !indices.contains($0.offset) }
                .map(\.element)
        }
        let removed = dropped.sorted().map { silent[$0].segment }
        let removedSeconds = removed.reduce(0.0) { $0 + $1.duration }
        let device = silent[deviceIndex].segment
        let notice = "composeArc: безмолвный футаж ограничен потолком — оставлено "
            + "\(Int((silentSeconds - removedSeconds).rounded()))с из \(Int(silentSeconds.rounded()))с "
            + "глухого эфира, снято \(removed.count) клип. на \(Int(removedSeconds.rounded()))с посреди "
            + "эссе (потолок \(Int(capSeconds.rounded()))с = "
            + "\(Int((Self.midEssaySilentCapFraction * 100).rounded()))% цели "
            + "\(Int(targetDuration.rounded()))с, не больше \(Self.midEssaySilentClipCap) клипа); "
            + "финальный безмолвный приём \(Int(device.start))–\(Int(device.end))с сохранён"
        return (capped, silentSeconds - removedSeconds, silentSeconds, removed, notice)
    }

    /// D1/B2: доборка недобранного акта. Акт 4 сохраняет опору «финал замыкает акт» (правило 6):
    /// предфинальный ряд вместе с доборкой сортируется хронологически, финал остаётся последним.
    /// Акты I–III после правила 8 валидатора монтируются хронологически, поэтому доборка
    /// вставляется в общий хронологический ряд, а не перед «последним» сегментом — этим после
    /// сортировки оказывается самая поздняя сцена акта. Строка деградации возвращается всегда, в том
    /// числе при нуле добавленных сегментов — замеренный голодный акт IV молчал именно там.
    /// Добор смотрит строго ВПЕРЁД пола акта: окно, расширенное назад, добавляло материал,
    /// который зритель уже видел (прогон 2026-10-18, −697с).
    static func applyTopUp(into segments: [TimeSegment], additions: [TimeSegment],
                           actType: LongformActType, starved: Bool, deficitPercent: Int,
                           relaxedUpperBound: Double) -> (segments: [TimeSegment], notice: String) {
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
            // хронометражу: вставка «кучей перед финалом» возвращала бы ровно тот back-jump,
            // который правило 8 убирает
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
            ? "\(head): акт недобран \(deficitPercent)% по озвучке — добор расширен вперёд до \(Int(relaxedUpperBound))с, добавлено \(accepted.count) сегм."
            : "\(head): недобор \(deficitPercent)% по озвучке — эвристикой добавлено \(accepted.count) сегм."
        return (merged, notice)
    }

    /// Детерминизм: при равных стартах порядок решают концы сегментов.
    private static func isEarlier(_ left: TimeSegment, _ right: TimeSegment) -> Bool {
        if left.start != right.start { return left.start < right.start }
        return left.end < right.end
    }

    /// Остаточный разброс акта: максимум пропуска между соседними клипами в хронологическом
    /// порядке и сколько пропусков выше предела правила 10.
    static func spreadReport(segments: [TimeSegment]) -> (maxGap: Double, overLimit: Int) {
        let sorted = segments.sorted(by: isEarlier)
        guard sorted.count > 1 else { return (0, 0) }
        var maxGap = 0.0
        var overLimit = 0
        for (next, previous) in zip(sorted.dropFirst(), sorted) {
            let gap = next.start - previous.end
            guard gap > 0 else { continue }
            if gap > maxGap { maxGap = gap }
            if gap > EssayActCompositionService.maxInterSceneGapSeconds { overLimit += 1 }
        }
        return (maxGap, overLimit)
    }

    static func residualSpreadNotice(overLimit: Int, maxGap: Double) -> String {
        "разброс после доборки: \(overLimit) пропуск(ов) дальше \(Int(EssayActCompositionService.maxInterSceneGapSeconds))с, "
            + "максимум \(Int(maxGap))с — клип не снят, снятие уронило бы акт ниже добранного бюджета"
    }

    /// Z1: правила валидатора обязаны доживать до финального монтажа. `validate` работает на
    /// LLM-выборке, а доборка (`applyTopUp`) мутирует акт ПОСЛЕ него: замеренное следствие —
    /// 1728с между клипами одного акта, то есть пропуск, который правило 10 (`maxInterSceneGap
    /// Seconds`) уже сняло бы на входе. Объединённый набор проходит ТЕ ЖЕ правила второй раз
    /// (наложения и порядок — 3/8, перелёт бюджета — 4, разброс — 10, тема — 11): нового
    /// материала валидатор не получает — `candidates` это и есть сам акт, снимать нечего,
    /// он может только снять.
    /// Полнота акта — переговор: если после снятия СЫРОЙ хронометраж уходит под
    /// `budget × budgetFillMinimum`, снятие ОТКЛОНЯЕТСЯ целиком (акт остаётся добранним), а
    /// дефект становится видимым числом в «причинах» единственной строки акта. Отдельной
    /// `.notice` здесь нет (F6) — сам валидатор печатает строку на каждое снятие с числами.
    static func revalidateAfterTopUp(topped: [TimeSegment], menu: [SceneCandidate],
                                     cues: [TranscriptSegment], budget: Double,
                                     actType: LongformActType, theme: ThematicConcept?)
        -> (segments: [TimeSegment], droppedScattered: Int, droppedThemed: Int, notice: String?) {
        guard topped.count > 1, budget > 0 else { return (topped, 0, 0, nil) }

        // Кандидаты акта: менюшные (с их реальным скором, превью и культ-индексами) либо
        // синтезированные из таймкодов доборки. ids уникальны в рамках вызова.
        var pool: [SceneCandidate] = []
        var ids: [Int] = []
        var nextID = (menu.map(\.id).max() ?? 0) + 1
        for segment in topped {
            if let known = menu.first(where: { $0.range == segment }) {
                pool.append(known)
                ids.append(known.id)
            } else {
                let synthetic = SceneCandidate.make(id: nextID, range: segment, in: cues,
                                                   cultMoments: [], score: 0,
                                                   isCultExpansion: false)
                nextID += 1
                pool.append(synthetic)
                ids.append(synthetic.id)
            }
        }

        let selection = ActCompositionSelection(orderedSceneIDs: ids, cultMomentIDs: [], tagline: nil)
        guard let again = EssayActCompositionService.validate(
            selection: selection, candidates: pool, cultMoments: [], budget: budget,
            actType: actType, theme: theme) else { return (topped, 0, 0, nil) }

        let rawBefore = topped.reduce(0.0) { $0 + $1.duration }
        let rawAfter = again.segments.reduce(0.0) { $0 + $1.duration }
        let removed = topped.count - again.segments.count
        guard removed > 0 else {
            return (again.segments, again.droppedScattered, again.droppedThemed, nil)
        }
        let floor = budget * EssayActCompositionService.budgetFillMinimum
        guard rawAfter >= floor else {
            return (topped, 0, 0, "правила валидатора после доборки сняли бы \(removed) клип. "
                + "(осталось \(Int(rawAfter.rounded()))с сырого хронометража из "
                + "\(Int(rawBefore.rounded()))с при полу \(Int(floor.rounded()))с) — снятие отклонено, "
                + "акт оставлен добранним")
        }
        return (again.segments, again.droppedScattered, again.droppedThemed,
                "правила валидатора после доборки: снято \(removed) клип. (разброс "
                    + "\(again.droppedScattered), тема \(again.droppedThemed)), осталось "
                    + "\(Int(rawAfter.rounded()))с сырого хронометража из \(Int(rawBefore.rounded()))с "
                    + "при полу \(Int(floor.rounded()))с")
    }

    /// D8+B2+F6: ИТОГОВАЯ И ЕДИНСТВЕННАЯ строка акта. Прежний прогон печатал на одном
    /// голодном акте 3–4 `.notice` про один и тот же дефект (пустое меню + notice директора
    /// из строгого прохода + notice директора из форвард-прохода + строка D8): теперь
    /// деградации собраны в «причины», а числам акта место здесь.
    /// F4: обе меры названы своими единицами — ОЗВУЧЕННЫЕ секунды сверяются с
    /// `voicedFillMinimum`, СЫРОЙ хронометраж с коридором `budgetFillMinimum`–`budgetFillMaximum`;
    /// одна и та же цифра без названия меры читалась в двух слоях по-разному.
    /// F7: снятое разделено по причинам — несуществующие/дублирующиеся id, разброс (правило 10)
    /// и тема (правило 11).
    static func actReportNotice(actIndex: Int, actType: LongformActType, source: EssayActSource,
                                segments: Int, voiced: Double, raw: Double, budget: Double,
                                asked: Int, droppedInvalidIDs: Int, droppedScattered: Int,
                                droppedThemed: Int, reasons: [String]) -> String {
        let percent = budget > 0 ? Int((voiced / budget * 100).rounded()) : 0
        let rawPercent = budget > 0 ? Int((raw / budget * 100).rounded()) : 0
        let voicedFloor = Int((EssayActCompositionService.voicedFillMinimum * 100).rounded())
        let rawFloor = Int((EssayActCompositionService.budgetFillMinimum * 100).rounded())
        let rawCeiling = Int((EssayActCompositionService.budgetFillMaximum * 100).rounded())
        let body = reasons.isEmpty
            ? "деградаций нет"
            : "причины: " + reasons.joined(separator: " | ")
        return "composeArc акт \(Self.romanNumeral(actIndex)) «\(actType.rawValue)\": собрано "
            + "\(Int(voiced.rounded()))с озвучки из бюджета \(Int(budget.rounded()))с (\(percent)%, пол \(voicedFloor)%), "
            + "сырой хронометраж \(Int(raw.rounded()))с (\(rawPercent)%, коридор \(rawFloor)–\(rawCeiling)%), "
            + "сегментов \(segments), источник \(source.rawValue), LLM просил \(asked) id, снято: "
            + "мусорных id \(droppedInvalidIDs), разброс (правило 10) \(droppedScattered), "
            + "вне темы (правило 11) \(droppedThemed); \(body)"
    }

    /// B2: акт пуст или поднаполнен по ОЗВУЧЕННОМУ времени — единственный видимый текст вместо
    /// удалённого синтетического молчаливого блока. Пустой акт с числами честнее 477с тишины,
    /// закрытой «синтетикой» с filledPercent 1.0.
    static func underfilledActNotice(actType: LongformActType, budget: Double, voiced: Double,
                                     segments: Int) -> String {
        let percent = budget > 0 ? Int((voiced / budget * 100).rounded()) : 0
        let state = segments == 0 ? "акт пуст" : "акт поднаполнен"
        return "composeArc \(actType.rawValue): \(state) — озвучено \(Int(voiced.rounded()))с из "
            + "бюджета \(Int(budget.rounded()))с (\(percent)%), сегментов \(segments); "
            + "синтетический молчаливый блок запрещён"
    }

    /// B2: спасение пустого акта одним кандидатом вперёд — тоже видимая деградация с числами.
    static func rescueNotice(actType: LongformActType, candidate: SceneCandidate, minStart: Double,
                             voiced: Double, budget: Double) -> String {
        let coverage = Int((candidate.speechCoverage * 100).rounded())
        let percent = budget > 0 ? Int((voiced / budget * 100).rounded()) : 0
        return "composeArc \(actType.rawValue): акт пуст после форвард-прохода — взят единственный "
            + "кандидат \(Int(candidate.range.start))–\(Int(candidate.range.end))с с речью \(coverage)% "
            + "вперёд от пола \(Int(minStart))с, озвучено \(Int(voiced.rounded()))с из бюджета "
            + "\(Int(budget.rounded()))с (\(percent)%)"
    }

    /// D6/B2: пустое меню на голодном окне обязано быть видно и когда перестроенное ВПЕРЁД меню
    /// тоже пусто, и когда расширять некуда (обе ветки раньше молчали).
    static func emptyMenuNotice(actType: LongformActType, window: ClosedRange<Double>,
                                relaxed: ClosedRange<Double>?, candidates: Int) -> String {
        let head = "composeArc \(actType.rawValue): меню пустое в окне \(Int(window.lowerBound))–\(Int(window.upperBound))с"
        guard let relaxed, relaxed != window else {
            return "\(head) — вперёд расширять некуда (пол \(Int(window.lowerBound))с, конец \(Int(window.upperBound))с), кандидатов \(candidates)"
        }
        return "\(head) — перестроено на расширенном вперёд \(Int(relaxed.lowerBound))–\(Int(relaxed.upperBound))с, кандидатов тоже \(candidates)"
    }

    /// F2/B2: деградация «меню голодает после предыдущего акта» обязана быть видна с числами:
    /// границы окна, хронологичный minStart, пол поиска, форвард-окно и итоговое число кандидатов
    /// (0 — тоже легальный ответ, он отличается от «меню собран, но LLM молчит»). «Перестроено» —
    /// потому что меню при нуле кандидатов не собрано вовсе, а переворот хвоста в обратную
    /// сторону интервала печатал бы бессмыслицу.
    static func relaxedMenuNotice(actType: LongformActType, window: ClosedRange<Double>,
                                  minStart: Double, menuStart: Double,
                                  relaxed: ClosedRange<Double>, candidates: Int) -> String {
        let hunger = minStart <= window.upperBound
            ? "хвост окна \(Int(minStart))–\(Int(window.upperBound))с голодает"
            : "после хронологичного старта \(Int(minStart))с окна не остаётся (конец \(Int(window.upperBound))с)"
        return "composeArc \(actType.rawValue): \(hunger) — меню перестроено на расширенном вперёд окне \(Int(relaxed.lowerBound))–\(Int(relaxed.upperBound))с, пол поиска \(Int(menuStart))с, кандидатов \(candidates)"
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

    /// F3: хронологический коридор акта — [конец всего предыдущего материала, старт самого
    /// раннего сегмента следующего акта]. Резерв ревью обязан жить внутри коридора: свап,
    /// вернувший кандидата за конец предыдущего акта, — это ровно та перемотка, которую
    /// снимает `monotonicEnvelope`, и без фильтра такой материал возвращался бы в монтаже
    /// на каждом ревью-прогоне (actSegmentsByIndex здесь уже ВЫРОВНЯН огибающей).
    /// Акт I не имеет нижней границы, акт IV — верхней (потолок плёнки кандидатам уже проверило
    /// меню).
    static func actCorridor(actIndex: Int, acts: [[TimeSegment]]) -> ClosedRange<Double> {
        let lower = actIndex > 0
            ? (acts[..<actIndex].flatMap { $0 }.map(\.end).max() ?? 0.0)
            : 0.0
        let upper = actIndex < acts.count - 1
            ? (acts[(actIndex + 1)...].flatMap { $0 }.map(\.start).min() ?? .infinity)
            : Double.infinity
        return lower...upper
    }

    private static func actReserve(candidates: [SceneCandidate], actSegments: [TimeSegment],
                                   terminalClips: [TimeSegment],
                                   corridor: ClosedRange<Double> = 0...(.infinity)) -> [SceneCandidate] {
        candidates
            .filter { candidate in
                candidate.range.start >= corridor.lowerBound
                    && candidate.range.end <= corridor.upperBound
            }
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
