import Foundation
import OSLog

/// Экспансия подтверждённых культ-моментов в полноценные сцены-кандидаты меню акта:
/// цитата ± 30с сидами, рост до границ сцены по правилу пауз скорера, кап 90с
/// с центром на цитате, снап границ по предложениям и довалидация завершённости
/// финальной реплики через ThoughtCompletionScorer.
///
/// F2: экспансия обязана подчиняться ТОЙ ЖЕ речевой политике, что и меню директора.
/// Раньше она строила `SceneCandidate` без какой-либо проверки покрытия и без предела
/// привязки границ, то есть молчаливые клипы входили в эссе напрямую, минуя весь
/// «резать по речи» фильтр меню.
struct EssaySceneExpander: Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssaySceneExpander")

    static let maxCultSceneDuration: Double = 90.0
    static let expansionRadiusSeconds: Double = 30.0
    /// Паритет с cultMomentBoost скорера (60 очков за полное покрытие окна моментом):
    /// культ-экспансии всплывают в топ-апе валидатора раньше обычных кандидатов
    static let cultExpansionScore: Double = 60.0
    /// Порог речи экспансии — ТОЙ ЖЕ политикой, что и гейт меню
    /// `LongformNarrativeDirector.minClipSpeechCoverage`; значение не дублируется литералом,
    /// чтобы две точки монтажа не разъехались при калибровке (пол задаёт директор, экспандер
    /// не имеет права изобретать собственный).
    static let minSceneSpeechCoverage: Double = LongformNarrativeDirector.minClipSpeechCoverage
    /// Предел привязки конца к границе предложения — тот же
    /// `LongformNarrativeDirector.maxBoundaryExtensionSeconds`, что и у цепочки директора:
    /// без него снап имел право утащить конец в тишину (именно так рождались
    /// 104.8с @14% речи), а `maxExtensionSeconds == 0` в значении по умолчанию — не «предел
    /// не задан», а «предела нет вовсе».
    static let sceneBoundaryExtensionSeconds: Double = LongformNarrativeDirector.maxBoundaryExtensionSeconds

    func cultSceneCandidates(
        for cultMoments: [CultMoment],
        in window: ClosedRange<Double>,
        segments: [TranscriptSegment],
        actType: LongformActType,
        usedRanges: [TimeSegment],
        startingID: Int
    ) -> [SceneCandidate] {
        guard !cultMoments.isEmpty, !segments.isEmpty else { return [] }

        var candidates: [SceneCandidate] = []
        var builtRanges: [TimeSegment] = []
        // F2: число снятых молчаливых сцен считается отдельно и печатается ОДНОЙ строкой
        // в конце: «акт пуст» без причины и «молчаливая культ-сцена» без числа одинаково
        // нечитаемы в логе.
        var silentDropped = 0
        // Правило пауз паритетно отбору сцен директора (~maxSceneGap)
        let maxSceneGap: Double = (actType == .hook) ? 8.0 : 10.0
        let detector = SentenceBoundaryDetector(
            headPadding: Self.headPadding(for: actType),
            tailPadding: 0.85,
            minSegmentDuration: LongformNarrativeDirector.minSceneSeconds,
            maxShortsDuration: Self.maxCultSceneDuration,
            // F2: предел привязки границы обязан быть задан — default 0 означает «расти
            // сколько влезает», и снап утаскивал конец в тишину
            maxExtensionSeconds: Self.sceneBoundaryExtensionSeconds
        )

        for moment in cultMoments {
            // Терминальные безмолвные клипы (якорь по позиции) едут хвостом акта 4
            // через terminalCandidates — там нет диалога для экспансии; без
            // matchedRange экспандировать нечего
            guard !moment.matchedByPosition, let quote = moment.matchedRange else { continue }
            // Цитата обязана пересекать окно акта
            guard min(quote.end, window.upperBound) > max(quote.start, window.lowerBound) else { continue }

            // Сид-сегменты: реплики в радиусе ±30с вокруг найденной цитаты
            let seedLower = quote.start - Self.expansionRadiusSeconds
            let seedUpper = quote.end + Self.expansionRadiusSeconds
            let seedIndices = segments.indices.filter {
                segments[$0].end > seedLower && segments[$0].start < seedUpper
            }
            guard let firstSeed = seedIndices.first, let lastSeed = seedIndices.last else { continue }

            // Рост назад/вперёд, пока пауза между соседними репликами ≤ maxSceneGap
            var lower = firstSeed
            while lower > 0, segments[lower].start - segments[lower - 1].end <= maxSceneGap {
                lower -= 1
            }
            var upper = lastSeed
            while upper + 1 < segments.count, segments[upper + 1].start - segments[upper].end <= maxSceneGap {
                upper += 1
            }

            var rangeStart = segments[lower].start
            var rangeEnd = segments[upper].end
            // Кап 90с: под-диапазон центром на середине цитаты, клэмп в границы роста
            if rangeEnd - rangeStart > Self.maxCultSceneDuration {
                let quoteMid = (quote.start + quote.end) / 2.0
                let half = Self.maxCultSceneDuration / 2.0
                rangeStart = max(rangeStart, quoteMid - half)
                rangeEnd = min(rangeEnd, quoteMid + half)
            }

            var scene = detector.refineSceneBoundary(
                range: TimeSegment(start: rangeStart, end: rangeEnd),
                maxAllowedDuration: Self.maxCultSceneDuration,
                in: segments
            )

            // Довалидация конца: финальная реплика сцены обязана быть завершённой мыслью;
            // вытягиваемся вперёд до 3 доп. сегментов (по правилу пауз) с переснапом конца,
            // затем сдаёмся — кандидат остаётся в меню как есть
            if !Self.isSceneEndComplete(scene, in: segments, actType: actType) {
                var lastIndex = Self.lastOverlappingIndex(of: scene, in: segments) ?? lastSeed
                for _ in 0..<3 {
                    guard lastIndex + 1 < segments.count else { break }
                    let next = lastIndex + 1
                    guard segments[next].start - segments[lastIndex].end <= maxSceneGap else { break }
                    lastIndex = next
                    let snappedEnd = detector.snapToSentenceEnd(
                        timestamp: segments[next].end,
                        maxAllowedDuration: Self.maxCultSceneDuration,
                        in: segments
                    )
                    scene = TimeSegment(start: scene.start, end: max(scene.end, snappedEnd))
                    if Self.isSceneEndComplete(scene, in: segments, actType: actType) { break }
                }
            }

            // Скип по занятости: диапазоны уже смонтированных сцен акта (usedRanges)
            // и ранее построенные экспансии — буфер 25с, паритет с overlapsAny директора
            guard !Self.overlapsAny(scene, in: usedRanges),
                  !Self.overlapsAny(scene, in: builtRanges) else { continue }

            let candidate = SceneCandidate.make(
                id: startingID + candidates.count,
                range: scene,
                in: segments,
                cultMoments: cultMoments,
                score: Self.cultExpansionScore,
                isCultExpansion: true
            )
            // F2: речевой гейт экспансии — тот же, что у меню: покрытие речи не ниже пола
            // директора. Молчание не имеет права «выращивать» сцену, а без этой проверки
            // молчаливый клип возвращался в эссе в обход политики «резать по речи».
            // Отклонённый кандидат НЕ съедает id: нумерация остаётся без дырок.
            guard candidate.speechCoverage >= Self.minSceneSpeechCoverage else {
                silentDropped += 1
                continue
            }
            candidates.append(candidate)
            builtRanges.append(scene)
        }
        if silentDropped > 0 {
            let floor = Int((Self.minSceneSpeechCoverage * 100).rounded())
            Self.logger.notice("экспансия культ-моментов: снято \(silentDropped, privacy: .public) молчаливых сцен с речью ниже гейта меню \(floor, privacy: .public)% — в эссе их нет")
        }
        return candidates
    }

    // MARK: - Приватные хелперы

    /// headPadding снапа границ — паритет с селектором сцен директора
    private static func headPadding(for actType: LongformActType) -> Double {
        switch actType {
        case .hook: return 3.0
        case .downfall: return 0.5
        case .struggle: return 1.2
        case .catharsis: return 1.5
        }
    }

    private static func isSceneEndComplete(
        _ range: TimeSegment,
        in segments: [TranscriptSegment],
        actType: LongformActType
    ) -> Bool {
        guard let lastText = segments.last(where: { $0.end > range.start && $0.start < range.end })?.text else {
            return true
        }
        return ThoughtCompletionScorer
            .evaluateConcludingPhrase(lastText, isFinaleAct: actType == .catharsis)
            .isCompleteThought
    }

    private static func lastOverlappingIndex(of range: TimeSegment, in segments: [TranscriptSegment]) -> Int? {
        segments.indices.last { segments[$0].end > range.start && segments[$0].start < range.end }
    }

    private static func overlapsAny(_ range: TimeSegment, in used: [TimeSegment], safetyBuffer: Double = 25.0) -> Bool {
        used.contains { existing in
            max(existing.start - safetyBuffer, range.start) < min(existing.end + safetyBuffer, range.end)
        }
    }
}
