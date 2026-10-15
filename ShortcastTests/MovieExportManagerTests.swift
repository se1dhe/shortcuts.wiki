import Testing
import Foundation
@testable import Shortcast

@Suite("MovieExportManager & Russian Scene Summary Tests")
struct MovieExportManagerTests {

    @Test("Directory name sanitization removes illegal filesystem characters")
    func testDirectorySanitization() {
        #expect(MovieExportManager.sanitizeDirectoryName("В погоне за счастьем") == "В погоне за счастьем")
        #expect(MovieExportManager.sanitizeDirectoryName("Бойцовский клуб: 1999 / Special Cut") == "Бойцовский клуб 1999 Special Cut")
        #expect(MovieExportManager.sanitizeDirectoryName("   ") == "Фильм")
        #expect(MovieExportManager.sanitizeDirectoryName("Revolver <Director's Cut>?") == "Revolver Director's Cut")
    }

    @Test("Folder paths resolve properly into Export/<MovieTitle>/")
    @MainActor
    func testFolderResolutions() {
        let settings = AppSettings()
        let movie = "В погоне за счастьем"
        let baseFolder = MovieExportManager.resolveMovieExportFolder(movieTitle: movie, settings: settings)
        let shortsFolder = MovieExportManager.resolveShortsFolder(movieTitle: movie, settings: settings)
        let coversFolder = MovieExportManager.resolveCoversFolder(movieTitle: movie, settings: settings)

        #expect(baseFolder.lastPathComponent == "В погоне за счастьем")
        #expect(shortsFolder.lastPathComponent == "Shorts")
        #expect(coversFolder.lastPathComponent == "Covers")
        #expect(shortsFolder.deletingLastPathComponent().lastPathComponent == "В погоне за счастьем")
    }

    @Test("CinemaContentGenerator translates English summaries to deep Russian copy")
    func testRussianSceneSummaryLocalization() {
        let englishSummary = "A deep, philosophical reflection on the meaning of happiness and freedom. It connects the movie's title to a profound existential question about human pursuit."
        let context = CinemaContentGenerator.CinemaSceneContext(
            movieTitle: "В погоне за счастьем",
            genres: ["драма", "биография"],
            candidateSummary: englishSummary
        )

        let localized = CinemaContentGenerator.localizedRussianSceneSummary(summary: englishSummary, context: context)
        #expect(!localized.isEmpty)
        // Ensure no English words leak into the Russian localized summary
        #expect(!localized.contains("philosophical"))
        #expect(!localized.contains("reflection"))
        #expect(localized.contains("драматическая") || localized.contains("сцена") || localized.contains("счасть"))

        let russianSummary = "Крис Гарднер рассказывает сыну о том, почему никогда нельзя сдаваться."
        let keptRussian = CinemaContentGenerator.localizedRussianSceneSummary(summary: russianSummary, context: context)
        #expect(keptRussian == russianSummary)
    }
}
