import Foundation
import Observation
import OSLog
import SwiftUI
import AVFoundation
import MLXLMCommon

/// os_log-канал пайплайна. Файловая константа: Sendable `let` вне изоляций —
/// static let внутри @MainActor-класса был бы MainActor-изолирован и недоступен
/// из nonisolated log-хелпера (Swift 6 strict concurrency).
private let pipelineLogger = Logger(subsystem: "app.shortcast", category: "Pipeline")

/// Drives the main window's state machine. Two flows share it:
///  - short video → one set of editable variants → publish (the original path).
///  - long video → transcribe → find moments → cut + caption N shorts → publish.
@MainActor
@Observable
final class WorkspaceModel {

    /// What the user wants to do with a dropped video. Chosen explicitly on the
    /// drop screen rather than guessed from the video's length.
    enum InputMode: String, CaseIterable, Identifiable, Sendable {
        case shorts    // long video → cut into clips → caption each → publish
        case longform  // фильм → 4-актное кино-эссе (16:9 YouTube, 8-15 мин, Shortcast Cinema)
        case caption   // short video → captions → publish (the original flow)
        case youtube   // search YouTube → download → use the long-video flow

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .shorts:   "Шортсы из фильма"
            case .longform: "Кино-эссе (16:9)"
            case .caption:  "Быстрый клип"
            case .youtube:  "Найти на YouTube"
            }
        }

        var dropTitle: LocalizedStringKey {
            switch self {
            case .shorts:   "Перетащите фильм для нарезки шортсов"
            case .longform: "Перетащите фильм для кино-эссе (16:9)"
            case .caption:  "Перетащите короткое видео"
            case .youtube:  "Найти видео на YouTube"
            }
        }

        var dropSubtitle: LocalizedStringKey {
            switch self {
            case .shorts:   "Полный фильм — нейросеть найдет сюжетные арки, нарежет 1:1, наложит сабы и сведет звук"
            case .longform: "16:9 YouTube (8–15 мин). Нейросеть выявит лейтмотив (терпение, гнев, гений), соберет 4 акта и наложит саундтрек"
            case .caption:  "До 60 секунд — ролик для TikTok, Reels или YouTube Shorts"
            case .youtube:  "Поиск видео по теме, загрузка и последующий монтаж на Mac"
            }
        }

        var symbol: String {
            switch self {
            case .shorts:   "scissors"
            case .longform: "film.fill"
            case .caption:  "film.stack"
            case .youtube:  "magnifyingglass"
            }
        }
    }

    /// The selected mode. Drives routing in `process(url:)`. Defaults to making
    /// shorts from a long video — the app's headline flow.
    var inputMode: InputMode = .shorts

    enum Phase: Equatable {
        case empty
        // Single-video flow:
        case processing
        case results
        // Shorts flow:
        case transcribing
        case findingMoments
        case shortsResults
        // Longform flow:
        case selectingLongformConcept
        case editingLongformSubtitles
        case buildingLongform(fraction: Double, step: String)
        case longformResults
    }

    private(set) var phase: Phase = .empty
    private(set) var job: VideoJob?

    /// The three proposed posts (single-video flow). Bound by the result cards.
    var variants: [PostVariant] = []
    private(set) var detectedLanguage: String?

    /// The generated shorts (long-video flow).
    var clips: [ShortClip] = []

    /// Хранит полный транскрипт фильма
    var storedTranscript: Transcript?
    /// Выявленные темы для длинного ролика Shortcast Cinema
    var discoveredConcepts: [ThematicConcept] = []
    /// Полный анализ фильма с ОДНОЙ главной темой и разбором ИИ
    var thematicAnalysis: ThematicAnalysisResult?
    /// Драматургический разбор сценария от ИИ
    var thematicReasoning: String?
    /// Выбранная тема для ролика
    var selectedConcept: ThematicConcept?
    /// Промежуточные параметры эссе для редактора субтитров
    var stagedConcept: ThematicConcept?
    var stagedConfirmedMovieTitle: String?
    var stagedAudioSettings: LongformAudioSettings?
    var stagedArc: LongformNarrativeArc?
    /// Результат генерации длинного ролика
    var longformResult: LongformBuildResult?
    /// Прогресс рендеринга длинного видео
    var longformBuildProgress: (fraction: Double, step: String) = (0.0, "")

    /// Активный проект фильма (сохранение прогресса транскрипции, тем и шортсов)
    var currentProject: FilmProject?
    let filmProjectService: any FilmProjectServicing = FilmProjectService.shared

    /// Temporary input copies and normalized containers, deleted when the user
    /// starts over or an import fails. Originals already in the working folder
    /// are intentionally never registered here.
    private var tempInputURLs: Set<URL> = []

    /// Shown while an import is copied or normalized before a `VideoJob` exists.
    private(set) var inputPreparationMessage: String?

    /// Owns transcription (sidecar `.srt`/`.vtt` or on-device WhisperKit).
    let transcription = TranscriptionService()

    /// Общий сервис протагониста: кэш принта лица главного героя переиспользуется
    /// между сборкой эссе (координатор) и перегенерациями обложки — принт строится
    /// по фильм-файлу один раз, а не заново на каждый вызов.
    let protagonistFaceService = ProtagonistFaceService()

    /// Accurate pipeline progress and dynamic ETA tracker.
    let progressTracker = PipelineProgressTracker()

    /// Movie detection service for 100% reliable identification and IMDb/Rotten Tomatoes ratings.
    let movieMetadata = MovieMetadataService()

    /// Resolved movie identity with IMDb and Rotten Tomatoes scores.
    var detectedMovie: MovieIdentity?

    /// Non-fatal banner shown on the drop screen.
    var errorMessage: String?
    /// Fatal pipeline error (transcription / moment-finding failed).
    private(set) var pipelineError: String?

    private var pipelineTask: Task<Void, Never>?

    // Publishing (single-video flow)
    private(set) var isPublishing = false
    private(set) var publishReport: UploadPostClient.PublishReport?
    private(set) var publishError: String?
    /// True while "Publish all approved" runs over the shorts.
    private(set) var isPublishingAll = false

    var isBusy: Bool {
        switch phase {
        case .processing, .transcribing, .findingMoments, .buildingLongform: return true
        default: return false
        }
    }

    func applyCurrentSubtitleSettings(_ settings: AppSettings) {
        for clip in clips {
            if clip.isCinemaMode { continue }
            clip.applySubtitleDefaults(
                settings.subtitleAppearance,
                burnSubtitles: settings.burnSubtitles)
        }
    }

    func applyCurrentWatermarkSettings(_ settings: AppSettings) {
        for clip in clips {
            clip.applyWatermarkDefaults(
                enabled: settings.watermarkEnabled,
                text: settings.watermarkText,
                appearance: settings.watermarkAppearance)
        }
    }

    func applyCurrentPromoSettings(_ settings: AppSettings) {
        for clip in clips {
            if clip.isCinemaMode { continue }
            clip.applyPromoDefaults(
                enabled: settings.promoOverlayEnabled,
                promoCode: settings.promoCode,
                durationSeconds: settings.promoDurationSeconds)
        }
    }

    func applyCurrentHookSettings(_ settings: AppSettings) {
        for clip in clips {
            if clip.isCinemaMode { continue }
            clip.hookAppearance = settings.hookAppearance
        }
    }

    /// Holds state while the user is choosing an audio track (when a video has > 1 audio streams).
    var pendingAudioSelection: PendingAudioSelection?

    // MARK: - Entry

    /// Entry point when a file is imported or dropped.
    /// Immediately copies the file into the working directory (while security-scoped access is active),
    /// then inspects audio tracks: if there are multiple tracks, prompts the user via sheet.
    /// Otherwise starts pipeline directly.
    func prepareAndProcess(
        url: URL,
        sourceMetadata: VideoSourceMetadata? = nil,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        errorMessage = nil
        pipelineError = nil
        publishReport = nil
        publishError = nil

        // Clean up previous run leftovers
        cleanUpTempInput()
        cleanUpOrphanedInputFiles(settings: settings)

        // Copy input file immediately while security-scoped access is guaranteed active
        let sandboxFriendlyURL: URL
        do {
            sandboxFriendlyURL = try copyInputIntoWorkingDirectory(url, settings: settings)
        } catch {
            errorMessage = error.localizedDescription
            phase = .empty
            return
        }

        let workingDir = settings.workingDirectory ?? sandboxFriendlyURL.deletingLastPathComponent()
        let tracks = await MediaExtractor.inspectAudioTracks(sourceURL: sandboxFriendlyURL, workingDirectory: workingDir)

        if tracks.count > 1 {
            let recommended = MediaExtractor.pickRecommendedAudioTrack(from: tracks) ?? tracks[0]
            self.pendingAudioSelection = PendingAudioSelection(
                videoURL: sandboxFriendlyURL,
                sourceMetadata: sourceMetadata,
                tracks: tracks,
                selectedTrackId: recommended.id
            )
            // UI shows AudioTrackSelectionSheet, wait for user confirmation
        } else {
            await continuePipeline(
                sandboxFriendlyURL: sandboxFriendlyURL,
                sourceMetadata: sourceMetadata,
                selectedAudioStreamIndex: tracks.first?.id,
                modelManager: modelManager,
                settings: settings
            )
        }
    }

    func confirmAudioTrackSelection(
        pending: PendingAudioSelection,
        trackId: Int,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        self.pendingAudioSelection = nil
        await continuePipeline(
            sandboxFriendlyURL: pending.videoURL,
            sourceMetadata: pending.sourceMetadata,
            selectedAudioStreamIndex: trackId,
            modelManager: modelManager,
            settings: settings
        )
    }

    func cancelAudioTrackSelection() {
        self.pendingAudioSelection = nil
        cleanUpTempInput()
        phase = .empty
    }

    /// Direct entry point.
    func process(
        url: URL,
        sourceMetadata: VideoSourceMetadata? = nil,
        selectedAudioStreamIndex: Int? = nil,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        await prepareAndProcess(
            url: url,
            sourceMetadata: sourceMetadata,
            modelManager: modelManager,
            settings: settings
        )
    }

    /// Continues pipeline once the audio track is known and file is securely in working directory.
    private func continuePipeline(
        sandboxFriendlyURL: URL,
        sourceMetadata: VideoSourceMetadata? = nil,
        selectedAudioStreamIndex: Int? = nil,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        errorMessage = nil
        publishReport = nil
        publishError = nil
        pipelineError = nil
        inputPreparationMessage = "Preparing your video…"
        phase = .processing

        // Redirect HuggingFace model cache into the working directory so that
        // WhisperKit and MLX models land in an accessible location instead of
        // ~/Documents/huggingface/ (blocked by macOS sandbox).
        if let wd = settings.workingDirectory {
            let cacheDir = wd.appendingPathComponent("huggingface").path
            setenv("HUGGINGFACE_HUB_CACHE", cacheDir, 1)
        }

        let normalizedInputURL: URL
        do {
            if MediaExtractor.needsNormalization(sandboxFriendlyURL) {
                inputPreparationMessage = "Preparing \(sandboxFriendlyURL.pathExtension.uppercased()) for playback…"
            }
            normalizedInputURL = try await MediaExtractor.normalizeInputIfNeeded(
                from: sandboxFriendlyURL,
                workingDirectory: settings.workingDirectory ?? sandboxFriendlyURL.deletingLastPathComponent(),
                selectedAudioStreamIndex: selectedAudioStreamIndex)
            if normalizedInputURL != sandboxFriendlyURL {
                tempInputURLs.insert(normalizedInputURL)
            }
        } catch {
            errorMessage = error.localizedDescription
            inputPreparationMessage = nil
            cleanUpTempInput()
            phase = .empty
            return
        }
        inputPreparationMessage = nil

        let originalBaseName = sandboxFriendlyURL.deletingPathExtension().lastPathComponent
        let effectiveSourceMetadata = sourceMetadata ?? (MovieMetadataService.isGarbageTitle(originalBaseName) ? nil : VideoSourceMetadata(title: originalBaseName))

        let newJob: VideoJob
        do {
            newJob = try await MediaExtractor.makeJob(
                from: normalizedInputURL,
                originalFileName: originalBaseName,
                sourceMetadata: effectiveSourceMetadata)
        } catch {
            errorMessage = error.localizedDescription
            cleanUpTempInput()
            phase = .empty
            return
        }

        // Загружаем или создаем постоянный проект фильма (SOLID: Single Responsibility)
        if let existingProject = try? await filmProjectService.loadProject(for: sandboxFriendlyURL) {
            self.currentProject = existingProject
            if let t = existingProject.transcript {
                self.storedTranscript = t
                // Одна диагностика качества загруженного транскрипта: покрытие речью и
                // длина кью видны в Console.app без перепрогона Whisper.
                Self.log("транскрипт загружен: \(TranscriptMetrics.summary(of: t, filmDuration: newJob.durationSeconds).logLine)")
            }

            // Проверяем сохраненные метаданные фильма на предмет старых галлюцинаций LLM
            let fileQuery = MovieMetadataService.parseCandidate(originalBaseName)
            if let m = existingProject.tmdbMetadata {
                let hasValidFileTitle = !fileQuery.title.isEmpty && !MovieMetadataService.isGarbageTitle(fileQuery.title)
                let matchesTitle = m.title.localizedCaseInsensitiveContains(fileQuery.title) ||
                    (fileQuery.originalTitle.map { m.title.localizedCaseInsensitiveContains($0) } ?? false) ||
                    (m.originalTitle.map { $0.localizedCaseInsensitiveContains(fileQuery.title) } ?? false)
                let isPlaceholder = m.overview.isEmpty && (m.posterURL == nil)

                if hasValidFileTitle && !matchesTitle && isPlaceholder {
                    Self.log("Discarding mismatched cached movie metadata: '\(m.title)' vs filename candidate '\(fileQuery.title)'")
                    self.detectedMovie = nil
                    self.currentProject?.tmdbMetadata = nil
                    self.currentProject?.discoveredConcepts = []
                } else {
                    self.detectedMovie = m
                }
            }
            if let ta = existingProject.thematicAnalysis {
                self.thematicAnalysis = ta
                self.thematicReasoning = ta.aiReasoning
                self.discoveredConcepts = ta.allConcepts
                if self.selectedConcept == nil {
                    self.selectedConcept = ta.primaryConcept
                }
            } else if !existingProject.discoveredConcepts.isEmpty {
                self.discoveredConcepts = existingProject.discoveredConcepts
            }
            if let sc = existingProject.selectedConcept {
                self.selectedConcept = sc
            }
            if let lr = existingProject.longformResult { self.longformResult = lr }
            Self.log("Loaded cached FilmProject: \(existingProject.movieTitle) (\(existingProject.candidates.count) candidates, \(existingProject.discoveredConcepts.count) concepts)")
        } else {
            let project = FilmProject(
                sourceMovieURL: sandboxFriendlyURL,
                movieFileName: originalBaseName,
                movieTitle: effectiveSourceMetadata?.title ?? originalBaseName,
                durationSeconds: newJob.durationSeconds,
                fileSizeBytes: (try? sandboxFriendlyURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
            )
            self.currentProject = project
            try? await filmProjectService.saveProject(project)
        }

        switch inputMode {
        case .caption:
            await processPrecutShort(job: newJob, modelManager: modelManager, settings: settings)
        case .longform:
            await startLongformPipeline(job: newJob, modelManager: modelManager, settings: settings)
        case .youtube:
            // YouTube Shorts (< 3 min, vertical) go through the pre-cut short
            // pipeline (transcription + subtitles + watermark + captions, no
            // moment-finding). Long videos use the moment-finding pipeline.
            if newJob.durationSeconds < 180 {
                await processPrecutShort(job: newJob, modelManager: modelManager, settings: settings)
            } else {
                startShortsPipeline(job: newJob, modelManager: modelManager, settings: settings)
            }
        case .shorts:
            // Movie / long video pipeline: find character & narrative arcs.
            // Only very short pre-cut clips (< 60s) skip moment-finding.
            if newJob.durationSeconds < 60 {
                await processPrecutShort(job: newJob, modelManager: modelManager, settings: settings)
            } else {
                startShortsPipeline(job: newJob, modelManager: modelManager, settings: settings)
            }
        }
    }

    // MARK: - LLM-коррекция транскрипта Whisper (все три пайплайна)

    /// Стартовая подсказка Whisper (≤200 символов) из идентификации фильма:
    /// оригинальное/русское название + до 5 имён героев — подтягивает терминологию
    /// дубляжа и имена собственные в распознавание. Без идентификации — nil.
    private static func whisperInitialPrompt(for identity: MovieIdentity?) -> String? {
        guard let identity else { return nil }
        var parts: [String] = []
        let original = identity.originalTitle?.trimmed ?? ""
        let title = original.isEmpty ? identity.title.trimmed : original
        if !title.isEmpty { parts.append(title) }
        for character in identity.characters.prefix(5) {
            let name = character.trimmed
            if !name.isEmpty { parts.append(name) }
        }
        let prompt = parts.joined(separator: ", ")
        return prompt.isEmpty ? nil : String(prompt.prefix(200))
    }

    /// Одна LLM-правка транскрипта для всех пайплайнов: подозрительные сегменты Whisper →
    /// Director-модель → исправленный текст. Перед правкой транскрипт проходит санитайзер
    /// (чужеродный алфавит, титры-водяные знаки, неверная метка языка). Пары правок копятся
    /// в глоссарии проекта, сайдкар SRT перезаписывается, проект сохраняется. Без модели или
    /// при любом сбое возвращает санитизированный транскрипт — тихая деградация.
    /// `languageHint` — язык из настроек, переданный санитайзеру: он фиксирует метку языка.
    private func correctedTranscriptIfPossible(
        _ transcript: Transcript,
        videoURL: URL,
        identity: MovieIdentity?,
        modelManager: ModelManager,
        languageHint: String = ""
    ) async -> Transcript {
        // 0. Санитайзер до любых потребителей транскрипта
        let input = await sanitizeTranscriptIfNeeded(transcript, videoURL: videoURL, languageHint: languageHint)

        guard !input.segments.isEmpty,
              let container = modelManager.momentFinder.modelContainer else {
            return input
        }

        let s = modelManager.momentFinder.profile.sampling
        var params = GenerateParameters(
            maxTokens: 2048,
            temperature: 0.2,
            topP: s.topP,
            topK: s.topK,
            minP: s.minP,
            repetitionPenalty: s.repetitionPenalty)
        params.maxKVSize = s.maxKVSize
        params.kvBits = s.kvBits

        // Одна сессия на вызов (sending): после передачи в сервис не переиспользуем.
        let session = ChatSession(
            container,
            instructions: """
            Ты исправляешь ошибки автоматического распознавания речи в транскрипте фильма. \
            Исправляй ТОЛЬКО явные ошибки распознавания (неверные слова, опечатки): не переписывай стиль, \
            не переводи, сохраняй язык и порядок фраз. Отвечай СТРОГО в формате, который запросил пользователь.
            """,
            generateParameters: params,
            additionalContext: ["enable_thinking": false])

        let outcome = await TranscriptCorrectionService().corrected(
            input,
            movieTitle: identity?.title,
            glossary: self.currentProject?.correctionGlossary ?? CorrectionGlossary(),
            llm: session)

        // Флаг фиксируем ТОЛЬКО на чистом завершении прохода (даже с нулём правок):
        // таймаут/сбой чанка оставляют transcriptCorrected нетронутым, и retry-гейт в
        // enrichInstantStartCache прогонит коррекцию повторно. Частичные правки при
        // этом не теряются — глоссарий/сайдкар/сохранение ниже работают по applied.
        switch outcome.status {
        case .completed:
            self.currentProject?.transcriptCorrected = true
        case .timedOut:
            Self.log("transcript correction: chunk timed out, will retry later (\(outcome.applied.count) partial fix(es) kept)")
        case .failed:
            Self.log("transcript correction: chunk failed, will retry later (\(outcome.applied.count) partial fix(es) kept)")
        }

        guard !outcome.applied.isEmpty else {
            Self.log("transcript correction: no changes")
            return input
        }

        var glossary = self.currentProject?.correctionGlossary ?? CorrectionGlossary()
        for pair in outcome.applied {
            glossary.append(original: pair.original, corrected: pair.corrected)
        }
        self.currentProject?.correctionGlossary = glossary
        if let project = self.currentProject {
            try? await filmProjectService.saveProject(project)
        }
        TranscriptionService.saveSidecar(transcript: outcome.transcript, for: videoURL)
        Self.log("transcript correction: \(outcome.applied.count) segment(s) fixed, glossary=\(glossary.entries.count) entries")
        return outcome.transcript
    }

    /// Санитайзер транскрипта для всех пайплайнов: выбрасывает сегменты чужеродного
    /// алфавита (галлюцинации Whisper, титры) и водяные знаки, чинит неверную метку языка
    /// и нормализует тайминги кью (обрезает по чернилам слов, режет длинные, склеивает
    /// DTW-артефакты, убирает наложения).
    /// При изменениях обновляет кэш и проект, перезаписывает сайдкары SRT+JSON, сохраняет
    /// проект и пишет ровно одну `.notice` с числами каждого выбрасывающего правила
    /// (водяные знаки / чужой алфавит / списки имён / повторы) и разбивкой ремонта таймингов —
    /// иначе новое правило, сработавшее мимо цели, съело бы живые реплики незаметно.
    /// `languageHint` — язык из настроек: он фиксирует метку, автоопределение по тексту её
    /// не перекрашивает (расхождение только видно в логе).
    /// Без изменений возвращает вход нетронутым. Именно здесь
    /// починенный транскрипт возвращается в проект, поэтому уже снятый фильм лечится без
    /// 74-минутного перепрогона Whisper.
    private func sanitizeTranscriptIfNeeded(
        _ transcript: Transcript,
        videoURL: URL,
        languageHint: String = ""
    ) async -> Transcript {
        let outcome = TranscriptSanitizer.sanitize(transcript, languageHint: languageHint)
        guard outcome.dropped > 0 || outcome.relabeledLanguage || !outcome.repairs.isEmpty else {
            return transcript
        }
        let clean = outcome.transcript
        self.storedTranscript = clean
        self.currentProject?.transcript = clean
        TranscriptionService.saveSidecar(transcript: clean, for: videoURL)
        if let project = self.currentProject {
            try? await filmProjectService.saveProject(project)
        }
        Self.log("транскрипт вычищен: сегментов \(transcript.segments.count)→\(clean.segments.count), выброшено \(outcome.dropped) (\(outcome.drops.logLine)), ремонт кью \(outcome.repairs.total) (\(outcome.repairs.logLine)), метка языка исправлена: \(outcome.relabeledLanguage), расхождение языка: \(outcome.languageConflict ?? "нет")")
        return clean
    }

    /// Фоновое обогащение мгновенного старта: однократная LLM-коррекция кэшированного
    /// транскрипта и интернет-досье фильма, если оно ещё не скачано. Полностью тихая
    /// деградация: любой сбой — только в лог; экран выбора темы этого не ждёт.
    private func enrichInstantStartCache(
        videoURL: URL,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        // 1. LLM-коррекция кэша — один проход на проект (даже если правок не нашлось)
        if self.currentProject?.transcriptCorrected != true {
            await modelManager.prepareDirectorIfNeeded()
            if let cached = self.storedTranscript ?? self.currentProject?.transcript {
                let corrected = await self.correctedTranscriptIfPossible(
                    cached,
                    videoURL: videoURL,
                    identity: self.detectedMovie ?? self.currentProject?.tmdbMetadata,
                    modelManager: modelManager,
                    languageHint: settings.languageOverride)
                // Фильм не сменился за время прохода — применяем результат
                if self.job?.url == videoURL {
                    self.storedTranscript = corrected
                    self.currentProject?.transcript = corrected
                }
            }
            if let project = self.currentProject {
                try? await self.filmProjectService.saveProject(project)
            }
        }

        // 2. Интернет-досье фильма (Википедия + ключевые слова TMDB); офлайн → тихо без него
        if self.currentProject?.filmDossier == nil,
           let identity = self.detectedMovie ?? self.currentProject?.tmdbMetadata {
            let dossier = await FilmKnowledgeService().fetchDossier(
                title: identity.title,
                originalTitle: identity.originalTitle,
                year: Int(identity.year),
                tmdbId: Self.tmdbNumericId(from: identity.id),
                tmdbAPIKey: settings.tmdbAPIKey)
            if let dossier {
                self.currentProject?.filmDossier = dossier
                if let project = self.currentProject {
                    try? await self.filmProjectService.saveProject(project)
                }
                Self.log("film dossier fetched in background: \(dossier.wikiExtract.count) chars wiki, \(dossier.tmdbKeywords.count) keywords")
            }
        }
    }

    /// «tmdb-12345» → 12345; любой другой id → nil
    private static func tmdbNumericId(from rawID: String?) -> Int? {
        guard let rawID, rawID.hasPrefix("tmdb-") else { return nil }
        return Int(rawID.dropFirst("tmdb-".count))
    }

    /// Копит пары «распознано → правильно» из ручных правок субтитров эссе в глоссарий проекта.
    /// Диф против ОРИГИНАЛЬНОГО текста транскрипта (storedTranscript до замены): только реально
    /// изменённые и непустые фразы с обеих сторон. Проект сохраняется при первой же паре.
    private func accumulateEditedPhrasesIntoGlossary(updatedSegments: [TranscriptSegment]) {
        guard let original = storedTranscript?.segments, !updatedSegments.isEmpty else { return }
        var glossary = currentProject?.correctionGlossary ?? CorrectionGlossary()
        var changed = 0
        for (index, updated) in updatedSegments.enumerated() {
            guard index < original.count else { break }
            let before = original[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let after = updated.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !before.isEmpty, !after.isEmpty, before != after else { continue }
            glossary.append(original: before, corrected: after)
            changed += 1
        }
        guard changed > 0 else { return }
        currentProject?.correctionGlossary = glossary
        Self.log("glossary: +\(changed) edit(s) from subtitle editor, total \(glossary.entries.count) entries")
        Task {
            if let project = self.currentProject {
                try? await self.filmProjectService.saveProject(project)
            }
        }
    }

    // MARK: - Long-form Flow (YouTube 16:9 Thematic Essays in Shortcast Cinema style)

    private func startLongformPipeline(job newJob: VideoJob, modelManager: ModelManager, settings: AppSettings) async {
        cleanupClipTempFiles()
        self.job = newJob
        self.clips = []
        self.variants = []
        self.pipelineError = nil
        self.longformResult = nil

        // МГНОВЕННЫЙ СТАРТ: если проект уже имеет транскрипт Whisper и сгенерированные концепты,
        // открываем экран выбора концепта мгновенно (0.01 сек), без повторного Whisper и Gemma!
        if let existingAnalysis = self.thematicAnalysis ?? self.currentProject?.thematicAnalysis,
           let cachedTranscript = self.storedTranscript ?? self.currentProject?.transcript {
            // a. Синхронная чистка кэша (быстрая, без LLM и сети): чужеродный алфавит,
            //    титры-водяные знаки, неверная метка языка — до показа экрана выбора темы
            self.storedTranscript = await sanitizeTranscriptIfNeeded(
                cachedTranscript,
                videoURL: newJob.url,
                languageHint: settings.languageOverride)
            self.thematicAnalysis = existingAnalysis
            self.thematicReasoning = existingAnalysis.aiReasoning
            self.discoveredConcepts = existingAnalysis.allConcepts
            if self.selectedConcept == nil {
                self.selectedConcept = self.currentProject?.selectedConcept ?? existingAnalysis.primaryConcept
            }
            if let movie = self.detectedMovie ?? self.currentProject?.tmdbMetadata {
                self.detectedMovie = movie
                progressTracker.updateMovieDetection(
                    title: movie.title,
                    year: movie.year,
                    imdb: movie.imdbRating,
                    rottenTomatoes: movie.rottenTomatoesScore)
            }
            Self.log("Instantly loaded cached thematic analysis for '\(newJob.effectiveTitle)': primary concept '\(existingAnalysis.primaryConcept.word)'")
            // b. Фоновое обогащение кэша: LLM-коррекция (один проход на проект) + досье
            //    фильма. Экран выбора темы НЕ ждёт эту работу; сбои — только в лог.
            let enrichmentVideoURL = newJob.url
            Task {
                await self.enrichInstantStartCache(
                    videoURL: enrichmentVideoURL,
                    modelManager: modelManager,
                    settings: settings)
            }
            self.phase = .selectingLongformConcept
            return
        }

        self.selectedConcept = nil
        self.phase = .transcribing
        self.progressTracker.reset(totalVideoDuration: newJob.durationSeconds)

        do {
            // 1. Первичная идентификация фильма по чистому имени файла / метаданным
            let initialCandidate = newJob.effectiveTitle
            var movie = self.detectedMovie
            if movie == nil {
                movie = await movieMetadata.resolveMovie(
                    filename: initialCandidate,
                    sourceTitle: newJob.sourceMetadata?.title,
                    apiKey: settings.tmdbAPIKey)
                self.detectedMovie = movie
            }
            if let movie {
                progressTracker.updateMovieDetection(
                    title: movie.title,
                    year: movie.year,
                    imdb: movie.imdbRating,
                    rottenTomatoes: movie.rottenTomatoesScore)
            }

            // 2. Транскрипция фильма через WhisperKit (или кэш проекта)
            let rawTranscript: Transcript
            let usedCachedTranscript: Bool
            if let cached = self.storedTranscript ?? self.currentProject?.transcript {
                // Кеш лечится ДО появления потребителей транскрипта: Whisper-расшифровка
                // меняется на авторскую текстовую дорожку контейнера (секунды ffmpeg, никогда
                // не Whisper) — тайминги подписей обязана держать плёнка, а не декодер.
                let repaired = await transcription.repairedCachedTranscript(
                    fromEmbeddedTrackFor: newJob.url,
                    existing: cached,
                    languageHint: settings.languageOverride,
                    modelCacheDir: settings.workingDirectory?.appendingPathComponent("huggingface"),
                    sourceURL: EmbeddedSubtitleService.projectSourceURL(
                        projectSource: self.currentProject?.sourceMovieURL,
                        proxyURL: newJob.url)
                )
                rawTranscript = repaired ?? cached
                usedCachedTranscript = repaired == nil
                self.storedTranscript = rawTranscript
                Self.log("Использован сохранённый транскрипт для эссе: кью \(rawTranscript.segments.count)")
            } else {
                usedCachedTranscript = false
                self.progressTracker.startTranscription(totalSeconds: newJob.durationSeconds)
                rawTranscript = try await transcription.transcript(
                    for: newJob.url,
                    languageHint: settings.languageOverride,
                    modelCacheDir: settings.workingDirectory?.appendingPathComponent("huggingface"),
                    initialPrompt: Self.whisperInitialPrompt(for: movie),
                    // Диалог читаем из авторовых субтитров исходного контейнера: прокси
                    // нормализуется с -sn -dn, текстовые дорожки в нём вырезаны.
                    sourceURL: EmbeddedSubtitleService.projectSourceURL(
                        projectSource: self.currentProject?.sourceMovieURL,
                        proxyURL: newJob.url)
                ) { @Sendable [weak self] sec in
                    Task { @MainActor in
                        self?.progressTracker.updateTranscriptionProgress(processedSeconds: sec)
                    }
                }
            }

            // 2.1. Локальная LLM-правка подозрительных сегментов ДО любых потребителей транскрипта
            let transcript = await correctedTranscriptIfPossible(
                rawTranscript, videoURL: newJob.url, identity: movie, modelManager: modelManager,
                languageHint: settings.languageOverride)
            self.storedTranscript = transcript
            self.currentProject?.transcript = transcript
            if !usedCachedTranscript || rawTranscript != transcript,
               let project = self.currentProject {
                try? await filmProjectService.saveProject(project)
            }

            // 2.5. Если фильм не был точно определен на этапе 1, анализируем диалоги через эвристику / LLM + TMDB
            if movie == nil {
                let sampleDialogue = transcript.segments.prefix(80).map(\.text).joined(separator: "\n")
                
                // Проверяем диалоговую эвристику
                if let heuristic = await movieMetadata.resolveMovie(
                    filename: initialCandidate,
                    sourceTitle: newJob.sourceMetadata?.title,
                    apiKey: settings.tmdbAPIKey,
                    transcriptSample: sampleDialogue
                ) {
                    movie = heuristic
                } else {
                    // Задействуем Director LLM (Qwen/Gemma) для идентификации по репликам
                    await modelManager.prepareDirectorIfNeeded()
                    if let inferred = await modelManager.momentFinder.detectMovieFromTranscript(sample: sampleDialogue, candidateTitle: initialCandidate) {
                        movie = await movieMetadata.resolveMovie(
                            filename: inferred.title,
                            sourceTitle: inferred.title,
                            apiKey: settings.tmdbAPIKey
                        )
                        if movie == nil {
                            movie = MovieIdentity(
                                id: inferred.title,
                                title: inferred.title,
                                originalTitle: nil,
                                year: inferred.year,
                                imdbRating: nil,
                                rottenTomatoesScore: nil,
                                posterURL: nil,
                                backdropURL: nil,
                                overview: "",
                                characters: [],
                                director: nil,
                                genres: []
                            )
                        }
                    }
                }
                self.detectedMovie = movie
                if let movie {
                    progressTracker.updateMovieDetection(
                        title: movie.title,
                        year: movie.year,
                        imdb: movie.imdbRating,
                        rottenTomatoes: movie.rottenTomatoesScore)
                }
            }

            // 2.6. Интернет-досье фильма (Википедия + ключевые слова TMDB): офлайн/сбой → nil,
            // пайплайн продолжается без досье
            if let identity = self.detectedMovie ?? movie {
                let dossier = await FilmKnowledgeService().fetchDossier(
                    title: identity.title,
                    originalTitle: identity.originalTitle,
                    year: Int(identity.year),
                    tmdbId: Self.tmdbNumericId(from: identity.id),
                    tmdbAPIKey: settings.tmdbAPIKey)
                if let dossier {
                    self.currentProject?.filmDossier = dossier
                    Self.log("film dossier fetched: \(dossier.wikiExtract.count) chars wiki, \(dossier.tmdbKeywords.count) keywords")
                } else {
                    Self.log("film dossier unavailable (offline / no sources) — continuing without it")
                }
            }

            self.currentProject?.tmdbMetadata = self.detectedMovie
            if let project = self.currentProject {
                try? await filmProjectService.saveProject(project)
            }

            let effectiveMovieTitle: String
            if let title = movie?.title, !MovieMetadataService.isGarbageTitle(title) {
                effectiveMovieTitle = title
            } else if !initialCandidate.isEmpty && !MovieMetadataService.isGarbageTitle(initialCandidate) {
                effectiveMovieTitle = initialCandidate
            } else {
                effectiveMovieTitle = "Фильм"
            }

            // 3. Выявление философских тем и автономный выбор ОДНОЙ главной темы (Shortcast Thematic Engine)
            let analysis: ThematicAnalysisResult
            if let existing = self.thematicAnalysis ?? self.currentProject?.thematicAnalysis {
                analysis = existing
                self.thematicAnalysis = existing
                self.thematicReasoning = existing.aiReasoning
                self.discoveredConcepts = existing.allConcepts
                if self.selectedConcept == nil {
                    self.selectedConcept = existing.primaryConcept
                }
            } else {
                let thematicService = LongformThematicService()
                analysis = try await thematicService.discoverThematicAnalysis(
                    from: transcript,
                    movieTitle: effectiveMovieTitle,
                    movieOverview: movie?.overview,
                    genres: movie?.genres ?? [],
                    modelManager: modelManager,
                    dossier: self.currentProject?.filmDossier
                )
                self.thematicAnalysis = analysis
                self.thematicReasoning = analysis.aiReasoning
                self.discoveredConcepts = analysis.allConcepts
                // АВТОНОМНЫЙ ВЫБОР: модель сама выбирает и предлагает ОДНУ главную тему
                self.selectedConcept = analysis.primaryConcept
                self.currentProject?.thematicAnalysis = analysis
                self.currentProject?.discoveredConcepts = analysis.allConcepts
                self.currentProject?.selectedConcept = analysis.primaryConcept
                if let project = self.currentProject {
                    try? await filmProjectService.saveProject(project)
                }
            }
            self.phase = .selectingLongformConcept
        } catch {
            errorMessage = "Ошибка подготовки длинного видео: \(error.localizedDescription)"
            phase = .empty
        }
    }

    /// Переход в окно редактирования субтитров из Whisper перед финальным монтажом кино-эссе
    func openLongformSubtitleEditor(
        _ concept: ThematicConcept,
        confirmedMovieTitle: String? = nil,
        audioSettings: LongformAudioSettings = LongformAudioSettings(),
        settings: AppSettings
    ) {
        guard let transcript = storedTranscript else { return }
        self.stagedConcept = concept
        self.stagedConfirmedMovieTitle = confirmedMovieTitle
        self.stagedAudioSettings = audioSettings

        let candidate = (confirmedMovieTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalMovieTitle: String
        if !candidate.isEmpty && !MovieMetadataService.isGarbageTitle(candidate) {
            finalMovieTitle = candidate
        } else if let detected = detectedMovie?.title, !MovieMetadataService.isGarbageTitle(detected) {
            finalMovieTitle = detected
        } else if let jobTitle = job?.effectiveTitle, !jobTitle.isEmpty && !MovieMetadataService.isGarbageTitle(jobTitle) {
            finalMovieTitle = jobTitle
        } else {
            finalMovieTitle = "Фильм"
        }

        Task {
            do {
                let narrativeDirector = LongformNarrativeDirector()
                let arc = try await narrativeDirector.buildArc(
                    from: transcript,
                    concept: concept,
                    movieTitle: finalMovieTitle
                )
                self.stagedArc = arc
                self.phase = .editingLongformSubtitles
            } catch {
                self.errorMessage = "Ошибка построения арки: \(error.localizedDescription)"
            }
        }
    }

    /// Возврат из редактора субтитров обратно к выбору темы
    func returnToConceptSelection() {
        self.phase = .selectingLongformConcept
    }

    /// Подтверждение отредактированных субтитров и запуск пайплайна генерации
    func confirmLongformSubtitlesAndBuild(
        updatedSegments: [TranscriptSegment],
        settings: AppSettings
    ) {
        accumulateEditedPhrasesIntoGlossary(updatedSegments: updatedSegments)
        if let stored = storedTranscript {
            self.storedTranscript = Transcript(segments: updatedSegments, language: stored.language)
        }
        guard let concept = stagedConcept, let audioSettings = stagedAudioSettings else { return }
        confirmLongformConceptInternal(
            concept,
            confirmedMovieTitle: stagedConfirmedMovieTitle,
            audioSettings: audioSettings,
            settings: settings
        )
    }

    func confirmLongformConcept(
        _ concept: ThematicConcept,
        confirmedMovieTitle: String? = nil,
        audioSettings: LongformAudioSettings = LongformAudioSettings(),
        settings: AppSettings,
        modelManager: ModelManager? = nil
    ) {
        confirmLongformConceptInternal(concept, confirmedMovieTitle: confirmedMovieTitle, audioSettings: audioSettings, settings: settings, modelManager: modelManager)
    }

    func confirmLongformConcept(
        _ concept: ThematicConcept,
        confirmedMovieTitle: String? = nil,
        backgroundMusicURL: URL? = nil,
        musicVolume: Float = 0.28,
        duckingEnabled: Bool = true,
        settings: AppSettings,
        modelManager: ModelManager? = nil
    ) {
        let audioSettings = LongformAudioSettings(
            backgroundMusicURL: backgroundMusicURL,
            musicVolume: musicVolume,
            duckingEnabled: duckingEnabled
        )
        confirmLongformConceptInternal(concept, confirmedMovieTitle: confirmedMovieTitle, audioSettings: audioSettings, settings: settings, modelManager: modelManager)
    }

    /// Перерендер готового кино-эссе с исправленными субтитрами (сохраняя тот же монтаж сцен и звук)
    func rebuildLongformWithUpdatedSubtitles(
        updatedSegments: [TranscriptSegment],
        existingResult: LongformBuildResult,
        settings: AppSettings
    ) {
        accumulateEditedPhrasesIntoGlossary(updatedSegments: updatedSegments)
        if let stored = storedTranscript {
            self.storedTranscript = Transcript(segments: updatedSegments, language: stored.language)
        }
        startLongformRebuild(
            concept: existingResult.arc.concept,
            existingArc: existingResult.arc,
            settings: settings,
            initialStep: "Перерендер видео с обновленными субтитрами...",
            errorPrefix: "Ошибка перерендера кино-эссе"
        )
    }

    /// Полностью пересобирает режиссуру и монтаж на ту же тему: новая нарезка актов, те же фильм и концепт.
    func regenerateLongformFromScratch(
        concept: ThematicConcept,
        movieTitle: String,
        settings: AppSettings
    ) {
        pipelineTask?.cancel()
        Self.log("regenerateLongformFromScratch: concept=\(concept.word) movie=\(movieTitle)")
        // Свежая режиссура под ту же тему — сбрасываем культ-моменты,
        // чтобы сборка заново предложила их под новый концепт
        if var project = self.currentProject, project.cultMoments != nil {
            project.cultMoments = nil
            self.currentProject = project
            Task {
                try? await self.filmProjectService.saveProject(project)
            }
        }
        confirmLongformConceptInternal(
            concept,
            confirmedMovieTitle: movieTitle,
            audioSettings: stagedAudioSettings ?? LongformAudioSettings(),
            settings: settings
        )
    }

    /// Перерендер кино-эссе с обрезанными актами: титры, склейки и музыка пересчитываются по новой длительности.
    func rebuildLongformWithModifiedArc(
        modifiedArc: LongformNarrativeArc,
        existingResult: LongformBuildResult,
        settings: AppSettings
    ) {
        self.stagedArc = modifiedArc
        Self.log("rebuildLongformWithModifiedArc: acts=\(modifiedArc.acts.count) duration=\(modifiedArc.totalDuration)")
        startLongformRebuild(
            concept: existingResult.arc.concept,
            existingArc: modifiedArc,
            settings: settings,
            initialStep: "Перерендер монтажа с обрезанными актами...",
            errorPrefix: "Ошибка перерендера монтажа"
        )
    }

    private func startLongformRebuild(
        concept: ThematicConcept,
        existingArc: LongformNarrativeArc,
        settings: AppSettings,
        initialStep: String,
        errorPrefix: String
    ) {
        guard let currentJob = job, let transcript = storedTranscript else { return }
        pipelineTask?.cancel()

        let finalMovieTitle = detectedMovie?.title ?? (currentJob.effectiveTitle.isEmpty ? "Фильм" : currentJob.effectiveTitle)
        let audioSettings = stagedAudioSettings ?? LongformAudioSettings()
        let workDir = settings.workingDirectory ?? currentJob.url.deletingLastPathComponent()

        phase = .buildingLongform(fraction: 0.10, step: initialStep)

        pipelineTask = Task {
            do {
                let coordinator = LongformPipelineCoordinator(protagonistService: self.protagonistFaceService)
                let result = try await coordinator.buildLongformVideo(
                    sourceURL: currentJob.url,
                    movieTitle: finalMovieTitle,
                    transcript: transcript,
                    concept: concept,
                    audioSettings: audioSettings,
                    existingArc: existingArc,
                    cultMoments: existingArc.cultMoments,
                    workingDirectory: workDir
                ) { [weak self] frac, step in
                    Task { @MainActor in
                        self?.longformBuildProgress = (frac, step)
                        self?.phase = .buildingLongform(fraction: frac, step: step)
                    }
                }
                self.longformResult = result
                self.currentProject?.longformResult = result
                if let project = self.currentProject {
                    try? await self.filmProjectService.saveProject(project)
                }
                self.phase = .longformResults
            } catch {
                if Task.isCancelled { return }
                self.errorMessage = "\(errorPrefix): \(error.localizedDescription)"
                self.phase = .longformResults
            }
        }
    }

    private func confirmLongformConceptInternal(
        _ concept: ThematicConcept,
        confirmedMovieTitle: String? = nil,
        audioSettings: LongformAudioSettings,
        settings: AppSettings,
        modelManager: ModelManager? = nil
    ) {
        guard let currentJob = job, let transcript = storedTranscript else { return }
        self.selectedConcept = concept
        self.stagedAudioSettings = audioSettings

        let candidate = (confirmedMovieTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalMovieTitle: String
        if !candidate.isEmpty && !MovieMetadataService.isGarbageTitle(candidate) {
            finalMovieTitle = candidate
        } else if let detected = detectedMovie?.title, !MovieMetadataService.isGarbageTitle(detected) {
            finalMovieTitle = detected
        } else if !currentJob.effectiveTitle.isEmpty && !MovieMetadataService.isGarbageTitle(currentJob.effectiveTitle) {
            finalMovieTitle = currentJob.effectiveTitle
        } else {
            finalMovieTitle = "Фильм"
        }

        if self.detectedMovie != nil {
            self.detectedMovie?.title = finalMovieTitle
        } else {
            self.detectedMovie = MovieIdentity(
                id: finalMovieTitle,
                title: finalMovieTitle,
                originalTitle: nil,
                year: "",
                imdbRating: nil,
                rottenTomatoesScore: nil,
                posterURL: nil,
                backdropURL: nil,
                overview: "",
                characters: [],
                director: nil,
                genres: []
            )
        }

        // Запоминаем тему в историю созданных эссе фильма
        LongformHistoryService.shared.markConceptGenerated(movieTitle: finalMovieTitle, conceptWord: concept.word)

        phase = .buildingLongform(fraction: 0.05, step: "Подготовка видеомонтажа...")

        let workDir = settings.workingDirectory ?? currentJob.url.deletingLastPathComponent()

        pipelineTask = Task {
            do {
                // Фолбэк-досье фильма к моменту подтверждения темы: мгновенный старт мог
                // не успеть скачать его в фоне. Офлайн/сбой → тихо продолжаем без досье.
                if self.currentProject?.filmDossier == nil,
                   let identity = self.detectedMovie ?? self.currentProject?.tmdbMetadata {
                    if let dossier = await FilmKnowledgeService().fetchDossier(
                        title: identity.title,
                        originalTitle: identity.originalTitle,
                        year: Int(identity.year),
                        tmdbId: Self.tmdbNumericId(from: identity.id),
                        tmdbAPIKey: settings.tmdbAPIKey) {
                        self.currentProject?.filmDossier = dossier
                        if let project = self.currentProject {
                            try? await self.filmProjectService.saveProject(project)
                        }
                        Self.log("film dossier fetched at confirm: \(dossier.wikiExtract.count) chars wiki, \(dossier.tmdbKeywords.count) keywords")
                    }
                }

                // Все LLM-стадии эссе читают один контейнер: готовить его нужно ДО первой из них.
                // Иначе культ-стадия деградирует к [] не из-за модели, а потому, что модель ещё
                // не загружена (prepareDirectorIfNeeded стоял ниже — за proposeMoments).
                var directorContainer: ModelContainer?
                if let modelManager {
                    await modelManager.prepareDirectorIfNeeded()
                    directorContainer = modelManager.momentFinder.modelContainer
                }

                // Культовые моменты фильма строго под УТВЕРЖДЁННУЮ тему: предложение LLM +
                // подтверждение нечётким поиском по транскрипту (score < 40 отбрасываются).
                // Сервисы деградируют к [] при любом сбое → тогда берём сохранённые моменты.
                let transcriptSample = LongformThematicService.stratifiedThematicSample(from: transcript)
                let proposed = await CultMomentProposalService().proposeMoments(
                    movieTitle: finalMovieTitle,
                    year: Int(detectedMovie?.year ?? ""),
                    concept: concept,
                    transcriptSample: transcriptSample,
                    dossier: self.currentProject?.filmDossier,
                    llm: directorContainer
                )
                // Реальная длительность видео (job → проект) — якорь для безмолвных
                // культ-моментов; НЕ конец транскрипта: за речью идут титры фильма.
                let filmDuration: Double? = currentJob.durationSeconds > 0
                    ? currentJob.durationSeconds
                    : self.currentProject?.durationSeconds
                let validatedMoments = TranscriptMomentSearchService().validateMoments(
                    proposed, in: transcript, filmDuration: filmDuration)
                let cultMoments: [CultMoment]
                if validatedMoments.isEmpty {
                    cultMoments = self.currentProject?.cultMoments ?? []
                    Self.log("cult moments: none confirmed for «\(concept.word)» — using \(cultMoments.count) stored")
                } else {
                    cultMoments = validatedMoments
                    self.currentProject?.cultMoments = validatedMoments
                    Self.log("cult moments: \(validatedMoments.count) confirmed by transcript")
                }
                if let project = self.currentProject {
                    try? await self.filmProjectService.saveProject(project)
                }

                // AI-режиссёр эссе: бит-карта фильма (окна актов из драматургии) + LLM-композиция
                // актов поверх механических меню кандидатов. Тумблер OFF / LLM недоступна →
                // composedArc = nil → прежний эвристический монтаж координатора.
                var composedArc: LongformNarrativeArc?
                var compositionReport: EssayCompositionReport?
                let aiDirectorEnabled = UserDefaults.standard.object(forKey: "shortcast.longform.aiEssayDirector") as? Bool ?? true
                if aiDirectorEnabled {
                    // Контейнер подготовлен выше, до культ-стадии — здесь только читаем его
                    if let container = directorContainer {
                        var beats: [FilmBeat]? = (self.currentProject?.filmBeatMap?.conceptWord == concept.word)
                            ? self.currentProject?.filmBeatMap?.beats
                            : nil
                        if beats == nil {
                            self.phase = .buildingLongform(fraction: 0.05, step: "Драматургический разбор фильма (ИИ)...")
                            let sample = LongformThematicService.stratifiedThematicSample(from: transcript)
                            if let map = await EssayBeatMapService().proposeBeatMap(
                                movieTitle: finalMovieTitle,
                                concept: concept,
                                transcriptSample: sample,
                                dossier: self.currentProject?.filmDossier,
                                llm: container) {
                                beats = map.beats
                                self.currentProject?.filmBeatMap = map
                                if let project = self.currentProject {
                                    try? await self.filmProjectService.saveProject(project)
                                }
                                Self.log("essay director: beat map cached, \(map.beats.count) beats")
                            }
                        }
                        let composed = await EssayDirectorService().composeArc(
                            from: transcript,
                            concept: concept,
                            movieTitle: finalMovieTitle,
                            beats: beats,
                            // Тексты актов рождаются после монтажа (EssayTextGroundingService)
                            cultMoments: cultMoments,
                            filmDuration: filmDuration,
                            targetDuration: 780.0,
                            llm: container
                        ) { [weak self] frac, step in
                            Task { @MainActor in
                                self?.phase = .buildingLongform(fraction: frac, step: step)
                            }
                        }
                        composedArc = composed.arc
                        compositionReport = composed.report
                        Self.log("essay director: arc composed, act sources = \(composed.report.actOutcomes.map(\.source.rawValue))")
                    }
                }

                // Стадия заземления текстов работает и при выключенном AI-режиссёре:
                // контейнер директора готовим здесь, иначе интро останется без LLM-кандидата
                var essayLLM = directorContainer
                if essayLLM == nil, let modelManager {
                    await modelManager.prepareDirectorIfNeeded()
                    essayLLM = modelManager.momentFinder.modelContainer
                }

                let coordinator = LongformPipelineCoordinator(protagonistService: self.protagonistFaceService)
                let result = try await coordinator.buildLongformVideo(
                    sourceURL: currentJob.url,
                    movieTitle: finalMovieTitle,
                    transcript: transcript,
                    concept: concept,
                    audioSettings: audioSettings,
                    existingArc: composedArc,
                    cultMoments: cultMoments,
                    workingDirectory: workDir,
                    progressHandler: { [weak self, aiPath = composedArc != nil] frac, step in
                        // С AI-композицией стадии ИИ уже прошли (0.05–0.24) — рендер занимает 0.25–0.95
                        let f = aiPath ? 0.25 + 0.70 * frac : frac
                        Task { @MainActor in
                            self?.longformBuildProgress = (f, step)
                            self?.phase = .buildingLongform(fraction: f, step: step)
                        }
                    },
                    essayLLM: essayLLM
                )
                self.longformResult = result
                self.currentProject?.longformResult = result
                self.currentProject?.selectedConcept = concept
                if let project = self.currentProject {
                    try? await self.filmProjectService.saveProject(project)
                }

                // Ревью целостности смонтированного эссе: ровно одна попытка, и только когда
                // работал AI-режиссёр. rating < 7 и механически применимые правки → один
                // перерендер исправленной аркой; иначе результат остаётся как есть.
                if let container = directorContainer, let report = compositionReport {
                    self.phase = .buildingLongform(fraction: 0.97, step: "Финальная сверка целостности эссе (ИИ)...")
                    let outline = EssayOutlineReviewService.buildOutline(
                        arc: result.arc, report: report, transcript: transcript)
                    if let review = await EssayOutlineReviewService().review(
                        outlineText: outline.text, concept: concept, llm: container) {
                        // Отмена (сброс/новый запуск) не должна доходить до персиста ревью
                        // и перерендера: экранное состояние уже принадлежит новому запуску.
                        if Task.isCancelled { return }
                        self.currentProject?.essayReviewRating = review.rating
                        self.currentProject?.essayReviewNotes = String(review.reasoning.prefix(500))
                        if let project = self.currentProject {
                            try? await self.filmProjectService.saveProject(project)
                        }
                        Self.log("essay review: rating \(review.rating), fixes proposed \(review.fixes.count)")
                        if review.rating < EssayOutlineReviewService.acceptThreshold,
                           let fixedArc = EssayOutlineReviewService.applyFixes(
                            review.fixes, to: result.arc, outline: outline,
                            actBudgets: report.actBudgets, transcript: transcript) {
                            Self.log("essay review: applying fixes, rebuilding once")
                            startLongformRebuild(
                                concept: concept,
                                existingArc: fixedArc,
                                settings: settings,
                                initialStep: "Перерендер с правками AI-режиссёра...",
                                errorPrefix: "Ошибка перерендера эссе")
                            return
                        }
                    }
                    // review() глотает отмену задачи и молча возвращает nil — тогда хвост
                    // задачи не должен затаптывать phase нового запуска финальными мутациями.
                    if Task.isCancelled { return }
                }
                self.phase = .buildingLongform(fraction: 1.0, step: "Эссе готово!")
                self.phase = .longformResults
            } catch is CancellationError {
                // A reset or a new render explicitly cancels this task. Do not
                // replace the new screen state with a spurious export error.
                return
            } catch {
                if Task.isCancelled { return }
                self.errorMessage = "Ошибка монтажа длинного ролика: \(error.localizedDescription)"
                // Возвращаем пользователя к выбору темы, а не в пустой DropZone
                self.phase = .selectingLongformConcept
            }
        }
    }

    /// Возврат к выбору темы для текущего фильма без повторной обработки видео и Whisper
    func chooseAnotherConcept() {
        self.longformResult = nil
        self.selectedConcept = nil
        self.phase = .selectingLongformConcept
    }

    /// Повторный запуск генерации альтернативных тем с помощью нейросети Director
    func regenerateThematicConcepts(modelManager: ModelManager) async {
        guard let transcript = storedTranscript else { return }
        let effectiveTitle = detectedMovie?.title ?? job?.effectiveTitle ?? "Фильм"
        let overview = detectedMovie?.overview
        let thematicService = LongformThematicService()

        do {
            let freshAnalysis = try await thematicService.discoverThematicAnalysis(
                from: transcript,
                movieTitle: effectiveTitle,
                movieOverview: overview,
                genres: detectedMovie?.genres ?? [],
                modelManager: modelManager
            )
            self.thematicAnalysis = freshAnalysis
            self.thematicReasoning = freshAnalysis.aiReasoning
            self.discoveredConcepts = freshAnalysis.allConcepts
            self.selectedConcept = freshAnalysis.primaryConcept
            self.currentProject?.thematicAnalysis = freshAnalysis
            self.currentProject?.discoveredConcepts = freshAnalysis.allConcepts
            self.currentProject?.selectedConcept = freshAnalysis.primaryConcept
            if let project = self.currentProject {
                try? await filmProjectService.saveProject(project)
            }
        } catch {
            Self.log("regenerateThematicConcepts failed: \(error.localizedDescription)")
        }
    }

    func cancelLongformSelection() {
        if self.longformResult != nil {
            // Если эссе уже было собрано ранее, просто возвращаемся к просмотру результата
            self.phase = .longformResults
        } else {
            self.thematicAnalysis = nil
            self.thematicReasoning = nil
            self.discoveredConcepts = []
            self.selectedConcept = nil
            cleanUpTempInput()
            self.phase = .empty
        }
    }

    func resetLongform() {
        self.longformResult = nil
        self.thematicAnalysis = nil
        self.thematicReasoning = nil
        self.selectedConcept = nil
        self.storedTranscript = nil
        self.discoveredConcepts = []
        self.detectedMovie = nil
        cleanUpTempInput()
        self.phase = .empty
    }

    /// Запускает генерацию вирусных вертикальных Shorts из текущего загруженного фильма,
    /// повторно используя готовую транскрипцию Whisper без дублирования расшифровки.
    func generateShortsFromCurrentMovie(modelManager: ModelManager, settings: AppSettings) {
        guard let currentJob = job, let transcript = storedTranscript ?? currentProject?.transcript else { return }
        cleanupClipTempFiles()
        self.clips = []
        self.variants = []
        self.pipelineError = nil
        self.phase = .findingMoments

        pipelineTask = Task {
            await continueShortsPipeline(
                job: currentJob,
                transcript: transcript,
                movie: self.detectedMovie ?? self.currentProject?.tmdbMetadata,
                modelManager: modelManager,
                settings: settings
            )
        }
    }

    // MARK: - Single-video flow (unchanged behaviour)

    private func processSingleVideo(job newJob: VideoJob, modelManager: ModelManager, settings: AppSettings) async {
        guard let engine = modelManager.engine else {
            errorMessage = "The model is still getting ready — give it a moment, then drop the video again."
            return
        }

        job = newJob
        variants = []
        detectedLanguage = nil
        phase = .processing

        do {
            let result = try await GemmaService.generate(
                job: newJob,
                engine: engine,
                languageOverride: settings.languageOverride,
                styleExamples: settings.styleExamples)
            variants = result.variants
            detectedLanguage = result.detectedLanguage
            phase = .results
        } catch {
            errorMessage = "Couldn't generate posts for that video. \(error.localizedDescription)"
            job = nil
            phase = .empty
        }
    }

    // MARK: - Pre-cut short flow (ready-made short, no moment-finding)

    private func processPrecutShort(job: VideoJob, modelManager: ModelManager, settings: AppSettings) async {
        cleanupClipTempFiles()
        self.job = job
        clips = []
        variants = []
        pipelineError = nil

        let needsTranscription = settings.transcriptionEnabled

        // If transcription is disabled, open the editor INSTANTLY!
        if needsTranscription {
            phase = .transcribing
        } else {
            phase = .shortsResults
        }

        pipelineTask = Task {
            do {
                // 1. Transcribe (for subtitle segments + captioning).
                let transcript: Transcript?
                if needsTranscription {
                    let identity = self.detectedMovie ?? self.currentProject?.tmdbMetadata
                    let rawTranscript = try await transcription.transcript(
                        for: job.url, languageHint: settings.languageOverride,
                        modelCacheDir: settings.workingDirectory?.appendingPathComponent("huggingface"),
                        initialPrompt: Self.whisperInitialPrompt(for: identity))
                    // LLM-правка подозрительных сегментов до создания клипа и подписей
                    transcript = await correctedTranscriptIfPossible(
                        rawTranscript, videoURL: job.url, identity: identity, modelManager: modelManager,
                        languageHint: settings.languageOverride)
                } else {
                    transcript = nil
                }
                let captionLanguage: String? = transcript.flatMap { $0.contentLanguage ?? $0.language }

                try Task.checkCancellation()

                // 2. Create one clip from the full video (skips moment-finding).
                let segs = transcript.map { t in
                    t.segments.map { SubtitleSegment(
                        start: $0.start, end: $0.end, text: $0.text.trimmed, words: $0.words) }
                } ?? []
                let candidate = ClipCandidate(
                    start: 0, end: job.durationSeconds, why: "", hook: "", overlay: "")
                var appearance = settings.subtitleAppearance
                // Force premium cinema styling (override old saved defaults)
                appearance.fontChoiceRaw = SubtitleAppearance.FontChoice.russoOne.rawValue
                appearance.maxWordsPerCaption = 2
                appearance.textBorderWidth = 3.5
                appearance.fontSizeScale = 0.085
                appearance.moodProfile = candidate.mood
                let clip = ShortClip(
                    candidate: candidate,
                    transcriptSlice: transcript?.fullText ?? "",
                    subtitleSegments: segs,
                    sourceMetadata: job.sourceMetadata,
                    overlayEnabled: settings.burnHookOverlay,
                    reframeEnabled: false,
                    burnSubtitles: needsTranscription && settings.burnSubtitles,
                    subtitleAppearance: appearance,
                    watermarkEnabled: settings.watermarkEnabled,
                    watermarkText: settings.watermarkText,
                    watermarkAppearance: settings.watermarkAppearance,
                    promoOverlayEnabled: settings.promoOverlayEnabled,
                    promoCode: settings.promoCode,
                    promoDurationSeconds: settings.promoDurationSeconds)

                clip.clipJob = job
                clip.isLandscape = await VerticalReframer.isLandscape(url: job.url)
                clip.antiCopyrightEnabled = settings.antiCopyrightEnabled
                clip.antiCopyrightPreset = settings.antiCopyrightPreset
                clip.antiCopyrightConfig = settings.antiCopyrightPreset.config
                clip.backgroundMusicEnabled = false

                // Instant title & year extraction from source metadata
                if let meta = job.sourceMetadata {
                    let sourceText = [meta.title, meta.description].filter { !$0.trimmed.isEmpty }.joined(separator: " ")
                    if let guess = CinemaContentGenerator.movieTitleGuess(from: sourceText) {
                        clip.detectedMovieTitle = guess.title
                        clip.detectedMovieYear = guess.year ?? ""
                    }
                }

                clips = [clip]

                // Switch phase to results as soon as clip is created
                phase = .shortsResults

                // 3. Caption via the copywriter model (only when transcription ran).
                if needsTranscription {
                    clip.stage = .captioning
                    do {
                        let result = try await ClipRenderingService.generateCaption(
                            clip: clip, modelManager: modelManager, settings: settings,
                            transcriptLanguage: captionLanguage)
                        clip.applyGeneratedCopy(result, detectedLanguage: result.detectedLanguage)
                        saveProcessedRecord(for: clip, settings: settings)
                    } catch {
                        Self.log("precut caption fallback: \(error.localizedDescription)")
                        clip.applyGeneratedCopy(
                            fallbackGeneration(for: clip, language: captionLanguage),
                            detectedLanguage: captionLanguage)
                        saveProcessedRecord(for: clip, settings: settings)
                    }
                } else {
                    clip.applyGeneratedCopy(
                        fallbackGeneration(for: clip, language: captionLanguage),
                        detectedLanguage: captionLanguage)
                }

                clip.stage = .ready

                // 4. Auto-apply cinema metadata in the background so editor is not blocked.
                Task {
                    await self.applyCinemaContentForGeneratedClip(
                        clip: clip, movie: nil, modelManager: modelManager,
                        language: captionLanguage, settings: settings)
                }

                Self.log("precut short ready — \(job.durationLabel), language=\(captionLanguage ?? "?")")

            } catch is CancellationError {
                cleanupClipTempFiles()
                clips = []
                self.job = nil
                cleanUpTempInput()
                phase = .empty
            } catch {
                if Self.isMetadataPermissionError(error) {
                    Self.log("ignoring metadata permission error: \(error.localizedDescription)")
                } else {
                    pipelineError = error.localizedDescription
                    errorMessage = "Couldn't process that short. \(error.localizedDescription)"
                    self.job = nil
                    clips = []
                    cleanUpTempInput()
                    phase = .empty
                }
            }
        }
    }



    // MARK: - Shorts flow (long video → moment-finding → clips)

    private func startShortsPipeline(job newJob: VideoJob, modelManager: ModelManager, settings: AppSettings) {
        cleanupClipTempFiles()
        job = newJob
        clips = []
        variants = []
        pipelineError = nil
        phase = .transcribing

        pipelineTask = Task {
            await self.runShortsPipeline(job: newJob, modelManager: modelManager, settings: settings)
        }
    }

    func regenerateShorts(modelManager: ModelManager, settings: AppSettings) {
        guard let currentJob = job else { return }
        startShortsPipeline(job: currentJob, modelManager: modelManager, settings: settings)
    }

    private func runShortsPipeline(job: VideoJob, modelManager: ModelManager, settings: AppSettings) async {
        let pipelineStart = Date()
        progressTracker.reset(totalVideoDuration: job.durationSeconds)
        Self.log("pipeline start — copywriter=\(settings.copywriterModel.rawValue)")
        do {
            // 0. Stage 1: Identify movie & ratings (0% -> 5%)
            let initialCandidate = job.effectiveTitle
            var movie = self.detectedMovie ?? self.currentProject?.tmdbMetadata
            if movie == nil {
                movie = await movieMetadata.resolveMovie(
                    filename: initialCandidate,
                    sourceTitle: job.sourceMetadata?.title,
                    apiKey: settings.tmdbAPIKey)
                self.detectedMovie = movie
            }
            if let movie {
                progressTracker.updateMovieDetection(
                    title: movie.title,
                    year: movie.year,
                    imdb: movie.imdbRating,
                    rottenTomatoes: movie.rottenTomatoesScore)
            }

            // 1. Stage 2: Transcript (5% -> 45%)
            let transcript: Transcript
            if let cached = self.storedTranscript ?? self.currentProject?.transcript {
                // Санитайзер и для кэша: legacy-проекты могли сохраниться до появления чистки
                transcript = await sanitizeTranscriptIfNeeded(
                    cached, videoURL: job.url, languageHint: settings.languageOverride)
                self.storedTranscript = transcript
                Self.log("Using cached transcript for shorts: \(transcript.segments.count) segments")
            } else {
                phase = .transcribing
                progressTracker.startTranscription(totalSeconds: job.durationSeconds)
                let t0 = Date()
                let rawTranscript = try await transcription.transcript(
                    for: job.url, languageHint: settings.languageOverride,
                    modelCacheDir: settings.workingDirectory?.appendingPathComponent("huggingface"),
                    initialPrompt: Self.whisperInitialPrompt(for: movie)) { @Sendable [weak self] sec in
                        Task { @MainActor in
                            self?.progressTracker.updateTranscriptionProgress(processedSeconds: sec)
                        }
                    }
                // LLM-правка подозрительных сегментов до кэширования и поиска моментов
                transcript = await correctedTranscriptIfPossible(
                    rawTranscript, videoURL: job.url, identity: movie, modelManager: modelManager,
                    languageHint: settings.languageOverride)
                self.storedTranscript = transcript
                self.currentProject?.transcript = transcript
                if let project = self.currentProject {
                    try? await filmProjectService.saveProject(project)
                }
                Self.log("transcript ready in \(Self.elapsed(since: t0)) — whisper=\(transcript.language ?? "?")")
            }
            // Trust the language of the actual text over Whisper's 30s auto-detect.
            let captionLanguage = transcript.contentLanguage ?? transcript.language
            progressTracker.updateTranscriptionProgress(processedSeconds: job.durationSeconds)
            try Task.checkCancellation()

            // 1.5. If movie was not detected from filename, use transcript sample with AI + TMDB
            if movie == nil {
                await modelManager.prepareDirectorIfNeeded()
                let sampleText = transcript.segments.prefix(60).map(\.text).joined(separator: " ")
                if let detected = await modelManager.momentFinder.detectMovieFromMetadata(
                    title: job.sourceMetadata?.title ?? initialCandidate,
                    description: sampleText,
                    language: captionLanguage) {
                    if !detected.title.isEmpty {
                        let q = CinemaContentGenerator.MovieSearchQuery(
                            title: detected.title,
                            year: detected.year.isEmpty ? nil : detected.year)
                        if let candidates = try? await TMDBService(apiKey: settings.tmdbAPIKey).searchMovies(by: q.title, year: q.year),
                           let best = candidates.first {
                            movie = await movieMetadata.enrichMovieIdentity(movie: best)
                        } else {
                            movie = MovieIdentity(
                                id: detected.title,
                                title: detected.title,
                                originalTitle: nil,
                                year: detected.year,
                                imdbRating: nil,
                                rottenTomatoesScore: nil,
                                posterURL: nil,
                                backdropURL: nil,
                                overview: "",
                                characters: [],
                                director: nil,
                                genres: [])
                        }
                        self.detectedMovie = movie
                        if let m = movie {
                            progressTracker.updateMovieDetection(
                                title: m.title,
                                year: m.year,
                                imdb: m.imdbRating,
                                rottenTomatoes: m.rottenTomatoesScore)
                        }
                    }
                }
            }

            // 2. Stage 3 & 4: Поиск кульминационных моментов и нарезка Shorts
            await continueShortsPipeline(
                job: job,
                transcript: transcript,
                movie: movie,
                modelManager: modelManager,
                settings: settings
            )
        } catch is CancellationError {
            cleanupClipTempFiles()
            clips = []
            self.job = nil
            cleanUpTempInput()
            phase = .empty
        } catch {
            pipelineError = error.localizedDescription
            errorMessage = "Couldn't make shorts from that video. \(error.localizedDescription)"
            self.job = nil
            clips = []
            cleanUpTempInput()
            phase = .empty
        }
    }

    private func continueShortsPipeline(
        job: VideoJob,
        transcript: Transcript,
        movie: MovieIdentity?,
        modelManager: ModelManager,
        settings: AppSettings
    ) async {
        let pipelineStart = Date()
        let captionLanguage = transcript.contentLanguage ?? transcript.language ?? settings.languageOverride ?? "en"

        // Stage 3: Find narrative & character arcs (45% -> 65%)
        phase = .findingMoments
        progressTracker.startStoryAnalysis()
        let t1 = Date()
        await modelManager.prepareDirector(profile: settings.copywriterModel.directorProfile)
        Self.log("director ready in \(Self.elapsed(since: t1)) — \(settings.copywriterModel.directorProfile.displayName)")

        let movieTitle = movie?.title ?? job.fileName
        let useInlineCaptions = settings.copywriterModel.usesInlineCaptions

        // Scene detection — analyze video for scene boundaries or use cached scenes
        var sceneMap: String?
        var scenes: [DetectedScene] = currentProject?.scenes ?? []
        if scenes.isEmpty {
            do {
                scenes = try await SceneDetectionService.detectScenes(in: job.url)
                currentProject?.scenes = scenes
                if let project = currentProject {
                    try? await filmProjectService.saveProject(project)
                }
                Self.log("scene detection: found \(scenes.count) scenes")
            } catch {
                Self.log("scene detection skipped: \(error.localizedDescription)")
            }
        } else {
            Self.log("scene detection: using \(scenes.count) cached scenes")
        }

        if scenes.count > 1 {
            sceneMap = SceneDetectionService.formatForPrompt(
                scenes: scenes, transcriptDuration: job.durationSeconds)
        }

        let isComedy: Bool = {
            switch settings.cinemaGenreMode {
            case .comedy:
                return true
            case .drama:
                return false
            case .auto:
                return movie?.isComedy ?? false
            }
        }()

        do {
            let t2 = Date()
            let candidates = try await modelManager.momentFinder.findMoments(
                transcript: transcript.srtLike(),
                includeCaptions: useInlineCaptions,
                language: captionLanguage,
                styleExamples: settings.styleExamples,
                videoTitle: movieTitle,
                videoDescription: movie?.overview ?? (job.sourceMetadata?.description ?? ""),
                sceneMap: sceneMap,
                isComedy: isComedy)
            
            self.currentProject?.candidates = candidates
            if let project = self.currentProject {
                try? await filmProjectService.saveProject(project)
            }

            progressTracker.updateStoryAnalysis(fraction: 1.0, arcFound: candidates.first?.overlay)
            Self.log("found \(candidates.count) moment(s) in \(Self.elapsed(since: t2)), captions inline=\(useInlineCaptions), isComedy=\(isComedy)")
            try Task.checkCancellation()

            // Seed cards; they fill in as each clip is cut + captioned.
            clips = candidates.map { candidate in
                let clipStart = candidate.start
                let clipEnd = candidate.end
                
                var mappedSegs: [SubtitleSegment] = []
                if let cSegs = candidate.segments, cSegs.count > 1 {
                    var timelineOffset: Double = 0
                    for cSeg in cSegs.sorted(by: { $0.start < $1.start }) {
                        let inside = transcript.segments.filter { $0.end > cSeg.start && $0.start < cSeg.end }
                        for seg in inside {
                            let sStart = max(0, seg.start - cSeg.start) + timelineOffset
                            let sEnd = max(sStart, seg.end - cSeg.start) + timelineOffset
                            let wordTimings = seg.words.map {
                                WordTimestamp(
                                    word: $0.word,
                                    start: max(0, $0.start - cSeg.start) + timelineOffset,
                                    end: max(0, $0.end - cSeg.start) + timelineOffset
                                )
                            }
                            mappedSegs.append(SubtitleSegment(start: sStart, end: sEnd, text: seg.text.trimmed, words: wordTimings))
                        }
                        timelineOffset += (cSeg.end - cSeg.start)
                    }
                } else {
                    mappedSegs = transcript.segments
                        .filter { $0.end > clipStart && $0.start < clipEnd }
                        .map { seg in
                            let wordTimings = seg.words.map {
                                WordTimestamp(word: $0.word, start: max(0, $0.start - clipStart), end: max(0, $0.end - clipStart))
                            }
                            return SubtitleSegment(
                                start: max(0, seg.start - clipStart),
                                end: max(0, seg.end - clipStart),
                                text: seg.text.trimmed,
                                words: wordTimings
                            )
                        }
                }
                
                var appearance = SubtitleAppearance.cinemaPremium
                if let candidateMood = candidate.mood {
                    appearance.moodProfile = candidateMood
                } else if isComedy {
                    appearance.moodProfile = CinematicMoodProfile(mood: .eccentricComedy)
                }
                let newClip = ShortClip(
                    candidate: candidate,
                    transcriptSlice: transcript.slice(start: clipStart, end: clipEnd),
                    subtitleSegments: mappedSegs,
                    sourceMetadata: job.sourceMetadata,
                    overlayEnabled: false,
                    reframeEnabled: true,
                    burnSubtitles: true,
                    subtitleAppearance: appearance,
                    watermarkEnabled: settings.watermarkEnabled,
                    watermarkText: settings.watermarkText,
                    watermarkAppearance: settings.watermarkAppearance,
                    promoOverlayEnabled: false,
                    promoCode: "",
                    promoDurationSeconds: 0)
                newClip.antiCopyrightEnabled = settings.antiCopyrightEnabled
                newClip.antiCopyrightPreset = settings.antiCopyrightPreset
                newClip.antiCopyrightConfig = settings.antiCopyrightPreset.config
                newClip.backgroundMusicEnabled = false
                newClip.descriptionMode = .movie
                let m = self.detectedMovie ?? movie
                if let m {
                    newClip.detectedMovieTitle = m.title
                    newClip.detectedMovieYear = m.year
                    newClip.imdbRating = m.imdbRating
                    newClip.rottenTomatoesScore = m.rottenTomatoesScore
                    let channel = settings.telegramChannelId.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !channel.isEmpty {
                        newClip.overlayText = "🍿 Название в Telegram: \(channel)"
                    }
                }
                return newClip
            }
            phase = .shortsResults

            // Free Director LLM and WhisperKit heavy weights before batch rendering
            // to reclaim RAM/VRAM and avoid memory spikes/OOM during video export.
            modelManager.freeDirectorIfMemoryTight()
            if !modelManager.canKeepBothResident {
                transcription.unload()
            }

            // Stage 4: Cut, then caption, each clip in turn (65% -> 100%)
            progressTracker.startRendering(totalClips: clips.count)

            for (index, clip) in clips.enumerated() {
                try Task.checkCancellation()
                progressTracker.updateRenderingProgress(
                    clipIndex: index,
                    totalClips: clips.count,
                    clipName: clip.candidate.overlay.isEmpty ? "Эдит \(index + 1)" : clip.candidate.overlay)
                do {
                    let tCut = Date()
                    try await ClipRenderingService.renderAndCaption(
                        clip: clip,
                        jobURL: job.url,
                        transcript: transcript,
                        captionLanguage: captionLanguage,
                        modelManager: modelManager,
                        settings: settings,
                        transcription: transcription
                    )
                    await self.applyCinemaContentForGeneratedClip(
                        clip: clip,
                        movie: self.detectedMovie ?? movie,
                        modelManager: modelManager,
                        language: captionLanguage,
                        settings: settings
                    )
                    saveProcessedRecord(for: clip, settings: settings)
                    Self.log("clip \(index + 1)/\(clips.count) ready in \(Self.elapsed(since: tCut))")
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    clip.stage = .failed(error.localizedDescription)
                    Self.log("clip \(index + 1)/\(clips.count) failed: \(error.localizedDescription)")
                    
                    // Fallback captioning
                    Self.log("clip \(index + 1)/\(clips.count) caption fallback due to failure: \(error.localizedDescription)")
                    clip.applyGeneratedCopy(
                        fallbackGeneration(for: clip, language: captionLanguage),
                        detectedLanguage: captionLanguage)
                    saveProcessedRecord(for: clip, settings: settings)
                }
            }
            // Filter out failed clips or clips that produced no clipJob (Task 1.2)
            clips.removeAll { clip in
                if case .failed = clip.stage { return true }
                return clip.clipJob == nil
            }
            progressTracker.finish()
            Self.log("pipeline done — \(clips.count) clip(s) in \(Self.elapsed(since: pipelineStart)) total")
        } catch is CancellationError {
            cleanupClipTempFiles()
            clips = []
            phase = .empty
        } catch {
            pipelineError = error.localizedDescription
            errorMessage = "Couldn't make shorts from that video. \(error.localizedDescription)"
            clips = []
            phase = .empty
        }
    }

    private let sourceVideoRetrimmer: SourceVideoRetrimmingProtocol = SourceVideoRetrimmer()

    /// Retrims an existing short clip by adjusting its [newMovieStart ... newMovieEnd] boundaries
    /// in the source movie timeline, updating candidate coordinates, re-projecting subtitles,
    /// cutting the new video segment, and updating the player asset.
    @discardableResult
    func retrimClipFromMovie(clip: ShortClip, newMovieStart: Double, newMovieEnd: Double) async throws -> URL {
        guard let sourceURL = job?.url ?? currentProject?.sourceMovieURL else {
            throw NSError(domain: "shortcast", code: 404, userInfo: [NSLocalizedDescriptionKey: "Исходный файл фильма не найден."])
        }
        let transcript = storedTranscript ?? currentProject?.transcript ?? Transcript(segments: [], language: "ru")
        return try await sourceVideoRetrimmer.retrimFromMovie(
            clip: clip,
            sourceMovieURL: sourceURL,
            transcript: transcript,
            newMovieStart: newMovieStart,
            newMovieEnd: newMovieEnd
        )
    }

    /// Uses the on-device model to read the film title + year out of the source
    /// metadata, storing them on the clip and defaulting the burned hook to
    /// "Title (Year)". Best-effort: silently no-ops if nothing is identified.
    private func detectAndApplyMovie(for clip: ShortClip, modelManager: ModelManager, language: String?) async {
        guard let meta = clip.sourceMetadata,
              !(meta.title.trimmed.isEmpty && meta.description.trimmed.isEmpty) else { return }

        await modelManager.prepareDirectorIfNeeded()
        guard let detected = await modelManager.momentFinder.detectMovieFromMetadata(
            title: meta.title, description: meta.description, language: language) else { return }

        clip.detectedMovieTitle = detected.title
        clip.detectedMovieYear = detected.year
        let titleYear = detected.year.isEmpty ? detected.title : "\(detected.title) (\(detected.year))"
        Self.log("detected movie: \(titleYear)")
    }

    /// Full cinema pipeline for generated shorts and precut YouTube Shorts:
    /// detects/applies the film metadata (TMDB + on-device AI model fallback),
    /// then applies the viral cinema hook, description, and hashtags automatically
    /// for TikTok, Instagram Reels, and YouTube Shorts.
    private func applyCinemaContentForGeneratedClip(
        clip: ShortClip,
        movie: MovieIdentity?,
        modelManager: ModelManager,
        language: String?,
        settings: AppSettings
    ) async {
        let meta = clip.sourceMetadata
        var sourceText = [meta?.title, meta?.description]
            .compactMap { $0?.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if sourceText.isEmpty && !clip.transcriptSlice.trimmed.isEmpty {
            sourceText = clip.transcriptSlice.trimmed
        }

        var query: CinemaContentGenerator.MovieSearchQuery?

        // 1. If movie was resolved, use its title and year directly
        let effectiveTitle = (movie?.title ?? clip.detectedMovieTitle).trimmed
        let effectiveYear = (movie?.year ?? clip.detectedMovieYear).trimmed
        if !effectiveTitle.isEmpty {
            query = CinemaContentGenerator.MovieSearchQuery(
                title: effectiveTitle,
                year: effectiveYear.isEmpty ? nil : effectiveYear)
        }

        // 2. Try regex title guessing
        if query == nil, !sourceText.isEmpty {
            query = CinemaContentGenerator.movieTitleGuess(from: sourceText)
        }

        // 3. Fallback to AI model
        if query == nil || (query?.year ?? "").isEmpty {
            await modelManager.prepareDirectorIfNeeded()
            if let detected = await modelManager.momentFinder.detectMovieFromMetadata(
                title: meta?.title ?? "", description: meta?.description ?? sourceText, language: language) {
                let title = detected.title.isEmpty ? (query?.title ?? "") : detected.title
                let year = detected.year.isEmpty ? (query?.year ?? "") : detected.year
                if !title.isEmpty {
                    query = CinemaContentGenerator.MovieSearchQuery(
                        title: title,
                        year: year.isEmpty ? nil : year)
                }
            }
        }

        guard let searchQuery = query, !searchQuery.title.trimmed.isEmpty else {
            Self.log("applyCinemaContentForGeneratedClip: could not resolve movie title")
            return
        }

        Self.log("applyCinemaContentForGeneratedClip: querying TMDB & generating viral content for \"\(searchQuery.title)\" \(searchQuery.year ?? "")")

        let result = await CinemaContentGenerator.generate(
            query: searchQuery,
            sourceText: sourceText,
            tmdbAPIKey: settings.tmdbAPIKey,
            descriptionMode: .movie,   // show the movie synopsis in the description
            textAd: settings.textAdEnabled,
            candidateHook: clip.candidate.hook,
            candidateSummary: clip.candidate.why,
            transcriptSlice: clip.transcriptSlice,
            // LLM-хуки из вариантов клипа (per-network) — шаблоны берут их в приоритете над candidateHook
            llmHooks: Dictionary(uniqueKeysWithValues: clip.variants.map { ($0.platform, $0.hook) }.filter { !$0.1.trimmed.isEmpty }),
            sceneDescriptionProvider: nil,
            fallbackMovieProvider: {
                await modelManager.prepareDirectorIfNeeded()
                return await modelManager.momentFinder.inferMovie(query: searchQuery, sourceText: sourceText)
            })

        guard !result.content.isEmpty else { return }

        // Store the detected title/year so the manual editor field is pre-filled.
        clip.detectedMovieTitle = result.query.title
        clip.detectedMovieYear = result.query.year ?? ""
        clip.descriptionMode = .movie

        CinemaContentGenerator.apply(
            content: result.content,
            to: clip,
            replaceHook: true,       // write the cinema hook into variant.hook + overlayText
            saveToHistory: false,
            settings: nil)

        Self.log("applyCinemaContentForGeneratedClip: successfully applied viral cinema content for \"\(result.query.title)\" (\(result.query.year ?? ""))")
    }





    private func fallbackGeneration(for clip: ShortClip, language: String?) -> GenerationResult {
        let hook = clip.sourceMetadata?.title.trimmed ?? ""
        let summary = clip.sourceMetadata?.description.trimmed ?? ""
        let variants = SocialPlatform.allCases.map {
            PostVariant(platform: $0, hook: hook, summary: summary, hashtags: [], pinnedComment: "")
        }
        return GenerationResult(variants: variants, detectedLanguage: language)
    }

    /// macOS creates `.metadata` sidecar files (CoreSpotlight) and CoreML cache
    /// files that the app often can't delete. These permission errors are system-
    /// level, not app-level — ignore them gracefully.
    private static func isMetadataPermissionError(_ error: Error) -> Bool {
        let msg = error.localizedDescription.lowercased()
        return msg.contains(".metadata") || msg.contains("coremldata")
    }

    func cancelPipeline() {
        pipelineTask?.cancel()
    }

    private func copyInputIntoWorkingDirectory(_ url: URL, settings: AppSettings) throws -> URL {
        guard url.isFileURL else { return url }

        guard let workDir = settings.workingDirectory else {
            throw InputCopyError.missingWorkingDirectory
        }

        // Downloads are already written into the user-selected output folder.
        // When that folder is the working folder (the default), copying the
        // complete Short again only delays the edit and wastes disk space.
        let canonicalInput = url.standardizedFileURL.path
        let canonicalWorkDir = workDir.standardizedFileURL.path
        if canonicalInput.hasPrefix(canonicalWorkDir + "/") {
            return url
        }
        let didAccessInput = url.startAccessingSecurityScopedResource()
        let didAccessWorkDir = workDir.startAccessingSecurityScopedResource()
        defer {
            if didAccessInput { url.stopAccessingSecurityScopedResource() }
            if didAccessWorkDir { workDir.stopAccessingSecurityScopedResource() }
        }

        let inputDir = workDir.appendingPathComponent("input", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: inputDir, withIntermediateDirectories: true)
            let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
            let originalName = url.deletingPathExtension().lastPathComponent
            let copy = inputDir.appendingPathComponent("\(originalName).\(ext)")
            if FileManager.default.fileExists(atPath: copy.path) {
                try? FileManager.default.removeItem(at: copy)
            }
            try FileManager.default.copyItem(at: url, to: copy)
            tempInputURLs.insert(copy)
            return copy
        } catch {
            throw InputCopyError.failed(error.localizedDescription)
        }
    }

    // MARK: - Timing logs (os_log; видны в Console.app и `log stream`)

    nonisolated static func log(_ message: String) {
        pipelineLogger.notice("\(message, privacy: .public)")
    }

    /// Formatted seconds elapsed between two dates (defaults `to` = now).
    nonisolated static func elapsed(since start: Date, to end: Date = Date()) -> String {
        String(format: "%.1fs", end.timeIntervalSince(start))
    }

    // MARK: - Reset

    /// Returns to the empty drop state and cleans up temp files.
    func startOver() {
        pipelineTask?.cancel()
        cleanupClipTempFiles()
        job = nil
        variants = []
        clips = []
        detectedLanguage = nil
        publishReport = nil
        publishError = nil
        errorMessage = nil
        pipelineError = nil
        cleanUpTempInput()
        phase = .empty
    }

    private func cleanupClipTempFiles() {
        for clip in clips {
            if let url = clip.clipJob?.url {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func cleanUpTempInput() {
        for url in tempInputURLs {
            // Сохраняем кэш нормализованных видео
            if url.lastPathComponent.hasPrefix("shortcast-normalized-") {
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
        tempInputURLs.removeAll()
    }

    func cleanUpOrphanedInputFiles(settings: AppSettings) {
        guard let workDir = settings.workingDirectory else { return }
        let inputDir = workDir.appendingPathComponent("input", isDirectory: true)
        let didAccess = workDir.startAccessingSecurityScopedResource()
        defer { if didAccess { workDir.stopAccessingSecurityScopedResource() } }

        guard let contents = try? FileManager.default.contentsOfDirectory(at: inputDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in contents {
            // Сохраняем кэш нормализованных видео (удаляем только если старше 7 дней)
            if url.lastPathComponent.hasPrefix("shortcast-normalized-") {
                let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                if Date().timeIntervalSince(modDate) < 7 * 86400 {
                    continue
                }
            }
            if !tempInputURLs.contains(url) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Publishing (single-video flow)

    func publish(settings: AppSettings) async {
        guard let job, !isPublishing else { return }
        publishError = nil
        publishReport = nil
        isPublishing = true
        defer { isPublishing = false }

        let client = UploadPostClient(
            apiKey: settings.apiKey,
            profileName: settings.profileName)
        do {
            var videoURL = job.url
            var isWatermarked = false

            if settings.watermarkFullVideoEnabled && !settings.watermarkText.isEmpty {
                let wmURL = try await WatermarkRenderer.render(
                    videoURL: job.url,
                    text: settings.watermarkText,
                    appearance: settings.watermarkAppearance)
                videoURL = wmURL
                isWatermarked = true
            }

            defer {
                if isWatermarked { try? FileManager.default.removeItem(at: videoURL) }
            }

            publishReport = try await client.publish(
                videoURL: videoURL,
                variants: variants,
                tiktokAsDraft: settings.tiktokAsDraft)
        } catch {
            publishError = error.localizedDescription
        }
    }

    func dismissPublishResult() {
        publishReport = nil
        publishError = nil
    }

    // MARK: - Publishing (shorts flow)

    var approvedReadyCount: Int {
        clips.filter { $0.isApproved && $0.isReadyToPublish }.count
    }

    /// Publishes every approved, ready clip in turn. Each clip keeps its own
    /// status, so a partial batch is reflected per card. Stops early if a clip
    /// hits the Upload-Post monthly limit.
    func publishAllApproved(settings: AppSettings) async {
        guard !isPublishingAll else { return }
        applyCurrentSubtitleSettings(settings)
        applyCurrentWatermarkSettings(settings)
        applyCurrentPromoSettings(settings)
        isPublishingAll = true
        defer { isPublishingAll = false }

        for clip in clips where clip.isApproved && clip.isReadyToPublish {
            await clip.publish(settings: settings)
            if let error = clip.publishError, error.localizedCaseInsensitiveContains("limit") {
                break
            }
        }
    }

    /// True while "Schedule all" runs.
    private(set) var isSchedulingAll = false

    /// The dates each approved, ready clip would be scheduled to: the first at
    /// `start`, then one every `intervalDays`. Used for the schedule preview.
    func schedulePlan(start: Date, intervalDays: Int) -> [(clip: ShortClip, date: Date)] {
        let cal = Calendar.current
        var date = start
        var plan: [(ShortClip, Date)] = []
        for clip in clips where clip.isApproved && clip.isReadyToPublish {
            plan.append((clip, date))
            date = cal.date(byAdding: .day, value: max(1, intervalDays), to: date) ?? date
        }
        return plan
    }

    /// Schedules every approved, ready clip: the first at `start`, then one every
    /// `intervalDays`. Sequential; stops cleanly on the monthly limit.
    func scheduleAllApproved(start: Date, intervalDays: Int, settings: AppSettings) async {
        guard !isSchedulingAll else { return }
        applyCurrentSubtitleSettings(settings)
        applyCurrentWatermarkSettings(settings)
        applyCurrentPromoSettings(settings)
        isSchedulingAll = true
        defer { isSchedulingAll = false }

        for (clip, date) in schedulePlan(start: start, intervalDays: intervalDays) {
            await clip.publish(settings: settings, scheduledDate: date)
            if let error = clip.publishError, error.localizedCaseInsensitiveContains("limit") {
                break
            }
        }
    }

    // MARK: - Covers & Essay Thumbnail

    /// IDs of clips currently regenerating covers, so each card/row can show its own spinner.
    private(set) var regeneratingCoverClipIDs: Set<UUID> = []
    /// True while the essay YouTube thumbnail is being regenerated.
    private(set) var isRegeneratingEssayThumbnail = false

    /// Заново генерирует обе обложки шортса (9:16 и 1:1) с текущими настройками,
    /// обновляет URL на клипе и сохраняет проект.
    func regenerateCovers(for clip: ShortClip, settings: AppSettings) async {
        guard clip.clipJob != nil, !regeneratingCoverClipIDs.contains(clip.id) else { return }
        let movieTitle = clip.detectedMovieTitle.isEmpty
            ? (detectedMovie?.title ?? job?.effectiveTitle ?? "Фильм")
            : clip.detectedMovieTitle
        regeneratingCoverClipIDs.insert(clip.id)
        defer { regeneratingCoverClipIDs.remove(clip.id) }
        do {
            let generator = ShortsCoverGenerator()
            let covers = try await generator.generateAndSaveCovers(
                clip: clip, movieTitle: movieTitle, settings: settings)
            clip.cover9x16URL = covers.storyCoverURL
            clip.cover1x1URL = covers.feedCoverURL
            await syncClipCoversToProject(clip)
        } catch {
            errorMessage = "Не удалось перегенерировать обложку: \(error.localizedDescription)"
        }
    }

    /// Копирует URL обложек клипа в сохранённого кандидата проекта (поиск по id)
    /// и пишет проект на диск, только если обложки реально появились.
    func syncClipCoversToProject(_ clip: ShortClip) async {
        guard var project = currentProject,
              let index = project.candidates.firstIndex(where: { $0.id == clip.candidate.id })
        else { return }
        let persisted = project.candidates[index]
        guard persisted.cover9x16URL != clip.cover9x16URL || persisted.cover1x1URL != clip.cover1x1URL,
              clip.cover9x16URL != nil || clip.cover1x1URL != nil
        else { return }
        project.candidates[index].cover9x16URL = clip.cover9x16URL
        project.candidates[index].cover1x1URL = clip.cover1x1URL
        currentProject = project
        try? await filmProjectService.saveProject(project)
    }

    /// Заново создаёт кинематографическую обложку YouTube для готового эссе по тем же
    /// актам и концепту. Файл всегда создаётся новый (UUID), а ВСЕ прошлые кадры обложки
    /// (история usedThumbnailTimes + текущий) исключаются из выборки — каждая
    /// перегенерация реально меняет картинку. Прежний файл обложки удаляется после
    /// успеха, проект сохраняется.
    func regenerateEssayThumbnail() async {
        guard !isRegeneratingEssayThumbnail else { return }
        // Защита от lost-update: пока идёт сборка/перерендер эссе, результат будет
        // перезаписан пайплайном — обложку не трогаем, только пишем в лог.
        // (pipelineTask.isCancelled у ЗАВЕРШЁННОЙ задачи тоже false, поэтому
        // живая сборка детектится по фазе, а не по флагу отмены задачи.)
        if case .buildingLongform = phase {
            Self.log("regenerateEssayThumbnail skipped: longform build is still running")
            return
        }
        guard let result = longformResult ?? currentProject?.longformResult else { return }
        // Концепт — из арки САМОГО эссе: перегенерируем обложку этого ролика,
        // а не текущий выбранный концепт проекта (он мог смениться после сборки).
        let concept = result.arc.concept
        // Исходник — файл фильма проекта; job сессии мог указывать на другое видео
        guard let sourceURL = currentProject?.sourceMovieURL ?? job?.url else {
            errorMessage = "Не найден исходный файл фильма — не удалось перегенерировать обложку."
            return
        }
        // Всегда НОВЫЙ UUID-файл — никогда не перезаписываем старую обложку по тому же URL
        let outputURL = result.outputURL
            .deletingLastPathComponent()
            .appendingPathComponent("thumbnail_\(concept.word.lowercased())_\(UUID().uuidString.prefix(6)).jpg")

        isRegeneratingEssayThumbnail = true
        defer { isRegeneratingEssayThumbnail = false }
        do {
            // Общий сервис протагониста: кэш принта героя делится с исходной сборкой
            let generator = LongformThumbnailGenerator(protagonistService: protagonistFaceService)
            // История исключений: все прошлые кадры + текущий кадр обложки
            let excludedTimes = result.usedThumbnailTimes + [result.thumbnailFrameTime].compactMap { $0 }
            let thumbnail = try await generator.generateThumbnail(
                sourceAsset: AVURLAsset(url: sourceURL),
                segments: result.arc.segments,
                concept: concept,
                movieTitle: result.arc.movieTitle,
                outputURL: outputURL,
                excludedTimes: excludedTimes)
            var usedTimes = result.usedThumbnailTimes
            if let previousFrame = result.thumbnailFrameTime { usedTimes.append(previousFrame) }
            usedTimes.append(thumbnail.frameTime)
            let updated = LongformBuildResult(
                outputURL: result.outputURL,
                arc: result.arc,
                metadata: result.metadata,
                duration: result.duration,
                thumbnailURL: thumbnail.url,
                thumbnailFrameTime: thumbnail.frameTime,
                usedThumbnailTimes: usedTimes)
            longformResult = updated
            currentProject?.longformResult = updated
            if let project = currentProject {
                try? await filmProjectService.saveProject(project)
            }
            // Удаляем прежний файл только после успешной генерации и только если это
            // файл обложки нашего пайплайна (никогда не трогаем чужие/переименованные файлы)
            if let oldURL = result.thumbnailURL,
               oldURL != thumbnail.url,
               oldURL.lastPathComponent.hasPrefix("thumbnail_") {
                try? FileManager.default.removeItem(at: oldURL)
            }
        } catch {
            errorMessage = "Не удалось перегенерировать обложку эссе: \(error.localizedDescription)"
        }
    }

    // MARK: - History

    private func saveProcessedRecord(for clip: ShortClip, settings: AppSettings) {
        guard let url = clip.sourceMetadata?.webpageURL else { return }
        let videoID = url.pathComponents.last ?? url.lastPathComponent
        let tiktok = clip.variants.first(where: { $0.platform == .tiktok })
        let record = ProcessedVideoRecord(
            youtubeURL: url,
            videoID: videoID,
            title: clip.sourceMetadata?.title ?? clip.displayTitle,
            dateProcessed: Date(),
            hook: tiktok?.hook ?? "",
            description: tiktok?.summary ?? "",
            hashtags: tiktok?.hashtagLine ?? ""
        )
        var history = settings.processedVideoHistory
        history.append(record)
        settings.processedVideoHistory = history
    }
}

private enum InputCopyError: LocalizedError {
    case missingWorkingDirectory
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .missingWorkingDirectory:
            return "Choose a working folder before adding videos."
        case .failed(let detail):
            return "Couldn't copy that video into the working folder. \(detail)"
        }
    }
}
