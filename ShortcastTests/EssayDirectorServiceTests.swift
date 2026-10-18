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
        // предфинальный ряд акта 4 сортируется хронологически ВМЕСТЕ с доборкой, а финал
        // правила 6 остаётся последним: вставка доборки «кучей» перед финалом вернула бы
        // back-jump, который правило 8 убирает в актах I–III
        #expect(topped.segments == [
            TimeSegment(start: 100, end: 160), TimeSegment(start: 200, end: 250),
            TimeSegment(start: 400, end: 450), TimeSegment(start: 700, end: 760), finale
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

    @Test("applyTopUp: акт III добирается в хронологический ряд, а не вставляется перед последней сценой")
    func testTopUpSortsChronologicallyOutsideCatharsis() {
        // после правила 8 валидатора порядок актов I–III уже хронологический, а доборка
        // идёт из окна, расширенного назад: вставка «перед последним сегментом» ставила бы
        // раннюю сцену после поздней
        let act = [TimeSegment(start: 5811, end: 5876), TimeSegment(start: 7532, end: 7596)]
        let topped = EssayDirectorService.applyTopUp(
            into: act,
            additions: [TimeSegment(start: 4200, end: 4260), TimeSegment(start: 7700, end: 7740)],
            actType: .struggle, starved: true, deficitPercent: 30, widenedLowerBound: 4200)
        #expect(topped.segments == [
            TimeSegment(start: 4200, end: 4260), TimeSegment(start: 5811, end: 5876),
            TimeSegment(start: 7532, end: 7596), TimeSegment(start: 7700, end: 7740)
        ])
        #expect(topped.notice.contains("добавлено 2 сегм."))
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

    @Test("menuMinStart: голодный хвост — старт от границы окна, плотное окно — без изменений")
    func testMenuMinStartRelaxesOnlyStarvedTail() {
        let window = 1000.0...2000.0
        // речь только в первой половине окна: после 1400с окно голодает
        let silentTail = [TranscriptSegment(start: 1000, end: 1300, text: "Плотный диалог в начале окна.")]
        #expect(EssayDirectorService.isWindowStarved(segments: silentTail, window: window,
                                                     minStart: 1400))
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1400,
                                                  tailStarved: true) == 1000.0)
        // речь и после minStart: окно плотное, хронологичный старт не трогается
        let denseTail = silentTail + [TranscriptSegment(start: 1500, end: 1990,
                                                         text: "Плотный диалог в конце окна.")]
        #expect(!EssayDirectorService.isWindowStarved(segments: denseTail, window: window,
                                                      minStart: 1400))
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1400,
                                                  tailStarved: false) == 1400.0)
        // minStart уже ≤ границы окна — ослаблять некуда и незачем (в т.ч. ниже границы)
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 1000,
                                                  tailStarved: true) == 1000.0)
        #expect(EssayDirectorService.menuMinStart(window: window, minStart: 400,
                                                  tailStarved: true) == 400.0)
    }

    @Test("relaxedMenuNotice: деградация видна с границами окна, minStart и числом кандидатов")
    func testRelaxedMenuNoticeCarriesNumbers() {
        let notice = EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: 1275.0...2010.0, minStart: 1715.0, menuStart: 1275.0,
            candidates: 3)
        #expect(notice.contains("Катарсис и Прорыв"))
        #expect(notice.contains("хвост окна 1715–2010с голодает"))
        #expect(notice.contains("границу окна 1275–2010с"))
        #expect(notice.contains("старт поиска 1715→1275с"))
        #expect(notice.contains("кандидатов 3"))
        // пустое меню после ослабления — тоже видно (0, а не тишина)
        #expect(EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: 1275.0...2010.0, minStart: 1715.0, menuStart: 1275.0,
            candidates: 0).contains("кандидатов 0"))
        // предыдущий акт кончился ЗА пределами этого окна: интервал хвоста не переворачивается
        let beyond = EssayDirectorService.relaxedMenuNotice(
            actType: .catharsis, window: 1275.0...1700.0, minStart: 1900.0, menuStart: 1275.0,
            candidates: 0)
        #expect(beyond.contains("после хронологичного старта 1900с окна не остаётся"))
        #expect(!beyond.contains("1900–1700с"))
    }

    @Test("регресс F2 (прогон 2026-10-18): голодный хвост не лишает акт кандидатов меню")
    func testStarvedTailMenuRebuiltFromWindowStart() {
        let transcript = makeOverlappedTailTranscript()
        let segments = transcript.segments
        let window = 1275.0...2010.0
        // предыдущий акт смонтировал материал из перекрытия окон → хронологичный minStart
        // уходит за всю оставшуюся речь, и прежнее меню давало ноль кандидатов
        let previous = [TimeSegment(start: 1580, end: 1624), TimeSegment(start: 1670, end: 1714)]
        let minStart = max(window.lowerBound, (previous.map(\.end).max() ?? 0) + 1.0)
        #expect(minStart == 1715)
        #expect(EssayDirectorService.isWindowStarved(segments: segments, window: window,
                                                     minStart: minStart))

        let menuStart = EssayDirectorService.menuMinStart(
            window: window, minStart: minStart,
            tailStarved: EssayDirectorService.isWindowStarved(segments: segments, window: window,
                                                              minStart: minStart))
        #expect(menuStart == window.lowerBound)

        let director = LongformNarrativeDirector()
        let sceneTarget = EssayDirectorService.sceneTargetDuration(budget: 96.0)
        let strict = director.candidateSceneMenu(
            from: segments, in: window, minStartTime: minStart, usedRanges: previous,
            sceneTargetDuration: sceneTarget, concept: concept, actType: .catharsis,
            cultMoments: [], maxCandidates: EssayActCompositionService.maxMenuCandidates)
        // так акт IV терял меню: LLM-вызов не получал ни одного id → эвристика 68% заполнения
        #expect(strict.isEmpty)

        let relaxed = director.candidateSceneMenu(
            from: segments, in: window, minStartTime: menuStart, usedRanges: previous,
            sceneTargetDuration: sceneTarget, concept: concept, actType: .catharsis,
            cultMoments: [], maxCandidates: EssayActCompositionService.maxMenuCandidates)
        #expect(!relaxed.isEmpty)
        // меню собирается НЕ позже ослабленного старта и строго внутри окна акта
        for candidate in relaxed {
            #expect(candidate.range.start >= window.lowerBound - 0.01)
            #expect(candidate.range.end <= window.upperBound + 0.01)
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
        // кандидаты обязаны взять материал из начала окна, ДО хронологичного minStart —
        // иначе ослабление старта ничего не дало бы
        #expect(relaxed.contains { $0.range.start < minStart })
    }

    @Test("composeArc на перекрытом голодном окне: последний акт получает запас для ревью-свапа")
    func composeArcKeepsLastActReserveOnStarvedOverlappedTail() async throws {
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
        // этого окна после хронологичного minStart голодает
        #expect(minStart > catharsisWindow.lowerBound)
        #expect(EssayDirectorService.isWindowStarved(segments: transcript.segments,
                                                     window: catharsisWindow, minStart: minStart))

        // до фикса здесь был пустой список — ревью два раза получало
        // «правка swap отклонена — сцена/кандидат не найдены или из разных актов»
        let reserve = result.report.reserveByAct[3]
        #expect(!reserve.isEmpty)
        #expect(reserve.contains { $0.range.start < minStart })
        for candidate in reserve {
            #expect(candidate.range.start >= catharsisWindow.lowerBound - 0.01)
            #expect(candidate.range.end <= catharsisWindow.upperBound + 0.01)
            let buffer = EssayActCompositionService.overlapBufferSeconds
            for previous in result.arc.acts.prefix(3).flatMap(\.segments) {
                let collides = max(previous.start - buffer, candidate.range.start)
                    < min(previous.end + buffer, candidate.range.end)
                #expect(!collides, "запас акта IV дублирует материал \(previous)")
            }
        }
        // акт IV по-прежнему собран и не выдумывает футажи за пределами плёнки
        let catharsis = try #require(result.arc.acts.last)
        #expect(!catharsis.segments.isEmpty)
        #expect(catharsis.segments.allSatisfy {
            $0.start >= 0 && $0.end > $0.start && $0.end <= filmDuration + 0.01
        })
    }
}
