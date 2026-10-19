import Foundation
import Testing
@testable import Shortcast

@Suite("Embedded Subtitle Service Tests")
struct EmbeddedSubtitleServiceTests {

    /// Хронометраж живого фильма из замеров (9827.9 с) — для порогов гейта.
    private let film = 9827.9

    private func track(
        _ id: Int,
        language: String?,
        title: String? = nil,
        forced: Bool = false,
        default isDefault: Bool = false,
        codec: String = "subrip"
    ) -> EmbeddedSubtitleService.TextTrackInfo {
        EmbeddedSubtitleService.TextTrackInfo(
            id: id, language: language, title: title,
            isForced: forced, isDefault: isDefault, codec: codec)
    }

    /// Кью без слов — ровно форма SRT-парсера: чернилом считается интервал самой кью.
    private func cue(start: Double, seconds: Double, text: String) -> TranscriptSegment {
        TranscriptSegment(start: start, end: start + seconds, text: text)
    }

    /// Дорожка из `count` кью по `seconds` каждой, разложенных по всему хронометражу.
    private func trackTranscript(cues count: Int, seconds: Double, duration: Double) -> Transcript {
        let step = duration / Double(count)
        return Transcript(
            segments: (0..<count).map { index in
                cue(start: Double(index) * step, seconds: seconds, text: "реплика \(index)")
            },
            language: nil
        )
    }

    /// Кеш Whisper: несёт вероятности декодера — в отличие от авторовой дорожки.
    private func whisperCache(cues count: Int, duration: Double) -> Transcript {
        let step = duration / Double(max(1, count))
        return Transcript(
            segments: (0..<count).map { index in
                TranscriptSegment(
                    start: Double(index) * step,
                    end: Double(index) * step + 1.28,
                    text: "кью \(index)",
                    words: [WordTimestamp(word: "кью", start: Double(index) * step, end: Double(index) * step + 1.28)],
                    avgLogprob: -0.29687440395355225,
                    noSpeechProb: 0.0)
            },
            language: "ru"
        )
    }

    private var fullRussian: EmbeddedSubtitleService.TextTrackInfo {
        track(5, language: "rus", title: "Полные")
    }

    // MARK: - 1…3: выбор дорожки

    @Test("выбор дорожки: язык аудио важнее forced и title")
    func testAudioLanguageBeatsForcedAndTitle() {
        let candidates = [
            track(4, language: "rus", title: "Форсированные", forced: true),
            fullRussian,
            track(6, language: "eng", title: "Полные", default: true),
        ]
        let picked = EmbeddedSubtitleService.pick(candidates: candidates, audioLanguages: ["ru"], hint: "")
        #expect(picked?.id == 5)
        // Совпадение с языком аудио важнее диспозиции default у чужой дорожки
        #expect(picked?.isForced == false)
    }

