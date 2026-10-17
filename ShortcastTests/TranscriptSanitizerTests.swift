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

    @Test("Cyrillic film drops Latin junk tail and Cyrillic watermarks, keeps real speech")
    func testCyrillicFilmLatinJunkDropped() {
        let result = TranscriptSanitizer.sanitize(makeCyrillicFilmTranscript())
        #expect(result.dropped == 5)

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
}
