import Foundation

/// Протокол режиссера сквозной 4-актной драматургической арки для длинного ролика
protocol LongformNarrativeDirecting: Sendable {
    /// Строит 4-актную арку сцен из полного транскрипта фильма с целевой длительностью (8-15 мин / 480-900с)
    /// - Parameter llmActs: адаптивные LLM-названия актов; при nil или невалидных данных используются шаблонные дескрипторы
    /// - Parameter cultMoments: подтверждённые нечётким поиском культовые моменты; дают буст отбору сцен
    func buildArc(
        from transcript: Transcript,
        concept: ThematicConcept,
        movieTitle: String,
        targetDuration: Double,
        llmActs: [LongformActDescriptor]?,
        cultMoments: [CultMoment]
    ) async throws -> LongformNarrativeArc
}
