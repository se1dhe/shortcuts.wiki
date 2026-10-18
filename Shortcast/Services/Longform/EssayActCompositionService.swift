import Foundation
import MLXLMCommon
import OSLog

/// Поктовая композиция одного акта эссе: механическое меню кандидатов → один LLM-выбор
/// по id → жёсткая механическая валидация (§3). Промпт-билдеры, планировщик окон, сериализатор
/// меню, валидатор и парсер — чистые статики (тестируются без LLM); composeAct только
/// гоняет таймаут-гонку и зовёт статики (паттерн CultMomentProposalService).
struct EssayActCompositionService: Sendable {

    static let requestTimeoutSeconds: TimeInterval = 120   // на один акт
    static let maxMenuCandidates = 20
    static let budgetFillMinimum = 0.85
    /// Дискретные сцены не складываются ровно в 100% бюджета: без запаса 85–100% недостижим.
    /// 780×1.05 = 819с + механический хвост ≤ 45с ⇒ эссе остаётся в коридоре 8–15 мин (≤900с).
    static let budgetFillMaximum = 1.05
    static let overlapBufferSeconds = 25.0   // паритет с LongformNarrativeDirector.overlapsAny
    static let menuCharBudget = 6_500
    static let windowedContextChars = 2_000
    /// Доля совпадений слов тэглайна акта со слоганом темы/другим актом (максимум Jaccard
    /// и включение-подобия), при которой тэглайн считается переписанным, а не новым.
    static let taglineSimilarityReject = 0.5
    static let taglineMaximumCharacters = 60

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayActComposition")
    private static let maxAttempts = 3
    private static let invalidJSONRetrySuffix =
        "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-объектом без markdown, без пояснений и без текста до или после объекта."

    /// Канонический таргет эссе из wiring (780с) — единственный источник бюджетов
    /// для min-ширины окон в статическом планировщике.
    private static let canonicalEssayTarget: Double = 780.0

    // MARK: - Планировщик окон (статики)

