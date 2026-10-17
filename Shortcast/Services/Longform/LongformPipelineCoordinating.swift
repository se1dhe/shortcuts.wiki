import Foundation
import MLXLMCommon

/// Результат успешной сборки длинного ролика
struct LongformBuildResult: Sendable, Codable {
    let outputURL: URL
    let arc: LongformNarrativeArc
    let metadata: LongformYouTubeMetadata
    let duration: Double
    let thumbnailURL: URL?
    /// Тайм-код кадра, из которого собрана обложка (для перегенерации с исключением этого кадра)
    let thumbnailFrameTime: Double?
    /// История тайм-кодов уже использованных кадров обложки: каждая перегенерация
    /// исключает их все, поэтому картинка реально меняется раз за разом.
    /// Пустой массив у результатов, сохранённых до появления поля (legacy JSON).
    var usedThumbnailTimes: [Double] = []

    init(
        outputURL: URL,
        arc: LongformNarrativeArc,
        metadata: LongformYouTubeMetadata,
        duration: Double,
        thumbnailURL: URL? = nil,
        thumbnailFrameTime: Double? = nil,
        usedThumbnailTimes: [Double] = []
    ) {
        self.outputURL = outputURL
        self.arc = arc
        self.metadata = metadata
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.thumbnailFrameTime = thumbnailFrameTime
        self.usedThumbnailTimes = usedThumbnailTimes
    }

    private enum CodingKeys: String, CodingKey {
        case outputURL, arc, metadata, duration, thumbnailURL, thumbnailFrameTime, usedThumbnailTimes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        outputURL = try container.decode(URL.self, forKey: .outputURL)
        arc = try container.decode(LongformNarrativeArc.self, forKey: .arc)
        metadata = try container.decode(LongformYouTubeMetadata.self, forKey: .metadata)
        duration = try container.decode(Double.self, forKey: .duration)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        thumbnailFrameTime = try container.decodeIfPresent(Double.self, forKey: .thumbnailFrameTime)
        usedThumbnailTimes = try container.decodeIfPresent([Double].self, forKey: .usedThumbnailTimes) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(outputURL, forKey: .outputURL)
        try container.encode(arc, forKey: .arc)
        try container.encode(metadata, forKey: .metadata)
        try container.encode(duration, forKey: .duration)
        try container.encodeIfPresent(thumbnailURL, forKey: .thumbnailURL)
        try container.encodeIfPresent(thumbnailFrameTime, forKey: .thumbnailFrameTime)
        try container.encode(usedThumbnailTimes, forKey: .usedThumbnailTimes)
    }
}

/// Настройки аудиомастеринга, звукорежиссуры и защиты от Content ID для кино-эссе Shortcast Cinema
struct LongformAudioSettings: Sendable, Equatable {
    var backgroundMusicURL: URL? = nil
    var musicVolume: Float = 0.18
    var duckingEnabled: Bool = true
    var dialogueFocusEnabled: Bool = true
    var originalMusicDucking: Float = 0.82
    var coldOpenEnabled: Bool = true
    var antiCopyrightEnabled: Bool = true
    var antiCopyrightPreset: AntiCopyrightPreset = .cinemaShield

    init(
        backgroundMusicURL: URL? = nil,
        musicVolume: Float = 0.18,
        duckingEnabled: Bool = true,
        dialogueFocusEnabled: Bool = true,
        originalMusicDucking: Float = 0.82,
        coldOpenEnabled: Bool = true,
        antiCopyrightEnabled: Bool = true,
        antiCopyrightPreset: AntiCopyrightPreset = .cinemaShield
    ) {
        self.backgroundMusicURL = backgroundMusicURL
        self.musicVolume = musicVolume
        self.duckingEnabled = duckingEnabled
        self.dialogueFocusEnabled = dialogueFocusEnabled
        self.originalMusicDucking = originalMusicDucking
        self.coldOpenEnabled = coldOpenEnabled
        self.antiCopyrightEnabled = antiCopyrightEnabled
        self.antiCopyrightPreset = antiCopyrightPreset
    }
}

/// Протокол координатора сборки длинного видеоролика Shortcast Cinema
protocol LongformPipelineCoordinating: Sendable {
    /// `essayLLM` — контейнер директора для стадии заземления текстов (EssayTextGroundingService);
    /// nil ⇒ тексты и интро выводятся механически из смонтированных сцен, без LLM-вызова
    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        existingArc: LongformNarrativeArc?,
        cultMoments: [CultMoment],
        workingDirectory: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?,
        essayLLM: ModelContainer?
    ) async throws -> LongformBuildResult

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        cultMoments: [CultMoment],
        workingDirectory: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        backgroundMusicURL: URL?,
        musicVolume: Float,
        duckingEnabled: Bool,
        workingDirectory: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult
}

extension LongformPipelineCoordinating {
    /// PRESET: сборка без LLM-стадии текстов — прежние call sites untouched
    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        existingArc: LongformNarrativeArc? = nil,
        cultMoments: [CultMoment] = [],
        workingDirectory: URL? = nil,
        progressHandler: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> LongformBuildResult {
        try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            audioSettings: audioSettings,
            existingArc: existingArc,
            cultMoments: cultMoments,
            workingDirectory: workingDirectory,
            progressHandler: progressHandler,
            essayLLM: nil
        )
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        backgroundMusicURL: URL?,
        musicVolume: Float,
        duckingEnabled: Bool,
        workingDirectory: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult {
        let settings = LongformAudioSettings(
            backgroundMusicURL: backgroundMusicURL,
            musicVolume: musicVolume,
            duckingEnabled: duckingEnabled
        )
        return try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            audioSettings: settings,
            workingDirectory: workingDirectory,
            progressHandler: progressHandler
        )
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        cultMoments: [CultMoment] = [],
        workingDirectory: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult {
        try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            audioSettings: audioSettings,
            existingArc: nil,
            cultMoments: cultMoments,
            workingDirectory: workingDirectory,
            progressHandler: progressHandler
        )
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        cultMoments: [CultMoment] = [],
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult {
        try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            audioSettings: audioSettings,
            cultMoments: cultMoments,
            workingDirectory: nil,
            progressHandler: progressHandler
        )
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        backgroundMusicURL: URL?,
        musicVolume: Float,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult {
        try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            backgroundMusicURL: backgroundMusicURL,
            musicVolume: musicVolume,
            duckingEnabled: true,
            workingDirectory: nil,
            progressHandler: progressHandler
        )
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        backgroundMusicURL: URL?,
        progressHandler: (@Sendable (Double, String) -> Void)?
    ) async throws -> LongformBuildResult {
        try await buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: movieTitle,
            transcript: transcript,
            concept: concept,
            backgroundMusicURL: backgroundMusicURL,
            musicVolume: 0.28,
            duckingEnabled: true,
            workingDirectory: nil,
            progressHandler: progressHandler
        )
    }
}
