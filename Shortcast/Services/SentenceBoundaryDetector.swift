import Foundation

// MARK: - SentenceBoundaryDetecting Protocol

/// Protocol for snapping cinema and clip cuts to natural speech and sentence boundaries (SOLID: SRP/DIP).
protocol SentenceBoundaryDetecting: Sendable {
    /// Snaps a timestamp to the start of the enclosing or closest sentence, applying head padding.
    func snapToSentenceStart(timestamp: Double, in segments: [TranscriptSegment]) -> Double

    /// Snaps a timestamp to the end of the enclosing or closest sentence, applying tail padding.
    func snapToSentenceEnd(timestamp: Double, maxAllowedDuration: Double, in segments: [TranscriptSegment]) -> Double

    /// Refines a scene boundary so both start and end align with complete sentences,
    /// guaranteeing no mid-sentence cuts even when constrained by `maxAllowedDuration`.
    func refineSceneBoundary(range: TimeSegment, maxAllowedDuration: Double, in segments: [TranscriptSegment]) -> TimeSegment

    /// Searches backwards for the latest completed sentence ending before `before`.
    func findPreviousSentenceEnd(before: Double, in segments: [TranscriptSegment]) -> Double?
}

// MARK: - SentenceBoundaryDetector Implementation

/// Concrete implementation of `SentenceBoundaryDetecting`.
/// Detects punctuation (`.`, `!`, `?`, `…`), significant speech pauses (>= 1.0s),
/// and respects audio room tone and consonant attack buffers.
struct SentenceBoundaryDetector: SentenceBoundaryDetecting {

    static let defaultHeadPadding: Double = 0.20
    static let defaultTailPadding: Double = 0.45
    static let defaultMinSegmentDuration: Double = 10.0
    static let defaultMaxShortsDuration: Double = 58.0
    static let defaultPauseThreshold: Double = 1.0
    /// 0 = рост конца ограничен только `maxAllowedDuration` (историческое поведение шортсов)
    static let defaultMaxExtensionSeconds: Double = 0

    let headPadding: Double
    let tailPadding: Double
    let minSegmentDuration: Double
    let maxShortsDuration: Double
    let pauseThreshold: Double
    /// Потолки роста конца клипа при привязке к границе предложения, секунды ОТ СЫРОГО КОНЦА
    /// диапазона (0 = предел не действует). В longform `maxAllowedDuration` равен
    /// `targetDuration × 2.2` ≈ 132с, то есть привязка имела право утащить клип на две
    /// минуты вперёд — ровно так рождались 104.8с @14% речи. Этот кап отдельный от
    /// `maxAllowedDuration` и ограничивает именно смещение границы.
    let maxExtensionSeconds: Double

    init(
        headPadding: Double = defaultHeadPadding,
        tailPadding: Double = defaultTailPadding,
        minSegmentDuration: Double = defaultMinSegmentDuration,
        maxShortsDuration: Double = defaultMaxShortsDuration,
        pauseThreshold: Double = defaultPauseThreshold,
        maxExtensionSeconds: Double = defaultMaxExtensionSeconds
    ) {
        self.headPadding = headPadding
        self.tailPadding = tailPadding
        self.minSegmentDuration = minSegmentDuration
        self.maxShortsDuration = maxShortsDuration
        self.pauseThreshold = pauseThreshold
        self.maxExtensionSeconds = maxExtensionSeconds
    }

    // MARK: - Detected Sentence Model

    struct DetectedSentence: Sendable, Equatable {
        let start: Double
        let end: Double
        let text: String
        let isTerminal: Bool

        init(start: Double, end: Double, text: String, isTerminal: Bool) {
            self.start = start
            self.end = end
            self.text = text
            self.isTerminal = isTerminal
        }
    }

    private struct SpeechItem {
        let start: Double
        let end: Double
        let text: String
    }

    // MARK: - Punctuation & Boundary Detection

    /// Returns true if the text ends with terminal sentence punctuation (. ! ? … ...).
    static func hasTerminalPunctuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Strip closing quotes, brackets, and typographic marks: " ' ) ] } » ” ’ ›
        let closingCharacters = CharacterSet(charactersIn: "\"')]}»”’›")
        let stripped = trimmed.trimmingCharacters(in: closingCharacters)
        guard !stripped.isEmpty else { return false }