    @Test("трёхбуквенный код ffprobe совпадает с двухбуквенным языком аудио")
    func testThreeLetterCodeMatchesTwoLetterAudioLanguage() {
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("rus") == "ru")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("UKR") == "uk")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("eng") == "en")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("deu") == "de")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("ger") == "de")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("fra") == "fr")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("fre") == "fr")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("spa") == "es")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("ita") == "it")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("por") == "pt")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("jpn") == "ja")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("kor") == "ko")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("zho") == "zh")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("chi") == "zh")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("ru-RU") == "ru")
        #expect(EmbeddedSubtitleService.normalizeLanguageCode(nil) == nil)
        #expect(EmbeddedSubtitleService.normalizeLanguageCode("  ") == nil)

        let picked = EmbeddedSubtitleService.pick(
            candidates: [fullRussian], audioLanguages: ["ru"], hint: "")
        #expect(picked?.id == 5)
    }

    @Test("без совпадения языков дорожка не выбирается")
    func testNoLanguageMatchPicksNothing() {
        let candidates = [
            track(4, language: "rus", title: "Форсированные", forced: true),
            fullRussian,
        ]
        // Русские субтитры на английскую звуковую дорожку на экран попасть не должны
        #expect(EmbeddedSubtitleService.pick(candidates: candidates, audioLanguages: ["en"], hint: "") == nil)
        // …но явный запрос пользователя (hint) — тоже совпадение
        #expect(EmbeddedSubtitleService.pick(candidates: candidates, audioLanguages: ["en"], hint: "ru")?.id == 5)
        // Дорожка без языка в метаданных не выбирается никогда
        #expect(EmbeddedSubtitleService.pick(
            candidates: [track(7, language: nil)], audioLanguages: ["ru"], hint: "ru") == nil)
    }

    @Test("форсированная дорожка узнаётся по title, когда диспозиция пустая")
    func testForcedTrackRecognizedFromTitle() {
        // Живой замер: у дорожки «Форсированные» диспозиция forced пустая
        let candidates = [
            track(4, language: "rus", title: "Форсированные"),
            fullRussian,
        ]
        #expect(EmbeddedSubtitleService.pick(candidates: candidates, audioLanguages: ["ru"], hint: "")?.id == 5)
        #expect(EmbeddedSubtitleService.looksForced(title: "Форсированные"))
        #expect(!EmbeddedSubtitleService.looksForced(title: "Полные"))
    }

    // MARK: - 4…5: гейт диалогов

    @Test("гейт бракует форсированную дорожку")
    func testGateRejectsForcedTrack() {
        // Замер живой форсированной дорожки: 55 кью, медиана 2.21 с, покрытие ~1%
        let forced = trackTranscript(cues: 55, seconds: 2.21, duration: film)
        let gate = EmbeddedSubtitleService.dialogueGate(forced, filmDuration: film)
        #expect(!gate.accepted)
        #expect(gate.report.contains("кью 55"))
        #expect(gate.report.contains("при пороге 60"))
        #expect(gate.report.contains("покрытие 1.2%"))
    }

    @Test("гейт принимает полную дорожку")
    func testGateAcceptsFullDialogueTrack() {
        // Замер полной русской дорожки: 1071 кью, медиана ~2 с, покрытие 0.22
        let full = trackTranscript(cues: 1071, seconds: 2.04, duration: film)
        let gate = EmbeddedSubtitleService.dialogueGate(full, filmDuration: film)
        #expect(gate.accepted)
        #expect(gate.report.contains("кью 1071"))
        #expect(!gate.report.contains("отвергнуто"))
    }

    @Test("гейт бракует дорожку без диалогов в хвосте и с раздутыми кью")
    func testGateRejectsTrackWithoutTailOrWithBloatedCues() {
        // Обрывается на трети фильма — это не дорожка диалогов всего хронометража
        let truncated = Transcript(
            segments: (0..<200).map { cue(start: Double($0) * 16.0, seconds: 2.0, text: "реплика \($0)") },
            language: nil)
        let tailGate = EmbeddedSubtitleService.dialogueGate(truncated, filmDuration: film)
        #expect(!tailGate.accepted)
        #expect(tailGate.report.contains("отвергнуто"))

        // Медиана кью вне коридора 0.5…8 с — дорожка песен или длинных вставок, не диалоги
        let bloated = trackTranscript(cues: 300, seconds: 12.0, duration: film)
        let medianGate = EmbeddedSubtitleService.dialogueGate(bloated, filmDuration: film)
        #expect(!medianGate.accepted)
        #expect(medianGate.report.contains("вне коридора"))

        // Хронометраж недоступен — гейт не запускается (и не пускает дорожку на экран)
        #expect(!EmbeddedSubtitleService.dialogueGate(fullRussianOnly, filmDuration: 0).accepted)
    }

    private var fullRussianOnly: Transcript {
        Transcript(segments: [cue(start: 0, seconds: 2, text: "реплика")], language: nil)
    }

    // MARK: - 6: синтез пословных таймингов

    @Test("синтез слов не меняет текст и границы, ставит последнее слово ровно на конец кью")
    func testWordSynthesisKeepsTextAndBounds() {
        let source = Transcript(segments: [
            cue(start: 10, seconds: 4, text: "первое слово третье четвёртое"),
            cue(start: 20, seconds: 2, text: "одиночное"),
            cue(start: 30, seconds: 1, text: "   "),
        ], language: nil)
        let synthesized = EmbeddedSubtitleService.synthesizeWordTimings(source)

        #expect(synthesized.segments.count == source.segments.count)
        #expect(synthesized.language == nil)
        for (index, segment) in synthesized.segments.enumerated() {
            let original = source.segments[index]
            // Текст и границы кью не тронуты, вероятностей как не было
            #expect(segment.text == original.text)
            #expect(segment.start == original.start)
            #expect(segment.end == original.end)
            #expect(segment.avgLogprob == nil)
            #expect(segment.noSpeechProb == nil)

            if index == 2 {
                // Пустая кью остаётся без слов: выдумывать речь незачем
                #expect(segment.words.isEmpty)
                continue
            }
            #expect(!segment.words.isEmpty)
            #expect(segment.words.first!.start >= segment.start)
            // Монотонность внутри кью
            for word in segment.words {
                #expect(word.end >= word.start)
                #expect(word.start >= segment.start)
                #expect(word.end <= segment.end)
            }
            for pair in 1..<segment.words.count {
                #expect(segment.words[pair].start >= segment.words[pair - 1].end)
            }
            // Хвост фразы обязан кончаться ровно на конце кью, иначе его режет рендер
            #expect(segment.words.last!.end == segment.end)
        }

        // Детерминизм: повторный синтез ничего не сдвигает
        #expect(EmbeddedSubtitleService.synthesizeWordTimings(synthesized) == synthesized)
        // Границы пропорциональны числу символов: «первое»(6), «слово»(5), «третье»(6),
        // «четвёртое»(9) — всего 26 символов на 4 с кью
        let cue = synthesized.segments[0]
        #expect(cue.words.count == 4)
        #expect(abs((cue.words[3].end - cue.words[3].start) - 4.0 * 9.0 / 26.0) < 0.001)
        #expect(cue.words[3].end - cue.words[3].start > cue.words[1].end - cue.words[1].start)
    }

    @Test("после синтеза чернила кью покрывают её целиком — покрытие не падает")
    func testSynthesizedWordsKeepCoverage() {
        let source = trackTranscript(cues: 60, seconds: 2.0, duration: 1200)
        let before = TranscriptMetrics.coverage(segments: source.segments, in: 0...1200)
        let after = TranscriptMetrics.coverage(segments: EmbeddedSubtitleService.synthesizeWordTimings(source).segments, in: 0...1200)
        #expect(after >= before - 0.001)
    }

    // MARK: - 7: приоритет над кешем

    @Test("приоритет над Whisper-кешем только когда кеш — Whisper")
    func testPriorityOverWhisperCacheOnlyWhenCacheIsWhisper() {
        let full = trackTranscript(cues: 1071, seconds: 2.04, duration: film)
        let whisper = whisperCache(cues: 441, duration: film)
        let authored = Transcript(segments: whisper.segments.map {
            TranscriptSegment(start: $0.start, end: $0.end, text: $0.text)
        }, language: "ru")

        #expect(TranscriptionService.isWhisperDerived(whisper))
        #expect(!TranscriptionService.isWhisperDerived(authored))
        // Сайдкар помечен как Whisper-производный, дорожка проходит гейт — заменяем
        #expect(TranscriptionService.shouldPreferEmbedded(sidecar: whisper, filmDuration: film, embedded: full))
        // Авторы кеш уже точный — идемпотентность: дорожка больше не переизвлекается
        #expect(!TranscriptionService.shouldPreferEmbedded(sidecar: authored, filmDuration: film, embedded: full))
        // Whisper-кеш, но дорожка не диалоговая — оставляем кеш
        #expect(!TranscriptionService.shouldPreferEmbedded(
            sidecar: whisper, filmDuration: film, embedded: trackTranscript(cues: 55, seconds: 2.21, duration: film)))
        #expect(!TranscriptionService.shouldPreferEmbedded(sidecar: nil, filmDuration: film, embedded: full))
    }

    // MARK: - 8: битая/пустая дорожка не блокирует Whisper

    @Test("битая/пустая дорожка не блокирует Whisper")
    func testBrokenTrackDoesNotBlockWhisper() {
        let whisper = whisperCache(cues: 441, duration: film)
        let empty = Transcript(segments: [], language: nil)

        // Пустой разбор (экран ffmpeg ничего не дал) — гейт бракует, приоритет не переключается
        #expect(!EmbeddedSubtitleService.dialogueGate(empty, filmDuration: film).accepted)
        #expect(!TranscriptionService.shouldPreferEmbedded(sidecar: whisper, filmDuration: film, embedded: empty))
        #expect(!TranscriptionService.shouldPreferEmbedded(sidecar: whisper, filmDuration: film, embedded: nil))

        // Мусор вместо JSON ffprobe и непустые текстовые дорожки — пустой список, а не сбой
        #expect(EmbeddedSubtitleService.parseTrackList(data: Data("не json".utf8)).isEmpty)
        #expect(EmbeddedSubtitleService.parseTrackList(data: Data(#"{"streams":[]}"#.utf8)).isEmpty)
        #expect(EmbeddedSubtitleService.textTrack(from: ["index": 0, "codec_type": "video"]) == nil)
        #expect(EmbeddedSubtitleService.textTrack(from: ["index": 5, "codec_type": "subtitle"])?.codec == "unknown")

        // Битые кью (нулевая длительность) не раздувают чернила
        let broken = Transcript(segments: (0..<100).map { TranscriptSegment(start: Double($0) * 10, end: Double($0) * 10, text: "кью") }, language: nil)
        #expect(!EmbeddedSubtitleService.dialogueGate(broken, filmDuration: film).accepted)
        #expect(EmbeddedSubtitleService.synthesizeWordTimings(broken).segments.allSatisfy { $0.words.isEmpty })

        // Нет исходного контейнера — тихий отказ от дорожки, конвейер идёт как сегодня
        let missing = EmbeddedSubtitleService.projectSourceURL(
            projectSource: URL(fileURLWithPath: "/tmp/shortcast-нет-такого-файла.mkv"),
            proxyURL: URL(fileURLWithPath: "/tmp/shortcast-прокси.mp4"))
        #expect(missing == nil)
    }

    @Test("карта ffmpeg читает дорожку по абсолютному индексу потока")
    func testExtractArgumentsMapAbsoluteStreamIndex() {
        let source = URL(fileURLWithPath: "/tmp/фильм.mkv")
        let output = URL(fileURLWithPath: "/tmp/дорожка.srt")
        let arguments = EmbeddedSubtitleService.extractArguments(sourceURL: source, track: fullRussian, output: output)
        #expect(arguments.contains("-y"))
        #expect(arguments.argumentsMapValue == "0:5")
        #expect(arguments.contains("/tmp/дорожка.srt"))
    }

    @Test("языки аудио берутся из контейнера в нормализованном виде")
    func testAudioLanguagesAreNormalized() {
        let tracks = [
            AudioTrackInfo(id: 1, audioIndex: 0, title: nil, language: "rus", codec: "ac3", channels: 6, isDefault: true, isForced: false),
            AudioTrackInfo(id: 2, audioIndex: 1, title: nil, language: "rus", codec: "ac3", channels: 2, isDefault: false, isForced: false),
            AudioTrackInfo(id: 3, audioIndex: 2, title: nil, language: "eng", codec: "ac3", channels: 2, isDefault: false, isForced: false),
            AudioTrackInfo(id: 4, audioIndex: 3, title: nil, language: nil, codec: "ac3", channels: 2, isDefault: false, isForced: false),
        ]
        #expect(EmbeddedSubtitleService.audioLanguages(of: tracks) == ["ru", "ru", "en"])
    }

    @Test("разбор ffprobe оставляет только текстовые дорожки с их диспозициями")
    func testParseTrackListKeepsSubtitleStreams() {
        let json = Data("""
        {"streams":[
          {"index":0,"codec_name":"hevc","codec_type":"video"},
          {"index":1,"codec_name":"ac3","codec_type":"audio","tags":{"language":"rus"}},
          {"index":4,"codec_name":"subrip","codec_type":"subtitle","disposition":{"forced":0,"default":0},"tags":{"language":"rus","title":"Форсированные"}},
          {"index":5,"codec_name":"subrip","codec_type":"subtitle","disposition":{"forced":0,"default":1},"tags":{"language":"rus","title":"Полные"}},
          {"index":6,"codec_name":"hdmv_pgs_subtitle","codec_type":"subtitle","disposition":{"forced":1},"tags":{"language":"eng"}}
        ]}
        """.utf8)
        let tracks = EmbeddedSubtitleService.parseTrackList(data: json)
        #expect(tracks.count == 3)
        #expect(tracks.map(\.id) == [4, 5, 6])
        #expect(tracks[0].isForced)
        #expect(tracks[1].isDefault)
        #expect(tracks[2].codec == "hdmv_pgs_subtitle")
        // Диспозиция forced у третьей дорожки стоит, а язык не совпадает с дабляжем
        #expect(EmbeddedSubtitleService.pick(candidates: tracks, audioLanguages: ["ru"], hint: "")?.id == 5)
    }

    @Test("медиана длительности кью — по замеру дорожки")
    func testMedianCueDuration() {
        let segments = [
            cue(start: 0, seconds: 2.0, text: "а"),
            cue(start: 10, seconds: 1.0, text: "б"),
            cue(start: 20, seconds: 3.0, text: "в"),
            cue(start: 30, seconds: 4.0, text: "г"),
        ]
        #expect(EmbeddedSubtitleService.medianCueDuration(of: segments) == 2.5)
        #expect(EmbeddedSubtitleService.medianCueDuration(of: []) == 0)
    }

    @Test("SRT-парсер не клеит номер следующей кью к тексту предыдущей")
    func testParserDropsNextCueIndexNumber() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcast-test-\(UUID().uuidString).srt")
        // Ровно форма, которую пишет ffmpeg при извлечении дорожки (и `formatAsSRT`)
        try """
        1
        00:05:54,699 --> 00:05:57,659
        Первая реплика целиком.

        2
        00:06:00,496 --> 00:06:04,996
        Вторая реплика целиком.

        3
        00:06:05,960 --> 00:06:07,880
        Третья реплика первым слоем.
        Третья реплика вторым слоем.

        4
        00:06:09,589 --> 00:06:11,549
        Четвёртая реплика.
        """.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let parsed = try #require(TranscriptionService.parseSubtitles(at: url))
        #expect(parsed.segments.count == 4)
        #expect(parsed.segments[0].text == "Первая реплика целиком.")
        #expect(parsed.segments[1].text == "Вторая реплика целиком.")
        // Многострочная кью остаётся многострочной — номер следующей всё равно вне текста
        #expect(parsed.segments[2].text == "Третья реплика первым слоем. Третья реплика вторым слоем.")
        #expect(parsed.segments[3].text == "Четвёртая реплика.")
        // Ни один текст не кончается служебным номером кью
        #expect(parsed.segments.allSatisfy { !($0.text.last?.isNumber ?? false) })
    }

    // MARK: - Ремонт сохранённого кеша (точка входа конвейера)

    /// Диалоговая дорожка, проходящая гейт: 120 кью по 3 с на первых 360 с фильма.
    private func gatePassingDialogue(withEvidence: Bool) -> Transcript {
        Transcript(
            segments: (0..<120).map { index in
                TranscriptSegment(
                    start: Double(index) * 3, end: Double(index) * 3 + 3,
                    text: "Реплика номер \(index) из диалогов фильма",
                    avgLogprob: withEvidence ? -0.4 : nil)
            },
            language: "ru"
        )
    }

    @Test("лечится только Whisper-кеш: авторовый сайдкар остаётся нетронутым")
    func onlyWhisperCacheIsReplaced() {
        let authored = gatePassingDialogue(withEvidence: false)
        let whisper = gatePassingDialogue(withEvidence: true)
        #expect(!TranscriptionService.isWhisperDerived(authored))
        #expect(TranscriptionService.isWhisperDerived(whisper))
        // Авторы уже точны — менять их на дорожку из контейнера незачем.
        // Хронометраж фикстуры = 400 с: иначе её хвост (360 с) не проходит гейт по живому фильму.
        #expect(!TranscriptionService.shouldPreferEmbedded(
            sidecar: authored, filmDuration: 400, embedded: authored))
        #expect(TranscriptionService.shouldPreferEmbedded(
            sidecar: whisper, filmDuration: 400, embedded: authored))
    }

    @Test("копия Whisper-кеша пишется ровно один раз перед перезаписью")
    @MainActor
    func whisperSidecarsAreBackedUpOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcast-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = directory.appendingPathComponent("film.mp4")
        let srt = directory.appendingPathComponent("film.srt")
        try "1\n00:00:01,000 --> 00:00:03,000\nПривет\n\n"
            .write(to: srt, atomically: true, encoding: .utf8)

        #expect(TranscriptionService.backupWhisperSidecars(for: video) == 1)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("film.whisper.srt.bak").path))
        // Повторный прогон не перетирает единственную копию исходника
        #expect(TranscriptionService.backupWhisperSidecars(for: video) == 0)
        // Кеша на диске нет — копировать нечего, и это не путь в Whisper
        #expect(TranscriptionService.backupWhisperSidecars(
            for: directory.appendingPathComponent("absent.mp4")) == 0)
    }

    @Test("без исходного контейнера ремонта не бывает")
    @MainActor
    func noSourceContainerMeansNoRepair() async {
        let service = TranscriptionService()
        let repaired = await service.repairedCachedTranscript(
            fromEmbeddedTrackFor: URL(fileURLWithPath: "/tmp/shortcast-absent-proxy.mp4"),
            existing: gatePassingDialogue(withEvidence: true),
            languageHint: "ru",
            modelCacheDir: nil,
            sourceURL: nil
        )
        #expect(repaired == nil)
    }
}

private extension [String] {
    /// Значение флага `-map` из разобранных аргументов ffmpeg.
    var argumentsMapValue: String? {
        guard let index = firstIndex(of: "-map"), index + 1 < count else { return nil }
        return self[index + 1]
    }
}
