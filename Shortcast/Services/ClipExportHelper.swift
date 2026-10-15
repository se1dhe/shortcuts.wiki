import Foundation
import AppKit

/// Shared helper service for exporting clips and copying content to pasteboard.
@MainActor
enum ClipExportHelper {

    /// Автоматически экспортирует шортс в папку фильма `Export/<Название Фильма>/Shorts/` без показа NSSavePanel
    /// и подсвечивает готовый файл в Finder.
    /// Передавайте `workspace`, чтобы сгенерированные обложки записались в сохранённый проект фильма.
    static func downloadClip(
        _ clip: ShortClip,
        settings: AppSettings,
        workspace: WorkspaceModel? = nil
    ) {
        Task {
            _ = try? await MovieExportManager.autoExportShort(
                clip: clip,
                settings: settings,
                revealInFinder: true
            )
            if let workspace {
                await workspace.syncClipCoversToProject(clip)
            }
        }
    }

    /// Copies given text string to the macOS general pasteboard, stripping any HTML/XML tags.
    static func copyToPasteboard(_ text: String) {
        let cleaned = text.strippingHTMLTags
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(cleaned, forType: .string)
    }
}
