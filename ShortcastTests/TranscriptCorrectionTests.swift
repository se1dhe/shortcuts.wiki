import Testing
import Foundation
@testable import Shortcast

@Suite("Transcript Correction Tests")
struct TranscriptCorrectionTests {

    // MARK: (a) TranscriptSuspicion

    @Test("Подозрительный сегмент из одного слова помечается tooShort")
    func testTooShortFlag() {
        let segment = TranscriptSegment(start: 0, end: 1.0, text: "Да", avgLogprob: -0.4, noSpeechProb: 0.1)
        #expect(TranscriptSuspicion.flags(for: segment) == [.tooShort])
        #expect(TranscriptSuspicion.isSuspicious(segment))
    }

    @Test("Авторовая дорожка без вероятностей декодера не теряет однословные реплики")
    func testAuthoringTrackCuesAreNeverSuspicious() {
        // 13.4% кью полной диалоговой дорожки однословные («Да.», «Уходи.») — без следов
        // работы декодера это настоящие реплики, а не галлюцинация Whisper.
        let oneWord = TranscriptSegment(start: 100, end: 101, text: "Да")
        #expect(TranscriptSuspicion.flags(for: oneWord) == [])
        #expect(!TranscriptSuspicion.isSuspicious(oneWord))

        let repeated = TranscriptSegment(start: 102, end: 108, text: "нет нет нет нет нет")
        #expect(TranscriptSuspicion.flags(for: repeated) == [])
    }

    @Test("Низкий avgLogprob помечается lowConfidence")
    func testLowConfidenceFlag() {
        let segment = TranscriptSegment(start: 0, end: 3.0, text: "Совершенно нормальная фраза", avgLogprob: -1.5)
        #expect(TranscriptSuspicion.flags(for: segment) == [.lowConfidence])
    }

    @Test("Высокий noSpeechProb помечается highNoSpeech")
    func testHighNoSpeechFlag() {
        let segment = TranscriptSegment(start: 0, end: 3.0, text: "Совершенно нормальная фраза", noSpeechProb: 0.9)
        #expect(TranscriptSuspicion.flags(for: segment) == [.highNoSpeech])
    }

    @Test("Токен, повторённый 4+ раза подряд, помечается repetitionLoop")
    func testRepetitionLoopFlag() {
        let loop = TranscriptSegment(start: 0, end: 4.0, text: "поехали поехали поехали поехали", avgLogprob: -0.4)
        #expect(TranscriptSuspicion.flags(for: loop) == [.repetitionLoop])

        let triple = TranscriptSegment(start: 0, end: 3.0, text: "поехали поехали поехали", avgLogprob: -0.4)
        #expect(!TranscriptSuspicion.flags(for: triple).contains(.repetitionLoop))
    }

    @Test("Чистый сегмент не получает флагов; пороги не включаются на границе")
    func testCleanSegmentHasNoFlags() {
        let clean = TranscriptSegment(
            start: 0, end: 3.0, text: "Мы встретились в странный период моей жизни",
            avgLogprob: -0.4, noSpeechProb: 0.1)
        #expect(TranscriptSuspicion.flags(for: clean) == [])
        #expect(!TranscriptSuspicion.isSuspicious(clean))

        let atThreshold = TranscriptSegment(
            start: 0, end: 2.0, text: "Ровно на пороге",
            avgLogprob: -1.0, noSpeechProb: 0.6)
        #expect(TranscriptSuspicion.flags(for: atThreshold) == [])
    }

    @Test("Флаги комбинируются в каноническом порядке")
    func testCombinedFlags() {
        let segment = TranscriptSegment(
            start: 0, end: 3.0, text: "Совершенно нормальная фраза",
            avgLogprob: -1.5, noSpeechProb: 0.9)
        #expect(TranscriptSuspicion.flags(for: segment) == [.lowConfidence, .highNoSpeech])
    }

    // MARK: (b) Парсер + применение правок (без LLM)

