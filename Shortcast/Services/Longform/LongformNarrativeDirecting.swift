import Foundation

/// Протокол режиссера сквозной 4-актной драматургической арки для длинного ролика
protocol LongformNarrativeDirecting: Sendable {
    /// Строит 4-актную арку сцен из полного транскрипта фильма; границы длительности
    /// (пол/потолок) клампятся в реализации — там же, где и применяются.
    /// Названия и биты актов выводятся из РЕАЛЬНО отобранных сцен: предмонтажных текстов
    /// в контракте нет, их пишет пост-монтажная стадия EssayTextGroundingService.
    /// - Parameter cultMoments: подтверждённые нечётким поиском культовые моменты; дают буст отбору сцен
    func buildArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        targetDuration: Double,
        cultMoments: [CultMoment]
    ) async throws -> LongformNarrativeArc
}
