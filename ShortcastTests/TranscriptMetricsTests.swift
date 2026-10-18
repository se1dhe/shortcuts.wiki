import Testing
import Foundation
@testable import Shortcast

@Suite("Transcript Metrics Tests")
struct TranscriptMetricsTests {

    /// Кью с пословными таймингами (токены WhisperKit несут свой пробел и пунктуацию)
    private func cue(_ start: Double, _ end: Double, _ text: String, _ words: [WordTimestamp] = []) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text, words: words)
    }

    private func word(_ token: String, _ start: Double, _ end: Double) -> WordTimestamp {
        WordTimestamp(word: token, start: start, end: end)
    }

    /// Реплика из слов, разложенных по таймингам: текст = та же склейка слов через пробел
    private func speechCue(start: Double, seconds: Double, words: [String]) -> TranscriptSegment {
        let step = seconds / Double(words.count)
        let timings = words.enumerated().map { index, token in
            word(token, start + Double(index) * step, start + Double(index) * step + step * 0.8)
        }
        return cue(start, start + seconds, words.joined(separator: " "), timings)
    }

    /// Мультимножество токенов текста: по нему проверяем, что тексты не переписаны
    private func tokenCounts(_ segments: [TranscriptSegment]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for segment in segments {
            for token in segment.text.split(whereSeparator: { $0.isWhitespace }) {
                counts[String(token), default: 0] += 1
            }
        }
        return counts
    }

    // MARK: - Покрытие речью

    @Test("покрытие интервала речью — сумма пересечений кью с интервал")
    func testCoverageIsIntersectionSum() {
        let segments = [cue(0, 5, "раз"), cue(6, 10, "два")]
        // 5с + 4с на 10-секундном интервале
        #expect(TranscriptMetrics.coverage(segments: segments, in: 0...10) == 0.9)
        // частичное пересечение с обоих концов: 3с + 1с на 5с
        #expect(TranscriptMetrics.coverage(segments: segments, in: 2...7) == 0.8)
        // ни одного пересечения
        #expect(TranscriptMetrics.coverage(segments: segments, in: 20...30) == 0)
        // пустой интервал — 0, как и «разреженное» окно в EssayDirectorService
        #expect(TranscriptMetrics.coverage(segments: segments, in: 5...5) == 0)
        // накладывающиеся кью не дают coverage > 1
        #expect(TranscriptMetrics.coverage(segments: [cue(0, 5, "раз"), cue(3, 10, "два")], in: 0...6) == 1.0)
        #expect(TranscriptMetrics.coverage(segments: [], in: 0...10) == 0)
    }

    @Test("счёт слов внутри интервала идёт по середине слова, без words — по токенам")
    func testWordCountUsesWordMidpoints() {
        let segment = cue(
            0, 6, "Раз два три",
            [word(" Раз", 0, 1), word(" два", 1, 2), word(" три", 5, 6)])
        let segments = [segment]
        // середина слова 0.5 и 1.5 попадает в 0...2, середина 5.5 — нет
        #expect(TranscriptMetrics.wordCount(segments: segments, in: 0...2) == 2)
        #expect(TranscriptMetrics.wordCount(segments: segments, in: 0...1) == 1)
        #expect(TranscriptMetrics.wordCount(segments: segments, in: 0...6) == 3)
        #expect(TranscriptMetrics.wordCount(segments: segments, in: 6...12) == 0)

        // SRT-сайдкар без слов: считаем токены реплики, пересекающей интервал
        let wordless = cue(10, 14, "четыре слова тут ещё")
        #expect(TranscriptMetrics.wordCount(segments: [wordless], in: 8...16) == 4)
        #expect(TranscriptMetrics.wordCount(segments: [wordless], in: 20...30) == 0)
    }

    @Test("тихое окно определяется по покрытию речью, а не по соседству титров")
    func testQuietWindowUsesCoverage() {
        let speech = stride(from: 0.0, through: 56.0, by: 8.0).map {
            cue($0, $0 + 4.0, "Плотная речь в кадре без пауз.")
        }
        let nameList = cue(9_000, 9_003, "Райан Гослинг Дейв Батиста")
        let tail = speech + [nameList]
        // хвост фильма: речь не покрывает и 10% окна ±30с
        #expect(TranscriptMetrics.isInQuietWindow(nameList, among: tail) == true)
        // обычная реплика в плотной сцене — не тихое окно
        #expect(TranscriptMetrics.isInQuietWindow(speech[0], among: tail) == false)
    }

    // MARK: - Ремонт таймингов

    @Test("нормализация кью не переписывает тексты и режет 27-секундный кусок")
    func testNormalizeTimingsSplitsLongCueWithoutRewritingText() {
        // живой дефект: одна кью на 27.68 с, державшая на экране горстку схлопнутых слов
        let tokens = (1...12).map { "слово\($0)" }
        let long = speechCue(start: 100, seconds: 27.68, words: tokens)
        let other = cue(200, 204, "Тишина в зале была оглушительной.")
        let input = [long, other]

        let result = TranscriptMetrics.normalizeTimings(input)

        #expect(result.repairs.split >= 3)
        // ни одной кью длиннее коридора не осталось
        #expect(result.segments.allSatisfy { TranscriptMetrics.cueDuration($0) <= TranscriptMetrics.maxCueSeconds })
        // хронометраж сцены не изменился: первый кусок начинается там же, последний там же и кончается
        #expect(result.segments.first?.start == long.start)
        #expect(result.segments.dropLast().last?.end == long.end)
        // ТЕКСТЫ НЕ ПЕРЕПИСАНЫ: мультимножество слов то же, куски — подряд идущие фрагменты
        #expect(tokenCounts(result.segments) == tokenCounts(input))
        let rejoined = result.segments.dropLast().map(\.text).joined(separator: " ")
        #expect(rejoined.split(whereSeparator: { $0.isWhitespace }).count == tokens.count)
        for piece in result.segments.dropLast() {
            #expect(long.text.contains(piece.text))
        }
        // соседняя кью без дефектов не тронута
        #expect(result.segments.last?.text == other.text)
        #expect(result.segments.last?.start == other.start)
        #expect(result.segments.last?.end == other.end)
    }

    @Test("склейка крошечных DTW-артефактов меньше 0.3с")
    func testNormalizeTimingsMergesSubMinimumCues() {
        // 0.02с из схлопнутого DTW-окна: текст есть, времени нет
        let tiny = cue(10.0, 10.02, "Да.", [word(" Да.", 10.0, 10.01)])
        let neighbour = cue(10.4, 13.0, "Я тоже так думаю.")
        let otherWindow = cue(200.0, 203.0, "Реплика из другого окна Whisper.")

        let result = TranscriptMetrics.normalizeTimings([tiny, neighbour, otherWindow])

        #expect(result.repairs.merged == 1)
        #expect(result.segments.count == 2)
        let merged = result.segments[0]
        #expect(merged.start == 10.0)
        #expect(merged.end == 13.0)
        #expect(TranscriptMetrics.cueDuration(merged) >= TranscriptMetrics.minCueSeconds)
        // тексты склеиваются, ничего не теряется и не придумывается
        #expect(merged.text == "Да. Я тоже так думаю.")
        #expect(merged.words == tiny.words + neighbour.words)
        // соседа из другого 30-секундного окна не приклеиваем
        #expect(result.segments[1].text == otherWindow.text)
        #expect(result.segments[1].start == otherWindow.start)
    }

    @Test("пересечения кью разводятся в монотонный ряд")
    func testNormalizeTimingsMakesCuesMonotonic() {
        // длинная кью (>8с) запускает ремонт; следующая налезает на неё — классика DTW
        let long = speechCue(start: 0, seconds: 12, words: ["раз", "два", "три", "четыре", "пять", "шесть"])
        let overlapping = cue(10, 14, "этот текст пересекает предыдущую реплику")

        let result = TranscriptMetrics.normalizeTimings([long, overlapping])

        #expect(result.repairs.monotonized >= 1)
        // старт поздней кью сдвинут в конец ранней, её собственный конец и текст целы
        let pieces = result.segments
        zip(pieces, pieces.dropFirst()).forEach { previous, next in
            #expect(next.start >= previous.end)
        }
        let moved = pieces.last { $0.text == overlapping.text }
        #expect(moved?.end == overlapping.end)
        #expect(moved != nil)
        #expect(tokenCounts(pieces) == tokenCounts([long, overlapping]))
    }

    @Test("нормализация идемпотентна и не трогает транскрипт без дефектов")
    func testNormalizeTimingsIsIdempotentAndSkipsCleanInput() {
        // порог срабатывания — кью > 8с или < 0.3с; без них вход отдаётся нетронутым
        let clean = [cue(0, 4, "Первая реплика сцены."), cue(5, 8, "Вторая реплика сцены.")]
        #expect(TranscriptMetrics.needsTimingRepair(clean) == false)
        let untouched = TranscriptMetrics.normalizeTimings(clean)
        #expect(untouched.segments == clean)
        #expect(untouched.repairs.split == 0)
        #expect(untouched.repairs.merged == 0)
        #expect(untouched.repairs.monotonized == 0)

        // дефектный вход: микро-кью того же окна + длинная кью со словами
        let defective = clean + [
            cue(8.2, 8.22, "Да."),
            speechCue(start: 100, seconds: 12, words: ["раз", "два", "три", "четыре", "пять", "шесть"]),
        ]
        let first = TranscriptMetrics.normalizeTimings(defective)
        #expect(first.repairs.split >= 1)
        #expect(first.repairs.merged == 1)
        #expect(TranscriptMetrics.needsTimingRepair(first.segments) == false)

        // второй проход на уже починенном входе не меняет ни кью, ни счётчики
        let second = TranscriptMetrics.normalizeTimings(first.segments)
        #expect(second.segments == first.segments)
        #expect(second.repairs.split == 0)
        #expect(second.repairs.merged == 0)
        #expect(second.repairs.monotonized == 0)
    }

    @Test("размазанное DTW-слово обрезает кью по чернилам, и тишина перестаёт быть речью")
    func testInkTrimRemovesSilenceClaimedAsSpeech() {
        // Живой замер кеша: токен « не» длился 18.60 с. DTW дотягивает последнее слово
        // реплики через весь следующий пропуск, и эта тишина считается речью — именно так
        // молчаливый клип на 124.8 с проходил гейт «в окне есть диалог».
        let blurred = cue(
            100, 118.6, "Он не пришел?",
            [word("Он ", 100.0, 100.4), word("не ", 100.4, 100.6), word(" пришел?", 100.6, 118.6)])
        // Чернила уже считают правду даже до ремонта: интервал кью врал 18.6с «речи» там,
        // где словесные чернила дают ~4.3с. Ремонт нужен не покрытию, а самомy интервалу.
        #expect(TranscriptMetrics.coverage(segments: [blurred], in: 100...118.6) < 0.3)

        let result = TranscriptMetrics.normalizeTimings([blurred])

        #expect(result.repairs.trimmed >= 1)
        let repaired = result.segments[0]
        // Кью обязана кончаться на договаривающем запасе от РЕАЛЬНОГО конца слова,
        // а не там, где DTW дотянул хвост: 100.6 + 3.0 (кап слова) + 0.7 (договорка)
        #expect(repaired.end <= 104.4)
        #expect(repaired.start == 100)
        #expect(repaired.text == blurred.text)
        // Тишина больше не записана как речь: покрытие того же интервала упало
        let coverage = TranscriptMetrics.coverage(segments: result.segments, in: 100...118.6)
        #expect(coverage < 0.4)
        // слова тоже починены: ни одного длиннее физического предела
        #expect(repaired.words.allSatisfy { $0.end - $0.start <= TranscriptMetrics.maxWordSeconds })
        // и ремонт идемпотентен: повторный проход ничего не находит
        #expect(TranscriptMetrics.needsTimingRepair(result.segments) == false)
        #expect(TranscriptMetrics.normalizeTimings(result.segments).repairs.isEmpty)
    }

    @Test("одинокий микро-обрывок в тишине растягивается до минимума коридора")
    func testLonelyMicroCueIsExpandedToReadMinimum() {
        // Склеить не с чем: следующий кью из другого окна Whisper, а показ на 0.02 с
        // физически нечитаем. Растяжка — единственная честная операция, и она обязана
        // остаться в своих числах (expanded), а не превратиться в merged-полуминуту.
        let lonely = cue(10.0, 10.02, "Да.", [word("Да.", 10.0, 10.01)])
        let otherWindow = cue(40.0, 44.0, "Реплика из следующего окна.")

        let result = TranscriptMetrics.normalizeTimings([lonely, otherWindow])

        #expect(result.repairs.merged == 0)
        #expect(result.repairs.expanded == 1)
        #expect(result.segments.count == 2)
        let stretched = result.segments[0]
        #expect(stretched.start == lonely.start)
        #expect(stretched.end >= lonely.start + TranscriptMetrics.minCueSeconds)
        #expect(stretched.end < otherWindow.start)
        #expect(stretched.text == lonely.text)
    }

    // MARK: - Сводка

    @Test("сводка транскрипта считает числа для одной .notice при загрузке")
    func testSummaryReportsLiveDefectNumbers() {
        let segments = [
            cue(0, 0.2, "Да."),                 // DTW-артефакт: короче 0.3с и короче 0.5с
            cue(1, 2, "Первая."),
            cue(3, 5, "Вторая."),
            cue(30, 60, "Одна кью на полчаса."), // и >8с, и дыра >20с до неё
        ]
        let summary = TranscriptMetrics.summary(of: Transcript(segments: segments, language: "ru"), filmDuration: 100)

        #expect(summary.cueCount == 4)
        #expect(summary.longestCueSeconds == 30)
        #expect(summary.medianCueSeconds == 1.5)
        #expect(summary.shortCueFraction == 0.25)
        #expect(summary.gapsOver20Seconds == 1)
        #expect(summary.outOfRangeCues == 2)
        // 0.2 + 1 + 2 + 30 = 33.2с речи из 100с хронометража
        #expect(summary.speechCoverage == 0.332)

        // строка для лога обязана нести эти числа (деградация должна быть видна в Console.app)
        #expect(summary.logLine.contains("кью 4"))
        #expect(summary.logLine.contains("максимум 30.00с"))
        #expect(summary.logLine.contains("покрытие речью 33%"))
        #expect(summary.logLine.contains("пропуски >20с: 1"))
    }

    @Test("сводка пустого транскрипта не падает и даёт нули")
    func testSummaryOnEmptyTranscript() {
        let summary = TranscriptMetrics.summary(of: Transcript(segments: [], language: nil), filmDuration: 0)
        #expect(summary.cueCount == 0)
        #expect(summary.medianCueSeconds == 0)
        #expect(summary.longestCueSeconds == 0)
        #expect(summary.shortCueFraction == 0)
        #expect(summary.speechCoverage == 0)
        #expect(summary.gapsOver20Seconds == 0)
        #expect(summary.outOfRangeCues == 0)
    }
}
