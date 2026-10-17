import AVFoundation
import AppKit
import CoreGraphics
import OSLog
import UniformTypeIdentifiers
import Vision

/// Протокол генератора обложек YouTube в стиле канала @prrodan и Shortcast Cinema (SOLID: DIP)
protocol LongformThumbnailGeneratingProtocol: Sendable {
    /// Генерирует обложку и возвращает URL файла + тайм-код кадра (frameTime),
    /// чтобы при перегенерации можно было исключить уже использованный кадр.
    func generateThumbnail(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        concept: ThematicConcept,
        movieTitle: String,
        outputURL: URL,
        excludedTime: Double?
    ) async throws -> (url: URL, frameTime: Double)

    /// Вариант с историей исключений: кадр не должен быть ближе 3 секунд НИ К ОДНОМУ
    /// из ранее использованных тайм-кодов (многократная перегенерация реально меняет картинку).
    func generateThumbnail(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        concept: ThematicConcept,
        movieTitle: String,
        outputURL: URL,
        excludedTimes: [Double]
    ) async throws -> (url: URL, frameTime: Double)
}

extension LongformThumbnailGeneratingProtocol {
    /// Дефолтная реализация для новых конформеров: исключаем ближайший из переданных тайм-кодов.
    /// LongformThumbnailGenerator переопределяет её полноценной фильтрацией по всей истории.
    func generateThumbnail(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        concept: ThematicConcept,
        movieTitle: String,
        outputURL: URL,
        excludedTimes: [Double]
    ) async throws -> (url: URL, frameTime: Double) {
        try await generateThumbnail(
            sourceAsset: sourceAsset,
            segments: segments,
            concept: concept,
            movieTitle: movieTitle,
            outputURL: outputURL,
            excludedTime: excludedTimes.first
        )
    }
}

/// Модель оцененного кандидата кадра для обложки
struct ThumbnailCandidateFrame: Sendable {
    let time: Double
    let image: CGImage
    let faceBox: CGRect?
    let score: Double
    let averageLuminance: Double
}

/// Компоновка обложки в зависимости от положения ключевого объекта
enum ThumbnailLayoutMode: Sendable {
    /// Главный герой справа (правило третей), текст слева с горизонтальным кино-градиентом
    case leftTextRightFace
    /// Главный герой слева, текст справа с градиентом справа
    case rightTextLeftFace
    /// Лицо не найдено или по центру: текст снизу с глубоким нижним градиентом
    case centerBottomFallback
}

/// Детектированное лицо кадра с опциональным принтом для сопоставления с главным героем
private struct DetectedFace: Sendable {
    let box: CGRect
    let area: CGFloat
    let print: FaceFeaturePrint?
}

/// Чистые данные лица кадра для выбора ключевого лица (без Vision-зависимостей — удобно тестировать)
struct ThumbnailFaceCandidate: Sendable {
    let box: CGRect
    /// Дистанция принта лица до принта главного героя; nil — принт не построен/не вычислен
    let protagonistDistance: Double?
}

/// Результат выбора ключевого лица кадра: бокс + совпадение с главным героем
struct ThumbnailSelectedFace: Sendable {
    let box: CGRect
    let matchesProtagonist: Bool
}

/// Сервис умного подбора и скоринга кадров через Apple Vision (SOLID: Single Responsibility)
final class LongformThumbnailCandidateSelector: Sendable {

