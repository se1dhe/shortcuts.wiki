import AVFoundation
import Foundation
import NaturalLanguage
import Observation
import OSLog
@preconcurrency import WhisperKit

// WordTimestamp is defined in Shortcast/Models/WordTimestamp.swift

/// One spoken segment with its time range, in seconds.
struct TranscriptSegment: Codable, Sendable, Equatable {
    let start: Double
    let end: Double
    let text: String
    let words: [WordTimestamp]
    /// Whisper per-segment confidence; nil у сегментов из SRT/VTT-сайдкара.
    /// Optionals — старые закешированные транскрипты без этих полей декодятся как nil.
    let avgLogprob: Double?
    let noSpeechProb: Double?

    init(start: Double, end: Double, text: String, words: [WordTimestamp] = [], avgLogprob: Double? = nil, noSpeechProb: Double? = nil) {
        self.start = start
        self.end = end
        self.text = text.cleanedTranscriptText
        self.words = words
        self.avgLogprob = avgLogprob
        self.noSpeechProb = noSpeechProb
    }
}

/// A full transcript with timestamps. Fed to the Director to pick moments, and
/// sliced per clip to ground each caption in what's actually said there.
struct Transcript: Codable, Sendable, Equatable {
    let segments: [TranscriptSegment]
    let language: String?

    var fullText: String {
        segments.map(\.text).joined(separator: " ")
    }

