import Foundation
import AppKit

/// Менеджер структурированного экспорта проектов по папкам фильмов (SOLID: Single Responsibility).
/// Автоматически организует структуру файлов:
/// `Exports/<Название Фильма>/`:
/// - `Exports/<Название Фильма>/<Фильм> — <Концепт>.mp4` (Видео-эссе)
/// - `Exports/<Название Фильма>/Shorts/` (Нарезанные шортсы)
/// - `Exports/<Название Фильма>/Covers/` (Обложки для эссе и шортсов)
@MainActor
final class MovieExportManager: Sendable {

    /// Очищает название фильма от спецсимволов файловой системы для создания безопасной папки.
    nonisolated static func sanitizeDirectoryName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Фильм" }
        let invalid = CharacterSet(charactersIn: ":/\\?*<>\"|")
        var clean = trimmed.components(separatedBy: invalid).joined(separator: " ")
        clean = clean.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Фильм" : clean
    }

    /// Корневая директория фильма: `Exports/<Название Фильма>/`
    static func resolveMovieExportFolder(movieTitle: String, settings: AppSettings) -> URL {
        let baseDir: URL
        if let userDir = settings.workingDirectory {
            baseDir = userDir.appendingPathComponent("Exports", isDirectory: true)
        } else {
            let moviesURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies", isDirectory: true)
            baseDir = moviesURL.appendingPathComponent("Shortcast/Exports", isDirectory: true)
        }
        let safeName = sanitizeDirectoryName(movieTitle)
        let folder = baseDir.appendingPathComponent(safeName, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Папка для шортсов: `Exports/<Название Фильма>/Shorts/`
    static func resolveShortsFolder(movieTitle: String, settings: AppSettings) -> URL {
        let movieFolder = resolveMovieExportFolder(movieTitle: movieTitle, settings: settings)
        let shortsFolder = movieFolder.appendingPathComponent("Shorts", isDirectory: true)
        try? FileManager.default.createDirectory(at: shortsFolder, withIntermediateDirectories: true)
        return shortsFolder
    }

    /// Папка для обложек: `Exports/<Название Фильма>/Covers/`
    static func resolveCoversFolder(movieTitle: String, settings: AppSettings) -> URL {
        let movieFolder = resolveMovieExportFolder(movieTitle: movieTitle, settings: settings)
        let coversFolder = movieFolder.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: coversFolder, withIntermediateDirectories: true)
        return coversFolder
    }

    /// Экспорт готового шортса в папку фильма `Exports/<Фильм>/Shorts/` без показа диалогового окна.
    @MainActor
    @discardableResult
    static func autoExportShort(
        clip: ShortClip,
        settings: AppSettings,
        revealInFinder: Bool = true
    ) async throws -> URL {
        let rawTitle = clip.detectedMovieTitle.isEmpty
            ? (clip.sourceMetadata?.title ?? "Фильм")
            : clip.detectedMovieTitle
        let shortsFolder = resolveShortsFolder(movieTitle: rawTitle, settings: settings)

        let fileName = clip.suggestedFileName
        let destinationURL = shortsFolder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destinationURL)

        let enhance = VideoEnhancementOptions(
            preset: clip.videoEnhancementPreset,
            rifeFrameRate: clip.videoEnhancementRifeFPS,
            realesrganScale: clip.videoEnhancementScale,
            sharpness: clip.videoEnhancementSharpness,
            contrast: clip.videoEnhancementContrast,
            saturation: clip.videoEnhancementSaturation,
            bitrateMbps: clip.videoEnhancementBitrate
        )

        await clip.export(
            to: destinationURL,
            workingDirectory: settings.workingDirectory,
            customMusicDirectory: settings.customMusicDirectory,
            enhancementOptions: enhance
        )

        // Автоматически генерируем и сохраняем вертикальную (9:16) и квадратную (1:1) обложки фильма
        let coverGenerator = ShortsCoverGenerator()
        if let covers = try? await coverGenerator.generateAndSaveCovers(
            clip: clip,
            movieTitle: rawTitle,
            settings: settings
        ) {
            clip.cover9x16URL = covers.storyCoverURL
            clip.cover1x1URL = covers.feedCoverURL
        }

        if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
        }

        return destinationURL
    }

    /// Экспорт готового кино-эссе в папку фильма `Exports/<Фильм>/` в один клик.
    @MainActor
    @discardableResult
    static func autoExportEssay(
        renderedURL: URL,
        movieTitle: String,
        conceptWord: String,
        settings: AppSettings,
        revealInFinder: Bool = true
    ) throws -> URL {
        let movieFolder = resolveMovieExportFolder(movieTitle: movieTitle, settings: settings)
        let safeMovie = sanitizeDirectoryName(movieTitle)
        let safeConcept = sanitizeDirectoryName(conceptWord)
        let targetName = "\(safeMovie) — \(safeConcept).mp4"
        let destinationURL = movieFolder.appendingPathComponent(targetName)

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.copyItem(at: renderedURL, to: destinationURL)

        if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
        }

        return destinationURL
    }

    /// Сохранение сгенерированной обложки в папку `Exports/<Фильм>/Covers/`.
    @discardableResult
    static func autoExportCover(
        imageData: Data,
        fileName: String,
        movieTitle: String,
        settings: AppSettings
    ) throws -> URL {
        let coversFolder = resolveCoversFolder(movieTitle: movieTitle, settings: settings)
        let destinationURL = coversFolder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destinationURL)
        try imageData.write(to: destinationURL, options: .atomic)
        return destinationURL
    }
}