    private func makeTranscript() -> Transcript {
        Transcript(segments: [
            TranscriptSegment(start: 0, end: 2.0, text: "Первый сегмент диалога"),
            TranscriptSegment(start: 2.5, end: 5.0, text: "Второй сегмент диалога"),
            TranscriptSegment(start: 5.5, end: 8.0, text: "Третий сегмент диалога"),
        ], language: "ru")
    }

    @Test("Валидный JSON применяет только перечисленные сегменты")
    func testValidPayloadAppliesListedSegmentsOnly() {
        let transcript = makeTranscript()
        let payload = #"[{"id": 1, "text": "Исправленный второй сегмент"}]"#
        let result = TranscriptCorrectionService.applyPayload(payload, to: transcript)
        #expect(result.transcript.segments[0].text == "Первый сегмент диалога")
        #expect(result.transcript.segments[1].text == "Исправленный второй сегмент")
        #expect(result.transcript.segments[2].text == "Третий сегмент диалога")
        #expect(result.transcript.segments[1].start == 2.5)
        #expect(result.transcript.segments[1].end == 5.0)
        #expect(result.applied.count == 1)
        #expect(result.applied.first?.original == "Второй сегмент диалога")
        #expect(result.applied.first?.corrected == "Исправленный второй сегмент")
    }

    @Test("Пустой массив правок не меняет транскрипт")
    func testEmptyArrayAppliesNothing() {
        let transcript = makeTranscript()
        let result = TranscriptCorrectionService.applyPayload("[]", to: transcript)
        #expect(result.transcript == transcript)
        #expect(result.applied.isEmpty)
    }

    @Test("Невалидный JSON возвращает исходный транскрипт без правок")
    func testMalformedPayloadReturnsOriginal() {
        let transcript = makeTranscript()
        let result = TranscriptCorrectionService.applyPayload("я вообще не JSON", to: transcript)
        #expect(result.transcript == transcript)
        #expect(result.applied.isEmpty)
        #expect(TranscriptCorrectionService.parseCorrections(from: "я вообще не JSON") == nil)
    }

    @Test("Правка с id вне диапазона и текст-дубликат пропускаются")
    func testOutOfRangeAndDuplicateCorrectionsSkipped() {
        let transcript = makeTranscript()
        let payload = #"[{"id": 42, "text": "Несуществующий"}, {"id": 0, "text": "Первый сегмент диалога"}]"#
        let result = TranscriptCorrectionService.applyPayload(payload, to: transcript)
        #expect(result.transcript == transcript)
        #expect(result.applied.isEmpty)
    }

    @Test("Парсер снимает markdown-обёртку и мусор вокруг массива")
    func testParserStripsMarkdown() {
        let raw = """
        Вот исправления:
        ```json
        [{"id": 0, "text": "Лучше"}]
        ```
        Надеюсь, помогло.
        """
        let parsed = TranscriptCorrectionService.parseCorrections(from: raw)
        #expect(parsed == [TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Лучше")])
    }

    // MARK: (c) Правило wordTimestamps

