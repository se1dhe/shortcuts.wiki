import Foundation
import MLXLMCommon
import OSLog

/// Тексты эссе (названия/биты/подзаголовки актов + интро-реплика) рождаются ПОСЛЕ монтажа:
/// один LLM-вызов по материалам уже отобранных сцен готовой арки, интро-строка обязательно
/// проверяется поиском по транскрипту. При любом сбое деградация остаётся заземлённой
/// (дословная строка транскрипта или тезис эссе без кавычек), никаких per-film таблиц.
/// Промпт-билдеры, парсер, верификатор и санитайзер — чистые статики (тестируются без LLM).
struct EssayTextGroundingService: Sendable {

    /// Общий бюджет стадии: 3 попытки внутри обязаны уложиться (TaskGroup-гонка).
    static let requestTimeoutSeconds: TimeInterval = 120
    /// Дальше первой попытки бюджет стадии уже почти выбран — повтор не запускаем
    static let earlyOutBudgetShare = 0.6
    static let actMaterialCapChars = 900
    static let maxIntroQuoteChars = 160
    static let maxIntroQuoteWords = 12
    /// Нижний порог интро-реплики: держит гейт `checkIntroQuote` и его же текст notice
    /// в одном месте — раньше «2» жил в обоих и мог разъехаться
    static let minIntroQuoteWords = 2
    static let maxBeatChars = 120
    static let fallbackScanSegments = 2
    static let fallbackMinQuoteWords = 3
    static let fallbackMaxQuoteChars = 90
    /// Служебные пометки материалов акта: они описывают монтаж, а не реплики,
    /// и не дают биту пройти гейт «бит взят из сцен акта»
    static let wordlessMarker = "(кадры без диалогов)"
    static let noLinesMarker = "(реплик нет)"
    /// Гейт бита: одно общее слово с 900-символьным материалом открывало дверь выдуманной прозе
    static let beatMinSharedWords = 2
    static let beatMinSharedShare = 0.30
    /// Детерминированный список русских служебных слов, исключаемых из гейта: без него
    /// `это / как / все / был / нет` из любого транскрипта считались бы подтверждением бита.
    /// Словоизменение покрыт ДОСЛОВНО (плюс безопасные кластеры в `serviceStems`): после того
    /// как гейт стал сверять слова по стеблу, исключение по одной форме переставало закрывать
    /// падежи («которого»/«которым»), и невыписанные местоимения стемились ДРУГ С ДРУГОМ,
    /// набирая порог на пустом месте.
    static let serviceWords: Set<String> = [
        "это", "этот", "эта", "эти", "этого", "этой", "этому", "этим", "этих", "этом",
        "тот", "те", "того", "той", "тем", "тех", "том", "такой", "такая", "такие", "такое",
        "как", "что", "чем", "кем", "кого", "кому", "кто", "чей", "чья", "чье", "чьи",
        "какой", "какая", "какие", "какое", "какого", "каком", "каким",
        "он", "она", "оно", "они", "его", "её", "ее", "им", "их", "нам", "нас",
        "вас", "вы", "мы", "ты", "тебя", "тобой", "меня", "мной", "мне", "тебе", "себе", "себя",
        "наш", "наша", "наши", "наше", "ваш", "ваша", "ваши", "ваше", "мой", "моя", "мои", "моё",
        // Стебли «твой»/«весь» после морфологического допуска совпадали бы с любой формой
        // («твоему», «всем»); без них выдуманный бит набирал бы порог на местоимениях.
        "твой", "твоя", "твои", "твоё", "твое", "твоей", "твоему", "твоего", "твоем", "твоею",
        "весь", "вся", "всю", "всею", "всему", "всея",
        "свой", "своя", "свои", "своё", "сам", "сама", "сами", "само",
        "бы", "был", "была", "было", "были", "буду", "будешь", "будет", "будем", "будете", "будут",
        "есть", "быть", "нет", "да", "ни", "не", "но", "или", "же", "ли", "ну", "ведь",
        "будто", "словно", "все", "всё", "всего", "всем", "всех", "очень", "уже", "ещё", "еще",
        "только", "лишь", "просто", "вот", "вон", "там", "тут", "здесь", "где", "куда", "откуда",
        "когда", "почему", "потому", "если", "хотя", "после", "перед", "ради", "каждый",
        // Неполные парадигмы местоимений считались значимыми словами и, стемясь ДРУГ С ДРУГОМ,
        // набирали порог: бит «Который других самых» против материала с теми же формами давал
        // 2 совпадения из 3 (≥ beatMinSharedWords и ≥ beatMinSharedShare) при нулевом содержании.
        // Здесь по форме на каждое словоизменение; безопасные кластеры вынесены в `serviceStems`.
        "который", "которых",
        "другой", "другая", "другие", "других", "другими", "другое", "другую",
        "даже", "чего", "него", "неё", "нее", "ней", "ним",
        "любой", "любая", "любые", "любого", "любое", "любом", "любому", "любым", "любыми", "любых", "любую",
        "самый", "самая", "саму", "самого", "самой", "самых", "самое", "самим",
        "всякий", "всякая", "всякого", "всякую",
        "каждого", "каждая", "каждую"
    ]

    /// Безопасные кластеры служебных словоформ, опознаваемые по первым четырём буквам.
    /// В `serviceWords` их невозможно перечислить падежами (слишком много), а стеблевой допуск
    /// гейта обязан симметрично исключать целые семейства. Сюда входят только начала, под
    /// которые не подпадает ни одно содержательное слово: «любы»/«друг»/«само»/«нико» исключены
    /// сознательно — они съедали «любовь», «друг», «самолёт», «Николай».
    static let serviceStems: Set<String> = [
        "кото", "кажд", "всяк", "тако", "таки", "како", "каки", "самы",
        "никт", "ничт", "ниче"
    ]

