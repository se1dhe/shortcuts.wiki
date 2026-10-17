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

    // MARK: - D1/D6: голодное окно и добор назад

    @Test("widenedStarvedWindow: назад на 240с, не раньше конца предыдущего акта, верх не трогается")
    func testWidenedStarvedWindowPullsBackward() {
        let window = 1000.0...1500.0
        let widened = EssayDirectorService.widenedStarvedWindow(window: window, lastActEnd: 600)
        #expect(abs(widened.lowerBound - 760.0) < 0.01)
        #expect(abs(widened.upperBound - 1500.0) < 0.01)
        // конец предыдущего акта — пол: тянуть материал, уже показанный выше, нельзя
        #expect(abs(EssayDirectorService.widenedStarvedWindow(window: window, lastActEnd: 900).lowerBound
                    - 900.0) < 0.01)
        // окно уже начинается раньше конца предыдущего акта — не сужаем его снизу
        #expect(abs(EssayDirectorService.widenedStarvedWindow(window: window, lastActEnd: 2000).lowerBound
                    - 1000.0) < 0.01)
        // первый акт: ниже нуля не уходим
        #expect(abs(EssayDirectorService.widenedStarvedWindow(window: 100.0...400.0, lastActEnd: 0).lowerBound
                    - 0.0) < 0.01)
        // запас величины порога — параметр, а не хардкод в теле
        #expect(abs(EssayDirectorService.widenedStarvedWindow(
            window: window, lastActEnd: 0, backward: 100).lowerBound - 900.0) < 0.01)
    }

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

    // MARK: - D1: добор не ломает порядок склейки и не молчит

    @Test("applyTopUp: докидка встаёт перед финалом акта, финал остаётся последним")
    func testTopUpKeepsFinaleLast() {
        // нехронологичный порядок LLM: [100-160, 700-760] + финал [300-360], который
        // валидатор правила 6 намеренно поставил последним
        let finale = TimeSegment(start: 300, end: 360)
        let act = [TimeSegment(start: 100, end: 160), TimeSegment(start: 700, end: 760), finale]
        let topped = EssayDirectorService.applyTopUp(
            into: act,
            additions: [TimeSegment(start: 400, end: 450), TimeSegment(start: 200, end: 250)],
            actType: .catharsis, starved: true, deficitPercent: 88, widenedLowerBound: 760)
        // новые сегменты хронологически сортируются только между собой и вставляются перед финалом
        #expect(topped.segments == [
            TimeSegment(start: 100, end: 160), TimeSegment(start: 700, end: 760),
            TimeSegment(start: 200, end: 250), TimeSegment(start: 400, end: 450), finale
        ])
        #expect(topped.segments.last == finale)
        // один сегмент в акте — он и есть финал, доборка идёт перед ним
        #expect(EssayDirectorService.applyTopUp(
            into: [finale], additions: [TimeSegment(start: 1000, end: 1040)],
            actType: .catharsis, starved: false, deficitPercent: 10, widenedLowerBound: 900)
            .segments == [TimeSegment(start: 1000, end: 1040), finale])
        // дедуп 25с против сцен акта: [170-200] наступает на [100-160] — отбрасывается
        #expect(EssayDirectorService.applyTopUp(
            into: act, additions: [TimeSegment(start: 170, end: 200)],
            actType: .catharsis, starved: false, deficitPercent: 10, widenedLowerBound: 900)
            .segments == act)
    }

    @Test("applyTopUp: строка деградации есть и когда добавить нечего (замеренный D1 молчал)")
    func testTopUpNoticeCoversZeroAdditions() {
        let act = [TimeSegment(start: 100, end: 160)]
        let starved = EssayDirectorService.applyTopUp(
            into: act, additions: [], actType: .catharsis, starved: true,
            deficitPercent: 88, widenedLowerBound: 760)
        #expect(starved.segments == act)
        #expect(starved.notice.contains("акт недобран 88%"))
        #expect(starved.notice.contains("расширен назад до 760с"))
        #expect(starved.notice.contains("добавлено 0 сегм."))
        // обычный недобор не утверждает, что «закрыт», когда закрыто ничем
        let plain = EssayDirectorService.applyTopUp(
            into: act, additions: [TimeSegment(start: 1000, end: 1040)], actType: .struggle,
            starved: false, deficitPercent: 20, widenedLowerBound: 900)
        #expect(plain.notice.contains("недобор 20%"))
        #expect(plain.notice.contains("добавлено 1 сегм."))
    }

    @Test("emptyMenuNotice: молчат обе ветки — пустое перестроенное меню и нерасширяемое окно")
    func testEmptyMenuNoticeCoversBothSilentBranches() {
        let rebuilt = EssayDirectorService.emptyMenuNotice(
            actType: .catharsis, window: 1367.0...1963.0, widened: 1127.0...1963.0, candidates: 0)
        #expect(rebuilt.contains("меню пустое в окне 1367–1963с"))
        #expect(rebuilt.contains("расширенном назад 1127–1963с"))
        #expect(rebuilt.contains("кандидатов тоже 0"))
        let stuck = EssayDirectorService.emptyMenuNotice(
            actType: .catharsis, window: 1367.0...1963.0, widened: 1367.0...1963.0, candidates: 0)
        #expect(stuck.contains("назад расширить некуда"))
        #expect(stuck.contains("кандидатов 0"))
        #expect(!stuck.contains("перестроено"))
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
        // якорь строго последен и не наступает на сцены акта
        #expect(catharsis.segments.count >= 2)
        #expect(catharsis.segments.dropLast().allSatisfy { $0.end <= anchor.start })
    }
}
