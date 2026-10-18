import AppKit
import AVFoundation
import CoreGraphics

/// Модель таймированной реплики субтитра для длинного ролика
struct TimedSubtitlePhrase: Sendable, Equatable {
    let start: Double
    let end: Double
    let text: String
    /// Пословные тайминги реплики (`WordTimestamp` из Whisper-транскрипта). Экранная разбивка
    /// держится именно их, а не числа символов, — иначе кью разъезжаются с голосом
    /// (в живом прогоне длительности реплик гуляли от 0.02 с до 27.68 с).
    /// Пусто только у SRT/VTT-сайдкаров без слов: для них остаётся символьная ветка фолбэка.
    let words: [WordTimestamp]

    init(start: Double, end: Double, text: String, words: [WordTimestamp] = []) {
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

extension TimedSubtitlePhrase {
    /// Текст экранной порции, собранный по её словам. Токены WhisperKit несут свои пробелы и
    /// знаки препинания (« Я», « фермер.»), поэтому слитая склейка воспроизводит реплику
    /// точнее, чем склейка через пробел; берём тот вариант, который действительно встречается
    /// в тексте родительской фразы. Тексты при этом НЕ переписываются — порция остаётся
    /// дословным фрагментом транскрипта. Второй копии этой сборки в проекте нет:
    /// приватные хелперы `TranscriptMetrics` чинят тайминги кью, а не собирают строку на экран.
    static func displayText(of words: [WordTimestamp], parent: String) -> String {
        let glued = collapseWhitespace(words.map(\.word).joined())
        let spaced = collapseWhitespace(
            words.map { $0.word.trimmed }.filter { !$0.isEmpty }.joined(separator: " "))
        let haystack = collapseWhitespace(parent)
        if !glued.isEmpty, haystack.range(of: glued) != nil { return glued }
        if !spaced.isEmpty, haystack.range(of: spaced) != nil { return spaced }
        return glued.isEmpty ? spaced : glued
    }

    /// Пробельные цепочки свёрнуты в один пробел: сравнение фрагмента с текстом фразы не должно
    /// зависеть от того, сколько пробелов оставил WhisperKit между токенами
    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Протокол отрисовщика брендовых титров и кинематографических оверлеев Shortcast для длинных роликов (SOLID: ISP/DIP)
protocol LongformSubtitleRenderingProtocol: Sendable {
    /// Создает анимированный оверлейный CALayer для AVVideoCompositionCoreAnimationTool.
    /// Включает субтитры реплик, синхронизированные по СЛОВАМ транскрипта,
    /// вступительную карточку с философским тезисом эссе, вспышку логотипа и водяной знак.
    /// `acts`/`actStartTimes` сохранены в сигнатуре ради модели, редактора и метаданных:
    /// карточки смены актов в кадр БОЛЬШЕ НЕ выводятся (зрительский вердикт — «ЧАСТЬ N»
    /// с названием и таглайном резало посреди слова).
    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        actStartTimes: [Double],
        totalDuration: Double
    ) async -> CALayer

    /// `movieTitle` остаётся в сигнатуре (общий контракт оверлея с превью и манифестом), но
    /// на кадр не влияет вовсе: атрибуция «— из фильма „…"» ушла вместе с кавычками, а
    /// единственная строка интро — `introThesis` (следующая перегрузка).
    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        actStartTimes: [Double],
        totalDuration: Double,
        movieTitle: String
    ) async -> CALayer

    /// `introThesis` — философский тезис эссе (`arc.introThesis` из стадии заземления текстов):
    /// единственная строка интро-карточки, без кавычек и без атрибуции.
    /// nil — деградация на тезис самого концепта (`philosophicalPremise`, затем `tagline`),
    /// никогда — на дословную «цитату»: экран не имеет права показывать реплику,
    /// которую зритель в фильме не слышал (`arc.introQuote` остаётся в описании YouTube).
    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        actStartTimes: [Double],
        totalDuration: Double,
        movieTitle: String,
        introThesis: String?
    ) async -> CALayer

    /// Генерирует статический кадр для SwiftUI превью в фирменном стиле Shortcast
    func renderPreviewImage(
        renderSize: CGSize,
        concept: ThematicConcept,
        currentPhrase: String?
    ) -> CGImage?
}

extension LongformSubtitleRenderingProtocol {
    /// Дефолт для конформеров без собственной интро-строки. `introThesis` здесь НЕ
    /// игнорируется: единственный канал, доступный дефолту, — сам `concept`, поэтому
    /// собранный по монтажу тезис эссе передаётся как `philosophicalPremise` копии концепта.
    /// Прежний вариант молча подставлял посылку темы, и карточка показывала не тот текст,
    /// который ей доверил координатор.
    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        actStartTimes: [Double],
        totalDuration: Double,
        movieTitle: String,
        introThesis: String?
    ) async -> CALayer {
        var presented = concept
        let thesis = introThesis?.trimmed ?? ""
        if !thesis.isEmpty { presented.philosophicalPremise = thesis }
        return await makeOverlayLayer(
            renderSize: renderSize,
            concept: presented,
            timedPhrases: timedPhrases,
            acts: acts,
            actStartTimes: actStartTimes,
            totalDuration: totalDuration,
            movieTitle: movieTitle
        )
    }

    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        actStartTimes: [Double],
        totalDuration: Double,
        movieTitle: String
    ) async -> CALayer {
        await makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: acts,
            actStartTimes: actStartTimes,
            totalDuration: totalDuration
        )
    }

    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase],
        acts: [LongformAct],
        totalDuration: Double
    ) async -> CALayer {
        await makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: acts,
            actStartTimes: [],
            totalDuration: totalDuration,
            movieTitle: ""
        )
    }

    func makeOverlayLayer(
        renderSize: CGSize,
        concept: ThematicConcept,
        timedPhrases: [TimedSubtitlePhrase]
    ) async -> CALayer {
        await makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: [],
            actStartTimes: [],
            totalDuration: timedPhrases.last?.end ?? 300.0
        )
    }
}
