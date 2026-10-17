import Foundation

typealias DetectedScene = SceneDetectionService.Scene

/// Доменная модель проекта полного фильма в Shortcast Cinema (SOLID: Single Responsibility).
/// Инкапсулирует полное состояние обработки фильма: транскрипцию Whisper, детекцию сцен,
/// сгенерированные концепты эссе, готовое длинное видео и набор вирусных шортсов.
struct FilmProject: Identifiable, Codable, Sendable {

    let id: UUID
    let sourceMovieURL: URL
    var movieFileName: String
    var movieTitle: String
    var movieYear: String?
    var durationSeconds: Double
    var fileSizeBytes: Int64?

    /// Метаданные TMDB (постер, синопсис, жанры)
    var tmdbMetadata: MovieIdentity?

    /// Полная пословная транскрипция WhisperKit
    var transcript: Transcript?

    /// Обнаруженные границы кинематографических сцен
    var scenes: [DetectedScene]

    /// Сгенерированные философские концепты для видео-эссе
    var discoveredConcepts: [ThematicConcept]

    /// Полный структурированный анализ фильма с ОДНОЙ главной темой и разбором ИИ
    var thematicAnalysis: ThematicAnalysisResult?

    /// Выбранный пользователем концепт эссе
    var selectedConcept: ThematicConcept?

    /// Интернет-досье фильма (Википедия + ключевые слова TMDB), кешируется в проекте
    var filmDossier: FilmDossier?

    /// Культовые моменты фильма, предложенные LLM и подтверждённые транскрипцией
    var cultMoments: [CultMoment]?

    /// Накопленные пары правок распознавания «распознано → правильно»
    var correctionGlossary: CorrectionGlossary?

    /// LLM-коррекция транскрипта уже выполнялась для проекта (даже если правок
    /// не нашлось) — мгновенный старт не повторяет проход зря. nil у старых JSON.
    var transcriptCorrected: Bool?

    /// Бит-карта фильма от LLM (драматургия для AI-режиссёра); nil у старых JSON
    var filmBeatMap: FilmBeatMap?
    /// Оценка целостности эссе ревью-проходом LLM (0-10)
    var essayReviewRating: Double?
    /// Краткое обоснование ревью (≤ 500 символов)
    var essayReviewNotes: String?

    /// Результат сборки 16:9 эссе (файл, таймлайн, метаданные YouTube) - сессионный объект в памяти
    var longformResult: LongformBuildResult?

