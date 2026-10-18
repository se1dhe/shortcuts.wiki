import Foundation

/// Числа, по которым видно, жив ли транскрипт: их печатает ровно одна `.notice` при загрузке.
/// Считает `TranscriptMetrics.summary(of:filmDuration:)`.
struct TranscriptSummary: Equatable, Sendable {
    /// Число кью
    let cueCount: Int
    /// Медианная длительность кью, сек
    let medianCueSeconds: Double
    /// Самая длинная кью, сек
    let longestCueSeconds: Double
    /// Доля кью короче 0.5 с, 0…1
    let shortCueFraction: Double
    /// Доля хронометража фильма, покрытая речью, 0…1
    let speechCoverage: Double
    /// Число пропусков речи длиннее 20 с
    let gapsOver20Seconds: Int
    /// Число кью вне коридора [0.3 с; 8.0 с]
    let outOfRangeCues: Int

    /// Готовая строка с числами для лог-хелпера (деградация обязана быть видимой)
    var logLine: String {
        String(
            format: "кью %d, медиана %.2fс, максимум %.2fс, короче %.1fс %d%%, покрытие речью %d%%, пропуски >%.0fс: %d, вне коридора %.1f–%.1fс: %d",
            cueCount,
            medianCueSeconds,
            longestCueSeconds,
            TranscriptMetrics.shortCueSeconds,
            Int((shortCueFraction * 100).rounded()),
            Int((speechCoverage * 100).rounded()),
            TranscriptMetrics.gapSeconds,
            gapsOver20Seconds,
            TranscriptMetrics.minCueSeconds,
            TranscriptMetrics.maxCueSeconds,
            outOfRangeCues)
    }
}

/// Единый речевой API проекта: покрытие интервала речью, счёт слов и ремонт таймингов кью.
/// Всё — чистые `static`-функции без изоляции и без I/O: тестируются без модели и без диска,
/// а `EssayDirectorService.isWindowStarved` — тонкая обёртка над `coverage(segments:in:)`,
/// то есть арифметика речевого покрытия в проекте одна на всех потребителей.
/// Сколько операций сделал ремонт таймингов. Раздельно, а не одной суммой: «пересобрано
/// кью 97» ничего не объясняет, а «27 кью обрезано по чернилам, 41 разрезан, 12 склеен» —
/// объясняет, какое правило живёт и не съедает ли оно живые реплики.
struct TranscriptRepairStats: Equatable, Sendable {
    /// Кью разрезано на куски (длиннее коридора)
    let split: Int
    /// Кью склеено с соседом того же окна (короче коридора)
    let merged: Int
    /// Пересечения кью разведены в монотонный ряд
    let monotonized: Int
    /// Кью обрезаны по чернилам своих слов (включая обрезку размазанных DTW слов)
    let trimmed: Int
    /// Одинокие микро-кью растянуты до минимума коридора
    let expanded: Int

    init(split: Int = 0, merged: Int = 0, monotonized: Int = 0, trimmed: Int = 0, expanded: Int = 0) {
        self.split = split
        self.merged = merged
        self.monotonized = monotonized
        self.trimmed = trimmed
        self.expanded = expanded
    }

    /// Всего кью тронуто операциями ремонта
    var total: Int { split + merged + monotonized + trimmed + expanded }

    /// Ремонт ничего не менял
    var isEmpty: Bool { total == 0 }

    /// Готовая строка с разбивкой по операциям — для единственной `.notice` на случай
    var logLine: String {
        "чернила \(trimmed), резка \(split), склейка \(merged), монотонность \(monotonized), растяжка \(expanded)"
    }
}

enum TranscriptMetrics {

    /// Верхняя граница длительности кью: длиннее — режем по границам `words`.
    /// В живом кеше была кью на 27.68 с, и держала она на экране один-единственный
    /// DTW-схлопнутый токен.
    static let maxCueSeconds: Double = 8.0

    /// Нижняя граница: короче — склеиваем с соседом того же окна.
    /// DTW внутри WhisperKit схлопывает реплики до 0.02 с — это артефакт, а не речь.
    static let minCueSeconds: Double = 0.3

    /// Физический предел одного слова. Замер живого кеша: « не» длилось 18.60 с,
    /// « пришел?» — 16.12 с, « видела» — 10.02 с. DTW размазывает последнее слово
    /// реплики на весь следующий пропуск, и эта тишина записана как речь — ею и
    /// раздувалось «покрытие» молчаливых клипов (124.8 с @2% проходило как «есть диалог»).
    static let maxWordSeconds: Double = 3.0