    /// Окна актов из бит-карты: 4 непрерывные группы битов, чьи доли хронометража ближе всех
    /// к каноническим долям актов; окно = доля ± 10% фильма. nil → легаси-окна (фолбэк).
    static func actWindows(from beats: [FilmBeat], totalMovieDuration: Double,
                           filmDuration: Double?) -> [ClosedRange<Double>]? {
        guard beats.count >= 4, totalMovieDuration > 0 else { return nil }

        // Тот же порядок/кап, что у парсера бит-карты: сортировка по старту, >6 → 6 крупнейших
        var sorted = beats.sorted {
            ($0.positionPercentStart, $0.positionPercentEnd)
                < ($1.positionPercentStart, $1.positionPercentEnd)
        }
        if sorted.count > 6 {
            let ranked = sorted.sorted {
                let span0 = $0.positionPercentEnd - $0.positionPercentStart
                let span1 = $1.positionPercentEnd - $1.positionPercentStart
                if span0 != span1 { return span0 > span1 }
                return $0.positionPercentStart < $1.positionPercentStart
            }
            sorted = Array(ranked.prefix(6)).sorted {
                ($0.positionPercentStart, $0.positionPercentEnd)
                    < ($1.positionPercentStart, $1.positionPercentEnd)
            }
        }
        let count = sorted.count
        let targets = [LongformActType.hook, .downfall, .struggle, .catharsis]
            .map(\.targetDurationRatio)

        // 3 точки разреза среди count-1 промежутков: перебор C(5,3) ≤ 10 размещений.
        // Минимум Σ|доля группы − канон|; детерминизм — лексикографически первое
        // размещение (при равном счёте побеждает разрез, найденный раньше).
        var bestSplits: (splits: [Int], score: Double)?
        for g2 in 1...(count - 3) {
            for g3 in (g2 + 1)...(count - 2) {
                for g4 in (g3 + 1)...(count - 1) {
                    let boundaries = [
                        sorted[0].positionPercentStart,
                        sorted[g2].positionPercentStart,
                        sorted[g3].positionPercentStart,
                        sorted[g4].positionPercentStart,
                        100.0
                    ]
                    var score = 0.0
                    for group in 0..<4 {
                        let share = (boundaries[group + 1] - boundaries[group]) / 100.0
                        score += abs(share - targets[group])
                    }
                    if let current = bestSplits, score >= current.score { continue }
                    bestSplits = ([g2, g3, g4], score)
                }
            }
        }
        guard let bestSplits else { return nil }

        // Перевод в секунды: доля ± overlap; акт 1 от нуля, акт 4 до конца фильма + 10с
        let overlap = 0.10 * totalMovieDuration
        let upperBound = (filmDuration ?? totalMovieDuration) + 10.0
        let splits = bestSplits.splits
        let bounds = [
            sorted[0].positionPercentStart,
            sorted[splits[0]].positionPercentStart,
            sorted[splits[1]].positionPercentStart,
            sorted[splits[2]].positionPercentStart,
            100.0
        ].map { max(0.0, min($0, 100.0)) / 100.0 * totalMovieDuration }

        var windows: [ClosedRange<Double>] = []
        for group in 0..<4 {
            var lo = max(0.0, min(bounds[group] - overlap, upperBound))
            var hi = max(0.0, min(bounds[group + 1] + overlap, upperBound))
            if hi < lo { hi = lo }
            windows.append(lo...hi)
        }
        windows[0] = 0.0...windows[0].upperBound
        windows[3] = windows[3].lowerBound...upperBound

        // Min-ширина окна: max(120, бюджет акта × 1.5) — симметричное расширение с реклэмпом
        for group in 0..<4 {
            let budget = canonicalEssayTarget * targets[group]
            let minWidth = max(120.0, budget * 1.5)
            let lo = windows[group].lowerBound
            let hi = windows[group].upperBound
            if hi - lo >= minWidth { continue }
            let center = (lo + hi) / 2.0
            var newLo = max(0.0, center - minWidth / 2.0)
            var newHi = min(upperBound, center + minWidth / 2.0)
            if newHi - newLo < minWidth {
                if newLo <= 0.0 {
                    newHi = min(upperBound, max(newHi, minWidth))
                } else if newHi >= upperBound {
                    newLo = max(0.0, min(newLo, newHi - minWidth))
                } else {
                    newHi = min(upperBound, newLo + minWidth)
                    newLo = max(0.0, newHi - minWidth)
                }
            }
            if newHi < newLo { newHi = newLo }
            windows[group] = newLo...newHi
        }

        // Монотонность нижних/верхних границ: нарушающую более позднюю границу
        // срезаем к соседней с минимальным зазором 30с (нестрогая монотонность легальна —
        // окна и так перекрываются на 10% фильма)
        var previousLo = windows[0].lowerBound
        var previousHi = windows[0].upperBound
        for group in 1..<4 {
            var lo = windows[group].lowerBound
            var hi = windows[group].upperBound
            if lo < previousLo { lo = min(previousLo + 30.0, upperBound) }
            if hi < previousHi { hi = min(previousHi + 30.0, upperBound) }
            if hi < lo { hi = lo }
            windows[group] = lo...hi
            previousLo = lo
            previousHi = hi
        }

        return windows
    }

    /// Легаси-окна сегодняшнего директора — точные формулы buildArc
    /// (LongformNarrativeDirector.swift :53/:69/:87/:113). Намеренное дублирование:
    /// OFF-путь и фолбэк бит-карты обязаны давать те же окна, что и сегодняшний монтаж,
    /// а файл директора не трогается. Члены `lastActEnd + 2.0` в buildArc зависят от
    /// уже отобранных сцен предыдущего акта; в статической версии (окна строятся ДО
    /// отбора) они вырождаются в константу 2.0, остаются дробные границы формул.
    static func legacyActWindows(totalMovieDuration: Double, isFullMovie: Bool) -> [ClosedRange<Double>] {
        let total = totalMovieDuration
        let durAct2 = canonicalEssayTarget * LongformActType.downfall.targetDurationRatio
        let durAct3 = canonicalEssayTarget * LongformActType.struggle.targetDurationRatio
        let durAct4 = canonicalEssayTarget * LongformActType.catharsis.targetDurationRatio

        let act1Window: ClosedRange<Double> = 0.0...(isFullMovie ? total * 0.35 : total * 0.25)
        let act2Min = max(2.0, isFullMovie ? total * 0.15 : total * 0.20)
        let act2Max = max(act2Min + durAct2 * 1.5, isFullMovie ? total * 0.60 : total * 0.50)
        let act3Min = max(2.0, total * 0.50)
        let act3Max = max(act3Min + durAct3 * 1.5, isFullMovie ? total * 0.82 : total * 0.80)
        let act4Min = max(2.0, isFullMovie ? total * 0.70 : total * 0.75)
        let act4Max = max(act4Min + durAct4 * 1.5, total + 10.0)

        return [
            act1Window,
            act2Min...act2Max,
            act3Min...act3Max,
            act4Min...act4Max
        ]
    }