    /// Отобранные вирусные кандидаты для коротких видео (Shorts / Reels / TikTok)
    var candidates: [ClipCandidate]

    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        sourceMovieURL: URL,
        movieFileName: String,
        movieTitle: String,
        movieYear: String? = nil,
        durationSeconds: Double = 0,
        fileSizeBytes: Int64? = nil,
        tmdbMetadata: MovieIdentity? = nil,
        transcript: Transcript? = nil,
        scenes: [DetectedScene] = [],
        discoveredConcepts: [ThematicConcept] = [],
        thematicAnalysis: ThematicAnalysisResult? = nil,
        selectedConcept: ThematicConcept? = nil,
        filmDossier: FilmDossier? = nil,
        cultMoments: [CultMoment]? = nil,
        correctionGlossary: CorrectionGlossary? = nil,
        transcriptCorrected: Bool? = nil,
        filmBeatMap: FilmBeatMap? = nil,
        essayReviewRating: Double? = nil,
        essayReviewNotes: String? = nil,
        longformResult: LongformBuildResult? = nil,
        candidates: [ClipCandidate] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourceMovieURL = sourceMovieURL
        self.movieFileName = movieFileName
        self.movieTitle = movieTitle
        self.movieYear = movieYear
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.tmdbMetadata = tmdbMetadata
        self.transcript = transcript
        self.scenes = scenes
        self.discoveredConcepts = discoveredConcepts
        self.thematicAnalysis = thematicAnalysis
        self.selectedConcept = selectedConcept
        self.filmDossier = filmDossier
        self.cultMoments = cultMoments
        self.correctionGlossary = correctionGlossary
        self.transcriptCorrected = transcriptCorrected
        self.filmBeatMap = filmBeatMap
        self.essayReviewRating = essayReviewRating
        self.essayReviewNotes = essayReviewNotes
        self.longformResult = longformResult
        self.candidates = candidates
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, sourceMovieURL, movieFileName, movieTitle, movieYear, durationSeconds, fileSizeBytes
        case tmdbMetadata, transcript, scenes, discoveredConcepts, thematicAnalysis, selectedConcept
        case filmDossier, cultMoments, correctionGlossary, transcriptCorrected
        case filmBeatMap, essayReviewRating, essayReviewNotes
        case longformResult, candidates, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        sourceMovieURL = try container.decode(URL.self, forKey: .sourceMovieURL)
        movieFileName = try container.decode(String.self, forKey: .movieFileName)
        movieTitle = try container.decode(String.self, forKey: .movieTitle)
        movieYear = try container.decodeIfPresent(String.self, forKey: .movieYear)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        fileSizeBytes = try container.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        tmdbMetadata = try container.decodeIfPresent(MovieIdentity.self, forKey: .tmdbMetadata)
        transcript = try container.decodeIfPresent(Transcript.self, forKey: .transcript)
        scenes = try container.decode([DetectedScene].self, forKey: .scenes)
        discoveredConcepts = try container.decode([ThematicConcept].self, forKey: .discoveredConcepts)
        thematicAnalysis = try container.decodeIfPresent(ThematicAnalysisResult.self, forKey: .thematicAnalysis)
        selectedConcept = try container.decodeIfPresent(ThematicConcept.self, forKey: .selectedConcept)
        filmDossier = try container.decodeIfPresent(FilmDossier.self, forKey: .filmDossier)
        cultMoments = try container.decodeIfPresent([CultMoment].self, forKey: .cultMoments)
        correctionGlossary = try container.decodeIfPresent(CorrectionGlossary.self, forKey: .correctionGlossary)
        transcriptCorrected = try container.decodeIfPresent(Bool.self, forKey: .transcriptCorrected)
        filmBeatMap = try container.decodeIfPresent(FilmBeatMap.self, forKey: .filmBeatMap)
        essayReviewRating = try container.decodeIfPresent(Double.self, forKey: .essayReviewRating)
        essayReviewNotes = try container.decodeIfPresent(String.self, forKey: .essayReviewNotes)
        candidates = try container.decode([ClipCandidate].self, forKey: .candidates)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        longformResult = try container.decodeIfPresent(LongformBuildResult.self, forKey: .longformResult)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceMovieURL, forKey: .sourceMovieURL)
        try container.encode(movieFileName, forKey: .movieFileName)
        try container.encode(movieTitle, forKey: .movieTitle)
        try container.encodeIfPresent(movieYear, forKey: .movieYear)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(fileSizeBytes, forKey: .fileSizeBytes)
        try container.encodeIfPresent(tmdbMetadata, forKey: .tmdbMetadata)
        try container.encodeIfPresent(transcript, forKey: .transcript)
        try container.encode(scenes, forKey: .scenes)
        try container.encode(discoveredConcepts, forKey: .discoveredConcepts)
        try container.encodeIfPresent(thematicAnalysis, forKey: .thematicAnalysis)
        try container.encodeIfPresent(selectedConcept, forKey: .selectedConcept)
        try container.encodeIfPresent(filmDossier, forKey: .filmDossier)
        try container.encodeIfPresent(cultMoments, forKey: .cultMoments)
        try container.encodeIfPresent(correctionGlossary, forKey: .correctionGlossary)
        try container.encodeIfPresent(transcriptCorrected, forKey: .transcriptCorrected)
        try container.encodeIfPresent(filmBeatMap, forKey: .filmBeatMap)
        try container.encodeIfPresent(essayReviewRating, forKey: .essayReviewRating)
        try container.encodeIfPresent(essayReviewNotes, forKey: .essayReviewNotes)
        try container.encodeIfPresent(longformResult, forKey: .longformResult)
        try container.encode(candidates, forKey: .candidates)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Проверяет, готов ли полный анализ фильма для мгновенного создания шортсов без повторного анализа
    var isAnalysisReady: Bool {
        transcript != nil && !scenes.isEmpty
    }
}
