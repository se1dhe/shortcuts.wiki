import Testing
import Foundation
import CoreGraphics
import QuartzCore
import AppKit
@testable import Shortcast

@Suite("Longform Subtitle Renderer Tests")
struct LongformSubtitleRendererTests {

    @Test("оверлей несёт концепт, субтитры, интро-карточку, вспышку логотипа и водяной знак")
    func testOverlayLayerStructure() async throws {
        let renderer = LongformSubtitleRenderer()
        let renderSize = CGSize(width: 1920, height: 1080)

        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let timedPhrases = [
            TimedSubtitlePhrase(start: 1.0, end: 3.5, text: "Эй. Никогда не позволяй никому говорить,"),
            TimedSubtitlePhrase(start: 3.6, end: 5.5, text: "что ты не сможешь чего-то сделать.")
        ]

        let overlay = await renderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: [],
            actStartTimes: [],
            totalDuration: 120.0,
            movieTitle: "В погоне за счастьем"
        )

        #expect(overlay.frame.size == renderSize)
        guard let sublayers = overlay.sublayers else {
            Issue.record("Expected overlay to have sublayers")
            return
        }

        // Проверяем наличие слоя с водяным знаком (с анимацией watermarkFullLengthFade)
        let hasWatermark = sublayers.contains { layer in
            layer.animation(forKey: "watermarkFullLengthFade") != nil
        }
        #expect(hasWatermark, "Overlay must include a full-length subtle watermark")

        // Проверяем наличие слоя со вспышкой логотипа (с анимацией logoFlashFade)
        let hasLogoFlash = sublayers.contains { layer in
            layer.animation(forKey: "logoFlashFade") != nil
        }
        #expect(hasLogoFlash, "Overlay must include an intro logo flash layer")

