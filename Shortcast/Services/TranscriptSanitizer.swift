import Foundation
import NaturalLanguage

/// Чистка транскрипта от чужеродного мусора: сегменты другого алфавита (галлюцинации
/// Whisper в безмолвном хвосте фильма, титры других языков), водяные знаки релизеров
/// и ошибочная метка языка от Whisper. Ничего не переписывает — порядок, тайминги и
/// тексты сегментов не меняются, только выбрасывание и перезапись `language`.
enum TranscriptSanitizer {

    /// Доминирующий алфавит транскрипта
    private enum Script {
        case cyrillic
        case latin

        /// Unicode-диапазоны букв алфавита (без знаков вроде × и ÷ — фильтр isAlphabetic)
        var scalarRanges: [ClosedRange<UInt32>] {
            switch self {
            case .cyrillic:
                return [0x0400...0x052F, 0x2DE0...0x2DFF]
            case .latin:
                return [0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x00FF, 0x0100...0x024F]
            }
        }
    }

    /// Универсальные эвристики титров-водяных знаков, не контент фильма.
    private static let watermarkPatterns: [String] = [
        "sous-titr",        // FR: sous-titrage / sous-titrée
        "subtitl",          // EN: subtitles / subtitled / subtitling
        "субтитр",          // RU: субтитры / субтитрами
        "transcrib",        // EN: transcribed by
        "перевод",          // RU: перевод / переводчик
        "переведено",
        "озвуч",            // RU: озвучка / озвучивание
        "синхронизация",    // RU: синхронизация перевода
        "synchronized",
        "tekstet",          // NO: «Tekstet av» (субтитры сделал)
        "timed by",
        "rip by",
        "encoded",
        "©",
        "youtube.com",
        "amara.org"
    ]

    /// Полная чистка с метриками для логирования: сколько сегментов выброшено
    /// и была ли исправлена метка языка
    static func sanitize(_ transcript: Transcript) -> (transcript: Transcript, dropped: Int, relabeledLanguage: Bool) {
        let segments = transcript.segments
        guard !segments.isEmpty else { return (transcript, 0, false) }

        // 1. Доминирующий алфавит: его буквы есть в ≥60% сегментов.
        // Смешанный двуязычный транскрипт без явного большинства не трогаем.
        guard let dominantScript = dominantScript(of: segments) else {
            return (transcript, 0, false)
        }

        // 2. Выбрасываем водяные знаки и сегменты чужого алфавита
        // (короткие междометия <2 слов оставляем — это живая речь)
        let kept = segments.filter { segment in
            if matchesWatermark(segment.text) { return false }
            if containsScript(segment.text, script: dominantScript) { return true }
            return wordCount(segment.text) < 2
        }
        let dropped = segments.count - kept.count

        // 3. Метка языка: Whisper ошибочно пишет "en" на кириллическом контенте —
        // перезаписываем доминирующим языком самого текста. Пустую метку сайдкара
        // не заполняем: контент-язык и так выводится на лету (Transcript.contentLanguage).
        var relabeled = false
        var language = transcript.language
        if let labeled = transcript.language {
            let sample = kept.isEmpty ? segments : kept
            if let detected = detectedLanguage(of: sample), !labelsAgree(labeled, detected) {
                language = detected
                relabeled = true
            }
        }

        if dropped == 0 && !relabeled { return (transcript, 0, false) }
        // Выброшено всё целиком — возвращаем оригинал, не калечим транскрипт
        guard !kept.isEmpty else { return (transcript, dropped, false) }
        return (Transcript(segments: kept, language: language), dropped, relabeled)
    }

    /// Удобная обёртка: только очищенный транскрипт
    static func sanitized(_ transcript: Transcript) -> Transcript {
        sanitize(transcript).transcript
    }

    // MARK: - Private

    private static func dominantScript(of segments: [TranscriptSegment]) -> Script? {
        let total = Double(segments.count)
        guard total > 0 else { return nil }
        let cyrillicCount = segments.filter { containsScript($0.text, script: .cyrillic) }.count
        if Double(cyrillicCount) / total >= 0.60 { return .cyrillic }
        let latinCount = segments.filter { containsScript($0.text, script: .latin) }.count
        if Double(latinCount) / total >= 0.60 { return .latin }
        return nil
    }

    private static func containsScript(_ text: String, script: Script) -> Bool {
        let ranges = script.scalarRanges
        return text.unicodeScalars.contains { scalar in
            scalar.properties.isAlphabetic && ranges.contains { $0.contains(scalar.value) }
        }
    }

    private static func matchesWatermark(_ text: String) -> Bool {
        let lower = text.lowercased()
        return watermarkPatterns.contains { lower.contains($0) }
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Доминирующий язык текста по NLLanguageRecognizer — как Transcript.contentLanguage
    private static func detectedLanguage(of segments: [TranscriptSegment]) -> String? {
        let text = segments.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }

    /// Сравнение BCP-47 меток по первому подкоду: "ru" согласуется с "ru-RU"
    private static func labelsAgree(_ a: String, _ b: String) -> Bool {
        let first = { (label: String) -> String in
            label.lowercased().split(separator: "-").first.map(String.init) ?? ""
        }
        let la = first(a), lb = first(b)
        return !la.isEmpty && la == lb
    }
}
