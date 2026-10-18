import AVFoundation
import CoreMedia
import Foundation
import MLXLMCommon
import OSLog

/// Реализация координатора сборки длинных видео Shortcast Cinema (SOLID)
final class LongformPipelineCoordinator: LongformPipelineCoordinating, Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "LongformPipelineCoordinator")

    private let director: any LongformNarrativeDirecting
    private let audioMastering: any LongformAudioMasteringProtocol
    private let subtitleRenderer: any LongformSubtitleRenderingProtocol
    private let thumbnailGenerator: any LongformThumbnailGeneratingProtocol
    private let audioLooper: any SeamlessAudioLooping

    init(
        director: any LongformNarrativeDirecting = LongformNarrativeDirector(),
        audioMastering: any LongformAudioMasteringProtocol = LongformAudioMasteringService(),
        subtitleRenderer: any LongformSubtitleRenderingProtocol = LongformSubtitleRenderer(),
        thumbnailGenerator: (any LongformThumbnailGeneratingProtocol)? = nil,
        audioLooper: any SeamlessAudioLooping = SeamlessAudioLoopService.shared,
        protagonistService: ProtagonistFaceService = ProtagonistFaceService()
    ) {
        self.director = director
        self.audioMastering = audioMastering
        self.subtitleRenderer = subtitleRenderer
        // Общий сервис протагониста (кэш принта лица героя) пробрасывается в генератор
        // обложек: сборка и перегенерации делят один кэш — принт строится один раз.
        self.thumbnailGenerator = thumbnailGenerator ?? LongformThumbnailGenerator(protagonistService: protagonistService)
        self.audioLooper = audioLooper
    }

    func buildLongformVideo(
        sourceURL: URL,
        movieTitle: String,
        transcript: Transcript,
        concept: ThematicConcept,
        audioSettings: LongformAudioSettings,
        existingArc: LongformNarrativeArc? = nil,
        cultMoments: [CultMoment] = [],
        workingDirectory: URL? = nil,
        progressHandler: (@Sendable (Double, String) -> Void)? = nil,
        essayLLM: ModelContainer? = nil
    ) async throws -> LongformBuildResult {

        // 1. Построение или переиспользование 4-актной драматургической арки
        var arc: LongformNarrativeArc
        if let existing = existingArc {
            progressHandler?(0.10, "Использование утвержденного монтажа «\(concept.word)»...")
            arc = existing
        } else {
            progressHandler?(0.10, "Режиссура 4-актной арки «\(concept.word)»...")
            arc = try await director.buildArc(
                from: transcript,
                concept: concept,
                movieTitle: movieTitle,
                targetDuration: 780.0,
                cultMoments: cultMoments
            )
        }

        // Тексты эссе пишутся по ГОТОВОМУ монтажу, поэтому стадия идёт после резолва арки
        // и до таймлайна; textsGrounded делает её идемпотентной для перерендеров и правок ревью
        if !arc.textsGrounded {
            progressHandler?(0.16, "Заземление названий актов и интро-реплики по монтажу...")
            arc = await EssayTextGroundingService.apply(
                to: arc,
                transcript: transcript,
                movieTitle: arc.movieTitle,
                llm: essayLLM
            )
        }

        let segments = arc.segments
        guard !segments.isEmpty else {
            throw NSError(domain: "LongformPipeline", code: -1, userInfo: [NSLocalizedDescriptionKey: "Не удалось выделить сегменты для ролика."])
        }

        // 2. Подготовка AVComposition
        progressHandler?(0.25, "Сборка видеокомпозиции 1920x1080...")
        let composition = AVMutableComposition()

        guard let compVideoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compSpeechTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else {
            throw NSError(domain: "LongformPipeline", code: -2, userInfo: [NSLocalizedDescriptionKey: "Ошибка создания дорожек AVComposition."])
        }

        let sourceAsset = AVURLAsset(url: sourceURL)
        let sourceVideoTracks = try await sourceAsset.loadTracks(withMediaType: .video)
        let sourceAudioTracks = try await sourceAsset.loadTracks(withMediaType: .audio)

        guard let sourceVideoTrack = sourceVideoTracks.first else {
            throw NSError(domain: "LongformPipeline", code: -3, userInfo: [NSLocalizedDescriptionKey: "В исходном видео не найдена дорожка видео."])
        }

        let sourceAudioTrack = sourceAudioTracks.first

        // 2. Кинематографический Cold Open (нарастание саундтрека в затемнении)
        let introPadding: Double = audioSettings.coldOpenEnabled ? 2.5 : 0.0
        var insertTime = CMTime(seconds: introPadding, preferredTimescale: 600)
        var timedPhrases: [TimedSubtitlePhrase] = []
        // Счётчики деградации субтитров: печатаются ровно одной `.notice` каждый (см. ниже)
        var projectedPhrases = 0
        var phrasesWithoutWords = 0
        // Из них реплики Whisper, у которых ВСЕ слова легли за границу сцены (дрейф таймингов):
        // до F-фикса они молча исчезали из субтитров, теперь идут символьной веткой фолбэка
        var phrasesStrippedOfAudibleWords = 0
        var touchedWordlessPhrases = 0
        var wordlessClippedPhrases = 0
        var droppedWordlessPhrases = 0
        var sceneCutPoints: [Double] = [introPadding]
        var cutTransitions: [LongformCutTransition] = []
        var actStartTimes: [Double] = []
        let interActGap: Double = 0.8 // Мягкая кинематографическая пауза (дыхание) между актами
        let intraActGap: Double = 0.5 // Мягкая кинематографическая пауза между сценами внутри акта

        // Вставляем нарезанные сцены фильма по актам с кинематографическим разделением
        for (actIndex, act) in arc.acts.enumerated() {
            if actIndex > 0 {
                let prevEnd = insertTime.seconds
                // Добавляем меж-актовую паузу (черный экран, где звучит только фоновая музыка)
                insertTime = CMTimeAdd(insertTime, CMTime(seconds: interActGap, preferredTimescale: 600))
                let nextStart = insertTime.seconds
                cutTransitions.append(LongformCutTransition(
                    sceneEndTime: prevEnd,
                    nextSceneStartTime: nextStart,
                    isInterAct: true
                ))
                sceneCutPoints.append(nextStart)
            }
            let actStartSec = insertTime.seconds
            actStartTimes.append(actStartSec)

            for (segIndex, segment) in act.segments.enumerated() {
                if segIndex > 0 {
                    let prevEnd = insertTime.seconds
                    // Пауза между сценами внутри одного акта (мягкий переход)
                    insertTime = CMTimeAdd(insertTime, CMTime(seconds: intraActGap, preferredTimescale: 600))
                    let nextStart = insertTime.seconds
                    cutTransitions.append(LongformCutTransition(
                        sceneEndTime: prevEnd,
                        nextSceneStartTime: nextStart,
                        isInterAct: false
                    ))
                    sceneCutPoints.append(nextStart)
                }

                let startCM = CMTime(seconds: segment.start, preferredTimescale: 600)
                let durationCM = CMTime(seconds: segment.duration, preferredTimescale: 600)
                let timeRange = CMTimeRange(start: startCM, duration: durationCM)

                try compVideoTrack.insertTimeRange(timeRange, of: sourceVideoTrack, at: insertTime)

                if let sourceAudioTrack {
                    try compSpeechTrack.insertTimeRange(timeRange, of: sourceAudioTrack, at: insertTime)
                }

                let insertedStart = insertTime.seconds

                // Сопоставляем фразы из транскрипта с новым таймлайном
                let matchingSegments = transcript.segments.filter {
                    $0.end > segment.start && $0.start < segment.end
                }
                for s in matchingSegments {
                    // Аффинная проекция реплики ВМЕСТЕ с пословными таймингами: экранная
                    // разбивка держится реальной речи, а не числа символов
                    guard let projected = Self.projectPhrase(
                        s,
                        clip: segment,
                        insertedStart: insertedStart
                    ) else { continue }
                    projectedPhrases += 1
                    if projected.words.isEmpty {
                        // Разбивка деградирует до символьной ветки: либо SRT/VTT-сайдкар без
                        // слов, либо Whisper-реплика, у которой все слова легли за границу сцены
                        phrasesWithoutWords += 1
                        if !s.words.isEmpty { phrasesStrippedOfAudibleWords += 1 }
                    }

                    // Безмолвный финал остаётся безмолвным, но раньше одно КАСАНИЕ wordlessSpans
                    // сжигало всю реплику. Теперь молчание вырезается из тайминга; целиком
                    // отбрасываем только то, где озвученный остаток короче порога
                    let touchesWordless = arc.wordlessSpans.contains(where: {
                        $0.end > projected.start && $0.start < projected.end
                    })
                    guard touchesWordless else {
                        timedPhrases.append(projected)
                        continue
                    }
                    touchedWordlessPhrases += 1
                    let portions = Self.voicedPortions(
                        of: projected.start...projected.end,
                        excluding: arc.wordlessSpans,
                        minVoicedFragment: Self.minVoicedFragmentSeconds
                    )
                    guard !portions.isEmpty else {
                        droppedWordlessPhrases += 1
                        continue
                    }
                    for portion in portions {
                        guard let piece = Self.phrase(projected, clippedTo: portion) else { continue }
                        timedPhrases.append(piece)
                        wordlessClippedPhrases += 1
                    }
                }

                insertTime = CMTimeAdd(insertTime, durationCM)
            }
        }

        // Ровно одна notice на случай деградации — и печатается на каждом прогоне, где молчание
        // вообще было: молчание в эфире зритель меряет глазами, числа нужны всегда. Пустой
        // случай (ни одного интервала, ни одного отбрасывания) молчит: «отброшено 0 из 0» —
        // это шум, а не зафиксированная деградация.
        if !arc.wordlessSpans.isEmpty || touchedWordlessPhrases > 0
            || droppedWordlessPhrases > 0 || wordlessClippedPhrases > 0 {
            Self.logger.notice("субтитры: отброшено \(droppedWordlessPhrases, privacy: .public) из \(touchedWordlessPhrases, privacy: .public) фраз(ы), зацепивших \(arc.wordlessSpans.count, privacy: .public) безмолвных интервалов — молчание вырезано из тайминга \(wordlessClippedPhrases, privacy: .public) порций, порог озвученного остатка \(Self.minVoicedFragmentSeconds, privacy: .public) с")
        }
        if phrasesWithoutWords > 0 {
            Self.logger.notice("субтитры: у \(phrasesWithoutWords, privacy: .public) из \(projectedPhrases, privacy: .public) фраз(ы) нет пословных таймингов — экранная разбивка деградирует до символьной ветки: SRT/VTT-сайдкар без слов \(phrasesWithoutWords - phrasesStrippedOfAudibleWords, privacy: .public), реплик, потерявших все слышимые слова из-за дрейфа таймингов \(phrasesStrippedOfAudibleWords, privacy: .public) (окно пересекает сцену, а все `word.start/word.end` легли за её границы)")
        }

        // Кинематографический хвост послевкусия (Outro Tail): 4.0 секунды черного экрана
        // после завершения речи, во время которых фоновая музыка солирует и плавно затухает
        let speechFinishTime = insertTime.seconds
        let outroPadding: Double = 4.0
        let totalDuration = speechFinishTime + outroPadding
        let totalDurationCM = CMTime(seconds: totalDuration, preferredTimescale: 600)

        // Формируем интервалы реальной речи из Whisper для сайдчейн-дакинга музыки
        let speechIntervals: [TimeSegment] = timedPhrases.map { TimeSegment(start: $0.start, end: $0.end) }

        // 3. Подключение фонового саундтрека с бесшовным мягким зацикливанием
        progressHandler?(0.50, "Мастеринг непрерывного саундтрека...")
        var audioMix: AVAudioMix? = nil
        let musicURL: URL? = audioSettings.backgroundMusicURL
        if let rawMusicURL = musicURL,
           let compMusicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            
            // Если видео длиннее саундтрека, бесшовно зацикливаем его с мягким психоакустическим кроссфейдом
            let effectiveMusicURL: URL
            if totalDuration > 0 {
                effectiveMusicURL = (try? await audioLooper.createSeamlessLoop(
                    sourceURL: rawMusicURL,
                    targetDuration: totalDuration + 5.0,
                    crossfadeDuration: 4.0
                )) ?? rawMusicURL
            } else {
                effectiveMusicURL = rawMusicURL
            }

            let musicAsset = AVURLAsset(url: effectiveMusicURL)
            if let sourceMusicTrack = (try? await musicAsset.loadTracks(withMediaType: .audio))?.first {
                let musicDuration = try await musicAsset.load(.duration)

                var musicInsertTime = CMTime.zero
                while musicInsertTime < totalDurationCM {
                    let remaining = CMTimeSubtract(totalDurationCM, musicInsertTime)
                    let chunk = CMTimeMinimum(remaining, musicDuration)
                    let range = CMTimeRange(start: .zero, duration: chunk)
                    try compMusicTrack.insertTimeRange(range, of: sourceMusicTrack, at: musicInsertTime)
                    musicInsertTime = CMTimeAdd(musicInsertTime, chunk)
                }

                audioMix = audioMastering.buildAudioMixParameters(
                    composition: composition,
                    musicTrack: compMusicTrack,
                    speechTrack: compSpeechTrack,
                    speechIntervals: speechIntervals,
                    sceneCutPoints: sceneCutPoints,
                    cutTransitions: cutTransitions,
                    totalDuration: totalDuration,
                    baseMusicVolume: audioSettings.musicVolume,
                    duckingEnabled: audioSettings.duckingEnabled,
                    dialogueFocusEnabled: audioSettings.dialogueFocusEnabled,
                    originalMusicDucking: audioSettings.originalMusicDucking
                )
            }
        }

        // 4. Отрисовка фирменных кинематографических оверлеев Shortcast Cinema (1920x1080)
        progressHandler?(0.70, "Рендеринг титров и анимации...")
        let renderSize = CGSize(width: 1920, height: 1080)
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: totalDurationCM)
        instruction.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideoTrack)
        
        // Кинематографический леттербоксинг (aspect-fit) под 1920x1080 16:9 без обрезания краев 2.35:1
        let naturalSize = try await sourceVideoTrack.load(.naturalSize)
        let scaleX = renderSize.width / max(naturalSize.width, 1.0)
        let scaleY = renderSize.height / max(naturalSize.height, 1.0)
        let scale = min(scaleX, scaleY)
        
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        let tx = (renderSize.width - naturalSize.width * scale) / 2.0
        let ty = (renderSize.height - naturalSize.height * scale) / 2.0
        transform = transform.concatenating(CGAffineTransform(translationX: tx, y: ty))
        layerInstruction.setTransform(transform, at: .zero)

        // AVFoundation raises an Objective-C exception (or stops the export)
        // when opacity ramps overlap by even one frame. This can happen when a
        // short first shot meets the Cold Open, or when the final shot is very
        // short. Keep every ramp on this instruction strictly disjoint.
        var lastOpacityRampEnd = 0.0
        func scheduleOpacityRamp(
            from startOpacity: Float,
            to endOpacity: Float,
            start: Double,
            end: Double
        ) {
            let safeStart = max(start, lastOpacityRampEnd + 0.001)
            guard end - safeStart >= 0.02 else { return }
            layerInstruction.setOpacityRamp(
                fromStartOpacity: startOpacity,
                toEndOpacity: endOpacity,
                timeRange: CMTimeRange(
                    start: CMTime(seconds: safeStart, preferredTimescale: 600),
                    duration: CMTime(seconds: end - safeStart, preferredTimescale: 600)
                )
            )
            lastOpacityRampEnd = end
        }

        // Плавный выход первого кадра фильма из затемнения (Cold Open Fade-In)
        if introPadding > 0 {
            layerInstruction.setOpacity(0.0, at: .zero)
            scheduleOpacityRamp(
                from: 0.0,
                to: 1.0,
                start: introPadding,
                end: introPadding + 1.5
            )
        } else {
            scheduleOpacityRamp(
                from: 0.0,
                to: 1.0,
                start: 0.0,
                end: 1.2
            )
        }

        // Мягкие кинематографические затемнения (Dip to Black) на всех склейках сцен и актов
        for cut in cutTransitions {
            let fadeOutDuration: Double = cut.isInterAct ? 0.35 : 0.28
            let fadeInDuration: Double = cut.isInterAct ? 0.45 : 0.32
            let fadeOutStart = max(introPadding + 0.5, cut.sceneEndTime - fadeOutDuration)

            scheduleOpacityRamp(
                from: 1.0,
                to: 0.0,
                start: fadeOutStart,
                end: cut.sceneEndTime
            )
            scheduleOpacityRamp(
                from: 0.0,
                to: 1.0,
                start: cut.nextSceneStartTime,
                end: cut.nextSceneStartTime + fadeInDuration
            )
        }

        // Финальное кинематографическое затухание в темноту (Outro Fade to Black)
        let finalFadeStart = max(introPadding + 2.0, speechFinishTime - 1.2)
        scheduleOpacityRamp(
            from: 1.0,
            to: 0.0,
            start: finalFadeStart,
            end: speechFinishTime
        )
        layerInstruction.setOpacity(0.0, at: CMTime(seconds: speechFinishTime, preferredTimescale: 600))

        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        // Накладываем оверлей Shortcast Cinema (титульная карточка темы с тезисом, субтитры
        // по словам, вспышка логотипа и водяной знак). Карточки актов в кадр не выводятся,
        // но `acts`/`actStartTimes` остаются частью контракта оверлея.
        // `introThesis` обязан дойти до карточки: без него интро деградировало бы на тезис
        // концепта даже тогда, когда стадия заземления текстов уже собрала Thesis эссе.
        let overlayLayer = await subtitleRenderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: arc.acts,
            actStartTimes: actStartTimes,
            totalDuration: totalDuration,
            movieTitle: arc.movieTitle,
            introThesis: arc.introThesis
        )

        // Подложка глубокого чёрного цвета (YUV Black Fix — предотвращает появление зелёных полос)
        let blackBackgroundLayer = CALayer()
        blackBackgroundLayer.frame = CGRect(origin: .zero, size: renderSize)
        blackBackgroundLayer.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
        blackBackgroundLayer.isOpaque = true

        let videoLayer = CALayer()
        videoLayer.frame = CGRect(origin: .zero, size: renderSize)
        videoLayer.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
        videoLayer.isOpaque = true

        let outputParentLayer = CALayer()
        outputParentLayer.frame = CGRect(origin: .zero, size: renderSize)
        outputParentLayer.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
        outputParentLayer.isOpaque = true

        outputParentLayer.addSublayer(blackBackgroundLayer)
        outputParentLayer.addSublayer(videoLayer)

        // Кинематографические матовые черные полосы леттербоксинга (Hardware Matte Letterbox Fix)
        // Физически перекрывают верх и низ кадра чистым матовым черным цветом (YUV 16,128,128)
        if ty > 0.5 {
            let bottomBar = CALayer()
            bottomBar.frame = CGRect(x: 0, y: 0, width: renderSize.width, height: ceil(ty) + 2.0)
            bottomBar.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
            bottomBar.isOpaque = true
            outputParentLayer.addSublayer(bottomBar)

            let topBar = CALayer()
            topBar.frame = CGRect(x: 0, y: floor(renderSize.height - ty) - 2.0, width: renderSize.width, height: ceil(ty) + 4.0)
            topBar.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
            topBar.isOpaque = true
            outputParentLayer.addSublayer(topBar)
        }

        outputParentLayer.addSublayer(overlayLayer)

        // Плавное растворение в глубокий черный экран в финале (Cinematic Outro Fade to Black)
        // Рендерится через CoreAnimation поверх всех слоев, гарантируя 100% отсутствие зеленых YUV-полос
        if totalDuration > 4.0 {
            let fadeDuration = 2.5
            let fadeStartTime = totalDuration - fadeDuration
            let fadeOutLayer = CALayer()
            fadeOutLayer.frame = CGRect(origin: .zero, size: renderSize)
            fadeOutLayer.backgroundColor = CGColor(gray: 0.0, alpha: 1.0)
            fadeOutLayer.opacity = 0.0

            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = [0.0, 0.0, 1.0]
            anim.keyTimes = [
                0.0,
                NSNumber(value: fadeStartTime / totalDuration),
                1.0
            ]
            anim.duration = totalDuration
            anim.beginTime = AVCoreAnimationBeginTimeAtZero
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            fadeOutLayer.add(anim, forKey: "fadeToBlackAnimation")
            outputParentLayer.addSublayer(fadeOutLayer)
        }

        videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer,
            in: outputParentLayer
        )

        // 5. Экспорт в файл (строго в папку Exports/<Название фильма>/ рабочего каталога проекта —
        //    тот же корень, что и у шортсов в MovieExportManager)
        progressHandler?(0.85, "Экспорт видео в 1080p...")
        let exportDir: URL
        if let workingDirectory {
            exportDir = workingDirectory
                .appendingPathComponent("Exports", isDirectory: true)
                .appendingPathComponent(MovieExportManager.sanitizeDirectoryName(movieTitle), isDirectory: true)
        } else {
            exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("LongformExports", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let isAntiCopyrightActive = audioSettings.antiCopyrightEnabled && audioSettings.antiCopyrightPreset != .off
        let safeMovieTitle = MovieExportManager.sanitizeDirectoryName(movieTitle)
        let safeConcept = MovieExportManager.sanitizeDirectoryName(concept.word)
        let cleanOutputURL = exportDir.appendingPathComponent("\(safeMovieTitle) — \(safeConcept).mp4")
        try? FileManager.default.removeItem(at: cleanOutputURL)
        let intermediateURL = isAntiCopyrightActive
            ? exportDir.appendingPathComponent("raw_render_\(concept.word.lowercased())_\(UUID().uuidString.prefix(6)).mp4")
            : cleanOutputURL

        try await exportComposition(
            composition,
            videoComposition: videoComposition,
            audioMix: audioMix,
            to: intermediateURL
        )

        var finalVideoURL = cleanOutputURL
        if isAntiCopyrightActive {
            progressHandler?(0.90, "Применение защиты YouTube Shield (Anti-Copyright)...")
            let antiCopyrightService = AntiCopyrightService(config: audioSettings.antiCopyrightPreset.config)
            do {
                let protectedURL = try await antiCopyrightService.process(
                    videoURL: intermediateURL,
                    outputURL: cleanOutputURL,
                    workingDirectory: workingDirectory
                )
                finalVideoURL = protectedURL
                if protectedURL != intermediateURL {
                    try? FileManager.default.removeItem(at: intermediateURL)
                }
            } catch {
                Self.logger.warning("AntiCopyright pass failed, fallback to raw render: \(error.localizedDescription)")
                finalVideoURL = intermediateURL
            }
        }

        // 6. Генерация кинематографической обложки YouTube Thumbnail (1920x1080)
        progressHandler?(0.95, "Создание обложки YouTube 1080p...")
        let thumbOutputURL = exportDir.appendingPathComponent("thumbnail_\(concept.word.lowercased())_\(UUID().uuidString.prefix(6)).jpg")
        // Название берём из арки: после правки названия на пересборке обложка, описание и
        // экран обязаны называть один и тот же фильм (каталог по-прежнему по параметру)
        let titledMovie = arc.movieTitle
        let thumbnail = try? await thumbnailGenerator.generateThumbnail(
            sourceAsset: sourceAsset,
            segments: segments,
            concept: concept,
            movieTitle: titledMovie,
            outputURL: thumbOutputURL,
            excludedTime: nil
        )
        let thumbnailURL = thumbnail?.url
        let thumbnailFrameTime = thumbnail?.frameTime

        // 7. Формирование вирусных метаданных
        progressHandler?(0.98, "Генерация упаковки YouTube...")
        let metadata = LongformMetadataGenerator.generate(
            movieTitle: titledMovie,
            concept: concept,
            arc: arc
        )

        progressHandler?(1.0, "Готово!")

        return LongformBuildResult(
            outputURL: finalVideoURL,
            arc: arc,
            metadata: metadata,
            duration: totalDuration,
            thumbnailURL: thumbnailURL,
            thumbnailFrameTime: thumbnailFrameTime
        )
    }

    // MARK: - Таймлайн субтитров: чистые `static` (тестируются без AVFoundation)

    /// Озвученный остаток короче этой величины показывать нечем: на экране мелькнула бы вспышка
    /// на доли секунды. Этот же порог печатается в notice деградации — второй копии числа нет.
    static let minVoicedFragmentSeconds: Double = 0.4

    /// Аффинная проекция реплики транскрипта в таймлайн эссе: `clip` — интервал сцены в фильме,
    /// `insertedStart` — куда она легла на таймлайне. Та же математика, что в цикле сборки
    /// (`insertedStart + (start − clip.start)`), но применённая к `segment.words` и обрезанная
    /// по клипу: слово, начавшееся за границей сцены, на экран не выходит — зритель его не слышал.
    ///
    /// Инварианты: `start ≥ insertedStart`, `end ≤ insertedStart + clip.duration`, а если слова
    /// есть и они слышны — `words` непусты и текст фразы собран из этих же слов.
    /// `nil` — реплика целиком легла за пределы сцены либо схлопнута DTW в одну точку.
    /// Реплика с окном внутри сцены, но БЕЗ слышимых слов (дрейф пословных таймингов) теряет
    /// слова, а не текст: она уходит в ту же ветку, что SRT-сайдкар без слов, и считается
    /// в единственной notice деградации — молчаливая потеря кью была хуже неточной кью.
    static func projectPhrase(
        _ segment: TranscriptSegment,
        clip: TimeSegment,
        insertedStart: Double
    ) -> TimedSubtitlePhrase? {
        let clipDuration = max(0.0, clip.end - clip.start)
        guard clipDuration > 0 else { return nil }
        let insertedEnd = insertedStart + clipDuration

        // Проекция интервала самой реплики, обрезанная по вставке сцены
        let windowStart = min(max(insertedStart + (segment.start - clip.start), insertedStart), insertedEnd)
        let windowEnd = min(max(insertedStart + (segment.end - clip.start), insertedStart), insertedEnd)
        guard windowEnd > windowStart else { return nil }

        let cleanText = segment.text.trimmed
        guard !cleanText.isEmpty else { return nil }
        let window = windowStart...windowEnd

        guard !segment.words.isEmpty else {
            // SRT/VTT-сайдкар без слов: берём тайминг реплики целиком, разбивку сделает
            // символьная ветка фолбэка в отрисовщике
            return TimedSubtitlePhrase(start: windowStart, end: windowEnd, text: cleanText)
        }

        let kept = clipWords(segment.words, through: window, audibleWithin: clip.start...clip.end) {
            insertedStart + ($0 - clip.start)
        }
        guard !kept.isEmpty else {
            return TimedSubtitlePhrase(start: windowStart, end: windowEnd, text: cleanText)
        }
        return speechPhrase(from: kept, parentText: cleanText, window: window, maxEnd: insertedEnd)
    }

    /// Общая клиппинг-математика субтитров: снять пустые токены → оставить слышимые
    /// (пересекающие `audibleWithin` в ИСХОДНЫХ таймингах) → отобразить `map` на таймлайн →
    /// клампнуть в `window` → отсортировать по стартам. Её вызывают проекция реплики в таймлайн
    /// эссе и срез фразы по озвученному интервалу: формула жила в двух копиях, и фикс
    /// «призрачных слов» (кламп внутри клипа) приезжал только в одну из них.
    private static func clipWords(_ words: [WordTimestamp], through window: ClosedRange<Double>,
                                  audibleWithin source: ClosedRange<Double>,
                                  map: (Double) -> Double) -> [WordTimestamp] {
        var kept: [WordTimestamp] = []
        for word in words {
            guard !word.word.trimmed.isEmpty else { continue }
            // слово целиком за границей слышимого интервала: зритель его не слышал
            guard word.end > source.lowerBound, word.start < source.upperBound else { continue }
            let start = min(max(map(word.start), window.lowerBound), window.upperBound)
            let end = min(max(map(word.end), window.lowerBound), window.upperBound)
            guard end >= start else { continue }
            kept.append(WordTimestamp(word: word.word, start: start, end: end))
        }
        kept.sort { $0.start < $1.start }
        return kept
    }

    /// Фраза по отклипанным словам: тайминг по речи, а не по «широкому» окну Whisper-сегмента —
    /// именно из-за окна кью и разъезжались с голосом. Хвост (`last.end`) не режется: предельная
    /// кламп-граница окна уже учтена при клипе каждого слова, остаётся лишь потолок вставки.
    /// `nil` — слова схлопнуты DTW в одну точку либо текст порции не собрался.
    private static func speechPhrase(from words: [WordTimestamp], parentText: String,
                                     window: ClosedRange<Double>, maxEnd: Double) -> TimedSubtitlePhrase? {
        guard let first = words.first, let last = words.last else { return nil }
        let end = min(last.end > first.start ? last.end : window.upperBound, maxEnd)
        guard end > first.start else { return nil }
        let text = TimedSubtitlePhrase.displayText(of: words, parent: parentText)
        guard !text.isEmpty else { return nil }
        return TimedSubtitlePhrase(start: first.start, end: end, text: text, words: words)
    }

    /// Вычитание безмолвных интервалов из тайминга фразы. Раньше достаточно было ОДНОГО
    /// касания `wordlessSpans`, чтобы реплика пропала целиком; теперь возвращаются озвученные
    /// части, а фрагменты короче `minVoicedFragment` склеиваются с соседом — но только если
    /// молчание между ними тоже короче порога (иначе субтитр раздулся бы через всю тихую сцену).
    /// Пустой список — показывать нечего: фраза целиком провалилась в тишину
    /// (или озвученный остаток суммарно короче порога) — вызывающий её отбрасывает и считает.
    static func voicedPortions(
        of phrase: ClosedRange<Double>,
        excluding spans: [TimeSegment],
        minVoicedFragment: Double
    ) -> [ClosedRange<Double>] {
        let lower = min(phrase.lowerBound, phrase.upperBound)
        let upper = max(phrase.lowerBound, phrase.upperBound)
        guard upper > lower, minVoicedFragment > 0 else { return [] }

        // Нормализуем и сливаем пересекающиеся интервалы молчания
        let blockers = spans
            .map { TimeSegment(start: min($0.start, $0.end), end: max($0.start, $0.end)) }
            .filter { $0.end > lower && $0.start < upper }
            .sorted { $0.start < $1.start }
        var merged: [TimeSegment] = []
        for span in blockers {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1] = TimeSegment(start: last.start, end: max(last.end, span.end))
            } else {
                merged.append(span)
            }
        }

        var fragments: [ClosedRange<Double>] = []
        var cursor = lower
        for span in merged {
            if span.start > cursor {
                fragments.append(cursor...min(span.start, upper))
            }
            cursor = min(max(cursor, span.end), upper)
        }
        if cursor < upper {
            fragments.append(cursor...upper)
        }
        guard !fragments.isEmpty else { return [] }

        // Озвученный остаток суммарно короче порога — реплику не показать
        let voicedTotal = fragments.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
        guard voicedTotal >= minVoicedFragment else { return [] }

        var stitched: [ClosedRange<Double>] = []
        var index = 0
        while index < fragments.count {
            let fragment = fragments[index]
            index += 1
            let duration = fragment.upperBound - fragment.lowerBound
            guard duration < minVoicedFragment else {
                stitched.append(fragment)
                continue
            }
            // короткая щепка доклеивается назад, если молчание до неё короче порога
            if let last = stitched.last, fragment.lowerBound - last.upperBound <= minVoicedFragment {
                stitched[stitched.count - 1] = last.lowerBound...fragment.upperBound
                continue
            }
            // иначе — вперёд, по тому же правилу
            if index < fragments.count, fragments[index].lowerBound - fragment.upperBound <= minVoicedFragment {
                let next = fragments[index]
                stitched.append(fragment.lowerBound...next.upperBound)
                index += 1
                continue
            }
            // щепка вдали от речи: показывать её смысла нет, и вместе с интервалом за кадр
            // уходит её текст — `phrase(clippedTo:)` собирает порцию только из слов диапазона,
            // «дотянуть» слова щепки к соседней порции нечем: соседняя порция — другой
            // фрагмент речи, и её окно молчанием не размечено
        }
        return stitched
    }

    /// Часть спроецированной фразы, попавшая в озвученный интервал: слова и текст
    /// пересобираются по словам внутри диапазона, поэтому субтитр не висит на вырезанном
    /// молчании и не показывает реплику, которую в этом окне не слышно. Клиппинг тех же
    /// слов, что и при проекции в таймлайн, — общий `clipWords`, двух копий формулы нет.
    static func phrase(
        _ phrase: TimedSubtitlePhrase,
        clippedTo range: ClosedRange<Double>
    ) -> TimedSubtitlePhrase? {
        let lower = max(range.lowerBound, phrase.start)
        let upper = min(range.upperBound, phrase.end)
        guard upper > lower else { return nil }

        guard !phrase.words.isEmpty else {
            // Слов нет (SRT-сайдкар): разбить текст по таймингу нечем — показываем его целиком
            let text = phrase.text.trimmed
            guard !text.isEmpty else { return nil }
            return TimedSubtitlePhrase(start: lower, end: upper, text: text)
        }

        let window = lower...upper
        let kept = clipWords(phrase.words, through: window, audibleWithin: window, map: { $0 })
        guard !kept.isEmpty else { return nil }
        return speechPhrase(from: kept, parentText: phrase.text, window: window, maxEnd: upper)
    }

    /// Exports the final composition with a compatible retry path. Some long HEVC
    /// sources make the fixed 1080p preset stop in VideoToolbox even though the
    /// composition itself is valid. `HighestQuality` still honours the 1920×1080
    /// video composition, but uses a different export path on macOS.
    private func exportComposition(
        _ composition: AVComposition,
        videoComposition: AVVideoComposition,
        audioMix: AVAudioMix?,
        to outputURL: URL
    ) async throws {
        let presets = [
            AVAssetExportPreset1920x1080,
            AVAssetExportPresetHighestQuality
        ]
        var failures: [String] = []

        for preset in presets {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: outputURL)

            guard let exportSession = AVAssetExportSession(asset: composition, presetName: preset) else {
                failures.append("\(preset): не удалось создать сессию экспорта")
                continue
            }

            exportSession.videoComposition = videoComposition
            exportSession.audioMix = audioMix

            do {
                try await exportSession.export(to: outputURL, as: .mp4)
                guard exportSession.status == .completed else {
                    throw exportFailure(for: exportSession, preset: preset)
                }
                Self.logger.notice("Longform export completed with preset \(preset, privacy: .public)")
                return
            } catch is CancellationError {
                exportSession.cancelExport()
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    exportSession.cancelExport()
                    throw CancellationError()
                }

                let detail = exportFailureDescription(for: exportSession, fallback: error)
                failures.append("\(preset): \(detail)")
                Self.logger.warning("Longform export failed with preset \(preset, privacy: .public): \(detail, privacy: .public)")
            }
        }

        let detail = failures.joined(separator: " | ")
        throw NSError(
            domain: "LongformPipeline",
            code: -5,
            userInfo: [
                NSLocalizedDescriptionKey: "Экспорт не удался после всех совместимых попыток. \(detail)",
                NSLocalizedFailureReasonErrorKey: detail
            ]
        )
    }

    private func exportFailure(for session: AVAssetExportSession, preset: String) -> NSError {
        NSError(
            domain: "LongformPipeline",
            code: -5,
            userInfo: [
                NSLocalizedDescriptionKey: "\(preset): \(exportFailureDescription(for: session, fallback: nil))"
            ]
        )
    }

    private func exportFailureDescription(for session: AVAssetExportSession, fallback: Error?) -> String {
        let primary = session.error ?? fallback
        guard let primary else {
            return "статус экспорта: \(session.status.rawValue)"
        }

        let nsError = primary as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let underlyingDescription = underlying.map { " [\($0.domain) \($0.code): \($0.localizedDescription)]" } ?? ""
        return "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)\(underlyingDescription)"
    }
}
