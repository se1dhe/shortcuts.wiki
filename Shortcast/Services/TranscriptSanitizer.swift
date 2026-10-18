import Foundation
import NaturalLanguage

/// Причина, по которой сегмент выбрасывается по форме текста. Правил несколько, и каждое
/// обязано быть видимым своим числом: единый счётчик `dropped` не отличает съеденный
/// титровый список имён от нового правила, сработавшего чаще, чем должно, — такое правило
/// тихо съедало бы живые реплики, и по одному числу это было бы не заметить.
enum TranscriptDropRule: Sendable {
    case watermark
    case foreignScript
    case nameList
}

/// Сколько сегментов выбросило каждое правило чистки. `total` обязан совпадать с
/// `dropped` в результате `TranscriptSanitizer.sanitize` (сходится по построению:
/// счётчики правил и повторы считаются в одном проходе).
struct TranscriptDropStats: Equatable, Sendable {
    /// Водяные знаки релизеров и монтажных групп (универсальные эвристики титров)
    let watermark: Int
    /// Сегменты алфавита, отличного от доминирующего (галлюцинации Whisper в тишине)
    let foreignScript: Int
    /// Списки имён из титров, лежащие в тихом окне (`TranscriptMetrics.isInQuietWindow`)
    let nameList: Int
    /// Дословные повторы строки не короче `TranscriptSanitizer.duplicateMinWords` слов
    let duplicate: Int

    init(watermark: Int = 0, foreignScript: Int = 0, nameList: Int = 0, duplicate: Int = 0) {
        self.watermark = watermark
        self.foreignScript = foreignScript
        self.nameList = nameList
        self.duplicate = duplicate
    }

    /// Всего выброшено сегментов — то же число, что `dropped` в результате чистки
    var total: Int { watermark + foreignScript + nameList + duplicate }

    /// Чистка не выбросила ни одного сегмента
    var isEmpty: Bool { total == 0 }

    /// Числа каждого правила одной строкой: печатает их ровно одна `.notice`
    /// в точка-входе чистки (`WorkspaceModel.sanitizeTranscriptIfNeeded`)
    var logLine: String {
        String(
            format: "водяные знаки %d, чужой алфавит %d, списки имён %d, повторы %d",
            watermark,
            foreignScript,
            nameList,
            duplicate)
    }
}