    // MARK: - Сериализатор меню (статик)

    /// Меню для LLM: id — ЕДИНСТВЕННЫЙ способ ссылки на сцену (никаких таймкодов в ответе).
    /// K{i} — 1-based индекс в переданном массиве культ-моментов окна. Если меню не влезает
    /// в menuCharBudget, выкидываются сцены с минимальным скором (не культ-расширения);
    /// id оставшихся НЕ перенумеровываются — разрывы однозначны, а полный массив у вызывающего
    /// кода остаётся валидным ключом для validate.
    static func serializeMenu(candidates: [SceneCandidate], cultMoments: [CultMoment],
                              actType: LongformActType, budget: Double) -> String {
        var kept = candidates
        var lines: [String] = []
        repeat {
            lines = menuLines(candidates: kept, cultMoments: cultMoments, actType: actType, budget: budget)
            let total = lines.reduce(0) { $0 + $1.count }
            if total <= menuCharBudget { break }
            guard let victimIndex = kept.indices
                .filter({ !kept[$0].isCultExpansion })
                .min(by: {
                    if kept[$0].score != kept[$1].score { return kept[$0].score < kept[$1].score }
                    return kept[$0].id > kept[$1].id
                }) else { break }
            kept.remove(at: victimIndex)
        } while true
        return lines.joined(separator: "\n")
    }

    private static func menuLines(candidates: [SceneCandidate], cultMoments: [CultMoment],
                                 actType: LongformActType, budget: Double) -> [String] {
        let useHours = (candidates.map { $0.range.end }.max() ?? 0.0) >= 3_600.0
        var lines: [String] = ["КАНДИДАТЫ СЦЕН (выбирай ТОЛЬКО по id из этого списка):"]
        if candidates.isEmpty {
            lines.append("(в окне акта нет подходящих кандидатов-сцен)")
        }
        for candidate in candidates {
            let range = candidate.range
            var line = "[\(candidate.id)] [\(timestamp(range.start, useHours: useHours))-\(timestamp(range.end, useHours: useHours))] "
                + "(\(Int(range.duration.rounded()))с, \(String(format: "%.1f", candidate.wordsPerSecond)) сл/с) "
                + previewLine(candidate.preview)
            for index in candidate.cultMomentIndexes where cultMoments.indices.contains(index) {
                line += " КУЛЬТ K\(index + 1)"
            }
            lines.append(line)
        }
        guard !cultMoments.isEmpty else { return lines }
        lines.append("КУЛЬТОВЫЕ МОМЕНТЫ ОКНА:")
        for (index, moment) in cultMoments.enumerated() {
            let fragment = moment.quoteFragments.first?.trimmed ?? ""
            let fragmentPart = fragment.isEmpty ? "" : " «\(fragment)»"
            let relevance = String(moment.thesisRelevance.trimmed.prefix(120))
            let holder = candidates
                .filter { $0.cultMomentIndexes.contains(index) }
                .sorted { $0.id < $1.id }
                .first
            let reference = holder.map { "(в кандидате [\($0.id)])" } ?? "(кандидата в окне нет)"
            lines.append("K\(index + 1)\(fragmentPart) — \(relevance) \(reference)")
        }
        return lines
    }

    private static func previewLine(_ preview: String) -> String {
        preview.count > 201 ? String(preview.prefix(200)) + "…" : preview
    }

