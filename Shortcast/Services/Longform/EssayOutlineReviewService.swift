import Foundation
import MLXLMCommon
import OSLog

/// Ревью целостности смонтированного эссе: сериализация аутлайна с глобальными S/R-id →
/// один LLM-вызов (rating 0-10 + ≤5 механических правок) → жёсткое применение правок
/// (drop/reorder/swap, §3). Промпты, сериализатор, парсер и апликатор — чистые статики;
/// review только гоняет таймаут-гонку (паттерн CultMomentProposalService).
struct EssayOutlineReviewService: Sendable {

    static let requestTimeoutSeconds: TimeInterval = 150
    static let acceptThreshold = 7.0          // rating < 7 → пробуем применить правки
    static let maxReservePerAct = 5
    static let maxFixesPerRound = 5
    /// D16: симметрия с swap — drop обязан оставлять акт в 80–110% бюджета, а эссе не
    /// сжимать ниже 85% исходного (в прогоне «Идентичность» критик съел 29% монтажа).
    static let actBudgetFloor = 0.80
    static let actBudgetCeiling = 1.10
    static let essayFloor = 0.85

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayOutlineReview")
    private static let maxAttempts = 3
    private static let invalidJSONRetrySuffix =
        "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-объектом без markdown, без пояснений и без текста до или после объекта."
    private static let canonicalEssayTarget: Double = 780.0
    private static let scenePreviewChars = 160
    private static let reservePreviewChars = 60

    // MARK: - Сериализация аутлайна (статик)

    /// Аутлайн для ревью-LLM: каждая сцена получает глобальный S{n}, резервные кандидаты
    /// (report.reserveByAct, топ-5 по скору) — глобальный R{m}; терминальные безмолвные
    /// клипы помечаются суффиксом. EssayOutlineModel хранит соответствия id → место в арке
    /// (в памяти, не персистится) — на них опирается applyFixes.
    static func buildOutline(arc: LongformNarrativeArc, report: EssayCompositionReport,
                             transcript: Transcript) -> EssayOutlineModel {
        let useHours = max(arc.segments.map(\.end).max() ?? 0.0,
                           report.reserveByAct.flatMap { $0 }.map { $0.range.end }.max() ?? 0.0) >= 3_600.0

        var lines: [String] = [
            "ЭССЕ «\(arc.concept.word)» по фильму «\(arc.movieTitle)» — общая длительность \(durationStamp(arc.totalDuration))."
        ]
        var scenes: [EssayOutlineModel.SceneRef] = []
        var sceneCounter = 1

        for (actIndex, act) in arc.acts.enumerated() {
            var actLine = "АКТ \(romanNumeral(actIndex)) «\(act.title)»"
            if let tagline = act.tagline?.trimmed, !tagline.isEmpty {
                actLine += " — \(tagline)"
            }
            lines.append(actLine)

            for (segmentIndex, segment) in act.segments.enumerated() {
                let id = "S\(sceneCounter)"
                sceneCounter += 1
                let isTerminal = report.terminalClips.contains {
                    abs($0.start - segment.start) < 0.01 && abs($0.end - segment.end) < 0.01
                }
                scenes.append(EssayOutlineModel.SceneRef(
                    id: id, actIndex: actIndex, segmentIndex: segmentIndex, isTerminalClip: isTerminal))

                var line = "  \(id) [\(timestamp(segment.start, useHours: useHours))-\(timestamp(segment.end, useHours: useHours))] "
                    + "(\(Int(segment.duration.rounded()))с)"
                if isTerminal {
                    line += " БЕЗМОЛВНЫЙ КУЛЬТОВЫЙ ФИНАЛ"
                } else {
                    let preview = firstSentencePreview(
                        transcript.slice(start: segment.start, end: segment.end),
                        cap: scenePreviewChars)
                    line += preview.isEmpty ? " (без диалогов)" : " \(preview)"
                    for (momentIndex, moment) in arc.cultMoments.enumerated() {
                        guard let matched = moment.matchedRange,
                              min(matched.end, segment.end) > max(matched.start, segment.start)
                        else { continue }
                        let fragment = moment.quoteFragments.first?.trimmed ?? ""
                        line += fragment.isEmpty
                            ? " КУЛЬТ K\(momentIndex + 1)"
                            : " КУЛЬТ K\(momentIndex + 1) «\(fragment)»"
                    }
                }
                lines.append(line)
            }
        }

        var reserve: [EssayOutlineModel.ReserveRef] = []
        var reserveCounter = 1
        var reserveLines: [String] = []
        for (actIndex, actReserve) in report.reserveByAct.enumerated()
        where actIndex < arc.acts.count && !actReserve.isEmpty {
            let top = Array(actReserve.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.id < $1.id
            }.prefix(maxReservePerAct))
            for candidate in top {
                let id = "R\(reserveCounter)"
                reserveCounter += 1
                reserve.append(EssayOutlineModel.ReserveRef(
                    id: id, actIndex: actIndex, candidate: candidate))
                let preview = candidate.preview.count > reservePreviewChars
                    ? String(candidate.preview.prefix(reservePreviewChars)) + "…"
                    : candidate.preview
                reserveLines.append(
                    "  АКТ \(romanNumeral(actIndex)): \(id) [\(timestamp(candidate.range.start, useHours: useHours))-\(timestamp(candidate.range.end, useHours: useHours))] "
                        + "(\(Int(candidate.range.duration.rounded()))с) \(preview)")
            }
        }
        if !reserveLines.isEmpty {
            lines.append("РЕЗЕРВ (сцены, не вошедшие в монтаж):")
            lines.append(contentsOf: reserveLines)
        }