/// Чистка транскрипта от чужеродного мусора: сегменты другого алфавита (галлюцинации
/// Whisper в безмолвном хвосте фильма, титры других языков), водяные знаки релизеров,
/// списки имён из титров, дословные повторы одной строки и ошибочная метка языка.
/// Плюс — ремонт таймингов кью (`TranscriptMetrics.normalizeTimings`) в том же проходе,
/// чтобы починенный транскрипт вернулся в проект без перепрогона Whisper.
/// Тексты оставленных сегментов не переписываются: меняются только тайминги, порядок
/// остаётся, выбрасывание и перезапись `language` — единственные необратимые операции.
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

    /// Знаки концевого предложения. Строка-«список имён» из титров предложение не
    /// заканчивает — реплика же почти всегда стоит за точкой/восклицательным/многоточием.
    static let sentenceTerminators: Set<Character> = [".", "!", "?", "…"]

    /// Минимальный объём текста для `NLLanguageRecognizer`: ниже — вывод ненадёжен
    /// и метку языка не трогаем (именно такой микро-образец и дал «kk» на русском фильме).
    static let minLanguageSampleChars = 400

    /// Сегменты короче этого числа слов в языковой образец не входят: междометия
    /// («Да.», «Okay») не несут ни морфологии, ни лексики, но решают голосование.
    static let minLanguageSampleWords = 2

    /// Повтор строки считается дословным эхом Whisper, только если в ней не меньше
    /// этого числа слов — одна-две фразы фильм вправе сказать дважды.
    static let duplicateMinWords = 6

    /// Список имён: не меньше этого числа токенов всего и в оценке (первый токен
    /// предложения не считается — заглавная там по правилам орфографии).
    static let nameListMinTokens = 2
    static let nameListMinEvaluatedTokens = 2

    /// Доля токенов с заглавной буквы (кроме первого), достаточная, чтобы счесть строку
    /// перечислением имён, а не репликой.
    static let nameListCapitalFraction = 0.8

    /// Полная чистка с метриками для логирования: сколько сегментов выброшено (`dropped`,
    /// и покомпонентно — `drops`, чтобы каждое правило было видно числами), была ли
    /// исправлена метка языка и сколько операций над таймингами кью выполнено (`repairs` —
    /// разбивка по чернилам, резке, склейке, монотонности и растяжке).
    /// `languageHint` — язык, выбранный человеком в настройках: он фиксирует метку,
    /// автоопределение по тексту его не перекрашивает (расхождение только видно в логе).
    static func sanitize(
        _ transcript: Transcript,
        languageHint: String? = nil
    ) -> (transcript: Transcript, dropped: Int, relabeledLanguage: Bool, repairs: TranscriptRepairStats, drops: TranscriptDropStats, languageConflict: String?) {
        let segments = transcript.segments
        guard !segments.isEmpty else {
            return (transcript, 0, false, TranscriptRepairStats(), TranscriptDropStats(), nil)
        }

        // 1. Доминирующий алфавит: его буквы есть в ≥60% сегментов.
        // Смешанный двуязычный транскрипт без явного большинства не трогаем — но фильтры
        // водяных знаков/титров и ремонт таймингов от этого не зависят.
        let dominantScript = dominantScript(of: segments)

        // 2. Один проход по сегментам: выбрасываем водяные знаки, сегменты чужого алфавита
        // и списки имён из титров в тихих окнах (короткие междометия <2 слов оставляем —
        // это живая речь). Числа правил считаются тут же, а не вторым сканом: `kept` и
        // счётчики вырастают из одного и того же решения `dropRule`, поэтому разойтись
        // не могут.
        var watermarkDrops = 0
        var foreignScriptDrops = 0
        var nameListDrops = 0
        var kept: [TranscriptSegment] = []
        kept.reserveCapacity(segments.count)
        for segment in segments {
            switch dropRule(for: segment, dominantScript: dominantScript, among: segments) {
            case .watermark: watermarkDrops += 1
            case .foreignScript: foreignScriptDrops += 1
            case .nameList: nameListDrops += 1
            case nil: kept.append(segment)
            }
        }

        // 3. Дословные повторы одной строки (≥duplicateMinWords слов): оставляем первое вхождение
        let duplicates = duplicatedLineIndexes(kept)
        let unique = duplicates.isEmpty
            ? kept
            : kept.enumerated().filter { !duplicates.contains($0.offset) }.map(\.element)
        let drops = TranscriptDropStats(
            watermark: watermarkDrops,
            foreignScript: foreignScriptDrops,
            nameList: nameListDrops,
            duplicate: duplicates.count)
        let dropped = drops.total
        // Инвариант: числа по правилам обязаны сойтись с реальным изменением числа сегментов.
        // В релизе проверка выключена, в отладке и в тестах падает сразу, если новое правило
        // выбрасывает сегмент и не регистрирует себя в `TranscriptDropStats` — ровно тогда,
        // когда деградация иначе ушла бы в лог недостоверным числом.
        assert(dropped == segments.count - unique.count,
               "расклад выбросов не сходится с числом удалённых сегментов")

        // 4. Метка языка: Whisper ошибочно пишет "en"/"kk" на чужом контенте — перезаписываем
        // доминирующим языком самого текста. Пустую метку сайдкара не заполняем: контент-язык
        // и так выводится на лету (Transcript.contentLanguage). Уверенную метку labelsAgree()
        // не трогает. Язык, выбранный человеком (languageHint), не перекрашивается никогда —
        // расхождение только всплывает числом в логе (`languageConflict`). Новый язык обязан
        // быть того же алфавита, что и весь транскрипт: на кирилличном фильме латинская
        // метка — артефакт распознавания, и наоборот (тогда метку не трогаем).
        var relabeled = false
        var language = transcript.language
        var languageConflict: String?
        if let labeled = transcript.language {
            let sample = unique.isEmpty ? segments : unique
            if let detected = detectedLanguage(of: sample),
               !labelsAgree(labeled, detected),
               scriptMatchesAlphabet(detected, dominantScript: dominantScript) {
                if let hint = languageHint?.trimmed, !hint.isEmpty {
                    languageConflict = "метка «\(labeled)», по тексту «\(detected)», язык из настроек «\(hint)»"
                } else {
                    language = detected
                    relabeled = true
                }
            }
        }

        // 5. Выброшено всё целиком — возвращаем оригинал, не калечим транскрипт
        guard !unique.isEmpty else {
            return (transcript, dropped, false, TranscriptRepairStats(), drops, languageConflict)
        }

        // 6. Ремонт таймингов: 27-секундные и 0.02-секундные кью и размазанные DTW-слова
        // чинятся по `words` без перепрогона Whisper — отсюда чистый транскрипт уходит
        // обратно в проект.
        let repair = TranscriptMetrics.normalizeTimings(unique)
        let repairs = repair.repairs
        if dropped == 0 && !relabeled && repairs.isEmpty {
            return (transcript, 0, false, TranscriptRepairStats(), drops, languageConflict)
        }
        return (Transcript(segments: repair.segments, language: language), dropped, relabeled, repairs, drops, languageConflict)
    }

    /// Удобная обёртка: только очищенный транскрипт
    static func sanitized(_ transcript: Transcript) -> Transcript {
        sanitize(transcript).transcript
    }

    // MARK: - Правила по форме текста (без единого имени и фразы из фильма)

    /// Строка похожа на титровый список имён, если это ≥2 токена, почти все они (≥80%,
    /// не считая первого токена предложения) с заглавной буквы и внутри нет ни одного
    /// знака концевого предложения. Никаких списков актёров и суффиксов — только форма.
    /// Сами по себе эти признаки реплику не удаляют: выбрасываем только кью из тихого
    /// окна (`TranscriptMetrics.isInQuietWindow`, покрытие речью < 0.1) — шаг 2 в `sanitize`.
    static func looksLikeNameList(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= nameListMinTokens else { return false }
        guard !text.contains(where: { sentenceTerminators.contains($0) }) else { return false }
        var capitals = 0
        var evaluated = 0
        for token in tokens.dropFirst() {
            guard let firstLetter = token.first(where: { $0.isLetter }) else { continue }
            evaluated += 1
            if firstLetter.isUppercase { capitals += 1 }
        }
        guard evaluated >= nameListMinEvaluatedTokens else { return false }
        return Double(capitals) / Double(evaluated) >= nameListCapitalFraction
    }

    /// Индексы повторений: строки с одинаковым нормализованным текстом (регистр и
    /// пунктуация отброшены) длиннее `duplicateMinWords` слов, оставленные начиная
    /// со второго вхождения. Первую реплику не трогаем — эхо Whisper обязано молчать.
    /// Это именно межсегментное эхо: зацикленный внутри одной фразы токен
    /// (`поехали поехали поехали поехали`) уже ловит `TranscriptSuspicion.repetitionLoop`,
    /// дублировать его здесь незачем — санитайзер стоит на точка-входе, до всех четырёх
    /// потребителей `TranscriptSuspicion`.
    static func duplicatedLineIndexes(_ segments: [TranscriptSegment]) -> Set<Int> {
        var firstSeen: [String: Int] = [:]
        var duplicates: Set<Int> = []
        for (index, segment) in segments.enumerated() {
            let key = normalizedKey(segment.text)
            guard key.split(separator: " ").count >= duplicateMinWords else { continue }
            if firstSeen[key] != nil {
                duplicates.insert(index)
            } else {
                firstSeen[key] = index
            }
        }
        return duplicates
    }

    /// Текст для сравнения повторов: строчные буквы, только буквы/цифры, один пробел
    private static func normalizedKey(_ text: String) -> String {
        let cleaned = text.lowercased().map { character -> Character in
            (character.isLetter || character.isNumber || character.isWhitespace) ? character : " "
        }
        return String(cleaned).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Private

    /// Правило, по которому сегмент выбрасывается, либо `nil` — сегмент остаётся.
    /// Единственный переключатель фильтров: `sanitize` вызывает его ровно раз на сегмент
    /// и по результату одновременно строит `kept` и числа правил, поэтому ни одно
    /// выбрасывающее правило не может появиться здесь дважды или разойтись с логом.
    /// Порядок значим: водяной знак — раньше чужого алфавита, чужой алфавит — раньше
    /// списка имён (латинское перечисление в титрах кирилличного фильма — это именно
    /// чужой алфавит, а не «список имён в тишине»).
    private static func dropRule(
        for segment: TranscriptSegment,
        dominantScript: Script?,
        among segments: [TranscriptSegment]
    ) -> TranscriptDropRule? {
        if matchesWatermark(segment.text) { return .watermark }
        if let script = dominantScript,
           hasLetter(segment.text),
           !containsScript(segment.text, script: script),
           wordCount(segment.text) >= 2 { return .foreignScript }
        if looksLikeNameList(segment.text),
           TranscriptMetrics.isInQuietWindow(segment, among: segments) { return .nameList }
        return nil
    }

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

    /// Есть ли в тексте буквы вообще: «...», «6-3.7» и прочие знаковые обрывки ни к какому
    /// алфавиту не относятся, и чужим алфавитом считать их нельзя (иначе склеенная из двух
    /// многоточий кью выпадала бы при втором прогоне чистки — чистка становилась бы
    /// неидемпотентной).
    private static func hasLetter(_ text: String) -> Bool {
        text.contains { $0.isLetter }
    }

    private static func matchesWatermark(_ text: String) -> Bool {
        let lower = text.lowercased()
        return watermarkPatterns.contains { lower.contains($0) }
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Образец для определения языка: только сегменты ≥2 слов, склеенные в порядке текста.
    /// Склейка взвешивает голосование по длине (полная реплика весит больше обрывка),
    /// микро-сегменты и обрывки из тихого хвоста из образца исключены полностью.
    /// Короткий (<`minLanguageSampleChars` символов) образец считаем недостаточным —
    /// возвращаем пустую строку, метку языка не трогаем.
    static func languageSample(of segments: [TranscriptSegment]) -> String {
        let sample = segments
            .filter { wordCount($0.text) >= minLanguageSampleWords }
            .map { $0.text.trimmed }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return sample.count >= minLanguageSampleChars ? sample : ""
    }

    /// Доминирующий язык текста по NLLanguageRecognizer — как Transcript.contentLanguage.
    /// Метка принимается, только если обе половины образца согласны на одном языке:
    /// на микро-обрывках и титровом мусоре половины расходятся, и тогда метку не трогаем.
    private static func detectedLanguage(of segments: [TranscriptSegment]) -> String? {
        let sample = languageSample(of: segments)
        guard !sample.isEmpty else { return nil }
        guard let halves = wordAlignedHalves(sample) else { return nil }
        guard let whole = dominantLanguage(sample),
              dominantLanguage(halves.head) == whole,
              dominantLanguage(halves.tail) == whole else {
            return nil
        }
        return whole
    }

    /// Образец режется на две половины по границе слова: половина, начавшаяся с середины
    /// слова, детектирует что угодно (на тестовом фикстуре — «kk» вместо «ru»), а смысл
    /// проверки — в двух независимых кусках реальной речи.
    private static func wordAlignedHalves(_ sample: String) -> (head: String, tail: String)? {
        var cut = sample.index(sample.startIndex, offsetBy: sample.count / 2)
        while cut > sample.startIndex, !sample[sample.index(before: cut)].isWhitespace {
            cut = sample.index(before: cut)
        }
        let head = String(sample[..<cut]).trimmed
        let tail = String(sample[cut...]).trimmed
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        return (head, tail)
    }

    private static func dominantLanguage(_ sample: String) -> String? {
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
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

    /// Новый язык должен писаться тем же алфавитом, что и весь транскрипт (данные CLDR,
    /// ничего не хардкодим): кирилличному фильму подходят ru/uk/bg/sr, латинскому — en/de/tr.
    /// Язык без известного скрипта или транскрипт без доминирующего алфавита не блокируем.
    private static func scriptMatchesAlphabet(_ language: String, dominantScript: Script?) -> Bool {
        guard let dominantScript else { return true }
        guard let script = Locale.Language(identifier: language).script else { return true }
        switch dominantScript {
        case .cyrillic: return script == .cyrillic
        case .latin: return script == .latin
        }
    }
}
