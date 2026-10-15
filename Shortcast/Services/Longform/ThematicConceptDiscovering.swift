import Foundation

/// Протокол сервиса выявления философских лейтмотивов фильма для длинных видео (SOLID)
protocol ThematicConceptDiscovering: Sendable {
    /// Глубоко анализирует полный сценарий фильма и возвращает структурированный результат:
    /// ОДНУ главную тему, обоснование выбора от лица режиссера-ИИ и альтернативные грани
    /// Глубоко анализирует полный сценарий фильма и возвращает структурированный результат:
    /// ОДНУ главную тему, обоснование выбора от лица режиссера-ИИ и альтернативные грани
    func discoverThematicAnalysis(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String?,
        genres: [String],
        modelManager: ModelManager?
    ) async throws -> ThematicAnalysisResult

    /// Анализирует транскрипт или метаданные фильма и генерирует концепты
    func discoverConcepts(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String?,
        genres: [String],
        forceAI: Bool,
        modelManager: ModelManager?
    ) async throws -> [ThematicConcept]

    /// Возвращает качественные темы по умолчанию, если модель недоступна или запрос завершился сбоем
    func fallbackConcepts(for movieTitle: String, genres: [String]) -> [ThematicConcept]
}

extension ThematicConceptDiscovering {
    func discoverThematicAnalysis(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String? = nil,
        modelManager: ModelManager? = nil
    ) async throws -> ThematicAnalysisResult {
        try await discoverThematicAnalysis(
            from: transcript,
            movieTitle: movieTitle,
            movieOverview: movieOverview,
            genres: [],
            modelManager: modelManager
        )
    }

    func discoverConcepts(
        from transcript: Transcript,
        movieTitle: String,
        movieOverview: String? = nil,
        forceAI: Bool = false,
        modelManager: ModelManager? = nil
    ) async throws -> [ThematicConcept] {
        try await discoverConcepts(
            from: transcript,
            movieTitle: movieTitle,
            movieOverview: movieOverview,
            genres: [],
            forceAI: forceAI,
            modelManager: modelManager
        )
    }

    func fallbackConcepts(for movieTitle: String) -> [ThematicConcept] {
        fallbackConcepts(for: movieTitle, genres: [])
    }
}
