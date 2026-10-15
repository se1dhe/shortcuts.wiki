import AVFoundation
import CoreGraphics
import Vision

/// Sendable-обёртка над VNFeaturePrintObservation для Swift 6 strict concurrency
struct FaceFeaturePrint: @unchecked Sendable {
    let observation: VNFeaturePrintObservation
}

extension FaceFeaturePrint {
    /// Дистанция между принтами (меньше = более похожи); nil при ошибке вычисления
    func distance(to other: FaceFeaturePrint) -> Float? {
        var distance: Float = 0
        do {
            try observation.computeDistance(&distance, to: other.observation)
            return distance
        } catch {
            return nil
        }
    }
}

/// On-device кластеризация лиц фильма через Apple Vision: ищет лицо главного героя (SOLID: Single Responsibility).
/// Главный герой = персонаж с максимальным суммарным экранным присутствием (площадь лица x число кадров).
actor ProtagonistFaceService {

    /// Дистанция между принтами одного и того же человека (revision 1)
    static let samePersonDistanceThreshold: Float = 11.0

    private var printCache: [URL: FaceFeaturePrint] = [:]

    /// Имя главного героя: первый актёр в биллинге TMDB cast
    nonisolated static func protagonistName(from identity: MovieIdentity?) -> String? {
        identity?.characters.first
    }

    /// Вычисляет (с кэшем по URL ассета) принт лица главного героя; nil → фолбэк на старую логику выбора кадра
    func protagonistFeaturePrint(for url: URL) async -> FaceFeaturePrint? {
        if let cached = printCache[url] { return cached }
        guard let print = await Self.computeProtagonistPrint(for: url) else { return nil }
        printCache[url] = print
        return print
    }

    /// Кластеризация принтов лиц: возвращает «центроид» самого тяжёлого кластера
    nonisolated static func cluster(
        _ prints: [(print: FaceFeaturePrint, areaFraction: Double)]
    ) -> FaceFeaturePrint? {
        clusteredCentroid(prints.map { (item: $0.print, areaFraction: $0.areaFraction) }) { $0.distance(to: $1) }
    }

    /// Чистая кластеризация: union-find по порогу дистанции, вес кластера = Σ доли площади x (1 + бонус за число кадров)
    nonisolated static func clusteredCentroid<T>(
        _ items: [(item: T, areaFraction: Double)],
        threshold: Float = samePersonDistanceThreshold,
        distance: (T, T) -> Float?
    ) -> T? {
        guard items.count >= 2 else { return nil }

        var parent = Array(0..<items.count)
        func find(_ x: Int) -> Int {
            var root = x
            while parent[root] != root { root = parent[root] }
            var cur = x
            while parent[cur] != root { let next = parent[cur]; parent[cur] = root; cur = next }
            return root
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                if let d = distance(items[i].item, items[j].item), d < threshold {
                    union(i, j)
                }
            }
        }

        var clusters: [Int: [Int]] = [:]
        for i in 0..<items.count { clusters[find(i), default: []].append(i) }
        guard clusters.count >= 2 else { return nil }

        func weight(_ members: [Int]) -> Double {
            let areaSum = members.reduce(0.0) { $0 + items[$1].areaFraction }
            return areaSum * (1.0 + 0.25 * Double(members.count))
        }

        guard let bestCluster = clusters.values.max(by: { weight($0) < weight($1) }) else { return nil }

        // Центроид: принт с минимальной средней дистанцией внутри кластера
        var centroid: T? = nil
        var bestAverage = Double.greatestFiniteMagnitude
        for idx in bestCluster {
            var total = 0.0
            var count = 0
            for other in bestCluster where other != idx {
                if let d = distance(items[idx].item, items[other].item) {
                    total += Double(d)
                    count += 1
                }
            }
            let average = count > 0 ? total / Double(count) : 0.0
            if average < bestAverage {
                bestAverage = average
                centroid = items[idx].item
            }
        }
        return centroid
    }

    /// Кроп лица из кадра (boundingBox Vision нормирован, ось Y снизу вверх)
    nonisolated static func cropFace(from image: CGImage, box: CGRect, expansion: CGFloat = 1.4) -> CGImage? {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let w = box.width * imgW * expansion
        let h = box.height * imgH * expansion
        let rect = CGRect(
            x: box.midX * imgW - w / 2.0,
            y: (1.0 - box.midY) * imgH - h / 2.0,
            width: w,
            height: h
        )
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        .integral
        guard rect.width > 8, rect.height > 8 else { return nil }
        return image.cropping(to: rect)
    }

    /// Принт изображения через VNGenerateImageFeaturePrintRequest (revision 1)
    nonisolated static func featurePrint(for image: CGImage) -> FaceFeaturePrint? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision1
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        guard let observation = request.results?.first else { return nil }
        return FaceFeaturePrint(observation: observation)
    }

    // MARK: - Private

    /// Сэмплирует ~48 кадров ассета, собирает принты лиц и кластеризует их
    private nonisolated static func computeProtagonistPrint(for url: URL) async -> FaceFeaturePrint? {
        let asset = AVURLAsset(url: url)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 2.0 else { return nil }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1.0, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)

        let sampleCount = 48
        var observations: [(print: FaceFeaturePrint, areaFraction: Double)] = []

        for i in 0..<sampleCount {
            let fraction = (Double(i) + 0.5) / Double(sampleCount)
            let time = CMTime(seconds: min(duration - 0.1, max(0.1, duration * fraction)), preferredTimescale: 600)
            guard let (cgImage, _) = try? await generator.image(at: time) else { continue }

            let request = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([request])

            let faces = (request.results ?? [])
                .filter { $0.boundingBox.width * $0.boundingBox.height >= 0.01 }
                .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }

            // Для кластеризации достаточно двух крупнейших лиц кадра
            for face in faces.prefix(2) {
                guard let crop = cropFace(from: cgImage, box: face.boundingBox),
                      let print = featurePrint(for: crop) else { continue }
                observations.append((print, Double(face.boundingBox.width * face.boundingBox.height)))
            }
        }

        return cluster(observations)
    }
}
