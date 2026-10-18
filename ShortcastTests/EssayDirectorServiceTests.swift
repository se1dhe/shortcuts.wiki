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

    /// Хвост титров: 31 огрызок по 0.1–5.5с с паузами в десятки секунд — ровно то, что
    /// скорер по диалогам достать не может (измеренный хвост «Бегущего по лезвию 2049»).
    private func garbageTail(from start: Double, to end: Double, count: Int = 31) -> [TranscriptSegment] {
        let fragments = ["*Retard*", "one", "-", "Ии", "Ммм", "тише"]
        var segments: [TranscriptSegment] = []
        let step = (end - start) / Double(count)
        for index in 0..<count {
            let segStart = start + Double(index) * step
            segments.append(TranscriptSegment(
                start: segStart, end: segStart + 0.1 + Double(index % 5) * 1.35,
                text: fragments[index % fragments.count], avgLogprob: -1.6, noSpeechProb: 0.7))
        }
        return segments
    }

    /// Огрызки внутри самого финального клипа [1947,1992]: плотность обязана считаться
    /// по сумме нескольких фрагментов, иначе ветка words/density не покрыта вовсе.
    private func inClipFragments(count: Int, wordsPerFragment: Int) -> [TranscriptSegment] {
        let vocabulary = ["зря", "ты", "не", "дал", "мне", "умереть", "тише", "дыши"]
        return (0..<count).map { index in
            let words = (0..<wordsPerFragment).map { vocabulary[(index + $0) % vocabulary.count] }
            let start = 1950.0 + Double(index) * 6.0
            return TranscriptSegment(
                start: start, end: start + 2.0, text: words.joined(separator: " "),
                avgLogprob: -1.6, noSpeechProb: 0.7)
        }
    }

    /// Прогресс вызывается синхронно из того же задания — коллектор однопоточный.
    private final class ProgressRecorder: @unchecked Sendable {
        private(set) var entries: [(Double, String)] = []
        func record(_ fraction: Double, _ step: String) { entries.append((fraction, step)) }
    }

    @Test("composeArc без контейнера: 4 акта в каноническом порядке, ни одна сцена не выдумана")
    func composeArcWithoutLLMFallsBackToHeuristic() async {
        // Фильм на 2000с с хвостом огрызков: без этого хвоста механический якорь финала
        // не срабатывает, и нижний цикл по terminalClips не проверял бы ничего
        let transcript = Transcript(
            segments: makeTranscript().segments + garbageTail(from: 1160, to: 1980), language: "ru")
        let filmDuration = 2000.0
        let progress = ProgressRecorder()

        let result = await EssayDirectorService().composeArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            beats: nil,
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
        // D17: якорь финала в этой фикстуре обязан существовать — иначе проверки ниже
        // проходят и на пустом массиве
        #expect(!result.report.terminalClips.isEmpty)
        for clip in result.report.terminalClips {
            #expect(clip.duration >= EssayDirectorService.wordlessClipMinDuration - 0.01)
            #expect(clip.duration <= EssayDirectorService.wordlessClipMaxDuration + 0.01)
            #expect(abs(clip.end - (filmDuration - EssayDirectorService.wordlessTailMargin)) < 0.01)
        }
        #expect(result.arc.wordlessSpans == result.report.terminalClips)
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
        let filmDuration = transcript.segments.reduce(0.0) { max($0, $1.end) } + 40.0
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

    // MARK: - D7: granularity кандидатов

    @Test("sceneTargetDuration: коридор 24–60с ≈ трети бюджета акта")
    func testSceneTargetDurationCorridor() {
        // канонические бюджеты 780с: акт I (93.6) → 3 сцены, акты II/III упираются в потолок
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 93.6) - 31.2) < 0.01)
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 257.4) - 60.0) < 0.01)
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 273.0) - 60.0) < 0.01)
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 180.0) - 60.0) < 0.01)
        // акт IV (156с) → 52с = три сцены; маленький бюджет не дробится ниже пола 24с
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 156.0) - 52.0) < 0.01)
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 20.0) - 24.0) < 0.01)
        #expect(abs(EssayDirectorService.sceneTargetDuration(budget: 72.0) - 24.0) < 0.01)
        // старый таргет min(budget, 85) схлопывал акт из 5 сцен в одну — пол и потолок обязательны
        #expect(EssayDirectorService.sceneTargetDuration(budget: 156.0) < 85.0)
    }

    // MARK: - B2/D1: релаксация окна только вперёд

    @Test("forwardRelaxedWindow: пол = хронологичный старт, верх тянется вперёд, за плёнку не выходит")
    func testForwardRelaxedWindowMovesOnlyForward() {
        // бюджет 156с: 2 бюджета = 312с вперёд — дальше границы окна
        let relaxed = EssayDirectorService.forwardRelaxedWindow(window: 1000.0...1500.0,
                                                                minStart: 1200.0, budget: 156.0,
                                                                filmEnd: 2000.0)
        #expect(abs(relaxed.lowerBound - 1200.0) < 0.01)
        #expect(abs(relaxed.upperBound - 1512.0) < 0.01)
        // маленький бюджет: горизонт доборки (starvedWidenForwardSeconds) длиннее 2 бюджетов
        let reach = EssayDirectorService.forwardRelaxedWindow(window: 1000.0...1200.0,
                                                              minStart: 1100.0, budget: 30.0,
                                                              filmEnd: 2000.0)
        #expect(abs(reach.lowerBound - 1100.0) < 0.01)
        #expect(abs(reach.upperBound - (1100.0 + EssayDirectorService.starvedWidenForwardSeconds)) < 0.01)
        // реальный конец плёнки — потолок: вперёд можно только до него
        let capped = EssayDirectorService.forwardRelaxedWindow(window: 1000.0...1900.0,
                                                              minStart: 1800.0, budget: 300.0,
                                                              filmEnd: 2000.0)
        #expect(abs(capped.upperBound - 2000.0) < 0.01)
        // акт начался за концом плёнки — окно вырожденное, ни одногоbackward-градуса
        let beyond = EssayDirectorService.forwardRelaxedWindow(window: 1000.0...1900.0,
                                                              minStart: 2500.0, budget: 100.0,
                                                              filmEnd: 2000.0)
        #expect(beyond.lowerBound == beyond.upperBound)
        #expect(abs(beyond.lowerBound - 2500.0) < 0.01)
        // главный инвариант: пол не занижается никогда, при любом раскладе
        let filmEnd = 2000.0
        for minStart in stride(from: 0.0, through: 2400.0, by: 250.0) {
            let window = 1000.0...1500.0
            let candidate = EssayDirectorService.forwardRelaxedWindow(window: window,
                                                                     minStart: minStart,
                                                                     budget: 120.0, filmEnd: filmEnd)
            #expect(candidate.lowerBound == max(window.lowerBound, minStart))
            // вперёд — до конца плёнки; за неё окно не выходит, пока за неё не ушёл сам пол
            #expect(candidate.upperBound <= max(filmEnd, candidate.lowerBound) + 0.01)
            #expect(candidate.upperBound >= candidate.lowerBound)
        }
    }

    // MARK: - B2: озвученные секунды вместо хронометража

    @Test("voicedDuration: молчаливый футаж даёт ноль, частичная речь — долю бюджета")
    func testVoicedDurationCountsOnlySpeech() {
        let speech = [
            TranscriptSegment(start: 100, end: 130, text: "Речь в первой половине."),
            TranscriptSegment(start: 200, end: 210, text: "Короткая реплика."),
            TranscriptSegment(start: 400, end: 500, text: "Полностью озвученный кадр.")
        ]
        let transcript = Transcript(segments: speech, language: "ru")
        // 60с клипа с 30с речи = 30с озвученного времени
        #expect(abs(EssayDirectorService.voicedDuration(
            segments: [TimeSegment(start: 100, end: 160)], transcript: transcript) - 30.0) < 0.01)
        // 200с тишины — ровно ноль: такой кадр не закрывает ни одного бюджета
        #expect(abs(EssayDirectorService.voicedDuration(
            segments: [TimeSegment(start: 1000, end: 1200)], transcript: transcript)) < 0.001)
        // полныйspeech-клип = свой хронометраж; сумма по двум клипам
        #expect(abs(EssayDirectorService.voicedDuration(
            segments: [TimeSegment(start: 400, end: 500), TimeSegment(start: 200, end: 220)],
            transcript: transcript) - 110.0) < 0.01)
        // пустой монтаж и вырожденный клип — 0, а не деление на ноль
        #expect(EssayDirectorService.voicedDuration(segments: [], transcript: transcript) == 0)
        #expect(EssayDirectorService.voicedDuration(
            segments: [TimeSegment(start: 50, end: 50)], transcript: transcript) == 0)
    }

    @Test("isWindowStarved: тот же порог 25%, что у TranscriptMetrics.coverage, а не у тишины 10%")
    func testIsWindowStarvedUsesSharedCoverage() {
        let cues = [TranscriptSegment(start: 0, end: 100, text: "Речь только в начале окна.")]
        // 100с речи на 1000с окна = 0.1: голодно для акта (порог 0.25), но это ровно тот
        // же замер, что `TranscriptMetrics.coverage` — вторая реализация покрытия запрещена
        #expect(EssayDirectorService.isWindowStarved(segments: cues, window: 0...1000, minStart: 0))
        #expect(abs(TranscriptMetrics.coverage(segments: cues, in: 0...1000) - 0.1) < 0.001)
        // 250с речи на 1000с = 0.25 — порога касание, окно уже не голодает
        let edge = [TranscriptSegment(start: 0, end: 250, text: "Плотнее.")]
        #expect(!EssayDirectorService.isWindowStarved(segments: edge, window: 0...1000, minStart: 0))
    }

    // MARK: - B2: монотонная огибающая порядка эссе

    private func act(_ type: LongformActType, _ segments: [TimeSegment]) -> LongformAct {
        LongformAct(type: type, title: type.rawValue, dramaticBeat: "", segments: segments)
    }

    @Test("monotonicEnvelope: перемотка назад снимается, порядок эссе строго вперёд")
    func testMonotonicEnvelopeRemovesRewind() throws {
        // форма прогона 2026-10-18: акт III кончается на 8046.8с, акт IV начинается на 7349.4с
        let acts = [
            act(.hook, [TimeSegment(start: 100, end: 160)]),
            act(.downfall, [TimeSegment(start: 3000, end: 3060)]),
            act(.struggle, [TimeSegment(start: 7986.8, end: 8046.8)]),
            act(.catharsis, [TimeSegment(start: 7349.4, end: 7400.0),
                             TimeSegment(start: 8100.0, end: 8160.0)])
        ]
        let envelope = EssayDirectorService.monotonicEnvelope(acts: acts)
        #expect(envelope.dropped.count == 1)
        #expect(envelope.dropped.first?.actIndex == 3)
        #expect(envelope.dropped.first?.segments == [TimeSegment(start: 7349.4, end: 7400.0)])
        // акт IV теряет только перемотку и остаётся непустым
        #expect(envelope.acts[3].segments == [TimeSegment(start: 8100.0, end: 8160.0)])
        // инвариант: каждый следующий акт начинается не раньше конца предыдущего
        var boundary = 0.0
        for aligned in envelope.acts {
            for segment in aligned.segments {
                #expect(segment.start >= boundary - 0.01)
                boundary = max(boundary, segment.end)
            }
        }
        let notice = try #require(envelope.notice)
        #expect(notice.contains("снято 1 сегм. раньше границ актов"))
        #expect(notice.contains("акт IV"))
        #expect(notice.contains("7349–7400с"))
        #expect(notice.contains("раньше границы 8046с"))
        // «акт опустел» печатается только если у акта не осталось сегментов
        #expect(!notice.contains("акт опустел"))
    }

    @Test("monotonicEnvelope: опустевший акт помечен, чистый монтаж не порождает notice")
    func testMonotonicEnvelopeMarksEmptiedActAndStaysSilentWhenClean() throws {
        let emptying = EssayDirectorService.monotonicEnvelope(acts: [
            act(.hook, [TimeSegment(start: 100, end: 600)]),
            act(.downfall, [TimeSegment(start: 200, end: 300)])
        ])
        #expect(emptying.acts[1].segments.isEmpty)
        let notice = try #require(emptying.notice)
        #expect(notice.contains("акт II"))
        #expect(notice.contains("акт опустел"))
        // внутриактная перемотка снимается так же, как межактная
        let intraAct = EssayDirectorService.monotonicEnvelope(acts: [
            act(.hook, [TimeSegment(start: 500, end: 600), TimeSegment(start: 100, end: 150)])
        ])
        #expect(intraAct.acts[0].segments == [TimeSegment(start: 500, end: 600)])
        #expect(intraAct.dropped.first?.segments == [TimeSegment(start: 100, end: 150)])
        // хронологичный монтаж — ноль снятого и ноль строк деградации
        let clean = EssayDirectorService.monotonicEnvelope(acts: [
            act(.hook, [TimeSegment(start: 100, end: 160)]),
            act(.downfall, [TimeSegment(start: 300, end: 360)]),
            act(.struggle, [TimeSegment(start: 900, end: 960)]),
            act(.catharsis, [TimeSegment(start: 1500, end: 1560), TimeSegment(start: 1900, end: 1950)])
        ])
        #expect(clean.dropped.isEmpty)
        #expect(clean.notice == nil)
        #expect(clean.acts.map(\.segments) == [
            [TimeSegment(start: 100, end: 160)], [TimeSegment(start: 300, end: 360)],
            [TimeSegment(start: 900, end: 960)],
            [TimeSegment(start: 1500, end: 1560), TimeSegment(start: 1900, end: 1950)]
        ])
    }

    // MARK: - B2: кандидат-спаситель пустого акта

    private func candidate(id: Int, start: Double, end: Double, coverage: Double,
                           score: Double = 50) -> SceneCandidate {
        SceneCandidate(
            id: id, range: TimeSegment(start: start, end: end), duration: end - start,
            wordsPerSecond: 2.0, speechCoverage: coverage, preview: "превью",
            cultMomentIndexes: [], score: score, isCultExpansion: false)
    }

    @Test("rescueCandidate: максимум озвучки среди невспользованных, строго вперёд и в плёнке")
    func testRescueCandidatePicksBestSpeech() throws {
        let used = [TimeSegment(start: 1670, end: 1714)]
        let pool = [
            candidate(id: 1, start: 1800, end: 1860, coverage: 0.5, score: 10),
            candidate(id: 2, start: 1900, end: 1960, coverage: 0.9, score: 20),
            candidate(id: 3, start: 2000, end: 2060, coverage: 0.95, score: 30),
            candidate(id: 4, start: 1200, end: 1260, coverage: 1.0, score: 40),
            candidate(id: 5, start: 1700, end: 1760, coverage: 0.99, score: 50),
            candidate(id: 6, start: 1730, end: 1790, coverage: 0.99, score: 60)
        ]
        // пол 1715с, плёнка 2000с: id3 за концом плёнки, id4 и id5 раньше пола,
        // id6 наступает на занятый материал в буфере 25с → остаётся id2 (0.9)
        let picked = try #require(EssayDirectorService.rescueCandidate(
            from: pool, minStart: 1715, filmEnd: 2000, usedRanges: used))
        #expect(picked.id == 2)
        // речевой гейт директора: кандидат с 0.30 не спасает акт
        #expect(EssayDirectorService.rescueCandidate(
            from: [candidate(id: 7, start: 1800, end: 1860, coverage: 0.30)],
            minStart: 1715, filmEnd: 2000, usedRanges: []) == nil)
        // тот же кандидат ровно на пороге 0.35 берётся
        #expect(EssayDirectorService.rescueCandidate(
            from: [candidate(id: 8, start: 1800, end: 1860,
                             coverage: LongformNarrativeDirector.minClipSpeechCoverage)],
            minStart: 1715, filmEnd: 2000, usedRanges: [])?.id == 8)
        // ничего не подходит — nil: акт остаётся пустым, откатов нет
        #expect(EssayDirectorService.rescueCandidate(
            from: pool, minStart: 2100, filmEnd: 2200, usedRanges: []) == nil)
        // детерминизм при равном покрытии: сначала скор, потом старт, потом id
        let tie = EssayDirectorService.rescueCandidate(
            from: [candidate(id: 11, start: 1800, end: 1860, coverage: 0.8, score: 5),
                   candidate(id: 10, start: 1800, end: 1860, coverage: 0.8, score: 5)],
            minStart: 1715, filmEnd: 2000, usedRanges: [])
        #expect(tie?.id == 10)
    }

    @Test("underfilledActNotice и rescueNotice: пустой и поднаполненный акт видны с числами")
    func testActShortfallNoticesCarryNumbers() {
        let empty = EssayDirectorService.underfilledActNotice(
            actType: .catharsis, budget: 156, voiced: 0, segments: 0)
        #expect(empty.contains("акт пуст"))
        #expect(empty.contains("озвучено 0с из бюджета 156с (0%)"))
        #expect(empty.contains("сегментов 0"))
        #expect(empty.contains("синтетический молчаливый блок запрещён"))

        let thin = EssayDirectorService.underfilledActNotice(
            actType: .struggle, budget: 273, voiced: 61.4, segments: 3)
        #expect(thin.contains("акт поднаполнен"))
        #expect(thin.contains("озвучено 61с из бюджета 273с (22%)"))
        #expect(thin.contains("сегментов 3"))

        let rescue = EssayDirectorService.rescueNotice(
            actType: .catharsis, candidate: candidate(id: 4, start: 1900, end: 1960, coverage: 0.92),
            minStart: 1715, voiced: 55.2, budget: 156)
        #expect(rescue.contains("акт пуст после форвард-прохода"))
        #expect(rescue.contains("1900–1960с"))
        #expect(rescue.contains("речью 92%"))
        #expect(rescue.contains("вперёд от пола 1715с"))
        #expect(rescue.contains("озвучено 55с из бюджета 156с (35%)"))
    }

    // MARK: - D1/D6: голодное окно и добор вперёд

    @Test("isWindowStarved: реплики покрывают < 25% окна после minStart")
    func testIsWindowStarved() {
        let dense = [
            TranscriptSegment(start: 0, end: 300, text: "Первая половина диалога."),
            TranscriptSegment(start: 300, end: 600, text: "Вторая половина диалога.")
        ]
        #expect(!EssayDirectorService.isWindowStarved(segments: dense, window: 0...1000, minStart: 0))
        let sparse = [TranscriptSegment(start: 100, end: 200, text: "Одно предложение.")]
        #expect(EssayDirectorService.isWindowStarved(segments: sparse, window: 0...1000, minStart: 0))
        // minStart отсекает покрывающий материал — за ним окна нет вовсе
        #expect(EssayDirectorService.isWindowStarved(segments: dense, window: 0...1000, minStart: 900))
        // вырожденное окно (верх ≤ низ) — тоже голодное
        #expect(EssayDirectorService.isWindowStarved(segments: dense, window: 100...100, minStart: 0))
        // реальный хвост титров: 31 огрызок на 800с окна
        let garbage = garbageTail(from: 1200, to: 1990)
        #expect(EssayDirectorService.isWindowStarved(segments: garbage, window: 1200...2000, minStart: 1200))
    }

    // MARK: - D1/B2: добор не ломает порядок склейки, идёт вперёд и не молчит

    @Test("applyTopUp: докидка встаёт перед финалом акта, финал остаётся последним")
    func testTopUpKeepsFinaleLast() {
        // нехронологичный порядок LLM: [100-160, 700-760] + финал [300-360], который
        // валидатор правила 6 намеренно поставил последним
        let finale = TimeSegment(start: 300, end: 360)
        let act = [TimeSegment(start: 100, end: 160), TimeSegment(start: 700, end: 760), finale]
        let topped = EssayDirectorService.applyTopUp(
            into: act,
            additions: [TimeSegment(start: 800, end: 850), TimeSegment(start: 200, end: 250)],
            actType: .catharsis, starved: true, deficitPercent: 88, relaxedUpperBound: 2355)
        // предфинальный ряд акта 4 сортируется хронологически ВМЕСТЕ с доборкой, а финал
        // правила 6 остаётся последним: вставка доборки «кучей» перед финалом вернула бы
        // back-jump, который правило 8 убирает в актах I–III
        #expect(topped.segments == [
            TimeSegment(start: 100, end: 160), TimeSegment(start: 200, end: 250),
            TimeSegment(start: 700, end: 760), TimeSegment(start: 800, end: 850), finale
        ])
        #expect(topped.segments.last == finale)
        // один сегмент в акте — он и есть финал, доборка идёт перед ним
        #expect(EssayDirectorService.applyTopUp(
            into: [finale], additions: [TimeSegment(start: 1000, end: 1040)],
            actType: .catharsis, starved: false, deficitPercent: 10, relaxedUpperBound: 1500)
            .segments == [TimeSegment(start: 1000, end: 1040), finale])
        // дедуп 25с против сцен акта: [170-200] наступает на [100-160] — отбрасывается
        #expect(EssayDirectorService.applyTopUp(
            into: act, additions: [TimeSegment(start: 170, end: 200)],
            actType: .catharsis, starved: false, deficitPercent: 10, relaxedUpperBound: 1500)
            .segments == act)
    }

    @Test("applyTopUp: акт III добирается в хронологический ряд, а не вставляется перед последней сценой")
    func testTopUpSortsChronologicallyOutsideCatharsis() {
        // после правила 8 валидатора порядок актов I–III уже хронологический, а доборка
        // приходит из окна, расширенного ВПЕРЁД: вставка «перед последним сегментом» ставила
        // бы позднюю сцену раньше ранней
        let act = [TimeSegment(start: 5811, end: 5876), TimeSegment(start: 7532, end: 7596)]
        let topped = EssayDirectorService.applyTopUp(
            into: act,
            additions: [TimeSegment(start: 7700, end: 7740), TimeSegment(start: 6000, end: 6060)],
            actType: .struggle, starved: true, deficitPercent: 30, relaxedUpperBound: 7980)
        #expect(topped.segments == [
            TimeSegment(start: 5811, end: 5876), TimeSegment(start: 6000, end: 6060),
            TimeSegment(start: 7532, end: 7596), TimeSegment(start: 7700, end: 7740)
        ])
        #expect(topped.notice.contains("добавлено 2 сегм."))
        #expect(topped.notice.contains("добор расширен вперёд до 7980с"))
    }

    @Test("applyTopUp: строка деградации есть и когда добавить нечего (замеренный D1 молчал)")
    func testTopUpNoticeCoversZeroAdditions() {
        let act = [TimeSegment(start: 100, end: 160)]
        let starved = EssayDirectorService.applyTopUp(
            into: act, additions: [], actType: .catharsis, starved: true,
            deficitPercent: 88, relaxedUpperBound: 2355)
        #expect(starved.segments == act)
        #expect(starved.notice.contains("акт недобран 88% по озвучке"))
        #expect(starved.notice.contains("добор расширен вперёд до 2355с"))
        #expect(starved.notice.contains("добавлено 0 сегм."))
        // недобор без релаксации окна не печатает «расширено», когда расширять было некуда
        let plain = EssayDirectorService.applyTopUp(
            into: act, additions: [TimeSegment(start: 1000, end: 1040)], actType: .struggle,
            starved: false, deficitPercent: 20, relaxedUpperBound: 900)
        #expect(plain.notice.contains("недобор 20% по озвучке"))
        #expect(plain.notice.contains("добавлено 1 сегм."))
        #expect(!plain.notice.contains("расширен"))
    }

    @Test("emptyMenuNotice: молчат обе ветки — пустое форвард-меню и нерасширяемое окно")
    func testEmptyMenuNoticeCoversBothSilentBranches() {
        let rebuilt = EssayDirectorService.emptyMenuNotice(
            actType: .catharsis, window: 1367.0...1963.0, relaxed: 1715.0...2355.0, candidates: 0)
        #expect(rebuilt.contains("меню пустое в окне 1367–1963с"))
        #expect(rebuilt.contains("расширенном вперёд 1715–2355с"))
        #expect(rebuilt.contains("кандидатов тоже 0"))
        let stuck = EssayDirectorService.emptyMenuNotice(
            actType: .catharsis, window: 1367.0...1963.0, relaxed: nil, candidates: 0)
        #expect(stuck.contains("вперёд расширять некуда"))
        #expect(stuck.contains("кандидатов 0"))
        #expect(!stuck.contains("перестроено"))
        // окно, совпадающее с исходным (вперёд идти некуда), не притворяется перестроенным
        #expect(EssayDirectorService.emptyMenuNotice(
            actType: .catharsis, window: 1367.0...1963.0, relaxed: 1367.0...1963.0, candidates: 0)
            .contains("вперёд расширять некуда"))
    }

    // MARK: - D17: механический якорь финала

    @Test("wordlessEndingClip: мусорный хвост плёнки → безмолвный якорь 20–45с за 8с до конца")
    func testWordlessEndingClipAcceptsGarbageTail() throws {
        // 6 огрызков внутри самого клипа [1947,1992]: 6 слов на 45с — плотность считается
        // по сумме фрагментов, а не по одному случайному
        let result = EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000,
            transcriptSegments: garbageTail(from: 1150, to: 1940)
                + inClipFragments(count: 6, wordsPerFragment: 1),
            coveredUntil: 1500, reservedBy: [])
        let anchor = try #require(result)
        #expect(anchor.wordless)
        let clip = anchor.clip
        #expect(abs(clip.end - (2000 - EssayDirectorService.wordlessTailMargin)) < 0.01)
        #expect(abs(clip.start - (1992 - EssayDirectorService.wordlessClipMaxDuration)) < 0.01)
        #expect(clip.duration >= EssayDirectorService.wordlessClipMinDuration - 0.01)
        #expect(clip.duration <= EssayDirectorService.wordlessClipMaxDuration + 0.01)
    }

    @Test("wordlessEndingClip: плотность считается по сумме огрызков внутри клипа")
    func testWordlessEndingClipDensityAccumulatesAcrossFragments() throws {
        // 6 фрагментов по 8 слов = 48 слов на 45с (1.07 сл/с) и low-confidence: отказ возможен
        // только если слова просуммированы по всем фрагментам (каждый отдельно — 0.18 сл/с)
        let dense = EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000,
            transcriptSegments: garbageTail(from: 1150, to: 1940)
                + inClipFragments(count: 6, wordsPerFragment: 8),
            coveredUntil: 1500, reservedBy: [])
        #expect(dense == nil)
        // те же шесть фрагментов по одному слову (0.13 сл/с) — якорь легален и безмолвен
        let thin = try #require(EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000,
            transcriptSegments: garbageTail(from: 1150, to: 1940)
                + inClipFragments(count: 6, wordsPerFragment: 1),
            coveredUntil: 1500, reservedBy: []))
        #expect(thin.wordless)
    }

    @Test("wordlessEndingClip: остаток меньше пола 20с — якорь не берётся")
    func testWordlessEndingClipRespectsMinDuration() {
        let result = EssayDirectorService.wordlessEndingClip(
            filmDuration: 200, transcriptSegments: [], coveredUntil: 175, reservedBy: [])
        #expect(result == nil)
        // тот же фильм, но coveredUntil раньше: 200−8=192, 192−160 = 32с ≥ пола — берётся
        #expect(EssayDirectorService.wordlessEndingClip(
            filmDuration: 200, transcriptSegments: [], coveredUntil: 160, reservedBy: []) != nil)
    }

    @Test("wordlessEndingClip: акт IV уже дошёл до 90% плёнки, пересечение с занятым, фильм короче отступа")
    func testWordlessEndingClipRefusals() {
        // 95% хронометража покрыто — якорь не нужен
        #expect(EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000, transcriptSegments: [], coveredUntil: 1900, reservedBy: []) == nil)
        // клип [1947-1992] пересекается с уже занятым футажем (буфер 25с)
        #expect(EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000, transcriptSegments: [], coveredUntil: 1500,
            reservedBy: [TimeSegment(start: 1960, end: 1975)]) == nil)
        // фильм короче отступа от титров
        #expect(EssayDirectorService.wordlessEndingClip(
            filmDuration: 6, transcriptSegments: [], coveredUntil: 0, reservedBy: []) == nil)
    }

    @Test("wordlessEndingClip: плотный мусор распознавания — отказ, а не тихий финал")
    func testWordlessEndingClipRefusesDenseSuspiciousSpeech() {
        let lines = stride(from: 1947.0, to: 1991.0, by: 11.0).map { start in
            TranscriptSegment(
                start: start, end: start + 10.0,
                text: "слово слово слово слово слово слово слово слово слово слово слово слово",
                avgLogprob: -1.6)
        }
        #expect(EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000, transcriptSegments: lines, coveredUntil: 1500, reservedBy: []) == nil)
    }

    @Test("wordlessEndingClip: плотная чистая речь берётся и субтитры не глохнет")
    func testWordlessEndingClipAcceptsDenseCleanSpeech() {
        let lines = stride(from: 1947.0, to: 1991.0, by: 11.0).map { start in
            TranscriptSegment(
                start: start, end: start + 10.0,
                text: "Он наконец понял, что дверь была открыта всё это время.",
                avgLogprob: -0.2, noSpeechProb: 0.05)
        }
        let result = EssayDirectorService.wordlessEndingClip(
            filmDuration: 2000, transcriptSegments: lines, coveredUntil: 1500, reservedBy: [])
        #expect(result?.wordless == false)
        #expect((result?.clip.end ?? 0) > 1991.9)
    }

    @Test("composeArc на разреженном хвосте: акт IV получает механический якорь финала")
    func composeArcAnchorsWordlessFinale() async throws {
        // диалоги до ~1132с, затем 31 огрызок титров до 1980с при фильме на 2000с —
        // ровно форма дефекта D17 из прогона «Бегущий по лезвию 2049»
        let transcript = Transcript(
            segments: makeTranscript().segments + garbageTail(from: 1160, to: 1980), language: "ru")
        let filmDuration = 2000.0

        let result = await EssayDirectorService().composeArc(
            from: transcript,
            concept: concept,
            movieTitle: "Бегущий по лезвию 2049",
            beats: nil,
            cultMoments: [],
            filmDuration: filmDuration,
            targetDuration: 780.0,
            llm: nil
        ) { _, _ in }

        let catharsis = try #require(result.arc.acts.last)
        let anchor = try #require(catharsis.segments.last)
        // якорь доходит до реального конца плёнки (за 8с до титров), а не обрывается на 82%
        #expect(abs(anchor.end - (filmDuration - EssayDirectorService.wordlessTailMargin)) < 0.01)
        #expect(anchor.end > filmDuration * EssayDirectorService.filmEndReachedFraction)
        #expect(anchor.duration >= EssayDirectorService.wordlessClipMinDuration - 0.01)
        #expect(anchor.duration <= EssayDirectorService.wordlessClipMaxDuration + 0.01)
        // безмолвный финал — терминальный клип (не дропается ревью) и глушит субтитры в рендере
        #expect(result.report.terminalClips.count == 1)
        #expect(result.report.terminalClips.first == anchor)
        #expect(result.arc.wordlessSpans == result.report.terminalClips)
        // якорь строго последен и не наступает на сцены акта.
        // B2: синтетический молчаливый блок удалён, поэтому в этом голодном хвосте акт IV
        // вправе состоять из одного якоря — важно, что он непуст и что тишина больше не
        // закрывает бюджет (прежней «синтетикой» filledPercent был 1.0)
        #expect(!catharsis.segments.isEmpty)
        #expect(catharsis.segments.dropLast().allSatisfy { $0.end <= anchor.start })
        let actIV = try #require(result.report.actOutcomes.last)
        #expect(actIV.source != .synthetic)
        #expect(actIV.filledPercent < 0.5,
                "молчаливый акт IV закрыл бюджет \(actIV.filledPercent) — озвучка не посчитана")
    }

    // MARK: - F2: голодный хвост перекрытого окна не лишает акт меню

    /// Сцена из двух реплик 20с + пауза 4с + 20с: пауза меньше правила склейки, поэтому
    /// сцена цельная, а конец — завершённая мысль (гейт акта IV).
    private func bandScene(at start: Double, first: String, second: String) -> [TranscriptSegment] {
        [
            TranscriptSegment(start: start, end: start + 20.0, text: first,
                              avgLogprob: -0.2, noSpeechProb: 0.05),
            TranscriptSegment(start: start + 24.0, end: start + 44.0, text: second,
                              avgLogprob: -0.2, noSpeechProb: 0.05)
        ]
    }

    /// Свободные сцены в начале окна последнего акта (замер прогона: материал 7768–8083с,
    /// который нашла эвристика, но не меню). Лексика темы здесь НИКОГДА не самая плотная —
    /// их не забирает предыдущий акт.
    private let freeBandStarts: [Double] = [1310.0, 1400.0, 1490.0]

    /// Сцены перекрытия окон, которые предыдущий акт уже смонтировал (замер: 8345–8366с).
    private let consumedBandStarts: [Double] = [1580.0, 1670.0]

    private func freeBandSegments() -> [TranscriptSegment] {
        let texts = [
            ("На трассе снова дождь и ни одного клиента.", "Официантка молча налила кофе и ушла обратно."),
            ("Станция закрыта, поезд не придёт этой ночью.", "Дежурный только молча кивнул и сел."),
            ("В зале гудят лампы, и автомат молчит.", "Он оставил пальто на спинке стула.")
        ]
        return freeBandStarts.enumerated().flatMap { index, start in
            bandScene(at: start, first: texts[index].0, second: texts[index].1)
        }
    }

    private func consumedBandSegments() -> [TranscriptSegment] {
        let texts = [
            ("Твоё эго здесь давно стало врагом внутри человека.", "Разум теряет контроль, и игра заканчивается признанием."),
            ("Эго победило того, кто считал себя умным.", "Правда в том, что иллюзия всегда была с тобой.")
        ]
        return consumedBandStarts.enumerated().flatMap { index, start in
            bandScene(at: start, first: texts[index].0, second: texts[index].1)
        }
    }

    /// Плотные диалоги начала фильма: 8 сцен по 44с с шагом 90с (20…694с) — материал актов
    /// I–II. Между 694с и началом окна акта III — тишина, чтобы акт III обязан был искать в
    /// перекрытии окон.
    private func makeEarlyDialogues() -> [TranscriptSegment] {
        let pairs = [
            ("Здесь нет правил, есть только игра и эго.", "Ты думаешь, что контролируешь стол, но стол контролирует тебя."),
            ("Каждый игрок уверен, что он особый и правый.", "Эго не проигрывает — оно просто меняет правила."),
            ("Он сказал: дом — это не стены, это привычка.", "Ставки растут, а воздух в комнате кончается."),
            ("Никто не выходит из игры первым, запомни.", "Она запомнила каждое его правило и молчала."),
            ("Ключ от комнаты носит тот, кто боится выйти.", "Проиграть один раз — значит понять игру целиком."),
            ("Он считал, что дилер его друг и враг.", "Дилер улыбался и считал чужие страхи."),
            ("Три карты решают больше, чем тридцать лет.", "Внутри каждого зала есть пустая комната."),
            ("Он запер её изнутри и назвал это победой.", "Правило первое: не верить своим глазам.")
        ]
        return pairs.enumerated().flatMap { index, pair in
            bandScene(at: 20.0 + Double(index) * 90.0, first: pair.0, second: pair.1)
        }
    }

    /// Транскрипт формы прогона 2026-10-18: плотное начало, пять сцен в перекрытии окон
    /// актов III/IV (две из них забирает предыдущий акт) и почти немой хвост из огрызков.
    private func makeOverlappedTailTranscript() -> Transcript {
        Transcript(
            segments: makeEarlyDialogues() + freeBandSegments() + consumedBandSegments()
                + garbageTail(from: 1750, to: 1980, count: 12),
            language: "ru")
    }

    /// Бит-карта с окнами, перекрывающимися на ±10% фильма (акт III кончается внутри окна
    /// акта IV) — та самая геометрия, при которой меню акта IV задыхалось.
    private var overlappingBeats: [FilmBeat] {
        [
            FilmBeat(name: "Стол", positionPercentStart: 0, positionPercentEnd: 20,
                     oneLine: "Игрок садится за стол"),
            FilmBeat(name: "Ставки", positionPercentStart: 25, positionPercentEnd: 45,
                     oneLine: "Ставки растут"),
            FilmBeat(name: "Дверь", positionPercentStart: 50, positionPercentEnd: 70,
                     oneLine: "Находит открытую дверь"),
            FilmBeat(name: "Пустой стол", positionPercentStart: 75, positionPercentEnd: 100,
                     oneLine: "Игроков больше нет")
        ]
    }

    @Test("menuMinStart (B2): пол строго хронологичный, назад никогда")
    func testMenuMinStartIsChronologicalFloor() {
        let window = 1000.0...2000.0
        // предыдущий акт кончился внутри окна — старт сразу за ним
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1400) == 1400.0)
        // minStart раньше границы окна (короткий предыдущий акт) — держим границу окна
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 400) == 1000.0)
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1000) == 1000.0)
        // предыдущий акт кончился ЗА окном: пол уходит за верхнюю границу, и лечит это только
        // форвард-релаксация, но не откат пола
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 2400) == 2400.0)
        // голодный хвост больше НЕ основание опустить пол — то же число, что и в плотном окне
        let silentTail = [TranscriptSegment(start: 1000, end: 1300,
                                            text: "Плотный диалог в начале окна.")]
        #expect(EssayDirectorService.isWindowStarved(segments: silentTail, window: window,
                                                     minStart: 1400))
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1400) == 1400.0)
        let denseTail = silentTail + [TranscriptSegment(start: 1500, end: 1990,
                                                        text: "Плотный диалог в конце окна.")]
        #expect(!EssayDirectorService.isWindowStarved(segments: denseTail, window: window,
                                                     minStart: 1400))
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1400) == 1400.0)
        // ни на одном реальном старте пол не ниже макс(границы окна, minStart)
        for minStart in stride(from: -100.0, through: 2600.0, by: 50.0) {
            #expect(EssayDirectorService.menuMinStart(window: window, minStart: minStart)
                    == max(window.lowerBound, minStart))
        }
    }

    @Test("relaxedMenuNotice (B2): деградация видна с окном, хронологичным полом и границей вперёд")
    func testRelaxedMenuNoticeCarriesNumbers() {
        // геометрия прогона 2026-10-18: окно акта IV 1275–2010с, предыдущий акт кончился на 1714с
        let window = 1275.0...2010.0
        let minStart = 1715.0
        let menuStart = EssayDirectorService.menuMinStart(window: window, minStart: minStart)
        #expect(menuStart == minStart, "пол поиска обязан оставаться хронологичным")
        let relaxed = EssayDirectorService.forwardRelaxedWindow(
            window: window, minStart: menuStart, budget: 240.0, filmEnd: 2400.0)
        #expect(relaxed == 1715.0...2195.0)
        let notice = EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: window, minStart: minStart, menuStart: menuStart,
            relaxed: relaxed, candidates: 3)
        #expect(notice.contains("Катарсис и Прорыв"))
        #expect(notice.contains("хвост окна 1715–2010с голодает"))
        #expect(notice.contains("расширенном вперёд окне 1715–2195с"))
        #expect(notice.contains("пол поиска 1715с"))
        #expect(notice.contains("кандидатов 3"))
        // прежняя ветка «границу окна 1275–2010с» / «старт поиска 1715→1275с» — откат пола
        // назад, в B2 он запрещён, поэтому и в тексте не остаётся
        #expect(!notice.contains("границу окна"))
        #expect(!notice.contains("→"))
        // пустое меню после форвард-прохода — тоже видно (0, а не тишина)
        #expect(EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: window, minStart: minStart, menuStart: menuStart,
            relaxed: relaxed, candidates: 0).contains("кандидатов 0"))
        // предыдущий акт кончился ЗА пределами окна: интервал хвоста не переворачивается
        let beyondWindow = 1275.0...1700.0
        let beyondStart = 1900.0
        let beyond = EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: beyondWindow, minStart: beyondStart,
            menuStart: EssayDirectorService.menuMinStart(window: beyondWindow,
                                                         minStart: beyondStart),
            relaxed: EssayDirectorService.forwardRelaxedWindow(
                window: beyondWindow, minStart: beyondStart, budget: 0, filmEnd: 2400.0),
            candidates: 0)
        #expect(beyond.contains("после хронологичного старта 1900с окна не остаётся (конец 1700с)"))
        #expect(beyond.contains("расширенном вперёд окне 1900–2140с"))
        #expect(!beyond.contains("1900–1700с"))
    }

    @Test("регресс F2/B2 (прогон 2026-10-18): голодный хвост лечится только вперёд, пол не опускается")
    func testStarvedTailMenuRelaxesForwardOnly() {
        let transcript = makeOverlappedTailTranscript()
        let segments = transcript.segments
        let window = 1275.0...2010.0
        // предыдущий акт смонтировал материал из перекрытия окон → хронологичный старт
        // уходит за всю оставшуюся речь, и строгое меню даёт ноль кандидатов
        let previous = [TimeSegment(start: 1580, end: 1624), TimeSegment(start: 1670, end: 1714)]
        let minStart = max(window.lowerBound, (previous.map(\.end).max() ?? 0) + 1.0)
        #expect(minStart == 1715)
        #expect(EssayDirectorService.isWindowStarved(segments: segments, window: window,
                                                     minStart: minStart))

        let menuStart = EssayDirectorService.menuMinStart(window: window, minStart: minStart)
        // до B2 здесь был возврат к границе окна 1275с — он и делал перемотку штатной
        #expect(menuStart == 1715)

        let director = LongformNarrativeDirector()
        let sceneTarget = EssayDirectorService.sceneTargetDuration(budget: 96.0)
        let strict = director.candidateSceneMenu(
            from: segments, in: window, minStartTime: minStart, usedRanges: previous,
            sceneTargetDuration: sceneTarget, concept: concept, actType: .catharsis,
            cultMoments: [], maxCandidates: EssayActCompositionService.maxMenuCandidates)
        // так акт IV терял меню: LLM-вызов не получал ни одного id → эвристика 68% заполнения
        #expect(strict.isEmpty)

        let relaxedWindow = EssayDirectorService.forwardRelaxedWindow(
            window: window, minStart: menuStart, budget: 96.0, filmEnd: 2010.0)
        #expect(relaxedWindow.lowerBound == menuStart, "форвард-релаксация не имеет права двигать пол")
        #expect(relaxedWindow.upperBound >= window.upperBound)
        #expect(relaxedWindow.upperBound <= 2010.0, "за реальный конец плёнки не выходим")

        let relaxed = director.candidateSceneMenu(
            from: segments, in: relaxedWindow, minStartTime: relaxedWindow.lowerBound,
            usedRanges: previous, sceneTargetDuration: sceneTarget, concept: concept,
            actType: .catharsis, cultMoments: [],
            maxCandidates: EssayActCompositionService.maxMenuCandidates)
        for candidate in relaxed {
            // меню собирается НЕ раньше хронологичного пола и не выходит за расширенное вперёд окно
            #expect(candidate.range.start >= menuStart - 0.01,
                    "форвард-меню откатилось за пол: \(candidate.range)")
            #expect(candidate.range.end <= relaxedWindow.upperBound + 0.01)
            #expect(candidate.duration >= 10.0)
            // защита от дублей: материал предыдущего акта не повторяется (тот же буфер, что
            // у скорера и у валидатора)
            let buffer = EssayActCompositionService.overlapBufferSeconds
            for used in previous {
                let collides = max(used.start - buffer, candidate.range.start)
                    < min(used.end + buffer, candidate.range.end)
                #expect(!collides, "кандидат \(candidate.range) наступает на \(used)")
            }
        }
        // материал 1310–1534с лежал ДО пола и в прогоне был единственным — в B2 он недоступен
        // вовсе, и этот ноль обязан быть виден, а не превращаться в тихий пустой акт
        #expect(!relaxed.contains { $0.range.start < menuStart })
        if relaxed.isEmpty {
            let notice = EssayDirectorService.emptyMenuNotice(
                actType: .catharsis, window: window, relaxed: relaxedWindow, candidates: 0)
            #expect(notice.contains("меню пустое в окне 1275–2010с"))
            #expect(notice.contains("перестроено на расширенном вперёд 1715–2010с, кандидатов тоже 0"))
        } else {
            let notice = EssayDirectorService.relaxedMenuNotice(
                actType: .catharsis, window: window, minStart: minStart, menuStart: menuStart,
                relaxed: relaxedWindow, candidates: relaxed.count)
            #expect(notice.contains("пол поиска 1715с, кандидатов \(relaxed.count)"))
        }
        // спасатель пустого акта берёт единственный невспользованный кандидат вперёд от пола
        // (в этом мусорном хвосте таких может и не быть) — и никогда не откатывается за пол
        if let rescue = EssayDirectorService.rescueCandidate(
            from: relaxed, minStart: menuStart, filmEnd: 2000.0, usedRanges: previous) {
            #expect(rescue.range.start >= menuStart)
            #expect(rescue.range.end <= 2000.0)
        }
    }

    @Test("composeArc на перекрытом голодном окне (B2): ход только вперёд, акт IV не пустой")
    func composeArcKeepsLastActForwardOnlyOnStarvedOverlappedTail() async throws {
        let transcript = makeOverlappedTailTranscript()
        let filmDuration = 2000.0

        let result = await EssayDirectorService().composeArc(
            from: transcript,
            concept: concept,
            movieTitle: "Бегущий по лезвию 2049",
            beats: overlappingBeats,
            cultMoments: [],
            filmDuration: filmDuration,
            targetDuration: 480.0,
            llm: nil
        ) { _, _ in }

        let windows = result.report.actWindows
        let catharsisWindow = try #require(windows.last)
        let previousActEnd = try #require(result.arc.acts[2].segments.map(\.end).max())
        let minStart = max(catharsisWindow.lowerBound, previousActEnd + 1.0)
        // форма прогона воспроизведена: предыдущий акт кончился внутри окна акта IV, и хвост
        // этого окна после хронологичного старта голодает
        #expect(minStart > catharsisWindow.lowerBound)
        #expect(EssayDirectorService.isWindowStarved(segments: transcript.segments,
                                                     window: catharsisWindow, minStart: minStart))

        // B2: ни один резервный кандидат акта IV не начинается раньше хронологичного пола.
        // Прежняя сборка тянула сюда материал 1275–1625с — ровно ту перемотку, которую
        // ревью потом не могло починить.
        let reserve = try #require(result.report.reserveByAct.last)
        for candidate in reserve {
            #expect(candidate.range.start >= minStart - 0.01,
                    "запас акта IV откатился за пол \(Int(minStart))с: \(candidate.range)")
            #expect(candidate.range.end <= catharsisWindow.upperBound + 0.01)
            let buffer = EssayActCompositionService.overlapBufferSeconds
            for previous in result.arc.acts.prefix(3).flatMap(\.segments) {
                let collides = max(previous.start - buffer, candidate.range.start)
                    < min(previous.end + buffer, candidate.range.end)
                #expect(!collides, "запас акта IV дублирует материал \(previous)")
            }
        }
        // акт IV по-прежнему собран, собран ВПЕРЁД пола и не выдумывает футажи за конец плёнки
        let catharsis = try #require(result.arc.acts.last)
        #expect(!catharsis.segments.isEmpty)
        #expect(catharsis.segments.allSatisfy { $0.start >= minStart - 0.01 })
        #expect(catharsis.segments.allSatisfy {
            $0.start >= 0 && $0.end > $0.start && $0.end <= filmDuration + 0.01
        })
        // главный инвариант B2: порядок эссе строго монотонен, перемотки нет ни в одной паре
        for actIndex in 1..<result.arc.acts.count {
            let previousEnd = result.arc.acts[actIndex - 1].segments.map(\.end).max()
            let firstStart = result.arc.acts[actIndex].segments.map(\.start).min()
            if let previousEnd, let firstStart {
                #expect(firstStart >= previousEnd,
                        "акт \(actIndex) начинается на \(Int(firstStart))с раньше конца акта \(actIndex - 1) на \(Int(previousEnd))с")
            }
        }
        // синтетических молчаливых блоков больше нет, а бюджет акта считает ОЗВУЧЕННЫЕ секунды
        for (actIndex, outcome) in result.report.actOutcomes.enumerated() {
            #expect(outcome.source != .synthetic, "акт \(actIndex) собран молчаливой синтетикой")
            let budget = result.report.actBudgets[actIndex]
            let voiced = EssayDirectorService.voicedDuration(
                segments: outcome.segments, transcript: transcript)
            #expect(abs(outcome.filledPercent - (budget > 0 ? voiced / budget : 0)) < 0.001,
                    "filledPercent акта \(actIndex) считает хронометраж, а не озвучку")
        }
    }

    @Test("spreadReport (Z1): разброс, вернувшийся доборкой, считается и называется числом")
    func spreadReportCountsResidualGaps() {
        let clips = [
            TimeSegment(start: 0, end: 30),
            TimeSegment(start: 40, end: 70),          // пропуск 10с — в пределах правила 10
            TimeSegment(start: 900, end: 930),        // пропуск 830с — дальше предела
        ]
        let report = EssayDirectorService.spreadReport(segments: clips)
        #expect(report.maxGap == 830)
        #expect(report.overLimit == 1)

        let line = EssayDirectorService.residualSpreadNotice(
            overLimit: report.overLimit, maxGap: report.maxGap)
        #expect(line.contains("830с"))
        #expect(line.contains("\(Int(EssayActCompositionService.maxInterSceneGapSeconds))с"))

        // Порядок массива не важен, наложение пропуском не считается, одиночный клип чист.
        #expect(EssayDirectorService.spreadReport(segments: [clips[2], clips[0], clips[1]]).maxGap == 830)
        #expect(EssayDirectorService.spreadReport(segments: [clips[0]]).overLimit == 0)
        let overlapping = EssayDirectorService.spreadReport(segments: [
            TimeSegment(start: 0, end: 30), TimeSegment(start: 20, end: 50),
        ])
        #expect(overlapping.maxGap == 0, "отрицательный пропуск (наложение) не попадает в максимум")
    }
}