    private static let logger = Logger(subsystem: "app.shortcast", category: "EssayTexts")
    private static let maxAttempts = 3
    private static let invalidJSONRetrySuffix =
        "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-объектом без markdown, без пояснений и без текста до или после объекта."

    /// Тексты одного акта после механической санитизации
    struct EssayActTexts: Sendable, Equatable {
        let title: String
        let beat: String
        let tagline: String?
    }

    /// Кандидат фолбэк-скана (ranking-коробка: без force-unwrap в цикле)
    private struct Candidate {
        let text: String
        let range: ClosedRange<Double>
        /// Лексемы темы, прозвучавшие в реплике — первичный признак
        let score: Int
        /// Значимые слова реплики — содержательность, вторичный признак
        let weight: Int
        let start: Double

        /// Лексемы темы → содержательность → хронология. Хронология осталась последним
        /// признаком намеренно, но одной ей трёхсловесная выбросышка («Ну всё, готово.»),
        /// не набравшая ни одной лексемы темы, обгоняла на карточке тезисный монолог акта.
        func preferred(than other: Candidate) -> Bool {
            if score != other.score { return score > other.score }
            if weight != other.weight { return weight > other.weight }
            return start < other.start
        }
    }

    /// Итог LLM-части стадии: тексты (могут не собраться) + обрывал ли поток таймаут гонки
    /// + сколько символов дошло + выбрал ли бюджет стадии попыток.
    /// Одна notice на деградацию — в `apply`, а не здесь.
    private struct Generation: Sendable {
        let texts: ParsedEssayTexts?
        let cut: Bool
        let chars: Int
        let spentBudget: Bool
    }

    /// Разобранный ответ: 4 дескриптора + подзаголовки + интро-кандидат
    struct ParsedEssayTexts: Sendable {
        let acts: [LongformActDescriptor]
        let taglines: [String?]
        let introQuote: String?
    }

    // MARK: - Ручные правки арки

    /// Ручная правка актов меняет ТОЛЬКО `acts`. `introQuote`/`wordlessSpans`/`textsGrounded`
    /// обязаны пережить её: со сброшенным флагом следующий рендер идёт в `apply` с `llm = nil`
    /// и затирает заголовок/бит пользователя честными текстами монтажа.
    static func applyingManualActEdits(_ acts: [LongformAct], to arc: LongformNarrativeArc) -> LongformNarrativeArc {
        var edited = arc
        edited.acts = acts
        // Пользователь мог вырезать клип внутри безмолвного финала: окно глушения субтитров
        // обязано остаться только там, где кадры действительно смонтированы
        edited.wordlessSpans = clippedWordlessSpans(arc.wordlessSpans, to: acts.flatMap(\.segments))
        return edited
    }

    /// Безмолвные интервалы, пересечённые с фактическим монтажом: всё вне отобранных сцен
    /// не показывается, и глушить там нечего
    static func clippedWordlessSpans(_ spans: [TimeSegment], to segments: [TimeSegment]) -> [TimeSegment] {
        var result: [TimeSegment] = []
        for span in spans {
            for segment in segments {
                let lower = max(span.start, segment.start)
                let upper = min(span.end, segment.end)
                if upper > lower { result.append(TimeSegment(start: lower, end: upper)) }
            }
        }
        return result
    }

    // MARK: - Материалы готового монтажа (статики)

    /// Реальные реплики сцен, вошедших в акт, в порядке монтажа; безмолвные интервалы
    /// помечаются явно — LLM не должна изобретать там диалоги. Заголовок блока несёт номер
    /// акта: модель видит порядок актов даже когда блоки склеились, а санитайзер сверяет бит
    /// именно с материалом этого акта.
    static func actMaterialBlock(actIndex: Int, act: LongformAct, transcript: Transcript,
                                 wordlessSpans: [TimeSegment],
                                 cap: Int = EssayTextGroundingService.actMaterialCapChars) -> String {
        var parts: [String] = []
        for segment in act.segments {
            let audible = audibleRanges(of: segment, wordlessSpans: wordlessSpans)
            guard !audible.isEmpty else {
                parts.append(wordlessMarker)
                continue
            }
            let line = audible
                .map { transcript.slice(start: $0.lowerBound, end: $0.upperBound).trimmed }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !line.isEmpty { parts.append(line) }
        }
        let body = parts.joined(separator: " / ")
        let header = actMaterialHeader(actIndex: actIndex, act: act)
        return String("\(header)\n\(body.isEmpty ? noLinesMarker : body)".prefix(cap))
    }

    /// Из сегмента вырезается только пересечение с безмолвным интервалом: анкор, задевший
    /// хвост длинной реплики, не имеет права выбрасывать её строки из материала акта.
    static func audibleRanges(of segment: TimeSegment, wordlessSpans: [TimeSegment]) -> [ClosedRange<Double>] {
        let muted = wordlessSpans
            .filter { $0.end > segment.start && $0.start < segment.end }
            .map { max($0.start, segment.start) ... min($0.end, segment.end) }
            .sorted { $0.lowerBound < $1.lowerBound }
        var result: [ClosedRange<Double>] = []
        var cursor = segment.start
        for span in muted {
            if span.lowerBound > cursor { result.append(cursor ... span.lowerBound) }
            cursor = max(cursor, span.upperBound)
        }
        if segment.end > cursor { result.append(cursor ... segment.end) }
        return result
    }

    /// Материалы по актам: они уходят и в промпт, и в гейт «бит описывает сцены акта»
    static func actMaterials(acts: [LongformAct], transcript: Transcript,
                             wordlessSpans: [TimeSegment]) -> [String] {
        acts.enumerated().map { index, act in
            actMaterialBlock(actIndex: index, act: act, transcript: transcript,
                             wordlessSpans: wordlessSpans)
        }
    }

    private static func actMaterialHeader(actIndex: Int, act: LongformAct) -> String {
        let romanNumerals = ["I", "II", "III", "IV"]
        let roman = actIndex < romanNumerals.count ? romanNumerals[actIndex] : "\(actIndex + 1)"
        return "АКТ \(roman) (\(act.type.rawValue)):"
    }

