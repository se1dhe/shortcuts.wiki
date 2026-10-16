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
}
