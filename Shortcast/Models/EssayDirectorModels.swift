import Foundation

/// Драматургический бит фильма из бит-карты локальной LLM (доля фильма в %)
struct FilmBeat: Codable, Equatable, Sendable {
    var name: String
    var positionPercentStart: Double   // 0...100
    var positionPercentEnd: Double     // 0...100
    var oneLine: String
}

/// Кэш бит-карты на FilmProject; привязана к теме эссе
struct FilmBeatMap: Codable, Equatable, Sendable {
    var conceptWord: String
    var movieTitle: String
    var beats: [FilmBeat]
}

/// Кандидат-сцена меню композиции акта (механически сгенерирован, id — только для выбора LLM)
struct SceneCandidate: Equatable, Sendable {
    var id: Int                  // 1...N внутри акта
    var range: TimeSegment
    var duration: Double
    var wordsPerSecond: Double
    /// Доля хронометража сцены, покрытая речью (0…1). Считается в `make` — едином источнике
    /// полей кандидата, — поэтому и меню акта, и экспансия культ-моментов получают её бесплатно,
    /// а гейт `LongformNarrativeDirector.minClipSpeechCoverage` опирается на одно число.
    /// Дефолт 0.0 существует только для литералов в тестах: настоящий кандидат без покрытия
    /// неотличим от молчаливого, и это ровно тот дефект, который поле закрывает.
    var speechCoverage: Double = 0.0
    var preview: String          // ≤ 200 символов диалога
    var cultMomentIndexes: [Int] // индексы в массиве культ-моментов (K-ids)
    var score: Double            // механический скор скорера (в промпт НЕ сериализуется)
    var isCultExpansion: Bool
}

/// Разобранный выбор LLM для одного акта
struct ActCompositionSelection: Equatable, Sendable {
    var orderedSceneIDs: [Int]
    var cultMomentIDs: [Int]     // K-иды культ-моментов, которые модель хочет включить
    var tagline: String?
}

enum EssayActSource: String, Codable, Sendable { case llm, heuristic, synthetic }

/// Итог композиции одного акта (для отчёта и логов)
struct ActCompositionOutcome: Equatable, Sendable {
    var actType: LongformActType
    var segments: [TimeSegment]
    var tagline: String?
    var source: EssayActSource
    var droppedInvalidIDs: Int
    var filledPercent: Double    // totalDuration / budget, 0...∞
}

/// Полный отчёт композиции (память сессии, НЕ кодируется в FilmProject)
struct EssayCompositionReport: Equatable, Sendable {
    var actOutcomes: [ActCompositionOutcome]      // ровно 4, порядок canonical
    var actWindows: [ClosedRange<Double>]         // фактически использованные окна
    var usedBeatMap: Bool
    var actBudgets: [Double]                      // бюджета акта после резерва терминалов
    var reserveByAct: [[SceneCandidate]]          // невыбранные кандидаты (для ревью-свапов)
    var terminalClips: [TimeSegment]              // appended wordless clips (act 4 tail)
}

struct EssayCompositionResult: Sendable {
    let arc: LongformNarrativeArc
    let report: EssayCompositionReport
}

/// Ревью целостности смонтированного эссе
struct OutlineReviewResult: Equatable, Sendable {
    var rating: Double          // 0...10
    var reasoning: String
    var fixes: [OutlineFix]
}

struct OutlineFix: Equatable, Sendable {
    enum Action: String, Codable, Sendable { case drop, reorder, swap }
    var action: Action
    var sceneID: String?          // "S12" — drop / swap-out
    var actIndex: Int?            // reorder
    var orderedSceneIDs: [String]?// reorder: полная перестановка S-idов акта
    var candidateID: String?      // "R7" — swap-in
}

/// S-id → место в арке; R-id → запасной кандидат (строится сериализатором аутлайна)
struct EssayOutlineModel: Sendable, Equatable {
    struct SceneRef: Sendable, Equatable {
        let id: String; let actIndex: Int; let segmentIndex: Int; let isTerminalClip: Bool
    }
    struct ReserveRef: Sendable, Equatable {
        let id: String; let actIndex: Int; let candidate: SceneCandidate
    }
    let text: String
    let scenes: [SceneRef]
    let reserve: [ReserveRef]
}

// MARK: - Единая механика полей кандидата

extension SceneCandidate {
    /// Превью, плотность речи, доля речи и культ-индексы обязаны считаться одинаково у меню
    /// директора и у экспансии культ-моментов — единая точка правды для обоих. Покрытие
    /// считается по всему транскрипту (`TranscriptMetrics.coverage`), а не по пересекающим
    /// репликам: молчаливая часть кадра обязана оставаться в знаменателе.
    static func make(
        id: Int,
        range: TimeSegment,
        in segments: [TranscriptSegment],
        cultMoments: [CultMoment],
        score: Double,
        isCultExpansion: Bool
    ) -> SceneCandidate {
        let overlapping = segments.filter { $0.end > range.start && $0.start < range.end }
        let wordCount = overlapping.reduce(0) { total, seg in
            total + (seg.words.count > 0 ? seg.words.count : seg.text.split(whereSeparator: { $0.isWhitespace }).count)
        }
        let previewText = overlapping.map(\.text.trimmed).joined(separator: " ")
        let preview = previewText.count > 200 ? String(previewText.prefix(200)) + "…" : previewText
        let cultIndexes = cultMoments.indices.filter { index in
            guard let matched = cultMoments[index].matchedRange else { return false }
            return min(matched.end, range.end) > max(matched.start, range.start)
        }
        return SceneCandidate(
            id: id,
            range: range,
            duration: range.duration,
            wordsPerSecond: range.duration > 0 ? Double(wordCount) / range.duration : 0.0,
            speechCoverage: TranscriptMetrics.coverage(segments: segments, in: range.start ... range.end),
            preview: preview,
            cultMomentIndexes: cultIndexes,
            score: score,
            isCultExpansion: isCultExpansion
        )
    }
}