    /// Сколько экрана остаётся слову ПОСЛЕ его acoustic end: кью не обязана обрываться
    /// ровно на последнем слове, читателю нужно договорить.
    static let inkTrailSeconds: Double = 0.7

    /// Сколько экрана остаётся слову ПЕРЕД его началом — синхронизация с атаком звука.
    static let inkLeadSeconds: Double = 0.35

    /// Порог «слишком короткой» кью для метрик (не для ремонта): 33% кью короче 0.5 с
    /// в живом транскрипте и делали субтитры нечитаемыми.
    static let shortCueSeconds: Double = 0.5

    /// Пропуск речи длиннее этой величины считаем дырой в транскрипте (метка `gaps`).
    static let gapSeconds: Double = 20.0

    /// Ширина окна, в котором ищем тишину вокруг кью (±30 с = окно WhisperKit).
    static let quietWindowSeconds: Double = 30.0

    /// Кью считается лежащей в тишине, если речью покрыто меньше этой доли окна.
    static let quietWindowCoverage: Double = 0.1

    /// Размер окна WhisperKit: сегменты одного окна склеиваем между собой,
    /// соседей из разных окон — никогда (иначе сливаем реплику из начала фильма
    /// с репликой из конца).
    static let whisperWindowSeconds: Double = 30.0

    /// Сколько проходов ремонта делаем: операции локальны и уменьшают число
    /// вне-коридорных кью монотонно, неподвижная точка наступает за 2–3 прохода.
    static let maxRepairPasses: Int = 6

    // MARK: - Покрытие и слова

    /// Доля интервала `range`, покрытая РЕЧЬЮ (0…1). Считаем по чернилам слов
    /// (`inkIntervals`), а не по границам кью: границы после DTW врут, и на границах
    /// молчаливый клип на 124.8 с проходил гейт «в окне есть диалог». Пересечения
    /// кусков между собой не вычитаем — это ровно математика `EssayDirectorService.isWindowStarved`,
    /// откуда она и была вынесена.
    static func coverage(segments: [TranscriptSegment], in range: ClosedRange<Double>) -> Double {
        let lower = range.lowerBound
        let upper = range.upperBound
        guard upper > lower else { return 0 }
        let covered = segments.reduce(0.0) { total, segment in
            // Быстрый отказ: чернила всегда внутри кью, поэтому кью, не пересекающая
            // интервал, речи не добавляет — вторичный проход по всему транскрипту на
            // каждый кандидат меню не нужен.
            guard segment.end > lower, segment.start < upper else { return total }
            return total + inkIntervals(of: segment).reduce(0.0) { sum, ink in
                let hi = min(ink.upperBound, upper)
                let lo = max(ink.lowerBound, lower)
                return hi > lo ? sum + (hi - lo) : sum
            }
        }
        return min(1.0, max(0.0, covered / (upper - lower)))
    }

    /// Интервалы речи внутри кью: слова с закейпенными концами плюс договорка, сливаемые
    /// в непрерывные прогоны и клампнутые в саму кью. Кью без `words` (SRT-сайкар) чинить
    /// нечем — там речью считается интервал самой кью. Если слова вообще не попадают в
    /// кью, речи нет (`[]`), а не «вся кью» — иначе тайминг-мусор снова стал бы диалогом.
    static func inkIntervals(of segment: TranscriptSegment) -> [ClosedRange<Double>] {
        guard segment.end > segment.start else { return [] }
        guard !segment.words.isEmpty else { return [segment.start...segment.end] }
        var runs: [ClosedRange<Double>] = []
        for word in capWordEnds(segment.words) {
            let from = min(max(word.start, segment.start), segment.end)
            let to = min(word.end + inkTrailSeconds, segment.end)
            guard to > from else { continue }
            if let last = runs.last, from <= last.upperBound {
                runs[runs.count - 1] = last.lowerBound...max(last.upperBound, to)
            } else {
                runs.append(from...to)
            }
        }
        return runs
    }

