import Testing
import Foundation
@testable import Shortcast

@Suite("SourceVideoRetrimmer Tests")
struct SourceVideoRetrimmerTests {

    @Test("SourceVideoRetrimmer throws for negative start time")
    @MainActor
    func testNegativeStartThrows() async {
        let retrimmer = SourceVideoRetrimmer()
        let clip = makeTestClip(start: 10.0, end: 40.0)
        let tempURL = makeTempFile()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        await #expect(throws: SourceVideoRetrimmer.RetrimError.self) {
            _ = try await retrimmer.retrimFromMovie(
                clip: clip,
                sourceMovieURL: tempURL,
                transcript: Transcript(segments: [], language: "ru"),
                newMovieStart: -5.0,
                newMovieEnd: 30.0
            )
        }
    }

    @Test("SourceVideoRetrimmer throws for end earlier than start + 1.0s")
    @MainActor
    func testEndBeforeStartThrows() async {
        let retrimmer = SourceVideoRetrimmer()
        let clip = makeTestClip(start: 10.0, end: 40.0)
        let tempURL = makeTempFile()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        await #expect(throws: SourceVideoRetrimmer.RetrimError.self) {
            _ = try await retrimmer.retrimFromMovie(
                clip: clip,
                sourceMovieURL: tempURL,
                transcript: Transcript(segments: [], language: "ru"),
                newMovieStart: 25.0,
                newMovieEnd: 25.5
            )
        }
    }

    @Test("SourceVideoRetrimmer throws for non-existent source movie")
    @MainActor
    func testMissingSourceFileThrows() async {
        let retrimmer = SourceVideoRetrimmer()
        let clip = makeTestClip(start: 10.0, end: 40.0)
        let fakeURL = URL(fileURLWithPath: "/tmp/non_existent_movie_\(UUID().uuidString).mp4")

        await #expect(throws: SourceVideoRetrimmer.RetrimError.self) {
            _ = try await retrimmer.retrimFromMovie(
                clip: clip,
                sourceMovieURL: fakeURL,
                transcript: Transcript(segments: [], language: "ru"),
                newMovieStart: 5.0,
                newMovieEnd: 35.0
            )
        }
    }

    // MARK: - Helpers

    @MainActor
    private func makeTestClip(start: Double, end: Double) -> ShortClip {
        let candidate = ClipCandidate(
            start: start,
            end: end,
            why: "Культовая сцена",
            hook: "Запоминающийся хук",
            viralScore: 90
        )
        return ShortClip(
            candidate: candidate,
            transcriptSlice: "Фрагмент диалога",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: true,
            subtitleAppearance: .tiktok
        )
    }

    private func makeTempFile() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test_movie_\(UUID().uuidString).mp4")
        try? "dummy movie data".write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