    // MARK: - Промпт (статик)

    static func essayTextsSystemPrompt(movieTitle: String, concept: ThematicConcept,
                                       actsMaterial: String) -> String {
        """
        Ты — драматург Shortcast Cinema. Ниже — ГОТОВЫЙ МОНТАЖ эссе «\(concept.word)» по фильму \
        «\(movieTitle)»: реальные реплики тех сцен, которые вошли в каждый акт, в порядке монтажа.
        Слоган темы: \(concept.tagline)
        Философский тезис: \(concept.philosophicalPremise)

        МАТЕРИАЛЫ АКТОВ (единственный источник правды):
        \(actsMaterial)

        ТРЕБОВАНИЯ:
        - title: 2-5 слов, без слова «Акт» и без кавычек; обязан следовать из реплик этого акта.
        - dramaticBeat: до 120 символов, о том, что РЕАЛЬНО происходит в отобранных сценах акта.
        - tagline: до 60 символов; ЗАПРЕЩЕНО повторять слоган темы или подзаголовок другого акта.
        - introQuote: ОДНА реплика 2-12 слов дословно из материалов Акта I (строка интро-карточки).
        - ЗАПРЕЩЕНО выдумывать имена, события и реплики, которых нет в материалах актов.
        - Типы актов строго в заданном порядке: hook, downfall, struggle, catharsis.

        ФОРМАТ — СТРОГО валидный JSON без markdown:
        {"acts":[{"type":"hook","title":"...","dramaticBeat":"...","tagline":"..."},{"type":"downfall","title":"...","dramaticBeat":"...","tagline":"..."},{"type":"struggle","title":"...","dramaticBeat":"...","tagline":"..."},{"type":"catharsis","title":"...","dramaticBeat":"...","tagline":"..."}],"introQuote":"..."}
        """
    }

    static func essayTextsUserPrompt() -> String {
        """
        Собери тексты 4 актов и интро-реплику по материалам готового монтажа. \
        Верни СТРОГО валидный JSON-объект с полями "acts" и "introQuote".
        """
    }

    // MARK: - Парсер (статик)

    /// Пословную типизацию 4 актов отдаёт LongformActNamingService.parseActDescriptors
    /// (порядок типов, непустые titles, nil при любом нарушении) — второй копии парсера нет;
    /// отсюда дочитываются только дополнительные поля "tagline" и "introQuote".
    static func parseEssayTexts(from jsonText: String) -> ParsedEssayTexts? {
        let clean = cleanedJSONText(jsonText)
        guard let acts = actDescriptors(from: clean) else { return nil }

        struct RawEssayAct: Decodable { let tagline: String? }
        struct RawEssay: Decodable {
            let acts: [RawEssayAct]?
            let introQuote: String?
        }

        var extra: RawEssay?
        if let startObj = clean.range(of: "{"),
           let endObj = clean.range(of: "}", options: .backwards),
           startObj.lowerBound <= endObj.lowerBound,
           let data = String(clean[startObj.lowerBound..<endObj.upperBound]).data(using: .utf8) {
            extra = try? JSONDecoder().decode(RawEssay.self, from: data)
        }
        if extra == nil,
           let startArr = clean.range(of: "["),
           let endArr = clean.range(of: "]", options: .backwards),
           startArr.lowerBound <= endArr.lowerBound,
           let data = String(clean[startArr.lowerBound..<endArr.upperBound]).data(using: .utf8),
           let rawActs = try? JSONDecoder().decode([RawEssayAct].self, from: data) {
            extra = RawEssay(acts: rawActs, introQuote: nil)
        }

        let rawTaglines = extra?.acts ?? []
        let taglines: [String?] = (0..<acts.count).map { index in
            guard index < rawTaglines.count, let raw = rawTaglines[index].tagline?.trimmed,
                  !raw.isEmpty else { return nil }
            return raw
        }
        let introQuote = extra?.introQuote?.trimmed
        return ParsedEssayTexts(acts: acts, taglines: taglines,
                                introQuote: (introQuote?.isEmpty == false) ? introQuote : nil)
    }

    /// Обрыв потока посреди JSON на таймауте стадии — замеренный случай (как в культ-стадии):
    /// 4 акта терялись из-за хвоста одного объекта, хотя префикс уже валиден. Спасаем тем же
    /// механизмом `balancedArrayPrefix`, прежде чем объявлять ответ неразобранным.
    private static func actDescriptors(from clean: String) -> [LongformActDescriptor]? {
        if let acts = LongformActNamingService.parseActDescriptors(from: clean) { return acts }
        guard let salvaged = CultMomentProposalService.balancedArrayPrefix(from: clean) else { return nil }
        return LongformActNamingService.parseActDescriptors(from: salvaged)
    }

    private static func cleanedJSONText(_ text: String) -> String {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            clean = lines
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return clean
    }

    // MARK: - Верификация интро-строки (статики)

    /// Та же механика, что отбраковывает выдуманные культ-моменты: нечёткий поиск реплики
    /// по транскрипту с порогом momentMatchThreshold и пересечение найденного диапазона
    /// с сегментами эссе. Возвращает ДОСЛОВНУЮ строку транскрипта, а не текст LLM.
    static func verifyIntroQuote(_ quote: String, transcript: Transcript, essaySegments: [TimeSegment])
        -> (text: String, range: ClosedRange<Double>)? {
        guard let verified = verifiedIntroQuote(quote, transcript: transcript,
                                                essaySegments: essaySegments) else { return nil }
        return (verified.text, verified.range)
    }

    /// Публичная верификация + флаг обрезки: `apply` печатает ровно одну notice на укорочение
    /// и ровно одну — на причину браковки кандидата LLM, а не по строке на каждого перебранного
    /// кандидата (цикл дословных реплик темы остаётся без отдельных notice).
    static func verifiedIntroQuote(_ quote: String, transcript: Transcript, essaySegments: [TimeSegment])
        -> (text: String, range: ClosedRange<Double>, truncated: Bool)? {
        if case .verified(let text, let range, let truncated) = checkIntroQuote(
            quote, transcript: transcript, essaySegments: essaySegments) {
            return (text, range, truncated)
        }
        return nil
    }

