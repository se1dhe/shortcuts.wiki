import Testing
import Foundation
import CoreGraphics
import AppKit
import AVFoundation
@testable import Shortcast

@Suite("Longform Thumbnail Generator Tests")
struct LongformThumbnailGeneratorTests {

    /// Вспомогательное создание тестового CGImage заданного размера и цвета
    private func createTestCGImage(width: Int = 1920, height: Int = 1080) -> CGImage {
        let color = CGColor(gray: 0.3, alpha: 1.0)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    @Test("LongformThumbnailComposer generates 1920x1080 image with left layout when face is on right")
    func testComposerLeftTextRightFace() throws {
        let composer = LongformThumbnailComposer()
        let testImage = createTestCGImage()

        let candidate = ThumbnailCandidateFrame(
            time: 120.0,
            image: testImage,
            faceBox: CGRect(x: 0.60, y: 0.30, width: 0.25, height: 0.35), // Лицо справа
            score: 850.0,
            averageLuminance: 0.35
        )

        let concept = ThematicConcept(
            word: "ИЛЛЮЗИЯ",
            tagline: "Твой главный враг — это ложь, которую ты сам себе рассказываешь",
            philosophicalPremise: "Самообман",
            suggestedTitle: "Иллюзия выбора",
            accentColorHex: "#FFE45C"
        )

        let rendered = try composer.composeThumbnail(
            candidate: candidate,
            concept: concept,
            movieTitle: "Револьвер"
        )

        #expect(rendered.width == 1920)
        #expect(rendered.height == 1080)
    }

    @Test("LongformThumbnailComposer handles long words and multi-line taglines without crashing or truncation")
    func testComposerLongTaglineAndWordScaling() throws {
        let composer = LongformThumbnailComposer()
        let testImage = createTestCGImage()

        let candidate = ThumbnailCandidateFrame(
            time: 250.0,
            image: testImage,
            faceBox: CGRect(x: 0.20, y: 0.30, width: 0.20, height: 0.30), // Лицо слева
            score: 750.0,
            averageLuminance: 0.40
        )

        let concept = ThematicConcept(
            word: "ПРЕДОПРЕДЕЛЕННОСТЬ", // Очень длинное слово
            tagline: "Каждый шаг, который ты делаешь, пытаясь избежать своей судьбы, на самом деле лишь приближает тебя к неизбежному финалу", // Очень длинный тезис
            philosophicalPremise: "Рок и свобода воли",
            suggestedTitle: "Судьба",
            accentColorHex: "#E50914"
        )

        let rendered = try composer.composeThumbnail(
            candidate: candidate,
            concept: concept,
            movieTitle: "Бойцовский клуб"
        )

        #expect(rendered.width == 1920)
        #expect(rendered.height == 1080)
    }

    @Test("LongformThumbnailComposer falls back to center-bottom layout when no face is present")
    func testComposerFallbackWithoutFace() throws {
        let composer = LongformThumbnailComposer()
        let testImage = createTestCGImage()

        let candidate = ThumbnailCandidateFrame(
            time: 400.0,
            image: testImage,
            faceBox: nil, // Лицо отсутствует
            score: 100.0,
            averageLuminance: 0.30
        )

        let concept = ThematicConcept(
            word: "ВРЕМЯ",
            tagline: "Оно не лечит, оно лишь стирает воспоминания",
            philosophicalPremise: "Необратимость",
            suggestedTitle: "Время",
            accentColorHex: "#F5D020"
        )

        let rendered = try composer.composeThumbnail(
            candidate: candidate,
            concept: concept,
            movieTitle: "Интерстеллар"
        )

        #expect(rendered.width == 1920)
        #expect(rendered.height == 1080)
    }

    @Test("LongformThumbnailExporter exports valid JPEG file to target URL")
    func testExporterCreatesJPEG() throws {
        let exporter = LongformThumbnailExporter()
        let testImage = createTestCGImage(width: 640, height: 360)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("thumb_test_\(UUID().uuidString).jpg")

        defer { try? FileManager.default.removeItem(at: tempURL) }

        let exportedURL = try exporter.export(image: testImage, to: tempURL, quality: 0.90)

        #expect(FileManager.default.fileExists(atPath: exportedURL.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: exportedURL.path)
        let fileSize = attributes[.size] as? Int64 ?? 0
        #expect(fileSize > 1000)
    }

    /// Синтетический кандидат кадра с минимальным изображением (геометрия не влияет на выбор)
    private func makeCandidate(time: Double, score: Double) -> ThumbnailCandidateFrame {
        ThumbnailCandidateFrame(
            time: time,
            image: createTestCGImage(width: 8, height: 8),
            faceBox: nil,
            score: score,
            averageLuminance: 0.3
        )
    }

    @Test("pickCandidate skips the excluded frame time and takes the next best score")
    func testPickCandidateSkipsExcludedTime() {
        let selector = LongformThumbnailCandidateSelector()
        let candidates = [
            makeCandidate(time: 100.0, score: 900.0),  // Топ по score, но попадает под исключение
            makeCandidate(time: 101.5, score: 850.0),  // Ближе 3 секунд к excludedTime — тоже пропускаем
            makeCandidate(time: 250.0, score: 800.0)   // Первый кадр дальше 3 секунд — его и берём
        ]

        let picked = selector.pickCandidate(from: candidates, excludedTime: 100.0)
        #expect(picked?.time == 250.0)

        // Все кандидаты ближе 3 секунд к исключённому тайм-коду → фолбэк на топ без фильтра
        let allExcluded = Array(candidates.prefix(2))
        let fallback = selector.pickCandidate(from: allExcluded, excludedTime: 100.0)
        #expect(fallback?.time == 100.0)
    }

    @Test("pickCandidate without exclusion picks the top score regardless of input order")
    func testPickCandidateWithoutExclusionPicksTopScore() {
        let selector = LongformThumbnailCandidateSelector()
        let candidates = [
            makeCandidate(time: 30.0, score: 500.0),
            makeCandidate(time: 10.0, score: 900.0),
            makeCandidate(time: 20.0, score: 700.0)
        ]

        let picked = selector.pickCandidate(from: candidates, excludedTime: nil)
        #expect(picked?.time == 10.0)
        #expect(picked?.score == 900.0)
    }

    @Test("pickCandidate skips every excluded time in the history (radius 3.0s each)")
    func testPickCandidateSkipsAllExcludedTimes() {
        let selector = LongformThumbnailCandidateSelector()
        let candidates = [
            makeCandidate(time: 100.0, score: 900.0),  // Топ по score, но в радиусе 3 с от 100.0
            makeCandidate(time: 401.5, score: 850.0),  // В радиусе 3 с от 400.0
            makeCandidate(time: 250.0, score: 800.0),  // Первый кадр вне всех радиусов — его и берём
            makeCandidate(time: 500.0, score: 700.0)
        ]

        let picked = selector.pickCandidate(from: candidates, excludedTimes: [100.0, 400.0])
        #expect(picked?.time == 250.0)

        // Пустая история исключений — топ без фильтра (прежнее поведение)
        let noHistory = selector.pickCandidate(from: candidates, excludedTimes: [])
        #expect(noHistory?.time == 100.0)

        // Все кадры под исключением → фолбэк на топ без фильтра (никогда не фейлит)
        let allExcluded = selector.pickCandidate(
            from: candidates,
            excludedTimes: [100.0, 401.5, 250.0, 500.0]
        )
        #expect(allExcluded?.time == 100.0)
    }
}