    private static func timestamp(_ seconds: Double, useHours: Bool) -> String {
        let t = Int(seconds.rounded())
        if useHours {
            return String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
        }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    // MARK: - Валидатор выбора (статик, §3)

    /// Жёсткая механическая валидация выбора LLM — правила §3 по порядку:
    /// (1) существование id + дубликаты; (2) культ-флаги: вставка расширенного кандидата
    /// в хронологическую позицию, если суммарно ≤ budgetFillMaximum бюджета; (3) дедуп
    /// пересечений с буфером 25с; (4) переполнение — снос с конца порядка LLM, кроме
    /// единственного носителя K-флага; (5) недобор < 85% —
    /// докидка по score desc; (6) финальная завершённость мысли акта 4; (8) хронологический
    /// порядок склейки внутри акта (акты I–III по старту сцены, финал акта 4 закреплён в хвосте).
    /// Валидатор никогда не изобретает таймкоды и не пересекает границы (правило 7 — они уже нарезаны).
    /// `sceneTexts` (id → полный текст сцены) нужен правилу 6: превью кандидата обрезано
    /// на 200 символах и почти всегда «незавершено» само по себе. `conceptTagline` и
    /// `takenTaglines` (дефолты сохраняют компиляцию старых тестов) нужны правилу 9: тэглайн акта
    /// обязан описывать его сцены, а не пересказывать слоган темы или подзаголовок соседа.
    static func validate(selection: ActCompositionSelection?, candidates: [SceneCandidate],
                         cultMoments: [CultMoment], budget: Double, actType: LongformActType,
                         sceneTexts: [Int: String] = [:], conceptTagline: String? = nil,
                         takenTaglines: Set<String> = [])
        -> (segments: [TimeSegment], tagline: String?, dropped: Int, filledPercent: Double)? {
        guard let selection, budget > 0 else { return nil }
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // (1) существование id; дубликат живёт первым вхождением
        var order: [SceneCandidate] = []
        var dropped = 0
        var seen = Set<Int>()
        for id in selection.orderedSceneIDs {
            guard let candidate = byID[id], seen.insert(id).inserted else {
                dropped += 1
                continue
            }
            order.append(candidate)
        }
        guard !order.isEmpty else { return nil }

        // (2) культ-флаги: носитель момента уже выбран — ок; иначе вставка, если влезает
        for k in selection.cultMomentIDs {
            let momentIndex = k - 1
            guard cultMoments.indices.contains(momentIndex) else {
                Self.logger.notice("validate: культ-флаг K\(k, privacy: .public) вне массива моментов — сброшен")
                continue
            }
            let carrier = candidates.first { $0.isCultExpansion && $0.cultMomentIndexes.contains(momentIndex) }
                ?? candidates.first { $0.cultMomentIndexes.contains(momentIndex) }
            guard let carrier else {
                Self.logger.notice("validate: у K\(k, privacy: .public) нет кандидата-носителя в меню — флаг сброшен")
                continue
            }
            guard !order.contains(where: { $0.id == carrier.id }) else { continue }
            let currentTotal = order.reduce(0.0) { $0 + $1.duration }
            guard currentTotal + carrier.duration <= budget * budgetFillMaximum else {
                Self.logger.notice("validate: культ-сцена K\(k, privacy: .public) не влезает в бюджет — флаг сброшен")
                continue
            }
            let position = order.firstIndex { $0.range.start > carrier.range.start } ?? order.count
            order.insert(carrier, at: position)
        }

        // (3) дедуп пересечений (буфер 25с): живёт более ранний в порядке LLM
        var kept: [SceneCandidate] = []
        for candidate in order {
            let overlapsKept = kept.contains { existing in
                max(existing.range.start - overlapBufferSeconds, candidate.range.start)
                    < min(existing.range.end + overlapBufferSeconds, candidate.range.end)
            }
            if !overlapsKept { kept.append(candidate) }
        }
        order = kept

        // (4) переполнение: снос с конца порядка LLM, но единственный носитель запрошенного
        // K-флага защищён; когда снимать нечего, перелёт остаётся (ветка break — одна строка).
        var total = order.reduce(0.0) { $0 + $1.duration }
        while total > budget * budgetFillMaximum, !order.isEmpty {
            let protected = soleCultCarrierIDs(in: order, requested: selection.cultMomentIDs)
            guard let victimIndex = order.indices.last(where: { !protected.contains(order[$0].id) })
            else {
                Self.logger.notice("\(Self.overfillNotice(total: total, budget: budget, protectedIDs: Array(protected)), privacy: .public)")
                break
            }
            total -= order[victimIndex].duration
            order.remove(at: victimIndex)
        }
        guard !order.isEmpty else { return nil }

        // (5) недобор: докидка по score desc из невыбранных, без пересечений и перелёта
        if total < budget * budgetFillMinimum {
            let usedIDs = Set(order.map(\.id))
            let pool = candidates
                .filter { !usedIDs.contains($0.id) }
                .sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.id < $1.id
                }
            for candidate in pool {
                if total >= budget * budgetFillMinimum { break }
                guard total + candidate.duration <= budget * budgetFillMaximum else { continue }
                let overlapsOrder = order.contains { existing in
                    max(existing.range.start - overlapBufferSeconds, candidate.range.start)
                        < min(existing.range.end + overlapBufferSeconds, candidate.range.end)
                }
                if overlapsOrder { continue }
                let position = order.firstIndex { $0.range.start > candidate.range.start } ?? order.count
                order.insert(candidate, at: position)
                total += candidate.duration
            }
        }

        // (6) финал акта 4 обязан завершать мысль: двигаем лучшую завершённую сцену в конец
        if actType == .catharsis, let last = order.last {
            let textOf: (SceneCandidate) -> String = { sceneTexts[$0.id] ?? $0.preview }
            let lastComplete = ThoughtCompletionScorer
                .evaluateConcludingPhrase(textOf(last), isFinaleAct: true)
                .isCompleteThought
            if !lastComplete {
                let passing = order.indices.filter {
                    ThoughtCompletionScorer
                        .evaluateConcludingPhrase(textOf(order[$0]), isFinaleAct: true)
                        .isCompleteThought
                }
                if let best = passing.max(by: {
                    if order[$0].score != order[$1].score { return order[$0].score < order[$1].score }
                    return $0 < $1
                }) {
                    let scene = order.remove(at: best)
                    order.append(scene)
                    Self.logger.notice("validate: финальная сцена не завершала мысль — в конец двигается кандидат [\(scene.id, privacy: .public)]")
                }
            }
        }

        // (8) хронология склейки: порядок id, который запросила модель, ничего не знает о таймкодах.
        // В прогоне «Идентичность» акт III начался сценой 8345с и откатился к 5811с — back-jump на
        // 2500с плюс спойлер материала акта IV (его окно стартует с 7287с). Счётчики (dropped,
        // total) к этой точке уже итоговые, поэтому сортировка трогает только порядок.
        let chronological = Self.chronologicalSpliceOrder(order, actType: actType)
        if chronological.map(\.id) != order.map(\.id) {
            Self.logger.notice("validate \(actType.rawValue, privacy: .public): склейка упорядочена хронологически: порядок модели \(Self.idList(order), privacy: .public) → \(Self.idList(chronological), privacy: .public)")
        }
        order = chronological

        let segments = order.map { TimeSegment(start: $0.range.start, end: $0.range.end) }
        let tagline = sanitizeTagline(selection.tagline, conceptTagline: conceptTagline,
                                      taken: takenTaglines)
        return (segments, tagline, dropped, total / budget)
    }

