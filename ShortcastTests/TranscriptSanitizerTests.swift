import Testing
import Foundation
@testable import Shortcast

@Suite("Transcript Sanitizer Tests")
struct TranscriptSanitizerTests {

    @Test("Surrounding music notes are stripped from transcript text")
    func testMusicNotesStrippedAroundText() {
        #expect("♪♪ Музыка ♪".cleanedTranscriptText == "Музыка")
        #expect("♫some text♫".cleanedTranscriptText == "some text")
    }

    @Test("Bracketed music marker plus notes collapses to empty string")
    func testBracketedMusicAndNotesBecomeEmpty() {
        #expect("[музыка] ♪♪".cleanedTranscriptText == "")
    }

    @Test("Single music note inside a phrase is removed without breaking the sentence")
    func testSingleNoteInsideSentence() {
        #expect("«Счастье» — это ♪ выбор".cleanedTranscriptText == "«Счастье» — это выбор")
    }

    @Test("Legacy markers still clean: [Music], <|0.00|> tokens and VTT headers")
    func testLegacyMarkersRegression() {
        #expect("Hello [Music] world".cleanedTranscriptText == "Hello world")
        #expect("<|0.00|>Hello".cleanedTranscriptText == "Hello")

        let vtt = "WEBVTT\nKind: captions\nLanguage: en\n00:00:01,000 --> 00:00:02,500\nHello world"
        #expect(vtt.cleanedTranscriptText == "Hello world")
    }

    // MARK: - TranscriptSanitizer (чистка чужеродного мусора)