        // И наличие субтитров: контейнер сабов — единственный слой со `smoothPhraseFade` внутри
        let hasSubtitleStack = sublayers.contains { layer in
            (layer.sublayers ?? []).contains { $0.animation(forKey: "smoothPhraseFade") != nil }
        }
        #expect(hasSubtitleStack, "Overlay must draw the synchronized subtitle stack")
    }

    @Test("водяной знак центрирован по горизонтали и стоит под стеком субтитров")
    func testWatermarkCenteredBelowSubtitles() async throws {
        let renderer = LongformSubtitleRenderer()
        let renderSize = CGSize(width: 1920, height: 1080)

        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let timedPhrases = [
            TimedSubtitlePhrase(start: 1.0, end: 3.5, text: "Эй. Никогда не позволяй никому говорить,"),
            TimedSubtitlePhrase(start: 3.6, end: 5.5, text: "что ты не сможешь чего-то сделать.")
        ]

        let overlay = await renderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: [],
            actStartTimes: [],
            totalDuration: 120.0,
            movieTitle: "В погоне за счастьем"
        )

        guard let watermarkContainer = overlay.sublayers?.first(where: { layer in
            layer.animation(forKey: "watermarkFullLengthFade") != nil
        }) else {
            Issue.record("Expected a full-length watermark container")
            return
        }
        guard let markLayer = watermarkContainer.sublayers?.first else {
            Issue.record("Expected watermark container to include a mark sublayer")
            return
        }
        guard let conceptLayer = overlay.sublayers?.first else {
            Issue.record("Expected overlay to include the central concept layer")
            return
        }

        // conceptY рендерера — это origin.y центрального слова концепта (первый саблейер оверлея)
        let conceptY = conceptLayer.frame.minY

        // 1. Метка строго по горизонтальному центру кадра
        #expect(abs(markLayer.frame.midX - renderSize.width / 2.0) < 0.5)

        // 2. Метка 3x размера: ровно 96x96pt (путь логотипа TelonyxLogo, не текстовый фолбэк)
        #expect(markLayer.frame.width == 96.0)
        #expect(markLayer.frame.height == 96.0)

        // 3. Новая формула высоты: markY = max(0, (subtitleBottomY - 14 - 96) * 0.5),
        //    где subtitleBottomY = conceptY - 18 - maxSubH, maxSubH >= 36.
        //    Арифметика верхней границы (maxSubH = 36, клэмп max(0,_) не активен при 1080p):
        //      subtitleBottomY <= conceptY - 18 - 36 = conceptY - 54
        //      markY <= (conceptY - 54 - 14 - 96) * 0.5 = (conceptY - 164) * 0.5 = conceptY/2 - 82
        //      maxY = markY + 96 <= conceptY/2 + 14   (допуск 1pt -> conceptY/2 + 15)
        #expect(markLayer.frame.maxY <= conceptY / 2.0 + 15.0)

        // 4. Метка не уходит выше верхнего края кадра (minY >= 0 — клэмп в формуле)
        #expect(markLayer.frame.minY >= 0.0)
    }

    @Test("строки экрана режутся по словам в кино-ритм, а не по числу символов")
    func testFormatScreenLines() {
        let text = "Это очень важная и глубокая реплика главного героя фильма, меняющая всё восприятие картины"
        let lines = LongformSubtitleRenderer.formatScreenLines(text: text, maxChars: 32, maxWords: 4)
        #expect(!lines.isEmpty)
        for line in lines {
            #expect(!line.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    // MARK: - Карточки актов: с экрана удалены (H5)

    /// Контейнеры карточек актов узнаются по анимации `actTypography_<index>`: слой текста
    /// резолвится в `contents` (CGImage), поэтому читать строки из CALayer нельзя —
    /// ищем именно признак того, что карточка вообще собрана.
    private func hasActCardLayer(in layer: CALayer) -> Bool {
        let keys = layer.animationKeys() ?? []
        if keys.contains(where: { $0.hasPrefix("actTypography") }) { return true }
        for child in layer.sublayers ?? [] where hasActCardLayer(in: child) {
            return true
        }
        return false
    }

    private func makeActs(secondActTagline: String?) -> [LongformAct] {
        // tagline присваиваем мутацией: позиция поля в memberwise-инициализаторе
        // принадлежит модели арки, тесту она безразлична.
        var second = LongformAct(
            type: .downfall,
            title: "Падение и Испытание",
            dramaticBeat: "Герой теряет опору",
            segments: [TimeSegment(start: 70, end: 150)])
        second.tagline = secondActTagline
        return [
            LongformAct(
                type: .hook,
                title: "Хук и Тезис",
                dramaticBeat: "Завязка истории",
                segments: [TimeSegment(start: 0, end: 60)]),
            second,
        ]
    }

    @Test("в кадре нет названия акта")
    func testActTitlesAreNeverDrawn() async throws {
        let renderer = LongformSubtitleRenderer()
        let concept = makeConcept()
        let acts = makeActs(secondActTagline: "правила игры просты")

        let overlay = await renderer.makeOverlayLayer(
            renderSize: CGSize(width: 1920, height: 1080),
            concept: concept,
            timedPhrases: [],
            acts: acts,
            actStartTimes: [2.5, 70.0],
            totalDuration: 300.0,
            movieTitle: "Несуществующий Фильм",
            introThesis: acts[1].title
        )

        // 1. Ни одного слоя карточки акта — ни для «ЧАСТИ II», ни для названия, ни для таглайна
        #expect(!hasActCardLayer(in: overlay), "Отрисовщик не имеет права собирать слой карточки акта")

        // 2. Акторы в сигнатуре сохранены (модель, редактор, метаданные), но на кадр не влияют:
        //    5 подслоёв вместо прежних 6 — концепт, субтитры, интро, вспышка логотипа, знак
        let withoutActs = await renderer.makeOverlayLayer(
            renderSize: CGSize(width: 1920, height: 1080),
            concept: concept,
            timedPhrases: [],
            acts: [],
            actStartTimes: [],
            totalDuration: 300.0,
            movieTitle: "Несуществующий Фильм",
            introThesis: acts[1].title
        )
        #expect(overlay.sublayers?.count == withoutActs.sublayers?.count)
        #expect(overlay.sublayers?.count == 5)
    }

    // MARK: - Разбивка субтитров по словам

    private func makeWords(_ items: [(String, Double, Double)]) -> [WordTimestamp] {
        items.map { WordTimestamp(word: $0.0, start: $0.1, end: $0.2) }
    }

    /// Живой формат WhisperKit: токены несут свои пробелы и знаки препинания (« Я», « фермер.»)
    private func makeSpokenPhrase() -> TimedSubtitlePhrase {
        let words = makeWords([
            (" Я", 10.0, 10.3),
            (" фермер", 10.4, 10.9),
            (" с", 11.0, 11.2),
            (" соседнего", 11.3, 11.9),
            (" сектора", 12.0, 12.5),
            (" и", 12.6, 12.7),
            (" это", 12.8, 13.1),
            (" не", 13.2, 13.4),
            (" шутка", 13.5, 14.0)
        ])
        return TimedSubtitlePhrase(
            start: 10.0,
            end: 14.0,
            text: "Я фермер с соседнего сектора и это не шутка",
            words: words
        )
    }

    @Test("разбивка по словам не обрезает хвост фразы")
    func testWordChunkingKeepsTheTail() {
        let phrase = makeSpokenPhrase()
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([phrase])

        #expect(chunks.count > 1, "Девять слов обязаны разойтись на несколько порций")
        // Хвост: ПОСЛЕДНЯЯ порция закрывает фразу ровно до phrase.end — потерянный
        // хвостовой чанк и был главной причиной рассинхрона
        #expect(chunks.last?.end == phrase.end)
        #expect(chunks.last?.text.contains("шутка") == true)
        #expect(chunks.first?.start == phrase.words.first?.start)

        // Ни одно слово не потеряно
        let joined = chunks.map { $0.text }.joined(separator: " ")
        for word in phrase.words {
            #expect(joined.contains(word.word.trimmed), "Слово „\(word.word)“ пропало из субтитров")
        }

        // Порции корректны и не перекрываются: две строки сразу — это мерцание, а не субтитр
        for chunk in chunks {
            #expect(chunk.end > chunk.start)
            #expect(!chunk.words.isEmpty, "Порция обязана нести свои слова дальше по стеку")
            #expect(chunk.start >= phrase.start - 0.0001, "Порция вылезла за начало фразы")
            #expect(chunk.end <= phrase.end + 0.0001, "Порция вылезла за конец фразы")
        }
        for index in 1..<chunks.count {
            #expect(chunks[index].start >= chunks[index - 1].end - 0.0001)
        }
    }

    @Test("разбивка по словам держит тайминг речи, а не долю символов")
    func testWordChunkingUsesSpeechTiming() {
        // Четыре слова до 13.3 с, затем пауза и ещё два в 20–21.3 с. Прошлая символьная ветка
        // разделила бы длительность пополам и поставила вторую порцию на ~15 с — то есть
        // раньше, чем прозвучало слово.
        let words = makeWords([
            ("Раз", 10.0, 10.3),
            ("два", 11.0, 11.3),
            ("три", 12.0, 12.3),
            ("четыре", 13.0, 13.3),
            ("пять", 20.0, 20.3),
            ("шесть", 21.0, 21.3)
        ])
        let phrase = TimedSubtitlePhrase(
            start: 10.0,
            end: 21.3,
            text: "Раз два три четыре пять шесть",
            words: words
        )
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([phrase])
        #expect(chunks.count == 2)
        // Первая порция кончается на конце своего последнего слова (+ полка), а не на «половине»
        #expect(chunks.first?.start == 10.0)
        #expect(abs((chunks.first?.end ?? 0) - 13.45) < 0.001)
        #expect(chunks.last?.start == 20.0)
        #expect(chunks.last?.end == 21.3)
        #expect((chunks.first?.end ?? 99) < 15.0, "Пауза не имеет права размазываться по символам")
    }

    @Test("символьная ветка осталась фолбэком для транскрипта без слов")
    func testCharacterChunkingIsFallbackOnly() {
        let phrase = TimedSubtitlePhrase(
            start: 10.0,
            end: 20.0,
            text: "Раз два три четыре пять шесть семь восемь девять десять одиннадцать"
        )
        #expect(phrase.words.isEmpty)
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([phrase])
        #expect(chunks.count > 1)
        // И в фолбэке хвост больше не теряется: границы кумулятивны, последняя — ровно конец фразы
        #expect(chunks.last?.end == 20.0)
        #expect(chunks.first?.start == 10.0)
        let joined = chunks.map { $0.text }.joined(separator: " ")
        for word in phrase.text.split(separator: " ") {
            #expect(joined.contains(word), "Слово „\(word)“ потеряно символьной веткой")
        }
        for index in 1..<chunks.count {
            #expect(chunks[index].start == chunks[index - 1].end)
        }
    }

    @Test("кино-ритм одинаков в обеих ветках: порция не длиннее 4 слов и 34 символов")
    func testBothBranchesShareChunkRhythmThresholds() {
        // Одна и та же разбивка по константам: раньше символьная ветка имела собственный
        // fast-path «5 слов / 38 символов» и жила по другому ритму
        let wordless = TimedSubtitlePhrase(
            start: 10.0,
            end: 26.0,
            text: "Раз два три четыре пять шесть семь восемь девять десять одиннадцать двенадцать"
        )
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([makeSpokenPhrase(), wordless])
        #expect(chunks.count > 1)
        for chunk in chunks {
            #expect(chunk.words.count <= LongformSubtitleRenderer.wordChunkMaxWords,
                    "Порция „\(chunk.text)“ несёт \(chunk.words.count) слов при ритме из константы")
            #expect(chunk.text.count <= LongformSubtitleRenderer.wordChunkMaxChars,
                    "Порция „\(chunk.text)“ длиннее ритма из константы")
        }
    }

    @Test("символьная ветка не оставляет кью дольше потолка длительности")
    func testCharacterBranchRespectsCueDurationCeiling() {
        let longLine = TimedSubtitlePhrase(
            start: 10.0,
            end: 37.0,
            text: "Раз два три четыре пять шесть семь восемь девять десять одиннадцать двенадцать"
        )
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([longLine])
        #expect(chunks.count > 1)
        for chunk in chunks {
            #expect(chunk.end - chunk.start <= LongformSubtitleRenderer.maxScreenCueSeconds + 0.0001,
                    "Порция висит в кадре дольше потолка, взятого у TranscriptMetrics")
        }
        // границы смежные, хвост закрыт, текст не переписан
        #expect(chunks.first?.start == 10.0)
        #expect(chunks.last?.end == 37.0)
        for index in 1..<chunks.count {
            #expect(chunks[index].start == chunks[index - 1].end, "Порции разошлись — речь потеряна")
        }
        #expect(chunks.map { $0.text }.joined(separator: " ") == longLine.text)

        // прежний fast-path возвращал это ОДНИМ кью на все 27 с
        let shortLine = LongformSubtitleRenderer.chunkTimedPhrases([
            TimedSubtitlePhrase(start: 10.0, end: 37.0, text: "Раз два три четыре пять")
        ])
        #expect(shortLine.count > 1, "Короткая реплика в длинном окне больше не висит одним кью")
        #expect(shortLine.first?.start == 10.0)
        #expect(shortLine.last?.end == 37.0)
    }

    @Test("пол читаемости не настилает порцию поверх следующей в списке кью")
    func testDisplayWindowNeverCrossesNextCue() {
        let phrases = [
            TimedSubtitlePhrase(start: 20.0, end: 20.02, text: "Щепка"),
            TimedSubtitlePhrase(start: 20.1, end: 21.0, text: "Следом"),
            TimedSubtitlePhrase(start: 21.05, end: 24.0, text: "Третья порция")
        ]
        let chunked = LongformSubtitleRenderer.chunkTimedPhrases(phrases)
        #expect(chunked.count == 3)

        var windows: [(start: Double, end: Double)] = []
        for (index, phrase) in chunked.enumerated() {
            let next = index + 1 < chunked.count ? chunked[index + 1].start : nil
            guard let window = LongformSubtitleRenderer.displayWindow(
                start: phrase.start, end: phrase.end, totalDuration: 100.0, nextStart: next
            ) else { continue }
            windows.append((window.start, window.end))
        }
        #expect(windows.count == chunked.count)
        for index in 1..<windows.count {
            #expect(windows[index].start >= windows[index - 1].end - 0.0001,
                    "Нижний пол \(LongformSubtitleRenderer.minScreenPhraseSeconds) с перешагнул на следующую порцию")
        }

        // без соседа пол читаемости прежний, с соседнем — упирается в его старт
        #expect(LongformSubtitleRenderer.displayWindow(start: 20.0, end: 20.02, totalDuration: 100.0)?.end == 20.35)
        let crowded = LongformSubtitleRenderer.displayWindow(start: 20.0, end: 20.02, totalDuration: 100.0,
                                                            nextStart: 20.1)
        #expect(crowded?.end == 20.1)
    }

    @Test("текст порции собирается из токенов WhisperKit без разрыва слов")
    func testDisplayTextJoinsWordTokens() {
        // токены с их собственными пробелами → слитый вариант совпадает с текстом фразы
        let spacedTokens = makeWords([(" Я", 0, 1), (" фермер.", 1, 2)])
        #expect(TimedSubtitlePhrase.displayText(of: spacedTokens, parent: "Я фермер. А ты кто?") == "Я фермер.")
        // токены без пробелов → склейка через пробел
        let bareTokens = makeWords([("Я", 0, 1), ("фермер", 1, 2)])
        #expect(TimedSubtitlePhrase.displayText(of: bareTokens, parent: "Я фермер, и это не шутка") == "Я фермер")
    }

    @Test("окно показа не режет финальную реплику и не сдвигает поздние старты")
    func testDisplayWindow() {
        // прежний потолок `totalDuration − 2.0` съедал финальную реплику
        let final = LongformSubtitleRenderer.displayWindow(start: 758.0, end: 761.5, totalDuration: 761.8)
        #expect(final?.start == 758.0)
        #expect(final?.end == 761.5)

        // реплика, начавшаяся под интро-заставкой, включается сразу после неё
        let overlappingIntro = LongformSubtitleRenderer.displayWindow(start: 3.0, end: 6.0, totalDuration: 100.0)
        #expect(overlappingIntro?.start == 4.55)
        #expect(overlappingIntro?.end == 6.0)

        // целиком под заставкой — не показывается
        #expect(LongformSubtitleRenderer.displayWindow(start: 1.0, end: 4.4, totalDuration: 100.0) == nil)

        // нижний пол читаемости остался
        let tiny = LongformSubtitleRenderer.displayWindow(start: 20.0, end: 20.02, totalDuration: 100.0)
        #expect(tiny?.end == 20.35)

        // старты обычных реплик прежним безусловным `max(start, 4.55)` не тронуты
        let regular = LongformSubtitleRenderer.displayWindow(start: 42.31, end: 45.0, totalDuration: 100.0)
        #expect(regular?.start == 42.31)
        #expect(regular?.end == 45.0)
    }

    // MARK: - Интро-карточка: философский тезис вместо «цитаты» (B3.6)

    /// Контейнер интро-карточки ищем по анимации introTaglineFade; текстовые субслои —
    /// те, что несут отрисованный contents (золотая линия — только backgroundColor).
    private func findIntroCard(in overlay: CALayer) -> CALayer? {
        overlay.sublayers?.first { $0.animation(forKey: "introTaglineFade") != nil }
    }

    private func makeConcept() -> ThematicConcept {
        ThematicConcept(
            word: "СУДЬБА",
            tagline: "Случайных встреч не бывает.",
            philosophicalPremise: "Каждый выбор предопределён.",
            suggestedTitle: "Ты когда-нибудь задумывался, кто отвечает за твою жизнь?"
        )
    }

    @Test("интро-карточка: тезис эссе без кавычек, без атрибуции и без цитаты фильма")
    func testIntroCardShowsThesis() async throws {
        let renderer = LongformSubtitleRenderer()
        let concept = makeConcept()
        let renderSize = CGSize(width: 1920, height: 1080)
        let thesis = "Случайность — это маска выбора, который ты уже сделал."

        // 1. Единственная строка = тезис из стадии заземления, дословно
        let line = LongformSubtitleRenderer.resolveIntroLine(introThesis: thesis, concept: concept)
        #expect(line == thesis)

        // 2. Кавычки, пришедшие от модели, на карточке не появляются; атрибуции фильма нет
        let quoted = LongformSubtitleRenderer.resolveIntroLine(
            introThesis: " «Выбор уже сделан.» ", concept: concept)
        #expect(quoted == "Выбор уже сделан.")
        #expect(!quoted.contains("«") && !quoted.contains("»"))
        #expect(!quoted.contains("из фильма"))

        // 3. Цепочка фолбэков: introThesis → philosophicalPremise → tagline
        #expect(LongformSubtitleRenderer.resolveIntroLine(introThesis: nil, concept: concept)
                == concept.philosophicalPremise)
        var premiseless = concept
        premiseless.philosophicalPremise = "   "
        #expect(LongformSubtitleRenderer.resolveIntroLine(introThesis: "   ", concept: premiseless)
                == concept.tagline)
        // и на пустом концепте — пустая строка, а не выдуманная «цитата»
        var empty = concept
        empty.philosophicalPremise = ""
        empty.tagline = ""
        #expect(LongformSubtitleRenderer.resolveIntroLine(introThesis: nil, concept: empty).isEmpty)

        // 4. Кадр: под золотой линией ровно один текстовый блок
        let overlay = await renderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: [],
            acts: [],
            actStartTimes: [],
            totalDuration: 300.0,
            movieTitle: "Несуществующий Фильм",
            introThesis: thesis
        )
        guard let card = findIntroCard(in: overlay) else {
            Issue.record("Expected an intro tagline card container")
            return
        }
        #expect(card.sublayers?.contains { $0.backgroundColor != nil } == true)
        #expect(card.sublayers?.filter { $0.contents != nil }.count == 1)
    }

    @Test("тезис длиннее каппы режется по границе слова и честно помечен многоточием")
    func testIntroThesisIsCappedOnWordBoundary() {
        let long = String(repeating: "слово ", count: 40) + "хвостик"
        let line = LongformSubtitleRenderer.resolveIntroLine(introThesis: long, concept: makeConcept())
        #expect(line.count <= EssayTextGroundingService.maxIntroThesisChars)
        #expect(!line.isEmpty)
        // карточка и стадия заземления режут одной цепочкой: укорочение отмечено `…`,
        // иначе оборванная посреди мысли строка читается как законченная
        #expect(line.hasSuffix("…"))
        let lastWord = line.dropLast().split(separator: " ").last.map(String.init) ?? ""
        #expect(lastWord == "слово", "Каппа оборвала слово посреди буквы: „\(line)“")
    }

    @Test("прежний хардкод-цитатник фильмов не возвращается ни на одной старой паре триггеров")
    func testNoHardcodedQuotesRemain() {
        // Строки удалённого цитатника: прежний пред-монтажный фолбэк возвращал их по названиям
        // фильмов и словам темы — возвращаться они не имеют права ни на одной старой паре
        let forbidden = [
            "Никому не позволяй говорить, что ты не сможешь чего-то сделать. Даже мне.",
            "Мы встретились в странный период моей жизни.",
            "Мужчина, который не проводит время со своей семьей, никогда не станет настоящим мужчиной.",
            "Любовь — это единственное, способное выйти за пределы времени и пространства.",
            "Нет в нашем языке слова более вредного, чем „молодец“.",
            "Твой главный враг прячется там, где ты меньше всего будешь его искать.",
            "Либо ты умираешь героем, либо живешь до тех пор, пока не становишься злодеем."
        ]
        let triggers: [(movieTitle: String, word: String)] = [
            ("В погоне за счастьем", "СЧАСТЬЕ"),
            ("Бойцовский клуб", "КОНТРОЛЬ"),
            ("Крестный отец", "СЕМЬЯ"),
            ("Интерстеллар", "КОСМОС"),
            ("Одержимость", "ВЕЛИЧИЕ"),
            ("Револьвер", "ИЛЛЮЗИЯ"),
            ("Темный рыцарь", "ХАОС")
        ]

        for trigger in triggers {
            let concept = ThematicConcept(
                word: trigger.word,
                tagline: "\(trigger.word) — тезис эссе.",
                philosophicalPremise: "Посылка про \(trigger.word).",
                suggestedTitle: trigger.movieTitle
            )
            // без тезиса от заземления карточка показывает посылку концепта, а не цитату фильма
            let withoutThesis = LongformSubtitleRenderer.resolveIntroLine(
                introThesis: nil, concept: concept)
            #expect(!withoutThesis.isEmpty, "Интро-строка не должна исчезать совсем")
            #expect(withoutThesis == concept.philosophicalPremise)
            for phrase in forbidden {
                #expect(!withoutThesis.contains(phrase),
                        "Хардкод-цитата вернулась для пары \(trigger.movieTitle)/\(trigger.word)")
            }

            // с заземлённым тезисом — только он, никаких чужих фраз и никаких кавычек
            let withThesis = LongformSubtitleRenderer.resolveIntroLine(
                introThesis: "Случайных встреч не бывает.", concept: concept)
            #expect(withThesis == "Случайных встреч не бывает.")
            for phrase in forbidden {
                #expect(!withThesis.contains(phrase))
            }
        }

        // Живой источник деградации интро — жанровая матрица: без тезиса на экран уходит
        // посылка концепта, поэтому ни одна строка матрицы не имеет права быть цитатой фильма
        for cluster in GenreThematicTaxonomy.GenreCluster.allCases {
            for concept in GenreThematicTaxonomy.concepts(for: cluster) {
                let line = LongformSubtitleRenderer.resolveIntroLine(
                    introThesis: nil, concept: concept)
                for phrase in forbidden {
                    #expect(!line.contains(phrase),
                            "Реплика фильма вернулась в матрицу: \(cluster.rawValue)/\(concept.word)")
                }
            }
        }
    }

    // MARK: - Проекция тайминга субтитров в таймлайн эссе (LongformPipelineCoordinator)

    private func makeClip() -> TimeSegment { TimeSegment(start: 100.0, end: 130.0) }

    private func makeWhisperSegment() -> TranscriptSegment {
        TranscriptSegment(
            start: 104.0,
            end: 112.0,
            text: "Я фермер. А ты кто?",
            words: makeWords([
                (" Я", 104.0, 104.4),
                (" фермер.", 104.5, 105.4),
                (" А", 108.0, 108.2),
                (" ты", 108.4, 108.8),
                (" кто?", 109.0, 112.0)
            ])
        )
    }

    @Test("проекция фразы несёт слова и не выходит за вставку сцены")
    func testProjectPhraseCarriesWordsInsideInsert() throws {
        let clip = makeClip()
        let insertedStart = 42.0
        guard let phrase = LongformPipelineCoordinator.projectPhrase(
            makeWhisperSegment(), clip: clip, insertedStart: insertedStart
        ) else {
            Issue.record("Проекция потеряла реплику, целиком лежащую в сцене")
            return
        }

        // Инварианты: start ≥ insertedStart, end ≤ insertedStart + clip.duration, слова непусты
        #expect(phrase.start >= insertedStart)
        #expect(phrase.end <= insertedStart + clip.duration + 0.0001)
        #expect(!phrase.words.isEmpty)
        // Аффинная математика та же, что в цикле сборки: 104 − 100 = 4 → 42 + 4
        #expect(abs(phrase.start - 46.0) < 0.0001)
        #expect(abs(phrase.end - 54.0) < 0.0001)
        #expect(phrase.words.count == 5)
        // тайминги слов спроецированы тем же сдвигом
        #expect(abs((phrase.words.first?.start ?? 0) - 46.0) < 0.0001)
        // текст фразы — дословный фрагмент транскрипта, а не пересказ
        #expect(phrase.text == "Я фермер. А ты кто?")
        for word in phrase.words {
            #expect(word.start <= word.end + 0.0001)
            #expect(word.start >= insertedStart && word.end <= insertedStart + clip.duration + 0.0001)
        }
    }

    @Test("проекция клипует реплику по границе сцены")
    func testProjectPhraseClipsToSceneBoundary() throws {
        let clip = makeClip()
        // реплика начата в 126 с, а сцена кончается на 130 с: всё, что дальше, зритель не слышал
        let segment = TranscriptSegment(
            start: 126.0,
            end: 140.0,
            text: "Три слова слышно, два нет",
            words: makeWords([
                (" Три", 126.0, 126.5),
                (" слова", 127.0, 127.5),
                (" слышно,", 128.0, 129.5),
                (" два", 131.0, 131.5),
                (" нет", 135.0, 136.0)
            ])
        )
        guard let phrase = LongformPipelineCoordinator.projectPhrase(
            segment, clip: clip, insertedStart: 42.0
        ) else {
            Issue.record("Проекция потеряла начало реплики, звучащей в сцене")
            return
        }
        let insertedEnd = 42.0 + clip.duration
        #expect(abs(phrase.start - 68.0) < 0.0001)
        #expect(phrase.end <= insertedEnd + 0.0001)
        // неслышанные слова в субтитр не попадают
        #expect(phrase.words.count == 3)
        #expect(!phrase.text.contains("нет"))
        #expect(!phrase.text.contains("два"))
    }

    @Test("реплика целиком за пределами сцены не порождает субтитр")
    func testProjectPhraseDropsOutOfSceneSegments() {
        let clip = makeClip()
        let outside = TranscriptSegment(
            start: 200.0, end: 202.0, text: "Из другой сцены",
            words: makeWords([(" Из", 200.0, 200.5), (" другой", 200.6, 201.0), (" сцены", 201.1, 202.0)])
        )
        #expect(LongformPipelineCoordinator.projectPhrase(outside, clip: clip, insertedStart: 42.0) == nil)

        // и на пустом клипе арифметика не делит на ноль
        let zeroClip = TimeSegment(start: 100.0, end: 100.0)
        #expect(LongformPipelineCoordinator.projectPhrase(makeWhisperSegment(), clip: zeroClip, insertedStart: 42.0) == nil)
    }

    @Test("транскрипт без слов проецируется окном реплики и остаётся без пословных таймингов")
    func testProjectPhraseFallsBackToSegmentWindowWithoutWords() {
        let srtSegment = TranscriptSegment(start: 104.0, end: 112.0, text: "Реплика из SRT-сайдкара", words: [])
        guard let phrase = LongformPipelineCoordinator.projectPhrase(
            srtSegment, clip: makeClip(), insertedStart: 42.0
        ) else {
            Issue.record("SRT-реплика пропала из таймлайна")
            return
        }
        #expect(phrase.words.isEmpty)
        #expect(abs(phrase.start - 46.0) < 0.0001)
        #expect(abs(phrase.end - 54.0) < 0.0001)
        #expect(phrase.text == "Реплика из SRT-сайдкара")
    }

    @Test("реплика без слышимых слов после дрейфа таймингов остаётся в субтитрах окном")
    func testProjectPhraseKeepsCueWhenAllWordsDriftedOutOfScene() {
        let clip = makeClip()
        // DTW-дрейф: окно реплики пересекает сцену (128 < 130), но ВСЕ слова уехали за её
        // конец — раньше `projectPhrase` возвращал nil, и реплика исчезала из эфира молча
        let drifted = TranscriptSegment(
            start: 128.0,
            end: 140.0,
            text: "Реплика ушла из тайминга",
            words: makeWords([(" ушла", 131.0, 131.5), (" из", 132.0, 132.5), (" тайминга", 133.0, 136.0)])
        )
        guard let phrase = LongformPipelineCoordinator.projectPhrase(
            drifted, clip: clip, insertedStart: 42.0
        ) else {
            Issue.record("Реплика потеряна из субтитров без счётчика и без notice")
            return
        }
        #expect(phrase.words.isEmpty, "Фолбэк идёт той же веткой, что SRT-сайдкар без слов")
        // окно реплики, клампнутое по вставке сцены: 128→130 даёт 70→72
        #expect(abs(phrase.start - 70.0) < 0.0001)
        #expect(abs(phrase.end - 72.0) < 0.0001)
        #expect(phrase.text == "Реплика ушла из тайминга")

        // и слышимые слова по-прежнему несёт свою разбивку, а не окно
        let audible = LongformPipelineCoordinator.projectPhrase(makeWhisperSegment(), clip: clip,
                                                               insertedStart: 42.0)
        #expect(!(audible?.words.isEmpty ?? true))
    }

    // MARK: - Молчание вырезается, а не сжигает реплику (B3.5)

    @Test("молчание вырезается из тайминга, а не сжигает реплику целиком")
    func testVoicedPortionsCutSilenceInsteadOfDroppingCue() {
        let portions = LongformPipelineCoordinator.voicedPortions(
            of: 10.0...20.0,
            excluding: [TimeSegment(start: 19.5, end: 30.0)],
            minVoicedFragment: LongformPipelineCoordinator.minVoicedFragmentSeconds
        )
        // раньше одно касание wordlessSpans выбрасывало всю реплику
        #expect(portions.count == 1)
        #expect(abs((portions.first?.lowerBound ?? 0) - 10.0) < 0.0001)
        #expect(abs((portions.first?.upperBound ?? 0) - 19.5) < 0.0001)
    }

    @Test("фраза целиком в молчании отбрасывается")
    func testVoicedPortionsEmptyWhenCueIsFullySilent() {
        let portions = LongformPipelineCoordinator.voicedPortions(
            of: 10.0...12.0,
            excluding: [TimeSegment(start: 9.0, end: 30.0)],
            minVoicedFragment: LongformPipelineCoordinator.minVoicedFragmentSeconds
        )
        #expect(portions.isEmpty)
    }

    @Test("озвученный остаток короче 0.4 с отбрасывает фразу")
    func testVoicedPortionsDiscardSubThresholdRemainder() {
        let portions = LongformPipelineCoordinator.voicedPortions(
            of: 10.0...20.0,
            excluding: [TimeSegment(start: 10.05, end: 30.0)],
            minVoicedFragment: LongformPipelineCoordinator.minVoicedFragmentSeconds
        )
        #expect(portions.isEmpty)
    }

    @Test("короткие озвученные фрагменты склеиваются с соседом")
    func testVoicedPortionsStitchShortFragments() {
        let portions = LongformPipelineCoordinator.voicedPortions(
            of: 10.0...12.0,
            excluding: [TimeSegment(start: 11.9, end: 11.95)],
            minVoicedFragment: LongformPipelineCoordinator.minVoicedFragmentSeconds
        )
        #expect(portions.count == 1)
        #expect(abs((portions.first?.lowerBound ?? 0) - 10.0) < 0.0001)
        #expect(abs((portions.first?.upperBound ?? 0) - 12.0) < 0.0001)
    }

    @Test("щепка речи вдали от фразы не раздувает субтитр через всю тихую сцену")
    func testVoicedPortionsDoNotInflateAcrossLongSilence() {
        let portions = LongformPipelineCoordinator.voicedPortions(
            of: 10.0...20.0,
            excluding: [TimeSegment(start: 11.0, end: 19.8)],
            minVoicedFragment: LongformPipelineCoordinator.minVoicedFragmentSeconds
        )
        #expect(portions.count == 1)
        #expect(abs((portions.first?.upperBound ?? 0) - 11.0) < 0.0001)
        #expect(portions.first.map { $0.upperBound - $0.lowerBound } ?? 99 < 8.0)
    }

    @Test("часть фразы в озвученном интервале несёт только слышимые слова")
    func testPhraseClippedToVoicedRange() {
        let clip = makeClip()
        guard let phrase = LongformPipelineCoordinator.projectPhrase(
            makeWhisperSegment(), clip: clip, insertedStart: 42.0
        ) else {
            Issue.record("Проекция потеряла реплику")
            return
        }
        // в кадре остаётся только первое предложение (до 105.4 с фильма → до 47.4 с эссе)
        guard let piece = LongformPipelineCoordinator.phrase(
            phrase, clippedTo: 46.0...47.4
        ) else {
            Issue.record("Озвученный интервал потерял фразу целиком")
            return
        }
        #expect(piece.words.count == 2)
        #expect(piece.text.contains("фермер"))
        #expect(!piece.text.contains("кто"))
        #expect(piece.start >= phrase.start - 0.0001)
        #expect(piece.end <= 47.4 + 0.0001)
        #expect(piece.end > piece.start)

        // интервал без слов — ничего не показывает
        #expect(LongformPipelineCoordinator.phrase(phrase, clippedTo: 60.0...61.0) == nil)
    }

    @Test("разбивка проецированной фразы покрывает всю её длительность")
    func testProjectedPhraseChunksCoverWholeUtterance() {
        let phrase = makeSpokenPhrase()
        let chunks = LongformSubtitleRenderer.chunkTimedPhrases([phrase])
        guard let first = chunks.first, let last = chunks.last else {
            Issue.record("Разбивка не вернула ни одной порции")
            return
        }
        #expect(first.start == phrase.start)
        #expect(last.end == phrase.end)
        let voiced = chunks.reduce(0.0) { $0 + ($1.end - $1.start) }
        #expect(voiced >= phrase.end - phrase.start - 0.0001)
    }
}