    /// Хронологический порядок склейки сегментов акта (правило 8): сортировка по старту сцены,
    /// детерминистический тай-брейк по концу, затем по id. Акт 4 теряет только предфинальный
    /// материал: последний элемент — финал, закреплённый правилом 6, — остаётся последним даже
    /// когда его старт раньше других (иначе `applyTopUp` и рендер теряют опору «финал замыкает акт»).
    /// Массив на входе — уже после дедупа, сноса перелёта и докидки: ни один id не добавляется
    /// и не выбрасывается, поэтому `dropped` и `filledPercent` вызывающего кода не меняются.
    static func chronologicalSpliceOrder(_ scenes: [SceneCandidate],
                                          actType: LongformActType) -> [SceneCandidate] {
        guard scenes.count > 1 else { return scenes }
        let body: ArraySlice<SceneCandidate>
        let finale: [SceneCandidate]
        if actType == .catharsis {
            body = scenes.dropLast()
            finale = [scenes[scenes.count - 1]]
        } else {
            body = scenes[...]
            finale = []
        }
        return body.sorted(by: isEarlierSplice) + finale
    }

    /// Детерминизм склейки: равные старты разбирают концы, равные концы — id (одинаковый range
    /// всё равно не переживает дедуп правила 3, так что третья ветка — страховка порядка, а не
    /// живая ветка).
    private static func isEarlierSplice(_ left: SceneCandidate, _ right: SceneCandidate) -> Bool {
        if left.range.start != right.range.start { return left.range.start < right.range.start }
        if left.range.end != right.range.end { return left.range.end < right.range.end }
        return left.id < right.id
    }

    /// Список id для лога: один формат на всю строку, чтобы live-прогон сверялся с `composeAct …`.
    private static func idList(_ scenes: [SceneCandidate]) -> String {
        scenes.map(\.id).map(String.init).joined(separator: ",")
    }

    /// Id кандидатов, которые остаются единственными носителями запрошенных K-флагов:
    /// переполнение их не трогает, пока в порядке есть хотя бы один незащищённый футаж.
    private static func soleCultCarrierIDs(in order: [SceneCandidate], requested: [Int]) -> Set<Int> {
        var protected: Set<Int> = []
        for flag in requested {
            let carriers = order.filter { $0.cultMomentIndexes.contains(flag - 1) }
            if carriers.count == 1 { protected.insert(carriers[0].id) }
        }
        return protected
    }

