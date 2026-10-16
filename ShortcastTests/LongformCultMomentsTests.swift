import Testing
import Foundation
@testable import Shortcast

@Suite("Longform Cult Moments Tests")
struct LongformCultMomentsTests {

    // MARK: - FilmDossier

    @Test("FilmDossier decodes from trimmed real-shape Wikipedia action=query payload")
    func testFilmDossierFromWikiPayload() throws {
        let wikiJSON = """
        {
          "batchcomplete": "",
          "query": {
            "pages": {
              "8323": {
                "pageid": 8323,
                "ns": 0,
                "title": "Бегущий по лезвию (фильм, 1982)",
                "extract": "«Бегущий по лезвию» (англ. Blade Runner) — американский фантастический фильм-нуар режиссёра Ридли Скотта, вышедший в 1982 году."
              }
            }
          }
        }
        """
        let extract = FilmKnowledgeService.parseWikiExtract(from: Data(wikiJSON.utf8))
        #expect(extract != nil)
        #expect(extract?.contains("Бегущий по лезвию") == true)

        let dossier = FilmDossier(
            sourceTitle: "Бегущий по лезвию",
            wikiExtract: extract ?? "",
            tmdbKeywords: ["киберпанк", "нео-нуар"],
            fetchedAt: 1_700_000_000
        )
        let roundtripped = try JSONDecoder().decode(FilmDossier.self, from: JSONEncoder().encode(dossier))
        #expect(roundtripped == dossier)
        #expect(roundtripped.tmdbKeywords == ["киберпанк", "нео-нуар"])
    }

    @Test("parseWikiExtract returns nil for missing pages")
    func testParseWikiExtractMissing() {
        let missingJSON = #"{"query": {"pages": {"999": {"pageid": 999, "missing": ""}}}}"#
        #expect(FilmKnowledgeService.parseWikiExtract(from: Data(missingJSON.utf8)) == nil)
    }

    // MARK: - locateQuote

