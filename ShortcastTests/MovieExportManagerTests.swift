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

    @Test("Folder paths resolve properly into Exports/<MovieTitle>/")
    @MainActor
    func testFolderResolutions() {
        // Изолированный UserDefaults + временный workingDirectory: тест не трогает
        // реальные настройки приложения и не создаёт папки в ~/Movies/Shortcast.
        let suiteName = "shortcast.export-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults)

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("export_tests_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempRoot)
        }
        settings.workingDirectory = tempRoot

        let movie = "В погоне за счастьем"
        let baseFolder = MovieExportManager.resolveMovieExportFolder(movieTitle: movie, settings: settings)
        let shortsFolder = MovieExportManager.resolveShortsFolder(movieTitle: movie, settings: settings)
        let coversFolder = MovieExportManager.resolveCoversFolder(movieTitle: movie, settings: settings)

        #expect(baseFolder.lastPathComponent == "В погоне за счастьем")
        // Корень перед папкой фильма — строго "Exports"
        #expect(baseFolder.deletingLastPathComponent().lastPathComponent == "Exports")
        #expect(shortsFolder.lastPathComponent == "Shorts")
        #expect(coversFolder.lastPathComponent == "Covers")
        #expect(shortsFolder.deletingLastPathComponent().lastPathComponent == "В погоне за счастьем")
        #expect(coversFolder.deletingLastPathComponent().lastPathComponent == "В погоне за счастьем")
        // Bookmark-резолв возвращает /private/var/..., а temporaryDirectory — /var/...
        // (firmlink: URL/NSString resolvingSymlinksInPath не схлопывают его) — нормализуем.
        func normalized(_ path: String) -> String {
            path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        }
        let tempRootPath = normalized(tempRoot.path)
        #expect(normalized(baseFolder.path).hasPrefix(tempRootPath))
        #expect(normalized(shortsFolder.path).hasPrefix(tempRootPath))
        #expect(normalized(coversFolder.path).hasPrefix(tempRootPath))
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
