import XCTest
@testable import Shortcast

final class GenreThematicTaxonomyTests: XCTestCase {

    func testDetectClusterFromGenres() {
        // Романтика / Мелодрама
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["мелодрама", "фэнтези", "драма"]), .romance)
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Romance", "Drama"]), .romance)
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["романтическая комедия"]), .romance)

        // Криминал
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Криминал", "Триллер"]), .crime)
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Crime", "Drama"]), .crime)

        // Фантастика
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Фантастика", "Приключения"]), .sciFi)
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Sci-Fi", "Fantasy"]), .sciFi)

        // Комедия
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Комедия"]), .comedy)

        // Драма (когда нет более специфичного жанра)
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: ["Драма"]), .drama)

        // Пустые жанры -> universal
        XCTAssertEqual(GenreThematicTaxonomy.detectCluster(from: []), .universal)
    }

    func testRomanceMovieHasZeroCrimeOrPowerTropes() {
        let concepts = GenreThematicTaxonomy.synthesizeAdaptiveConcepts(
            movieTitle: "Дом у озера",
            genres: ["мелодрама", "фэнтези", "драма"],
            overview: "История любви архитектора и женщины-врача, разделенных двумя годами во времени через загадочный почтовый ящик."
        )

        XCTAssertFalse(concepts.isEmpty)
        let words = concepts.map { $0.word }
        
        // Должны присутствовать романтические темы
        XCTAssertTrue(words.contains("Время"))
        XCTAssertTrue(words.contains("Разлука") || words.contains("Судьба"))

        // КРИТИЧЕСКИ ВАЖНО: Никаких бандитских и маскулинных тем в романтической драме!
        for concept in concepts {
            let combined = "\(concept.word) \(concept.tagline) \(concept.philosophicalPremise) \(concept.suggestedTitle)".lowercased()
            XCTAssertFalse(combined.contains("нельзя быть слабым"), "Романтический фильм не должен содержать пацанский слоган 'нельзя быть слабым'")
            XCTAssertFalse(combined.contains("цена того, чтобы быть во главе"), "Романтический фильм не должен содержать слоган о криминальной власти")
            XCTAssertFalse(combined.contains("победить систему"), "Романтический фильм не должен содержать слоганы о победе над системой")
        }
    }

    func testFallbackInLongformThematicServiceIsGenreAdaptive() {
        let service = LongformThematicService()

        // 1. «Дом у озера»
        let lakeHouseConcepts = service.fallbackConcepts(for: "Дом у озера", genres: ["мелодрама", "фэнтези"])
        XCTAssertEqual(lakeHouseConcepts.first?.word, "Время")
        XCTAssertTrue(lakeHouseConcepts.contains { $0.word == "Разлука" })

        // 2. Неизвестный фильм, но с жанром Комедия
        let comedyConcepts = service.fallbackConcepts(for: "Неизвестный фильм 2026", genres: ["комедия"])
        XCTAssertTrue(comedyConcepts.contains { $0.word == "Абсурд" || $0.word == "Искренность" || $0.word == "Хаос" })
        XCTAssertFalse(comedyConcepts.contains { $0.word == "Власть" })

        // 3. Неизвестный фильм с жанром Ужасы
        let horrorConcepts = service.fallbackConcepts(for: "Темный лес", genres: ["ужасы"])
        XCTAssertTrue(horrorConcepts.contains { $0.word == "Страх" || $0.word == "Изоляция" })
    }

    func testThematicSystemPromptIncludesGenreDirectives() {
        let prompt = LongformThematicService.thematicSystemPrompt(
            movieTitle: "Дом у озера",
            genres: ["мелодрама", "фэнтези"]
        )

        XCTAssertTrue(prompt.contains("мелодрама, фэнтези"))
        XCTAssertTrue(prompt.contains("ЗАПРЕЩЕНЫ слоганы о криминальной силе, власти"))
        XCTAssertTrue(prompt.contains("время, разлуку, судьбу"))
    }
}
