import Foundation

/// Детерминированные признаки сбоя Whisper: сегмент подозрителен, если текст вырожден,
/// уверенность декодирования низкая, сегмент похож на тишину или это зацикленная
/// галлюцинация. Без LLM — только поля сегмента (чистая логика, легко тестируется).
enum TranscriptSuspicion {

    enum SuspicionFlag: Equatable, Sendable {
        case tooShort
        case lowConfidence
        case highNoSpeech
        case repetitionLoop
    }

    /// Сегменты из 0–1 слова — почти всегда мусор после чистки текста.
    private static let maxCleanWords = 1
    /// Whisper сам помечает avgLogprob < -1.0 как провал декодирования.
    private static let avgLogprobThreshold = -1.0
    /// noSpeechProb > 0.6 — вероятная «тишина», текст сегмента сомнителен.
    private static let noSpeechThreshold = 0.6
    /// Один и тот же токен 4+ раза подряд — классическая зацикленная галлюцинация STT.
    private static let repetitionRun = 4

    /// Текстовые признаки («вырожденная» и «зацикленная» строка) значат только для
    /// расшифровки: они описывают сбой декодера. У авторовых субтитров вероятностей нет
    /// вовсе, и без этого условия однословная реплика («Да.») считалась бы галлюцинацией —
    /// по замеру полной диалоговой дорожки 13.4% кью однословные, и все они настоящие.
    private static func hasDecoderEvidence(_ segment: TranscriptSegment) -> Bool {
        segment.avgLogprob != nil || segment.noSpeechProb != nil
    }

    static func flags(for segment: TranscriptSegment) -> [SuspicionFlag] {
        var flags: [SuspicionFlag] = []
        let evidence = hasDecoderEvidence(segment)
        if evidence, segment.text.split(whereSeparator: { $0.isWhitespace }).count <= Self.maxCleanWords {
            flags.append(.tooShort)
        }
        if let avgLogprob = segment.avgLogprob, avgLogprob < Self.avgLogprobThreshold {
            flags.append(.lowConfidence)
        }
        if let noSpeechProb = segment.noSpeechProb, noSpeechProb > Self.noSpeechThreshold {
            flags.append(.highNoSpeech)
        }
        if evidence, hasRepetitionLoop(segment.text) {
            flags.append(.repetitionLoop)
        }
        return flags
    }

    static func isSuspicious(_ segment: TranscriptSegment) -> Bool {
        !flags(for: segment).isEmpty
    }

    /// True, если какой-либо токен (по пробельному сплиту) повторяется подряд ≥ repetitionRun раз.
    private static func hasRepetitionLoop(_ text: String) -> Bool {
        var previous: String? = nil
        var run = 0
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let word = String(token)
            if word == previous {
                run += 1
            } else {
                previous = word
                run = 1
            }
            if run >= Self.repetitionRun { return true }
        }
        return false
    }
}