    /// Кинофильм на русском с латинским мусорным хвостом Whisper (реальные образцы
    /// «Бегущего по лезвию 2049») и водяным знаком на кириллице
    private func makeCyrillicFilmTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 14.0, text: "Я видел корабли, горящие над Орионом.", words: []),
                TranscriptSegment(start: 20.0, end: 24.0, text: "Мы сидели за столом и говорили о пустяках весь вечер.", words: []),
                TranscriptSegment(start: 30.0, end: 34.0, text: "Это была моя ошибка, и я это признаю перед всеми.", words: []),
                TranscriptSegment(start: 40.0, end: 44.0, text: "Каждый день я возвращался к этой мысли снова и снова.", words: []),
                TranscriptSegment(start: 50.0, end: 54.0, text: "Он сказал, что больше никогда не вернётся домой.", words: []),
                TranscriptSegment(start: 60.0, end: 64.0, text: "Тишина! Весь зал замер в ожидании.", words: []),
                TranscriptSegment(start: 70.0, end: 74.0, text: "Дальше мы просто молча смотрели друг на друга.", words: []),
                TranscriptSegment(start: 80.0, end: 84.0, text: "Доверяй, но проверяй — так учил его отец.", words: []),
                TranscriptSegment(start: 90.0, end: 93.0, text: "В этой тишине никто не дышал.", words: []),
                TranscriptSegment(start: 100.0, end: 104.0, text: "Последние слова перед долгим молчанием.", words: []),
                TranscriptSegment(start: 110.0, end: 112.0, text: "Да.", words: []),
                // Латинский мусор безмолвного хвоста — галлюцинации Whisper
                TranscriptSegment(start: 9300.0, end: 9310.0, text: "Sous-titrage FR Pays de l'Oise", words: []),
                TranscriptSegment(start: 9310.0, end: 9320.0, text: "© BF-WATCH TV 2021", words: []),
                TranscriptSegment(start: 9320.0, end: 9330.0, text: "In this video I show you how to make a simple and easy", words: []),
                TranscriptSegment(start: 9330.0, end: 9340.0, text: "Gå inn i bygget.", words: []),
                // Короткое междометие чужим алфавитом — живая речь, оставляем
                TranscriptSegment(start: 9340.0, end: 9342.0, text: "Okay!", words: []),
                // Водяной знак релизеров на кириллице — не контент фильма
                TranscriptSegment(start: 9350.0, end: 9360.0, text: "Субтитры сделал неизвестный автор.", words: [])
            ],
            language: "en" // Whisper ошибся: 92% контента — кириллица
        )
    }

    /// Мультимножество токенов: по нему проверяем, что чистка не переписала тексты
    private func tokenCounts(_ segments: [TranscriptSegment]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for segment in segments {
            for token in segment.text.split(whereSeparator: { $0.isWhitespace }) {
                counts[String(token), default: 0] += 1
            }
        }
        return counts
    }

    @Test("Cyrillic film drops Latin junk tail and Cyrillic watermarks, keeps real speech")
    func testCyrillicFilmLatinJunkDropped() {
        let result = TranscriptSanitizer.sanitize(makeCyrillicFilmTranscript())
        #expect(result.dropped == 5)
        // Общее число выбросов обязано раскладываться по правилам: иначе новое правило,
        // сработавшее мимо цели, съел бы живые реплики под тем же счётчиком.
        #expect(result.drops == TranscriptDropStats(watermark: 3, foreignScript: 2))
        #expect(result.drops.nameList == 0)
        #expect(result.drops.duplicate == 0)
        #expect(result.drops.total == result.dropped)
        #expect(result.drops.logLine.contains("водяные знаки 3"))
        #expect(result.drops.logLine.contains("чужой алфавит 2"))

        let texts = result.transcript.segments.map(\.text)
        #expect(!texts.contains("Sous-titrage FR Pays de l'Oise"))
        #expect(!texts.contains("© BF-WATCH TV 2021"))
        #expect(!texts.contains("In this video I show you how to make a simple and easy"))
        #expect(!texts.contains("Gå inn i bygget."))
        #expect(!texts.contains("Субтитры сделал неизвестный автор."))

        // Легитимная кириллическая речь (включая короткие реплики) и междометия целы
        #expect(texts.contains("Я видел корабли, горящие над Орионом."))
        #expect(texts.contains("Да."))
        #expect(texts.contains("Okay!"))
        #expect(result.transcript.segments.count == 12)
    }

    @Test("Sanitizer relabels Whisper's wrong language to the detected Cyrillic one")
    func testLanguageRelabelEnToRu() {
        let result = TranscriptSanitizer.sanitize(makeCyrillicFilmTranscript())
        #expect(result.relabeledLanguage == true)
        #expect(result.transcript.language == "ru")
    }

    @Test("язык из настроек не перекрачивается автоопределением")
    func testLanguageHintPinsTheLabel() {
        // Человек зафиксировал язык в настройках: автораспознание по тексту обязано
        // оставить метку в покое, иначе выбор человека теряется на каждом фильме.
        // Расхождение при этом не может уйти молча — оно видно строкой `languageConflict`.
        let result = TranscriptSanitizer.sanitize(makeCyrillicFilmTranscript(), languageHint: "ru")
        #expect(result.relabeledLanguage == false)
        #expect(result.transcript.language == "en")
        #expect(result.languageConflict != nil)
        #expect(result.languageConflict?.contains("en") == true)
        #expect(result.languageConflict?.contains("ru") == true)
    }

    @Test("чистка чинит 27-секундную кью и возвращает число починенных операций")
    func testSanitizerRepairsTimingsAndReportsThem() {        // Живой дефект: одна кью на 27.68 с с горсткой DTW-слов. Мусора в тексте нет,
        // так что весь результат чистки — ремонт таймингов, и он обязан быть виден числом
        // (`retimed` больше нет: счётчики теперь разложены по операциям).
        let tokens = (1...12).map { "слово\($0)" }
        let step = 27.68 / Double(tokens.count)
        let words = tokens.enumerated().map { index, token in
            WordTimestamp(
                word: token,
                start: 1_000 + Double(index) * step,
                end: 1_000 + Double(index) * step + step * 0.8)
        }
        let long = TranscriptSegment(
            start: 1_000,
            end: 1_027.68,
            text: tokens.joined(separator: " "),
            words: words)
        let short = TranscriptSegment(
            start: 1_100,
            end: 1_103,
            text: "Короткая реплика без дефекта.",
            words: [WordTimestamp(word: "реплика ", start: 1_100, end: 1_101)])
        let transcript = Transcript(segments: [long, short], language: "ru")

        let result = TranscriptSanitizer.sanitize(transcript)

        #expect(result.dropped == 0)
        #expect(result.repairs.split + result.repairs.trimmed > 0)
        // ни одной кью вне коридора не осталось, тексты целы
        #expect(result.transcript.segments.allSatisfy {
            TranscriptMetrics.cueDuration($0) <= TranscriptMetrics.maxCueSeconds
        })
        #expect(tokenCounts(result.transcript.segments) == tokenCounts(transcript.segments))
        #expect(result.transcript.language == "ru")
        // идемпотентность: второй проход по уже вычищенному транскрипту ничего не чинит
        let again = TranscriptSanitizer.sanitize(result.transcript)
        #expect(again.repairs.isEmpty)
        #expect(again.transcript == result.transcript)
    }

    @Test("Pure English film transcript is not mangled by the sanitizer")
    func testEnglishFilmUntouched() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 0.0, end: 4.0, text: "I've seen things you people wouldn't believe.", words: []),
                TranscriptSegment(start: 10.0, end: 14.0, text: "Attack ships on fire off the shoulder of Orion.", words: []),
                TranscriptSegment(start: 20.0, end: 24.0, text: "All those moments will be lost in time, like tears in rain.", words: [])
            ],
            language: "en"
        )
        let result = TranscriptSanitizer.sanitize(transcript)
        #expect(result.dropped == 0)
        #expect(result.relabeledLanguage == false)
        #expect(result.transcript == transcript)

        // Тонкая обёртка возвращает оригинальный экземпляр без изменений
        #expect(TranscriptSanitizer.sanitized(transcript) == transcript)
    }

    @Test("Balanced bilingual transcript without a dominant script stays unchanged")
    func testBilingualTranscriptUnchanged() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 0.0, end: 4.0, text: "Привет, как дела у тебя сейчас?", words: []),
                TranscriptSegment(start: 10.0, end: 14.0, text: "Hello there, how are you doing today?", words: []),
                TranscriptSegment(start: 20.0, end: 24.0, text: "Мы сидели и разговаривали весь вечер.", words: []),
                TranscriptSegment(start: 30.0, end: 34.0, text: "We sat and talked all evening long.", words: [])
            ],
            language: "en"
        )
        let result = TranscriptSanitizer.sanitize(transcript)
        #expect(result.dropped == 0)
        #expect(result.relabeledLanguage == false)
        #expect(result.transcript == transcript)
    }

    // MARK: - Правила по форме текста (список имён в тишине, дословное эхо)

    /// Форма «список имён»: токены с заглавной буквы, ни одного знака концевого предложения
    private static let tailNameList = "Анна Петровна Иван Николаевич"

    /// Та же форма, но в громком окне: правило обязано требовать тишину, а не одну форму
    private static let nameFormInVoicedWindow = "Пётр Сергеевич Иван Петрович"

    /// Живая реплика, закрывающая сцену
    private static let closingLine = "И на этом наш разговор закончился."

    /// Дословное эхо Whisper (≥duplicateMinWords слов) и его второй прогон другим регистром
    private static let echoedLine = "Мы сидели за столом и говорили о пустяках весь вечер."
    private static let echoedAgain = "мы сидели за столом и говорили о пустяках весь вечер"

    /// Плотная озвученная сцена + тихий хвост титров со списком имён. Только форма:
    /// ни одного имени или фразы из реального фильма.
    private func makeQuietTailTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 0.0, end: 4.0, text: "Мы долго шли по пустой улице и молчали.", words: []),
                TranscriptSegment(start: 5.0, end: 9.0, text: "Фонари гасли один за другим без всякой причины.", words: []),
                TranscriptSegment(start: 10.0, end: 14.0, text: "Он остановился и впервые заговорил первым.", words: []),
                // форма списка имён в громком окне — остаётся
                TranscriptSegment(start: 15.0, end: 18.0, text: Self.nameFormInVoicedWindow, words: []),
                // последняя живая реплика уже в тишине — остаётся (тишина сама по себе не мусор)
                TranscriptSegment(start: 9_000.0, end: 9_005.0, text: Self.closingLine, words: []),
                // титровый список имён в тихом окне — выбрасывается
                TranscriptSegment(start: 9_100.0, end: 9_104.0, text: Self.tailNameList, words: [])
            ],
            language: nil
        )
    }

    @Test("список имён в тихом хвосте выбрасывается, реплика остаётся")
    func testNameListInQuietTailDroppedDialogueSurvives() {
        let transcript = makeQuietTailTranscript()
        // фикстура самодостаточна: правило срабатывает по форме + тишине, а не по тексту
        #expect(TranscriptSanitizer.looksLikeNameList(Self.tailNameList))
        #expect(TranscriptSanitizer.looksLikeNameList(Self.nameFormInVoicedWindow))
        #expect(TranscriptMetrics.isInQuietWindow(transcript.segments[5], among: transcript.segments))
        #expect(!TranscriptMetrics.isInQuietWindow(transcript.segments[3], among: transcript.segments))

        let result = TranscriptSanitizer.sanitize(transcript)

        // сработало ровно одно правило, ровно на одном сегменте
        #expect(result.drops == TranscriptDropStats(nameList: 1))
        #expect(result.dropped == 1)
        #expect(result.dropped == result.drops.total)
        #expect(result.repairs.total == 0)
        #expect(result.relabeledLanguage == false)
        #expect(result.transcript.segments.count == transcript.segments.count - 1)
        // числа правила обязаны читаться в логе деградации
        #expect(result.drops.logLine.contains("списки имён 1"))

        let texts = result.transcript.segments.map(\.text)
        #expect(!texts.contains(Self.tailNameList))
        // живая кириллическая реплика из озвученного окна цела
        for line in ["Мы долго шли по пустой улице и молчали.",
                     "Фонари гасли один за другим без всякой причины.",
                     "Он остановился и впервые заговорил первым.",
                     Self.closingLine] {
            #expect(texts.contains(line))
        }
        // та же форма в громком окне не выбрасывается: условие тишины обязательно
        #expect(texts.contains(Self.nameFormInVoicedWindow))
        // порядок и тайминги оставленных реплик не тронуты
        #expect(result.transcript.segments.map(\.start) == [0.0, 5.0, 10.0, 15.0, 9_000.0])

        // чистка идёт на каждой загрузке проекта — второй прогон ничего не выбрасывает
        let again = TranscriptSanitizer.sanitize(result.transcript)
        #expect(again.dropped == 0)
        #expect(again.drops.isEmpty)
        #expect(again.transcript == result.transcript)
    }

    /// Одна и та же длинная строка звучит дважды (эхо Whisper), короткие повторы — законны
    private func makeEchoTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 0.0, end: 4.0, text: "Первая реплика длинной сцены перед эхом.", words: []),
                TranscriptSegment(start: 10.0, end: 14.0, text: Self.echoedLine, words: []),
                TranscriptSegment(start: 15.0, end: 18.0, text: "Это была моя ошибка.", words: []),
                // то же предложение другим регистром и без точки — нормализация обязана сравнить
                TranscriptSegment(start: 20.0, end: 24.0, text: Self.echoedAgain, words: []),
                TranscriptSegment(start: 25.0, end: 28.0, text: "Тишина в зале была оглушительной", words: []),
                TranscriptSegment(start: 30.0, end: 33.0, text: "Тишина в зале была оглушительной.", words: []),
                TranscriptSegment(start: 35.0, end: 38.0, text: "Это была моя ошибка.", words: []),
                TranscriptSegment(start: 40.0, end: 44.0, text: "Финальная реплика сцены закрывает этот эпизод.", words: [])
            ],
            language: nil
        )
    }

    @Test("повтор строки ≥6 слов остаётся только один раз")
    func testVerbatimEchoOfLongLineKeptOnce() {
        let transcript = makeEchoTranscript()
        // порог по форме: 10 слов — эхо, 4 и 5 слов — законный повтор фильма
        #expect(TranscriptSanitizer.duplicatedLineIndexes(transcript.segments) == [3])

        let result = TranscriptSanitizer.sanitize(transcript)

        #expect(result.drops == TranscriptDropStats(duplicate: 1))
        #expect(result.dropped == 1)
        #expect(result.dropped == result.drops.total)
        #expect(result.drops.nameList == 0)
        #expect(result.drops.watermark == 0)
        #expect(result.drops.foreignScript == 0)
        #expect(result.repairs.total == 0)
        #expect(result.drops.logLine.contains("повторы 1"))

        let texts = result.transcript.segments.map(\.text)
        // осталось первое вхождение, второе вырезано
        #expect(texts.filter { $0.contains("сидели за столом") }.count == 1)
        #expect(texts.contains(Self.echoedLine))
        #expect(!texts.contains(Self.echoedAgain))
        #expect(result.transcript.segments.map(\.start) == [0.0, 10.0, 15.0, 25.0, 30.0, 35.0, 40.0])
        // повторы короче `duplicateMinWords` слов фильм вправе сказать дважды
        #expect(texts.filter { $0 == "Это была моя ошибка." }.count == 2)
        #expect(texts.filter { $0.hasPrefix("Тишина в зале была оглушительной") }.count == 2)

        let again = TranscriptSanitizer.sanitize(result.transcript)
        #expect(again.dropped == 0)
        #expect(again.drops.isEmpty)
        #expect(again.transcript == result.transcript)
    }

    // MARK: - Метка языка: микро-обрывки не должны её менять

    /// Реплики без имён и фраз из фильма — только форма
    private static let longSpeech: [String] = [
        "Мы долго шли по пустой улице и молчали о самом важном.",
        "Фонари гасли один за другим, и никто не решался заговорить первым.",
        "Он остановился у калитки и впервые за весь вечер поднял глаза.",
        "Эта история тянулась с самой осени и не собиралась заканчиваться.",
        "Она поставила чашку на стол и села напротив, не сказав ни слова.",
        "Мы сидели за столом и говорили о пустяках, чтобы не говорить о главном.",
        "Запахи дождя и мокрого асфальта наполнили всю маленькую комнату.",
        "Тишина в зале стала настолько плотной, что слышалось собственное дыхание.",
        "Последние слова перед долгим молчанием остались между нами двоими.",
        "Каждый день я возвращался к этой мысли и всякий раз находил новый смысл.",
        "Дальше мы просто смотрели друг на друга и ждали, пока начнётся дождь.",
        "Я поставил запись на стол и впервые заговорил о том, что видел."
    ]

    /// Второй алфавит — чтобы половины образца заведомо разошлись
    private static let longSpeechLatin: [String] = [
        "The rain had been falling on the empty street for hours without stopping.",
        "He stopped at the gate and for the first time that evening looked up.",
        "This story had been going since autumn and showed no sign of ending.",
        "She put the cup on the table and sat down opposite without a word.",
        "We talked about small things at the table to avoid the important one.",
        "The smell of wet asphalt filled the whole small and quiet room."
    ]

    /// Междометия в одно слово: ни морфологии, ни лексики, но именно они и решили
    /// голосование детектора на живом фильме («kk» вместо «ru»)
    private static let interjections: [String] = ["Да.", "Нет.", "Ох.", "Okay."]

    /// Кью на `index * 2с`, длительностью `seconds` — всегда внутри коридора таймингов,
    /// чтобы тест метки языка не зацепил ремонт кью
    private func cue(_ index: Int, _ text: String, seconds: Double) -> TranscriptSegment {
        TranscriptSegment(start: Double(index) * 2.0, end: Double(index) * 2.0 + seconds, text: text, words: [])
    }

    @Test("метка языка не скачет на микро-сегментах")
    func testLanguageLabelDoesNotJumpOnMicroSegments() {
        // 1. Одни междометия: образец короче порога — метку не трогаем вообще
        let micro = Transcript(
            segments: Self.interjections.enumerated().map { cue($0.offset, $0.element, seconds: 0.5) },
            language: "kk"
        )
        let microSample = TranscriptSanitizer.languageSample(of: micro.segments)
        #expect(microSample.isEmpty)
        #expect(microSample.count < TranscriptSanitizer.minLanguageSampleChars)
        let microResult = TranscriptSanitizer.sanitize(micro)
        #expect(microResult.relabeledLanguage == false)
        #expect(microResult.transcript.language == "kk")
        #expect(microResult.dropped == 0)
        #expect(microResult.repairs.total == 0)
        #expect(microResult.transcript == micro)

        // 2. Живая речь вперемешку с междометиями: в образец попадают только реплики
        // ≥2 слов, поэтому голосует длина текста, а не количество обрывков
        var mixed: [TranscriptSegment] = []
        for index in 0..<(Self.longSpeech.count * 2) {
            mixed.append(index.isMultiple(of: 2)
                ? cue(index, Self.longSpeech[index / 2], seconds: 1.8)
                : cue(index, Self.interjections[(index / 2) % Self.interjections.count], seconds: 0.5))
        }
        let sample = TranscriptSanitizer.languageSample(of: mixed)
        #expect(sample.count >= TranscriptSanitizer.minLanguageSampleChars)
        #expect(!sample.contains("Да."))
        #expect(!sample.contains("Okay"))
        let mixedResult = TranscriptSanitizer.sanitize(Transcript(segments: mixed, language: "kk"))
        #expect(mixedResult.relabeledLanguage == true)
        #expect(mixedResult.transcript.language == "ru")
        // междометия — живая речь: ни один сегмент не выброшен, тайминги не тронуты
        #expect(mixedResult.dropped == 0)
        #expect(mixedResult.drops.isEmpty)
        #expect(mixedResult.repairs.total == 0)
        #expect(mixedResult.transcript.segments.count == mixed.count)
        let texts = mixedResult.transcript.segments.map(\.text)
        #expect(texts.contains("Да."))
        #expect(texts.contains("Okay."))
        // верная метка не перезаписывается
        let alreadyRight = TranscriptSanitizer.sanitize(Transcript(segments: mixed, language: "ru"))
        #expect(alreadyRight.relabeledLanguage == false)
        #expect(alreadyRight.transcript == Transcript(segments: mixed, language: "ru"))

        // 3. Образец длинный, но половины разошлись (рус + англ) — вывод ненадёжен,
        // и метка остаётся как была: именно так не появляется «kk» на русском фильме
        let halves = Self.longSpeech.prefix(6).enumerated().map { cue($0.offset, $0.element, seconds: 1.8) }
            + Self.longSpeechLatin.enumerated().map { cue(6 + $0.offset, $0.element, seconds: 1.8) }
        let halvesSample = TranscriptSanitizer.languageSample(of: halves)
        #expect(halvesSample.count >= TranscriptSanitizer.minLanguageSampleChars)
        let halvesResult = TranscriptSanitizer.sanitize(Transcript(segments: halves, language: "kk"))
        #expect(halvesResult.relabeledLanguage == false)
        #expect(halvesResult.transcript.language == "kk")
        #expect(halvesResult.dropped == 0)
        #expect(halvesResult.transcript == Transcript(segments: halves, language: "kk"))

        // 4. Ровная кириллическая речь с латинской меткой — исправляется как раньше
        let plain = Self.longSpeech.enumerated().map { cue($0.offset, $0.element, seconds: 1.8) }
        let plainResult = TranscriptSanitizer.sanitize(Transcript(segments: plain, language: "en"))
        #expect(plainResult.relabeledLanguage == true)
        #expect(plainResult.transcript.language == "ru")
        #expect(plainResult.dropped == 0)
    }
}