    /// Строка переполнения, которое нечем снять: числа обязательны, формат — один вызов на
    /// событие (статик, чтобы тесты проверяли строку без os_log).
    static func overfillNotice(total: Double, budget: Double, protectedIDs: [Int]) -> String {
        let percent = Int((total / budget * 100).rounded())
        let ceiling = Int((budgetFillMaximum * 100).rounded())
        let kept = protectedIDs.sorted().map(String.init).joined(separator: ",")
        return "validate: переполнение \(percent)% при потолке \(ceiling)% — единственный носитель K [\(kept)] не снят"
    }

    // MARK: - Тэглайн акта (статик, D9)

    /// Тэглайн акта — третья строка карточки; он обязан описывать СЦЕНЫ акта. Копия слогана
    /// темы (целиком, по кускам или переставленными словами) и дубль подзаголовка другого
    /// акта отвергаются с логом: nil ⇒ карточка честная без третьей строки.
    static func sanitizeTagline(_ tagline: String?, conceptTagline: String?, taken: Set<String>) -> String? {
        guard let raw = tagline?.trimmed, !raw.isEmpty else { return nil }
        let capped = String(raw.prefix(taglineMaximumCharacters))
        let words = Set(taglineWords(capped))
        guard !words.isEmpty else { return nil }

        if let concept = conceptTagline?.trimmed, !concept.isEmpty {
            let match = taglineMatch(words, Set(taglineWords(concept)))
            if match >= taglineSimilarityReject {
                logger.notice("tagline акта отвергнут «\(capped, privacy: .public)» — совпадение со слоганом темы \(Int((match * 100).rounded()), privacy: .public)% слов (порог \(Int((taglineSimilarityReject * 100).rounded()), privacy: .public)%)")
                return nil
            }
        }
        for other in taken.sorted() {
            let match = taglineMatch(words, Set(taglineWords(other)))
            if match >= taglineSimilarityReject {
                logger.notice("tagline акта отвергнут «\(capped, privacy: .public)» — дубль подзаголовка другого акта «\(other, privacy: .public)»: \(Int((match * 100).rounded()), privacy: .public)% совпадений (порог \(Int((taglineSimilarityReject * 100).rounded()), privacy: .public)%)")
                return nil
            }
        }
        return capped
    }

    /// Нормализация слов — как TranscriptMomentSearchService.normalize: буквы/цифры остаются,
    /// всё остальное схлопывается в один пробел (дублирование сознательное: тот метод приватный
    /// и чужого пакета).
    private static func taglineWords(_ text: String) -> [String] {
        var result = ""
        for char in text.lowercased() {
            result.append(char.isLetter || char.isNumber ? char : " ")
        }
        return result.split(separator: " ").map(String.init)
    }

    /// Мера копирования: Jaccard ловит цельную копию и перестановку, а включение-подобие
    /// (пересечение по меньшему множеству) — кусок длинного слогана: 4 слова из 9 дают
    /// Jaccard 0.44 и проходили мимо гейта.
    private static func taglineMatch(_ left: Set<String>, _ right: Set<String>) -> Double {
        max(taglineSimilarity(left, right), taglineContainment(left, right))
    }

    private static func taglineSimilarity(_ left: Set<String>, _ right: Set<String>) -> Double {
        let union = left.union(right)
        guard !union.isEmpty else { return 1.0 }
        return Double(left.intersection(right).count) / Double(union.count)
    }

    private static func taglineContainment(_ left: Set<String>, _ right: Set<String>) -> Double {
        let smaller = min(left.count, right.count)
        guard smaller > 0 else { return 0 }
        return Double(left.intersection(right).count) / Double(smaller)
    }

    // MARK: - Парсер выбора (статик)

    /// Фенсы; объект `{"reasoning":…,"scenes":[…],"cultMoments":[…],"tagline":…}` или
    /// вложенный `{"selection":{…}}`; id — Int/Double/строка; пустые/отсутствующие
    /// scenes → nil; tagline обрезается до 60 символов (лимит промпта).
    static func parseSelection(from jsonText: String) -> ActCompositionSelection? {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            clean = lines
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let startObj = clean.range(of: "{"),
              let endObj = clean.range(of: "}", options: .backwards),
              startObj.lowerBound <= endObj.lowerBound,
              let data = String(clean[startObj.lowerBound..<endObj.upperBound]).data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawSelection.self, from: data)
        else { return nil }

