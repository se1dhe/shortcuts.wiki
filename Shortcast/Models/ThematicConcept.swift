import Foundation

/// Откуда взялись `groundedQuotes` — различает проверку реплик модели и её замену
enum ThematicQuoteSource: String, Codable, Equatable, Hashable, Sendable {
    /// Подтверждения нет
    case notGrounded
    /// Реплики модели нашлись в транскрипте; храним дословный текст транскрипта
    case modelQuote
    /// Реплик от модели нет — подставлены реальные строки транскрипта по слову темы
    case themeWordRescue
}

/// Философский концепт / лейтмотив фильма для длинного видео (Shortcast Cinema Engine)
struct ThematicConcept: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { word }
    
    /// Одно центральное слово крупными буквами, например "Эго", "Терпение", "Гениальность", "Характер", "Жалость"
    var word: String
    
    /// Короткий смысловой слоган, отражающий суть конфликта
    var tagline: String
    
    /// Философская предпосылка / тезис ролика
    var philosophicalPremise: String
    
    /// Рекомендуемый вирусный заголовок для YouTube от 2-го лица ("Ты...", "Иногда, чтобы...")
    var suggestedTitle: String
    
    /// Акцентный цвет субтитров реплик ("#F5D020" золотой или "#E50914" красный)
    var accentColorHex: String

    /// Флаг главного выбора нейросети (100% фокус эссе). Ставится и когда не подтверждена
    /// ни одна тема: тогда голова держит первенство по порядку, а не по доказательствам
    var isPrimaryChoice: Bool

    /// Обоснование выбора от лица режиссера-ИИ на основе сценария
    var aiReasoning: String?

    /// Реплики-свидетели, которые модель предложила как доказательство темы (до проверки)
    var evidenceQuotes: [String]

    /// Дословные строки транскрипта, подтверждающие тему: для реплик модели — текст
    /// найденного интервала (а не формулировка модели), для тем без реплик от модели —
    /// строки, где нечёткий матчер нашёл слово темы
    var groundedQuotes: [String]

    /// Как получены `groundedQuotes`: замена вместо реплик модели не выдаётся за подтверждение
    var quoteSource: ThematicQuoteSource

    /// Тема подтверждена хотя бы одной реальной строкой транскрипта
    var quoteGrounded: Bool { !groundedQuotes.isEmpty }

    /// Реплики модели прошли проверку транскриптом (в отличие от заземления по слову темы)
    var modelQuotesVerified: Bool { quoteSource == .modelQuote }

    init(
        word: String,
        tagline: String,
        philosophicalPremise: String,
        suggestedTitle: String,
        accentColorHex: String = "#F5D020",
        isPrimaryChoice: Bool = false,
        aiReasoning: String? = nil,
        evidenceQuotes: [String] = [],
        groundedQuotes: [String] = [],
        quoteSource: ThematicQuoteSource? = nil
    ) {
        self.word = word
        self.tagline = tagline
        self.philosophicalPremise = philosophicalPremise
        self.suggestedTitle = suggestedTitle
        self.accentColorHex = accentColorHex
        self.isPrimaryChoice = isPrimaryChoice
        self.aiReasoning = aiReasoning
        self.evidenceQuotes = evidenceQuotes
        self.groundedQuotes = groundedQuotes
        self.quoteSource = quoteSource ?? (groundedQuotes.isEmpty ? .notGrounded : .modelQuote)
    }

    enum CodingKeys: String, CodingKey {
        case word, tagline, philosophicalPremise, suggestedTitle, accentColorHex
        case isPrimaryChoice, aiReasoning, evidenceQuotes, groundedQuotes, quoteSource
    }

    /// Новые поля декодируются снисходительно: сохранённые проекты до появления
    /// `evidenceQuotes`/`groundedQuotes` остаются читаемыми
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        word = try container.decode(String.self, forKey: .word)
        tagline = try container.decode(String.self, forKey: .tagline)
        philosophicalPremise = try container.decode(String.self, forKey: .philosophicalPremise)
        suggestedTitle = try container.decode(String.self, forKey: .suggestedTitle)
        accentColorHex = try container.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#F5D020"
        isPrimaryChoice = try container.decodeIfPresent(Bool.self, forKey: .isPrimaryChoice) ?? false
        aiReasoning = try container.decodeIfPresent(String.self, forKey: .aiReasoning)
        evidenceQuotes = try container.decodeIfPresent([String].self, forKey: .evidenceQuotes) ?? []
        groundedQuotes = try container.decodeIfPresent([String].self, forKey: .groundedQuotes) ?? []
        // сохранённые до разделения источников строки не имеют права называться
        // «проверенными репликами модели» — выводим их консервативно как замену
        if let source = try container.decodeIfPresent(ThematicQuoteSource.self, forKey: .quoteSource) {
            quoteSource = source
        } else {
            quoteSource = groundedQuotes.isEmpty ? .notGrounded : .themeWordRescue
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(word, forKey: .word)
        try container.encode(tagline, forKey: .tagline)
        try container.encode(philosophicalPremise, forKey: .philosophicalPremise)
        try container.encode(suggestedTitle, forKey: .suggestedTitle)
        try container.encode(accentColorHex, forKey: .accentColorHex)
        try container.encode(isPrimaryChoice, forKey: .isPrimaryChoice)
        try container.encodeIfPresent(aiReasoning, forKey: .aiReasoning)
        // Пустые поля не пишем — JSON незаземлённых концептов остаётся прежним по форме
        if !evidenceQuotes.isEmpty {
            try container.encode(evidenceQuotes, forKey: .evidenceQuotes)
        }
        if !groundedQuotes.isEmpty {
            try container.encode(groundedQuotes, forKey: .groundedQuotes)
            try container.encode(quoteSource, forKey: .quoteSource)
        }
    }
}

/// Результат глубокого анализа сценария и драматургии фильма моделью Director (SOLID: Single Responsibility)
struct ThematicAnalysisResult: Codable, Sendable, Equatable {
    /// ОДНА главная тема, выбранная моделью как смысловое ядро фильма
    var primaryConcept: ThematicConcept

    /// Драматургический и психологический разбор сценария: почему модель выбрала именно эту тему
    var aiReasoning: String

    /// Альтернативные философские грани и темы, выявленные в диалогах
    var alternativeConcepts: [ThematicConcept]

    /// Все концепты в едином списке, где главный выбор всегда идет первым
    var allConcepts: [ThematicConcept] {
        var list = [primaryConcept]
        for alt in alternativeConcepts where alt.word.caseInsensitiveCompare(primaryConcept.word) != .orderedSame {
            list.append(alt)
        }
        return list
    }

    init(
        primaryConcept: ThematicConcept,
        aiReasoning: String,
        alternativeConcepts: [ThematicConcept] = []
    ) {
        var primary = primaryConcept
        // главный всегда помечен, иначе редактор теряет выбор; незаземлённая голова
        // обязана называть себя неподтверждённой в aiReasoning, а не молчать
        primary.isPrimaryChoice = true
        if primary.aiReasoning == nil {
            primary.aiReasoning = aiReasoning
        }
        self.primaryConcept = primary
        self.aiReasoning = aiReasoning
        self.alternativeConcepts = alternativeConcepts
    }
}