    /// Число слов реплик внутри интервала: считаем по `words` (слово засчитывается, если
    /// его середина попала в интервал — границы кью после DTW ненадёжны), для сегментов
    /// без `words` (SRT-сайкар) — по токенам текста пересекающей реплики.
    static func wordCount(segments: [TranscriptSegment], in range: ClosedRange<Double>) -> Int {
        let lower = range.lowerBound
        let upper = range.upperBound
        guard upper > lower else { return 0 }
        return segments.reduce(0) { total, segment in
            if segment.words.isEmpty {
                let overlaps = segment.end > lower && segment.start < upper
                return total + (overlaps ? tokens(segment.text).count : 0)
            }
            return total + segment.words.filter { word in
                let middle = (word.start + word.end) / 2.0
                return middle >= lower && middle < upper
            }.count
        }
    }

    /// True, если кью лежит в тишине: речь покрывает меньше 10% окна [start − 30с; end + 30с].
    /// Формальный признак мусорного хвоста титров — ни к какому фильму не привязан.
    static func isInQuietWindow(_ segment: TranscriptSegment, among segments: [TranscriptSegment]) -> Bool {
        let lower = max(0, segment.start - quietWindowSeconds)
        let upper = segment.end + quietWindowSeconds
        guard upper > lower else { return false }
        return coverage(segments: segments, in: lower...upper) < quietWindowCoverage
    }

    // MARK: - Ремонт таймингов

    /// Ремонт длительностей кью, не переписывающий тексты. Четыре прохода по одному входу:
    ///
    /// 0. **Чернила.** Слова длиннее `maxWordSeconds` урезаются (это размазанная DTW
    ///    тишина, а не речь), а кью обрезается по чернилам своих слов:
    ///    `[первое слово − inkLead; последнее слово + inkTrail]`, и если чернил не хватает
    ///    на коридор — режется по словесным границам. Этот проход и убивает 27.68 с:
    ///    резать такую кью по границам было нельзя (внутри неё одно схлопнутый токен),
    ///    а врать про 27 с речи — нельзя уже в гейтах покрытия.
    /// 1. **Резка** остаточных длинных кью по границам `words`.
    /// 2. **Склейка** крошечных кью с соседом того же окна WhisperKit.
    /// 3. **Монотонность** пересечений.
    ///
    /// Тексты не переписываются: кусок разрезаемой кью — подряд идущая группа ЕЁ ЖЕ слов,
    /// и если фрагмент текста такой группы не находится в родительской реплике, резка
    /// этой кью не происходит вовсе (`fragmentText` возвращает nil).
    ///
    /// Срабатывает только если есть кью вне коридора либо слово/кью лжёт про чернила;
    /// иначе вход возвращается нетронутым со счётчиками 0. Идемпотентен: второй вызов
    /// на уже починенном транскрипте не меняет ни кью, ни счётчики. ТРИГГЕР при этом
    /// строже ВОЗМОЖНОГО ремонта: кью, целиком лежащая внутри соседней, остаётся короче
    /// пола навсегда (склеить — слить чужую реплику, растянуть — наложение), поэтому
    /// признаком «ремонт сделан» служит `repairs.isEmpty`, а не `needsTimingRepair == false`.
    static func normalizeTimings(
        _ segments: [TranscriptSegment],
        maxCueSeconds: Double = TranscriptMetrics.maxCueSeconds,
        minCueSeconds: Double = TranscriptMetrics.minCueSeconds
    ) -> (segments: [TranscriptSegment], repairs: TranscriptRepairStats) {
        guard needsTimingRepair(segments, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds) else {
            return (segments, TranscriptRepairStats())
        }
        var current = segments
        var repairs = TranscriptRepairStats()
        var isFirstPass = true
        for _ in 0..<maxRepairPasses {
            // Чернила считаем только на первом проходе: родительская кью после первой
            // обрезки уже равна своим чернилам, а повторная нарезка по словам порождает
            // только лишние куски.
            let inkPass: (segments: [TranscriptSegment], trimmed: Int, split: Int) = isFirstPass
                ? trimCuesToInk(current, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds)
                : (current, 0, 0)

            let splitPass = splitLongCues(inkPass.segments, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds)
            let mergePass = mergeTinyCues(splitPass.segments, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds)
            let monotonicPass = makeMonotonic(mergePass.segments)
            repairs = TranscriptRepairStats(
                split: repairs.split + inkPass.split + splitPass.split,
                merged: repairs.merged + mergePass.merged,
                monotonized: repairs.monotonized + monotonicPass.monotonized,
                trimmed: repairs.trimmed + inkPass.trimmed,
                expanded: repairs.expanded + mergePass.expanded)
            let stable = sameTiming(monotonicPass.segments, current)
            current = monotonicPass.segments
            isFirstPass = false
            if stable { break }
        }
        return (current, repairs)
    }

