import Foundation

/// Реализация 4-актного режиссера длинных кинематографических видео Shortcast Cinema
final class LongformNarrativeDirector: LongformNarrativeDirecting, Sendable {

    func buildArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        targetDuration: Double = 780.0,
        llmActs: [LongformActDescriptor]? = nil,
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
                llmActs: llmActs,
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
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act3Segs)
        lastActEnd = act3Segs.map(\.end).max() ?? lastActEnd

        // Безмолвные культовые финалы (якорь по позиции): клипы 20-50с прикрепляются
        // в самый хвост акта 4 напрямую, минуя отбор по диалоговой плотности — там нет
        // диалогов для скоринга. Бюджет акта уменьшаем ЗАРАНЕЕ, чтобы суммарный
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
            bestScore: &selectionScore
        )
        usedRanges.append(contentsOf: act4Segs)

        // Терминальные безмолвные клипы: сцены акта 4 уже отобраны — прикрепляем
        // свободные (без пересечений с usedRanges по конвенции буфера 25с) клипы
        // в хронологическом порядке хвостом акта. Прямой append, минуя
        // selectCohesiveSegments: безмолвный финал не проходит гейт завершённой
        // мысли по последнему сегменту окна (текста там просто нет).
        var act4Segments = act4Segs
        for candidate in terminalCandidates {
            guard !overlapsAny(range: candidate.range, in: usedRanges) else { continue }
            act4Segments.append(candidate.clip)
            usedRanges.append(candidate.clip)
        }

        let descriptors = Self.resolveActDescriptors(llmActs: llmActs, concept: concept, movieTitle: movieTitle)

        let acts = [
            LongformAct(
                type: .hook,
                title: descriptors[0].title,
                dramaticBeat: descriptors[0].beat,
                segments: act1Segs
            ),
            LongformAct(
                type: .downfall,
                title: descriptors[1].title,
                dramaticBeat: descriptors[1].beat,
                segments: act2Segs
            ),
            LongformAct(
                type: .struggle,
                title: descriptors[2].title,
                dramaticBeat: descriptors[2].beat,
                segments: act3Segs
            ),
            LongformAct(
                type: .catharsis,
                title: descriptors[3].title,
                dramaticBeat: descriptors[3].beat,
                segments: act4Segments
            )
        ]

        return LongformNarrativeArc(
            movieTitle: movieTitle,
            concept: concept,
            acts: acts,
            summary: "Сквозное 4-актное эссе «\(concept.word)» по фильму «\(movieTitle)»",
            mood: "dramatic",
            cultMoments: cultMoments
        )
    }

    // MARK: - Публичная механика AI-режиссёра эссе

    /// Меню кандидатов-сцен окна акта: лучшие непересекающиеся окна скорера.
    /// Каждая выбранная сцена уходит в локальную копию usedRanges — следующая
    /// итерация её исключает (буфер 25с зашит в скорер). Стоп по пустому
    /// результату, слишком короткой сцене (<10с) или исчерпании maxCandidates.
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
                minRangeDuration: 12.0,
                cultMoments: cultMoments,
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
    /// Форма вызова повторяет per-act вызов из buildArc.
    public func heuristicActSegments(
        from segments: [TranscriptSegment],
        in window: ClosedRange<Double>,
        minStartTime: Double,
        usedRanges: [TimeSegment],
        targetDuration: Double,
        concept: ThematicConcept,
        actType: LongformActType,
        chainCeiling: Double,
        cultMoments: [CultMoment]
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
        minRangeDuration: Double? = nil,
        cultMoments: [CultMoment] = [],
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
            let start = max(window.lowerBound, minStartTime)
            return [TimeSegment(start: start, end: start + targetDuration)]
        }

        let thematicKeywords = extractThematicKeywords(for: concept)
        let dramaticKeywords = actDramaticKeywords(for: actType)
        let coreWord = concept.word.lowercased()
        let cultStems = cultQuoteStems(for: cultMoments)

        var bestStartIdx = -1
        var bestLength = 0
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
                continue
            }

            let relaxedMinDuration = minRangeDuration ?? min(20.0, targetDuration * 0.40)
            let minAllowedDur: Double
            if actType == .catharsis {
                // Если фраза несет высший катарсис, допускаем лаконичный афоризм от 5.0с
                minAllowedDur = thoughtEval.isCompleteThought ? 5.0 : relaxedMinDuration
            } else {
                minAllowedDur = relaxedMinDuration
            }
            guard currDur >= minAllowedDur else { continue }

            let candidateRange = TimeSegment(start: candidates[i].start, end: candidates[j - 1].end)
            if overlapsAny(range: candidateRange, in: usedRanges) {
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

            if score > bestScore {
                bestScore = score
                bestStartIdx = i
                bestLength = j - i
            }
        }

        guard bestStartIdx >= 0 else {
            if !allowChaining {
                return []
            }
            let start = max(window.lowerBound, minStartTime)
            return [TimeSegment(start: start, end: start + targetDuration)]
        }

        let slice = candidates[bestStartIdx..<(min(bestStartIdx + max(bestLength, 1), candidates.count))]
        guard let first = slice.first, let last = slice.last else {
            if !allowChaining {
                return []
            }
            return [TimeSegment(start: window.lowerBound, end: window.lowerBound + targetDuration)]
        }

        let isAct1 = (actType == .hook)
        let isAct3 = (actType == .struggle)
        let isAct4 = (actType == .catharsis)
        let minSegmentDuration = isAct4 ? 5.0 : 15.0
        let rawRange = TimeSegment(start: first.start, end: max(last.end, first.start + minSegmentDuration))
        let headPadding: Double = isAct1 ? 3.0 : (isAct3 ? 1.2 : (isAct4 ? 1.5 : 0.5))
        // Хвостовой паддинг 0.85с для естественного затухания реплики, эха и реверберации
        // перед плавным кинематографическим затемнением на склейке (устраняет эффект обрыва слов)
        let tailPadding: Double = 0.85
        let maxSceneDuration = targetDuration * 2.2

        let detector = SentenceBoundaryDetector(
            headPadding: headPadding,
            tailPadding: tailPadding,
            minSegmentDuration: minSegmentDuration,
            maxShortsDuration: maxSceneDuration
        )

        let refined = detector.refineSceneBoundary(
            range: rawRange,
            maxAllowedDuration: maxSceneDuration,
            in: allSegments
        )

        var resultSegments = [refined]

        // Мульти-сценный монтаж для всех актов («нарезка из нескольких сцен, соединённая фейдами»):
        // пока суммарный хронометраж акта меньше ~95% бюджета, дополняем его лучшими свободными сценами
        // — максимум 6 дополнительных сцен. Минимальная дистанция 45 секунд исключает взятие реплик
        // из той же самой сцены фильма, а usedRanges + overlapsAny (буфер 25с) исключают дубли
        // и наложения между актами.
        // Акт 1: дополнительные сцены идут ПОСЛЕ спокойного пролога; Акт 4: строго ДО финала,
        // чтобы последний сегмент всегда оставался завершенной мыслью (путь ThoughtCompletionScorer).
        if allowChaining {
            let chainSpacing: Double = 45.0
            let maxAdditionalScenes = 6
            let minChainSceneDuration = 12.0
            var extendedUsed = usedRanges
            extendedUsed.append(refined)

            for _ in 0..<maxAdditionalScenes {
                let currentTotal = resultSegments.reduce(0.0) { $0 + $1.duration }
                guard currentTotal < (targetDuration * 0.95) else { break }

                let remainingBudget = max(targetDuration - currentTotal, minChainSceneDuration)
                let chainMinStartTime: Double
                let chainLower: Double
                var chainUpper: Double
                if isAct4 {
                    // Сцены-предвестники перед финалом: кандидат обязан начаться не позже начала финала,
                    // от наложения на финал защищает overlapsAny (буфер 25с) внутри рекурсивного отбора
                    let currentFirstStart = resultSegments.map(\.start).min() ?? refined.start
                    chainMinStartTime = window.lowerBound
                    chainLower = window.lowerBound
                    chainUpper = max(window.lowerBound, min(window.upperBound, currentFirstStart))
                } else {
                    let currentLastEnd = resultSegments.map(\.end).max() ?? refined.end
                    chainMinStartTime = currentLastEnd + chainSpacing
                    // Горизонт поиска следует за цепочкой вглубь фильма: при редких репликах следующая
                    // сцена может начинаться за пределами исходного окна акта (не дальше бюджета акта
                    // вперёд). Хронологию актов обеспечивают динамические окна последующих актов,
                    // а от наложений — usedRanges с буфером 25с.
                    chainLower = window.lowerBound
                    chainUpper = min(
                        max(window.upperBound, currentLastEnd + max(3.0 * chainSpacing, targetDuration)),
                        max(window.lowerBound, chainCeiling)
                    )
                }

                var chainCandidates = allSegments.filter {
                    $0.start >= max(chainLower, chainMinStartTime) && $0.start <= chainUpper
                }
                // Если рядом с цепочкой связная речь закончилась, а бюджет акта не набран
                // (разреженный хвост фильма) — расширяем горизонт ещё на 1-2 бюджета акта
                var horizonRetries = 0
                while chainCandidates.isEmpty, !isAct4, horizonRetries < 2 {
                    horizonRetries += 1
                    let currentLastEnd = resultSegments.map(\.end).max() ?? refined.end
                    chainUpper = min(
                        max(window.upperBound, currentLastEnd + max(3.0 * chainSpacing, targetDuration)
                            + Double(horizonRetries) * targetDuration),
                        max(window.lowerBound, chainCeiling)
                    )
                    chainCandidates = allSegments.filter {
                        $0.start >= max(chainLower, chainMinStartTime) && $0.start <= chainUpper
                    }
                }
                guard !chainCandidates.isEmpty else { break }

                // Первый проход цепочки: неиспользованная сцена, пересекающая подтверждённый
                // культовый момент (дистанция 45с и буфер overlapsAny действуют через chainMinStartTime
                // и extendedUsed) — приоритет перед общим проходом по лучшему скору
                if let cultScene = nextCultScene(
                    among: chainCandidates,
                    moments: cultMoments,
                    used: extendedUsed,
                    minDuration: minChainSceneDuration,
                    remainingBudget: remainingBudget,
                    maxDuration: remainingBudget * 2.2
                ) {
                    if isAct4 {
                        resultSegments.insert(cultScene, at: 0)
                    } else {
                        resultSegments.append(cultScene)
                    }
                    extendedUsed.append(cultScene)
                    continue
                }

                // Отдельный приёмник скора: скор внешней (лучшей) сцены акта
                // не должен затираться скором сцены-добавки цепочки
                var chainedSceneScore: Double = 0.0
                let additionalSegments = selectCohesiveSegments(
                    from: allSegments,
                    in: chainLower ... chainUpper,
                    minStartTime: chainMinStartTime,
                    usedRanges: extendedUsed,
                    targetDuration: remainingBudget,
                    concept: concept,
                    actType: actType,
                    allowChaining: false,
                    chainCeiling: chainCeiling,
                    minRangeDuration: minChainSceneDuration,
                    cultMoments: cultMoments,
                    bestScore: &chainedSceneScore
                )
                guard let next = additionalSegments.first, next.duration >= minChainSceneDuration, !overlapsAny(range: next, in: extendedUsed) else {
                    break
                }
                if isAct4 {
                    // Хронологический порядок: предвестники вставляются перед финалом
                    resultSegments.insert(next, at: 0)
                } else {
                    resultSegments.append(next)
                }
                extendedUsed.append(next)
            }
        }

        return resultSegments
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
    /// остатка бюджета акта подрезаем по концу, если после подрезки остаётся ≥12с
    private func nextCultScene(
        among candidates: [TranscriptSegment],
        moments: [CultMoment],
        used: [TimeSegment],
        minDuration: Double,
        remainingBudget: Double,
        maxDuration: Double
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

    private func extractThematicKeywords(for concept: ThematicConcept) -> [String] {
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

    /// Отдаёт предпочтение LLM-названиям актов, если они валидны (4 акта в каноническом порядке с непустыми названиями),
    /// иначе использует адаптивные шаблонные дескрипторы (фолбэк при недоступности LLM).
    /// Публично для EssayDirectorService; buildArc собирает арку через этот же метод.
    public static func resolveActDescriptors(
        llmActs: [LongformActDescriptor]?,
        concept: ThematicConcept,
        movieTitle: String
    ) -> [(title: String, beat: String)] {
        let canonicalOrder: [LongformActType] = [.hook, .downfall, .struggle, .catharsis]
        if let llmActs, llmActs.count == canonicalOrder.count,
           zip(llmActs, canonicalOrder).allSatisfy({ pair in pair.0.type == pair.1 }),
           llmActs.allSatisfy({ !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return llmActs.map { (title: $0.title, beat: $0.beat) }
        }
        // Адаптивный фолбэк намеренно остаётся нетронутым приватным instance-методом:
        // класс не имеет хранимого состояния, временный инстанс безвреден
        return LongformNarrativeDirector().adaptiveActDescriptors(for: concept, movieTitle: movieTitle)
    }

    /// Адаптивные драматургические названия и задачи актов под тему и конкретный фильм в стиле @prrodan
    private func adaptiveActDescriptors(
        for concept: ThematicConcept,
        movieTitle: String
    ) -> [(title: String, beat: String)] {
        let w = concept.word.lowercased()
        let t = movieTitle.lowercased()

        // 1. «В погоне за счастьем» / The Pursuit of Happyness / Тема счастья и борьбы с нищетой
        if t.contains("погоне за счастьем") || t.contains("pursuit of happyness") || w.contains("счасть") || w.contains("бедность") || w.contains("надежд") {
            return [
                ("Точка слома и долги", "Когда реальность отбирает всё, кроме отцовской ответственности за сына."),
                ("Ночлег в метро", "Дно отчаяния: закрытая дверь туалета и страх перед неизвестным завтра."),
                ("Бег наперегонки с судьбой", "Единственный шанс среди сотен тех, кто не верит в тебя."),
                ("Та самая часть жизни — Счастье", "Катарсис: слезы среди аплодирующей толпы и победа над безнадежностью.")
            ]
        }
        // 2. «Бойцовский клуб» / Fight Club / Тема контроля, бунта и эго
        else if t.contains("бойцовский клуб") || t.contains("fight club") || w.contains("контрол") || w.contains("свобод") || w.contains("бунт") {
            return [
                ("Иллюзия комфорта", "Вещи, которыми ты владеешь, начинают владеть тобой."),
                ("Пробуждение зверя", "Боль как единственный способ почувствовать себя по-настоящему живым."),
                ("Проект «Разгром»", "Когда освобождение превращается в новый культ и пожирает создателя."),
                ("Мы встретились в странный период", "Катарсис: разрушение небоскрёбов и освобождение через падение иллюзий.")
            ]
        }
        // 3. «Крестный отец» / The Godfather / Тема семьи, долга и власти
        else if t.contains("крестный отец") || t.contains("крёстный отец") || t.contains("godfather") || w.contains("семь") || w.contains("долг") || w.contains("честь") {
            return [
                ("Сын своего отца", "Отказ от чужого пути и наивная надежда остаться чистым."),
                ("Неизбежность выбора", "Выстрел в ресторане: рубеж, после которого возврата в прошлую жизнь нет."),
                ("Защитить семью любой ценой", "Кровь за кровь: закон выживания в мире, где жалость наказуема."),
                ("Цена крещения", "Катарсис: абсолютная власть и ледяное одиночество за закрывающейся дверью кабинета.")
            ]
        }
        // 4. «Интерстеллар» / Interstellar / Тема времени, любви и самопожертвования
        else if t.contains("интерстеллар") || t.contains("interstellar") || w.contains("космос") || w.contains("самопожертвован") {
            return [
                ("Пыль и обещание", "Оставить родной дом ради спасения тех, кого любишь больше собственной жизни."),
                ("Беспощадность времени", "Каждый час на этой планете — семь потерянных лет на Земле."),
                ("На краю горизонта событий", "Одиночество в бесконечности: когда расчеты дают сбой перед человеческим фактором."),
                ("Сквозь измерения", "Катарсис: любовь — единственная сила, способная преодолеть гравитацию и время.")
            ]
        }
        // 5. «Одержимость» / Whiplash / Тема перфекционизма и величия
        else if t.contains("одержимост") || t.contains("whiplash") || w.contains("величи") || w.contains("перфекционизм") {
            return [
                ("Жертва ради величия", "Второй Чарли Паркер не рождается без предельного психологического давления."),
                ("Кровь на барабанах", "Стертые в кровь пальцы: когда стремление к идеалу становится безумием."),
                ("Разбитый инструмент", "Авария, сломанная мечта и пустота жизни без сцены."),
                ("Финальное соло Caravan", "Катарсис: кивок дирижера и рождение абсолютного чудовища джаза.")
            ]
        }
        // 6. «Джокер» / «Темный рыцарь» / Тема хаоса, безумия и отверженности
        else if t.contains("джокер") || t.contains("joker") || t.contains("темный рыцарь") || t.contains("dark knight") || w.contains("безуми") || w.contains("хаос") {
            return [
                ("Невидимый человек", "Мир, который не замечает твоей боли, пока ты не начинаешь кричать."),
                ("Танец на ступенях", "Сброшенная маска: первый шаг к принятию внутреннего хаоса."),
                ("Экзамен человечности", "Когда общество заставляют посмотреть в собственное отражение."),
                ("Улыбка кровью", "Катарсис: город встречает того, кого сам же и породил.")
            ]
        }
        // 7. «Револьвер» / Revolver / Иллюзия, эго, самообман
        else if w.contains("иллюзи") || w.contains("эго") || w.contains("обман") || t.contains("револьвер") || t.contains("revolver") {
            return [
                ("Шахматная партия", "Правила игры, в которой ты думаешь, что контролируешь ситуацию."),
                ("Голос, которому ты веришь", "Разрушение уверенности: главный враг говорит твоим собственным голосом."),
                ("Смерть своего эго", "Предел страха: признать ложь и встретиться лицом к лицу с истинным врагом."),
                ("Кто дёргает за ниточки", "Катарсис: освобождение от власти иллюзии и победа над собой.")
            ]
        }
        // 8. Алчность, богатство, деньги и власть
        else if w.contains("деньг") || w.contains("успех") || w.contains("жадност") || w.contains("власт") {
            return [
                ("Правила игры", "Открывающий конфликт: цена влияния и первый крупный куш."),
                ("Голод без насыщения", "Разрушение внутренних принципов и растущие с каждым днем аппетиты."),
                ("Точка невозврата", "Пик давления: момент, когда выстроенная система начинает пожирать тебя самого."),
                ("Пустота на вершине", "Катарсис: что остаётся, когда всё куплено, но ничто не способно спасти.")
            ]
        }
        // 9. Дисциплина, характер, терпение и сила воли
        else if w.contains("дисциплин") || w.contains("терпен") || w.contains("характер") || w.contains("вол") || w.contains("сил") {
            return [
                ("Вызов и амбиция", "Исходная точка: готовность пойти дальше, чем согласны пойти другие."),
                ("Кровь и сомнения", "Падение: когда кажется, что все колоссальные усилия были потрачены впустую."),
                ("Предел прочности", "Кульминация борьбы: способность терпеть боль и продолжать двигаться вперед."),
                ("Триумф характера", "Катарсис: победа не над соперниками или обстоятельствами, а над собственной слабостью.")
            ]
        }
        // 10. Одиночество, страх, пустота и экзистенциальный кризис
        else if w.contains("одиночеств") || w.contains("пустот") || w.contains("страх") || w.contains("груст") || t.contains("сопрано") || t.contains("soprano") {
            return [
                ("Тяжесть фасада", "Внешняя несокрушимость и глубокая внутренняя трещина, которую никто не видит."),
                ("Круг сужается", "Одиночество среди людей: потеря доверия и страх совершить непоправимую ошибку."),
                ("Один на один с тьмой", "Пик экзистенциального кризиса: от чего не способны защитить статус и влияние."),
                ("Момент тишины", "Катарсис: осознание горькой правды о себе, когда отброшено всё наносное.")
            ]
        }
        // 11. Универсальный адаптивный генератор под фильм и тему
        else {
            let cleanWord = concept.word.trimmingCharacters(in: .whitespacesAndNewlines).capitalized
            let cleanMovie = movieTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let movieContext = cleanMovie.isEmpty ? "" : " в «\(cleanMovie)»"
            return [
                ("Зарождение «\(cleanWord)»", "Открывающий вызов и первый шаг навстречу неизвестности\(movieContext)."),
                ("Испытание сомнением", "Кризис и неизбежное столкновение с суровой реальностью."),
                ("Точка слома", "Борьба на пределе человеческих сил вопреки всем обстоятельствам."),
                ("Катарсис: Правда о себе", "Обретение подлинного смысла «\(cleanWord)» и истинной цены пройденного пути.")
            ]
        }
    }

    /// Синтетическая арка при отсутствии детального транскрипта
    private func makeSyntheticArc(
        movieTitle: String,
        concept: ThematicConcept,
        targetDuration: Double,
        llmActs: [LongformActDescriptor]? = nil,
        cultMoments: [CultMoment] = []
    ) -> LongformNarrativeArc {
        let durAct1 = targetDuration * 0.12
        let durAct2 = targetDuration * 0.33
        let durAct3 = targetDuration * 0.35
        let durAct4 = targetDuration * 0.20

        let descriptors = Self.resolveActDescriptors(llmActs: llmActs, concept: concept, movieTitle: movieTitle)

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
