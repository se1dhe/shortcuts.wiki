import Foundation
import AVFoundation

/// Протокол сервиса для повторной нарезки шортса из исходного видеофильма (SOLID: ISP).
/// Позволяет расширять границы выбранной моделью сцены вперед и назад относительно хронометража фильма.
protocol SourceVideoRetrimmingProtocol: Sendable {
    func retrimFromMovie(
        clip: ShortClip,
        sourceMovieURL: URL,
        transcript: Transcript,
        newMovieStart: Double,
        newMovieEnd: Double
    ) async throws -> URL
}

/// Сервис нарезки сцены шортса из исходного видеофайла фильма (SOLID: SRP).
/// Отвечает за вырезание нового диапазона, пересчет координат кандидата в фильме,
/// математическое проецирование субтитров и обновление метаданных клипа.
final class SourceVideoRetrimmer: SourceVideoRetrimmingProtocol, Sendable {

    /// Минимальная длительность сцены при обрезке/продлении (зеркало логики эссе).
    static let minSceneDuration: Double = 3.0

    enum RetrimError: LocalizedError {
        case invalidRange(String)
        case sourceFileNotFound(URL)

        var errorDescription: String? {
            switch self {
            case .invalidRange(let msg): return "Некорректный интервал времени: \(msg)"
            case .sourceFileNotFound(let url): return "Исходный файл фильма не найден: \(url.path)"
            }
        }
    }

    /// Приводит диапазон [start ... end] к допустимым границам фильма:
    /// старт не раньше 0, конец не позже sourceDuration, длительность не меньше minSceneDuration.
    /// Сначала толкает конец вправо до start + minSceneDuration; если упёрся в конец фильма —
    /// отодвигает старт влево, сохраняя длительность minSceneDuration (но не раньше 0).
    static func clampedRange(start: Double, end: Double, sourceDuration: Double) -> (start: Double, end: Double) {
        // Защита от нулевой/отрицательной/бесконечной длительности исходника:
        // работаем в «открытом» окне end + minSceneDuration.
        let usableDuration = sourceDuration.isFinite && sourceDuration > 0 ? sourceDuration : end + minSceneDuration

        var clampedStart = max(0.0, min(start, usableDuration))
        var clampedEnd = min(max(end, clampedStart), usableDuration)

        if clampedEnd < clampedStart + minSceneDuration {
            clampedEnd = clampedStart + minSceneDuration
            if clampedEnd > usableDuration {
                clampedEnd = usableDuration
                clampedStart = max(0.0, clampedEnd - minSceneDuration)
            }
        }
        return (clampedStart, clampedEnd)
    }

    /// Выполняет повторную нарезку фрагмента из исходного фильма с новыми границами [newMovieStart ... newMovieEnd].
    /// Автоматически пересчитывает тайминги субтитров и слов, обновляет `clipJob` и сбрасывает относительный тримминг.
    @MainActor
    func retrimFromMovie(
        clip: ShortClip,
        sourceMovieURL: URL,
        transcript: Transcript,
        newMovieStart: Double,
        newMovieEnd: Double
    ) async throws -> URL {
        guard FileManager.default.fileExists(atPath: sourceMovieURL.path) else {
            throw RetrimError.sourceFileNotFound(sourceMovieURL)
        }
        guard newMovieStart >= 0 else {
            throw RetrimError.invalidRange("Начало сцены не может быть отрицательным (\(newMovieStart)с)")
        }
        guard newMovieEnd > newMovieStart + 1.0 else {
            throw RetrimError.invalidRange("Конец сцены должен быть как минимум на 1 секунду позже начала")
        }

        let asset = AVURLAsset(url: sourceMovieURL)
        let assetDuration = (try? await asset.load(.duration).seconds) ?? 7200.0
        let range = SourceVideoRetrimmer.clampedRange(
            start: newMovieStart,
            end: newMovieEnd,
            sourceDuration: assetDuration
        )
        let clampedStart = range.start
        let clampedEnd = range.end

        guard clampedEnd > clampedStart + 0.5 else {
            throw RetrimError.invalidRange("Диапазон [\(clampedStart) ... \(clampedEnd)] выходит за пределы фильма (\(Int(assetDuration))с)")
        }

        // 1. Вырезаем новый диапазон из исходного фильма
        let newURL = try await VideoTrimmer.trim(
            videoURL: sourceMovieURL,
            startSeconds: clampedStart,
            endSeconds: clampedEnd
        )

        let newDuration = max(clampedEnd - clampedStart, 0.1)

        // 2. Обновляем границы кандидата в таймлайне фильма
        clip.candidate.start = clampedStart
        clip.candidate.end = clampedEnd

        // 3. Математическое проецирование субтитров из транскрипта фильма на новое временное окно
        let matchingSegments = transcript.segments.filter { $0.end > clampedStart && $0.start < clampedEnd }
        let projectedSegments: [SubtitleSegment] = matchingSegments.map { seg in
            let sStart = max(0.0, seg.start - clampedStart)
            let sEnd = max(sStart, min(newDuration, seg.end - clampedStart))
            let words = seg.words.map { w in
                WordTimestamp(
                    word: w.word,
                    start: max(0.0, w.start - clampedStart),
                    end: max(0.0, min(newDuration, w.end - clampedStart))
                )
            }
            return SubtitleSegment(start: sStart, end: sEnd, text: seg.text.strippingHTMLTags, words: words)
        }
        clip.subtitleSegments = projectedSegments
        clip.transcriptSlice = transcript.slice(start: clampedStart, end: clampedEnd)

        // 4. Обновляем VideoJob клипа и сбрасываем локальный относительный трим
        clip.clipJob = VideoJob(
            url: newURL,
            durationSeconds: newDuration,
            sourceMetadata: clip.clipJob?.sourceMetadata,
            originalFileName: clip.clipJob?.originalFileName
        )
        clip.trimStartSeconds = 0.0
        clip.trimEndSeconds = 0.0

        return newURL
    }
}
