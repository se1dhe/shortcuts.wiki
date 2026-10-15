import Testing
import Foundation
@testable import Shortcast

@Suite("Longform Act Naming Tests")
struct LongformActNamingTests {

    @Test("Parser accepts canonical JSON array of 4 acts")
    func testParseValidArray() {
        let json = """
        [
          {"type": "hook", "title": "Точка слома", "dramaticBeat": "Герой теряет опору."},
          {"type": "downfall", "title": "Ночлег в метро", "dramaticBeat": "Дно отчаяния."},
          {"type": "struggle", "title": "Бег наперегонки", "dramaticBeat": "Последний шанс."},
          {"type": "catharsis", "title": "Слезы победы", "dramaticBeat": "Триумф над судьбой."}
        ]
        """
        let descriptors = LongformActNamingService.parseActDescriptors(from: json)
        #expect(descriptors?.count == 4)
        #expect(descriptors?[0].type == .hook)
        #expect(descriptors?[0].title == "Точка слома")
        #expect(descriptors?[3].type == .catharsis)
        #expect(descriptors?[3].beat == "Триумф над судьбой.")
    }

    @Test("Parser tolerates markdown wrapper, object envelope and missing dramaticBeat")
    func testParseTolerantForms() {
        let wrapped = """
        ```json
        {"acts": [
          {"type": "hook", "title": "Х"},
          {"type": "downfall", "title": "Y"},
          {"type": "struggle", "title": "Z"},
          {"type": "catharsis", "title": "W", "dramaticBeat": "Финал."}
        ]}
        ```
        """
        let descriptors = LongformActNamingService.parseActDescriptors(from: wrapped)
        #expect(descriptors?.count == 4)
        #expect(descriptors?[0].beat == "")
        #expect(descriptors?[3].beat == "Финал.")
    }

    @Test("Parser accepts Russian rawValue act types")
    func testParseRussianTypes() {
        let json = """
        [
          {"type": "Хук и Тезис", "title": "Х"},
          {"type": "Падение и Испытание", "title": "Y"},
          {"type": "Борьба и Упорство", "title": "Z"},
          {"type": "Катарсис и Прорыв", "title": "W"}
        ]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: json)?.count == 4)
    }

    @Test("Parser rejects wrong order, missing titles, wrong count and garbage")
    func testParseInvalid() {
        let wrongOrder = """
        [{"type":"downfall","title":"A"},{"type":"hook","title":"B"},{"type":"struggle","title":"C"},{"type":"catharsis","title":"D"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: wrongOrder) == nil)

        let missingTitle = """
        [{"type":"hook","title":" "},{"type":"downfall","title":"B"},{"type":"struggle","title":"C"},{"type":"catharsis","title":"D"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: missingTitle) == nil)

        let tooFew = """
        [{"type":"hook","title":"A"},{"type":"downfall","title":"B"}]
        """
        #expect(LongformActNamingService.parseActDescriptors(from: tooFew) == nil)

        #expect(LongformActNamingService.parseActDescriptors(from: "не json") == nil)
    }

    private func makeTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 80.0, end: 95.0, text: "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.", words: []),
                TranscriptSegment(start: 1600.0, end: 1640.0, text: "Это была роковая ошибка. Я потерял все деньги и контроль.", words: []),
                TranscriptSegment(start: 2400.0, end: 2450.0, text: "Мы должны бороться и выстоять против всех правил.", words: []),
                TranscriptSegment(start: 3200.0, end: 3245.0, text: "Теперь я свободен от иллюзии и понимаю правду.", words: [])
            ],
            language: "ru"
        )
    }

    private func makeConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Судьба",
            tagline: "Случайных встреч не бывает.",
            philosophicalPremise: "Каждый выбор, который кажется случайным, предопределён.",
            suggestedTitle: "Ты когда-нибудь задумывался, что твоя жизнь — это чей-то ответ?",
            accentColorHex: "#F5D020"
        )
    }

    private func makeLLMActs() -> [LongformActDescriptor] {
        [
            LongformActDescriptor(type: .hook, title: "Начало пути", beat: "Бит 1"),
            LongformActDescriptor(type: .downfall, title: "Тяжёлая потеря", beat: "Бит 2"),
            LongformActDescriptor(type: .struggle, title: "Последний рывок", beat: "Бит 3"),
            LongformActDescriptor(type: .catharsis, title: "Свет в конце", beat: "Бит 4")
        ]
    }

    @Test("buildArc prefers valid LLM act names over template descriptors")
    func testBuildArcUsesLLMActs() async throws {
        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            llmActs: makeLLMActs()
        )

        #expect(arc.acts.map(\.title) == ["Начало пути", "Тяжёлая потеря", "Последний рывок", "Свет в конце"])
        #expect(arc.acts.map(\.dramaticBeat) == ["Бит 1", "Бит 2", "Бит 3", "Бит 4"])
    }

    @Test("buildArc uses LLM act names even for synthetic arc when transcript is empty")
    func testSyntheticArcUsesLLMActs() async throws {
        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: Transcript(segments: [], language: "ru"),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            llmActs: makeLLMActs()
        )

        #expect(arc.acts.map(\.title) == ["Начало пути", "Тяжёлая потеря", "Последний рывок", "Свет в конце"])
    }

    @Test("buildArc falls back to template descriptors when llmActs is nil or invalid")
    func testBuildArcFallsBack() async throws {
        let director = LongformNarrativeDirector()

        let arcWithoutLLM = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            llmActs: nil
        )
        // Универсальный шаблонный фолбэк для неизвестного фильма и темы «Судьба»
        #expect(arcWithoutLLM.acts[0].title == "Зарождение «Судьба»")
        #expect(arcWithoutLLM.acts[3].title == "Катарсис: Правда о себе")

        let arcWithInvalidLLM = try await director.buildArc(
            from: makeTranscript(),
            concept: makeConcept(),
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            llmActs: Array(makeLLMActs().dropFirst())
        )
        #expect(arcWithInvalidLLM.acts.map(\.title) == arcWithoutLLM.acts.map(\.title))
    }
}
