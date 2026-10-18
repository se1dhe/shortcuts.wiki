import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

/// Кинематографический отрисовщик титров и оверлеев в стиле канала @prrodan,
/// но с фирменной типографикой, шрифтами и стилем Shortcast Cinema (SOLID):
/// 1. Центральное якорное слово концепта (например, "ТЕРПЕНИЕ"):
///    - Постоянно отображается по центру экрана на протяжении всего фильма (opacity 1.0)
///    - Фирменная типографика Shortcast: шрифт Russo One / Bebas Neue, крупный кегль,
///      широкий кинематографический трекинг (kern: 5.0), офф-вайт (#F5F5F7),
///      тонкая контрастная окантовка (-2.8) и глубокая кино-тень (blur 14.0)
/// 2. Плавные синхронные субтитры реплик под концептом:
///    - Располагаются строго под якорным словом по центру
///    - Плавное появление (fade-in 0.10с) и мягкое затухание (fade-out 0.10с) по таймкодам реплик
///    - Фирменный акцент Shortcast: золото (#FFE45C / #F5D020), шрифт Russo One 26pt,
///      четкая обводка (-3.2) и кино-тень
/// 3. Вступительная карточка (Intro Hook, 0.0с – 4.5с):
///    - Золотая линия и короткий философский ТЕЗИС эссе, плавно затухающие к 4.5с.
///      Никаких кавычек и атрибуции фильма: дословная «цитата» на экране врёт зрителю,
///      если её нельзя услышать в фильме (arc.introQuote живёт только в описании YouTube)
/// 4. Субтитры разбиваются по ПОСЛОВНЫМ таймингам транскрипта (`TimedSubtitlePhrase.words`),
///    а не по числу символов, и последний чанк всегда доводится до `phrase.end` —
///    хвост реплики не имеет права пропадать из кадра
///
/// Карточки смены драматургических актов («— ЧАСТЬ II —» + название + таглайн) с экрана
/// УДАЛЕНЫ (вердикт зрителя: вёрстка резала текст посреди слова). `acts` и `actStartTimes`
/// остались в сигнатуре: их читают модель арки, редактор актов и метаданные —
/// в кадр они больше не выводятся.
final class LongformSubtitleRenderer: LongformSubtitleRenderingProtocol, Sendable {

    /// Экранная порция субтитра: не больше слов и не больше символов (кино-ритм Shortcast)
    static let wordChunkMaxWords = 4
    static let wordChunkMaxChars = 34
    /// Потолок длительности одной порции — то же число, что чинит кью в транскрипте
    /// (`TranscriptMetrics.maxCueSeconds`), второй копии числа в проекте нет
    static let maxScreenCueSeconds = TranscriptMetrics.maxCueSeconds
    /// Фраза держится на экране столько после конца последнего слова
    static let wordChunkTailHold: Double = 0.15
    /// Нижний пол длительности экранной порции: короче — зритель не успевает дочитать
    static let minScreenPhraseSeconds: Double = 0.35
    /// Интро-заставка держит кадр до этой отметки: субтитры внутри неё не сжигаем,
    /// а реплику, начавшуюся до неё, включаем сразу после
    static let introCutoffSeconds: Double = 4.5
    static let introResumeSeconds: Double = 4.55

    private let appearance: SubtitleAppearance