    /// Подбирает наиболее выразительный кадр фильма (портретный крупный план героя с высоким контрастом).
    /// - Parameter excludedTimes: история уже использованных тайм-кодов — победитель не должен быть
    ///   ближе 3 секунд ни к одному из них.
    func selectBestCandidate(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        renderSize: CGSize = CGSize(width: 1920, height: 1080),
        protagonistPrint: FaceFeaturePrint? = nil,
        excludedTimes: [Double] = []
    ) async throws -> ThumbnailCandidateFrame {
        let candidateTimes = generateCandidateTimestamps(segments: segments, sourceAsset: sourceAsset)

        let generator = AVAssetImageGenerator(asset: sourceAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = renderSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        var scoredCandidates: [ThumbnailCandidateFrame] = []

        for timeSec in candidateTimes {
            let cmTime = CMTime(seconds: timeSec, preferredTimescale: 600)
            guard let (cgImage, _) = try? await generator.image(at: cmTime) else {
                continue
            }

            let luminance = calculateAverageLuminance(of: cgImage)

            // Если кадр полностью черный (склейка в темноту) или выбелен - отсекаем
            if luminance < 0.05 {
                continue
            }

            let faces = detectFaces(in: cgImage, needsPrints: protagonistPrint != nil)

            // Дистанция КАЖДОГО лица до принта героя (по-лицевой разрез, а не по-кадровый):
            // именно по нему выбираем лицо, которое попадёт на обложку
            let faceCandidates = faces.map { face -> ThumbnailFaceCandidate in
                var distance: Double? = nil
                if let heroPrint = protagonistPrint,
                   let facePrint = face.print,
                   let distanceValue = facePrint.distance(to: heroPrint) {
                    distance = Double(distanceValue)
                }
                return ThumbnailFaceCandidate(box: face.box, protagonistDistance: distance)
            }
            let selectedFace = Self.selectFace(faces: faceCandidates, hasProtagonistPrint: protagonistPrint != nil)
            let bestFaceBox = selectedFace?.box
            let selectedFaceMatches = selectedFace?.matchesProtagonist ?? false

            // Признак «все лица кадра чужие» считается по ВСЕМ лицам (без изменений)
            var allFacesDistant = false
            if let protagonistPrint {
                let distances = faces.compactMap { $0.print?.distance(to: protagonistPrint) }
                allFacesDistant = !distances.isEmpty && distances.allSatisfy {
                    Double($0) > Double(ProtagonistFaceService.samePersonDistanceThreshold) * 1.5
                }
            }

            let score = Self.scoreCandidate(
                time: timeSec,
                luminance: luminance,
                bestFaceBox: bestFaceBox,
                faceCount: faces.count,
                candidateTimes: candidateTimes,
                hasProtagonistPrint: protagonistPrint != nil,
                selectedFaceMatches: selectedFaceMatches,
                allFacesDistant: allFacesDistant
            )

            scoredCandidates.append(
                ThumbnailCandidateFrame(
                    time: timeSec,
                    image: cgImage,
                    faceBox: bestFaceBox,
                    score: score,
                    averageLuminance: luminance
                )
            )
        }

        // Сортируем по очкам выразительности и выбираем топ
        // (с исключением уже использованных тайм-кодов при перегенерации)
        if let best = pickCandidate(from: scoredCandidates, excludedTimes: excludedTimes) {
            return best
        }

        // Если не удалось извлечь ни одного кадра из кандидатов, берем аварийный кадр
        let fallbackTime = segments.first?.start ?? 60.0
        let (fallbackImage, _) = try await generator.image(at: CMTime(seconds: fallbackTime, preferredTimescale: 600))
        return ThumbnailCandidateFrame(
            time: fallbackTime,
            image: fallbackImage,
            faceBox: nil,
            score: 0.0,
            averageLuminance: calculateAverageLuminance(of: fallbackImage)
        )
    }

    /// Чистый выбор лучшего кандидата из уже оценённых кадров: топ по score, но не ближе
    /// 3.0 секунд НИ К ОДНОМУ из исключённых тайм-кодов (история перегенераций обложки).
    /// Если все кадры попадают под исключение — фолбэк на топ без фильтра (никогда не фейлит).
    func pickCandidate(from candidates: [ThumbnailCandidateFrame], excludedTimes: [Double]) -> ThumbnailCandidateFrame? {
        let sorted = candidates.sorted(by: { $0.score > $1.score })
        if !excludedTimes.isEmpty,
           let picked = sorted.first(where: { candidate in
               excludedTimes.allSatisfy { abs(candidate.time - $0) > 3.0 }
           }) {
            return picked
        }
        return sorted.first
    }

    /// Старая точка входа с одним исключением — делегирует в перегрузку с историей тайм-кодов
    func pickCandidate(from candidates: [ThumbnailCandidateFrame], excludedTime: Double?) -> ThumbnailCandidateFrame? {
        pickCandidate(from: candidates, excludedTimes: [excludedTime].compactMap { $0 })
    }

    /// Генерирует 12-16 контрольных точек по всему хронометражу фильма
    private func generateCandidateTimestamps(segments: [TimeSegment], sourceAsset: AVURLAsset) -> [Double] {
        guard !segments.isEmpty else {
            // Если сегменты не переданы, распределяем точки равномерно по видео
            let dur = CMTimeGetSeconds(sourceAsset.duration)
            let safeDur = dur.isFinite && dur > 10.0 ? dur : 300.0
            return [0.15, 0.30, 0.45, 0.55, 0.65, 0.75, 0.85].map { $0 * safeDur }
        }

        var times: [Double] = []
        for seg in segments {
            // Середина сегмента
            times.append(seg.start + seg.duration * 0.5)
            // Дополнительные точки для длинных эмоциональных сцен
            if seg.duration >= 7.0 {
                times.append(seg.start + seg.duration * 0.25)
                times.append(seg.start + seg.duration * 0.75)
            }
        }

        // Если точек слишком много, берем до 16 равномерно распределенных
        if times.count > 16 {
            let step = Double(times.count) / 16.0
            var sampled: [Double] = []
            for i in 0..<16 {
                let idx = min(Int(Double(i) * step), times.count - 1)
                sampled.append(times[idx])
            }
            return sampled
        }

        return times
    }

    /// Детекция лиц через Apple Vision Framework (+ принты крупнейших лиц для сопоставления с главным героем)
    private func detectFaces(in cgImage: CGImage, needsPrints: Bool) -> [DetectedFace] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])

        let faces = (request.results ?? [])
            .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }

        return faces.prefix(4).map { face in
            let box = face.boundingBox
            let print: FaceFeaturePrint?
            if needsPrints, let crop = ProtagonistFaceService.cropFace(from: cgImage, box: box) {
                print = ProtagonistFaceService.featurePrint(for: crop)
            } else {
                print = nil
            }
            return DetectedFace(box: box, area: box.width * box.height, print: print)
        }
    }

    // MARK: - Константы и чистые функции скоринга (без Vision — покрываются юнит-тестами)

    /// Бонус за совпадение ВЫБРАННОГО лица кадра с главным героем: +1000 — паритет со скорингом
    /// shorts-обложек (ShortsCoverGenerator.scoreCoverFrame), чтобы кадр с героем всегда
    /// побеждал любой крупный план второстепенного персонажа (баг «Stelline вместо K»).
    static let protagonistMatchBonus: Double = 1000.0

    /// Штраф за чужое лицо, когда принт героя построен: −800. Композиционные бонусы кадра
    /// (до ~1530) больше не позволяют чужому крупному плану обогнать кадр с героем, но при
    /// полном отсутствии героя в кадрах-кандидатах все оштрафованы одинаково — фолбэк-обложка
    /// всё равно собирается.
    static let protagonistMismatchPenalty: Double = -800.0

    /// Дельта протагониста для скоринга:
    /// - принт героя есть и выбранное лицо совпало → +1000;
    /// - принт есть, но выбранное лицо — другой человек → −800;
    /// - принта нет → 0 (точное прежнее поведение: обложка генерируется как раньше).
    static func protagonistScoreDelta(hasPrint: Bool, selectedFaceMatches: Bool) -> Double {
        guard hasPrint else { return 0.0 }
        return selectedFaceMatches ? protagonistMatchBonus : protagonistMismatchPenalty
    }

    /// Выбор ключевого лица кадра: при совпадении хотя бы одного лица с принтом героя берём
    /// САМОЕ ПОХОЖЕЕ лицо (минимальная дистанция), иначе — крупнейшее (прежнее поведение).
    /// Важно: faces должны быть отсортированы по убыванию площади (как возвращает detectFaces).
    static func selectFace(
        faces: [ThumbnailFaceCandidate],
        hasProtagonistPrint: Bool,
        matchThreshold: Double = Double(ProtagonistFaceService.samePersonDistanceThreshold)
    ) -> ThumbnailSelectedFace? {
        guard let largest = faces.first else { return nil }
        guard hasProtagonistPrint else {
            return ThumbnailSelectedFace(box: largest.box, matchesProtagonist: false)
        }
        let matched = faces.filter { $0.protagonistDistance.map { $0 < matchThreshold } ?? false }
        if let best = matched.min(by: {
            ($0.protagonistDistance ?? Double.greatestFiniteMagnitude)
                < ($1.protagonistDistance ?? Double.greatestFiniteMagnitude)
        }) {
            return ThumbnailSelectedFace(box: best.box, matchesProtagonist: true)
        }
        return ThumbnailSelectedFace(box: largest.box, matchesProtagonist: false)
    }

    /// Оценка кадра для кинематографической обложки YouTube.
    /// Чистая статическая функция (только числа/боксы/флаги) — тестируется напрямую.
    static func scoreCandidate(
        time: Double,
        luminance: Double,
        bestFaceBox: CGRect?,
        faceCount: Int,
        candidateTimes: [Double],
        hasProtagonistPrint: Bool = false,
        selectedFaceMatches: Bool = false,
        allFacesDistant: Bool = false
    ) -> Double {
        var score: Double = 0.0

        // 1. Оценка лица
        if let box = bestFaceBox {
            let area = box.width * box.height
            // Идеальный портретный план для обложки (крупный или поясной план героя)
            if area >= 0.035 && area <= 0.40 {
                score += 550.0
            } else if area > 0.40 && area <= 0.65 {
                score += 400.0 // Сверхкрупный драматический план
            } else if area > 0.015 {
                score += 200.0 // Средний общий план
            }

            // Композиция по правилу третей (лицо сбоку идеально оставляет место для гигантского текста)
            let midX = box.midX
            if midX >= 0.42 && midX <= 0.85 {
                score += 350.0 // Идеально: лицо справа, текст слева (стандарт чтения слева направо)
            } else if midX >= 0.15 && midX < 0.42 {
                score += 250.0 // Лицо слева, текст справа
            } else {
                score += 150.0 // Лицо по центру
            }

            // Одиночный крупный план главного героя ценится выше всего!
            if faceCount == 1 {
                score += 450.0
            } else if faceCount == 2 {
                score += 80.0
            } else {
                score -= 300.0 // Массовка отвлекает
            }

            // Сопоставление ВЫБРАННОГО лица с главным героем: +1000 за героя, −800 за чужое
            // лицо (паритет со shorts). Без принта героя дельта = 0 — прежнее поведение.
            score += protagonistScoreDelta(hasPrint: hasProtagonistPrint, selectedFaceMatches: selectedFaceMatches)
            if !selectedFaceMatches, allFacesDistant, area >= 0.035 {
                score -= 100.0 // Крупный план второстепенного персонажа — не подходит для обложки
            }
        } else {
            // На обложке эссе ОБЯЗАН быть главный герой! Без лица кадр строго штрафуется.
            score -= 1500.0
        }

        // 2. Оценка яркости и контраста (избегаем слишком темных или пересвеченных кадров)
        if luminance >= 0.15 && luminance <= 0.65 {
            score += 100.0 // Оптимальный кинематографический контраст
        } else if luminance < 0.08 {
            score -= 600.0 // Слишком темный кадр
        } else if luminance > 0.85 {
            score -= 300.0 // Пересвеченный кадр
        }

        // 3. Бонус кульминации (кадры из эмоциональной середины и финала обычно выразительнее экспозиции)
        if let minTime = candidateTimes.min(), let maxTime = candidateTimes.max(), maxTime > minTime {
            let relativePos = (time - minTime) / (maxTime - minTime)
            if relativePos >= 0.35 && relativePos <= 0.85 {
                score += 80.0
            }
        }

        return score
    }

    /// Быстрый расчет средней яркости кадра через дискретный 16x16 сэмпл
    private func calculateAverageLuminance(of image: CGImage) -> Double {
        let sampleSize = 16
        var pixelData = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        
        guard let ctx = CGContext(
            data: &pixelData,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return 0.3
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var totalLum: Double = 0.0
        let totalCount = Double(sampleSize * sampleSize)
        for i in stride(from: 0, to: pixelData.count, by: 4) {
            let r = Double(pixelData[i]) / 255.0
            let g = Double(pixelData[i + 1]) / 255.0
            let b = Double(pixelData[i + 2]) / 255.0
            // Формула яркости Rec. 709
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            totalLum += lum
        }

        return totalLum / totalCount
    }
}