    /// Причина, по которой интро-кандидат НЕ прошёл верификацию (для одной notice деградации).
    /// Порядок case'ов = порядок гейтов в `checkIntroQuote`; подтверждённый кандидат — `nil`.
    enum IntroRejection: Sendable, Equatable {
        case tooShort(words: Int)
        case tooLong(words: Int)
        case notLocated(words: Int)
        case weakMatch(words: Int, score: Double)
        case outsideMontage(words: Int, score: Double, located: ClosedRange<Double>, montageSegments: Int)
        case emptySlice(words: Int, score: Double, range: ClosedRange<Double>)
    }

    /// Диагностика отказа той же проверки, что делает `verifiedIntroQuote`: чистая, без LLM,
    /// второй копии гейтов нет. Нужна потому, что молчаливая браковка кандидата выглядела
    /// в логе как здоровая работа — «кандидат 72 симв.» и «скан Акта I — 15 симв.» шли подряд.
    static func introRejection(_ quote: String, transcript: Transcript, essaySegments: [TimeSegment])
        -> IntroRejection? {
        if case .rejected(let rejection) = checkIntroQuote(
            quote, transcript: transcript, essaySegments: essaySegments) {
            return rejection
        }
        return nil
    }

    /// Одна notice с причиной браковки: длины кандидата, оценка нечёткого поиска и порог —
    /// то, чего не хватало, чтобы отличить «модель сфантазировала» от «поиск не дотянул».
    static func introRejectionNotice(candidate: String, rejection: IntroRejection) -> String {
        let threshold = Int(TranscriptMomentSearchService.momentMatchThreshold)
        let detail: String
        switch rejection {
        case .tooShort(let words):
            detail = "слов \(words) — нужно минимум \(minIntroQuoteWords)"
        case .tooLong(let words):
            detail = "слов \(words) — сверх каппы \(maxIntroQuoteWords)"
        case .notLocated(let words):
            detail = "слов \(words) — нечёткий поиск не нашёл в транскрипте ни одного окна (порог \(threshold))"
        case .weakMatch(let words, let score):
            detail = "слов \(words) — лучшая оценка поиска \(Self.scoreText(score)) ниже порога \(threshold)"
        case .outsideMontage(let words, let score, let located, let montageSegments):
            detail = "слов \(words) — оценка поиска \(Self.scoreText(score)), найденный диапазон "
            + "\(Self.rangeText(located)) не пересекает монтаж из \(montageSegments) сегм."
        case .emptySlice(let words, let score, let range):
            detail = "слов \(words) — оценка поиска \(Self.scoreText(score)), диапазон "
            + "\(Self.rangeText(range)) после обрезки по монтажу пуст"
        }
        return "интро-кандидат LLM отвергнут: \(candidate.count) симв., \(detail)"
    }

    /// Оценка поиска с одним знаком после точки: «39.5 ниже порога 40» — это причина,
    /// а «40 ниже порога 40» (%.0f округляет 39.5 вверх) выглядит как внутренний дефект
    private static func scoreText(_ score: Double) -> String {
        String(format: "%.1f", score)
    }

    private static func rangeText(_ range: ClosedRange<Double>) -> String {
        String(format: "%.1f-%.1f", range.lowerBound, range.upperBound)
    }

    /// Единственная последовательность гейтов верификации интро-строки: решение для
    /// `verifiedIntroQuote` и причина отказа для notice берутся отсюда.
    private static func checkIntroQuote(_ quote: String, transcript: Transcript, essaySegments: [TimeSegment])
        -> IntroCheckResult {
        let clean = quote.trimmingCharacters(in: CharacterSet(charactersIn: "«»\"\" ' "))
        let words = clean.split(whereSeparator: { $0.isWhitespace }).count
        guard !clean.isEmpty, words >= minIntroQuoteWords else { return .rejected(.tooShort(words: words)) }
        guard words <= maxIntroQuoteWords else { return .rejected(.tooLong(words: words)) }

        guard let located = TranscriptMomentSearchService().locateQuote(clean, in: transcript) else {
            return .rejected(.notLocated(words: words))
        }
        guard located.1 >= TranscriptMomentSearchService.momentMatchThreshold else {
            return .rejected(.weakMatch(words: words, score: located.1))
        }
        guard let clipped = montageClippedRange(located.0, essaySegments: essaySegments) else {
            return .rejected(.outsideMontage(words: words, score: located.1, located: located.0,
                                             montageSegments: essaySegments.count))
        }

        let found = transcript.slice(start: clipped.range.lowerBound,
                                     end: clipped.range.upperBound).trimmed
        guard !found.isEmpty else {
            return .rejected(.emptySlice(words: words, score: located.1, range: clipped.range))
        }
        let capped = capIntroQuote(found)
        return .verified(text: capped.text, range: clipped.range,
                         truncated: clipped.shrunk || capped.truncated)
    }

    private enum IntroCheckResult {
        case verified(text: String, range: ClosedRange<Double>, truncated: Bool)
        case rejected(IntroRejection)
    }

    /// Кластер нечёткого поиска шире самой реплики: берём только его часть, попавшую
    /// в монтаж (соседняя реплика из разрыва между сценами зрителем не слышна).
    static func montageClippedRange(_ range: ClosedRange<Double>, essaySegments: [TimeSegment])
        -> (range: ClosedRange<Double>, shrunk: Bool)? {
        var best: ClosedRange<Double>?
        var bestOverlap = 0.0
        for segment in essaySegments {
            guard segment.end > range.lowerBound && segment.start < range.upperBound else { continue }
            let lower = max(segment.start, range.lowerBound)
            let upper = min(segment.end, range.upperBound)
            guard upper > lower, upper - lower > bestOverlap else { continue }
            bestOverlap = upper - lower
            best = lower...upper
        }
        guard let best else { return nil }
        return (best, best != range)
    }