    /// Есть ли кью вне коридора или врет про чернила — то есть нужен ли ремонт вообще
    static func needsTimingRepair(
        _ segments: [TranscriptSegment],
        maxCueSeconds: Double = TranscriptMetrics.maxCueSeconds,
        minCueSeconds: Double = TranscriptMetrics.minCueSeconds
    ) -> Bool {
        segments.contains { segment in
            let duration = cueDuration(segment)
            if duration > maxCueSeconds || duration < minCueSeconds { return true }
            return hasBlurredWord(segment)
                || inkLeavesSilence(segment)
                || inkSpan(segment) > maxCueSeconds
        }
    }

    /// Длительность кью
    static func cueDuration(_ segment: TranscriptSegment) -> Double {
        max(0, segment.end - segment.start)
    }

    // MARK: - Сводка

    /// Метрики живости транскрипта для одной `.notice` при загрузке проекта
    static func summary(of transcript: Transcript, filmDuration: Double) -> TranscriptSummary {
        let segments = transcript.segments
        let durations = segments.map { cueDuration($0) }.sorted()
        let upper = filmDuration > 0
            ? filmDuration
            : (segments.map(\.end).max() ?? 0)
        return TranscriptSummary(
            cueCount: segments.count,
            medianCueSeconds: median(durations),
            longestCueSeconds: durations.last ?? 0,
            shortCueFraction: durations.isEmpty
                ? 0
                : Double(durations.filter { $0 < shortCueSeconds }.count) / Double(durations.count),
            speechCoverage: upper > 0
                ? coverage(segments: segments, in: 0...upper)
                : 0,
            gapsOver20Seconds: countGaps(segments, over: gapSeconds),
            outOfRangeCues: durations.filter { $0 > maxCueSeconds || $0 < minCueSeconds }.count)
    }

    // MARK: - Private: проходы ремонта

    /// Разрез длинных кью по границам слов. Границы кусков никогда не выдумываем:
    /// это середина между концом одного слова и началом следующего, сдвинутая не ближе
    /// `minCueSeconds` к началу куска. Если ОДНО слово длиннее `maxCueSeconds`
    /// (DTW-артефакт на 11 с), кью остаётся длиннее коридора — резать внутри слова нельзя,
    /// текст начал бы пропадать из субтитров.
    private static func splitLongCues(
        _ segments: [TranscriptSegment],
        maxCueSeconds: Double,
        minCueSeconds: Double
    ) -> (segments: [TranscriptSegment], split: Int) {
        var result: [TranscriptSegment] = []
        result.reserveCapacity(segments.count)
        var split = 0
        for segment in segments {
            let pieces = splitCue(segment, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds)
            split += max(0, pieces.count - 1)
            result.append(contentsOf: pieces)
        }
        return (result, split)
    }

    private static func splitCue(
        _ segment: TranscriptSegment,
        maxCueSeconds: Double,
        minCueSeconds: Double
    ) -> [TranscriptSegment] {
        guard cueDuration(segment) > maxCueSeconds else { return [segment] }
        let words = segment.words
        if words.isEmpty { return splitWordlessCue(segment, maxCueSeconds: maxCueSeconds) }
        guard words.count >= 2 else { return [segment] }

        var pieces: [TranscriptSegment] = []
        var cursor = segment.start
        var index = 0
        while index < words.count {
            var last = index
            var candidateEnd = segment.end
            // Хвост ближе к концу кью, чем два минимальных куска, — дорезать нечем:
            // остаток слов отдаём одному куску до конца кью.
            if segment.end - cursor > 2 * minCueSeconds {
                while last + 1 < words.count {
                    let boundary = max(boundaryTime(words[last], words[last + 1]), cursor + minCueSeconds)
                    let nextEnd = last + 1 == words.count - 1 ? segment.end : min(boundary, segment.end)
                    // Проверяем РОВНО тот конец, который будет выпущен для `last + 1`
                    // (прежний вариант мерил границу, которую не отдавал, и кусок
                    // уходил за коридор на длительность одного слова).
                    if nextEnd - cursor > maxCueSeconds { break }
                    last += 1
                    candidateEnd = nextEnd
                }
                if last == words.count - 1 { candidateEnd = segment.end }
            } else {
                last = words.count - 1
                candidateEnd = segment.end
            }

            var end = last == words.count - 1
                ? segment.end
                : max(boundaryTime(words[last], words[last + 1]), cursor + minCueSeconds)
            // следующему куску тоже оставляем не меньше минимальной длительности
            end = min(max(end, cursor + minCueSeconds), max(cursor + minCueSeconds, segment.end - minCueSeconds))
            end = min(end, candidateEnd)
            guard end > cursor else { break }

            let slice = Array(words[index...last])
            guard let fragment = fragmentText(of: slice, from: segment) else { return [segment] }
            pieces.append(copiedCue(
                segment,
                start: cursor,
                end: end,
                text: fragment,
                words: slice))
            cursor = end
            index = last + 1
        }
        // Резать было нечем (слова не раскладываются на фрагменты текста) — оставляем кью
        guard pieces.count > 1 else { return [segment] }
        return pieces
    }

