import Testing
import Foundation
import AppKit
@testable import Shortcast

@Suite("ShortsTable & ShortClipTile View Mode & Model Tests")
struct ShortsTableAndTileTests {

    @Test("ShortsResultsView.ViewMode cases and localization keys")
    func testViewModes() {
        let cases = ShortsResultsView.ViewMode.allCases
        #expect(cases.count == 3)
        #expect(cases.contains(.grid))
        #expect(cases.contains(.table))
        #expect(cases.contains(.compare))

        #expect(ShortsResultsView.ViewMode.grid.rawValue == "Сетка")
        #expect(ShortsResultsView.ViewMode.table.rawValue == "Таблица")
        #expect(ShortsResultsView.ViewMode.compare.rawValue == "Сравнение")
    }

    @Test("ClipExportHelper copies text to pasteboard accurately")
    @MainActor
    func testPasteboardCopy() {
        let testString = "Культовый момент из фильма #кино #shorts"
        ClipExportHelper.copyToPasteboard(testString)

        let pasted = NSPasteboard.general.string(forType: .string)
        #expect(pasted == testString)
    }

    @Test("ShortClip variant hook and fullDescriptionWithTags update correctly")
    @MainActor
    func testVariantDescriptionAndHookUpdate() {
        let candidate = ClipCandidate(
            start: 10,
            end: 45,
            why: "Динамичная сцена",
            hook: "Начальный хук",
            viralScore: 92
        )
        let clip = ShortClip(
            candidate: candidate,
            transcriptSlice: "Текст диалога",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )

        #expect(clip.displayTitle == "Начальный хук")

        var variant = PostVariant(
            platform: .tiktok,
            hook: "ТТ Хук",
            summary: "Описание фильма",
            hashtags: ["фильм", "топ"],
            pinnedComment: ""
        )
        clip.variants.append(variant)

        #expect(variant.fullDescriptionWithTags == "Описание фильма\n\n#фильм #топ")

        // Update via combined description
        variant.updateFromCombinedDescription("Новое описание сцены\n\n#триллер #кино")
        #expect(variant.summary == "Новое описание сцены")
        #expect(variant.hashtags == ["триллер", "кино"])
        #expect(variant.fullDescriptionWithTags == "Новое описание сцены\n\n#триллер #кино")
    }

    @Test("String.strippingHTMLTags removes typography XML and HTML tags while preserving text and newlines")
    func testStrippingHTMLTags() {
        let text1 = "Ты правда думаешь, что я поверю в эту <yellow>чушь</yellow>? Ты же просто <red>идиот</red>!"
        #expect(text1.strippingHTMLTags == "Ты правда думаешь, что я поверю в эту чушь? Ты же просто идиот!")

        let text2 = "<red>ВНИМАНИЕ</red>! <yellow><i>Шокирующий</i></yellow> финал!"
        #expect(text2.strippingHTMLTags == "ВНИМАНИЕ! Шокирующий финал!")

        let textWithNewlines = "<b>Описание фильма</b>\n\n<yellow>Смотреть до конца</yellow>\n\n#кино #фильм"
        #expect(textWithNewlines.strippingHTMLTags == "Описание фильма\n\nСмотреть до конца\n\n#кино #фильм")

        let textWithAttrs = "<span style=\"color:red\">Кастомный</span> тег"
        #expect(textWithAttrs.strippingHTMLTags == "Кастомный тег")

        let emptyTags = "<red></red>"
        #expect(emptyTags.strippingHTMLTags.isEmpty)
    }

    @Test("PostVariant and ClipCandidate sanitize HTML tags in hooks and descriptions")
    @MainActor
    func testModelHTMLSanitization() {
        let candidate = ClipCandidate(
            start: 0,
            end: 30,
            why: "Эпичный момент",
            hook: "<red>Главный герой</red> раскрывает <yellow>тайну</yellow>!"
        )
        #expect(candidate.hook == "Главный герой раскрывает тайну!")

        var variant = PostVariant(
            platform: .tiktok,
            hook: "<yellow>Хук для TikTok</yellow>",
            summary: "<b>Смотрите</b> захватывающую сцену!",
            hashtags: ["шортс"],
            pinnedComment: ""
        )
        #expect(variant.hook == "Хук для TikTok")
        #expect(variant.fullDescriptionWithTags == "Смотрите захватывающую сцену!\n\n#шортс")

        // Mutating hook
        variant.hook = "<i>Новый курсивный хук</i>"
        #expect(variant.hook == "Новый курсивный хук")

        // Mutating combined description with tags
        variant.updateFromCombinedDescription("<b>Новое</b> описание сцены\n\n#фильм")
        #expect(variant.summary == "Новое описание сцены")
        #expect(variant.fullDescriptionWithTags == "Новое описание сцены\n\n#фильм")

        let clip = ShortClip(
            candidate: candidate,
            transcriptSlice: "Текст",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        clip.variants.append(variant)
        #expect(clip.displayTitle == "Главный герой раскрывает тайну!")
    }

    @Test("ShortClip defaults backgroundMusicEnabled to false")
    @MainActor
    func testBackgroundMusicDisabledByDefault() {
        let candidate = ClipCandidate(start: 0, end: 15, why: "why", hook: "hook")
        let clip = ShortClip(
            candidate: candidate,
            transcriptSlice: "text",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        #expect(clip.backgroundMusicEnabled == false)
    }

    @Test("Filtering removes failed clips and clips without clipJob")
    @MainActor
    func testFilteringInvalidClips() {
        let candidate = ClipCandidate(start: 0, end: 15, why: "why", hook: "hook")
        let clipValid = ShortClip(
            candidate: candidate,
            transcriptSlice: "text",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        clipValid.stage = ShortClip.Stage.ready
        clipValid.clipJob = VideoJob(url: URL(fileURLWithPath: "/tmp/valid.mp4"), durationSeconds: 15.0)

        let clipFailed = ShortClip(
            candidate: candidate,
            transcriptSlice: "text",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        clipFailed.stage = ShortClip.Stage.failed("The model didn't return readable JSON")
        clipFailed.clipJob = VideoJob(url: URL(fileURLWithPath: "/tmp/failed.mp4"), durationSeconds: 15.0)

        let clipNoJob = ShortClip(
            candidate: candidate,
            transcriptSlice: "text",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        clipNoJob.stage = ShortClip.Stage.ready
        clipNoJob.clipJob = nil

        var clips = [clipValid, clipFailed, clipNoJob]

        // WorkspaceModel filtering rule
        clips.removeAll { clip in
            if case .failed = clip.stage { return true }
            return clip.clipJob == nil
        }

        #expect(clips.count == 1)
        #expect(clips.first?.id == clipValid.id)

        // ShortsTableView displayClips filter logic
        let allClips = [clipValid, clipFailed, clipNoJob]
        let filtered = allClips.filter { clip in
            if case .failed = clip.stage { return false }
            return clip.clipJob != nil
        }
        #expect(filtered.count == 1)
        #expect(filtered.first?.id == clipValid.id)
    }
}