        let scenes = (raw.selection?.scenes ?? raw.scenes ?? []).compactMap(\.?.value)
        guard !scenes.isEmpty else { return nil }
        let cultMoments = (raw.selection?.cultMoments ?? raw.cultMoments ?? []).compactMap(\.?.value)
        let rawTagline = raw.selection?.tagline ?? raw.tagline
        let tagline = rawTagline.map { $0.trimmed }.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
        return ActCompositionSelection(
            orderedSceneIDs: Array(scenes),
            cultMomentIDs: Array(cultMoments),
            tagline: tagline
        )
    }

    // MARK: - Промпты (статики)

    /// Промпт акта. `hasCultMoments` (= !actCultMoments.isEmpty у вызывающего кода) обязан
    /// соответствовать меню: пустой список с обещанным полем "cultMoments" заставлял модель
    /// выдумывать K-флаги (12 строк «культ-флаг K… вне массива моментов» за 3 прогона).
    /// Пустой `actBeat` (договор с пакетом C: до монтажа dramaticBeat = "") — строки
    /// «ЗАДАЧА АКТА» в промпте не бывает вовсе; порядок задают тип акта, бюджет и окно.
    static func composeActSystemPrompt(actType: LongformActType, actTitle: String, actBeat: String,
                                       movieTitle: String, concept: ThematicConcept,
                                       budget: Double, menuText: String, windowContext: String,
                                       hasCultMoments: Bool = true) -> String {
        let budgetInt = Int(budget.rounded())
        let minimumInt = Int((budget * budgetFillMinimum).rounded())
        let maximumInt = Int((budget * budgetFillMaximum).rounded())
        let percentMinimum = Int((budgetFillMinimum * 100).rounded())
        let percentMaximum = Int((budgetFillMaximum * 100).rounded())
        let cultRule = hasCultMoments
            ? "Включай культовые сцены (КУЛЬТ), если не ломают ритм."
            : "Культ-моментов, подтверждённых транскриптом, в этом окне нет — верни \"cultMoments\": []"
        let cultField = hasCultMoments ? "\"cultMoments\": [1]" : "\"cultMoments\": []"
        // Порядок id в склейке не задаёт (акт монтируется по хронометражу), но влияет на две
        // механические вещи: какая сцена переживёт дедуп пересечений и что отпадёт при
        // переполнении бюджета. Финал-сцена pin'ится только в Акте IV (там её держит validate).
        let orderRule = "Выбери 2–5 сцен. Склейка акта идёт по хронометражу фильма, поэтому решай "
            + "какие сцены, а не их порядок; порядок id влияет только на то, какая сцена переживёт "
            + "дедупликацию пересечений и что отпадёт при переполнении бюджета."
            + (actType == .catharsis
                ? " Последним id поставь сцену-финал: она замыкает эссе и обязана завершать мысль."
                : "")

        var lines: [String] = [
            "Ты — монтажёр-режиссёр видео-эссе. Собери АКТ \(romanNumeral(for: actType)) «\(actTitle)» "
                + "эссе «\(concept.word)» по фильму «\(movieTitle)».",
            "ТЕМА: слоган «\(concept.tagline)» / философский тезис: \(concept.philosophicalPremise)"
        ]
        if !actBeat.trimmed.isEmpty {
            lines.append("ЗАДАЧА АКТА (dramaticBeat): \(actBeat)")
        }
        lines.append(contentsOf: [
            "ТЭГЛАЙН АКТА: tagline ≤ 60 символов, обязан описывать СЦЕНЫ этого акта; "
                + "ЗАПРЕЩЕНО повторять слоган темы «\(concept.tagline)» целиком, по кускам или "
                + "переставленными словами; ЗАПРЕЩЕНО повторять подзаголовок другого акта.",
            "БЮДЖЕТ АКТА: ≈\(budgetInt)с; выбранные сцены в сумме ДОЛЖНЫ дать "
                + "\(percentMinimum)–\(percentMaximum)% бюджета (\(minimumInt)–\(maximumInt)с).",
            menuText,
            "",
            "КОНТЕКСТ ОКНА АКТА (срез диалогов, только для понимания, не для выбора):",
            windowContext,
            "",
            orderRule,
            "\(cultRule) Не выдумывай id, таймкоды, имена и события вне списков. "
                + "Сначала в \"reasoning\" коротко обоснуй выбор (2-3 предложения).",
            "ФОРМАТ — СТРОГО валидный JSON без markdown:",
            "{\"reasoning\": \"...\", \"scenes\": [2, 1, 5], \(cultField), "
                + "\"tagline\": \"подзаголовок акта ≤ 60 символов\"}"
        ])
        return lines.joined(separator: "\n")
    }

    static func composeActUserPrompt(actType: LongformActType) -> String {
        """
        Собери АКТ \(romanNumeral(for: actType)) и верни СТРОГО валидный JSON-объект \
        с полями "reasoning", "scenes", "cultMoments", "tagline".
        """
    }

    private static func romanNumeral(for actType: LongformActType) -> String {
        let numerals = ["I", "II", "III", "IV"]
        let index = LongformActType.allCases.firstIndex(of: actType) ?? 0
        return numerals[min(index, numerals.count - 1)]
    }

    // MARK: - LLM

    /// Один LLM-вызов на акт. nil → вызывающий код уходит на эвристику акта (тихий фолбэк).
    func composeAct(actType: LongformActType, actTitle: String, actBeat: String, movieTitle: String,
                    concept: ThematicConcept, menuText: String, windowContext: String,
                    budget: Double, llm: ModelContainer?, hasCultMoments: Bool = true) async -> ActCompositionSelection? {
        guard let llm else { return nil }
        let menu = menuText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !menu.isEmpty else { return nil }

        return await withTaskGroup(of: ActCompositionSelection?.self) { group in
            group.addTask {
                await self.generate(actType: actType, actTitle: actTitle, actBeat: actBeat,
                                    movieTitle: movieTitle, concept: concept, menuText: menu,
                                    windowContext: windowContext, budget: budget, llm: llm,
                                    hasCultMoments: hasCultMoments)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? nil
        }
    }

    private func generate(actType: LongformActType, actTitle: String, actBeat: String,
                          movieTitle: String, concept: ThematicConcept, menuText: String,
                          windowContext: String, budget: Double,
                          llm: ModelContainer, hasCultMoments: Bool = true) async -> ActCompositionSelection? {
        // Thinking OFF: в maxKVSize 8192 нет места под thinking поверх ~5k префилла;
        // обязательное поле "reasoning" даёт модели явное рассуждение «в полосе».
        let params = GenerateParameters(
            maxTokens: 700,
            temperature: 0.35,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05)

        let instructions = Self.composeActSystemPrompt(
            actType: actType, actTitle: actTitle, actBeat: actBeat, movieTitle: movieTitle,
            concept: concept, budget: budget, menuText: menuText, windowContext: windowContext,
            hasCultMoments: hasCultMoments)
        let userPrompt = Self.composeActUserPrompt(actType: actType)

        for attempt in 1...Self.maxAttempts {
            let prompt = attempt == 1 ? userPrompt : userPrompt + Self.invalidJSONRetrySuffix
            let session = ChatSession(
                llm,
                instructions: instructions,
                generateParameters: params,
                additionalContext: ["enable_thinking": false])

            var raw = ""
            do {
                for try await token in session.streamResponse(to: prompt) {
                    raw += token
                }
            } catch {
                Self.logger.warning("composeAct stream FAILED: \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
                return nil
            }
            Self.logger.notice("composeAct \(actType.rawValue, privacy: .public): output (attempt \(attempt, privacy: .public), \(raw.count, privacy: .public) chars)")

            if let selection = Self.parseSelection(from: raw) {
                Self.logger.notice("composeAct \(actType.rawValue, privacy: .public): сцены \(selection.orderedSceneIDs.map(String.init).joined(separator: ","), privacy: .public)")
                return selection
            }
        }
        Self.logger.notice("composeAct \(actType.rawValue, privacy: .public): все \(Self.maxAttempts, privacy: .public) попытки дали невалидный JSON — фолбэк на эвристику акта")
        return nil
    }
}

// MARK: - Толерантный разбор id

extension EssayActCompositionService {
    /// Снисходительный разбор целого из ответа LLM: Int, Double (2.0 → 2) или строка
    /// ("3", "3%"); нечисловое отбрасывается nil-ом и отфильтровывается парсером.
    fileprivate struct LenientInt: Decodable {
        let value: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let int = try? container.decode(Int.self) { value = int; return }
            if let double = try? container.decode(Double.self), double.isFinite {
                value = Int(double.rounded(.down))
                return
            }
            if let string = try? container.decode(String.self) {
                let cleaned = string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .replacingOccurrences(of: ",", with: ".")
                if let double = Double(cleaned), double.isFinite {
                    value = Int(double.rounded(.down))
                    return
                }
            }
            value = nil
        }
    }

    fileprivate struct RawSelection: Decodable {
        struct InnerSelection: Decodable {
            let scenes: [LenientInt?]?
            let cultMoments: [LenientInt?]?
            let tagline: String?
        }
        let scenes: [LenientInt?]?
        let cultMoments: [LenientInt?]?
        let tagline: String?
        let selection: InnerSelection?
    }
}