    /// Кью без пословных таймингов (SRT/VTT-сайкар, кривой JSON) длиннее коридора режем
    /// по символам текста: хронометраж делится пропорционально длине кусков, текст
    /// сохраняется дословно и целиком. Это оценка, а не замер — других данных у такой
    /// кью нет, а 72-секундный субтитр из 12 токенов физически нечитаем.
    private static func splitWordlessCue(
        _ segment: TranscriptSegment,
        maxCueSeconds: Double
    ) -> [TranscriptSegment] {
        let characters = Array(segment.text)
        let total = characters.count
        let duration = cueDuration(segment)
        guard total > 1, duration > maxCueSeconds else { return [segment] }

        let maxCharsPerPiece = max(1, Int(Double(total) * maxCueSeconds / duration))
        var pieces: [TranscriptSegment] = []
        var pieceStart = 0
        var cut = 0            // куда можно резать: сразу после пробела
        var lastBoundary = 0   // index+1 последнего пробела в текущем куске
        while cut < total {
            let limit = min(total, pieceStart + maxCharsPerPiece)
            while cut < limit {
                if characters[cut].isWhitespace { lastBoundary = cut + 1 }
                cut += 1
            }
            let end = lastBoundary > pieceStart ? lastBoundary : min(limit, total)
            guard end > pieceStart else { break }
            let from = Double(pieceStart) / Double(total) * duration + segment.start
            let to = Double(end) / Double(total) * duration + segment.start
            pieces.append(copiedCue(
                segment,
                start: from,
                end: max(to, from),
                text: String(characters[pieceStart..<end]),
                words: []))
            pieceStart = end
            lastBoundary = end
            cut = end
        }
        guard pieces.count > 1 else { return [segment] }
        return pieces
    }

    /// Обрезка кью по чернилам её же слов, потом нарезка на куски не длиннее коридора.
    /// Кусок получает ГРАНИЦЫ СВОИХ СЛОВ, а не разделительную черту между словами:
    /// тишина между кусками остаётся тишиной и больше не числится речью в гейтах.
    private static func trimCuesToInk(
        _ segments: [TranscriptSegment],
        maxCueSeconds: Double,
        minCueSeconds: Double
    ) -> (segments: [TranscriptSegment], trimmed: Int, split: Int) {
        var result: [TranscriptSegment] = []
        result.reserveCapacity(segments.count)
        var trimmed = 0
        var split = 0
        for segment in segments {
            let capped = capWordEnds(segment.words)
            guard let first = capped.first, let last = capped.last else {
                result.append(segment)
                continue
            }
            // Чернила считаем по ЗАКЭЙПЕННЫМ словам: окно из сырых `words` никогда не
            // сжимается, потому что размытое DTW-слово дотягивает правый край ровно до
            // конца кью. На живом кеше так стояло три кью по 39.67–72.25 с: тишина
            // внутри них считалась речью, и молчаливый клип проходил гейт покрытия.
            let lower = max(segment.start, first.start - inkLeadSeconds)
            let upper = min(segment.end, max(last.end + inkTrailSeconds, lower))
            let inked = copiedCue(segment, start: lower, end: upper, text: segment.text, words: capped)
            let pieces = splitInk(inked, maxCueSeconds: maxCueSeconds, minCueSeconds: minCueSeconds)
            if pieces.count == 1 {
                if pieces[0] != segment { trimmed += 1 }
                result.append(pieces[0])
            } else {
                // «резка» обязана считать НОВЫЕ кью, а не тронутую родительскую: иначе
                // 27-секундный кусок, нарезанный на четыре, отчитывается как «чернила 1,
                // резка 0», и число строк в логе не сходится с числом титров на экране.
                trimmed += 1
                split += pieces.count - 1
                result.append(contentsOf: pieces)
            }
        }
        return (result, trimmed, split)
    }

