import Testing
import Foundation
@testable import Shortcast

@Suite("EssayDirectorService: end-to-end без LLM — цепочка фолбэков композиции (§2d)")
struct EssayDirectorServiceTests {

    private let concept = ThematicConcept(
        word: "Эго", tagline: "Ты играешь в игру",
        philosophicalPremise: "Вещи начинают владеть тобой",
        suggestedTitle: "Иллюзия комфорта", accentColorHex: "#F5D020")

    /// Плотный транскрипт ~1600с: 40 реплик по 20-40с с лексикой темы.
    private func makeTranscript() -> Transcript {
        var segments: [TranscriptSegment] = []
        var start = 20.0
        let lines = [
            "Здесь нет правил, есть только игра.",
            "Ты думаешь, что контролируешь стол, но стол контролирует тебя.",
            "Каждый игрок уверен, что он особый.",
            "Эго не проигрывает — оно просто меняет правила.",
            "Он сказал: дом — это не стены, это привычка.",
            "Ставки растут, а воздух кончается.",
            "Никто не выходит из игры первым.",
            "Она запомнила каждое его правило.",
            "Ключ от комнаты носит тот, кто боится выйти.",
            "Проиграть один раз — значит понять игру.",
            "Он считал, что дилер его друг.",
            "Дилер улыбался и считал чужие страхи.",
            "Три карты решают больше, чем тридцать лет.",
            "Внутри каждого казино есть пустая комната.",
            "Он запер её изнутри и назвал это победой.",
            "Правило первое: не верить своим глазам.",
            "Правило второе: не верить своим правилам.",
            "Она ставила на то, чего уже не было.",
            "Свет мигнул, и стол остался один.",
            "Кто-то забрал фишки, кто-то — историю.",
            "Игра кончается, когда перестаёшь считать.",
            "Он считал до ста и начал заново.",
            "Дверь была открыта всё это время.",
            "За открытой дверью — ещё один стол.",
            "Она села и впервые не сделала ставки.",
            "Тихий ход решает громкий конфликт.",
            "Все ждали финала, финал ждал их.",
            "Он ушёл, оставив пиджак на спинке.",
            "В кармане лежал ключ и записка.",
            "На записке было только его имя.",
            "Имя оказалось паролем к пустой комнате.",
            "Пустая комната была самой дорогой.",
            "Её продали на аукционе молчания.",
            "Молчание — единственная честная ставка.",
            "Он поднял руку и опустел стол.",
            "Свет включили — игроков не было.",
            "Осталась колода и чужое пальто.",
            "Пальто пахло снегом и отпуском.",
            "Отпуск кончился вместе с деньгами.",
            "Деньги вернулись, а он — нет."
        ]
        for (index, line) in lines.enumerated() {
            let duration = 20.0 + Double(index % 3) * 5.0
            segments.append(TranscriptSegment(
                start: start, end: start + duration, text: line))
            start += duration + 3.0
        }
        return Transcript(segments: segments, language: "ru")
    }

    /// Прогресс вызывается синхронно из того же задания — коллектор однопоточный.
    private final class ProgressRecorder: @unchecked Sendable {
        private(set) var entries: [(Double, String)] = []
        func record(_ fraction: Double, _ step: String) { entries.append((fraction, step)) }
    }

    @Test("composeArc без контейнера: 4 акта в каноническом порядке, ни одна сцена не выдумана")
    func composeArcWithoutLLMFallsBackToHeuristic() async {
        let transcript = makeTranscript()
        let filmDuration = transcript.segments.last!.end + 40.0
        let progress = ProgressRecorder()

        let result = await EssayDirectorService().composeArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            beats: nil,
            llmActs: nil,
            cultMoments: [],
            filmDuration: filmDuration,
            targetDuration: 780.0,
            llm: nil
        ) { frac, step in
            progress.record(frac, step)
        }

        let arc = result.arc
        #expect(arc.acts.count == 4)
        #expect(arc.acts.map(\.type) == [.hook, .downfall, .struggle, .catharsis])
        #expect(arc.concept.word == "Эго")
        #expect(arc.cultMoments.isEmpty)
        // без LLM у актов нет тэглайнов — карточка рендерится как до раунда
        #expect(arc.acts.allSatisfy { $0.tagline == nil })

        // отчёт: бит-карты нет → легаси-окна; источник каждого акта — не LLM
        #expect(!result.report.usedBeatMap)
        #expect(result.report.actBudgets.count == 4)
        #expect(result.report.terminalClips.isEmpty)
        #expect(result.report.actOutcomes.allSatisfy { $0.source != .llm })

        // Инварианты механики: все сегменты валидны и внутри фильма,
        // между всеми актами — без перекрытий с буфером 25с (дедуп меню)
        let all = arc.acts.flatMap { $0.segments }
        #expect(!all.isEmpty)
        for segment in all {
            #expect(segment.start >= 0 && segment.end > segment.start)
            #expect(segment.end <= filmDuration)
        }
        for (i, a) in all.enumerated() {
            for b in all.dropFirst(i + 1) {
                let overlaps = max(a.start - 25.0, b.start) < min(a.end + 25.0, b.end)
                #expect(!overlaps, "сегменты \(a) и \(b) пересекаются ближе чем на 25с")
            }
        }

        // Прогресс: монотонен, старт 0.06, финал 0.24 — дальше эстафета у рендера
        let steps = progress.entries
        #expect(steps.map(\.0) == steps.map(\.0).sorted())
        #expect(steps.first?.0 == 0.06)
        #expect(steps.last?.0 == 0.24)
        #expect(steps.contains { $0.1.contains("Композиция акта IV") })
    }

    @Test("composeArc с бит-картой: окна актов идут по битам, а не по хардкоду")
    func composeArcUsesBeatMapWindows() async {
        let transcript = makeTranscript()
        let filmDuration = transcript.segments.last!.end + 40.0
        // 4 бита по такту фильма — окна актов строятся по ним, а не по хардкоду
        let beats = [
            FilmBeat(name: "Стол", positionPercentStart: 0, positionPercentEnd: 20,
                     oneLine: "Игрок садится за стол"),
            FilmBeat(name: "Ставки", positionPercentStart: 20, positionPercentEnd: 45,
                     oneLine: "Ставки растут"),
            FilmBeat(name: "Дверь", positionPercentStart: 45, positionPercentEnd: 75,
                     oneLine: "Находит открытую дверь"),
            FilmBeat(name: "Пустой стол", positionPercentStart: 75, positionPercentEnd: 100,
                     oneLine: "Игроков больше нет")
        ]

        let result = await EssayDirectorService().composeArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            beats: beats,
            llmActs: nil,
            cultMoments: [],
            filmDuration: filmDuration,
            targetDuration: 780.0,
            llm: nil
        ) { _, _ in }

        #expect(result.report.usedBeatMap)
        // окна монотонны и покрывают фильм: акт I начинается с 0, акт IV доходит до конца
        let windows = result.report.actWindows
        #expect(windows.count == 4)
        #expect(windows[0].lowerBound == 0)
        #expect(windows[3].upperBound >= filmDuration - 1)
        for index in 1..<windows.count {
            #expect(windows[index].lowerBound >= windows[index - 1].lowerBound)
        }
        // каждый акт собран из своего окна
        for (actIndex, act) in result.arc.acts.enumerated() {
            let window = windows[actIndex]
            #expect(act.segments.allSatisfy {
                $0.start >= window.lowerBound - 0.01 && $0.end <= window.upperBound + 0.01
            })
        }
    }
}
