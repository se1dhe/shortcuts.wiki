import Foundation
import OSLog

/// Реализация 4-актного режиссера длинных кинематографических видео Shortcast Cinema
/// Логи деградаций текстов акты не печатают отсюда: финальный писатель — пост-монтажная
/// стадия заземления, она и выдаёт единственную notice. Речевые же гейты живут здесь,
/// поэтому и единственные notice «акт не добран» / «цепочка остановлена» печатают тут.
final class LongformNarrativeDirector: LongformNarrativeDirecting, Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "LongformNarrativeDirector")

    // MARK: - Политика речи и разброса (единые числа для меню, чейнинга и добора)

    /// Пол речевого покрытия одного клипа: сцена с долей речи ниже этой не попадает ни в меню
    /// акта, ни в цепочку, ни в добор. Замер прогона 2026-10-18: 477с из 758с эфира были тишиной.
    /// Исключение — терминальные безмолвные клипы (D17): они добавляются мимо этого гейта
    /// целиком, молчание там намеренное и ограничено `wordlessSpans`.
    public static let minClipSpeechCoverage: Double = 0.35
    /// Горизонт чейнинга: следующая сцена акта обязана начинаться не дальше этого числа секунд
    /// от конца предыдущей. Прежний `horizonRetries` двигал потолок на 2–3 бюджета акта назад
    /// и рождал разброс 1100–1728с.
    public static let chainHorizonSeconds: Double = 180.0
    /// Пол недобора акта: пока собрано меньше этой доли бюджета, цепочке разрешено прыгать
    /// дальше предпочтительного горизонта — но не дальше предела разброса ниже. То есть пол
    /// меняет только 180с на 240с; сам горизонт остаётся правилом добранного акта.
    static let chainRestartFillFloor: Double = 0.6
    /// Жёсткий предел такого прыжка = тот же `maxInterSceneGapSeconds`, которым правило 10
    /// валидатора снимает разброс: монтаж не собирает клипы вразнобой плотнее, чем проверяет
    /// их валидатор. Прежние 1200с опирались на неверный диагноз — акт II умирал не от
    /// горизонта, а от привязки границ (см. `SceneFunnel`), а замер островов речи на живом
    /// кеше 2026-10-19 дал медианную паузу 44с и p90 284с при 66 годных островах: материал
    /// лежит ближе предела, и дальний прыжок не кормил бюджет, а портил монтаж.
    static let chainRestartHorizonSeconds = EssayActCompositionService.maxInterSceneGapSeconds
    /// Предел расширения границы клипа при привязке к границе предложения (секунды от сырого
    /// конца). Без него `maxAllowedDuration = targetDuration × 2.2` ≈ 132с позволял привязке
    /// дотянуть клип до 104.8с @14% речи.
    static let maxBoundaryExtensionSeconds: Double = 10.0
    /// Пол длительности клипа — ОДИН на проект: его требует меню акта, цепочка и привязка
    /// границ в EssaySceneExpander. Разные литералы (10/12/15) рождали клип, прошедший гейт
    /// меню и отвергнутый позже по длительности.
    public static let minSceneSeconds: Double = 12.0
    /// Окно tie-breakа цепочки: среди кандидатов, не дальше этого числа очков от лучшего,
    /// выбирается стартующий ближе к якорю — разброс не растёт ради +10 очков скора.
    static let chainScoreTolerancePoints: Double = 40.0

    /// Счётчики снятия кандидатов внутри `selectCohesiveSegments`. Notice недобранного акта
    /// обязана называть ПРИЧИНУ, а не молчать среди шести одинаково пустых `continue`: живой
    /// прогон 2026-10-19 показал «гейт отсеял 2 кандидатов» при 58 годных сценах в окне —
    /// акт убивала привязка границ, а лог подставлял под подозрение речь.
    struct SceneFunnel: Equatable, Sendable {
        var starts = 0
        var belowDuration = 0
        var incompleteThought = 0
        var belowSpeech = 0
        var overlapping = 0
        var belowRefine = 0

        var logLine: String {
            "годных \(starts - belowDuration - incompleteThought - belowSpeech - overlapping - belowRefine) из \(starts), "
                + "снято: длительность \(belowDuration), незавершённая мысль \(incompleteThought), "
                + "речь \(belowSpeech), пересечение \(overlapping), привязка границ \(belowRefine)"
        }
    }

    func buildArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        targetDuration: Double = 780.0,
        cultMoments: [CultMoment] = []
    ) async throws -> LongformNarrativeArc {
        // Пол 480с (8 мин) гарантирует минимальный хронометраж эссе, потолок 900с (15 мин) сдерживает перебор
        let clampedTarget = min(max(targetDuration, 480.0), 900.0)
        let segments = transcript.segments

        guard !segments.isEmpty else {
            // Если транскрипт пуст, возвращаем синтетическую тестовую структуру
            return makeSyntheticArc(
                movieTitle: movieTitle,
                concept: concept,
                targetDuration: clampedTarget,
                cultMoments: cultMoments
            )
        }

        let totalMovieDuration = segments.last?.end ?? clampedTarget
        let isFullMovie = totalMovieDuration > 900.0 // >15 мин

        // Хвост фильма бронируется под Акт 4 (финал + сцены-предвестники): акты 1–3
        // не должны цепочками дотягиваться до концовки
        let chainCeiling = max(
            0.0,
            totalMovieDuration - 2.0 * clampedTarget * LongformActType.catharsis.targetDurationRatio
        )

        // Бюджет длительности по актам
        let durAct1 = clampedTarget * LongformActType.hook.targetDurationRatio
        let durAct2 = clampedTarget * LongformActType.downfall.targetDurationRatio
        let durAct3 = clampedTarget * LongformActType.struggle.targetDurationRatio
        let durAct4 = clampedTarget * LongformActType.catharsis.targetDurationRatio

        // Строгая изоляция временных окон и отслеживание использованных фрагментов для исключения дублей
        var usedRanges: [TimeSegment] = []
        var lastActEnd: Double = 0.0
        // Скор лучшей сцены отбора здесь не используется — приёмник для inout-параметра скорера
        var selectionScore: Double = 0.0

        // Для первого акта (Хук/Тезис) охватываем первую треть фильма (до 35%),
        // чтобы можно было гибко выбрать сильный эпизод как из пролога, так и из середины первой половины.
        let act1Window: ClosedRange<Double> = 0.0 ... (isFullMovie ? totalMovieDuration * 0.35 : totalMovieDuration * 0.25)
        let act1Segs = selectCohesiveSegments(
            from: segments,
            in: act1Window,
            minStartTime: 0.0,
            usedRanges: usedRanges,
            targetDuration: durAct1,
            concept: concept,
            actType: .hook,
            chainCeiling: chainCeiling,
            cultMoments: cultMoments,
            minSpeechCoverage: Self.minClipSpeechCoverage,
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act1Segs)
        lastActEnd = act1Segs.map(\.end).max() ?? 0.0

        let act2Min = max(lastActEnd + 2.0, isFullMovie ? (totalMovieDuration * 0.15) : (totalMovieDuration * 0.20))
        let act2Max = max(act2Min + durAct2 * 1.5, isFullMovie ? (totalMovieDuration * 0.60) : (totalMovieDuration * 0.50))
        let act2Window: ClosedRange<Double> = act2Min ... act2Max
        let act2Segs = selectCohesiveSegments(
            from: segments,
            in: act2Window,
            minStartTime: lastActEnd + 1.0,
            usedRanges: usedRanges,
            targetDuration: durAct2,
            concept: concept,
            actType: .downfall,
            chainCeiling: chainCeiling,
            cultMoments: cultMoments,
            minSpeechCoverage: Self.minClipSpeechCoverage,
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act2Segs)
        lastActEnd = act2Segs.map(\.end).max() ?? lastActEnd

        let act3Min = max(lastActEnd + 2.0, isFullMovie ? (totalMovieDuration * 0.50) : (totalMovieDuration * 0.50))
        let act3Max = max(act3Min + durAct3 * 1.5, isFullMovie ? (totalMovieDuration * 0.82) : (totalMovieDuration * 0.80))
        let act3Window: ClosedRange<Double> = act3Min ... act3Max
        let act3Segs = selectCohesiveSegments(
            from: segments,
            in: act3Window,
            minStartTime: lastActEnd + 1.0,
            usedRanges: usedRanges,
            targetDuration: durAct3,
            concept: concept,
            actType: .struggle,
            chainCeiling: chainCeiling,
            cultMoments: cultMoments,
            minSpeechCoverage: Self.minClipSpeechCoverage,
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act3Segs)
        lastActEnd = act3Segs.map(\.end).max() ?? lastActEnd

        // Безмолвные культовые финалы (якорь по позиции): клипы 20-50с прикрепляются
        // в самый хвост акта 4 напрямую, минуя отбор по диалоговой плотности — там нет
        // диалогов для скоринга. Это же единственный путь, где гейт речи (`minClipSpeechCoverage`)
        // не действует: молчание там намеренное и ограничено терминальным клипом (D17).
        // Бюджет акта уменьшаем ЗАРАНЕЕ, чтобы суммарный
        // хронометраж не перелетал целевой.
        let terminalCandidates = Self.terminalCandidates(from: cultMoments)
        let terminalClipTotal = terminalCandidates.reduce(0.0) { $0 + $1.clip.duration }
        let act4Budget = max(30.0, durAct4 - terminalClipTotal)

        let act4Min = max(lastActEnd + 2.0, isFullMovie ? (totalMovieDuration * 0.70) : (totalMovieDuration * 0.75))
        let act4Max = max(act4Min + durAct4 * 1.5, totalMovieDuration + 10.0)
        let act4Window: ClosedRange<Double> = act4Min ... act4Max
        let act4Segs = selectCohesiveSegments(
            from: segments,
            in: act4Window,
            minStartTime: lastActEnd + 1.0,
            usedRanges: usedRanges,
            targetDuration: act4Budget,
            concept: concept,
            actType: .catharsis,
            chainCeiling: chainCeiling,
            cultMoments: cultMoments,
            minSpeechCoverage: Self.minClipSpeechCoverage,
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act4Segs)

        // Терминальные безмолвные клипы: сцены акта 4 уже отобраны — прикрепляем
        // свободные (без пересечений с usedRanges по конвенции буфера 25с) клипы
        // в хронологическом порядке хвостом акта. Прямой append, минуя
        // selectCohesiveSegments: безмолвный финал не проходит гейт завершённой
        // мысли по последнему сегменту окна (текста там просто нет).
        var act4Segments = act4Segs
        var appendedTerminalClips: [TimeSegment] = []
        for candidate in terminalCandidates {
            guard !overlapsAny(range: candidate.range, in: usedRanges) else { continue }
            act4Segments.append(candidate.clip)
            appendedTerminalClips.append(candidate.clip)
            usedRanges.append(candidate.clip)
        }

        // Названия/задачи строятся по РЕАЛЬНО отобранным сценам, поэтому акты сначала
        // собираются без текстов и только потом получают честные дескрипторы
        let montageActs = [
            LongformAct(type: .hook, title: "", dramaticBeat: "", segments: act1Segs),
            LongformAct(type: .downfall, title: "", dramaticBeat: "", segments: act2Segs),
            LongformAct(type: .struggle, title: "", dramaticBeat: "", segments: act3Segs),
            LongformAct(type: .catharsis, title: "", dramaticBeat: "", segments: act4Segments)
        ]
        let descriptors = Self.honestActDescriptors(acts: montageActs, transcript: transcript,
                                                    wordlessSpans: appendedTerminalClips)

        var acts = montageActs
        for index in acts.indices where index < descriptors.count {
            acts[index].title = descriptors[index].title
            acts[index].dramaticBeat = descriptors[index].beat
        }

        // Принудительная тишина обязана быть ОБЪЯВЛЕНА: терминальный безмолвный клип
        // добавлен мимо гейтов речи намеренно, и если `wordlessSpans` остаётся пустым,
        // приёмка и рендер субтитров читают его как брак монтажа (замер 2026-10-19:
        // акт IV, 90% тишины, «безмолвных окон: 0»).
        return LongformNarrativeArc(
            movieTitle: movieTitle,
            concept: concept,
            acts: acts,
            summary: "Сквозное 4-актное эссе «\(concept.word)» по фильму «\(movieTitle)»",
            mood: "dramatic",
            cultMoments: cultMoments,
            wordlessSpans: appendedTerminalClips
        )
    }

    // MARK: - Публичная механика AI-режиссёра эссе

    /// Меню кандидатов-сцен окна акта: лучшие непересекающиеся окна скорера.
    /// Каждая выбранная сцена уходит в локальную копию usedRanges — следующая
    /// итерация её исключает (буфер 25с зашит в скорер). Стоп по пустому
    /// результату, слишком короткой сцене (< `minSceneSeconds`) или исчерпании
    /// maxCandidates.
    /// Пол речи — `minClipSpeechCoverage`: молчаливые шоты не должны доходить до LLM.
    public func candidateSceneMenu(
        from segments: [TranscriptSegment],
        in window: ClosedRange<Double>,
        minStartTime: Double,
        usedRanges: [TimeSegment],
        sceneTargetDuration: Double,
        concept: ThematicConcept,
        actType: LongformActType,
        cultMoments: [CultMoment],
        maxCandidates: Int = 20
    ) -> [SceneCandidate] {
        var menu: [SceneCandidate] = []
        var consumedRanges = usedRanges
        for index in 0..<max(0, maxCandidates) {
            var sceneScore: Double = 0.0
            let picked = selectCohesiveSegments(
                from: segments,
                in: window,
                minStartTime: minStartTime,
                usedRanges: consumedRanges,
                targetDuration: sceneTargetDuration,
                concept: concept,
                actType: actType,
                allowChaining: false,
                chainCeiling: .infinity,
                cultMoments: cultMoments,
                minSpeechCoverage: Self.minClipSpeechCoverage,
                bestScore: &sceneScore
            )
            guard let scene = picked.first, scene.duration >= 10.0 else { break }
            menu.append(SceneCandidate.make(
                id: index + 1,
                range: scene,
                in: segments,
                cultMoments: cultMoments,
                score: sceneScore,
                isCultExpansion: false
            ))
            consumedRanges.append(scene)
        }
        return menu
    }

    /// Эвристический результат одного акта (существующее поведение с цепочкой) —
    /// фолбэк акта для EssayDirectorService, когда LLM-композиция не дала сцен.
    /// Форма вызова повторяет per-act вызов из buildArc. Порог речи тот же, что у меню
    /// и у чейнинга: добор акта не имеет права докупать тишину.
    public func heuristicActSegments(
        from segments: [TranscriptSegment],
        in window: ClosedRange<Double>,
        minStartTime: Double,
        usedRanges: [TimeSegment],
        targetDuration: Double,
        concept: ThematicConcept,
        actType: LongformActType,
        chainCeiling: Double,
        cultMoments: [CultMoment],
        minSpeechCoverage: Double = LongformNarrativeDirector.minClipSpeechCoverage
    ) -> [TimeSegment] {
        var sceneScore: Double = 0.0
        return selectCohesiveSegments(
            from: segments,
            in: window,
            minStartTime: minStartTime,
            usedRanges: usedRanges,
            targetDuration: targetDuration,
            concept: concept,
            actType: actType,
            allowChaining: true,
            chainCeiling: chainCeiling,
            cultMoments: cultMoments,
            minSpeechCoverage: minSpeechCoverage,
            stage: "эвристика/добор акта",
            bestScore: &sceneScore
        )
    }

    /// Терминальные безмолвные культовые клипы (якорь по позиции): последние ≤50с
    /// диапазона момента, но не короче 20с, в хронологическом порядке.
    /// buildArc использует этот же метод — поведение идентично прежнему inline-коду.
    public static func terminalCandidates(from cultMoments: [CultMoment]) -> [(range: TimeSegment, clip: TimeSegment)] {
        cultMoments
            .filter { $0.matchedByPosition }
            .compactMap { moment -> (range: TimeSegment, clip: TimeSegment)? in
                guard let matched = moment.matchedRange else { return nil }
                guard let clip = Self.terminalClip(for: matched) else { return nil }
                return (range: TimeSegment(start: matched.start, end: matched.end), clip: clip)
            }
            .sorted { $0.clip.start < $1.clip.start }
    }

    private func overlapsAny(range: TimeSegment, in used: [TimeSegment], safetyBuffer: Double = 25.0) -> Bool {
        used.contains { existing in
            max(existing.start - safetyBuffer, range.start) < min(existing.end + safetyBuffer, range.end)
        }
    }

    /// Выбирает диалоговый фрагмент, семантически соответствующий концепту и драматургии акта.
    /// `bestScore` (inout) возвращает скор лучшей выбранной сцены наружу — хранимого
    /// mutable-состояния под это в классе сознательно нет.
    /// `minSpeechCoverage` — пол речевого покрытия клипа (гейт стоит рядом с порогом
    /// длительности и отсекает кандидата `continue`-ом, поэтому меню не живлокируется);
    /// 0.0 = гейт выключен (так ходят только безмолвные терминальные пути).
    /// `chainAnchorEnd` — якорь цепочки: среди кандидатов не дальше
    /// `chainScoreTolerancePoints` от лучшего скора побеждает стартующий ближе к якорю.
    /// `minRangeDuration` — пол длительности клипа: ЗНАЧЕНИЕ ПО УМОЛЧАНИЮ =
    /// `minSceneSeconds`, единственный источник правды для меню, цепочки, добора,
    /// терминального якоря и `EssaySceneExpander` (Z4). Прежний вывод
    /// `min(20.0, targetDuration × 0.40)` расходился с меню (12.0с) и рождал клипы,
    /// которые одна ветка пропускала, а другая отвергала.
    private func selectCohesiveSegments(
        from allSegments: [TranscriptSegment],
        in window: ClosedRange<Double>,
        minStartTime: Double = 0.0,
        usedRanges: [TimeSegment] = [],
        targetDuration: Double,
        concept: ThematicConcept,
        actType: LongformActType,
        allowChaining: Bool = true,
        chainCeiling: Double = .infinity,
        minRangeDuration: Double = LongformNarrativeDirector.minSceneSeconds,
        cultMoments: [CultMoment] = [],
        minSpeechCoverage: Double = 0.0,
        chainAnchorEnd: Double? = nil,
        stage: String = "монтаж акта",
        bestScore: inout Double
    ) -> [TimeSegment] {
        // Калибровка против существующего множителя ×50 тематических очков:
        // полное перекрытие окна подтверждённым моментом ≈ 1.2 тематического слова
        let cultMomentBoost: Double = 60.0
        // Стебли цитат подтверждённых моментов идут в тематический пул с весом ×1.5 (2 × 1.5 = 3 очка за слово)
        let cultQuoteMatchPoints = 3

        let candidates = allSegments.filter {
            $0.start >= max(window.lowerBound, minStartTime) && $0.start <= window.upperBound
        }
        guard !candidates.isEmpty else {
            if !allowChaining {
                return []
            }
            // Синтетический молчаливый блок запрещён: раньше этот путь печатал
            // `TimeSegment(start:, start + targetDuration)` и засчитывал 124.8с @2% речи
            // в бюджет акта. Акт остаётся недобранным — об этом одна notice с числами.
            let tail = window.upperBound > max(window.lowerBound, minStartTime)
                ? TranscriptMetrics.coverage(segments: allSegments,
                                             in: max(window.lowerBound, minStartTime) ... window.upperBound)
                : 0.0
            logUnfilledAct(actType: actType, window: window, minStartTime: minStartTime,
                           targetDuration: targetDuration, segmentsInWindow: 0, windowCoverage: tail,
                           minSpeechCoverage: minSpeechCoverage, funnel: SceneFunnel(),
                           stage: stage)
            return []
        }

        let thematicKeywords = Self.extractThematicKeywords(for: concept)
        let dramaticKeywords = actDramaticKeywords(for: actType)
        let coreWord = concept.word.lowercased()
        let cultStems = cultQuoteStems(for: cultMoments)

        // Все кандидаты, прошедшие гейты, собираются в список: финальный выбор цепочки
        // обязан учитывать не только скор, но и близость к уже смонтированному материалу.
        var scored: [ScoredScene] = []
        var funnel = SceneFunnel(starts: candidates.count)
        bestScore = -Double.greatestFiniteMagnitude

        for i in 0..<candidates.count {
            var currDur = 0.0
            var j = i
            var wordCount = 0
            var thematicMatchPoints = 0
            var dramaticBeatCount = 0
            var cultQuoteHits = 0
            var fillerCount = 0
            var calmIntroBonus = 0.0
            var panicPenalty = 0.0

            // Повышенный порог склейки: естественные паузы диалога не должны фрагментировать сцену.
            // В реальных фильмах медианная пауза между репликами одной сцены 7-10с (герой молчит,
            // кадр продолжается) — клип это непрерывный футаж, пауза внутри него не является склейкой
            let maxSceneGap: Double = (actType == .hook) ? 8.0 : 10.0

            while j < candidates.count && currDur < targetDuration {
                let seg = candidates[j]
                if j > i {
                    let sceneGap = seg.start - candidates[j - 1].end
                    if sceneGap > maxSceneGap {
                        // Сцена закончилась, далее идет другой эпизод фильма
                        break
                    }
                }
                currDur = seg.end - candidates[i].start
                let words = seg.words.count > 0 ? seg.words.count : seg.text.split(whereSeparator: { $0.isWhitespace }).count
                wordCount += words

                let lowerText = seg.text.lowercased()

                // 1. Оценка совпадения с философским концептом
                if lowerText.contains(coreWord) {
                    thematicMatchPoints += 8
                }
                for kw in thematicKeywords {
                    if lowerText.contains(kw) {
                        thematicMatchPoints += 2
                    }
                }

                // 1.1 Стебли цитат подтверждённых культовых моментов (вес ×1.5 к обычному тематическому слову)
                for stem in cultStems {
                    if lowerText.contains(stem) {
                        cultQuoteHits += cultQuoteMatchPoints
                    }
                }

                // 2. Оценка драматургического бита для данного акта
                for dkw in dramaticKeywords {
                    if lowerText.contains(dkw) {
                        dramaticBeatCount += 1
                    }
                }

                // 3. Для Акта 1 (Вступление/Экспозиция) — отбор спокойных глубоких размышлений и отсев суеты/криков
                if actType == .hook {
                    // Особая проверка открывающей реплики кандидата: вступительная сцена обязана начинаться спокойно!
                    let firstText = candidates[i].text.lowercased()
                    let openingAggressiveWords = [
                        "ай", "убью", "стреляй", "быстрее", "черт", "сука", "бля", "вали", "заткнись",
                        "отвечай", "пять секунд", "секунд", "быстро", "стой", "паника", "кто?", "что?",
                        "кто", "прошу", "не нужно", "нет!"
                    ]
                    for ow in openingAggressiveWords {
                        if firstText.contains(ow) {
                            panicPenalty += 50_000.0 // Полная дисквалификация кандидата с агрессивного крика/допроса
                        }
                    }
                    // Восклицательный знак в открывающей фразе (крик/приказ) недопустим для интро
                    if candidates[i].text.contains("!") {
                        panicPenalty += 20_000.0
                    }
                    // Короткий резкий вопрос (< 4 слов с "?") — это перепалка/допрос («Кто?», «Что?»), отсекаем
                    let tokens = firstText.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter { !$0.isEmpty }
                    if candidates[i].text.contains("?") && tokens.count < 4 {
                        panicPenalty += 20_000.0
                    }

                    let introReflectiveKeywords = [
                        "я", "мне", "меня", "жизнь", "время", "вещь", "правило", "игра", "понял",
                        "усвоил", "знаю", "думал", "всегда", "мир", "человек", "выбор", "победитель",
                        "поражение", "смерть", "страх"
                    ]
                    for rkw in introReflectiveKeywords {
                        if lowerText.contains(rkw) {
                            calmIntroBonus += 15.0
                        }
                    }

                    let aggressivePanicWords = [
                        "ай", "убью", "стреляй", "быстрее", "черт", "сука", "бля", "вали", "заткнись",
                        "отвечай", "пять секунд", "быстро", "стой", "паника", "помогите"
                    ]
                    for pw in aggressivePanicWords {
                        if lowerText.contains(pw) {
                            panicPenalty += 200.0
                        }
                    }

                    let exclamationCount = seg.text.filter { $0 == "!" }.count
                    if exclamationCount >= 1 {
                        panicPenalty += Double(exclamationCount) * 50.0
                    }
                }

                // 4. Для Акта 3 (Борьба): отсев обрывков мыслей и союзов на старте
                if actType == .struggle {
                    let firstText = candidates[i].text.lowercased()
                    let conjunctionOpeners = ["а ты", "что ты", "и ты", "но", "а где", "то есть", "дальше", "почему", "жертва"]
                    for co in conjunctionOpeners {
                        if firstText.hasPrefix(co) {
                            panicPenalty += 500.0
                        }
                    }
                    let struggleExpositionWords = ["голос", "слышишь", "враг", "борьб", "упорств", "друг", "правило", "контрол"]
                    for sew in struggleExpositionWords {
                        if firstText.contains(sew) {
                            calmIntroBonus += 40.0
                        }
                    }
                }

                // 5. Штраф за пустые короткие междометия (цитата культового момента не считается пустой)
                if words <= 2 && thematicMatchPoints == 0 && cultQuoteHits == 0 {
                    fillerCount += 1
                }

                j += 1
            }

            // Захватываем завершение предложения (знак препинания или пауза), чтобы не обрубать слова
            var lookahead = j
            while lookahead < candidates.count && (candidates[lookahead].end - candidates[i].start) < (targetDuration * 2.2) {
                if lookahead > i {
                    let sceneGap = candidates[lookahead].start - candidates[lookahead - 1].end
                    if sceneGap > maxSceneGap {
                        break
                    }
                }
                let lastCandText = candidates[lookahead - 1].text
                let eval = ThoughtCompletionScorer.evaluateConcludingPhrase(lastCandText, isFinaleAct: actType == .catharsis)
                if eval.isCompleteThought && SentenceBoundaryDetector.hasTerminalPunctuation(lastCandText) {
                    break
                }
                let pause = candidates[lookahead].start - candidates[lookahead - 1].end
                if pause >= 0.85 && eval.isCompleteThought { break }
                lookahead += 1
            }
            j = lookahead
            currDur = candidates[j - 1].end - candidates[i].start

            // Оценка завершенности мысли финальной сцены (Акт IV / Катарсис)
            let concludingText = candidates[j - 1].text
            let thoughtEval = ThoughtCompletionScorer.evaluateConcludingPhrase(
                concludingText,
                isFinaleAct: actType == .catharsis
            )

            // Если это финал (Акт IV), кандидат ОБЯЗАН быть законченной мыслью
            if actType == .catharsis && !thoughtEval.isCompleteThought {
                funnel.incompleteThought += 1
                continue
            }

            let minAllowedDur: Double
            if actType == .catharsis {
                // Если фраза несет высший катарсис, допускаем лаконичный афоризм от 5.0с.
                // Исключение ОБЩЕЕ для меню и цепочки (одна функция — один пол), поэтому
                // «короткий афоризм акта IV» не является расхождением путей из Z4.
                minAllowedDur = thoughtEval.isCompleteThought ? 5.0 : minRangeDuration
            } else {
                minAllowedDur = minRangeDuration
            }
            guard currDur >= minAllowedDur else {
                funnel.belowDuration += 1
                continue
            }

            let candidateRange = TimeSegment(start: candidates[i].start, end: candidates[j - 1].end)

            // Гейт речевого покрытия клипа стоит рядом с порогом длительности и снимает
            // кандидата continue-ом по i: меню от этого не живлокируется (у цикла вызова
            // жёсткий потолок maxCandidates, а consumedRanges растёт только на принятых
            // сценах), но молчаливый шот больше не доходит ни до LLM, ни до монтажа.
            if minSpeechCoverage > 0 {
                let coverage = TranscriptMetrics.coverage(segments: allSegments,
                                                          in: candidateRange.start ... candidateRange.end)
                if coverage < minSpeechCoverage {
                    funnel.belowSpeech += 1
                    continue
                }
            }

            if overlapsAny(range: candidateRange, in: usedRanges) {
                funnel.overlapping += 1
                continue
            }

            // Буст за пересечение с подтверждённым культовым моментом: доля пересечения окна × cultMomentBoost
            var cultOverlapBoost = 0.0
            for moment in cultMoments {
                guard let matched = moment.matchedRange else { continue }
                let intersection = min(matched.end, candidateRange.end) - max(matched.start, candidateRange.start)
                guard intersection > 0, candidateRange.duration > 0 else { continue }
                let overlapFraction = max(0.0, min(1.0, intersection / candidateRange.duration))
                cultOverlapBoost = max(cultOverlapBoost, cultMomentBoost * overlapFraction)
            }

            let durationFillRatio = min(1.0, currDur / targetDuration)
            let speechDensity = currDur > 0 ? Double(wordCount) / currDur : 0.0

            // Оценка плотности речи:
            // Для Акта 1 (Хук/Экспозиция) идеален спокойный, размеренный монолог (0.4 ... 1.15 слов/сек)
            let densityScore: Double
            if actType == .hook {
                if speechDensity >= 0.4 && speechDensity <= 1.15 {
                    densityScore = 25.0
                } else if speechDensity > 1.35 {
                    densityScore = -25.0
                } else {
                    densityScore = 5.0
                }
            } else {
                densityScore = (speechDensity >= 1.0 ? 12.0 : -6.0)
            }

            let catharsisCompletionScore = (actType == .catharsis) ? thoughtEval.scoreModifier : 0.0

            // Итоговый скор: максимальный вес отдается репликам по выбранной теме
            let score = (Double(thematicMatchPoints) * 50.0)
                + (Double(cultQuoteHits) * 50.0)
                + cultOverlapBoost
                + (Double(dramaticBeatCount) * 14.0)
                + (Double(wordCount) * 0.3)
                + densityScore
                + calmIntroBonus
                - panicPenalty
                + catharsisCompletionScore
                - (Double(fillerCount) * 6.0)
                + (durationFillRatio * 60.0)

            scored.append(ScoredScene(score: score,
                                      startIndex: i,
                                      length: j - i,
                                      startSeconds: candidates[i].start))
        }

        let ranked = Self.rankedPicks(from: scored,
                                      anchorEnd: chainAnchorEnd,
                                      tolerance: Self.chainScoreTolerancePoints)
        guard let top = ranked.first else {
            if !allowChaining {
                return []
            }
            // Синтетический молчаливый блок запрещён (см. пустое окно выше): недобранный
            // акт честнее блока на весь бюджет из тишины. Одна notice с числами — и пустой результат.
            logUnfilledAct(actType: actType, window: window, minStartTime: minStartTime,
                           targetDuration: targetDuration, segmentsInWindow: candidates.count,
                           windowCoverage: TranscriptMetrics.coverage(segments: candidates,
                                                                      in: window),
                           minSpeechCoverage: minSpeechCoverage,
                           funnel: funnel, stage: stage)
            return []
        }
        bestScore = top.score

        let isAct1 = (actType == .hook)
        let isAct3 = (actType == .struggle)
        let isAct4 = (actType == .catharsis)
        let minSegmentDuration = isAct4 ? 5.0 : 15.0
        let headPadding: Double = isAct1 ? 3.0 : (isAct3 ? 1.2 : (isAct4 ? 1.5 : 0.5))
        // Хвостовой паддинг 0.85с для естественного затухания реплики, эха и реверберации
        // перед плавным кинематографическим затемнением на склейке (устраняет эффект обрыва слов)
        let tailPadding: Double = 0.85
        let maxSceneDuration = targetDuration * 2.2

        let detector = SentenceBoundaryDetector(
            headPadding: headPadding,
            tailPadding: tailPadding,
            minSegmentDuration: minSegmentDuration,
            maxShortsDuration: maxSceneDuration,
            // Привязка границы обязана оставаться возле сырого диапазона сцены: в longform
            // maxAllowedDuration = targetDuration × 2.2 ≈ 132с, и без этого капа снап имел
            // право дотянуть конец клипа через всю тишину фильма (замер: 104.8с @14% речи).
            maxExtensionSeconds: Self.maxBoundaryExtensionSeconds
        )

        // Кандидаты перебираются в порядке скора, а не «один лучший и всё»: привязка к
        // границе предложения вправе дотянуть клип в тишину, и прежний порядок бросал такой
        // клип ПОЛНОСТЬЮ — вместе с актом и всей цепочкой добора. Замер живого кеша
        // 2026-10-19, акт II: с полом речи добор давал 0 клипов против 10 клипов со средней
        // речью 69% при выключенном поле, а годных сцен в окне 58. Размытый клип теперь
        // уступает место следующему по скору, а акт умирает только когда исчерпан ряд.
        var sceneRange: TimeSegment?
        for pick in ranked {
            let slice = candidates[pick.startIndex..<min(pick.startIndex + max(pick.length, 1), candidates.count)]
            guard let first = slice.first, let last = slice.last else { continue }
            // rawRange удлинён до `minSegmentDuration`, поэтому коротким он не станет даже
            // из одной реплики: это тот же пол, что проверялся в цикле скоринга.
            let rawRange = TimeSegment(start: first.start, end: max(last.end, first.start + minSegmentDuration))
            let refined = detector.refineSceneBoundary(
                range: rawRange,
                maxAllowedDuration: maxSceneDuration,
                in: allSegments
            )
            guard minSpeechCoverage > 0 else {
                sceneRange = refined
                break
            }
            let refinedCoverage = TranscriptMetrics.coverage(segments: allSegments,
                                                             in: refined.start ... refined.end)
            // Привязка берётся целиком, пока держит пол речи: в ней атмосферный pre/post-roll,
            // и срезать его нельзя сравнением «где речи больше» — сырой кластер всегда плотнее
            // на величину паддинга (прогон 2026-10-19 терял pre-roll акта I именно так).
            if refinedCoverage >= minSpeechCoverage {
                sceneRange = refined
                break
            }
            // Привязка развела клип в тишину — откат к сырому кластеру: пол он держал ещё на
            // этапе скоринга, значит молчание добавила именно граница предложения.
            let rawCoverage = TranscriptMetrics.coverage(segments: allSegments,
                                                         in: rawRange.start ... rawRange.end)
            if rawCoverage >= minSpeechCoverage {
                sceneRange = rawRange
                break
            }
            // Ни одна граница не даёт пола: кандидат снят, пробуем следующего по скору.
            funnel.belowRefine += 1
        }

        guard let scene = sceneRange else {
            if !allowChaining {
                return []
            }
            logUnfilledAct(actType: actType, window: window, minStartTime: minStartTime,
                           targetDuration: targetDuration, segmentsInWindow: candidates.count,
                           windowCoverage: TranscriptMetrics.coverage(segments: candidates,
                                                                      in: window),
                           minSpeechCoverage: minSpeechCoverage,
                           funnel: funnel, stage: stage)
            return []
        }

        var resultSegments = [scene]

        // Мульти-сценный монтаж для всех актов («нарезка из нескольких сцен, соединённая фейдами»):
        // пока суммарный хронометраж акта меньше ~95% бюджета, дополняем его лучшими свободными
        // сценами — до потолка `maxAdditionalScenes` (минимальная длина клипа на бюджет).
        // Минимальная дистанция 45с
        // исключает взятие реплик из той же самой сцены фильма, а usedRanges + overlapsAny
        // (буфер 25с) исключают дубли и наложения между актами.
        // Акт 1: дополнительные сцены идут ПОСЛЕ спокойного пролога; Акт 4: строго ДО финала,
        // чтобы последний сегмент всегда оставался завершенной мыслью (путь ThoughtCompletionScorer).
        //
        // Направление добора. Цепочка раньше ходила ТОЛЬКО вперёд от конца смонтированного,
        // поэтому якорная сцена в конце окна акта съедала весь акт: трассировка живого прогона
        // 2026-10-18 (окно акта II 1469–5879с, 219с речи) — якорь 4984с, два шага вперёд, упёрся
        // в 5879с, недобор 68%; акт III — якорь 8014с при окне 5822–8035с, недобор 93%. Весь
        // материал ДО якоря оставался недостижимым. Теперь голодный акт, упершись в передний
        // горизонт, добирает сценy НАЗАД — в тех же границах окна акта и том же горизонте hops.
        // Хронология не страдает: назад вставляется в начало ряда, вперёд — в конец, а за границы
        // окна акта выход по-прежнему запрещён (разброс клипов важнее недобора бюджета).
        if allowChaining {
            // Зазор ряда. Смягчать его до буфера дедупа (25с) проверяли на живом кеше
            // 2026-10-19: хронометраж актов НЕ вырос (акт II 147с → 126с), ряд обрывается
            // на паузе дальше горизонта, а не на зазоре — поэтому 45с остаётся.
            let chainSpacing: Double = 45.0
            // Арифметическая достижимость бюджета: наихудший ряд — из самых коротких годных
            // сцен (`minSceneSeconds`), поэтому потолок считается от него. Цикл всё равно
            // останавливается на 95% бюджета, так что это только потолок, а не цель.
            // Замер живого кеша 2026-10-19 этот потолок НЕ ограничивал: акт II взял 7 клипов
            // из 22 дозволенных и встал на горизонте hops, не на числе доборок.
            let maxAdditionalScenes = max(8, Int(ceil(targetDuration / Self.minSceneSeconds)))
            let minChainSceneDuration = Self.minSceneSeconds
            var extendedUsed = usedRanges
            extendedUsed.append(scene)

            /// Одна попытка добора сцены в заданной полосе: сначала неиспользованный
            /// культовый момент, затем лучший скор; гейты речи и длительности — общие с
            /// меню. `scene == nil` — в полосе нечего брать; `candidatesEmpty` различает
            /// «полоса пуста» (число в деградации говорит про горизонт) и «всё не прошло
            /// гейты», а `nearestBeyondStart` — старт ближайшего кандидата за полосой.
            func chainHop(lower: Double, upper: Double, minStart: Double,
                          anchor: Double, budget: Double)
            -> (scene: TimeSegment?, candidatesEmpty: Bool, nearestBeyondStart: Double?) {
                let from = max(lower, minStart)
                // Вырожденная полоса (якорь упёрся в край окна / `chainCeiling`) — это не
                // диапазон, а «искать негде»: ClosedRange с lowerBound > upperBound рушит
                // процесс fatalError-ом.
                guard from <= upper else {
                    let nearest = allSegments.first(where: { $0.start >= from })?.start
                    return (nil, true, nearest)
                }
                let band = from ... upper
                let chainCandidates = allSegments.filter {
                    $0.start >= band.lowerBound && $0.start <= band.upperBound
                }
                guard !chainCandidates.isEmpty else {
                    let nearest = allSegments.first(where: {
                        $0.start >= band.lowerBound && $0.start > band.upperBound
                    })?.start
                    return (nil, true, nearest)
                }
                if let cultScene = nextCultScene(
                    among: chainCandidates,
                    moments: cultMoments,
                    used: extendedUsed,
                    minDuration: minChainSceneDuration,
                    remainingBudget: budget,
                    maxDuration: budget * 2.2,
                    allSegments: allSegments,
                    minSpeechCoverage: minSpeechCoverage
                ) {
                    return (cultScene, false, nil)
                }
                var chainedSceneScore: Double = 0.0
                let additionalSegments = selectCohesiveSegments(
                    from: allSegments,
                    in: band,
                    minStartTime: minStart,
                    usedRanges: extendedUsed,
                    targetDuration: budget,
                    concept: concept,
                    actType: actType,
                    allowChaining: false,
                    chainCeiling: chainCeiling,
                    minRangeDuration: minChainSceneDuration,
                    cultMoments: cultMoments,
                    minSpeechCoverage: minSpeechCoverage,
                    chainAnchorEnd: anchor,
                    bestScore: &chainedSceneScore
                )
                guard let next = additionalSegments.first,
                      next.duration >= minChainSceneDuration,
                      !overlapsAny(range: next, in: extendedUsed) else { return (nil, false, nil) }
                return (next, false, nil)
            }

            for _ in 0..<maxAdditionalScenes {
                let currentTotal = resultSegments.reduce(0.0) { $0 + $1.duration }
                guard currentTotal < (targetDuration * 0.95) else { break }

                let remainingBudget = max(targetDuration - currentTotal, minChainSceneDuration)
                let firstStart = resultSegments.map(\.start).min() ?? scene.start
                let lastEnd = resultSegments.map(\.end).max() ?? scene.end
                // Голодному акту горизонт щедрее (см. константы): на фильме с островами речи
                // через две сотни секунд строгий горизонт собирает акт из одной сцены.
                let underFilled = currentTotal < targetDuration * Self.chainRestartFillFloor
                let hopHorizon = underFilled
                    ? max(Self.chainHorizonSeconds, Self.chainRestartHorizonSeconds)
                    : Self.chainHorizonSeconds
                let deficit = targetDuration > 0
                    ? max(0, 100 - Int((currentTotal / targetDuration * 100).rounded()))
                    : 0

                var picked: (segment: TimeSegment, before: Bool)?
                var forwardBandEmpty = false
                var forwardNearestStart: Double?
                var triedBackward = false

                if isAct4 {
                    // Финал акта IV — хвост ряда; предвестники добираются только НАЗАД,
                    // на всю ширину окна акта (верхняя граница — начало уже смонтированного).
                    let upper = max(window.lowerBound, min(window.upperBound, firstStart))
                    let hop = chainHop(lower: window.lowerBound, upper: upper,
                                       minStart: window.lowerBound, anchor: firstStart,
                                       budget: remainingBudget)
                    if let scene = hop.scene { picked = (scene, true) }
                } else {
                    // Вперёд: следующая сцена обязана начаться не дальше `hopHorizon` от конца
                    // уже смонтированного и не позже окна акта / `chainCeiling`.
                    let forwardMinStart = lastEnd + chainSpacing
                    let forwardUpper = max(
                        window.lowerBound,
                        min(min(window.upperBound, lastEnd + hopHorizon),
                            max(window.lowerBound, chainCeiling))
                    )
                    let hop = chainHop(lower: window.lowerBound, upper: forwardUpper,
                                       minStart: forwardMinStart, anchor: lastEnd,
                                       budget: remainingBudget)
                    if let scene = hop.scene {
                        picked = (scene, false)
                    } else {
                        forwardBandEmpty = hop.candidatesEmpty
                        forwardNearestStart = hop.nearestBeyondStart
                        // Перед исчерпан — тот же горизонт, но НАЗАД от начала ряда: материал
                        // до якоря иначе недостижим, и акт недобирает 90% бюджета.
                        let backUpper = firstStart - chainSpacing
                        let backLower = max(window.lowerBound, firstStart - hopHorizon)
                        triedBackward = backLower <= backUpper
                        if triedBackward {
                            let back = chainHop(lower: backLower, upper: backUpper,
                                                minStart: backLower, anchor: firstStart,
                                                budget: remainingBudget)
                            if let scene = back.scene { picked = (scene, true) }
                        }
                    }
                }

                guard let next = picked?.segment else {
                    // Обе полосы пусты или всё в них не прошло гейты — цепочка остановлена,
                    // акт остаётся недобранным. Синтетика из тишины запрещена.
                    let reachSeconds = isAct4 ? max(0, firstStart - window.lowerBound) : hopHorizon
                    let anchor = isAct4 ? firstStart : lastEnd
                    let reason: String
                    if forwardBandEmpty, let forwardNearestStart {
                        reason = Self.chainStopNotice(anchor: anchor,
                                                      nearestStart: forwardNearestStart,
                                                      horizon: reachSeconds,
                                                      deficitPercent: deficit)
                    } else {
                        reason = Self.chainExhaustedNotice(anchor: anchor,
                                                           horizon: reachSeconds,
                                                           deficitPercent: deficit)
                    }
                    let notice = (!isAct4 && triedBackward)
                        ? reason + " (исследованы перед и зад ряда акта)"
                        : reason
                    Self.logger.notice("\(notice, privacy: .public)")
                    break
                }
                if picked!.before {
                    // Хронологический порядок: сцена раньше всего ряда вставляется в начало
                    resultSegments.insert(next, at: 0)
                } else {
                    resultSegments.append(next)
                }
                extendedUsed.append(next)
            }
        }

        return resultSegments
    }

    // MARK: - Выбор победителя и деградационные notice отбора

    /// Кандидат, прошедший все гейты отбора: скор плюс позиция в массиве сегментов окна
    /// и абсолютный старт в секундах — старт нужен tie-breakу цепочки по близости к якорю.
    struct ScoredScene: Equatable {
        let score: Double
        let startIndex: Int
        let length: Int
        let startSeconds: Double
    }

    /// Ряд кандидатов в порядке, в котором их обязан пробовать монтаж: без якоря — по скору,
    /// с якорем цепочки — сначала те, что не дальше `tolerance` очков от лучшего скора и среди
    /// них стартующие ближе к якорю (+10 очков скора не покупают разброс в 500с), затем остальные
    /// по скору. Ряд, а не один победитель, нужен потому, что выбор может быть ОТВЕРГНУТ уже
    /// после привязки границ (клип размывается в тишину) — и тогда акт обязан взять следующего,
    /// а не распасться целиком.
    static func rankedPicks(from scored: [ScoredScene],
                            anchorEnd: Double?,
                            tolerance: Double) -> [ScoredScene] {
        guard let top = scored.map(\.score).max() else { return [] }
        let byScore = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.startIndex < rhs.startIndex
        }
        guard let anchorEnd else { return byScore }
        let byAnchor = { (lhs: ScoredScene, rhs: ScoredScene) in
            let distanceL = abs(lhs.startSeconds - anchorEnd)
            let distanceR = abs(rhs.startSeconds - anchorEnd)
            if distanceL != distanceR { return distanceL < distanceR }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.startIndex < rhs.startIndex
        }
        let contenders = byScore.filter { $0.score >= top - tolerance }.sorted(by: byAnchor)
        return contenders + byScore.filter { $0.score < top - tolerance }
    }

    /// Первый кандидат ряда — прежнее «выбрать победителя» без перебора.
    static func pickSelected(from scored: [ScoredScene],
                            anchorEnd: Double?,
                            tolerance: Double) -> ScoredScene? {
        rankedPicks(from: scored, anchorEnd: anchorEnd, tolerance: tolerance).first
    }

    /// Единственная notice недобранного акта. Синтетический молчаливый блок запрещён,
    /// поэтому акт возвращается пустым — текст обязан называть реальные причины, то есть
    /// ВСЕ счётчики снятия: одно «continue» из пяти выглядит снаруди одинаково пусто.
    static func unfilledActNotice(actType: LongformActType,
                                  window: ClosedRange<Double>,
                                  minStartTime: Double,
                                  segmentsInWindow: Int,
                                  windowCoverage: Double,
                                  targetDuration: Double,
                                  minSpeechCoverage: Double,
                                  funnel: SceneFunnel,
                                  stage: String) -> String {
        "акт «\(actType.rawValue)» не добран (\(stage)): "
            + "окно \(Int(window.lowerBound))–\(Int(window.upperBound))с "
            + "с стартом не раньше \(Int(minStartTime))с, сегментов \(segmentsInWindow), "
            + "речь окна \(Int(windowCoverage * 100))%, порог речи \(Int(minSpeechCoverage * 100))%, "
            + "\(funnel.logLine), бюджет \(Int(targetDuration))с не покрыт — "
            + "синтетический молчаливый блок запрещён"
    }

    /// Остановка цепочки по горизонту: ближайший кандидат дальше `horizon` от якоря.
    static func chainStopNotice(anchor: Double,
                                nearestStart: Double?,
                                horizon: Double,
                                deficitPercent: Int) -> String {
        guard let nearestStart else {
            return "цепочка остановлена: после \(Int(anchor))с кандидатов за горизонтом \(Int(horizon))с нет, "
                + "недобор \(deficitPercent)%"
        }
        let gap = max(0.0, nearestStart - anchor)
        return "цепочка остановлена: ближайший кандидат через \(Int(gap))с > горизонта \(Int(horizon))с, "
            + "недобор \(deficitPercent)%"
    }

    /// Цепочка остановлена, хотя кандидаты в горизонте были: весь материал в нём не прошёл
    /// гейты длительности/речи/наложений. Отдельный случай — отдельная notice.
    static func chainExhaustedNotice(anchor: Double, horizon: Double, deficitPercent: Int) -> String {
        "цепочка остановлена: в горизонте \(Int(horizon))с от \(Int(anchor))с материал не прошёл "
            + "гейты речи и длительности, недобор \(deficitPercent)%"
    }

    /// Печатает `unfilledActNotice` ровно один раз на недобранный акт/окно.
    private func logUnfilledAct(actType: LongformActType,
                               window: ClosedRange<Double>,
                               minStartTime: Double,
                               targetDuration: Double,
                               segmentsInWindow: Int,
                               windowCoverage: Double,
                               minSpeechCoverage: Double,
                               funnel: SceneFunnel,
                               stage: String) {
        let reason = Self.unfilledActNotice(actType: actType,
                                            window: window,
                                            minStartTime: minStartTime,
                                            segmentsInWindow: segmentsInWindow,
                                            windowCoverage: windowCoverage,
                                            targetDuration: targetDuration,
                                            minSpeechCoverage: minSpeechCoverage,
                                            funnel: funnel,
                                            stage: stage)
        Self.logger.notice("\(reason, privacy: .public)")
    }

    /// Публичный метод для юнит-тестирования и внешнего выравнивания границ сцен
    public static func refineSceneBoundary(
        in segments: [TranscriptSegment],
        around range: Range<Double>,
        maxAllowedDuration: Double
    ) -> Range<Double> {
        let detector = SentenceBoundaryDetector(
            headPadding: 0.20,
            tailPadding: 0.45,
            minSegmentDuration: 15.0,
            maxShortsDuration: maxAllowedDuration
        )
        let timeSeg = TimeSegment(start: range.lowerBound, end: range.upperBound)
        let refined = detector.refineSceneBoundary(range: timeSeg, maxAllowedDuration: maxAllowedDuration, in: segments)
        return refined.start..<refined.end
    }

    /// Стебли (первые 5 символов) слов цитат подтверждённых культовых моментов —
    /// нечувствительны к морфологии русского/английского, как и тематические стебли
    private func cultQuoteStems(for moments: [CultMoment]) -> [String] {
        var stems = Set<String>()
        for moment in moments where moment.matchedRange != nil {
            for fragment in moment.quoteFragments {
                let tokens = fragment.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 4 }
                for token in tokens {
                    stems.insert(String(token.prefix(5)))
                }
            }
        }
        return Array(stems)
    }

    /// Собирает сцену из реплик, пересекающих подтверждённый культовый момент,
    /// если она свободна (overlapsAny с буфером) и укладывается в лимиты цепочки.
    /// Культовым сценам ослабляем порог длительности (≥ max(8с, minDuration/2)):
    /// даже короткая культовая реплика ценнее длинной бытовой сцены. Сцену длиннее
    /// остатка бюджета акта подрезаем по концу, если после подрезки остаётся ≥12с.
    /// Гейт речи (`minSpeechCoverage`) считается по всему транскрипту (`allSegments`),
    /// а не по окну-выборке: молчаливая часть кадра обязана оставаться в знаменателе.
    private func nextCultScene(
        among candidates: [TranscriptSegment],
        moments: [CultMoment],
        used: [TimeSegment],
        minDuration: Double,
        remainingBudget: Double,
        maxDuration: Double,
        allSegments: [TranscriptSegment],
        minSpeechCoverage: Double
    ) -> TimeSegment? {
        let cultMinDuration = max(8.0, minDuration / 2.0)
        for moment in moments {
            guard let matched = moment.matchedRange else { continue }
            let touching = candidates.filter { $0.end > matched.start && $0.start < matched.end }
            guard let first = touching.first, let last = touching.last else { continue }
            var scene = TimeSegment(start: first.start, end: min(last.end, first.start + maxDuration))
            if scene.duration > remainingBudget {
                let trimmed = TimeSegment(start: scene.start, end: scene.start + remainingBudget)
                guard trimmed.duration >= 12.0 else { continue }
                scene = trimmed
            }
            guard scene.duration >= cultMinDuration, !overlapsAny(range: scene, in: used) else { continue }
            if minSpeechCoverage > 0 {
                let coverage = TranscriptMetrics.coverage(segments: allSegments,
                                                          in: scene.start ... scene.end)
                if coverage < minSpeechCoverage { continue }
            }
            return scene
        }
        return nil
    }

    /// Безмолвный культовый финал как терминальный клип: последние ≤50с диапазона
    /// (конец диапазона сохраняем — держим момент до конца сцены), но не короче 20с
    private static func terminalClip(for range: TimeRange) -> TimeSegment? {
        let duration = range.end - range.start
        guard duration >= 20.0 else { return nil }
        let clipLength = min(duration, 50.0)
        return TimeSegment(start: range.end - clipLength, end: range.end)
    }

    /// Лексемы темы для скоринга сегментов; публичный статик — тот же словарь нужен
    /// фолбэк-скану интро-реплики (EssayTextGroundingService)
    public static func extractThematicKeywords(for concept: ThematicConcept) -> [String] {
        var keywords: Set<String> = []
        let wordLower = concept.word.lowercased()
        keywords.insert(wordLower)

        let semanticThematicMap: [String: [String]] = [
            "эго": ["эго", "гордост", "голов", "враг", "внутри", "я сам", "меня", "себя", "разум", "мысл", "контрол", "побед", "слаб", "боль", "признай", "правд", "голос"],
            "обман": ["обман", "разводк", "лож", "правд", "игра", "шахмат", "противник", "умн", "правил", "сделк", "деньг", "довер", "жадност", "манипул", "верит", "карты"],
            "страх": ["страх", "боит", "боишься", "больно", "смерт", "убит", "паник", "пистолет", "выстрел", "кров", "потер", "конец", "трясет", "ужас", "слабост"],
            "иллюзия": ["иллюзи", "кажет", "реальност", "видит", "слеп", "глаз", "сон", "правд", "скрыт", "прячет", "понима", "кажется", "зеркал", "морок"],
            "жадность": ["жадност", "деньг", "богат", "алчност", "миллион", "долг", "заплат", "цен", "купит", "золот", "казино", "выигрыш", "мало"],
            "терпение": ["терпен", "ждать", "время", "спеш", "тишин", "выдержк", "спокойн", "холоднокров", "секунд"],
            "характер": ["характер", "воля", "сил", "сломат", "высто", "удар", "пада", "встават", "терпеть", "до конца"],
            "одиночество": ["один", "одиночеств", "пустот", "никого", "один на один", "тишин", "бросил", "сам"],
            "предательство": ["преда", "нож в спину", "верност", "предатель", "измен", "верил", "подставил", "крыс"],
            "семья": ["семь", "брат", "отец", "сын", "дочь", "родн", "дом", "дети", "мать", "защит", "кров"]
        ]

        for (key, list) in semanticThematicMap {
            if wordLower.contains(key) || key.contains(wordLower) {
                for item in list { keywords.insert(item) }
            }
        }

        let fullContext = "\(concept.tagline) \(concept.philosophicalPremise) \(concept.suggestedTitle)"
        let tokens = fullContext.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 }

        for token in tokens.prefix(12) {
            let stem = String(token.prefix(5))
            keywords.insert(stem)
        }

        return Array(keywords)
    }

    private func actDramaticKeywords(for actType: LongformActType) -> [String] {
        switch actType {
        case .hook:
            return [
                "всегда", "никогда", "знаешь", "правило", "в этом мире", "жизнь", "выбор", "кто ты", "запомни", "смысл", "смотри", "слушай",
                "игра", "игре", "вещь", "усвоил", "понял", "помню", "первое", "единственный", "способ", "человек", "мир", "закон", "соперник", "враг", "начало", "история", "правда"
            ]
        case .downfall:
            return ["нет", "нельзя", "проиграл", "ошибка", "уходи", "почему ты", "ложь", "черт", "уничтож", "хватит", "поздно", "пропал"]
        case .struggle:
            return ["стреляй", "попробуй", "смотри", "мы", "против", "я не сдамся", "выход", "делай", "бей", "стой", "держись", "вперед"]
        case .catharsis:
            return ["теперь", "понимаю", "всё кончено", "свободен", "жизнь", "выбор", "правда", "на самом деле", "конец", "прости", "отпусти"]
        }
    }

    /// Названия и биты выводятся из РЕАЛЬНО отобранных сцен: прежний фолбэк был таблицей
    /// заранее написанной прозы под конкретные фильмы, теперь название = тип акта,
    /// задача = первое предложение реальной реплики акта.
    /// Без монтажа (`acts` пустые) писать бит нечем, и это НОРМА, а не деградация: пустая
    /// строка и НОЛЬ логов — описывать ещё не смонтированные сцены нечем.
    /// Метод чистый: notice о заглушках печатает только тот, кто отдаёт тексты на экран
    /// (`EssayTextGroundingService.apply` в ветке деградации), иначе каждое здоровое эссе
    /// получало ложную строку «взят честный фолбэк» рядом с реальным логом заземления.
    static func honestActDescriptors(
        acts: [LongformAct],
        transcript: Transcript,
        wordlessSpans: [TimeSegment] = []
    ) -> [(title: String, beat: String)] {
        guard acts.contains(where: { !$0.segments.isEmpty }) else {
            return LongformActType.allCases.map { (title: $0.rawValue, beat: "") }
        }

        return LongformActType.allCases.enumerated().map { index, fallbackType -> (title: String, beat: String) in
            let act = index < acts.count ? acts[index] : nil
            let actType = act?.type ?? fallbackType
            // Первая СЛЫШИМАЯ реплика акта: строка из безмолвного окна, которое зритель не
            // видел, честным битом не считается — она ровно тем и страшна, что правдива о фильме.
            var material = ""
            for segment in (act?.segments ?? []) where material.isEmpty {
                for range in EssayTextGroundingService.audibleRanges(of: segment, wordlessSpans: wordlessSpans) {
                    let line = transcript.slice(start: range.lowerBound, end: range.upperBound).trimmed
                    if !line.isEmpty { material = line; break }
                }
            }
            guard let sentence = firstSentence(of: material) else {
                return (title: actType.rawValue, beat: silentActBeat)
            }
            return (title: actType.rawValue, beat: sentence)
        }
    }

    /// Заглушка акта без реплики в первом сегменте (безмолвный финал)
    static let silentActBeat = "(визуальный финал без реплик)"

    /// Сколько честных битов остались заглушками — числа для единственной notice деградации
    static func unvoicedActCount(_ descriptors: [(title: String, beat: String)]) -> Int {
        descriptors.filter { $0.beat == silentActBeat }.count
    }

    /// Первое предложение строки транскрипта не длиннее 140 символов; nil, если реплики нет
    private static func firstSentence(of text: String) -> String? {
        let clean = text.trimmed
        guard !clean.isEmpty else { return nil }
        var end = clean.endIndex
        for index in clean.indices {
            let char = clean[index]
            if char == "." || char == "!" || char == "?" || char == "…" {
                let next = clean.index(after: index)
                if next == clean.endIndex || clean[next].isWhitespace {
                    end = next
                    break
                }
            }
        }
        let sentence = String(clean[clean.startIndex..<end]).trimmed
        guard !sentence.isEmpty else { return nil }
        return sentence.count > 140 ? String(sentence.prefix(140)) : sentence
    }

    /// Синтетическая арка при отсутствии детального транскрипта
    private func makeSyntheticArc(
        movieTitle: String,
        concept: ThematicConcept,
        targetDuration: Double,
        cultMoments: [CultMoment] = []
    ) -> LongformNarrativeArc {
        let durAct1 = targetDuration * 0.12
        let durAct2 = targetDuration * 0.33
        let durAct3 = targetDuration * 0.35
        let durAct4 = targetDuration * 0.20

        // Монтаж отсутствует → описывать сцены нечем, биты пустые (контракт honestActDescriptors)
        let descriptors = Self.honestActDescriptors(acts: [],
                                                   transcript: Transcript(segments: [], language: nil))

        var currentStart = 0.0
        let act1 = LongformAct(
            type: .hook,
            title: descriptors[0].title,
            dramaticBeat: descriptors[0].beat,
            segments: [TimeSegment(start: currentStart, end: currentStart + durAct1)]
        )
        currentStart += durAct1 + 10.0

        let act2 = LongformAct(
            type: .downfall,
            title: descriptors[1].title,
            dramaticBeat: descriptors[1].beat,
            segments: [TimeSegment(start: currentStart, end: currentStart + durAct2)]
        )
        currentStart += durAct2 + 10.0

        let act3 = LongformAct(
            type: .struggle,
            title: descriptors[2].title,
            dramaticBeat: descriptors[2].beat,
            segments: [TimeSegment(start: currentStart, end: currentStart + durAct3)]
        )
        currentStart += durAct3 + 10.0

        let act4 = LongformAct(
            type: .catharsis,
            title: descriptors[3].title,
            dramaticBeat: descriptors[3].beat,
            segments: [TimeSegment(start: currentStart, end: currentStart + durAct4)]
        )

        return LongformNarrativeArc(
            movieTitle: movieTitle,
            concept: concept,
            acts: [act1, act2, act3, act4],
            summary: "Сквозная арка по фильму \(movieTitle)",
            cultMoments: cultMoments
        )
    }
}