    /// Language inferred from the transcript text itself (BCP-47, e.g. "es").
    /// More reliable than Whisper's 30s auto-detect or a small model's guess —
    /// both of which mislabel (Spanish → "en" / pt-BR). Used to lock the caption
    /// language to what's actually spoken.
    var contentLanguage: String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(fullText)
        return recognizer.dominantLanguage?.rawValue
    }

    /// One `[MM:SS] text` line per segment — gives the Director timestamps to
    /// reason over.
    func srtLike() -> String {
        segments.map { "[\(Int($0.start))s] \($0.text.trimmed)" }
            .joined(separator: "\n")
    }

    /// Concatenated text of segments overlapping `[start, end]`.
    func slice(start: Double, end: Double) -> String {
        segments
            .filter { $0.end > start && $0.start < end }
            .map { $0.text.trimmed }
            .joined(separator: " ")
    }

    private static func mmss(_ seconds: Double) -> String {
        let t = Int(seconds.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// os_log-канал транскрибации. Файловая константа: Sendable `let` вне изоляций —
/// static let внутри @MainActor-класса был бы MainActor-изолирован и недоступен
/// из nonisolated log-хелпера (Swift 6 strict concurrency)
private let transcriptionLogger = Logger(subsystem: "app.shortcast", category: "Transcription")

/// Produces a `Transcript` for a long video. Prefers an existing `.srt`/`.vtt`
/// sidecar (instant, no download); falls back to on-device WhisperKit only when
/// none is found — so the Whisper model never downloads for users who already
/// have transcripts.
@MainActor
@Observable
final class TranscriptionService {

    enum Phase: Equatable {
        case idle
        case downloadingModel(fraction: Double)
        /// After download: WhisperKit compiles/optimises the model for this Mac.
        /// First run only, slow, and reports no progress — hence a distinct phase
        /// so the UI doesn't sit at a misleading "Downloading 100%".
        case preparingModel
        case transcribing
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private var whisper: WhisperKit?

    /// Whisper variants to prefer, best-first; falls back to the device default
    /// (`openai_whisper-base`, which is multilingual). MUST be multilingual —
    /// distil-* models are English-only and turn other languages into phonetic
    /// gibberish, so they are deliberately excluded.
    private static let preferredVariants = [
        // Full large-v3 transcribes Spanish (and other languages) reliably. The
        // turbo variant was faster on paper but mis-decoded non-English audio
        // here, so it's deliberately not preferred.
        "openai_whisper-large-v3",
        "openai_whisper-large-v3_947MB",
        "openai_whisper-small",
    ]

    // MARK: - Public

    /// Frees the loaded WhisperKit model from memory to reclaim RAM and Neural Engine/GPU resources.
    func unload() {
        whisper = nil
        phase = .idle
        Self.log("WhisperKit model unloaded to free memory")
    }

    /// Returns a transcript for `videoURL`, using a sidecar `.srt`/`.vtt` if one
    /// sits next to it, otherwise transcribing on-device. `languageHint` (e.g.
    /// "es", "Spanish") forces Whisper's decode language; empty = auto-detect.
    /// `modelCacheDir` — if set, WhisperKit downloads its model to this directory
    /// instead of the default `~/Documents/huggingface/`.
    /// `initialPrompt` — стартовая подсказка декодера (название фильма, имена героев);
    /// применяется только на Whisper-пути, сайдкар её не трогает.
    /// `sourceURL` — исходный контейнер фильма (`sourceMovieURL` проекта): прокси нормализуется
    /// с `-sn -dn`, и встроенные субтитры есть только в исходнике. nil → дорожку не читаем,
    /// поведение ровно как раньше (сайдкар, затем Whisper).
    func transcript(for videoURL: URL, languageHint: String = "", modelCacheDir: URL? = nil, initialPrompt: String? = nil, sourceURL: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Transcript {
        let existing = Self.loadSidecar(for: videoURL)
        // Рабочий каталог нужен, чтобы найти ffmpeg/ffprobe так же, как остальной конвейер.
        let workingDirectory = modelCacheDir?.deletingLastPathComponent()

        // Дорожка заменяет ТОЛЬКО Whisper-кеш: авторовый SRT/JSON уже точный, и
        // переизвлекать его незачем — после первой замены кеш перестает быть Whisper-производным.
        if let existing, Self.isWhisperDerived(existing) {
            if let repaired = await embeddedTranscript(
                sourceURL: sourceURL, videoURL: videoURL, languageHint: languageHint,
                workingDirectory: workingDirectory, replacing: existing) {
                phase = .ready
                return repaired
            }
            phase = .ready
            return existing
        }

        if let existing {
            phase = .ready
            return existing
        }

        // Кеша нет вовсе: сначала пробуем текстовую дорожку исходника — секунды ffmpeg
        // вместо 74 минут Whisper, — и только если дорожки нет/она не диалоговая, зовём Whisper.
        if let extracted = await embeddedTranscript(
            sourceURL: sourceURL, videoURL: videoURL, languageHint: languageHint,
            workingDirectory: workingDirectory, replacing: nil) {
            phase = .ready
            return extracted
        }

        return try await transcribeOnDevice(videoURL, languageHint: languageHint, modelCacheDir: modelCacheDir, initialPrompt: initialPrompt, progress: progress)
    }

    /// True when a usable transcript exists without needing Whisper.
    static func hasSidecar(for videoURL: URL) -> Bool {
        findSidecar(for: videoURL) != nil
    }

    /// Ремонт УЖЕ СОХРАНЁННОГО в проекте транскрипта авторской дорожкой плёнки.
    /// Нужен потому, что конвейер подставляет `project.transcript` до вызова `transcript(for:)`
    /// и на готовом фильме дорожка иначе не подключилась бы никогда. Никогда не зовёт Whisper:
    /// nil означает «остаётся имеющийся кеш», а не «посчитаем заново».
    /// Тот же порядок, что в `transcript(for:)`: только Whisper-производный кеш и только
    /// дорожка, прошедшая гейт диалогов.
    func repairedCachedTranscript(
        fromEmbeddedTrackFor videoURL: URL,
        existing: Transcript,
        languageHint: String,
        modelCacheDir: URL?,
        sourceURL: URL?
    ) async -> Transcript? {
        guard Self.isWhisperDerived(existing) else { return nil }
        return await embeddedTranscript(
            sourceURL: sourceURL,
            videoURL: videoURL,
            languageHint: languageHint,
            workingDirectory: modelCacheDir?.deletingLastPathComponent(),
            replacing: existing
        )
    }

    // MARK: - Встроенная текстовая дорожка

    /// Кеш, порождённый Whisper, отличается от авторовой дорожки вероятностями декодера
    /// (`avgLogprob`); у SRT/VTT-парсера их не бывает вовсе.
    nonisolated static func isWhisperDerived(_ transcript: Transcript) -> Bool {
        transcript.segments.contains { $0.avgLogprob != nil }
    }

    /// Приоритет дорожки над кешем: истина только когда кеш — Whisper-производный И
    /// встроенная дорожка прошла гейт диалогов. Иначе остаётся прежний сайдкар.
    nonisolated static func shouldPreferEmbedded(
        sidecar: Transcript?,
        filmDuration: Double,
        embedded: Transcript?
    ) -> Bool {
        guard let sidecar, isWhisperDerived(sidecar) else { return false }
        guard let embedded, !embedded.segments.isEmpty, filmDuration > 0 else { return false }
        return EmbeddedSubtitleService.dialogueGate(embedded, filmDuration: filmDuration).accepted
    }

    /// Хронометраж фильма для гейта: читается из контейнера, для которого просят
    /// транскрипт (прокси — тот же таймлайн, что и у исходника).
    nonisolated static func filmDuration(of url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    /// Кеш перезаписывается на месте, поэтому Whisper-пары SRT/JSON сначала сохраняются
    /// копией `<имя>.whisper.bak.*` — единственный откат без перепрогона Whisper. Существующий
    /// бэкап не перетирается: повторный прогон чинит уже авторскую дорожку, а не исходник.
    /// Возвращает число записанных файлов (0 — кеша на диске нет, откат не нужен).
    @discardableResult
    static func backupWhisperSidecars(for videoURL: URL) -> Int {
        guard let srt = findSidecar(for: videoURL) else { return 0 }
        let fm = FileManager.default
        var written = 0
        for url in [srt, jsonSidecarURL(besideSRT: srt)] where fm.fileExists(atPath: url.path) {
            let destination = url.deletingPathExtension()
                .appendingPathExtension("whisper.\(url.pathExtension)")
                .appendingPathExtension("bak")
            guard !fm.fileExists(atPath: destination.path) else { continue }
            do {
                try fm.copyItem(at: url, to: destination)
                written += 1
            } catch {
                Self.log("копия Whisper-кеша не записана (\(error)): \(url.lastPathComponent)")
            }
        }
        return written
    }

    /// Пытается достать диалог из текстовой дорожки `sourceURL`: прогон гейта, синтез
    /// пословных таймингов и перезапись сайдкаров рядом с прокси (это и есть ремонт
    /// готового фильма без Whisper). Ровно одна `.notice` на каждый исход; nil — значит
    /// «идём штатным путём» (кеш или Whisper).
    func embeddedTranscript(
        sourceURL: URL?,
        videoURL: URL,
        languageHint: String,
        workingDirectory: URL?,
        replacing existing: Transcript?
    ) async -> Transcript? {
        let baselineCues = existing?.segments.count ?? 0
        let fallbackNote = existing == nil ? "идём Whisper" : "остаётся кеш"
        guard let sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) else {
            // Исходного контейнера нет (прокси = исходник) — это не деградация, тихий отказ.
            return nil
        }
        guard let filmDuration = await Self.filmDuration(of: videoURL) else {
            Self.log("хронометраж недоступен (0.00 с): встроенная дорожка не проверялась, кью \(baselineCues) — \(fallbackNote)")
            return nil
        }

        let tracks = await EmbeddedSubtitleService.inspectTextTracks(sourceURL: sourceURL, workingDirectory: workingDirectory)
        guard !tracks.isEmpty else {
            Self.log("текстовых дорожек в контейнере 0 против кью \(baselineCues) — \(fallbackNote)")
            return nil
        }
        let audioLanguages = await Self.audioLanguageCodes(sourceURL: sourceURL, workingDirectory: workingDirectory)
        guard let track = EmbeddedSubtitleService.pick(
            candidates: tracks,
            audioLanguages: audioLanguages,
            hint: languageHint
        ) else {
            Self.log("ни одна из \(tracks.count) текстовых дорожек не совпала с \(audioLanguages.count) языками аудио (hint «\(languageHint.trimmed.isEmpty ? "пусто" : languageHint.trimmed)», кью \(baselineCues)) — \(fallbackNote)")
            return nil
        }

        guard let ffmpeg = try? await BinaryDownloadService.ensureAvailable(.ffmpeg, workingDirectory: workingDirectory) else {
            Self.log("ffmpeg недоступен: дорожка 0:\(track.id) не извлечена, кью \(baselineCues) — \(fallbackNote)")
            return nil
        }
        guard let extracted = await EmbeddedSubtitleService.extract(sourceURL: sourceURL, track: track, ffmpeg: ffmpeg) else {
            Self.log("дорожка 0:\(track.id) (\(track.codec)) не извлеклась: кью 0 против \(baselineCues) — \(fallbackNote)")
            return nil
        }

        let gate = EmbeddedSubtitleService.dialogueGate(extracted, filmDuration: filmDuration)
        let accepted = existing == nil
            ? gate.accepted
            : Self.shouldPreferEmbedded(sidecar: existing, filmDuration: filmDuration, embedded: extracted)
        guard accepted else {
            Self.log("гейт отверг встроенную дорожку 0:\(track.id): \(gate.report) — \(fallbackNote)")
            return nil
        }

        let repaired = EmbeddedSubtitleService.synthesizeWordTimings(extracted)
        let backedUp = existing == nil ? 0 : Self.backupWhisperSidecars(for: videoURL)
        Self.saveSidecar(transcript: repaired, for: videoURL)

        let embeddedCoverage = TranscriptMetrics.coverage(segments: repaired.segments, in: 0...filmDuration)
        let baselineCoverage = existing
            .map { TranscriptMetrics.coverage(segments: $0.segments, in: 0...filmDuration) } ?? 0
        let rawLanguage = track.language ?? "?"
        let code = EmbeddedSubtitleService.normalizeLanguageCode(track.language) ?? "?"
        Self.log("встроенная дорожка вместо Whisper: кью \(repaired.segments.count) против \(baselineCues), "
            + "покрытие \(EmbeddedSubtitleService.percent(embeddedCoverage)) против "
            + "\(EmbeddedSubtitleService.percent(baselineCoverage)), язык \(code) из \(rawLanguage), "
            + "копий Whisper-кеша \(backedUp)")
        return repaired
    }

    /// Языки аудиодорожек исходника в порядке предпочтения — по ним и выбирается
    /// текстовая дорожка (диалог обязан соответствовать звучащему дабляжу).
    private nonisolated static func audioLanguageCodes(sourceURL: URL, workingDirectory: URL?) async -> [String] {
        guard let ffprobe = try? await BinaryDownloadService.ensureAvailable(.ffprobe, workingDirectory: workingDirectory) else {
            return []
        }
        let tracks = await MediaExtractor.inspectAudioTracks(sourceURL: sourceURL, ffprobe: ffprobe)
        return EmbeddedSubtitleService.audioLanguages(of: tracks)
    }

    // MARK: - WhisperKit path

    private func transcribeOnDevice(_ videoURL: URL, languageHint: String = "", modelCacheDir: URL? = nil, initialPrompt: String? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Transcript {
        // Full audio (no cap) → temp .m4a.
        guard let audioURL = try await MediaExtractor.extractAudio(from: videoURL, maxSeconds: nil) else {
            throw TranscriptionError.noAudio
        }
        defer { try? FileManager.default.removeItem(at: audioURL) }

        if whisper == nil {
            phase = .downloadingModel(fraction: 0)

            // Point HuggingFace cache to our working directory so the model
            // lands in an accessible location instead of ~/Documents/huggingface/.
            if let cacheDir = modelCacheDir {
                setenv("HUGGINGFACE_HUB_CACHE", cacheDir.path, 1)
            }

            let support = WhisperKit.recommendedModels()
            let variant = Self.preferredVariants.first { support.supported.contains($0) }
                ?? support.default
            Self.log("whisper variant: \(variant) (supported: \(support.supported.joined(separator: ", ")))")
            let folder = try await WhisperKit.download(variant: variant) { @Sendable [weak self] progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    self?.phase = fraction < 1.0 ? .downloadingModel(fraction: fraction) : .preparingModel
                }
            }
            // Loading specialises the CoreML model for the chosen compute units.
            // WhisperKit defaults the audio encoder to the Neural Engine, whose
            // specialization of large-v3 is pathologically slow on an M1 Pro
            // (~5 min). Forcing GPU skips that ANE specialization and loads +
            // transcribes far faster, with no first-run stall.
            phase = .preparingModel
            Self.log("preparing/loading model \(variant) on GPU…")
            let compute = ModelComputeOptions(
                melCompute: .cpuAndGPU,
                audioEncoderCompute: .cpuAndGPU,
                textDecoderCompute: .cpuAndGPU)
            whisper = try await WhisperKit(WhisperKitConfig(
                modelFolder: folder.path, computeOptions: compute, load: true))
            Self.log("model loaded")
        }

        guard let whisper else { throw TranscriptionError.modelUnavailable }

        phase = .transcribing
        // Force language detection (or the user's override) so Spanish audio
        // isn't silently decoded as English. `language` nil + detectLanguage true
        // makes WhisperKit pick the spoken language instead of defaulting to en.
        var options = DecodingOptions()
        options.task = .transcribe
        options.wordTimestamps = true
        // Молчаливые окна НЕ выбрасываем: SegmentSeeker.swift:58 отбрасывает целое
        // 30-секундное окно только `if let threshold = options.noSpeechThreshold` — с nil
        // окно остаётся в результате, и его тишина видна дальше по конвейеру (метрики,
        // гейты покрытия), а не исчезает бесследно. WhisperKit — удалённый SPM-пакет,
        // патчить его нельзя, поэтому порог снят здесь.
        options.noSpeechThreshold = nil
        // Пустые токены декодер не печатает: из них рождались кью вида «…» на 0.02 с
        options.suppressBlank = true
        if let code = Self.languageCode(from: languageHint) {
            options.language = code
            options.detectLanguage = false
            Self.log("forcing decode language: \(code)")
        } else if let probed = await languageProbe(with: whisper, audioPath: audioURL.path) {
            // Язык фиксируется ОДНИМ пробингом вместо переопределения на каждом окне:
            // TranscribeTask.swift:311-333 гоняет детектор заново в каждом 30-секундном
            // окне, и метка скакала — так на русском фильме появился «kk».
            options.language = probed
            options.detectLanguage = false
            Self.log("язык зафиксирован пробингом: \(probed) (один проход вместо переопределения в каждом окне)")
        } else {
            options.detectLanguage = true
            Self.log("пробинг языка не дал результата: окно 30с из середины фильма пусто или не читается — язык остаётся определяемым в каждом окне")
        }
        if let prompt = initialPrompt?.trimmed, !prompt.isEmpty {
            // WhisperKit 0.9: строкового prompt нет — стартовая подсказка идёт через
            // DecodingOptions.promptTokens (как в WhisperKitCLI: encode(" " + prompt)).
            options.promptTokens = whisper.tokenizer?.encode(text: " " + prompt)
            Self.log("initial prompt set (\(prompt.count) chars)")
        }
        let results = try await whisper.transcribe(audioPath: audioURL.path, decodeOptions: options) { @Sendable state in
            let windowSecs = Double(state.windowId) * 30.0
            progress?(windowSecs)
            return true
        }
        let segments: [TranscriptSegment] = results.flatMap(\.segments).compactMap { seg in
            let text = seg.text.cleanedTranscriptText
            guard !text.isEmpty else { return nil }
            let wordTimings = (seg.words ?? []).map {
                WordTimestamp(word: $0.word, start: Double($0.start), end: Double($0.end))
            }
            return TranscriptSegment(
                start: Double(seg.start), end: Double(seg.end), text: text, words: wordTimings,
                avgLogprob: Double(seg.avgLogprob), noSpeechProb: Double(seg.noSpeechProb))
        }
        guard !segments.isEmpty else { throw TranscriptionError.empty }
        Self.log("transcribed \(segments.count) segments, language=\(results.first?.language ?? "?")")
        let transcript = Transcript(segments: segments, language: results.first?.language)
        Self.saveSidecar(transcript: transcript, for: videoURL)
        phase = .ready
        return transcript
    }

    /// Пробинг языка по ОДНОМУ 30-секундному окну из середины фильма (в начале — логотипы
    /// и заставка, в конце — титры: там детектор и начинает скакать). Любой сбой — nil,
    /// и остаётся штатное автоопределение (`.notice` об этом ровно одна, на месте вызова);
    /// язык при этом всё равно перекрывается меткой самого текста в `TranscriptSanitizer`.
    private func languageProbe(with whisper: WhisperKit, audioPath: String) async -> String? {
        let windowSeconds = TranscriptMetrics.whisperWindowSeconds
        guard let duration = Self.audioDuration(audioPath), duration > 0 else { return nil }
        let start = max(0, min(duration - windowSeconds, duration / 2))
        let end = min(duration, start + windowSeconds)
        guard end - start >= 5 else { return nil }
        // 16 кГц моно — ровно то, что ждёт декодер; читается только окно, не весь файл
        let samples = await Task.detached(priority: .userInitiated) {
            try? AudioProcessor.loadAudioAsFloatArray(fromPath: audioPath, startTime: start, endTime: end)
        }.value
        guard let samples, samples.count >= 16_000 * 5 else { return nil }
        // Единственный префилл + один токен вместо полного распознавания окна: язык нужен
        // только как hint, текст этого окна нам не важен.
        guard let detected = try? await whisper.detectLangauge(audioArray: samples) else { return nil }
        let language = detected.language.trimmed
        guard !language.isEmpty else { return nil }
        return language
    }

    /// Длительность уже извлечённого аудиофайла: читается заголовок, без декодирования
    nonisolated static func audioDuration(_ path: String) -> Double? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }
    
    private static func formatAsSRT(transcript: Transcript) -> String {
        var lines: [String] = []
        for (index, segment) in transcript.segments.enumerated() {
            lines.append("\(index + 1)")
            lines.append("\(formatSRTTime(segment.start)) --> \(formatSRTTime(segment.end))")
            lines.append(segment.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
    
    private static func formatSRTTime(_ seconds: Double) -> String {
        let hrs = Int(seconds) / 3600
        let mins = (Int(seconds) % 3600) / 60
        let secs = Int(seconds) % 60
        let ms = Int((seconds.truncatingRemainder(dividingBy: 1)) * 1000)
        return String(format: "%02d:%02d:%02d,%03d", hrs, mins, secs, ms)
    }

    /// Сохраняет сайдкары рядом с видео: SRT (человеческий артефакт, тот же формат, что
    /// пишет транскрибация) и JSON `<basename>.shortcast.json` с полными данными —
    /// `words`, `avgLogprob`, `noSpeechProb`. После LLM-правки/ремонта таймингов wiring
    /// перезаписывает сайдкары, и следующие прогоны берут исправленный транскрипт
    /// без повторного запуска Whisper; без JSON пословная разбивка после перезагрузки
    /// фильма с диска терялась (SRT слов не хранит).
    static func saveSidecar(transcript: Transcript, for videoURL: URL) {
        let srtContent = formatAsSRT(transcript: transcript)
        let candidate = videoURL.deletingPathExtension().appendingPathExtension("srt")

        do {
            try srtContent.write(to: candidate, atomically: true, encoding: .utf8)
            let json = saveJSONSidecar(transcript: transcript, beside: candidate)
            Self.log("сайдкары записаны: кью \(transcript.segments.count), SRT \(candidate.lastPathComponent), JSON \(json?.lastPathComponent ?? "нет")")
        } catch {
            Self.log("запись сайдкара рядом с видео не удалась (\(error)), пишем в кеш")
            // Fallback to cache directory
            if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let fallback = caches.appendingPathComponent(videoURL.lastPathComponent + ".srt")
                try? srtContent.write(to: fallback, atomically: true, encoding: .utf8)
                let json = saveJSONSidecar(transcript: transcript, beside: fallback)
                Self.log("сайдкары записаны в кеш: кью \(transcript.segments.count), SRT \(fallback.lastPathComponent), JSON \(json?.lastPathComponent ?? "нет")")
            }
        }
    }

    /// URL JSON-сайдкара: `<basename>.shortcast.json` рядом с SRT `basename`
    nonisolated static func jsonSidecarURL(besideSRT srtURL: URL) -> URL {
        srtURL.deletingPathExtension()
            .appendingPathExtension("shortcast")
            .appendingPathExtension("json")
    }

    /// Запись JSON-сайдкара. Ошибка записи не считается сбоем: SRT остаётся
    /// рабочим сайдкаром, просто без слов и вероятностей.
    @discardableResult
    static func saveJSONSidecar(transcript: Transcript, beside srtURL: URL) -> URL? {
        let url = jsonSidecarURL(besideSRT: srtURL)
        guard let data = encodeJSONSidecar(transcript) else {
            Self.log("JSON-сайдкар не сериализовался: кью \(transcript.segments.count), слова теряются — остаётся только SRT")
            return nil
        }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            Self.log("JSON-сайдкар записать не удалось (\(error)): кью \(transcript.segments.count), слова теряются — остаётся только SRT")
            return nil
        }
    }

    nonisolated static func encodeJSONSidecar(_ transcript: Transcript) -> Data? {
        try? JSONEncoder().encode(transcript)
    }

    /// Чтение JSON-сайдкара: пословная разбивка и вероятности сохраняются целиком
    nonisolated static func parseJSONSidecar(at url: URL) -> Transcript? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let transcript = try? JSONDecoder().decode(Transcript.self, from: data) else { return nil }
        return transcript.segments.isEmpty ? nil : transcript
    }

    nonisolated static func log(_ message: String) {
        transcriptionLogger.notice("\(message, privacy: .public)")
    }

    /// Maps a user language hint to a Whisper 2-letter code, or nil to auto-detect.
    /// Accepts codes ("es") and common names ("Spanish", "español").
    static func languageCode(from hint: String) -> String? {
        let h = hint.trimmed.lowercased()
        guard !h.isEmpty else { return nil }
        let names: [String: String] = [
            "spanish": "es", "español": "es", "espanol": "es", "castellano": "es",
            "english": "en", "inglés": "en", "ingles": "en",
            "portuguese": "pt", "português": "pt", "portugues": "pt",
            "french": "fr", "français": "fr", "francais": "fr",
            "german": "de", "alemán": "de", "aleman": "de", "deutsch": "de",
            "italian": "it", "italiano": "it",
            "catalan": "ca", "català": "ca",
        ]
        if let mapped = names[h] { return mapped }
        if h.count == 2 { return h }     // already a code
        return nil
    }

    // MARK: - Sidecar discovery + parsing

    /// Ищет сайдкары рядом с видео (`.srt` / `.vtt`).
    /// JSON-сайдкар (`<basename>.shortcast.json`) предпочтительнее: в нём есть слова
    /// и вероятности, а SRT/VTT — только текст и тайминги.
    private static func findSidecar(for videoURL: URL) -> URL? {
        sidecarCandidates(for: videoURL).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Все кандидаты сайдкара в порядке надёжности: JSON рядом, затем SRT и VTT,
    /// потом фолбэк-кеш
    nonisolated static func sidecarCandidates(for videoURL: URL) -> [URL] {
        let base = videoURL.deletingPathExtension()
        var candidates = [base.appendingPathExtension("shortcast").appendingPathExtension("json")]
        candidates.append(contentsOf: ["srt", "vtt"].map { base.appendingPathExtension($0) })
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let name = videoURL.lastPathComponent
            candidates.append(caches.appendingPathComponent(name + ".shortcast.json"))
            candidates.append(caches.appendingPathComponent(name + ".srt"))
        }
        return candidates
    }

    /// Прогоняет сайдкары по порядку и возвращает первый читаемый: битый JSON не должен
    /// утянуть фильм в 74-минутный перепрогон Whisper, когда рядом лежит валидный SRT.
    nonisolated static func loadSidecar(for videoURL: URL) -> Transcript? {
        for url in sidecarCandidates(for: videoURL) where FileManager.default.fileExists(atPath: url.path) {
            if let parsed = loadSidecar(at: url), !parsed.segments.isEmpty {
                return parsed
            }
        }
        return nil
    }

    /// Читает сайдкар по расширению: `.json` — полные данные, иначе SRT/VTT-парсер
    nonisolated static func loadSidecar(at url: URL) -> Transcript? {
        url.pathExtension.lowercased() == "json" ? parseJSONSidecar(at: url) : parseSubtitles(at: url)
    }

    /// Parses an `.srt` or `.vtt` file into a `Transcript`. Tolerant of both
    /// `,` and `.` millisecond separators and optional cue indices/headers.
    nonisolated static func parseSubtitles(at url: URL) -> Transcript? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }

        var segments: [TranscriptSegment] = []
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = text.components(separatedBy: "\n")
        
        var currentStart: Double?
        var currentEnd: Double?
        var currentTextLines: [String] = []
        /// Пустая строка — разделитель кью в SRT/VTT. После неё строка из одних цифр —
        /// номер СЛЕДУЮЩЕЙ кью, а не текст: без этой проверки «27» приклеивалось к
        /// предыдущей реплике («…не натаскать в дом грязь. 27») и выходило на экран.
        var afterBlankLine = false
        
        func commitSegment() {
            if let s = currentStart, let e = currentEnd {
                let text = currentTextLines.joined(separator: " ").cleanedTranscriptText
                if !text.isEmpty {
                    segments.append(TranscriptSegment(start: s, end: e, text: text))
                }
            }
            currentStart = nil
            currentEnd = nil
            currentTextLines = []
        }
        
        for line in lines {
            if line.contains("-->") {
                commitSegment()
                afterBlankLine = false
                let parts = line.components(separatedBy: "-->")
                if parts.count == 2, let s = timecode(parts[0]), let e = timecode(parts[1]) {
                    currentStart = s
                    currentEnd = e
                }
            } else {
                if currentStart != nil {
                    let trimmedLine = line.trimmingCharacters(in: .whitespaces)
                    if trimmedLine.isEmpty {
                        afterBlankLine = true
                    } else {
                        if !(afterBlankLine && trimmedLine.allSatisfy(\.isNumber)) {
                            currentTextLines.append(trimmedLine)
                        }
                        afterBlankLine = false
                    }
                }
            }
        }
        commitSegment()
        
        guard !segments.isEmpty else { return nil }
        return Transcript(segments: segments, language: nil)
    }

    /// Parses `HH:MM:SS,mmm` / `MM:SS.mmm` (cue settings after the time ignored).
    nonisolated static func timecode(_ raw: String) -> Double? {
        let token = raw.trimmed
            .split(separator: " ").first.map(String.init) ?? raw.trimmed
        let normalized = token.replacingOccurrences(of: ",", with: ".")
        let fields = normalized.split(separator: ":").map { Double($0) ?? 0 }
        switch fields.count {
        case 3: return fields[0] * 3600 + fields[1] * 60 + fields[2]
        case 2: return fields[0] * 60 + fields[1]
        case 1: return fields[0]
        default: return nil
        }
    }
}

enum TranscriptionError: LocalizedError {
    case noAudio
    case modelUnavailable
    case empty

    var errorDescription: String? {
        switch self {
        case .noAudio:          return "That video has no audio to transcribe."
        case .modelUnavailable: return "The transcription model couldn't be loaded."
        case .empty:            return "No speech was found in that video."
        }
    }
}