    /// Капп по символам режется по границе слова — остаётся дословное начало строки транскрипта
    static func capIntroQuote(_ text: String) -> (text: String, truncated: Bool) {
        capToWordBoundary(text, limit: maxIntroQuoteChars)
    }

    private static func capToWordBoundary(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let head = String(text.prefix(limit))
        guard let lastSpace = head.lastIndex(where: { $0.isWhitespace }) else { return (head, true) }
        let capped = String(head[head.startIndex...lastSpace]).trimmed
        return (capped.isEmpty ? head : capped, true)
    }

    /// Детерминированный скан первых сегментов Акта I: дословная реплика транскрипта,
    /// значит деградация интро тоже заземлена. Ранжирование: лексемы темы, затем число
    /// значимых слов (содержательность), затем хронология — пороги отбора не тронуты.
    /// Окном служит НЕ разброс первых сегментов, а сами интервалы монтажа: реплика из
    /// разрыва между отобранными сценами звучать не будет, а на карточке стала бы «цитатой».
    static func fallbackIntroQuote(actSegments: [TimeSegment], transcript: Transcript,
                                   concept: ThematicConcept, wordlessSpans: [TimeSegment] = [])
        -> (text: String, range: ClosedRange<Double>)? {
        let scanWindows = actSegments.prefix(fallbackScanSegments).compactMap { segment -> ClosedRange<Double>? in
            guard segment.end > segment.start else { return nil }
            // безмолвный интервал: «реплика» там — Whisper-мусор, которого зритель не слышит
            guard !wordlessSpans.contains(where: { $0.end > segment.start && $0.start < segment.end }) else { return nil }
            return segment.start...segment.end
        }
        guard !scanWindows.isEmpty else { return nil }

        let keywords = LongformNarrativeDirector.extractThematicKeywords(for: concept)
        var best: Candidate?
        for segment in transcript.segments {
            // только реплики, пересекающие отобранные сцены: сначала окно, где реплика целиком
            guard let window = scanWindows.first(where: { $0.lowerBound <= segment.start && $0.upperBound >= segment.end })
                    ?? scanWindows.first(where: { $0.upperBound > segment.start && $0.lowerBound < segment.end }) else {
                continue
            }
            let words = segment.text.split(whereSeparator: { $0.isWhitespace })
            guard words.count >= fallbackMinQuoteWords, segment.text.count <= fallbackMaxQuoteChars else { continue }
            guard !TranscriptSuspicion.isSuspicious(segment) else { continue }
            let isComplete = ThoughtCompletionScorer
                .evaluateConcludingPhrase(segment.text, isFinaleAct: false)
                .isCompleteThought
            guard isComplete else { continue }
            let lower = segment.text.lowercased()
            let score = keywords.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
            let heard = max(window.lowerBound, segment.start)...min(window.upperBound, segment.end)
            let candidate = Candidate(text: segment.text, range: heard, score: score,
                                      weight: contentWords(segment.text).count, start: segment.start)
            // лексемы темы важнее всего остального, при равном счёте — более содержательная
            // реплика, и только при равенстве обеих — более ранняя (детерминировано)
            if let current = best, !candidate.preferred(than: current) { continue }
            best = candidate
        }
        return best.map { (text: $0.text, range: $0.range) }
    }

    // MARK: - Санитизация текстов (статик)

    /// title 2-5 слов без «Акт» и кавычек (иначе — actType.rawValue), beat ≤ 120 и подтверждён
    /// материалом этого акта (иначе — честный бит монтажа), tagline — целиком через общий
    /// EssayActCompositionService.sanitizeTagline (≤60 и не копия слогана/другого акта).
    static func sanitizeActTexts(descriptors: [LongformActDescriptor], taglines: [String?],
                                 concept: ThematicConcept, existingBeats: [String],
                                 actMaterials: [String] = [], honestBeats: [String] = []) -> [EssayActTexts] {
        var takenTaglines: Set<String> = []
        var result: [EssayActTexts] = []

        for (index, descriptor) in descriptors.enumerated() {
            let title = sanitizeTitle(descriptor.title, fallback: descriptor.type.rawValue)

            var beat = descriptor.beat.trimmed
            if beat.isEmpty, index < existingBeats.count { beat = existingBeats[index].trimmed }
            if beat.isEmpty { beat = descriptor.type.rawValue }
            beat = capBeat(beat)

            // Ровно тот гейт, ради которого затевался пакет: бит обязан описывать СЦЕНЫ акта.
            // Одно совпавшее слово при блоке материала в 900 символов открывало gate выдуманной прозе.
            // Слова сравниваются с учётом окончаний — иначе падеж/число молча браковали
            // здоровую композицию модели и на экран шёл огрызок первой реплики.
            if index < actMaterials.count, !actMaterials[index].isEmpty {
                let gate = beatMaterialOverlap(beat: beat, material: actMaterials[index])
                if !isGroundedBeat(gate) {
                    let rejection = beatRejectionNotice(index: index, beat: beat, gate: gate,
                                                        stage: "по готовому монтажу")
                    Self.logger.notice("\(rejection, privacy: .public)")
                    let honest = index < honestBeats.count ? honestBeats[index].trimmed : ""
                    beat = capBeat(honest.isEmpty ? descriptor.type.rawValue : honest)
                }
            }

            // Правило уникальности таглайна живёт в одном месте: EssayActCompositionService.sanitizeTagline
            // (Jaccard + включение-подобие). Заземление — последний писатель карточки, и оно обязано
            // отвергать то же, что отвергала pre-montage композиция; notice о копии печатает хелпер.
            var tagline: String? = nil
            if index < taglines.count, let raw = taglines[index]?.trimmed, !raw.isEmpty {
                if let cleaned = EssayActCompositionService.sanitizeTagline(raw, conceptTagline: concept.tagline,
                                                                            taken: takenTaglines) {
                    tagline = cleaned
                    takenTaglines.insert(cleaned)
                }
            }
            result.append(EssayActTexts(title: title, beat: beat, tagline: tagline))
        }
        return result
    }