        return EssayOutlineModel(text: lines.joined(separator: "\n"), scenes: scenes, reserve: reserve)
    }

    private static func firstSentencePreview(_ text: String, cap: Int) -> String {
        let flat = text.trimmed.replacingOccurrences(of: "\n", with: " ")
        guard !flat.isEmpty else { return "" }
        if let terminator = flat.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?…")) {
            let sentence = String(flat[..<terminator.upperBound]).trimmed
            if sentence.count <= cap { return sentence }
        }
        return flat.count > cap ? String(flat.prefix(cap)) + "…" : flat
    }

    private static func durationStamp(_ seconds: Double) -> String {
        timestamp(seconds, useHours: seconds >= 3_600.0)
    }

    private static func timestamp(_ seconds: Double, useHours: Bool) -> String {
        let t = Int(seconds.rounded())
        if useHours {
            return String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
        }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    private static func romanNumeral(_ actIndex: Int) -> String {
        ["I", "II", "III", "IV"][min(max(actIndex, 0), 3)]
    }

    // MARK: - Парсер ревью (статик)

    /// Фенсы; объект `{"reasoning","rating","fixes"}`; rating — толерантное число,
    /// клэмп 0-10 (отсутствует/невалиден → весь ответ nil); правки — только форм
    /// drop/reorder/swap, неизвестные action пропускаются; act из ответа LLM — 1-based
    /// (АКТ II → 2), нормализуется в 0-based индекс арки.
    static func parseReview(from jsonText: String) -> OutlineReviewResult? {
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
              let raw = try? JSONDecoder().decode(RawReview.self, from: data)
        else { return nil }

        guard let ratingValue = raw.rating?.value, ratingValue.isFinite else { return nil }
        let rating = min(max(ratingValue, 0.0), 10.0)
        let fixes = (raw.fixes ?? []).compactMap { rawFix -> OutlineFix? in
            guard let rawFix else { return nil }
            guard let actionName = rawFix.action?.trimmed.lowercased(),
                  let action = OutlineFix.Action(rawValue: actionName)
            else { return nil }
            let actIndex: Int? = (rawFix.act?.value ?? rawFix.actIndex?.value)
                .flatMap { Int($0 - 1) }
            let orderedIDs = (rawFix.scenes ?? rawFix.orderedSceneIDs ?? [])
                .compactMap { $0?.trimmed.uppercased() }
                .filter { !$0.isEmpty }
            return OutlineFix(
                action: action,
                sceneID: (rawFix.scene ?? rawFix.sceneID)?.trimmed.uppercased(),
                actIndex: action == .reorder ? actIndex : nil,
                orderedSceneIDs: action == .reorder ? orderedIDs : nil,
                candidateID: (rawFix.candidate ?? rawFix.candidateID)?.trimmed.uppercased())
        }
        return OutlineReviewResult(
            rating: rating,
            reasoning: raw.reasoning?.trimmed ?? "",
            fixes: fixes)
    }

    // MARK: - Применение правок (статик, §3)

    /// Правки применяются против ИСХОДНОЙ нумерации аутлайна — LLM видел ровно её.
    /// Каждый S-id резолвится через outline.scenes в исходные координаты арки; мутации
    /// отслеживаются слотами с оригинальным индексом (сцена, внесённая свапом, индекса
    /// не имеет и последующими правками не адресуется). Отклонённые правки логируются
    /// и пропускаются; применено 0 → nil (перерендер не нужен). `actBudgets` — фактические
    /// бюджеты композиции (report.actBudgets с терминальным резервом акта 4); по умолчанию —
    /// канонические 780×ratio, что сохраняет совместимость с 3-аргументным вызовом из wiring.
    /// D16: обе правки, меняющие хронометраж, сверяются с одним и тем же коридором — swap не должен
    /// быть единственной защищённой операцией (drop в прогоне «Идентичность» съел 29% эссе).
    /// `transcript` — трассa перепроверки текстов: биты и интро подтверждены по монтажу ДО ревью,
    /// а `textsGrounded` заставляет перерендер пропустить стадию заземления. Без него (легаси-вызовы)
    /// тексты остаются как есть.
    static func applyFixes(_ fixes: [OutlineFix], to arc: LongformNarrativeArc,
                           outline: EssayOutlineModel, actBudgets: [Double]? = nil,
                           transcript: Transcript? = nil) -> LongformNarrativeArc? {
        guard !fixes.isEmpty else { return nil }
        let budgets = actBudgets ?? [LongformActType.hook, .downfall, .struggle, .catharsis]
            .map { canonicalEssayTarget * $0.targetDurationRatio }

        // Слот сцены акта: оригинальный индекс (nil у внесённых свапом), сегмент,
        // терминальность (свойство сегмента — флаги едут через все мутации).
        var slots: [[Slot]] = arc.acts.enumerated().map { actIndex, act in
            act.segments.enumerated().map { segmentIndex, segment in
                Slot(
                    originalIndex: segmentIndex,
                    segment: segment,
                    isTerminal: outline.scenes.contains {
                        $0.actIndex == actIndex && $0.segmentIndex == segmentIndex && $0.isTerminalClip
                    })
            }
        }

        // Прямая карта исходных S-id → (акт, исходный индекс сегмента)
        var outlineRefs: [String: (actIndex: Int, segmentIndex: Int)] = [:]
        for ref in outline.scenes { outlineRefs[ref.id] = (ref.actIndex, ref.segmentIndex) }

        var applied = 0
        var usedReserveIDs = Set<String>()
        // Пол эссе считается от ИСХОДНОГО хронометража и обновляется каждой применённой
        // правкой, меняющей хронометраж (drop — минус, swap — дельта резерва)
        let originalEssayDuration = arc.totalDuration
        var essayDuration = originalEssayDuration

        for fix in fixes {
            if applied >= maxFixesPerRound { break }

            switch fix.action {
            case .drop:
                guard let sceneID = fix.sceneID, !sceneID.isEmpty,
                      let ref = outlineRefs[sceneID],
                      ref.actIndex < slots.count
                else {
                    loggerReject(fix, "id сцены не найден")
                    continue
                }
                guard let slotIndex = slots[ref.actIndex].firstIndex(where: { $0.originalIndex == ref.segmentIndex }) else {
                    loggerReject(fix, "сцена уже удалена или заменена")
                    continue
                }
                // Безмолвный культ-финал принципиален для продукта: терминальные клипы
                // не дропаются — правка пропускается как неприменимая.
                guard !slots[ref.actIndex][slotIndex].isTerminal else {
                    loggerReject(fix, "безмолвный терминальный клип не дропается")
                    continue
                }
                guard slots[ref.actIndex].count > 1 else {
                    loggerReject(fix, "акт не может остаться без сцен")
                    continue
                }
                guard ref.actIndex < budgets.count else {
                    loggerReject(fix, "бюджет акта не задан")
                    continue
                }
                // D16: акт не имеет права оставаться без сцен ИЛИ голодать — терминальные
                // клипы в сравнение не входят (бюджет акта 4 уже урезан под них, паритет swap)
                let droppedDuration = slots[ref.actIndex][slotIndex].segment.duration
                let actTotal = slots[ref.actIndex]
                    .filter { !$0.isTerminal }
                    .reduce(0.0) { $0 + $1.segment.duration }
                let newActTotal = actTotal - droppedDuration
                let newEssayTotal = essayDuration - droppedDuration
                let actPercent = budgets[ref.actIndex] > 0
                    ? newActTotal / budgets[ref.actIndex] * 100.0 : 0.0
                let essayPercent = originalEssayDuration > 0
                    ? newEssayTotal / originalEssayDuration * 100.0 : 0.0
                guard newActTotal >= budgets[ref.actIndex] * actBudgetFloor,
                      newEssayTotal >= originalEssayDuration * essayFloor else {
                    loggerReject(fix, "drop выводит акт ниже 80% бюджета или эссе ниже 85% — акт \(romanNumeral(ref.actIndex)): \(Int(actPercent.rounded()))%, эссе: \(Int(essayPercent.rounded()))%")
                    continue
                }
                slots[ref.actIndex].remove(at: slotIndex)
                essayDuration = newEssayTotal
                applied += 1

            case .reorder:
                guard let actIndex = fix.actIndex, slots.indices.contains(actIndex),
                      let orderedIDs = fix.orderedSceneIDs, !orderedIDs.isEmpty
                else {
                    loggerReject(fix, "акт или список id не заданы")
                    continue
                }
                // id резолвятся по исходному аутлайну и обязаны принадлежать одному акту
                let resolved = orderedIDs.compactMap { outlineRefs[$0] }
                let remainingIDs = Set(slots[actIndex].compactMap(\.originalIndex))
                guard resolved.count == orderedIDs.count,
                      resolved.allSatisfy({ $0.actIndex == actIndex }),
                      Set(resolved.map(\.segmentIndex)) == remainingIDs,
                      resolved.count == slots[actIndex].count
                else {
                    loggerReject(fix, "список не является точной перестановкой оставшихся сцен акта")
                    continue
                }
                let current = slots[actIndex]
                var reordered: [Slot] = []
                for ref in resolved {
                    guard let slot = current.first(where: { $0.originalIndex == ref.segmentIndex }) else { break }
                    reordered.append(slot)
                }
                guard reordered.count == resolved.count else {
                    loggerReject(fix, "сцены акта не найдены среди оставшихся")
                    continue
                }
                slots[actIndex] = reordered
                // Безмолвные финалы — строго последними (стабильное разбиение)
                if slots[actIndex].contains(where: \.isTerminal) {
                    let ordered = slots[actIndex]
                    slots[actIndex] = ordered.filter { !$0.isTerminal } + ordered.filter { $0.isTerminal }
                }
                applied += 1

            case .swap:
                guard let outID = fix.sceneID, !outID.isEmpty,
                      let outRef = outlineRefs[outID],
                      outRef.actIndex < slots.count,
                      let inID = fix.candidateID, !inID.isEmpty,
                      let reserveRef = outline.reserve.first(where: { $0.id == inID }),
                      reserveRef.actIndex == outRef.actIndex,
                      !usedReserveIDs.contains(inID)
                else {
                    loggerReject(fix, "сцена/кандидат не найдены или из разных актов")
                    continue
                }
                let actIndex = outRef.actIndex
                guard let slotIndex = slots[actIndex].firstIndex(where: { $0.originalIndex == outRef.segmentIndex }) else {
                    loggerReject(fix, "сцена уже удалена или заменена")
                    continue
                }
                // Как и в drop: безмолвный культ-финал не меняется на резерв — иначе
                // перерендер озвучит финальный кадр и потеряет терминальный клип.
                guard !slots[actIndex][slotIndex].isTerminal else {
                    loggerReject(fix, "безмолвный терминальный клип не свапается")
                    continue
                }
                let newSegment = reserveRef.candidate.range
                let oldSegment = slots[actIndex][slotIndex].segment
                let hasOverlap = slots[actIndex].enumerated().contains { index, slot in
                    index != slotIndex
                        && max(slot.segment.start - EssayActCompositionService.overlapBufferSeconds, newSegment.start)
                            < min(slot.segment.end + EssayActCompositionService.overlapBufferSeconds, newSegment.end)
                }
                guard !hasOverlap else {
                    loggerReject(fix, "кандидат пересекается со сценами акта")
                    continue
                }
                // Сцены сверяются с бюджетом сцен: бюджеты акта 4 уже урезаны под
                // безмолвные терминальные клипы (EssayDirectorService.composeArc), поэтому
                // терминальные слоты в newTotal не входят — иначе сцены акта 4, заполняющие
                // ≥85% урезанного бюджета, почти всегда дают тотал >110% и свапы финального
                // акта отвергаются впустую.
                let newTotal = slots[actIndex]
                    .filter { !$0.isTerminal }
                    .reduce(0.0) { $0 + $1.segment.duration }
                    - oldSegment.duration
                    + newSegment.duration
                guard actIndex < budgets.count,
                      newTotal >= budgets[actIndex] * actBudgetFloor,
                      newTotal <= budgets[actIndex] * actBudgetCeiling
                else {
                    loggerReject(fix, "бюджет акта выходит за 80–110%")
                    continue
                }
                slots[actIndex][slotIndex] = Slot(
                    originalIndex: nil, segment: newSegment, isTerminal: false)
                usedReserveIDs.insert(inID)
                essayDuration += newSegment.duration - oldSegment.duration
                applied += 1
            }
        }

        guard applied > 0 else { return nil }
        Self.logger.notice("applyFixes: применено \(applied, privacy: .public) из \(fixes.count, privacy: .public) правок")
        var acts = arc.acts
        for actIndex in acts.indices {
            guard actIndex < slots.count else { continue }
            acts[actIndex].segments = slots[actIndex].map(\.segment)
        }
        var rebuilt = LongformNarrativeArc(
            id: arc.id,
            movieTitle: arc.movieTitle,
            concept: arc.concept,
            acts: acts,
            summary: arc.summary,
            mood: arc.mood,
            cultMoments: arc.cultMoments,
            // Терминальные клипы не дропаются и не свапаются, поэтому безмолвные интервалы
            // и заземлённые тексты переживают правки без изменений — потеряв их, перерендер
            // снова сжёг бы субтитры поверх финального кадра и переписал тексты актов.
            introQuote: arc.introQuote,
            wordlessSpans: arc.wordlessSpans,
            textsGrounded: arc.textsGrounded)
        // Цитата и биты были подтверждены по монтажу ДО ревью, а textsGrounded заставляет
        // перерендер пропустить стадию заземления — перепроверяем по новым сегментам здесь.
        // Без транскрипта (легаси-вызовы) механическая перепроверка невозможна.
        if let transcript {
            rebuilt = EssayTextGroundingService.recheckTexts(afterMutation: rebuilt, transcript: transcript)
        }
        return rebuilt
    }

    /// Слот сцены акта для applyFixes: исходный индекс сегмента (nil у внесённых свапом —
    /// такие сцены последующими правки по исходным id уже не адресуются), сам сегмент
    /// и терминальность (свойство сегмента, а не индекса).
    fileprivate struct Slot {
        var originalIndex: Int?
        var segment: TimeSegment
        var isTerminal: Bool
    }

    private static func loggerReject(_ fix: OutlineFix, _ reason: String) {
        Self.logger.notice("applyFixes: правка \(fix.action.rawValue, privacy: .public) отклонена — \(reason, privacy: .public)")
    }

    // MARK: - Промпты (статики)

    static func reviewSystemPrompt(concept: ThematicConcept) -> String {
        """
        Ты — строгий редактор видео-эссе Shortcast Cinema. Тебе дают аутлайн смонтированного \
        эссе на тему «\(concept.word)» (слоган «\(concept.tagline)» / философский тезис: \(concept.philosophicalPremise)).
        Оцени целостность эссе по критериям:
        1. Одна сквозная тема: каждая сцена работает на тему «\(concept.word)», чужеродных вставок нет.
        2. Топовые культовые моменты (помечены КУЛЬТ) на месте и не потеряны в монтаже.
        3. Компоновка и ритм: порядок сцен развивает мысль, нет повторов и провисаний.
        4. Сила финала: последний аккорд эссе завершает мысль, а не обрывается.
        Оцени rating от 0 до 10. Если оценка 6 или ниже — предложи ТОЛЬКО механически применимые \
        правки, строго в этих формах:
        - {"action": "drop", "scene": "S12"} — убрать сцену из монтажа;
        - {"action": "reorder", "act": 2, "scenes": ["S7", "S5", "S9"]} — новый порядок сцен акта \
        (полный список всех id этого акта; act — номер акта от 1 до 4);
        - {"action": "swap", "scene": "S11", "candidate": "R3"} — заменить сцену резервным кандидатом из РЕЗЕРВА.
        Не выдумывай id сцен и кандидатов: используй ТОЛЬКО id из аутлайна. Не более 5 правок. \
        Сцену с пометкой «БЕЗМОЛВНЫЙ КУЛЬТОВЫЙ ФИНАЛ» не убирай и не заменяй — она не дропается и не свапается. \
        Если оценка 7 или выше — верни пустой массив fixes.
        ФОРМАТ — СТРОГО валидный JSON без markdown:
        {"reasoning": "...", "rating": 8, "fixes": [...]}
        """
    }

    static func reviewUserPrompt(outlineText: String) -> String {
        """
        Аутлайн смонтированного эссе:

        \(outlineText)

        Оцени целостность эссе и верни СТРОГО валидный JSON-объект с полями "reasoning", "rating", "fixes".
        """
    }

    // MARK: - LLM

    /// Ревью одним вызовом; nil → ревью нет, эссе остаётся как есть (тихий фолбэк).
    func review(outlineText: String, concept: ThematicConcept,
                llm: ModelContainer?) async -> OutlineReviewResult? {
        guard let llm else { return nil }
        let text = outlineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        return await withTaskGroup(of: OutlineReviewResult?.self) { group in
            group.addTask {
                await self.generate(outlineText: text, concept: concept, llm: llm)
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

    private func generate(outlineText: String, concept: ThematicConcept,
                          llm: ModelContainer) async -> OutlineReviewResult? {
        // Thinking OFF: обязательное поле "reasoning" — рассуждение «в полосе» вместо thinking-токенов.
        let params = GenerateParameters(
            maxTokens: 900,
            temperature: 0.3,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05)

        let instructions = Self.reviewSystemPrompt(concept: concept)
        let userPrompt = Self.reviewUserPrompt(outlineText: outlineText)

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
                Self.logger.warning("review stream FAILED: \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
                return nil
            }
            Self.logger.notice("review output (attempt \(attempt, privacy: .public), \(raw.count, privacy: .public) chars)")

            if let review = Self.parseReview(from: raw) {
                Self.logger.notice("review: rating \(review.rating, privacy: .public), правок предложено \(review.fixes.count, privacy: .public)")
                return review
            }
        }
        Self.logger.notice("review: все \(Self.maxAttempts, privacy: .public) попытки дали невалидный JSON — эссе остаётся без правок")
        return nil
    }
}

// MARK: - Толерантный разбор ответа

extension EssayOutlineReviewService {
    fileprivate struct LenientNumber: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let double = try? container.decode(Double.self) { value = double; return }
            if let int = try? container.decode(Int.self) { value = Double(int); return }
            if let string = try? container.decode(String.self) {
                let cleaned = string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .replacingOccurrences(of: ",", with: ".")
                if let double = Double(cleaned), double.isFinite { value = double; return }
            }
            value = nil
        }
    }

    fileprivate struct RawReview: Decodable {
        struct RawFix: Decodable {
            let action: String?
            let scene: String?
            let sceneID: String?
            let act: LenientNumber?
            let actIndex: LenientNumber?
            let scenes: [String?]?
            let orderedSceneIDs: [String?]?
            let candidate: String?
            let candidateID: String?
        }
        let reasoning: String?
        let rating: LenientNumber?
        let fixes: [RawFix?]?
    }
}