/// Сервис компоновки, кино-грейдинга и монументальной типографики обложки (SOLID: Single Responsibility)
final class LongformThumbnailComposer: Sendable {

    func composeThumbnail(
        candidate: ThumbnailCandidateFrame,
        concept: ThematicConcept,
        movieTitle: String,
        renderSize: CGSize = CGSize(width: 1920, height: 1080)
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let context = CGContext(
            data: nil,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(renderSize.width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "ThumbnailComposer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Не удалось создать графический контекст."])
        }

        // 1. Черная кинематографическая база
        context.setFillColor(CGColor(gray: 0.0, alpha: 1.0))
        context.fill(CGRect(origin: .zero, size: renderSize))

        // 2. Отрисовка кадра с Aspect-Fill (устранение черных полос исходника)
        let srcW = CGFloat(candidate.image.width)
        let srcH = CGFloat(candidate.image.height)
        let scale = max(renderSize.width / srcW, renderSize.height / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawX = (renderSize.width - drawW) / 2.0
        let drawY = (renderSize.height - drawH) / 2.0
        context.draw(candidate.image, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))

        // 3. Определение ориентации композиции
        let layoutMode: ThumbnailLayoutMode
        if let box = candidate.faceBox {
            if box.midX >= 0.42 {
                layoutMode = .leftTextRightFace
            } else {
                layoutMode = .rightTextLeftFace
            }
        } else {
            layoutMode = .centerBottomFallback
        }