    /// Группировка слов по чернилам: кусок кончается там, где кончается его последнее слово
    /// (+ договорка), а не там, где начинается следующее. Резка отменяется целиком, если
    /// текст хотя бы одного куска не находится в родительской реплике.
    private static func splitInk(
        _ segment: TranscriptSegment,
        maxCueSeconds: Double,
        minCueSeconds: Double
    ) -> [TranscriptSegment] {
        let words = segment.words
        guard words.count >= 2 else { return [segment] }

        var groups: [[WordTimestamp]] = []
        var bucket: [WordTimestamp] = [words[0]]
        for index in 1..<words.count {
            let startOfBucket = bucket[0].start - inkLeadSeconds
            if words[index].end + inkTrailSeconds - startOfBucket > maxCueSeconds {
                groups.append(bucket)
                bucket = [words[index]]
            } else {
                bucket.append(words[index])
            }
        }
        groups.append(bucket)
        guard groups.count > 1 else { return [segment] }

        var pieces: [TranscriptSegment] = []
        pieces.reserveCapacity(groups.count)
        for (position, group) in groups.enumerated() {
            guard let fragment = fragmentText(of: group, from: segment) else { return [segment] }
            let start = max(segment.start, group[0].start - inkLeadSeconds)
            var end = min(segment.end, group[group.count - 1].end + inkTrailSeconds)
            if position + 1 < groups.count {
                // соседнее слово начинается раньше нашей договорки — режем по его атаку,
                // иначе куски перекроются и монотонность сдвинет старт позднего
                let nextStart = max(segment.start, groups[position + 1][0].start - inkLeadSeconds)
                end = min(end, max(start + minCueSeconds, nextStart))
            }
            guard end > start else { continue }
            pieces.append(copiedCue(segment, start: start, end: end, text: fragment, words: group))
        }
        guard pieces.count > 1 else { return [segment] }
        return pieces
    }

    /// Обрезка размазанных DTW слов. Конец слова не уходит в прошлое относительно
    /// предыдущего слова и не лезет глубже середины паузы до следующего: дальше — только
    /// тишина, а тишину речи приписывать нельзя.
    private static func capWordEnds(_ words: [WordTimestamp]) -> [WordTimestamp] {
        var result: [WordTimestamp] = []
        result.reserveCapacity(words.count)
        var previousEnd = -Double.greatestFiniteMagnitude
        for (index, word) in words.enumerated() {
            var end = min(word.end, word.start + maxWordSeconds)
            if index + 1 < words.count {
                // Слово не имеет права лезть в старт следующего — но и терять свои реальные
                // миллисекунды оно не должно: прежняя середина МЕЖДУ СТАРТАМИ резала каждое
                // слово плотной реплики почти вдвое и занижала чернила всей кью.
                end = min(end, words[index + 1].start)
            }
            end = max(end, min(word.end, max(word.start, previousEnd)))
            previousEnd = end
            result.append(WordTimestamp(word: word.word, start: word.start, end: end))
        }
        return result
    }

    /// Есть ли в кью слово длиннее физического предела — признак размазанной тишины.
    private static func hasBlurredWord(_ segment: TranscriptSegment) -> Bool {
        segment.words.contains { $0.end - $0.start > maxWordSeconds }
    }

    /// Кью торчит за свои чернила: старт раньше первого слова или хвост дольше
    /// последнего + договорка. Именно это превращало молчание в «покрытие речью».
    private static func inkLeavesSilence(_ segment: TranscriptSegment) -> Bool {
        guard let first = segment.words.first, let last = segment.words.last else { return false }
        return segment.start < first.start - inkLeadSeconds || segment.end > last.end + inkTrailSeconds
    }

