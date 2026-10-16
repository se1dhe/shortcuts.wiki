import Foundation

/// Кодировка временного диапазона культового момента (Codable-замена ClosedRange<Double>)
struct TimeRange: Codable, Equatable, Sendable {
    var start: Double
    var end: Double

    init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    var range: ClosedRange<Double> { start ... end }

    init(_ range: ClosedRange<Double>) {
        self.start = range.lowerBound
        self.end = range.upperBound
    }
}

/// Культовый/узнаваемый момент фильма, предложенный локальной LLM под выбранную тему эссе
/// и подтверждённый нечётким поиском по реальной транскрипции Whisper.
struct CultMoment: Codable, Equatable, Sendable {
    /// Варианты фрагментов цитаты (2-6 слов), как фраза могла прозвучать в русском дубляже;
    /// варианты нужны из-за ошибок распознавания Whisper
    var quoteFragments: [String]
    /// Почему момент культовый/виральный
    var rationale: String
    /// Как именно момент усиливает выбранную тему эссе
    var thesisRelevance: String
    /// Диапазон найденной цитаты в транскрипте (заполняется валидацией; nil у непроверенных)
    var matchedRange: TimeRange?
    /// Оценка лучшего нечёткого совпадения (шкала TranscriptMomentSearchService)
    var matchScore: Double

    init(
        quoteFragments: [String],
        rationale: String,
        thesisRelevance: String,
        matchedRange: TimeRange? = nil,
        matchScore: Double = 0.0
    ) {
        self.quoteFragments = quoteFragments
        self.rationale = rationale
        self.thesisRelevance = thesisRelevance
        self.matchedRange = matchedRange
        self.matchScore = matchScore
    }
}
