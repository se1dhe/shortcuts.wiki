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

    @Test("clampedRange clamps negative start to zero")
    func testClampedRangeNegativeStart() {
        let range = SourceVideoRetrimmer.clampedRange(start: -5.0, end: 40.0, sourceDuration: 100.0)
        #expect(range.start == 0.0)
        #expect(range.end == 40.0)
    }

    @Test("clampedRange clamps end to sourceDuration")
    func testClampedRangeEndBeyondSource() {
        let range = SourceVideoRetrimmer.clampedRange(start: 80.0, end: 120.0, sourceDuration: 100.0)
        #expect(range.start == 80.0)
        #expect(range.end == 100.0)
    }

    @Test("clampedRange enforces min duration by pushing end right")
    func testClampedRangeMinDurationPushesEnd() {
        let range = SourceVideoRetrimmer.clampedRange(start: 10.0, end: 11.0, sourceDuration: 100.0)
        #expect(range.start == 10.0)
        #expect(range.end == 10.0 + SourceVideoRetrimmer.minSceneDuration)
    }

    @Test("clampedRange pushes start left when end hits source duration")
    func testClampedRangeMinDurationPushesStartLeft() {
        let range = SourceVideoRetrimmer.clampedRange(start: 99.0, end: 99.5, sourceDuration: 100.0)
        #expect(range.end == 100.0)
        #expect(range.start == 100.0 - SourceVideoRetrimmer.minSceneDuration)
        #expect(range.end - range.start == SourceVideoRetrimmer.minSceneDuration)
    }

    @Test("clampedRange leaves a valid range unchanged")
    func testClampedRangeNominalUnchanged() {
        let range = SourceVideoRetrimmer.clampedRange(start: 10.0, end: 40.0, sourceDuration: 100.0)
        #expect(range.start == 10.0)
        #expect(range.end == 40.0)
    }

    @Test("clampedRange protects against zero, negative or NaN sourceDuration")
    func testClampedRangeInvalidSourceDuration() {
        for duration in [0.0, -50.0, Double.nan] {
            let range = SourceVideoRetrimmer.clampedRange(start: 10.0, end: 40.0, sourceDuration: duration)
            #expect(range.start == 10.0)
            #expect(range.end == 40.0)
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