    /// Ширина чернил кью (её слов с pads), клампнутая в саму кью.
    private static func inkSpan(_ segment: TranscriptSegment) -> Double {
        guard let first = segment.words.first, let last = segment.words.last else { return 0 }
        let lower = max(segment.start, first.start - inkLeadSeconds)
        let upper = min(segment.end, last.end + inkTrailSeconds)
        return max(0, upper - lower)
    }

    /// Склейка крошечных кью с соседом ИЗ ТОГО ЖЕ окна WhisperKit. Вперёд склеиваем только
    /// когда назад нельзя; если ни один сосед не из этого окна (одинокий микро-обрывок
    /// в тишине), кью остаётся — раздуть её до минимума значило бы соврать про речь,
    /// а склеить с дальним соседом — получить кью на полминуты.
    private static func mergeTinyCues(
        _ segments: [TranscriptSegment],
        maxCueSeconds: Double,
        minCueSeconds: Double
    ) -> (segments: [TranscriptSegment], merged: Int, expanded: Int) {
        var result: [TranscriptSegment] = []
        result.reserveCapacity(segments.count)
        var merged = 0
        var expanded = 0
        var index = 0
        while index < segments.count {
            let cue = segments[index]
            if cueDuration(cue) < minCueSeconds {
                // 1) доклеиваем к предыдущей кью того же окна
                if let previous = result.last,
                   inSameWindow(previous, cue),
                   cueSpan(previous, cue) <= maxCueSeconds {
                    result[result.count - 1] = mergedCue(previous, cue)
                    merged += 1
                    index += 1
                    continue
                }
                // 2) иначе клеим вперёд, по тому же окну
                if index + 1 < segments.count,
                   let next = segments[safe: index + 1],
                   inSameWindow(cue, next),
                   cueSpan(cue, next) <= maxCueSeconds {
                    var combined = mergedCue(cue, next)
                    index += 2
                    merged += 1
                    while index < segments.count,
                          cueDuration(combined) < minCueSeconds,
                          let follower = segments[safe: index],
                          inSameWindow(combined, follower),
                          cueSpan(combined, follower) <= maxCueSeconds {
                        combined = mergedCue(combined, follower)
                        index += 1
                        merged += 1
                    }
                    result.append(combined)
                    continue
                }
                // 3) одинокий обрывок в тишине: растягиваем показ до минимума коридора,
                // но не дальше старта следующего кью
                let stretched = stretched(cue, to: minCueSeconds, next: segments[safe: index + 1])
                if stretched != cue {
                    result.append(stretched)
                    expanded += 1
                    index += 1
                    continue
                }
            }
            result.append(cue)
            index += 1
        }
        return (result, merged, expanded)
    }

    /// Показ микро-кью невозможно прочитать: растягиваем её до `minimum` секунд, не создавая
    /// наложений. Дорогой ценой — эти доли секунды тишины будут засчитаны в покрытие речью;
    /// на живом фильме это единицы десятых долей на всю плёнку.
    private static func stretched(
        _ segment: TranscriptSegment,
        to minimum: Double,
        next: TranscriptSegment?
    ) -> TranscriptSegment {
        let desired = segment.start + minimum
        let limit = next?.start ?? desired
        let end = min(desired, max(limit, segment.end))
        guard end > segment.end else { return segment }
        return copiedCue(segment, start: segment.start, end: end, text: segment.text, words: segment.words)
    }

    /// Пересечения кью превращаем в монотонный ряд: старт поздней кью сдвигаем в конец
    /// ранней. Кью, целиком лежащую внутри предыдущей, не трогаем — сдвигал бы её
    /// тайминги было бы враньём, а удаление ломало бы текст.
    private static func makeMonotonic(_ segments: [TranscriptSegment]) -> (segments: [TranscriptSegment], monotonized: Int) {
        var result: [TranscriptSegment] = []
        result.reserveCapacity(segments.count)
        var monotonized = 0
        var previousEnd = -Double.greatestFiniteMagnitude
        for segment in segments {
            var start = segment.start
            var end = segment.end
            if start < previousEnd, end > previousEnd {
                start = previousEnd
                monotonized += 1
            }
            end = max(end, start)
            if start != segment.start || end != segment.end {
                result.append(copiedCue(segment, start: start, end: end, text: segment.text, words: segment.words))
            } else {
                result.append(segment)
            }
            previousEnd = max(previousEnd, end)
        }
        return (result, monotonized)
    }

