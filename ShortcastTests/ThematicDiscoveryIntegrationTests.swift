import Testing
import Foundation
@testable import Shortcast

@Suite("ThematicDiscovery Integration Tests")
struct ThematicDiscoveryIntegrationTests {

    // Без modelManager всегда исполняется фолбэк-путь: жанровая матрица + подтверждение
    // реальными строками транскрипта. Per-film таблиц больше нет, поэтому одна и та же
    // жанровая комбинация обязана давать одни и те же темы при любом названии фильма.

    @Test("фолбэк не содержит таблицы фильмов: одинаковый материал даёт одинаковые темы при разных названиях")
    func testFallbackHasNoPerFilmTable() async throws {
        let service = LongformThematicService()

        let segments = [
            TranscriptSegment(start: 10.0, end: 18.0, text: "Он держит всю власть в этом городе.", words: []),
            TranscriptSegment(start: 25.0, end: 33.0, text: "Власть не терпит соперников, запомни это.", words: []),
            TranscriptSegment(start: 40.0, end: 48.0, text: "Кто решает, где чья власть, тот и платит.", words: [])
        ]
        let transcript = Transcript(segments: segments, language: "ru")

        let revolver = try await service.discoverThematicAnalysis(
            from: transcript,
            movieTitle: "Револьвер",
            movieOverview: "Фильм Гая Ричи о Джейке Грине и игре с собственным эго.",
            genres: ["криминал", "драма"]
        )
        let unknown = try await service.discoverThematicAnalysis(
            from: transcript,
            movieTitle: "Неизвестный фильм 2026",
            movieOverview: nil,
            genres: ["криминал", "драма"]
        )

        // Никакой захардкоженной таблицы под конкретные фильмы: темы берутся из жанровой матрицы…
        #expect(revolver.primaryConcept.word == "Власть")
        #expect(revolver.allConcepts.map { $0.word } == unknown.allConcepts.map { $0.word })
        // …и название фильма не подменяет разбор сюжетными пересказами
        #expect(!revolver.aiReasoning.contains("Джейка Грина"))
        #expect(revolver.aiReasoning.contains("жанровой матрицы"))
        // счётчик в тексте = число реальных носителей слова темы
        #expect(revolver.aiReasoning.contains("Слово темы (стемм «власт») найдено в 3 репликах из 3"))
        // Тема главного концепта подтверждена реальными строками транскрипта
        #expect(revolver.primaryConcept.isPrimaryChoice == true)
        #expect(revolver.primaryConcept.quoteGrounded == true)
        // …и это ЗАМЕНА вместо реплик модели, а не «проверенные реплики»
        #expect(revolver.primaryConcept.quoteSource == .themeWordRescue)
        #expect(revolver.primaryConcept.modelQuotesVerified == false)
        #expect(revolver.aiReasoning.contains("реплик от модели нет"))
        // хранимые строки — дословный транскрипт
        #expect(!revolver.primaryConcept.groundedQuotes.isEmpty)
        for line in revolver.primaryConcept.groundedQuotes {
            #expect(transcript.fullText.contains(line), "строка не из транскрипта: «\(line)»")
        }
    }

    @Test("жанровая тема без реплик транскрипта уступает главную подтверждённой альтернативе")
    func testFallbackPromotesGroundedTheme() async throws {
        let service = LongformThematicService()

        let segments = [
            TranscriptSegment(start: 5.0, end: 12.0, text: "Это настоящая свобода, о которой мы говорили.", words: []),
            TranscriptSegment(start: 20.0, end: 27.0, text: "Свободы в этом городе больше нет.", words: []),
            TranscriptSegment(start: 30.0, end: 38.0, text: "Свобода измеряется ценой, которую платишь.", words: []),
            TranscriptSegment(start: 45.0, end: 50.0, text: "Проверка связи, приём.", words: []),
            TranscriptSegment(start: 55.0, end: 61.0, text: "Ну что, договорились?", words: [])
        ]
        let transcript = Transcript(segments: segments, language: "ru")

        // sciFi-матрица начинается с «Реальность», но в транскрипте подтверждается только «Свобода»
        let result = try await service.discoverThematicAnalysis(
            from: transcript,
            movieTitle: "Тестовый фильм",
            movieOverview: nil,
            genres: ["фантастика"]
        )

        #expect(result.primaryConcept.word == "Свобода")
        #expect(result.primaryConcept.isPrimaryChoice == true)
        #expect(result.primaryConcept.groundedQuotes.count == 3)
        #expect(result.aiReasoning.contains("в 3 репликах из 5"))
        #expect(result.aiReasoning.contains("подтверждено 3 реальными строками"))
        // «Реальность» не получила подтверждения — её обоснование не переезжает к «Свободе»
        #expect(result.primaryConcept.quoteSource == .themeWordRescue)
        #expect(result.alternativeConcepts.contains { $0.word == "Реальность" } == true)
    }

    @Test("пустой транскрипт даёт честные нули вместо выдуманных подтверждений")
    func testFallbackOnEmptyTranscriptIsHonest() async throws {
        let service = LongformThematicService()
        let transcript = Transcript(segments: [], language: "ru")

        let result = try await service.discoverThematicAnalysis(
            from: transcript,
            movieTitle: "Фильм без диалогов",
            movieOverview: nil,
            genres: []
        )

        #expect(result.primaryConcept.word == "Выбор")
        #expect(result.primaryConcept.groundedQuotes.isEmpty)
        #expect(result.primaryConcept.quoteSource == .notGrounded)
        #expect(result.primaryConcept.quoteGrounded == false)
        // при нуле носителей текст не имеет права обещать «найденные формы»
        #expect(result.aiReasoning.contains("не найдено ни в одной реплике из 0"))
        #expect(result.aiReasoning.contains("подтверждено 0 реальными строками"))
        #expect(!result.aiReasoning.contains("формы найдены"))
        #expect(result.aiReasoning.contains("Ни одна из 5 тем не подтверждена ни одной дословной строкой транскрипта"))
    }

    @Test("транскрипт без слова темы не заземляет матрицу: ложные стеммы не подтверждают")
    func testFallbackRejectsWhenTranscriptSpeaksNothing() async throws {
        let service = LongformThematicService()
        let transcript = Transcript(segments: [
            TranscriptSegment(start: 2.0, end: 9.0, text: "Мы всё сделали правильно, абсолютно правильно.", words: []),
            TranscriptSegment(start: 12.0, end: 20.0, text: "Наш офис в центре, в центре всего квартала.", words: [])
        ], language: "ru")

        // драма-матрица открывается «Выбором», тема «Правда» в списке есть — но в кадре только
        // «правильно» и «центр», которые раньше считались подтверждениями стемма
        let result = try await service.discoverThematicAnalysis(
            from: transcript,
            movieTitle: "Фильм без темы",
            movieOverview: nil,
            genres: ["драма"]
        )

        #expect(result.primaryConcept.quoteGrounded == false)
        #expect(result.primaryConcept.groundedQuotes.isEmpty)
        #expect(result.aiReasoning.contains("подтверждено 0 реальными строками"))
        #expect(result.aiReasoning.contains("не найдено ни в одной реплике из 2"))
        #expect(!result.aiReasoning.contains("формы найдены"))
        // ни одна тема не подтверждена: голова выбрана по порядку, и причина выбора говорит это вслух
        #expect(result.primaryConcept.isPrimaryChoice == true)
        #expect(result.aiReasoning.contains("Ни одна из 5 тем не подтверждена ни одной дословной строкой транскрипта"))
        #expect(result.aiReasoning.contains("по порядку, а не по доказательствам"))
    }
}