    /// Бит заземлён, только если ≥2 значимых слова бита прозвучали в материале акта
    /// (в любой словоформе) и составляют ≥30% значимых слов самого бита
    static func isGroundedBeat(_ gate: (shared: Int, beatWords: Int, materialWords: Int)) -> Bool {
        guard gate.beatWords > 0, gate.materialWords > 0 else { return false }
        return gate.shared >= beatMinSharedWords
            && Double(gate.shared) / Double(gate.beatWords) >= beatMinSharedShare
    }

    /// Формат одной notice на отвергнутый бит (общий для стадии заземления и перепроверки ревью).
    /// Числа описывают ровно то, что сравнивалось: значимые слова бита, сколько из них нашли
    /// в материале с учётом окончаний, порог и объём материала.
    static func beatRejectionNotice(index: Int, beat: String,
                                    gate: (shared: Int, beatWords: Int, materialWords: Int),
                                    stage: String) -> String {
        "бит акта \(index + 1) \(stage) не подтверждён монтажом (бит \(beat.count) симв., "
        + "общих слов с материалом: \(gate.shared) из \(gate.beatWords) при пороге \(beatMinSharedWords) "
        + "(совпадение с учётом окончаний), слов в материале: \(gate.materialWords)) — взят бит реальных реплик"
    }

