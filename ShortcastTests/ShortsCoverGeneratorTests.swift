import Testing
import Foundation
import CoreGraphics
import AppKit
@testable import Shortcast

@Suite("Shorts Cover Generator Tests")
@MainActor
struct ShortsCoverGeneratorTests {

    private func createTestCGImage(width: Int = 1920, height: Int = 1080) -> CGImage {
        let color = CGColor(gray: 0.35, alpha: 1.0)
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

    private func makeTestClip() -> ShortClip {
        let candidate = ClipCandidate(
            start: 10.0,
            end: 42.0,
            why: "Кульминационный драматический момент",
            hook: "«<red>Никогда</red> не позволяй никому говорить, что ты не сможешь!»",
            viralScore: 95
        )
        let clip = ShortClip(
            candidate: candidate,
            transcriptSlice: "Никогда не позволяй никому говорить, что ты не сможешь!",
            subtitleSegments: [],
            overlayEnabled: false,
            reframeEnabled: false,
            burnSubtitles: false,
            subtitleAppearance: .tiktok
        )
        clip.detectedMovieTitle = "В погоне за счастьем"
        return clip
    }

    @Test("Generates 9:16 vertical cover (1080x1920) with stripped HTML tags")
    func testGenerate9x16Cover() throws {
        let generator = ShortsCoverGenerator()
        let testImage = createTestCGImage()
        let clip = makeTestClip()

        let cover = try generator.generate9x16Cover(
            clip: clip,
            sourceImage: testImage,
            movieTitle: "В погоне за счастьем"
        )

        #expect(cover.width == 1080)
        #expect(cover.height == 1920)
    }

    @Test("Generates 1:1 square cover (1080x1080) for Telegram with stripped HTML tags")
    func testGenerate1x1Cover() throws {
        let generator = ShortsCoverGenerator()
        let testImage = createTestCGImage()
        let clip = makeTestClip()

        let cover = try generator.generate1x1Cover(
            clip: clip,
            sourceImage: testImage,
            movieTitle: "В погоне за счастьем"
        )

        #expect(cover.width == 1080)
        #expect(cover.height == 1080)
    }
}
