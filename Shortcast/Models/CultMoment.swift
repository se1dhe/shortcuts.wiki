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
    /// Слово-позиция момента от LLM: «начало», «первая треть», «середина», «финал»
    /// (для безмолвных моментов без цитат — единственная зацепка валидации)
    var positionHint: String?
    /// Оценка LLM позиции момента в фильме, 0–100 (0 = первый кадр, 100 = самый конец)
    var positionPercent: Double?
    /// Момент подтверждён ЯКОРЕМ ПО ПОЗИЦИИ, а не цитатой (безмолвная культовая сцена)
    var matchedByPosition: Bool

    init(
        quoteFragments: [String],
        rationale: String,
        thesisRelevance: String,
        matchedRange: TimeRange? = nil,
        matchScore: Double = 0.0,
        positionHint: String? = nil,
        positionPercent: Double? = nil,
        matchedByPosition: Bool = false
    ) {
        self.quoteFragments = quoteFragments
        self.rationale = rationale
        self.thesisRelevance = thesisRelevance
        self.matchedRange = matchedRange
        self.matchScore = matchScore
        self.positionHint = positionHint
        self.positionPercent = positionPercent
        self.matchedByPosition = matchedByPosition
    }

    enum CodingKeys: String, CodingKey {
        case quoteFragments, rationale, thesisRelevance, matchedRange, matchScore
        case positionHint, positionPercent, matchedByPosition
    }

    /// Новые позиционные поля декодируются снисходительно: старые JSON проектов
    /// (до появления безмолвных моментов) остаются читаемыми
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quoteFragments = try container.decode([String].self, forKey: .quoteFragments)
        rationale = try container.decode(String.self, forKey: .rationale)
        thesisRelevance = try container.decode(String.self, forKey: .thesisRelevance)
        matchedRange = try container.decodeIfPresent(TimeRange.self, forKey: .matchedRange)
        matchScore = try container.decodeIfPresent(Double.self, forKey: .matchScore) ?? 0.0
        positionHint = try container.decodeIfPresent(String.self, forKey: .positionHint)
        positionPercent = try container.decodeIfPresent(Double.self, forKey: .positionPercent)
        matchedByPosition = try container.decodeIfPresent(Bool.self, forKey: .matchedByPosition) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(quoteFragments, forKey: .quoteFragments)
        try container.encode(rationale, forKey: .rationale)
        try container.encode(thesisRelevance, forKey: .thesisRelevance)
        try container.encodeIfPresent(matchedRange, forKey: .matchedRange)
        try container.encode(matchScore, forKey: .matchScore)
        try container.encodeIfPresent(positionHint, forKey: .positionHint)
        try container.encodeIfPresent(positionPercent, forKey: .positionPercent)
        // false не пишем — JSON моментов старого формата остаётся прежним по форме
        if matchedByPosition {
            try container.encode(true, forKey: .matchedByPosition)
        }
    }
}
