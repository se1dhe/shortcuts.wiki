import Foundation
import CoreGraphics
import AppKit
import AVFoundation
import Vision
import UniformTypeIdentifiers

/// Протокол генератора обложек для вертикальных и квадратных шортсов (SOLID: ISP & DIP).
@MainActor
protocol ShortsCoverGeneratingProtocol {
    /// Генерация вертикальной обложки 9:16 (1080x1920) для TikTok, Instagram Reels и YouTube Shorts
    func generate9x16Cover(
        clip: ShortClip,
        sourceImage: CGImage?,
        movieTitle: String
    ) throws -> CGImage

    /// Генерация квадратной обложки 1:1 (1080x1080) для Telegram-постов
    func generate1x1Cover(
        clip: ShortClip,
        sourceImage: CGImage?,
        movieTitle: String
    ) throws -> CGImage

    /// Генерация и сохранение обеих обложек в папку `Export/<Фильм>/Covers/`
    func generateAndSaveCovers(
        clip: ShortClip,
        movieTitle: String,
        settings: AppSettings
    ) async throws -> (storyCoverURL: URL, feedCoverURL: URL)
}

/// Сервис генерации кинематографических обложек шортсов (SOLID: Single Responsibility).
@MainActor
final class ShortsCoverGenerator: ShortsCoverGeneratingProtocol {

    private let protagonistService = ProtagonistFaceService()
    /// Принт лица главного героя, вычисленный перед генерацией обложек (nil → старое поведение)
    private var protagonistPrintOverride: FaceFeaturePrint?

    init() {}

    // MARK: - 9:16 Cover (TikTok, Reels, Shorts)

    func generate9x16Cover(
        clip: ShortClip,
        sourceImage: CGImage?,
        movieTitle: String
    ) throws -> CGImage {
        let renderSize = CGSize(width: 1080, height: 1920)
        let resolvedImage = try resolveBaseImage(clip: clip, provided: sourceImage, targetSize: renderSize)
        let faceBox = detectBestFace(in: resolvedImage)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(renderSize.width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MediaExtractorError.clipExportFailed("Failed to create CGContext for 9:16 cover")
        }

        // 1. Отрисовка базового кадра с центрированием по лицу персонажа
        drawCroppedImage(resolvedImage, in: ctx, targetSize: renderSize, faceBox: faceBox)

        // 2. Кинематографические градиентные виньетки сверху и снизу
        drawGradients(in: ctx, size: renderSize, topH: 520.0, bottomH: 720.0)

        // 3. Типографика и брендинг
        let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext

        let accentColor = NSColor(calibratedRed: 1.0, green: 0.89, blue: 0.36, alpha: 1.0)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.96)
        shadow.shadowBlurRadius = 16.0
        shadow.shadowOffset = NSSize(width: 0, height: -3.0)

        // Логотип канала TELONYX в верхней части (y ~ 1770)
        drawChannelBadge(at: CGPoint(x: (renderSize.width - 240.0) / 2.0, y: 1760.0), width: 240.0, height: 48.0, accentColor: accentColor)