    init(appearance: SubtitleAppearance = .cinemaLongform) {
        self.appearance = appearance
    }

    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct] = [],
        actStartTimes: [Double] = [],
        totalDuration: Double = 0.0
    ) async -> CALayer {
        await makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: acts,
            actStartTimes: actStartTimes,
            totalDuration: totalDuration,
            movieTitle: ""
        )
    }

    /// `movieTitle` — общий контракт оверлея (превью, манифест, 13 потребителей ниже по стеку):
    /// в кадр он больше не выводится, атрибуция «— из фильма „…"» ушла вместе с кавычками.
    /// Единственная строка интро-карточки — `introThesis` (см. `resolveIntroLine`).
    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct] = [],
        actStartTimes: [Double] = [],
        totalDuration: Double = 0.0,
        movieTitle: String,
        introThesis: String? = nil
    ) async -> CALayer {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: renderSize)
        rootLayer.isGeometryFlipped = false

        let calculatedTotalDuration = max(totalDuration, timedPhrases.last?.end ?? 300.0)

        // 1. Центральное якорное слово концепта (висит весь фильм, плавно растворяется в финале)
        let (conceptLayer, conceptY, _) = buildCentralConceptLayer(
            renderSize: renderSize,
            concept: concept,
            totalDuration: calculatedTotalDuration
        )
        rootLayer.addSublayer(conceptLayer)

        // 2. Плавные синхронные субтитры реплик персонажей прямо под концептом
        let (subtitlePhrasesLayer, maxSubH) = buildSynchronizedSubtitlesLayer(
            renderSize: renderSize,
            concept: concept,
            conceptY: conceptY,
            timedPhrases: timedPhrases,
            totalDuration: calculatedTotalDuration
        )
        rootLayer.addSublayer(subtitlePhrasesLayer)

        // 3. Вступительная золотая линия и философский тезис эссе (0.0с – 4.2с)
        let introTaglineLayer = buildIntroTaglineLayer(
            renderSize: renderSize,
            concept: concept,
            conceptY: conceptY,
            totalDuration: calculatedTotalDuration,
            introThesis: introThesis
        )
        rootLayer.addSublayer(introTaglineLayer)

        // 4. Опциональная кинематографическая вспышка логотипа канала TELONYX в Cold Open (0.3с – 1.1с)
        let introLogoFlashLayer = buildIntroLogoFlashLayer(
            renderSize: renderSize,
            totalDuration: calculatedTotalDuration
        )
        rootLayer.addSublayer(introLogoFlashLayer)

        // 5. Ненавязчивый постоянный полупрозрачный водяной знак канала TELONYX на всю длину эссе
        // Размещаем строго по центру под стеком субтитров (зазор 14px от нижней кромки сабов)
        let subtitleBottomY = conceptY - 18.0 - maxSubH
        let watermarkLayer = buildFullLengthWatermarkLayer(
            renderSize: renderSize,
            totalDuration: calculatedTotalDuration,
            subtitleBottomY: subtitleBottomY
        )
        rootLayer.addSublayer(watermarkLayer)

        // Карточки смены актов (бывшие Act Transition Cards) в кадр не выводятся:
        // «— ЧАСТЬ N —» с названием и таглайном резало посреди слова — вердикт зрителя.
        // `acts`/`actStartTimes` сохранены в сигнатуре ради модели, редактора и метаданных.

        return rootLayer
    }

    // MARK: - 1. Центральное якорное слово концепта (Shortcast Cinema Typography)

    private func buildCentralConceptLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        totalDuration: Double
    ) -> (layer: CALayer, conceptY: CGFloat, conceptH: CGFloat) {
        let W = renderSize.width
        let H = renderSize.height
        let t = max(totalDuration, 5.0)

        let font = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 56.0, fallback: .heavy)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.96)
        shadow.shadowBlurRadius = 14.0
        shadow.shadowOffset = CGSize(width: 0, height: -3.0)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(hex: "#F5F5F7") ?? .white,
            .strokeColor: NSColor.black,
            .strokeWidth: -2.8,
            .paragraphStyle: paragraph,
            .shadow: shadow,
            .kern: 5.0
        ]

        let conceptStr = NSAttributedString(string: concept.word.uppercased(), attributes: attrs)
        let textSize = conceptStr.size()
        let layerW = textSize.width + 48.0
        let layerH = textSize.height + 24.0

        // Строго по центру экрана
        let conceptX = (W - layerW) / 2.0
        let conceptY = (H - layerH) / 2.0

        let layer = CALayer()
        layer.frame = CGRect(x: conceptX, y: conceptY, width: layerW, height: layerH)
        layer.contentsScale = 2.0
        layer.contents = renderAttributedText(conceptStr, size: layer.frame.size)

        // Плавный Cold Open Fade-In (0.0 -> 0.8с) и затухание в последние 2.5 секунды
        let outroStartTime = max(0.0, totalDuration - 2.5)
        let kFadeIn = min(0.8 / t, 0.08)
        let kOutroStart = max(kFadeIn + 0.01, outroStartTime / t)

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0.0, 1.0, 1.0, 0.0]
        anim.keyTimes = [
            NSNumber(value: 0.0),
            NSNumber(value: kFadeIn),
            NSNumber(value: kOutroStart),
            NSNumber(value: 1.0)
        ]
        anim.duration = t
        anim.beginTime = AVCoreAnimationBeginTimeAtZero
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: "centralConceptFade")

        return (layer, conceptY, layerH)
    }

    // MARK: - 2. Плавные синхронные субтитры реплик под концептом

    /// Разбивает текст на экранные строки в соответствии с кино-ритмом Shortcast Cinema
    public static func formatScreenLines(text: String, maxChars: Int = 34, maxWords: Int = 4) -> [String] {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let rawLines = clean.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var resultLines: [String] = []

        for rawLine in rawLines {
            let words = rawLine.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if words.count <= maxWords && rawLine.count <= maxChars {
                resultLines.append(rawLine.uppercased())
                continue
            }

            var currentChunk: [String] = []
            var currentLen = 0

            for word in words {
                if !currentChunk.isEmpty && (currentChunk.count >= maxWords || (currentLen + word.count + 1) > maxChars) {
                    resultLines.append(currentChunk.joined(separator: " ").uppercased())
                    currentChunk = [word]
                    currentLen = word.count
                } else {
                    currentChunk.append(word)
                    currentLen += (currentChunk.count == 1 ? word.count : (word.count + 1))
                }
            }
            if !currentChunk.isEmpty {
                resultLines.append(currentChunk.joined(separator: " ").uppercased())
            }
        }

        return resultLines
    }

    /// Разбивка реплик на экранные порции.
    ///
    /// При пословных таймингах (живой Whisper-кеш: все 365 сегментов несут `words`) группы по
    /// `wordChunkMaxWords` слов / `wordChunkMaxChars` символов берут `start` ПЕРВОГО СЛОВА и
    /// `end` ПОСЛЕДНЕГО слова + `wordChunkTailHold`, а последний чанк всегда заканчивается ровно
    /// на `phrase.end` — хвост фразы физически не может потеряться. Прошлый алгоритм деллил
    /// длительность по доле СИМВОЛОВ и выбрасывал чанк, не влезший в окно: кью гуляли от 0.02 с
    /// до 27.68 с и разъезжались с голосом.
    ///
    /// Символьная ветка осталась только фолбэком для SRT/VTT-сайдкаров без слов.
    /// Чистая `static` — тестируется без CALayer.
    static func chunkTimedPhrases(_ phrases: [TimedSubtitlePhrase]) -> [TimedSubtitlePhrase] {
        var result: [TimedSubtitlePhrase] = []
        for phrase in phrases {
            let clean = phrase.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, phrase.end > phrase.start else { continue }
            if !phrase.words.isEmpty {
                result.append(contentsOf: wordChunkedPhrases(phrase, text: clean))
            } else {
                result.append(contentsOf: characterChunkedPhrases(phrase, text: clean))
            }
        }
        return result
    }

    /// Единый ритм экранной порции для обеих веток: не больше `wordChunkMaxWords` слов и не
    /// больше `wordChunkMaxChars` символов, границы — по слову, а не по букве. Общей группировка
    /// стала потому, что ветки имели по копии правила и разъехались: символьная держала
    /// собственный fast-path «5 слов / 38 символов», и одна и та же реплика получала разный
    /// кино-ритм в зависимости от наличия пословных таймингов.
    private static func groupChunks<T>(_ items: [T], textOf: (T) -> String) -> [[T]] {
        var groups: [[T]] = []
        var current: [T] = []
        var chars = 0
        for item in items {
            let word = textOf(item)
            guard !word.isEmpty else { continue }
            let added = current.isEmpty ? word.count : word.count + 1
            if !current.isEmpty, current.count >= wordChunkMaxWords || chars + added > wordChunkMaxChars {
                groups.append(current)
                current = [item]
                chars = word.count
            } else {
                current.append(item)
                chars += added
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// Порции по словам: тайминг группы слов = старт её первого слова и конец её последнего
    /// слова с полкой. Порции не перекрываются (следующая начинается не раньше конца
    /// предыдущей), а последняя закрывает фразу до `phrase.end`.
    static func wordChunkedPhrases(_ phrase: TimedSubtitlePhrase, text parentText: String) -> [TimedSubtitlePhrase] {
        let tokens = phrase.words.sorted { $0.start < $1.start }
        let groups = groupChunks(tokens, textOf: { $0.word.trimmed })
        guard !groups.isEmpty else { return [] }

        var result: [TimedSubtitlePhrase] = []
        var cursor = phrase.start
        for (index, group) in groups.enumerated() {
            guard let first = group.first, let last = group.last else { continue }
            let isLast = index == groups.count - 1
            let text = TimedSubtitlePhrase.displayText(of: group, parent: parentText)
            guard !text.isEmpty else { continue }

            let start = min(max(first.start, cursor), phrase.end)
            var end = isLast ? phrase.end : min(last.end + wordChunkTailHold, phrase.end)
            if !isLast, let nextFirst = groups[index + 1].first {
                // полка не имеет права залезть на следующую порцию
                end = min(end, max(nextFirst.start, start))
            }
            if end <= start {
                // DTW-схлопнутые слова (несколько токенов в одну точку): оставляем читаемый минимум
                end = min(start + minScreenPhraseSeconds, phrase.end)
            }
            guard end > start else { continue }
            cursor = end
            result.append(TimedSubtitlePhrase(start: start, end: end, text: text, words: group))
        }
        return result
    }

    /// Фолбэк для транскрипта БЕЗ пословных таймингов: длительность делится по доле символов,
    /// но границы считаются кумулятивно и последняя порция закрывает фразу целиком —
    /// потеря хвоста из этой ветки тоже убрана.
    static func characterChunkedPhrases(_ phrase: TimedSubtitlePhrase, text clean: String) -> [TimedSubtitlePhrase] {
        let words = clean.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let groups = groupChunks(words, textOf: { $0 })
        guard !groups.isEmpty else { return [] }

        let totalDur = phrase.end - phrase.start
        let shares = groups.map { Double(max(1, $0.joined(separator: " ").count)) }
        let totalShare = max(1.0, shares.reduce(0.0, +))

        var result: [TimedSubtitlePhrase] = []
        var cursor = phrase.start
        var consumedShare = 0.0
        for (index, group) in groups.enumerated() {
            let isLast = index == groups.count - 1
            consumedShare += shares[index]
            let computedEnd = isLast
                ? phrase.end
                : min(phrase.end, phrase.start + totalDur * (consumedShare / totalShare))
            let end = max(computedEnd, cursor)
            guard end > cursor else { continue }
            result.append(contentsOf: cueCeilingSplit(group, from: cursor, to: end))
            cursor = end
        }
        return result
    }

    /// Дробит порцию, длиннее `maxScreenCueSeconds`: у символьной ветки нет пословных
    /// таймингов, поэтому делить нечем, кроме как по доле символов. Без этого длинная
    /// SRT-реплика (в живом сайдкаре бывают окна по 27 с) висела на экране одним кью.
    /// Границы кусков смежные, последний закрывает интервал ровно до `end`, слова
    /// остаются дословными.
    private static func cueCeilingSplit(_ group: [String], from start: Double, to end: Double)
        -> [TimedSubtitlePhrase] {
        let duration = end - start
        guard duration > maxScreenCueSeconds, group.count > 1 else {
            return [TimedSubtitlePhrase(start: start, end: end, text: group.joined(separator: " "))]
        }
        let shares = group.map { Double(max(1, $0.trimmed.count)) }
        let totalShare = max(1.0, shares.reduce(0.0, +))

        var result: [TimedSubtitlePhrase] = []
        var current: [String] = []
        var pieceStart = start
        var consumed = 0.0
        for index in group.indices {
            let candidateEnd = start + duration * ((consumed + shares[index]) / totalShare)
            if !current.isEmpty, candidateEnd - pieceStart > maxScreenCueSeconds {
                let pieceEnd = start + duration * (consumed / totalShare)
                if pieceEnd > pieceStart {
                    result.append(TimedSubtitlePhrase(start: pieceStart, end: pieceEnd,
                                                      text: current.joined(separator: " ")))
                    pieceStart = pieceEnd
                    // сброшенное окно иначе настилает уже напечатанные слова во второй кусок
                    // (замер: «девять десять» появлялось дважды в одной реплике)
                    current.removeAll(keepingCapacity: true)
                }
            }
            current.append(group[index])
            consumed += shares[index]
        }
        if !current.isEmpty, end > pieceStart {
            result.append(TimedSubtitlePhrase(start: pieceStart, end: end,
                                              text: current.joined(separator: " ")))
        }
        return result
    }

    /// Окно показа порции субтитра. Интро-карточка держит кадр до `introCutoffSeconds`, поэтому
    /// реплику, начавшуюся внутри заставки, включаем с `introResumeSeconds` — и только её
    /// (прежний безусловный `max(start, 4.55)` сдвигал старт каждой фразы фильма).
    /// Потолок `totalDuration − 2.0` срезал финальную реплику: теперь клампим только о саму
    /// длительность и держим нижний пол `minScreenPhraseSeconds`.
    /// `nextStart` — старт следующей порции того же списка: пол читаемости не имеет права
    /// настелить текущую порцию поверх следующей (две строки в кадре = мерцание), поэтому при
    /// наличии соседа `pEnd` клампится его стартом.
    static func displayWindow(start: Double, end: Double, totalDuration: Double,
                              nextStart: Double? = nil) -> (start: Double, end: Double)? {
        guard end > introCutoffSeconds, end > start else { return nil }
        let pStart = start < introCutoffSeconds ? introResumeSeconds : start
        var pEnd = min(max(end, pStart + minScreenPhraseSeconds), totalDuration)
        if let nextStart, nextStart > pStart {
            pEnd = min(pEnd, nextStart)
        }
        guard pEnd > pStart else { return nil }
        return (pStart, pEnd)
    }

    private func buildSynchronizedSubtitlesLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        conceptY: CGFloat,
        timedPhrases: [TimedSubtitlePhrase],
        totalDuration: Double
    ) -> (layer: CALayer, maxPhraseHeight: CGFloat) {
        let container = CALayer()
        container.frame = CGRect(origin: .zero, size: renderSize)

        let W = renderSize.width
        let H = renderSize.height
        let t = max(totalDuration, 1.0)

        let subFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 26.0, fallback: .heavy)
        let accentColor = NSColor(hex: concept.accentColorHex) ?? NSColor(hex: "#FFE45C") ?? .yellow

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.95)
        shadow.shadowBlurRadius = 10.0
        shadow.shadowOffset = CGSize(width: 0, height: -2.0)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: subFont,
            .foregroundColor: accentColor,
            .strokeColor: NSColor.black,
            .strokeWidth: -3.2,
            .paragraphStyle: paragraph,
            .shadow: shadow,
            .kern: 1.5
        ]

        let maxTextWidth = min(W * 0.75, 960.0)
        let chunked = Self.chunkTimedPhrases(timedPhrases)

        // Максимальная высота экранной фразы — нижняя кромка стека сабов для водяного знака
        var maxPhraseHeight: CGFloat = 0

        for (index, phrase) in chunked.enumerated() {
            let cleanText = phrase.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty, phrase.end > phrase.start else { continue }

            // Окно показа: интро-заставка (0.0–4.5с) не перекрывается субтитрами,
            // потолок по финальной реплике снят — клампим только о длительность эссе
            guard let window = Self.displayWindow(
                start: phrase.start,
                end: phrase.end,
                totalDuration: totalDuration,
                nextStart: index + 1 < chunked.count ? chunked[index + 1].start : nil
            ) else { continue }
            let pStart = window.start
            let pEnd = window.end

            let subStr = NSAttributedString(string: cleanText.uppercased(), attributes: subAttrs)
            let boundingRect = subStr.boundingRect(
                with: CGSize(width: maxTextWidth, height: 200.0),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let subW = min(W * 0.85, max(120.0, ceil(boundingRect.width) + 36.0))
            let subH = max(36.0, ceil(boundingRect.height) + 16.0)
            maxPhraseHeight = max(maxPhraseHeight, subH)

            // Размещаем прямо под концептом (вниз от conceptY с безопасным отступом)
            let subX = (W - subW) / 2.0
            let subY = conceptY - subH - 18.0

            let phraseLayer = CALayer()
            phraseLayer.frame = CGRect(x: subX, y: subY, width: subW, height: subH)
            phraseLayer.contentsScale = 2.0
            phraseLayer.contents = renderAttributedText(subStr, size: phraseLayer.frame.size)
            phraseLayer.opacity = 0.0

            let phraseDuration = pEnd - pStart
            let fadeDuration = min(0.10, phraseDuration * 0.20)

            let kStart = pStart / t
            let kFadeIn = (pStart + fadeDuration) / t
            let kFadeOutStart = max(pStart + fadeDuration, pEnd - fadeDuration) / t
            let kEnd = pEnd / t

            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = [0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
            anim.keyTimes = [
                NSNumber(value: 0.0),
                NSNumber(value: max(0.0, kStart)),
                NSNumber(value: min(1.0, kFadeIn)),
                NSNumber(value: min(1.0, kFadeOutStart)),
                NSNumber(value: min(1.0, kEnd)),
                NSNumber(value: 1.0)
            ]
            anim.duration = t
            anim.beginTime = AVCoreAnimationBeginTimeAtZero
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false

            phraseLayer.add(anim, forKey: "smoothPhraseFade")
            container.addSublayer(phraseLayer)
        }

        return (container, maxPhraseHeight)
    }

    // MARK: - 3. Вступительный тезис эссе (Intro Hook, 0.0с – 4.5с)

    /// Единственная строка интро-карточки — короткий философский ТЕЗИС эссе (`arc.introThesis`
    /// из стадии заземления текстов): без кавычек и без атрибуции фильма. Цитата на экране
    /// врёт зрителю, если её нельзя услышать в фильме, поэтому `arc.introQuote` на карточку
    /// больше не приходит (она остаётся единственным источником для описания YouTube).
    /// Цепочка фолбэка (`introThesis` → `philosophicalPremise` → `tagline`), каппа по границе
    /// слова и многоточие на укорочении живут в `EssayTextGroundingService.introLineForScreen`
    /// — карточка и стадия заземления деградируют одним и тем же кодом.
    static func resolveIntroLine(introThesis: String?, concept: ThematicConcept) -> String {
        EssayTextGroundingService.introLineForScreen(introThesis, concept: concept)
    }

    private func buildIntroTaglineLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        conceptY: CGFloat,
        totalDuration: Double,
        introThesis: String? = nil
    ) -> CALayer {
        let container = CALayer()
        container.frame = CGRect(origin: .zero, size: renderSize)
        container.opacity = 0.0

        let W = renderSize.width
        let t = max(totalDuration, 5.0)

        // Золотая акцентная черта строго под словом концепта
        let accentColor = NSColor(hex: concept.accentColorHex)?.cgColor ?? CGColor(srgbRed: 0.96, green: 0.82, blue: 0.13, alpha: 1.0)
        let lineW: CGFloat = 140.0
        let lineY = conceptY - 14.0
        let lineLayer = CALayer()
        lineLayer.frame = CGRect(x: (W - lineW) / 2.0, y: lineY, width: lineW, height: 2.5)
        lineLayer.backgroundColor = accentColor
        lineLayer.cornerRadius = 1.25
        lineLayer.shadowColor = CGColor(gray: 0, alpha: 0.8)
        lineLayer.shadowRadius = 4.0
        lineLayer.shadowOffset = CGSize(width: 0, height: -1.0)
        container.addSublayer(lineLayer)

        // Под золотой чертой: единственный текст — философский тезис эссе, без кавычек
        let taglineText = Self.resolveIntroLine(introThesis: introThesis, concept: concept)
        if !taglineText.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center

            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 10.0
            shadow.shadowOffset = CGSize(width: 0, height: -2.0)

            let subFont = NSFont.systemFont(ofSize: 20.0, weight: .medium)
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: subFont,
                .foregroundColor: NSColor(hex: "#F0F0F2") ?? .white,
                .paragraphStyle: paragraph,
                .shadow: shadow,
                .kern: 1.8
            ]

            let subStr = NSAttributedString(string: taglineText, attributes: subAttrs)
            let maxTaglineW = min(W * 0.75, 980.0)
            let boundingRect = subStr.boundingRect(
                with: CGSize(width: maxTaglineW, height: 160.0),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let subW = min(W * 0.85, ceil(boundingRect.width) + 40.0)
            let subH = ceil(boundingRect.height) + 16.0

            // Размещаем под линией с отступом 14.0px
            let subY = lineY - subH - 14.0
            let subLayer = CALayer()
            subLayer.frame = CGRect(x: (W - subW) / 2.0, y: subY, width: subW, height: subH)
            subLayer.contentsScale = 2.0
            subLayer.contents = renderAttributedText(subStr, size: subLayer.frame.size)
            container.addSublayer(subLayer)
        }

        // Анимация: плавно появляется (0.0-0.8с), держится до 3.2с, плавно затухает к 4.2с
        let tFadeIn = 0.8 / t
        let tHold = 3.2 / t
        let tFadeOut = 4.2 / t

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0.0, 1.0, 1.0, 0.0, 0.0]
        anim.keyTimes = [
            NSNumber(value: 0.0),
            NSNumber(value: tFadeIn),
            NSNumber(value: tHold),
            NSNumber(value: tFadeOut),
            NSNumber(value: 1.0)
        ]
        anim.duration = t
        anim.beginTime = AVCoreAnimationBeginTimeAtZero
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        container.add(anim, forKey: "introTaglineFade")

        return container
    }

    // MARK: - 3.1. Вспышка логотипа канала в Cold Open (0.3с – 1.1с)

    private func buildIntroLogoFlashLayer(
        renderSize: CGSize,
        totalDuration: Double
    ) -> CALayer {
        let container = CALayer()
        container.frame = CGRect(origin: .zero, size: renderSize)
        container.opacity = 0.0

        let W = renderSize.width
        let H = renderSize.height
        let t = max(totalDuration, 5.0)

        let goldColor = NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.35, alpha: 1.0)

        let emblemD: CGFloat = 220.0
        let badgeX = (W - emblemD) / 2.0
        let badgeY = H * 0.72 // Элегантное верхне-центральное размещение над темой

        let badgeLayer = CALayer()
        badgeLayer.frame = CGRect(x: badgeX, y: badgeY, width: emblemD, height: emblemD)
        badgeLayer.contentsScale = 2.0

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let ctx = CGContext(
            data: nil,
            width: Int(emblemD * 2.0),
            height: Int(emblemD * 2.0),
            bitsPerComponent: 8,
            bytesPerRow: Int(emblemD * 2.0) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.scaleBy(x: 2.0, y: 2.0)
            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext

            let emblemRect = CGRect(x: 0.0, y: 0.0, width: emblemD, height: emblemD)
            let clipPath = NSBezierPath(ovalIn: emblemRect)

            // Мягкая тень вместо прежней тёмной пилюли
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 18.0
            shadow.shadowOffset = NSSize(width: 0.0, height: -3.0)
            shadow.set()
            NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.06, alpha: 0.92).setFill()
            clipPath.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.saveGraphicsState()
            clipPath.addClip()
            if let logoImg = NSImage(named: "TelonyxLogo") {
                logoImg.draw(in: emblemRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            } else {
                // Текстовый фолбэк: тёмный круг с надписью TELONYX
                NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.06, alpha: 0.92).setFill()
                clipPath.fill()
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 24.0, fallback: .bold),
                    .foregroundColor: goldColor,
                    .kern: 2.0
                ]
                let titleStr = NSAttributedString(string: "TELONYX", attributes: titleAttrs)
                let titleSize = titleStr.size()
                titleStr.draw(at: NSPoint(
                    x: emblemRect.midX - titleSize.width / 2.0,
                    y: emblemRect.midY - titleSize.height / 2.0
                ))
            }
            NSGraphicsContext.restoreGraphicsState()

            let ring = NSBezierPath(ovalIn: emblemRect.insetBy(dx: 0.9, dy: 0.9))
            goldColor.setStroke()
            ring.lineWidth = 1.8
            ring.stroke()

            NSGraphicsContext.restoreGraphicsState()

            if let img = ctx.makeImage() {
                badgeLayer.contents = img
            }
        }

        container.addSublayer(badgeLayer)

        // Анимация вспышки: 0.3с появление -> 0.6с пик -> 1.1с плавное растворение
        let tStart = 0.30 / t
        let tPeak = 0.55 / t
        let tHold = 0.75 / t
        let tEnd = 1.10 / t

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0.0, 0.0, 1.0, 1.0, 0.0, 0.0]
        anim.keyTimes = [
            NSNumber(value: 0.0),
            NSNumber(value: tStart),
            NSNumber(value: tPeak),
            NSNumber(value: tHold),
            NSNumber(value: tEnd),
            NSNumber(value: 1.0)
        ]
        anim.duration = t
        anim.beginTime = AVCoreAnimationBeginTimeAtZero
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        container.add(anim, forKey: "logoFlashFade")

        return container
    }

    // MARK: - 3.2. Ненавязчивый водяной знак на всю длину эссе

    private func buildFullLengthWatermarkLayer(
        renderSize: CGSize,
        totalDuration: Double,
        subtitleBottomY: CGFloat
    ) -> CALayer {
        let container = CALayer()
        container.frame = CGRect(origin: .zero, size: renderSize)
        container.opacity = 0.0

        let W = renderSize.width
        let t = max(totalDuration, 5.0)

        // 3x размер марки (96pt), центр по X; высота над нижней кромкой кадра = 50% от прежнего
        // зазора под сабами (subtitleBottomY - 14 - markS), но не ниже нуля кадра
        let markS: CGFloat = 96.0
        let markX = (W - markS) / 2.0
        let markY = max(0.0, (subtitleBottomY - 14.0 - markS) * 0.5)

        let markLayer = CALayer()
        markLayer.frame = CGRect(x: markX, y: markY, width: markS, height: markS)
        markLayer.contentsScale = 2.0

        if let logoImg = NSImage(named: "TelonyxLogo") {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            if let ctx = CGContext(
                data: nil,
                width: Int(markS * 2.0),
                height: Int(markS * 2.0),
                bitsPerComponent: 8,
                bytesPerRow: Int(markS * 2.0) * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.scaleBy(x: 2.0, y: 2.0)
                let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsContext

                let emblemRect = CGRect(x: 0.0, y: 0.0, width: markS, height: markS)
                NSGraphicsContext.saveGraphicsState()
                let clipPath = NSBezierPath(ovalIn: emblemRect)
                clipPath.addClip()
                logoImg.draw(in: emblemRect, from: .zero, operation: .sourceOver, fraction: 0.95)
                NSGraphicsContext.restoreGraphicsState()

                let ring = NSBezierPath(ovalIn: emblemRect.insetBy(dx: 0.6, dy: 0.6))
                NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.35, alpha: 0.85).setStroke()
                ring.lineWidth = 1.1
                ring.stroke()

                NSGraphicsContext.restoreGraphicsState()

                if let img = ctx.makeImage() {
                    markLayer.contents = img
                }
            }
        } else {
            // Текстовый фолбэк: метка «TELONYX» Russo One 42 (3x, центр по X, та же формула высоты — 50%)
            let markW: CGFloat = 480.0
            let markH: CGFloat = 102.0
            markLayer.frame = CGRect(x: (W - markW) / 2.0, y: max(0.0, (subtitleBottomY - 14.0 - markH) * 0.5), width: markW, height: markH)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            if let ctx = CGContext(
                data: nil,
                width: Int(markW * 2.0),
                height: Int(markH * 2.0),
                bitsPerComponent: 8,
                bytesPerRow: Int(markW * 2.0) * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.scaleBy(x: 2.0, y: 2.0)
                let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsContext

                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
                shadow.shadowBlurRadius = 4.0
                shadow.shadowOffset = NSSize(width: 0, height: -1.0)

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 42.0, fallback: .bold),
                    .foregroundColor: NSColor(calibratedWhite: 1.0, alpha: 0.95),
                    .shadow: shadow,
                    .kern: 9.0
                ]
                let str = NSAttributedString(string: "TELONYX", attributes: attrs)
                let sSize = str.size()
                str.draw(at: NSPoint(x: (markW - sSize.width) / 2.0, y: (markH - sSize.height) / 2.0))

                NSGraphicsContext.restoreGraphicsState()

                if let img = ctx.makeImage() {
                    markLayer.contents = img
                }
            }
        }

        container.addSublayer(markLayer)

        // Плавное появление (0.5с) до полупрозрачного уровня (0.26) на всю длину фильма, мягкий уход в финале
        let outroStartTime = max(0.0, totalDuration - 2.0)
        let tFadeIn = min(1.0 / t, 0.05)
        let tOutro = max(tFadeIn + 0.01, outroStartTime / t)

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0.0, 0.26, 0.26, 0.0]
        anim.keyTimes = [
            NSNumber(value: 0.0),
            NSNumber(value: tFadeIn),
            NSNumber(value: tOutro),
            NSNumber(value: 1.0)
        ]
        anim.duration = t
        anim.beginTime = AVCoreAnimationBeginTimeAtZero
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        container.add(anim, forKey: "watermarkFullLengthFade")

        return container
    }

    // MARK: - 4. Карточки смены актов: с экрана удалены

    /// Бывший `buildActTransitionCardsLayer` («— ЧАСТЬ II —» + название акта + таглайн,
    /// 5 подслоёв на каждый переход) удалён целиком: зрительский вердикт — карточка резала
    /// текст посреди слова и не несла никакой информации, которой нет в модели.
    /// `act.title`, `act.tagline` и `act.dramaticBeat` живут в `LongformNarrativeArc`,
    /// редакторе актов (`LongformActEditorView`) и метаданных; `acts`/`actStartTimes`
    /// сохранены и в протоколе, и в сигнатурах: 13 потребителей ниже по стеку читают эти поля,
    /// а `LongformActNamingService` возвращает nil на пустом названии — удаление полей
    /// обрушило бы всю стадию заземления текстов. В кадр они больше не выводятся.

    // MARK: - 5. Генерация превью в стиле Shortcast Cinema

    func renderPreviewImage(
        renderSize: CGSize,
        concept: ThematicConcept,
        currentPhrase: String?
    ) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let context = CGContext(
            data: nil,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(renderSize.width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // Темный кинематографичный фон для превью
        context.setFillColor(CGColor(gray: 0.08, alpha: 1.0))
        context.fill(CGRect(origin: .zero, size: renderSize))

        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.96)
        shadow.shadowBlurRadius = 14.0
        shadow.shadowOffset = NSSize(width: 0, height: -3.0)

        // 1. Центральное якорное слово темы (Russo One, kern 5.0, офф-вайт, обводка)
        let conceptFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 56.0, fallback: .heavy)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let conceptAttrs: [NSAttributedString.Key: Any] = [
            .font: conceptFont,
            .foregroundColor: NSColor(hex: "#F5F5F7") ?? .white,
            .strokeColor: NSColor.black,
            .strokeWidth: -2.8,
            .paragraphStyle: paragraph,
            .shadow: shadow,
            .kern: 5.0
        ]

        let conceptStr = NSAttributedString(string: concept.word.uppercased(), attributes: conceptAttrs)
        let conceptSize = conceptStr.size()
        let conceptOrigin = NSPoint(
            x: (renderSize.width - conceptSize.width) / 2.0,
            y: (renderSize.height - conceptSize.height) / 2.0
        )
        conceptStr.draw(at: conceptOrigin)

        // 2. Плавный субтитр диалога прямо под концептом (золото Shortcast, Russo One 26pt, обводка)
        let phraseText = currentPhrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ПОТЕРЯЕШЬ ВСЁ"
        if !phraseText.isEmpty {
            let accentColor = NSColor(hex: concept.accentColorHex) ?? NSColor(hex: "#FFE45C") ?? .yellow
            let subFont = SubtitleRenderer.resolveFont(name: "RussoOne-Regular", size: 26.0, fallback: .heavy)
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: subFont,
                .foregroundColor: accentColor,
                .strokeColor: NSColor.black,
                .strokeWidth: -3.2,
                .paragraphStyle: paragraph,
                .shadow: shadow,
                .kern: 1.5
            ]
            let subStr = NSAttributedString(string: phraseText.uppercased(), attributes: subAttrs)
            let subSize = subStr.size()
            let subOrigin = NSPoint(
                x: (renderSize.width - subSize.width) / 2.0,
                y: conceptOrigin.y - subSize.height - 12.0
            )
            subStr.draw(at: subOrigin)
        }

        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    // MARK: - Helpers

    private func renderAttributedText(_ text: NSAttributedString, size: CGSize) -> CGImage? {
        let scale: CGFloat = 2.0
        let pxW = max(1, Int(ceil(size.width * scale)))
        let pxH = max(1, Int(ceil(size.height * scale)))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        ctx.scaleBy(x: scale, y: scale)

        text.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .usesFontLeading])

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