    // MARK: - Private: мелочь

    /// Граница между соседними словами: середина между концом одного и началом следующего
    private static func boundaryTime(_ previous: WordTimestamp, _ next: WordTimestamp) -> Double {
        (previous.end + next.start) / 2.0
    }

    /// Общая кью из двух соседних: тексты склеиваются через пробел, `words` конкатенируются,
    /// вероятности достаются более длинной кью (короткая — DTW-артефакт, ей доверять нельзя)
    private static func mergedCue(_ first: TranscriptSegment, _ second: TranscriptSegment) -> TranscriptSegment {
        let (earlier, later) = first.start <= second.start ? (first, second) : (second, first)
        let dominant = cueDuration(earlier) >= cueDuration(later) ? earlier : later
        let start = earlier.start
        let end = max(earlier.end, later.end)
        let parts = [earlier.text.trimmed, later.text.trimmed].filter { !$0.isEmpty }
        return TranscriptSegment(
            start: start,
            end: max(end, start),
            text: parts.joined(separator: " "),
            words: earlier.words + later.words,
            avgLogprob: dominant.avgLogprob,
            noSpeechProb: dominant.noSpeechProb)
    }

    /// Копия кью с новыми таймингами/текстом/словами (поля вероятностей наследуются)
    private static func copiedCue(
        _ segment: TranscriptSegment,
        start: Double,
        end: Double,
        text: String,
        words: [WordTimestamp]
    ) -> TranscriptSegment {
        TranscriptSegment(
            start: start,
            end: end,
            text: text,
            words: words,
            avgLogprob: segment.avgLogprob,
            noSpeechProb: segment.noSpeechProb)
    }

    /// Текст куска = склейка его слов, НО только если эта склейка реально является/// фрагментом текста родительской кью. Токены WhisperKit несут свои пробелы и знаки
    /// препинания (« Анна», « Петровна,'), поэтому склейка без разделителя воспроизводит
    /// исходную реплику; токены без пробелов восстанавливаются через пробел. Если ни один
    /// вариант не находится — резать нельзя (`nil`): иначе кусок получает реконструкцию по
    /// токенам, а это уже правка текста реплики, которую контракт ремонта запрещает.
    private static func fragmentText(of words: [WordTimestamp], from parent: TranscriptSegment) -> String? {
        let glued = collapsed(words.map(\.word).joined())
        let spaced = collapsed(words.map { $0.word.trimmed }.filter { !$0.isEmpty }.joined(separator: " "))
        let haystack = collapsed(parent.text)
        if !glued.isEmpty, haystack.range(of: glued) != nil { return glued }
        if !spaced.isEmpty, haystack.range(of: spaced) != nil { return spaced }
        return nil
    }

    /// Пробельные цепочки свёрнуты в один пробел: сравнение фрагментов текста не должно
    /// зависеть от того, сколько пробелов оставил WhisperKit между токенами
    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Суммарная длительность двух кью после склейки: не даёт раздуть кью выше коридора
    private static func cueSpan(_ a: TranscriptSegment, _ b: TranscriptSegment) -> Double {
        let start = min(a.start, b.start)
        let end = max(a.end, b.end)
        return max(0, end - start)
    }

    /// Оба кью начинаются в одном и том же 30-секундном окне WhisperKit
    private static func inSameWindow(_ a: TranscriptSegment, _ b: TranscriptSegment) -> Bool {
        floor(a.start / whisperWindowSeconds) == floor(b.start / whisperWindowSeconds)
    }

    private static func sameTiming(_ lhs: [TranscriptSegment], _ rhs: [TranscriptSegment]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { left, right in
            left.start == right.start && left.end == right.end && left.text == right.text
        }
    }

    private static func countGaps(_ segments: [TranscriptSegment], over seconds: Double) -> Int {
        let sorted = segments.sorted { $0.start < $1.start }
        var gaps = 0
        var previousEnd: Double?
        for segment in sorted {
            if let end = previousEnd, segment.start - end > seconds {
                gaps += 1
            }
            previousEnd = max(previousEnd ?? segment.end, segment.end)
        }
        return gaps
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2.0
        }
        return values[middle]
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}

private extension Array {
    /// Безопасный доступ по индексу: слияние кью смотрит на соседа, которого может не быть
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
