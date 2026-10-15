import Testing
import Foundation
@testable import Shortcast

@Suite("Cover Regeneration Tests")
struct CoverRegenerationTests {

    private let legacyCandidateJSON = """
    {
        "id": "7F2B3A1C-9D4E-4A6B-8C1F-2E5D6A9B0C3D",
        "start": 120.0,
        "end": 175.0,
        "why": "Кульминационный диалог о гравитации",
        "hook": "Он понял это только спустя 20 лет...",
        "overlay": "Тайная комната",
        "viralScore": 92,
        "variants": []
    }
    """

    @Test("ClipCandidate from a pre-covers project decodes with nil cover URLs")
    func testLegacyCandidateDecodesWithoutCovers() throws {
        let data = Data(legacyCandidateJSON.utf8)
        let candidate = try JSONDecoder().decode(ClipCandidate.self, from: data)

        #expect(candidate.hook == "Он понял это только спустя 20 лет...")
        #expect(candidate.cover9x16URL == nil)
        #expect(candidate.cover1x1URL == nil)
    }

    @Test("FilmProject with legacy candidates decodes without cover fields")
    func testLegacyProjectDecodesWithoutCovers() throws {
        let json = """
        {
            "id": "3A9C7E2B-1F4D-4B8A-9E6C-5D2A0B7C8E1F",
            "sourceMovieURL": "file:///movies/interstellar.mp4",
            "movieFileName": "interstellar.mp4",
            "movieTitle": "Интерстеллар",
            "durationSeconds": 10140.0,
            "scenes": [],
            "discoveredConcepts": [],
            "candidates": [\(legacyCandidateJSON)],
            "createdAt": "2026-01-01T12:00:00Z",
            "updatedAt": "2026-01-01T12:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(FilmProject.self, from: Data(json.utf8))

        #expect(project.candidates.count == 1)
        #expect(project.candidates.first?.cover9x16URL == nil)
        #expect(project.candidates.first?.cover1x1URL == nil)
    }

    @Test("Cover URLs survive a full encode/decode round-trip")
    func testCoverURLsRoundTrip() throws {
        let storyURL = URL(fileURLWithPath: "/Export/Интерстеллар/Covers/short_Cover_9x16.jpg")
        let feedURL = URL(fileURLWithPath: "/Export/Интерстеллар/Covers/short_Cover_1x1.jpg")
        var candidate = ClipCandidate(
            start: 120.0,
            end: 175.0,
            why: "Кульминационный диалог",
            hook: "Он понял это только спустя 20 лет..."
        )
        candidate.cover9x16URL = storyURL
        candidate.cover1x1URL = feedURL

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(candidate)
        let restored = try JSONDecoder().decode(ClipCandidate.self, from: data)

        #expect(restored.cover9x16URL == storyURL)
        #expect(restored.cover1x1URL == feedURL)
    }

    @Test("ShortClip reflects generated cover URLs through its candidate")
    @MainActor
    func testClipCoverPassthrough() {
        let candidate = ClipCandidate(start: 0, end: 30, why: "why", hook: "hook")
        let clip = ShortClip(
            candidate: candidate,
            transcriptSlice: "text",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )

        #expect(clip.cover9x16URL == nil)
        #expect(clip.cover1x1URL == nil)

        // Имитация результата generateAndSaveCovers: URL записываются на клип,
        // а значит — в кандидата, который персистится в FilmProject.candidates.
        let storyURL = URL(fileURLWithPath: "/tmp/short_Cover_9x16.jpg")
        let feedURL = URL(fileURLWithPath: "/tmp/short_Cover_1x1.jpg")
        clip.cover9x16URL = storyURL
        clip.cover1x1URL = feedURL

        #expect(clip.candidate.cover9x16URL == storyURL)
        #expect(clip.candidate.cover1x1URL == feedURL)
        #expect(clip.cover9x16URL == storyURL)
        #expect(clip.cover1x1URL == feedURL)
    }

    @Test("LongformBuildResult can be rebuilt with a regenerated thumbnail URL")
    func testLongformResultThumbnailUpdate() {
        let concept = ThematicConcept(
            word: "ТЕРПЕНИЕ",
            tagline: "Испытание расстоянием и временем",
            philosophicalPremise: "Лейтмотив Купера через жертву временем",
            suggestedTitle: "Почему время — самое безжалостное измерение",
            accentColorHex: "#F5D020"
        )
        let arc = LongformNarrativeArc(
            movieTitle: "Интерстеллар",
            concept: concept,
            acts: [],
            summary: "",
            mood: ""
        )
        let metadata = LongformYouTubeMetadata(
            title: "Title",
            description: "Description",
            tags: [],
            pinnedComment: ""
        )
        let original = LongformBuildResult(
            outputURL: URL(fileURLWithPath: "/tmp/essay.mp4"),
            arc: arc,
            metadata: metadata,
            duration: 520.0,
            thumbnailURL: nil
        )

        let regeneratedURL = URL(fileURLWithPath: "/tmp/thumbnail_regen.jpg")
        let updated = LongformBuildResult(
            outputURL: original.outputURL,
            arc: original.arc,
            metadata: original.metadata,
            duration: original.duration,
            thumbnailURL: regeneratedURL
        )

        #expect(original.thumbnailURL == nil)
        #expect(updated.thumbnailURL == regeneratedURL)
        #expect(updated.outputURL == original.outputURL)
        #expect(updated.arc == original.arc)
        #expect(updated.duration == original.duration)
    }
}
