import Foundation

/// Тип акта в 4-актной драматургической структуре длинного ролика
enum LongformActType: String, Codable, CaseIterable, Sendable {
    case hook = "Хук и Тезис"
    case downfall = "Падение и Испытание"
    case struggle = "Борьба и Упорство"
    case catharsis = "Катарсис и Прорыв"

    var targetDurationRatio: Double {
        switch self {
        case .hook: return 0.12       // ~90-95s при таргете 780с
        case .downfall: return 0.33   // ~250-260s
        case .struggle: return 0.35   // ~260-275s
        case .catharsis: return 0.20  // ~150-160s
        }
    }
}

/// Отдельный акт длинного видео
struct LongformAct: Codable, Identifiable, Equatable, Sendable {
    var id: String { "\(type.rawValue)_\(title)" }
    var type: LongformActType
    var title: String
    var dramaticBeat: String
    /// Подзаголовок акта от LLM-композиции (третья строка карточки перехода); nil у легаси арок
    var tagline: String? = nil
    var segments: [TimeSegment]

    var duration: Double {
        segments.reduce(0) { $0 + $1.duration }
    }

    /// Время начала первого сегмента акта в исходном видео
    var startTime: Double {
        segments.first?.start ?? 0.0
    }
}

/// 4-актная сквозная арка для длинного видео (хронометраж 480–900 сек / 8–15 мин)
struct LongformNarrativeArc: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var movieTitle: String
    var concept: ThematicConcept
    var acts: [LongformAct]
    var summary: String
    var mood: String
    /// Подтверждённые культовые моменты, влиявшие на отбор сцен (сохраняются для пересборок)
    var cultMoments: [CultMoment]
    /// Интро-реплика, подтверждённая поиском по транскрипту (дословная строка фильма).
    /// nil — на карточке показывается тезис эссе без кавычек, никогда выдуманная «цитата».
    /// Назначение поля — описание YouTube (`LongformMetadataGenerator`), где дословная
    /// реплика честна; экран уже показывает `introThesis` (переезд завершён, Batch 2 в дереве).
    var introQuote: String?
    /// Интро-тезис: центральная мысль эссе — короткая философская формулировка для экрана.
    /// Парафраз РАЗРЕШЁН (пользовательский вердикт), но строка обязана опираться на
    /// собранный монтаж и нести лексику темы: гейты в `EssayTextGroundingService.checkIntroThesis`,
    /// деградация без LLM — `fallbackIntroThesis` (тезис концепта, никогда не выдумка).
    var introThesis: String?
    /// Интервалы без осмысленной речи (безмолвный финал): субтитры внутри них не сжигаются.
    var wordlessSpans: [TimeSegment]
    /// Тексты актов собраны из реального монтажа: повторный перерендер их не переписывает
    /// и не затирает ручные правки пользователя.
    var textsGrounded: Bool

    var segments: [TimeSegment] {
        acts.flatMap(\.segments)
    }

    var totalDuration: Double {
        segments.reduce(0) { $0 + $1.duration }
    }

    enum CodingKeys: String, CodingKey {
        case id, movieTitle, concept, acts, summary, mood, cultMoments
        case introQuote, introThesis, wordlessSpans, textsGrounded
    }

    init(
        id: String = UUID().uuidString,
        movieTitle: String,
        concept: ThematicConcept,
        acts: [LongformAct],
        summary: String,
        mood: String = "dramatic",
        cultMoments: [CultMoment] = [],
        introQuote: String? = nil,
        introThesis: String? = nil,
        wordlessSpans: [TimeSegment] = [],
        textsGrounded: Bool = false
    ) {
        self.id = id
        self.movieTitle = movieTitle
        self.concept = concept
        self.acts = acts
        self.summary = summary
        self.mood = mood
        self.cultMoments = cultMoments
        self.introQuote = introQuote
        self.introThesis = introThesis
        self.wordlessSpans = wordlessSpans
        self.textsGrounded = textsGrounded
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        movieTitle = try container.decode(String.self, forKey: .movieTitle)
        concept = try container.decode(ThematicConcept.self, forKey: .concept)
        acts = try container.decode([LongformAct].self, forKey: .acts)
        summary = try container.decode(String.self, forKey: .summary)
        mood = try container.decode(String.self, forKey: .mood)
        cultMoments = try container.decodeIfPresent([CultMoment].self, forKey: .cultMoments) ?? []
        introQuote = try container.decodeIfPresent(String.self, forKey: .introQuote)
        // легаси-арки до появления тезиса читаются так же снисходительно, как до introQuote
        introThesis = try container.decodeIfPresent(String.self, forKey: .introThesis)
        wordlessSpans = try container.decodeIfPresent([TimeSegment].self, forKey: .wordlessSpans) ?? []
        textsGrounded = try container.decodeIfPresent(Bool.self, forKey: .textsGrounded) ?? false
    }
}