        // 4. Наложение кино-градиентов
        drawCinematicGradients(context: context, colorSpace: colorSpace, layoutMode: layoutMode, renderSize: renderSize)

        // 5. Отрисовка монументальной типографики
        drawTypography(
            context: context,
            layoutMode: layoutMode,
            concept: concept,
            movieTitle: movieTitle,
            renderSize: renderSize
        )

        guard let finalImage = context.makeImage() else {
            throw NSError(domain: "ThumbnailComposer", code: -2, userInfo: [NSLocalizedDescriptionKey: "Не удалось сформировать изображение."])
        }

        return finalImage
    }

    /// Кинематографический градиент: глубокое затемнение на стороне текста + мягкая верхняя/нижняя виньетка
    private func drawCinematicGradients(
        context: CGContext,
        colorSpace: CGColorSpace,
        layoutMode: ThumbnailLayoutMode,
        renderSize: CGSize
    ) {
        let gradColors = [
            CGColor(gray: 0.0, alpha: 0.96),
            CGColor(gray: 0.0, alpha: 0.88),
            CGColor(gray: 0.0, alpha: 0.50),
            CGColor(gray: 0.0, alpha: 0.0)
        ] as CFArray
        let gradLocations: [CGFloat] = [0.0, 0.40, 0.70, 1.0]

        if let sideGrad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: gradLocations) {
            switch layoutMode {
            case .leftTextRightFace:
                // Затемнение слева направо (текст слева)
                context.drawLinearGradient(
                    sideGrad,
                    start: CGPoint(x: 0, y: renderSize.height / 2.0),
                    end: CGPoint(x: 1250, y: renderSize.height / 2.0),
                    options: []
                )
            case .rightTextLeftFace:
                // Затемнение справа налево (текст справа)
                context.drawLinearGradient(
                    sideGrad,
                    start: CGPoint(x: renderSize.width, y: renderSize.height / 2.0),
                    end: CGPoint(x: 670, y: renderSize.height / 2.0),
                    options: []
                )
            case .centerBottomFallback:
                // Нижнее затемнение для центрированного текста
                let bottomColors = [
                    CGColor(gray: 0.0, alpha: 0.94),
                    CGColor(gray: 0.0, alpha: 0.65),
                    CGColor(gray: 0.0, alpha: 0.0)
                ] as CFArray
                if let bGrad = CGGradient(colorsSpace: colorSpace, colors: bottomColors, locations: [0.0, 0.50, 1.0]) {
                    context.drawLinearGradient(
                        bGrad,
                        start: CGPoint(x: renderSize.width / 2.0, y: 0),
                        end: CGPoint(x: renderSize.width / 2.0, y: 680),
                        options: []
                    )
                }
            }
        }

        // Мягкая виньетка сверху и снизу
        let edgeColors = [CGColor(gray: 0.0, alpha: 0.60), CGColor(gray: 0.0, alpha: 0.0)] as CFArray
        if let edgeGrad = CGGradient(colorsSpace: colorSpace, colors: edgeColors, locations: [0.0, 1.0]) {
            // Верх
            context.drawLinearGradient(
                edgeGrad,
                start: CGPoint(x: renderSize.width / 2.0, y: renderSize.height),
                end: CGPoint(x: renderSize.width / 2.0, y: renderSize.height - 200.0),
                options: []
            )
            // Низ
            context.drawLinearGradient(
                edgeGrad,
                start: CGPoint(x: renderSize.width / 2.0, y: 0),
                end: CGPoint(x: renderSize.width / 2.0, y: 220.0),
                options: []
            )
        }
    }

    /// Отрисовка монументальной типографики в стиле @prrodan (SOLID: Single Responsibility)
    private func drawTypography(
        context: CGContext,
        layoutMode: ThumbnailLayoutMode,
        concept: ThematicConcept,
        movieTitle: String,
        renderSize: CGSize
    ) {
        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext

        // Координаты размещения текстового блока
        let textX: CGFloat
        let textMaxW: CGFloat
        let baseY: CGFloat
        let isCentered: Bool

        switch layoutMode {
        case .leftTextRightFace:
            textX = 110.0
            textMaxW = 820.0
            baseY = 340.0
            isCentered = false
        case .rightTextLeftFace:
            textX = 990.0
            textMaxW = 820.0
            baseY = 340.0
            isCentered = false
        case .centerBottomFallback:
            textX = 140.0
            textMaxW = 1640.0
            baseY = 160.0
            isCentered = true
        }

        // Кинематографическая глубокая тень
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.98)
        shadow.shadowBlurRadius = 18.0
        shadow.shadowOffset = NSSize(width: 0, height: -4.0)

        let accentColor = NSColor(hex: concept.accentColorHex) ?? NSColor(calibratedRed: 1.0, green: 0.89, blue: 0.36, alpha: 1.0)

        // 1. Бейдж-надстрочник: ФИЛОСОФИЯ ФИЛЬМА «НАЗВАНИЕ»
        let badgeFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 22.0, fallback: .bold)
        let badgeParagraph = NSMutableParagraphStyle()
        if isCentered { badgeParagraph.alignment = .center }

        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: accentColor,
            .shadow: shadow,
            .paragraphStyle: badgeParagraph,
            .kern: 3.0
        ]
        let badgeText = "ФИЛОСОФИЯ ФИЛЬМА «\(movieTitle.uppercased())»"
        let badgeStr = NSAttributedString(string: badgeText, attributes: badgeAttrs)
        let badgeY = baseY + 360.0
        if isCentered {
            badgeStr.draw(in: CGRect(x: textX, y: badgeY, width: textMaxW, height: 40.0))
        } else {
            badgeStr.draw(at: NSPoint(x: textX, y: badgeY))
        }

        // 2. Главное якорное слово темы (монументально 125-130pt с авто-масштабированием)
        var anchorFontSize: CGFloat = isCentered ? 110.0 : 125.0
        let rawAnchor = concept.word.uppercased()

        // Проверяем ширину и уменьшаем шрифт при необходимости, чтобы слово никогда не вылезало за границу
        let testFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: anchorFontSize, fallback: .heavy)
        let testSize = (rawAnchor as NSString).size(withAttributes: [.font: testFont, .kern: 4.0])
        if testSize.width > textMaxW {
            anchorFontSize = max(65.0, floor(anchorFontSize * (textMaxW / testSize.width)))
        }

        let titleFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: anchorFontSize, fallback: .heavy)
        let titleParagraph = NSMutableParagraphStyle()
        if isCentered { titleParagraph.alignment = .center }

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: NSColor.white,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.2,
            .shadow: shadow,
            .paragraphStyle: titleParagraph,
            .kern: 4.0
        ]
        let titleStr = NSAttributedString(string: rawAnchor, attributes: titleAttrs)
        let titleY = baseY + 190.0
        if isCentered {
            titleStr.draw(in: CGRect(x: textX, y: titleY, width: textMaxW, height: 160.0))
        } else {
            titleStr.draw(at: NSPoint(x: textX, y: titleY))
        }

        // 3. Золотая акцентная разделительная черта
        let lineW: CGFloat = isCentered ? 160.0 : min(140.0, textMaxW)
        let lineX: CGFloat = isCentered ? (renderSize.width - lineW) / 2.0 : textX
        let lineRect = CGRect(x: lineX, y: baseY + 160.0, width: lineW, height: 4.5)
        context.setFillColor(accentColor.cgColor)
        context.fill(lineRect)

        // 4. Смысловой тезис / хук (жесткий перенос слов по строкам, защита от обрезания)
        var hookFontSize: CGFloat = 34.0
        let hookParagraph = NSMutableParagraphStyle()
        hookParagraph.lineBreakMode = .byWordWrapping
        hookParagraph.lineSpacing = 8.0
        if isCentered { hookParagraph.alignment = .center }

        var hookAttrs: [NSAttributedString.Key: Any] = [
            .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy),
            .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 1.0),
            .strokeColor: NSColor.black,
            .strokeWidth: -2.0,
            .shadow: shadow,
            .paragraphStyle: hookParagraph,
            .kern: 1.5
        ]

        let cleanTagline = concept.tagline.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var hookStr = NSAttributedString(string: cleanTagline, attributes: hookAttrs)

        // Измеряем высоту с переносом строк
        var measuredRect = hookStr.boundingRect(
            with: CGSize(width: textMaxW, height: 300.0),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        // Если текст слишком длинный для 3 строк, масштабируем размер шрифта вниз
        if measuredRect.height > 165.0 {
            hookFontSize = 28.0
            hookAttrs[.font] = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: hookFontSize, fallback: .heavy)
            hookStr = NSAttributedString(string: cleanTagline, attributes: hookAttrs)
            measuredRect = hookStr.boundingRect(
                with: CGSize(width: textMaxW, height: 300.0),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
        }

        let hookRect = CGRect(x: textX, y: baseY - 15.0, width: textMaxW, height: max(measuredRect.height + 20.0, 160.0))
        hookStr.draw(in: hookRect)

        // 5. Фирменный логотип канала TELONYX в верхнем углу обложки
        drawChannelBranding(
            context: context,
            renderSize: renderSize,
            layoutMode: layoutMode,
            accentColor: accentColor
        )

        NSGraphicsContext.restoreGraphicsState()
    }

    /// Отрисовка фирменного логотипа и бейджа канала TELONYX в углу обложки
    private func drawChannelBranding(
        context: CGContext,
        renderSize: CGSize,
        layoutMode: ThumbnailLayoutMode,
        accentColor: NSColor
    ) {
        let blockW: CGFloat = 264.0
        let blockH: CGFloat = 52.0
        let blockMarginX: CGFloat = 90.0
        let blockMarginY: CGFloat = 70.0

        let blockX: CGFloat
        switch layoutMode {
        case .leftTextRightFace:
            blockX = blockMarginX
        case .rightTextLeftFace:
            blockX = renderSize.width - blockW - blockMarginX
        case .centerBottomFallback:
            blockX = (renderSize.width - blockW) / 2.0
        }
        let blockCY = renderSize.height - blockH / 2.0 - blockMarginY

        // Круглая эмблема логотипа (кроп в круг с золотым кольцом)
        let emblemD: CGFloat = 100.0
        let captionGap: CGFloat = 18.0
        let captionW: CGFloat = 128.0

        let emblemRect: CGRect
        let captionRect: CGRect
        let captionAlignment: NSTextAlignment
        switch layoutMode {
        case .leftTextRightFace:
            emblemRect = CGRect(x: blockX, y: blockCY - emblemD / 2.0, width: emblemD, height: emblemD)
            captionRect = CGRect(x: emblemRect.maxX + captionGap, y: blockCY - blockH / 2.0, width: captionW, height: blockH)
            captionAlignment = .left
        case .rightTextLeftFace:
            emblemRect = CGRect(x: blockX + blockW - emblemD, y: blockCY - emblemD / 2.0, width: emblemD, height: emblemD)
            captionRect = CGRect(x: emblemRect.minX - captionGap - captionW, y: blockCY - blockH / 2.0, width: captionW, height: blockH)
            captionAlignment = .right
        case .centerBottomFallback:
            emblemRect = CGRect(x: blockX + (blockW - emblemD) / 2.0, y: blockCY - emblemD / 2.0, width: emblemD, height: emblemD)
            captionRect = .zero
            captionAlignment = .center
        }

        // Мягкая тень вместо прежней стеклянной подложки
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 16.0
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
                .font: NSFont.systemFont(ofSize: 40.0, weight: .bold),
                .foregroundColor: accentColor
            ]
            let tStr = NSAttributedString(string: "T", attributes: tAttrs)
            let tSize = tStr.size()
            tStr.draw(at: NSPoint(
                x: emblemRect.midX - tSize.width / 2.0,
                y: emblemRect.midY - tSize.height / 2.0
            ))
        }
        NSGraphicsContext.restoreGraphicsState()

        // Золотое кольцо вокруг эмблемы
        let ringPath = NSBezierPath(ovalIn: emblemRect.insetBy(dx: 0.8, dy: 0.8))
        accentColor.setStroke()
        ringPath.lineWidth = 1.8
        ringPath.stroke()

        // Компактная подпись рядом с эмблемой (слово уже есть внутри логотипа)
        if layoutMode != .centerBottomFallback {
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.alignment = captionAlignment
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 16.0, fallback: .bold),
                .foregroundColor: NSColor.white,
                .kern: 2.2,
                .paragraphStyle: titleParagraph
            ]
            let titleStr = NSAttributedString(string: "TELONYX", attributes: titleAttrs)
            titleStr.draw(in: CGRect(x: captionRect.minX, y: captionRect.maxY - 26.0, width: captionRect.width, height: 20.0))

            let subParagraph = NSMutableParagraphStyle()
            subParagraph.alignment = captionAlignment
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: accentColor,
                .kern: 1.8,
                .paragraphStyle: subParagraph
            ]
            let subStr = NSAttributedString(string: "CINEMA ESSAY", attributes: subAttrs)
            subStr.draw(in: CGRect(x: captionRect.minX, y: captionRect.minY + 2.0, width: captionRect.width, height: 14.0))
        }
    }
}