    @Test("Равное число слов сохраняет wordTimestamps, иное — сбрасывает")
    func testWordCountRule() {
        let words = [
            WordTimestamp(word: "Привет", start: 0, end: 0.5),
            WordTimestamp(word: "мир", start: 0.5, end: 1.0),
        ]
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 0, end: 1.0, text: "Привет мир", words: words)
        ], language: "ru")

        let sameCount = TranscriptCorrectionService.applyPayload(
            #"[{"id": 0, "text": "Привет, друг"}]"#, to: transcript)
        #expect(sameCount.transcript.segments[0].words == words)

        let differentCount = TranscriptCorrectionService.applyPayload(
            #"[{"id": 0, "text": "Привет мой дорогой друг"}]"#, to: transcript)
        #expect(differentCount.transcript.segments[0].words.isEmpty)
        #expect(differentCount.transcript.segments[0].start == 0)
        #expect(differentCount.transcript.segments[0].end == 1.0)
    }

    // MARK: (d) CorrectionGlossary

    @Test("Пустой глоссарий даёт пустой promptBlock; append добавляет пару")
    func testGlossaryAppendAndEmptyBlock() {
        var glossary = CorrectionGlossary()
        #expect(glossary.pairs.isEmpty)
        #expect(glossary.promptBlock().isEmpty)

        glossary.append(original: "Тайлер Дёртен", corrected: "Тайлер Дёрден")
        #expect(glossary.pairs.count == 1)
        #expect(glossary.pairs.last! == ("Тайлер Дёртен", "Тайлер Дёрден"))
        #expect(glossary.promptBlock() == "Тайлер Дёртен→Тайлер Дёрден")
    }

    @Test("Повторный append обновляет запись и переносит её в конец (LRU)")
    func testGlossaryLRURefresh() {
        var glossary = CorrectionGlossary()
        glossary.append(original: "Тайлер Дёртен", corrected: "Тайлер Дёрден")
        glossary.append(original: "Марла Сигорни", corrected: "Марла Сингер")
        glossary.append(original: "Тайлер Дёртен", corrected: "Тайлер Дёрден")
        #expect(glossary.pairs.count == 2)
        #expect(glossary.pairs.last?.0 == "Тайлер Дёртен")
        #expect(glossary.pairs.first?.0 == "Марла Сигорни")
    }

    @Test("Глоссарий капает на 300 записях: переполнение вытесняет самую старую")
    func testGlossaryEvictionCap() {
        var glossary = CorrectionGlossary()
        for i in 0..<305 {
            glossary.append(original: "bad\(i)", corrected: "good\(i)")
        }
        #expect(glossary.pairs.count == 300)
        #expect(glossary.pairs.first! == ("bad5", "good5"))
        #expect(glossary.pairs.last! == ("bad304", "good304"))
    }

    @Test("promptBlock капает на limit строк и берёт самые свежие пары")
    func testPromptBlockCap() {
        var glossary = CorrectionGlossary()
        for i in 0..<65 {
            glossary.append(original: "a\(i)", corrected: "b\(i)")
        }
        let block = glossary.promptBlock()
        #expect(block.components(separatedBy: "\n").count == 60)
        #expect(!block.contains("a0→b0"))
        #expect(block.contains("a64→b64"))
        #expect(glossary.promptBlock(limit: 5).components(separatedBy: "\n").count == 5)
    }

    @Test("Глоссарий кругтрипит через Codable без потери порядка")
    func testGlossaryCodableRoundTrip() throws {
        var glossary = CorrectionGlossary()
        glossary.append(original: "бойцовский клюб", corrected: "бойцовский клуб")
        glossary.append(original: "Роберт Палтино", corrected: "Эдвард Нортон")
        let data = try JSONEncoder().encode(glossary)
        let decoded = try JSONDecoder().decode(CorrectionGlossary.self, from: data)
        #expect(decoded == glossary)
        #expect(decoded.promptBlock() == glossary.promptBlock())
    }

    // MARK: (e) Codable-транскрипта с confidence-полями

    @Test("Транскрипт с confidence-полями кругтрипит через JSON")
    func testTranscriptConfidenceRoundTrip() throws {
        let segment = TranscriptSegment(
            start: 0, end: 2.5, text: "Привет мир",
            words: [WordTimestamp(word: "Привет", start: 0, end: 1.0)],
            avgLogprob: -0.35, noSpeechProb: 0.12)
        let transcript = Transcript(segments: [segment], language: "ru")

        let data = try JSONEncoder().encode(transcript)
        let decoded = try JSONDecoder().decode(Transcript.self, from: data)
        #expect(decoded == transcript)
        #expect(decoded.segments[0].avgLogprob == -0.35)
        #expect(decoded.segments[0].noSpeechProb == 0.12)
    }

    @Test("Легаси-JSON без confidence-полей декодируется в nil")
    func testLegacyTranscriptDecodesWithoutConfidence() throws {
        let legacy = """
        {"segments":[{"start":0.0,"end":2.5,"text":"Привет мир","words":[]}],"language":"ru"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Transcript.self, from: legacy)
        #expect(decoded.segments.count == 1)
        #expect(decoded.segments[0].text == "Привет мир")
        #expect(decoded.segments[0].avgLogprob == nil)
        #expect(decoded.segments[0].noSpeechProb == nil)
    }

    // MARK: (f) Пер-чанковый race коррекции (таймаут/сбой одного чанка не сжигает проход)

    private func makeChunkyTranscript() -> Transcript {
        Transcript(segments: [
            TranscriptSegment(start: 0, end: 2.0, text: "Подозрительный сегмент раз"),
            TranscriptSegment(start: 2.5, end: 5.0, text: "Соседний контекстный сегмент"),
            TranscriptSegment(start: 5.5, end: 8.0, text: "Ещё один контекстный сегмент"),
            TranscriptSegment(start: 8.5, end: 11.0, text: "Подозрительный сегмент четыре"),
        ], language: "ru")
    }

    /// Два ручных чанка (чанкер склеил бы их на маленьком тексте): [0,1] и [2,3],
    /// подозрительные — 0 и 3; промпт чанка 2 отличаем по маркеру "[3]".
    private func makeTwoChunks() -> [TranscriptCorrectionService.Chunk] {
        [
            TranscriptCorrectionService.Chunk(indices: [0, 1], suspicious: [0], chars: 30),
            TranscriptCorrectionService.Chunk(indices: [2, 3], suspicious: [3], chars: 30),
        ]
    }

    @Test("Все чанки отвечают — статус completed, правки всех чанков накоплены")
    func testRunnerAllChunksOk() async {
        let transcript = makeChunkyTranscript()
        let outcome = await TranscriptCorrectionService.correctChunksWithRunner(
            transcript,
            chunks: makeTwoChunks(),
            runner: { prompt in
                if prompt.contains("[3]") {
                    return [TranscriptCorrectionService.SegmentCorrection(id: 3, text: "Исправленный четвёртый сегмент")]
                }
                return [TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент")]
            })
        #expect(outcome.status == .completed)
        #expect(outcome.corrections == [
            TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент"),
            TranscriptCorrectionService.SegmentCorrection(id: 3, text: "Исправленный четвёртый сегмент"),
        ])
    }

    @Test("Раннер спит дольше таймаута на чанке 2 — timedOut, правки чанка 1 сохранены")
    func testRunnerSleepsPastTimeout() async {
        let transcript = makeChunkyTranscript()
        let outcome = await TranscriptCorrectionService.correctChunksWithRunner(
            transcript,
            chunks: makeTwoChunks(),
            runner: { prompt in
                if prompt.contains("[3]") {
                    try? await Task.sleep(nanoseconds: 1_000_000_000) // 1s >> таймаута 0.1s
                    return nil
                }
                return [TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент")]
            },
            timeout: 0.1)
        #expect(outcome.status == .timedOut)
        #expect(outcome.corrections == [
            TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент"),
        ])
    }

    @Test("Раннер возвращает nil на чанке 2 — failed с частичными правками чанка 1")
    func testRunnerNilFailsWithPartialCorrections() async {
        let transcript = makeChunkyTranscript()
        let outcome = await TranscriptCorrectionService.correctChunksWithRunner(
            transcript,
            chunks: makeTwoChunks(),
            runner: { prompt in
                prompt.contains("[3]")
                    ? nil
                    : [TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент")]
            })
        #expect(outcome.status == .failed)
        #expect(outcome.corrections == [
            TranscriptCorrectionService.SegmentCorrection(id: 0, text: "Исправленный первый сегмент"),
        ])
    }

    @Test("Пустой список подозрительных сегментов — completed без правок и без вызовов раннера")
    func testEmptySuspiciousListCompletesWithZeroChanges() async {
        let transcript = makeChunkyTranscript()
        let chunks = TranscriptCorrectionService.chunks(segments: transcript.segments, suspicious: [])
        #expect(chunks.isEmpty)
        let outcome = await TranscriptCorrectionService.correctChunksWithRunner(
            transcript,
            chunks: chunks,
            runner: { _ in
                Issue.record("Runner must not be called for an empty chunk list")
                return nil
            })
        #expect(outcome.status == .completed)
        #expect(outcome.corrections.isEmpty)
    }
}