    private func makeQuoteTranscript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(start: 10.0, end: 14.0, text: "Я видел кораббли, горящие над Орионом", words: []),
                TranscriptSegment(start: 40.0, end: 46.0, text: "Потом был обычный вечер без событий", words: [])
            ],
            language: "ru"
        )
    }

    @Test("locateQuote finds fragment with a one-word typo via 5-char stems")
    func testLocateQuoteToleratesTypo() {
        let service = TranscriptMomentSearchService()
        let located = service.locateQuote("я видел корабли", in: makeQuoteTranscript())
        #expect(located != nil)
        #expect((located?.1 ?? 0.0) >= TranscriptMomentSearchService.momentMatchThreshold)
        if let located {
            #expect(located.0.lowerBound <= 10.0)
            #expect(located.0.upperBound >= 14.0)
        }
    }

    @Test("locateQuote returns nil for unrelated text")
    func testLocateQuoteUnrelated() {
        let service = TranscriptMomentSearchService()
        #expect(service.locateQuote("абракадабра зюзель прибульба", in: makeQuoteTranscript()) == nil)
    }

    // MARK: - validateMoments

    @Test("validateMoments keeps matchable moment and drops unmatchable one")
    func testValidateMoments() {
        let service = TranscriptMomentSearchService()
        let matchable = CultMoment(
            quoteFragments: ["я видел корабли", "видел кораббли горящие"],
            rationale: "Культовая реплика финальной сцены",
            thesisRelevance: "Раскрывает тему памяти"
        )
        let unmatchable = CultMoment(
            quoteFragments: ["квакозябра мумбо юмбо"],
            rationale: "Несуществующая реплика",
            thesisRelevance: "Нет"
        )

        let validated = service.validateMoments([matchable, unmatchable], in: makeQuoteTranscript())
        #expect(validated.count == 1)
        #expect(validated[0].rationale == "Культовая реплика финальной сцены")
        #expect(validated[0].matchedRange != nil)
        #expect(validated[0].matchScore >= TranscriptMomentSearchService.momentMatchThreshold)
    }

    // MARK: - Director A/B

    private func makeDirectorTranscript() -> Transcript {
        // Экранизация полного фильма (~30 мин): бытовая сцена в окне акта 2, тихая сцена B в середине
        // и тематическая сцена A позже. Бытовая сцена — конкурент культовой в окне акта 2: без инъекции
        // моментов режиссёр выбирает её (сильнее по заполнению бюджета), с инъекцией стебли цитат
        // культового момента перевешивают в пользу сцены B.
        Transcript(
            segments: [
                TranscriptSegment(start: 60.0, end: 85.0, text: "Я долго думал о жизни и о своём решении в этот трудный час.", words: []),
                TranscriptSegment(start: 85.5, end: 125.0, text: "Каждый день я возвращался к этой мысли снова и снова, пока не понял её до конца.", words: []),
                TranscriptSegment(start: 200.0, end: 232.0, text: "Мы сидели за столом и говорили о пустяках весь долгий вечер.", words: []),
                TranscriptSegment(start: 232.5, end: 262.0, text: "Разговор был совершенно ни о чём.", words: []),
                TranscriptSegment(start: 300.0, end: 318.0, text: "Тишина! Весь зал замер в ожидании.", words: []),
                TranscriptSegment(start: 324.0, end: 340.0, text: "В этой тишине никто не дышал.", words: []),
                TranscriptSegment(start: 500.0, end: 530.0, text: "Это была моя ошибка, и я это признаю перед всеми.", words: []),
                TranscriptSegment(start: 530.5, end: 560.0, text: "Дальше мы просто молча смотрели друг на друга.", words: [])
            ],
            language: "ru"
        )
    }

    private func makeDirectorConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Море",
            tagline: "Волна.",
            philosophicalPremise: "Глубина.",
            suggestedTitle: "Глубина.",
            accentColorHex: "#F5D020"
        )
    }

    private func overlaps(_ segments: [TimeSegment], range: ClosedRange<Double>) -> Bool {
        segments.contains { max($0.start, range.lowerBound) < min($0.end, range.upperBound) }
    }

    @Test("buildArc selects validated cult moment scene only when moments are injected")
    func testBuildArcCultMomentBoost() async throws {
        let director = LongformNarrativeDirector()
        let transcript = makeDirectorTranscript()
        let concept = makeDirectorConcept()
        // Подтверждённый вручную диапазон внутри тихой сцены (300–340)
        let moment = CultMoment(
            quoteFragments: ["тишина весь зал замер"],
            rationale: "Культовая сцена молчания зала",
            thesisRelevance: "Усиливает тему глубины",
            matchedRange: TimeRange(start: 304.0, end: 314.0),
            matchScore: 87.0
        )

        let withMoments = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0,
            cultMoments: [moment]
        )
        #expect(withMoments.cultMoments.count == 1)
        #expect(overlaps(withMoments.acts[1].segments, range: 304.0 ... 314.0))

        let withoutMoments = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Несуществующий Фильм",
            targetDuration: 360.0
        )
        #expect(withoutMoments.cultMoments.isEmpty)
        #expect(!overlaps(withoutMoments.acts[1].segments, range: 304.0 ... 314.0))
    }

    // MARK: - Legacy FilmProject JSON

    @Test("Legacy FilmProject JSON without new fields still decodes")
    func testLegacyFilmProjectDecodes() throws {
        let legacy: [String: Any] = [
            "id": UUID().uuidString,
            "sourceMovieURL": "file:///tmp/old-film.mp4",
            "movieFileName": "old-film.mp4",
            "movieTitle": "Старый фильм",
            "durationSeconds": 120.0,
            "scenes": [],
            "discoveredConcepts": [],
            "candidates": [],
            "createdAt": Date().timeIntervalSinceReferenceDate,
            "updatedAt": Date().timeIntervalSinceReferenceDate
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let project = try JSONDecoder().decode(FilmProject.self, from: data)
        #expect(project.movieTitle == "Старый фильм")
        #expect(project.filmDossier == nil)
        #expect(project.cultMoments == nil)
        #expect(project.correctionGlossary == nil)
    }
}