/// Сервис экспорта изображения в высококачественный JPEG (SOLID: Single Responsibility)
final class LongformThumbnailExporter: Sendable {

    func export(image: CGImage, to outputURL: URL, quality: CGFloat = 0.94) throws -> URL {
        try? FileManager.default.removeItem(at: outputURL)

        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "ThumbnailExporter", code: -3, userInfo: [NSLocalizedDescriptionKey: "Не удалось создать целевой файл JPEG."])
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "ThumbnailExporter", code: -4, userInfo: [NSLocalizedDescriptionKey: "Не удалось записать обложку на диск."])
        }

        return outputURL
    }
}

/// Главный генератор кинематографических обложек YouTube 1080p (SOLID: Facade & DIP)
final class LongformThumbnailGenerator: LongformThumbnailGeneratingProtocol, Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "Thumbnail")

    private let candidateSelector: LongformThumbnailCandidateSelector
    private let composer: LongformThumbnailComposer
    private let exporter: LongformThumbnailExporter
    private let protagonistService: ProtagonistFaceService

    init(
        candidateSelector: LongformThumbnailCandidateSelector = LongformThumbnailCandidateSelector(),
        composer: LongformThumbnailComposer = LongformThumbnailComposer(),
        exporter: LongformThumbnailExporter = LongformThumbnailExporter(),
        protagonistService: ProtagonistFaceService = ProtagonistFaceService()
    ) {
        self.candidateSelector = candidateSelector
        self.composer = composer
        self.exporter = exporter
        self.protagonistService = protagonistService
    }

    /// Старая точка входа с одним исключением — делегирует в перегрузку с историей тайм-кодов
    func generateThumbnail(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        concept: ThematicConcept,
        movieTitle: String,
        outputURL: URL,
        excludedTime: Double? = nil
    ) async throws -> (url: URL, frameTime: Double) {
        try await generateThumbnail(
            sourceAsset: sourceAsset,
            segments: segments,
            concept: concept,
            movieTitle: movieTitle,
            outputURL: outputURL,
            excludedTimes: [excludedTime].compactMap { $0 }
        )
    }

    /// Новая точка входа: кадр не должен быть ближе 3.0 с НИ К ОДНОМУ из использованных тайм-кодов
    func generateThumbnail(
        sourceAsset: AVURLAsset,
        segments: [TimeSegment],
        concept: ThematicConcept,
        movieTitle: String,
        outputURL: URL,
        excludedTimes: [Double]
    ) async throws -> (url: URL, frameTime: Double) {
        let renderSize = CGSize(width: 1920, height: 1080)

        // 0. Ленивый (кэшированный) принт лица главного героя; nil → поведение как раньше
        let protagonistPrint = await protagonistService.protagonistFeaturePrint(for: sourceAsset.url)
        if protagonistPrint != nil {
            Self.logger.debug("Принт лица главного героя построен — кадр выбирается по совпадению с героем")
        } else {
            Self.logger.debug("Принт главного героя не построен — скоринг без протагониста (прежнее поведение)")
        }

        // 1. Умный поиск лучшего драматического кадра через Vision и скоринг
        // (excludedTimes исключает кадры прошлых обложек — перегенерация реально меняет картинку)
        let bestCandidate = try await candidateSelector.selectBestCandidate(
            sourceAsset: sourceAsset,
            segments: segments,
            renderSize: renderSize,
            protagonistPrint: protagonistPrint,
            excludedTimes: excludedTimes
        )

        // 2. Кинематографическая компоновка кадра, градиентов и монументальной типографики
        let composedImage = try composer.composeThumbnail(
            candidate: bestCandidate,
            concept: concept,
            movieTitle: movieTitle,
            renderSize: renderSize
        )

        // 3. Экспорт в финальный JPEG 1920x1080 + возврат тайм-кода кадра
        let exportedURL = try exporter.export(image: composedImage, to: outputURL, quality: 0.94)
        return (url: exportedURL, frameTime: bestCandidate.time)
    }
}