        // Название фильма «НАЗВАНИЕ» (y ~ 1680)
        let cleanMovie = (movieTitle.isEmpty ? (clip.detectedMovieTitle.isEmpty ? "КИНО" : clip.detectedMovieTitle) : movieTitle).uppercased()
        let movieFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 26.0, fallback: .bold)
        let movieParagraph = NSMutableParagraphStyle()
        movieParagraph.alignment = .center
        let movieAttrs: [NSAttributedString.Key: Any] = [
            .font: movieFont,
            .foregroundColor: accentColor,
            .shadow: shadow,
            .paragraphStyle: movieParagraph,
            .kern: 3.5
        ]
        let movieStr = NSAttributedString(string: "«\(cleanMovie)»", attributes: movieAttrs)
        movieStr.draw(in: CGRect(x: 40.0, y: 1675.0, width: renderSize.width - 80.0, height: 40.0))

        // Хук / ударная реплика в нижней трети (y: 280 ... 580)
        let rawHook = clip.candidate.hook.strippingHTMLTags.trimmingCharacters(in: .whitespacesAndNewlines)
        let hookText = rawHook.isEmpty ? (clip.variants.first?.hook.strippingHTMLTags ?? "МОМЕНТ, КОТОРЫЙ ИЗМЕНИЛ ВСЁ") : rawHook

        var hookFontSize: CGFloat = 58.0
        let hookParagraph = NSMutableParagraphStyle()
        hookParagraph.alignment = .center
        hookParagraph.lineBreakMode = .byWordWrapping
        hookParagraph.lineSpacing = 8.0

        var hookAttrs: [NSAttributedString.Key: Any] = [
            .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy),
            .foregroundColor: NSColor.white,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.5,
            .shadow: shadow,
            .paragraphStyle: hookParagraph,
            .kern: 2.0
        ]

        var hookStr = NSAttributedString(string: hookText.uppercased(), attributes: hookAttrs)
        let maxW: CGFloat = renderSize.width - 120.0
        var bounds = hookStr.boundingRect(with: CGSize(width: maxW, height: 400.0), options: [.usesLineFragmentOrigin, .usesFontLeading])

        if bounds.height > 260.0 {
            hookFontSize = 44.0
            hookAttrs[.font] = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy)
            hookStr = NSAttributedString(string: hookText.uppercased(), attributes: hookAttrs)
            bounds = hookStr.boundingRect(with: CGSize(width: maxW, height: 400.0), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }

        let hookY: CGFloat = 260.0
        hookStr.draw(in: CGRect(x: 60.0, y: hookY, width: maxW, height: bounds.height + 20.0))

        // Акцентная плашка в самом низу
        let ctaFont = NSFont.systemFont(ofSize: 18.0, weight: .bold)
        let ctaParagraph = NSMutableParagraphStyle()
        ctaParagraph.alignment = .center
        let ctaAttrs: [NSAttributedString.Key: Any] = [
            .font: ctaFont,
            .foregroundColor: NSColor(calibratedWhite: 0.92, alpha: 0.85),
            .paragraphStyle: ctaParagraph,
            .kern: 1.5
        ]
        let ctaStr = NSAttributedString(string: "СМОТРИ ПОЛНУЮ СЦЕНУ В TELEGRAM • @telonyx_club", attributes: ctaAttrs)
        ctaStr.draw(in: CGRect(x: 40.0, y: 130.0, width: renderSize.width - 80.0, height: 30.0))

        NSGraphicsContext.restoreGraphicsState()

        guard let output = ctx.makeImage() else {
            throw MediaExtractorError.clipExportFailed("Failed to render 9:16 cover CGImage")
        }
        return output
    }

    // MARK: - 1:1 Cover (Telegram)

    func generate1x1Cover(
        clip: ShortClip,
        sourceImage: CGImage?,
        movieTitle: String
    ) throws -> CGImage {
        let renderSize = CGSize(width: 1080, height: 1080)
        let resolvedImage = try resolveBaseImage(clip: clip, provided: sourceImage, targetSize: renderSize)
        let faceBox = detectBestFace(in: resolvedImage)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(renderSize.width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MediaExtractorError.clipExportFailed("Failed to create CGContext for 1:1 cover")
        }

        drawCroppedImage(resolvedImage, in: ctx, targetSize: renderSize, faceBox: faceBox)
        drawGradients(in: ctx, size: renderSize, topH: 280.0, bottomH: 420.0)

        let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext

        let accentColor = NSColor(calibratedRed: 1.0, green: 0.89, blue: 0.36, alpha: 1.0)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.96)
        shadow.shadowBlurRadius = 14.0
        shadow.shadowOffset = NSSize(width: 0, height: -3.0)

        // Верхний бейдж TELONYX CINEMA
        drawChannelBadge(at: CGPoint(x: (renderSize.width - 230.0) / 2.0, y: 990.0), width: 230.0, height: 44.0, accentColor: accentColor)

        // Название фильма «НАЗВАНИЕ»
        let cleanMovie = (movieTitle.isEmpty ? (clip.detectedMovieTitle.isEmpty ? "КИНО" : clip.detectedMovieTitle) : movieTitle).uppercased()
        let movieFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 24.0, fallback: .bold)
        let movieParagraph = NSMutableParagraphStyle()
        movieParagraph.alignment = .center
        let movieAttrs: [NSAttributedString.Key: Any] = [
            .font: movieFont,
            .foregroundColor: accentColor,
            .shadow: shadow,
            .paragraphStyle: movieParagraph,
            .kern: 3.0
        ]
        let movieStr = NSAttributedString(string: "«\(cleanMovie)»", attributes: movieAttrs)
        movieStr.draw(in: CGRect(x: 40.0, y: 925.0, width: renderSize.width - 80.0, height: 35.0))

        // Хук / заголовок
        let rawHook = clip.candidate.hook.strippingHTMLTags.trimmingCharacters(in: .whitespacesAndNewlines)
        let hookText = rawHook.isEmpty ? (clip.variants.first?.hook.strippingHTMLTags ?? "КУЛЬТОВЫЙ МОМЕНТ КИНО") : rawHook

        var hookFontSize: CGFloat = 46.0
        let hookParagraph = NSMutableParagraphStyle()
        hookParagraph.alignment = .center
        hookParagraph.lineBreakMode = .byWordWrapping
        hookParagraph.lineSpacing = 6.0

        var hookAttrs: [NSAttributedString.Key: Any] = [
            .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy),
            .foregroundColor: NSColor.white,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.0,
            .shadow: shadow,
            .paragraphStyle: hookParagraph,
            .kern: 2.0
        ]

        var hookStr = NSAttributedString(string: hookText.uppercased(), attributes: hookAttrs)
        let maxW: CGFloat = renderSize.width - 120.0
        var bounds = hookStr.boundingRect(with: CGSize(width: maxW, height: 300.0), options: [.usesLineFragmentOrigin, .usesFontLeading])

        if bounds.height > 160.0 {
            hookFontSize = 36.0
            hookAttrs[.font] = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy)
            hookStr = NSAttributedString(string: hookText.uppercased(), attributes: hookAttrs)
            bounds = hookStr.boundingRect(with: CGSize(width: maxW, height: 300.0), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }

        let hookY: CGFloat = 110.0
        hookStr.draw(in: CGRect(x: 60.0, y: hookY, width: maxW, height: bounds.height + 15.0))

        // Бейдж Telegram внизу
        let tgFont = NSFont.systemFont(ofSize: 17.0, weight: .bold)
        let tgParagraph = NSMutableParagraphStyle()
        tgParagraph.alignment = .center
        let tgAttrs: [NSAttributedString.Key: Any] = [
            .font: tgFont,
            .foregroundColor: NSColor(calibratedWhite: 0.90, alpha: 0.85),
            .paragraphStyle: tgParagraph,
            .kern: 1.5
        ]
        let tgStr = NSAttributedString(string: "TELEGRAM: @telonyx_club", attributes: tgAttrs)
        tgStr.draw(in: CGRect(x: 40.0, y: 55.0, width: renderSize.width - 80.0, height: 26.0))

        NSGraphicsContext.restoreGraphicsState()

        guard let output = ctx.makeImage() else {
            throw MediaExtractorError.clipExportFailed("Failed to render 1:1 cover CGImage")
        }
        return output
    }

    // MARK: - Save to Movie Folder

    func generateAndSaveCovers(
        clip: ShortClip,
        movieTitle: String,
        settings: AppSettings
    ) async throws -> (storyCoverURL: URL, feedCoverURL: URL) {
        let rawMovie = movieTitle.isEmpty ? (clip.detectedMovieTitle.isEmpty ? "Фильм" : clip.detectedMovieTitle) : movieTitle

        // Ленивый (кэшированный) принт лица главного героя исходника; nil → старое поведение выбора кадра
        if let clipURL = clip.clipJob?.url {
            protagonistPrintOverride = await protagonistService.protagonistFeaturePrint(for: clipURL)
        }
        defer { protagonistPrintOverride = nil }

        let cover9x16 = try generate9x16Cover(clip: clip, sourceImage: nil, movieTitle: rawMovie)
        let cover1x1 = try generate1x1Cover(clip: clip, sourceImage: nil, movieTitle: rawMovie)

        let safeClipName = MovieExportManager.sanitizeDirectoryName(
            clip.suggestedFileName.replacingOccurrences(of: ".mp4", with: "")
        )

        let storyData = try jpegData(from: cover9x16)
        let feedData = try jpegData(from: cover1x1)

        let storyURL = try MovieExportManager.autoExportCover(
            imageData: storyData,
            fileName: "\(safeClipName)_Cover_9x16.jpg",
            movieTitle: rawMovie,
            settings: settings
        )

        let feedURL = try MovieExportManager.autoExportCover(
            imageData: feedData,
            fileName: "\(safeClipName)_Cover_1x1.jpg",
            movieTitle: rawMovie,
            settings: settings
        )

        return (storyURL, feedURL)
    }

    // MARK: - Private Helpers

    private func resolveBaseImage(clip: ShortClip, provided: CGImage?, targetSize: CGSize) throws -> CGImage {
        if let provided { return provided }

        guard let clipURL = clip.clipJob?.url else {
            throw MediaExtractorError.clipExportFailed("No video URL available for thumbnail extraction")
        }

        let asset = AVURLAsset(url: clipURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)

        let duration = clip.clipJob?.durationSeconds ?? max(1.0, clip.candidate.end - clip.candidate.start)

        // Много-кадровый выбор при доступном принте главного героя: ищем кадр с лицом героя
        if let protagonistPrint = protagonistPrintOverride {
            let sampleCount = 6
            var bestImage: CGImage? = nil
            var bestScore = -1.0
            for i in 0..<sampleCount {
                let fraction = Double(i + 1) / Double(sampleCount + 1)
                let seekTime = CMTime(seconds: max(0.5, duration * fraction), preferredTimescale: 600)
                guard let cgImage = try? generator.copyCGImage(at: seekTime, actualTime: nil) else { continue }
                let score = scoreCoverFrame(cgImage, protagonistPrint: protagonistPrint)
                if score > bestScore {
                    bestScore = score
                    bestImage = cgImage
                }
            }
            if let bestImage { return bestImage }
        }

        let seekTime = CMTime(seconds: max(0.5, duration * 0.25), preferredTimescale: 600)
        let cgImage = try generator.copyCGImage(at: seekTime, actualTime: nil)
        return cgImage
    }

    /// Скоринг кадра обложки: совпадение лица с главным героем (1000) + доля площади лица x 100
    private func scoreCoverFrame(_ image: CGImage, protagonistPrint: FaceFeaturePrint) -> Double {
        guard let face = detectBestFaceObservation(in: image) else { return 0.0 }
        var score = Double(face.boundingBox.width * face.boundingBox.height) * 100.0
        if let crop = ProtagonistFaceService.cropFace(from: image, box: face.boundingBox),
           let print = ProtagonistFaceService.featurePrint(for: crop),
           let distance = print.distance(to: protagonistPrint),
           distance < ProtagonistFaceService.samePersonDistanceThreshold {
            score += 1000.0
        }
        return score
    }

    private func detectBestFaceObservation(in image: CGImage) -> VNFaceObservation? {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return request.results?.max(by: {
            ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
        })
    }

    private func detectBestFace(in image: CGImage) -> CGRect? {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return request.results?.max(by: {
            ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
        })?.boundingBox
    }

    private func drawCroppedImage(_ image: CGImage, in ctx: CGContext, targetSize: CGSize, faceBox: CGRect?) {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)

        let scale = max(targetSize.width / imgW, targetSize.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale

        var drawX = (targetSize.width - drawW) / 2.0
        var drawY = (targetSize.height - drawH) / 2.0

        if let face = faceBox {
            let faceCenterX = face.midX * imgW * scale
            let desiredCenterX = targetSize.width / 2.0
            drawX = min(0.0, max(targetSize.width - drawW, desiredCenterX - faceCenterX))
        }

        ctx.draw(image, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
    }

    private func drawGradients(in ctx: CGContext, size: CGSize, topH: CGFloat, bottomH: CGFloat) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = [
            CGColor(gray: 0.0, alpha: 0.88),
            CGColor(gray: 0.0, alpha: 0.40),
            CGColor(gray: 0.0, alpha: 0.0)
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.5, 1.0]) else { return }

        // Верхний градиент
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: size.width / 2.0, y: size.height),
            end: CGPoint(x: size.width / 2.0, y: size.height - topH),
            options: []
        )

        // Нижний градиент
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: size.width / 2.0, y: 0.0),
            end: CGPoint(x: size.width / 2.0, y: bottomH),
            options: []
        )
    }

    private func drawChannelBadge(at point: CGPoint, width: CGFloat, height: CGFloat, accentColor: NSColor) {
        let center = CGPoint(x: point.x + width / 2.0, y: point.y + height / 2.0)
        let emblemD = height * 2.2
        let emblemRect = CGRect(
            x: center.x - emblemD / 2.0,
            y: center.y - emblemD / 2.0,
            width: emblemD,
            height: emblemD
        )

        // Мягкая тень вместо прежней тёмной плашки
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 14.0
        shadow.shadowOffset = NSSize(width: 0.0, height: -2.0)
        shadow.set()
        NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.07, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: emblemRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        let clipPath = NSBezierPath(ovalIn: emblemRect)
        clipPath.addClip()

        if let logoImg = NSImage(named: "TelonyxLogo") {
            logoImg.draw(in: emblemRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.07, alpha: 0.9).setFill()
            clipPath.fill()
            let tAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: height * 0.45, weight: .bold),
                .foregroundColor: accentColor
            ]
            let tStr = NSAttributedString(string: "T", attributes: tAttrs)
            let tSize = tStr.size()
            tStr.draw(at: NSPoint(x: emblemRect.midX - tSize.width / 2.0, y: emblemRect.midY - tSize.height / 2.0))
        }
        NSGraphicsContext.restoreGraphicsState()

        let ring = NSBezierPath(ovalIn: emblemRect.insetBy(dx: 0.8, dy: 0.8))
        accentColor.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()

        // Текстовый фолбэк рядом с эмблемой, если логотип не найден в бандле
        if NSImage(named: "TelonyxLogo") == nil {
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 14.5, fallback: .bold),
                .foregroundColor: NSColor.white,
                .kern: 2.0
            ]
            let titleStr = NSAttributedString(string: "TELONYX", attributes: titleAttrs)
            titleStr.draw(at: NSPoint(x: emblemRect.maxX + 12.0, y: point.y + (height - 18.0) / 2.0))
        }
    }

    private func jpegData(from image: CGImage, quality: CGFloat = 0.92) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaExtractorError.clipExportFailed("Failed to create CGImageDestination")
        }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaExtractorError.clipExportFailed("Failed to finalize JPEG")
        }
        return mutableData as Data
    }
}