        if stripped.hasSuffix("...") || stripped.hasSuffix("…") {
            return true
        }
        if let last = stripped.last, last == "." || last == "!" || last == "?" {
            return true
        }
        return false
    }

    /// Aggregates transcript segments or word-level timings into coherent sentences.
    func detectSentences(in segments: [TranscriptSegment]) -> [DetectedSentence] {
        guard !segments.isEmpty else { return [] }

        var items: [SpeechItem] = []
        for seg in segments {
            if !seg.words.isEmpty {
                for w in seg.words {
                    let trimmedWord = w.word.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedWord.isEmpty {
                        items.append(SpeechItem(start: w.start, end: w.end, text: trimmedWord))
                    }
                }
            } else {
                let trimmedText = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedText.isEmpty {
                    items.append(SpeechItem(start: seg.start, end: seg.end, text: trimmedText))
                }
            }
        }
        guard !items.isEmpty else { return [] }

        var sentences: [DetectedSentence] = []
        var currentSentenceStartIndex: Int = 0

        for i in 0..<items.count {
            let item = items[i]
            let hasTerminal = Self.hasTerminalPunctuation(item.text)
            let isLast = (i == items.count - 1)
            let hasPause: Bool
            if !isLast {
                let gap = items[i + 1].start - item.end
                hasPause = gap >= pauseThreshold
            } else {
                hasPause = false
            }

            if hasTerminal || hasPause || isLast {
                let sentenceStart = items[currentSentenceStartIndex].start
                let sentenceEnd = item.end
                let sentenceWords = items[currentSentenceStartIndex...i].map(\.text)
                let sentenceText = sentenceWords.joined(separator: " ")
                sentences.append(DetectedSentence(
                    start: sentenceStart,
                    end: sentenceEnd,
                    text: sentenceText,
                    isTerminal: hasTerminal || isLast
                ))
                currentSentenceStartIndex = i + 1
            }
        }
        return sentences
    }

    // MARK: - SentenceBoundaryDetecting

    func snapToSentenceStart(timestamp: Double, in segments: [TranscriptSegment]) -> Double {
        let sentences = detectSentences(in: segments)
        return snapToSentenceStart(timestamp: timestamp, sentences: sentences)
    }

    func snapToSentenceEnd(timestamp: Double, maxAllowedDuration: Double, in segments: [TranscriptSegment]) -> Double {
        let sentences = detectSentences(in: segments)
        return snapToSentenceEnd(timestamp: timestamp, maxAllowedDuration: maxAllowedDuration, sentences: sentences)
    }

    func findPreviousSentenceEnd(before: Double, in segments: [TranscriptSegment]) -> Double? {
        let sentences = detectSentences(in: segments)
        return findPreviousSentenceEnd(before: before, sentences: sentences)
    }

    func refineSceneBoundary(
        range: TimeSegment,
        maxAllowedDuration: Double,
        in segments: [TranscriptSegment]
    ) -> TimeSegment {
        let maxLimit = maxAllowedDuration > 0 ? maxAllowedDuration : maxShortsDuration
        let sentences = detectSentences(in: segments)
        let refinedStart = snapToSentenceStart(timestamp: range.start, sentences: sentences)
        var refinedEnd = snapToSentenceEnd(timestamp: range.end, maxAllowedDuration: maxLimit, sentences: sentences)

        // Абсолютный потолок конца и производный от него ПРЕДЕЛ ДЛИТЕЛЬНОСТИ клипа.
        // При maxExtensionSeconds == 0 потолок равен refinedStart + maxLimit, предел совпадает
        // с maxLimit, и весь метод остаётся сегодняшним поведением шортсов байт-в-байт.
        let endCeiling = sceneEndCeiling(refinedStart: refinedStart, rawEnd: range.end, maxLimit: maxLimit)
        let cutLimit = max(0, min(maxLimit, endCeiling - refinedStart))

        // Invariant guard: ensure refinedEnd is strictly after refinedStart
        if refinedEnd <= refinedStart {
            refinedEnd = max(range.end, refinedStart + minSegmentDuration)
        }

        // If refined range exceeds the limit, search backwards for the previous complete sentence ending
        if (refinedEnd - refinedStart) > cutLimit {
            let maxCutPoint = refinedStart + cutLimit
            if let safeEnd = findPreviousSentenceEnd(before: maxCutPoint, sentences: sentences), safeEnd > refinedStart {
                refinedEnd = safeEnd
            } else {
                // Fallback: clamp without exceeding the limit
                refinedEnd = min(refinedEnd, refinedStart + cutLimit)
            }
        }

        // Ensure minimum duration threshold if candidate dialogue allows
        if (refinedEnd - refinedStart) < minSegmentDuration {
            // Ранний ЛЕГАЛЬНЫЙ конец, а не первый в массиве: предложения в массиве стоят
            // по времени, но первый конец, «доходящий до minSegmentDuration», в разреженном
            // фильме живёт в сотнях секунд тишины впереди. Рост не имеет права перелетать предел.
            let extensions = sentences.filter { sentence in
                let candidateEnd = sentence.end + tailPadding
                return (candidateEnd - refinedStart) >= minSegmentDuration && (candidateEnd - refinedStart) <= cutLimit
            }
            if let earliest = extensions.min(by: { $0.end < $1.end }) {
                refinedEnd = earliest.end + tailPadding
            }
        }

        // Повторное применение предела расширения — после капа и после роста. Снап конца на
        // длинное предложение и оба инвариантных стража могли увести конец дальше, чем
        // `сырой конец + maxExtensionSeconds`: клип не имеет права разрастаться в тишину,
        // поэтому отступаем назад на ближайшую легальную границу предложения.
        if maxExtensionSeconds > 0 {
            refinedEnd = clampSceneEnd(refinedEnd, ceiling: endCeiling, refinedStart: refinedStart, sentences: sentences)
        }

        // Final invariant guard
        if refinedEnd <= refinedStart {
            // Вырожденный случай (в диапазоне нет ни одной легальной границы) важнее предела:
            // клип нулевой длительности не смонтировать, а предельная длина всё ещё в maxLimit
            refinedEnd = max(range.end, refinedStart + minSegmentDuration)
        }

        return TimeSegment(start: refinedStart, end: refinedEnd)
    }

    /// Потолок конца клипа: сырой конец + `maxExtensionSeconds`, но никогда не раньше
    /// минимальной длительности (иначе рост к minSegmentDuration был бы нелегален по
    /// построению) и никогда не позже `refinedStart + maxLimit`. `maxExtensionSeconds == 0`
    /// → потолок ровно `refinedStart + maxLimit` (шортсы).
    private func sceneEndCeiling(refinedStart: Double, rawEnd: Double, maxLimit: Double) -> Double {
        let hardMax = refinedStart + maxLimit
        guard maxExtensionSeconds > 0 else { return hardMax }
        let base = max(rawEnd, refinedStart + minSegmentDuration)
        return min(hardMax, base + maxExtensionSeconds)
    }

    /// Отступ конца к потолку: сперва ближайшая легальная граница предложения НЕ позже потолка
    /// (резать посреди фразы запрещено), иначе — жёсткий клэмп.
    private func clampSceneEnd(_ end: Double, ceiling: Double, refinedStart: Double,
                               sentences: [DetectedSentence]) -> Double {
        guard end > ceiling else { return end }
        if let safeEnd = findPreviousSentenceEnd(before: ceiling, sentences: sentences), safeEnd > refinedStart {
            return safeEnd
        }
        return max(ceiling, refinedStart)
    }

    // MARK: - Internal Precomputed Helpers

    func snapToSentenceStart(timestamp: Double, sentences: [DetectedSentence]) -> Double {
        guard !sentences.isEmpty else {
            return max(0.0, timestamp - headPadding)
        }

        // 1. If timestamp is enclosed in a sentence: snap to its start
        if let enclosing = sentences.first(where: { timestamp >= $0.start && timestamp <= $0.end }) {
            let prevEnd = sentences.filter { $0.end < enclosing.start }.map(\.end).max() ?? 0.0
            let desired = max(0.0, enclosing.start - headPadding)
            return max(desired, prevEnd > 0 ? (prevEnd + 0.15) : 0.0)
        }

        // 2. If timestamp is before all sentences: snap to the first sentence start
        if let first = sentences.first, timestamp < first.start {
            return max(0.0, first.start - headPadding)
        }

        // 3. If timestamp is after all sentences: keep timestamp minus headPadding
        if let last = sentences.last, timestamp > last.end {
            return max(0.0, timestamp - headPadding)
        }

        // 4. In a pause between sentences: find the closest sentence start
        let closest = sentences.min(by: {
            abs(timestamp - $0.start) < abs(timestamp - $1.start)
        })
        if let closest = closest {
            let prevEnd = sentences.filter { $0.end < closest.start }.map(\.end).max() ?? 0.0
            let desired = max(0.0, closest.start - headPadding)
            return max(desired, prevEnd > 0 ? (prevEnd + 0.15) : 0.0)
        }

        return max(0.0, timestamp - headPadding)
    }

    func snapToSentenceEnd(timestamp: Double, maxAllowedDuration: Double, sentences: [DetectedSentence]) -> Double {
        guard !sentences.isEmpty else {
            return timestamp + tailPadding
        }

        // 1. If timestamp is enclosed in a sentence: snap to its end with tail padding
        if let enclosing = sentences.first(where: { timestamp >= $0.start && timestamp <= $0.end }) {
            return enclosing.end + tailPadding
        }

        // 2. If timestamp is before all sentences: keep timestamp plus tailPadding
        if let first = sentences.first, timestamp < first.start {
            return timestamp + tailPadding
        }

        // 3. If timestamp is after all sentences: keep timestamp plus tailPadding (avoid jumping back to earlier dialogue)
        if let last = sentences.last, timestamp > last.end {
            return timestamp + tailPadding
        }

        // 4. In a pause between sentences: find closest sentence by end timestamp
        let closest = sentences.min(by: {
            abs(timestamp - $0.end) < abs(timestamp - $1.end)
        })
        if let closest = closest {
            return closest.end + tailPadding
        }

        return timestamp + tailPadding
    }

    func findPreviousSentenceEnd(before: Double, sentences: [DetectedSentence]) -> Double? {
        let candidates = sentences.compactMap { s -> Double? in
            let endWithPadding = s.end + tailPadding
            return endWithPadding <= (before + 0.001) ? endWithPadding : nil
        }
        return candidates.max()
    }
}