    private static func sanitizeTitle(_ raw: String, fallback: String) -> String {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "«»\"\" ' "))
            .trimmed
        let tokens = cleaned
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard tokens.count >= 2, tokens.count <= 5, !tokens.contains("акт") else {
            return fallback
        }
        return cleaned
    }

    /// Капп бита — по границе слова, как `capIntroQuote`: оборванная на 120 «половина слова»
    /// читается как выдумка, а не как пересказ монтажа
    private static func capBeat(_ beat: String) -> String {
        capToWordBoundary(beat, limit: maxBeatChars).text
    }

    /// Бит заземлён, если ≥2 значимых (≥3 букв и не служебных: служба проверяется стемом,
    /// `isServiceWord`) его слова прозвучали в отобранных сценах этого акта
    /// ХОТЯ БЫ В ОДНОЙ СЛОВОФОРМЕ, и составляют ≥30% значимых слов бита.
    /// Служебные метки и заголовок блока — не материал, иначе выдуманный бит
    /// проходил бы гейт по слову «борьба» из названия типа акта или по предлогу «и».
    static func beatMaterialOverlap(beat: String, material: String)
        -> (shared: Int, beatWords: Int, materialWords: Int) {
        let fromMaterial = materialWords(material)
        let fromBeat = contentWords(beat)
        return (stemSharedCount(beatWords: fromBeat, materialWords: fromMaterial),
                fromBeat.count, fromMaterial.count)
    }

    /// Сколько значимых слов бита найдены в материале в любой форме. Счёт по словам бита
    /// (а не по пересечению множеств): «воспоминание» и «воспоминаний» — одна лексема,
    /// точный `Set` считал её нулём и гейт выбрасывал всю композицию модели.
    private static func stemSharedCount(beatWords: Set<String>, materialWords: Set<String>) -> Int {
        beatWords.reduce(0) { total, word in
            materialWords.contains(where: { stemMatches(word, $0) }) ? total + 1 : total
        }
    }

    /// Зеркало `TranscriptMomentSearchService.wordsMatch` (там ~420): тот же морфологический
    /// допуск, что у нечёткого поиска цитат, — гейт битов обязан сравнивать слова ровно так,
    /// как их потом ищет транскрипт. Копия локальная и намеренно маленькая: оригинал —
    /// `private` метод чужого файла, а второй копии ПОРЯДКА сравнения здесь нет.
    /// Сознательное и единственное отличие от оригинала: нестрогая ветка (включение/префикс)
    /// требует ≥4 букв в ОБОИХ словах, иначе трёхбуквенные огрызки лезли бы в материал через
    /// включение («мир» ⊂ «вымирает») — служебные слова и так отсекает `contentWords`.
    private static func stemMatches(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard lhs.count >= 4, rhs.count >= 4 else { return false }
        if lhs.contains(rhs) || rhs.contains(lhs) { return true }
        let prefixLen = min(min(lhs.count, rhs.count), 5)
        return lhs.prefix(prefixLen) == rhs.prefix(prefixLen)
    }

    private static func materialWords(_ block: String) -> Set<String> {
        let body = block.components(separatedBy: "\n").dropFirst().joined(separator: " ")
        let stripped = body
            .replacingOccurrences(of: wordlessMarker, with: " ")
            .replacingOccurrences(of: noLinesMarker, with: " ")
        return contentWords(stripped)
    }

    private static func contentWords(_ text: String) -> Set<String> {
        wordSet(text).filter { $0.count >= 3 && !isServiceWord($0) }
    }

    /// Служебное слово: дословная форма из `serviceWords` либо начало из `serviceStems`.
    /// Ветку включения/префикса из `stemMatches` здесь использовать НЕЛЬЗЯ: она выкидывала из
    /// гейта содержательные слова целиком («буду»⊂«будущее», «после»⊂«последний»,
    /// «есть»⊂«шесть», «когда»⊂«никогда»), а именно такие слова и подтверждают, что бит описывает
    /// монтаж. Короткие падежи поэтому выписаны в `serviceWords` дословно.
    private static func isServiceWord(_ word: String) -> Bool {
        if serviceWords.contains(word) { return true }
        return word.count >= 4 && serviceStems.contains(where: { word.hasPrefix($0) })
    }

    /// Нормализация как у TranscriptMomentSearchService.normalize: буквы/цифры, регистронезависимо
    private static func wordSet(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
    }

    // MARK: - Перепроверка после mutation'ов монтажа (статики)

    /// Правки ревью (drop/swap) меняют сцены акта, а бит и интро были подтверждены по монтажу
    /// ДО ревью; перерендер стадию заземления пропускает (`textsGrounded == true`), поэтому
    /// неподтверждённое само не исцеляется. Модель здесь не вызывается (`startLongformRebuild`
    /// не передаёт контейнер) — перепроверка чисто механическая: бит уступает честному биту
    /// новых сцен, интро-строка снимается.
    static func recheckTexts(afterMutation arc: LongformNarrativeArc, transcript: Transcript) -> LongformNarrativeArc {
        var checked = arc
        guard arc.textsGrounded, !transcript.segments.isEmpty else { return checked }

        let materials = actMaterials(acts: arc.acts, transcript: transcript, wordlessSpans: arc.wordlessSpans)
        let honest = LongformNarrativeDirector.honestActDescriptors(acts: arc.acts, transcript: transcript,
                                                                    wordlessSpans: arc.wordlessSpans)
        // Правки ревью могли вырезать клип внутри безмолвного финала — окно глушения
        // остаётся только там, где кадры действительно в монтаже
        checked.wordlessSpans = clippedWordlessSpans(arc.wordlessSpans, to: arc.segments)

        for index in arc.acts.indices where index < materials.count && !materials[index].isEmpty {
            let beat = arc.acts[index].dramaticBeat.trimmed
            guard !beat.isEmpty else { continue }
            let gate = beatMaterialOverlap(beat: beat, material: materials[index])
            guard !isGroundedBeat(gate) else { continue }
            let rejection = beatRejectionNotice(index: index, beat: beat, gate: gate,
                                                stage: "перепроверен после правок ревью")
            Self.logger.notice("\(rejection, privacy: .public)")
            let honestBeat = index < honest.count ? honest[index].beat.trimmed : ""
            // Тип самого акта, а не allCases[index]: порядок актов может прийти неканоническим
            checked.acts[index].dramaticBeat = capBeat(honestBeat.isEmpty ? arc.acts[index].type.rawValue : honestBeat)
        }

        if let quote = arc.introQuote, !quote.trimmed.isEmpty,
           verifiedIntroQuote(quote, transcript: transcript, essaySegments: arc.segments) == nil {
            Self.logger.notice("интро после правок ревью: реплика \(quote.count, privacy: .public) симв. больше не звучит в монтаже из \(arc.segments.count, privacy: .public) сегм. — строка снята")
            checked.introQuote = nil
        }
        return checked
    }

    // MARK: - Стадия (статик)

    /// Применяет заземление к собранной арке; идемпотентен по arc.textsGrounded на уровне
    /// вызывающего координатора. Никогда не бросает: при сбое LLM тексты выводятся из
    /// реально смонтированных сцен, интро-строка — сканом транскрипта.
    static func apply(to arc: LongformNarrativeArc, transcript: Transcript, movieTitle: String,
                      llm: ModelContainer?) async -> LongformNarrativeArc {
        var grounded = arc
        guard arc.acts.count == 4 else {
            grounded.textsGrounded = true
            Self.logger.notice("тексты эссе: арка из \(arc.acts.count, privacy: .public) актов — стадия пропущена")
            return grounded
        }
        guard !transcript.segments.isEmpty else {
            grounded.textsGrounded = true
            Self.logger.notice("тексты эссе: транскрипт пуст (0 сегментов на \(arc.acts.count, privacy: .public) актах) — тексты и интро оставлены как смонтированы")
            return grounded
        }

        // Материалы монтажа и честные биты считаем один раз: они нужны и промпту, и гейту
        // «бит описывает сцены акта», и деградации без LLM
        let materials = actMaterials(acts: arc.acts, transcript: transcript, wordlessSpans: arc.wordlessSpans)
        let honest = LongformNarrativeDirector.honestActDescriptors(acts: arc.acts, transcript: transcript,
                                                                    wordlessSpans: arc.wordlessSpans)

        var llmTexts: [EssayActTexts]?
        var introCandidate: String?
        var degradation = "LLM не передана"

        if let llm {
            let actsMaterial = materials.joined(separator: "\n\n")
            // При выигрыше таймаута результат отменённой задачи всё равно дождивается:
            // он может нести уже собранные тексты (паттерн CultMomentProposalService).
            let raced: (generation: Generation?, timedOut: Bool) = await withTaskGroup(of: Generation?.self) { group in
                group.addTask {
                    await EssayTextGroundingService.generate(movieTitle: movieTitle, concept: arc.concept,
                                                             actsMaterial: actsMaterial, llm: llm)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                if let first { return (first, false) }
                return (await group.next() ?? nil, true)
            }
            if let parsed = raced.generation?.texts {
                llmTexts = sanitizeActTexts(descriptors: parsed.acts, taglines: parsed.taglines,
                                            concept: arc.concept, existingBeats: arc.acts.map(\.dramaticBeat),
                                            actMaterials: materials, honestBeats: honest.map(\.beat))
                introCandidate = parsed.introQuote
            } else {
                degradation = Self.degradationNote(raced.generation, timedOut: raced.timedOut)
            }
        }

        if let llmTexts {
            for index in 0..<llmTexts.count where index < grounded.acts.count {
                grounded.acts[index].title = llmTexts[index].title
                grounded.acts[index].dramaticBeat = llmTexts[index].beat
                // Пустой таглайн в ответе = сохранить уже очищенный таглайн композиции —
                // та же семантика, что в ветке без LLM, где подзаголовок не трогается
                if let tagline = llmTexts[index].tagline {
                    grounded.acts[index].tagline = tagline
                }
            }
            Self.logger.notice("тексты эссе: \(llmTexts.count, privacy: .public)/\(arc.acts.count, privacy: .public) актов переписаны по готовому монтажу, интро-кандидат \(introCandidate?.count ?? 0, privacy: .public) симв.")
        } else {
            // Одна notice на всю деградацию: честные тексты реально пошли на экран, здесь же
            // и число актов без реплики — вне этой ветки заглушки не видны и лгать не должны
            let unvoiced = LongformNarrativeDirector.unvoicedActCount(honest)
            Self.logger.notice("тексты эссе: \(degradation, privacy: .public) — названия и биты выведены из смонтированных сцен, без реплики в \(unvoiced, privacy: .public)/\(honest.count, privacy: .public) актах")
            for index in 0..<honest.count where index < grounded.acts.count {
                grounded.acts[index].title = honest[index].title
                grounded.acts[index].dramaticBeat = honest[index].beat
            }
        }

        var intro: (text: String, range: ClosedRange<Double>, truncated: Bool)?
        var introSource = "нет подтверждённой реплики"
        if let candidate = introCandidate {
            switch checkIntroQuote(candidate, transcript: transcript, essaySegments: arc.segments) {
            case .verified(let text, let range, let truncated):
                intro = (text, range, truncated)
                introSource = "кандидат LLM подтверждён поиском по транскрипту"
            case .rejected(let rejection):
                // Причина браковки печатается ровно одна и только при отказе: без неё
                // «интро-кандидат 72 симв.» и следом «скан Акта I — 15 симв.» выглядели
                // как здоровая работа, хотя модельный текст был выброшен молча
                Self.logger.notice("\(introRejectionNotice(candidate: candidate, rejection: rejection), privacy: .public)")
            }
        }
        if intro == nil {
            // дословные реплики темы (WP-D) тоже годятся, но только если попадают в монтаж
            for quote in arc.concept.groundedQuotes {
                guard let verified = verifiedIntroQuote(quote, transcript: transcript,
                                                        essaySegments: arc.segments) else { continue }
                intro = verified
                introSource = "подтверждённая реплика темы"
                break
            }
        }
        if intro == nil,
           let scanned = fallbackIntroQuote(actSegments: arc.acts.first?.segments ?? [],
                                            transcript: transcript, concept: arc.concept,
                                            wordlessSpans: arc.wordlessSpans) {
            intro = (scanned.text, scanned.range, false)
            introSource = "детерминированный скан Акта I"
        }
        grounded.introQuote = intro?.text
        // Одна notice на исход интро-строки: источник + числа + была ли обрезка
        let trimming = intro?.truncated == true ? " + укорочено до монтажа и каппа \(Int(maxIntroQuoteChars)) симв." : ""
        Self.logger.notice("интро: \(introSource, privacy: .public)\(trimming, privacy: .public) — \(intro?.text.count ?? 0, privacy: .public) симв. из \(arc.segments.count, privacy: .public) сегментов эссе; 0 = тезис эссе без кавычек")

        grounded.textsGrounded = true
        return grounded
    }

    /// Почему LLM-часть не дала текстов — одна строка с числами для деградации
    private static func degradationNote(_ generation: Generation?, timedOut: Bool) -> String {
        if timedOut {
            return "таймаут стадии \(Int(requestTimeoutSeconds))с оборвал поток на \(generation?.chars ?? 0) символах"
        }
        guard let generation else { return "LLM не ответила" }
        if generation.cut {
            return "поток оборван таймаутом стадии (\(Int(requestTimeoutSeconds))с, \(generation.chars) симв.)"
        }
        if generation.spentBudget {
            return "\(maxAttempts) попытки выбрали бюджет \(Int(requestTimeoutSeconds))с (последний ответ \(generation.chars) симв.)"
        }
        return "\(maxAttempts) попытки дали невалидный JSON (последний ответ \(generation.chars) симв.)"
    }

    // MARK: - LLM (3 попытки, свежий ChatSession на попытку)

    private static func generate(movieTitle: String, concept: ThematicConcept, actsMaterial: String,
                                 llm: ModelContainer) async -> Generation {
        let params = GenerateParameters(
            maxTokens: 900,
            temperature: 0.4,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05)

        let instructions = essayTextsSystemPrompt(movieTitle: movieTitle, concept: concept,
                                                  actsMaterial: actsMaterial)
        let userPrompt = essayTextsUserPrompt()
        let stageStarted = Date()
        var lastChars = 0

        for attempt in 1...maxAttempts {
            // гонку мог выиграть таймаут: после отмены жечь модель дальше нельзя (дефект D2)
            if Task.isCancelled {
                return Generation(texts: nil, cut: true, chars: lastChars, spentBudget: false)
            }
            let prompt = attempt == 1 ? userPrompt : userPrompt + invalidJSONRetrySuffix
            let session = ChatSession(
                llm,
                instructions: instructions,
                generateParameters: params,
                additionalContext: ["enable_thinking": false])

            var raw = ""
            do {
                for try await token in session.streamResponse(to: prompt) {
                    raw += token
                }
            } catch {
                if Task.isCancelled {
                    return Generation(texts: nil, cut: true, chars: raw.count, spentBudget: false)
                }
                Self.logger.warning("essayTexts stream FAILED (attempt \(attempt, privacy: .public)): \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
                lastChars = raw.count
                continue
            }
            lastChars = raw.count
            Self.logger.notice("essayTexts output (attempt \(attempt, privacy: .public), \(raw.count, privacy: .public) chars)")

            if Task.isCancelled {
                return Generation(texts: nil, cut: true, chars: raw.count, spentBudget: false)
            }
            if let parsed = parseEssayTexts(from: raw) {
                return Generation(texts: parsed, cut: false, chars: raw.count, spentBudget: false)
            }
            // ранний выход по бюджету ВСЕЙ стадии, не отдельной попытки
            if Date().timeIntervalSince(stageStarted) > requestTimeoutSeconds * earlyOutBudgetShare {
                return Generation(texts: nil, cut: false, chars: raw.count, spentBudget: true)
            }
        }
        return Generation(texts: nil, cut: false, chars: lastChars, spentBudget: false)
    }
}
