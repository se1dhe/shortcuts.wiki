import Testing
import Foundation
import AVFoundation
@testable import Shortcast

@Suite("SentenceBoundary & Narrative Continuity Tests")
struct SentenceBoundaryTests {

    @Test("SentenceBoundaryDetector does not cut off speech mid-sentence")
    func testBoundaryRefinement() {
        let segments = [
            TranscriptSegment(
                start: 10.0,
                end: 13.5,
                text: "Я думал, что мы успеем,",
                words: []
            ),
            TranscriptSegment(
                start: 13.6,
                end: 18.0,
                text: "но поезд уже ушел.",
                words: []
            ),
            TranscriptSegment(
                start: 18.2,
                end: 22.0,
                text: "И теперь нам некуда идти...",
                words: []
            )
        ]

        // Initial cut cuts off at 16.0s (in the middle of segment 2: "но поезд уже [cut]")
        let initialRange = 10.0..<16.0
        let refined = LongformNarrativeDirector.refineSceneBoundary(
            in: segments,
            around: initialRange,
            maxAllowedDuration: 30.0
        )

        // Must expand to at least 18.0 + 0.45 = 18.45s so segment 2 finishes on punctuation "."
        #expect(refined.upperBound >= 18.4)
        // Must maintain leading safety margin before 10.0s (max 0, 10.0 - 0.20 = 9.8)
        #expect(refined.lowerBound <= 9.85)
    }

    @Test("Outro scene includes sufficient tail padding for fade to black strictly after speech")
    func testFinalSceneFadeOutPadding() {
        let lastSegment = TranscriptSegment(
            start: 120.0,
            end: 125.0,
            text: "Это был наш единственный шанс.",
            words: []
        )

        let initialRange = 115.0..<125.0
        let refined = LongformNarrativeDirector.refineSceneBoundary(
            in: [lastSegment],
            around: initialRange,
            maxAllowedDuration: 40.0
        )

        // Tail boundary must extend beyond the end of speech by tailPadding (0.45s)
        #expect(refined.upperBound >= 125.4)
    }

    @Test("Act 1 selects calm prologue monologue over later shouting scene and applies head room pre-roll")
    func testAct1PrologueCalmMonologueSelection() async throws {
        let transcript = Transcript(
            segments: [
                // Calm early exposition monologue in prologue (01:20)
                TranscriptSegment(start: 80.0, end: 95.0, text: "За последние семь лет я твердо усвоил одну вещь: в любой игре всегда есть соперник.", words: []),
                TranscriptSegment(start: 96.0, end: 110.0, text: "Вся хитрость - вовремя осознать, что ты стал вторым, и сделаться первым.", words: []),
                TranscriptSegment(start: 112.0, end: 125.0, text: "Правило простое: защищай свои инвестиции и думай наперед.", words: []),
                
                // Aggressive shouting scene later in the movie (18:30)
                TranscriptSegment(start: 1110.0, end: 1115.0, text: "О чем вы, я не понимаю! У тебя пять секунд! Отвечай быстро!", words: []),
                TranscriptSegment(start: 1116.0, end: 1120.0, text: "Пять! Четыре! Я убью тебя прямо здесь!", words: []),

                // Downfall, struggle, catharsis segments
                TranscriptSegment(start: 1600.0, end: 1640.0, text: "Это была роковая ошибка. Я потерял все деньги и контроль.", words: []),
                TranscriptSegment(start: 2400.0, end: 2450.0, text: "Мы должны бороться и выстоять против всех правил.", words: []),
                TranscriptSegment(start: 3200.0, end: 3245.0, text: "Теперь я свободен от иллюзии и понимаю правду.", words: [])
            ],
            language: "ru"
        )

        let concept = ThematicConcept(
            word: "Иллюзия",
            tagline: "Почему твой разум обманывает тебя",
            philosophicalPremise: "Твой главный враг прячется там, где ты меньше всего ждешь",
            suggestedTitle: "Этот фильм уничтожит твою гордость",
            accentColorHex: "#DDA0DD"
        )

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            targetDuration: 360.0
        )

        let act1 = arc.acts[0]
        #expect(act1.type == LongformActType.hook)
        guard let firstSeg = act1.segments.first else {
            Issue.record("Act 1 has no segments")
            return
        }

        // Must pick the calm monologue in the prologue (~80s), NOT the interrogation (~1110s)
        #expect(firstSeg.start < 300.0)
        // Must apply atmospheric head room pre-roll (start should be ~78s, exactly 2s before 80.0s speech)
        #expect(firstSeg.start <= 78.5)
    }

    @Test("SentenceBoundaryDetector pre-roll does not overlap preceding sentences")
    func testPreRollDoesNotOverlapPrecedingSentence() {
        let segments = [
            TranscriptSegment(start: 10.0, end: 14.0, text: "Первая фраза закончилась.", words: []),
            TranscriptSegment(start: 15.0, end: 20.0, text: "Вторая фраза начинается здесь.", words: [])
        ]

        let detector = SentenceBoundaryDetector(headPadding: 2.0)
        // Snap to start of second sentence (starts at 15.0)
        // Desired with 2.0s headPadding would be 13.0s, but first sentence ends at 14.0s!
        // Must safely clamp to >= 14.15s to not cut into sentence 1.
        let snapped = detector.snapToSentenceStart(timestamp: 16.0, in: segments)
        #expect(snapped >= 14.1)
        #expect(snapped < 15.0)
    }

    @Test("ThoughtCompletionScorer strictly penalizes panic shouting and open conjunctions, rewarding complete philosophical resolution")
    func testThoughtCompletionScoring() {
        // Open conjunction
        let openConj = ThoughtCompletionScorer.evaluateConcludingPhrase("Его лучшая разводка заключалась в том, что...")
        #expect(!openConj.isCompleteThought)
        #expect(openConj.scoreModifier <= -100_000.0)

        // Panic shout
        let panicShout = ThoughtCompletionScorer.evaluateConcludingPhrase("Дела плохие! Барабаны бьют!")
        #expect(!panicShout.isCompleteThought)
        #expect(panicShout.scoreModifier <= -100_000.0)

        // Question
        let question = ThoughtCompletionScorer.evaluateConcludingPhrase("И что они бьют?")
        #expect(!question.isCompleteThought)
        #expect(question.scoreModifier <= -100_000.0)

        // Closed philosophical resolution
        let resolution = ThoughtCompletionScorer.evaluateConcludingPhrase("Он заставил тебя поверить, что он — это ты.")
        #expect(resolution.isCompleteThought)
        #expect(resolution.scoreModifier >= 400.0)
    }

    @Test("Act 4 selects complete philosophical catharsis over preceding shouting scene and applies 4.5s post-roll")
    func testAct4CatharsisSelection() async throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(start: 80.0, end: 120.0, text: "За последние семь лет я усвоил одно правило: в любой игре есть соперник.", words: []),
                TranscriptSegment(start: 1600.0, end: 1640.0, text: "Это была роковая ошибка. Я потерял все деньги и контроль.", words: []),
                TranscriptSegment(start: 2400.0, end: 2450.0, text: "Мы должны бороться и выстоять против всех правил.", words: []),
                // Shouting scene before finale (3100s)
                TranscriptSegment(start: 3100.0, end: 3130.0, text: "Бойся меня! Дела плохие! Заткнись и отвечай быстро!", words: []),
                // True philosophical catharsis monologue at the very end (3500s)
                TranscriptSegment(start: 3500.0, end: 3540.0, text: "Его лучшая разводка заключалась в том, что он заставил тебя поверить, что он — это ты.", words: [])
            ],
            language: "ru"
        )

        let concept = ThematicConcept(
            word: "Иллюзия",
            tagline: "Почему твой разум обманывает тебя",
            philosophicalPremise: "Твой главный враг прячется там, где ты меньше всего ждешь",
            suggestedTitle: "Этот фильм уничтожит твою гордость",
            accentColorHex: "#DDA0DD"
        )

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            targetDuration: 360.0
        )

        let act4 = arc.acts[3]
        #expect(act4.type == LongformActType.catharsis)
        guard let finalSeg = act4.segments.last else {
            Issue.record("Act 4 has no segments")
            return
        }

        // Must pick the philosophical resolution monologue (~3500s), NOT the shouting scene (~3100s)
        #expect(finalSeg.start >= 3400.0)
        // Must end cleanly at the conclusion of speech (~3540s), without capturing subsequent scenes
        #expect(finalSeg.end >= 3540.0 && finalSeg.end < 3543.0)
    }

    @Test("Revolver case: Act 1 rejects interrogation shouting and starts with calm defeat monologue, Act 4 selects concise catharsis over Bojsya menya")
    func testRevolverInterrogationVsCalmMonologueAndConciseCatharsis() async throws {
        let transcript = Transcript(
            segments: [
                // 1. Interrogation scene before monologue (1118s - 1133s)
                TranscriptSegment(start: 1118.0, end: 1119.5, text: "Отвечай! О чем вы, я не понимаю!", words: []),
                TranscriptSegment(start: 1122.4, end: 1125.2, text: "У тебя пять секунд. Пять.", words: []),
                TranscriptSegment(start: 1128.3, end: 1133.0, text: "Четыре. Прошу, не нужно. Нет!", words: []),
                
                // 2. Calm defeat monologue (1136.5s - 1165s) -> 3.5s pause after interrogation
                TranscriptSegment(start: 1136.5, end: 1143.5, text: "Какой победитель думает о поражении? Но когда сталкиваешься с тем, с чем столкнулся я,", words: []),
                TranscriptSegment(start: 1144.7, end: 1151.3, text: "новая беспощадная реальность заставляет понять простой факт, который все мы стараемся игнорировать.", words: []),
                TranscriptSegment(start: 1153.0, end: 1164.8, text: "Победить невозможно. Единственная гарантия в этой игре — гарантия проигрыша.", words: []),

                // 3. Middle acts
                TranscriptSegment(start: 2400.0, end: 2460.0, text: "Мы должны бороться и выстоять против всех правил.", words: []),
                TranscriptSegment(start: 3800.0, end: 3860.0, text: "Каждый шаг вперед приближает неизбежный слом.", words: []),

                // 4. Shouting scene near end (5485s - 5498s)
                TranscriptSegment(start: 5485.0, end: 5490.0, text: "Это он играл с нами! И с вами тоже!", words: []),
                TranscriptSegment(start: 5491.0, end: 5498.2, text: "Бойся меня! Бойся меня! Заткнись!", words: []),

                // 5. True concise catharsis monologue (6656s - 6663s, 6.6s long)
                TranscriptSegment(start: 6656.6, end: 6660.9, text: "Его лучшая разводка заключалась в том, что он заставил тебя поверить,", words: []),
                TranscriptSegment(start: 6661.6, end: 6663.2, text: "что он — это ты.", words: [])
            ],
            language: "ru"
        )

        let concept = ThematicConcept(
            word: "Иллюзия",
            tagline: "Твой главный враг — это ложь, которую ты сам себе рассказываешь",
            philosophicalPremise: "Иллюзия контроля над хаосом — смертельная ловушка",
            suggestedTitle: "Ты сам себя обманываешь. Философия ловушки из «Револьвера»",
            accentColorHex: "#F5D020"
        )

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: transcript,
            concept: concept,
            movieTitle: "Револьвер",
            targetDuration: 360.0
        )

        // Act 1 check: must NOT start with "Отвечай" or "У тебя пять секунд"
        let act1 = arc.acts[0]
        guard let act1Seg = act1.segments.first else {
            Issue.record("Act 1 has no segments")
            return
        }
        #expect(act1Seg.start >= 1130.0) // Must start on calm monologue (1136.5s with headPadding ~1133.5s), NOT at 1118s!

        // Act 4 check: must NOT be "Бойся меня!" (~5490s), MUST be "разводка... что он — это ты" (~6656s)
        let act4 = arc.acts[3]
        guard let act4Seg = act4.segments.last else {
            Issue.record("Act 4 has no segments")
            return
        }
        #expect(act4Seg.start >= 6600.0)
        #expect(act4Seg.end >= 6663.2 && act4Seg.end < 6665.0)
    }

    // MARK: - Длинный транскрипт: целевой хронометраж 8-15 минут и мульти-сценный монтаж

    /// Генерирует синтетический длинный транскрипт: спокойные законченные монологи, разбитые
    /// на отдельные сцены фильма (пауза 1.2с между фразами одной сцены, 120с между сценами).
    /// sceneCount = 13 покрывает больше 30 минут таймкодов.
    private func makeLongTranscriptSegments(sceneCount: Int) -> [TranscriptSegment] {
        let sceneSentences = [
            "Он смотрел на город и думал о правилах этой игры.",
            "Каждый выбор меняет траекторию человека навсегда.",
            "Терпение оказалось сильнее любого таланта.",
            "Он понял, что настоящий соперник живёт внутри.",
            "Тишина между словами говорит громче самих слов.",
            "Победа приходит к тому, кто выдерживает темп."
        ]
        var segments: [TranscriptSegment] = []
        var time = 10.0
        for _ in 0..<sceneCount {
            for text in sceneSentences {
                segments.append(TranscriptSegment(start: time, end: time + 8.0, text: text, words: []))
                time += 9.2
            }
            time += 120.0 // Новая сцена фильма: пауза больше минимальной дистанции склейки (45с)
        }
        return segments
    }

    private func makeIllusionConcept() -> ThematicConcept {
        ThematicConcept(
            word: "Иллюзия",
            tagline: "Почему твой разум обманывает тебя",
            philosophicalPremise: "Твой главный враг прячется там, где ты меньше всего ждешь",
            suggestedTitle: "Этот фильм уничтожит твою гордость",
            accentColorHex: "#DDA0DD"
        )
    }

    @Test("Real-movie density (median cluster ~7s, sparse tail) still fills an 8+ minute arc")
    func testRealMovieDensityBuildsEightMinuteArc() async throws {
        // Профиль плотности «Бегущего по лезвию 2049»: речь занимает ~15% хронометража,
        // связки реплик по 9-14с разделены паузами 7с (естественные биты одной сцены — ровно
        // внутри предела склейки акта I, `maxSceneGap = 8с`, иначе кластеры акта I рассыпаются
        // в куски короче минимальных 20с и акт остаётся пустым не из-за речи, а из-за пауз),
        // первая половина фильма разговорная, хвост — почти без диалогов.
        // Старые лимиты (gap 6.5с, минимум сцены 18-20с, 3 цепочки) давали на таком
        // профиле лишь ~435с вместо 480.
        var segments: [TranscriptSegment] = []
        let sentences = [
            "Он смотрел на город и думал о правилах этой игры.",
            "Каждый выбор меняет траекторию человека навсегда.",
            "Терпение оказалось сильнее любого таланта.",
            "Он понял, что настоящий соперник живёт внутри."
        ]
        var t = 30.0
        for zone in 0..<58 {
            let isSparseTail = zone >= 40
            if isSparseTail {
                // Хвост: одиночные короткие реплики между экшн-сценами
                segments.append(TranscriptSegment(start: t, end: t + 4.0, text: sentences[zone % sentences.count], words: []))
            } else {
                // Плотная зона: связка 3 реплик, пауза 8с внутри сцены, связка 2 реплик
                var pos = t
                for j in 0..<3 {
                    segments.append(TranscriptSegment(start: pos, end: pos + 4.0, text: sentences[(zone + j) % sentences.count], words: []))
                    pos += 5.2
                }
                pos += 6.0
                for j in 0..<2 {
                    segments.append(TranscriptSegment(start: pos, end: pos + 4.0, text: sentences[(zone + j + 1) % sentences.count], words: []))
                    pos += 5.2
                }
            }
            t += isSparseTail ? 150.0 : 160.0
        }
        let finaleStart = t + 60.0
        for (index, text) in [
            "Он заставил тебя поверить, что иллюзия сильнее правды.",
            "Его лучшая разводка заключалась в том, что он заставил тебя поверить,",
            "что он — это ты."
        ].enumerated() {
            let start = finaleStart + Double(index) * 9.2
            segments.append(TranscriptSegment(start: start, end: start + 8.0, text: text, words: []))
        }
        #expect(segments.last!.end > 9000.0) // Fixture sanity: ~2.5 часа хронометража

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: Transcript(segments: segments, language: "ru"),
            concept: makeIllusionConcept(),
            movieTitle: "Плотный фильм",
            targetDuration: 780.0
        )

        #expect(arc.totalDuration >= 480.0)
        let emptyActs = arc.acts.enumerated().filter { $0.element.segments.isEmpty }.map(\.offset)
        #expect(emptyActs.isEmpty,
                "пустые акты \(emptyActs), хронометраж по актам: \(arc.acts.map { Int($0.segments.reduce(0.0) { $0 + $1.duration }) })")
        // Мультисценность обязательна: маленькие кластеры можно набрать только цепочками
        #expect(arc.acts.contains { $0.segments.count > 1 })
    }

    @Test("Long transcript (30+ min of timestamps) builds an arc of at least 8 minutes with multi-scene acts")
    func testLongTranscriptBuildsArcOfAtLeastEightMinutes() async throws {
        var segments = makeLongTranscriptSegments(sceneCount: 13)
        #expect(segments.last!.end > 1800.0) // Fixture sanity: материал длиннее 30 минут

        // Финальная сцена: завершенный философский катарсис
        let finaleStart = segments[segments.count - 1].end + 120.0
        for (index, text) in [
            "Он заставил тебя поверить, что иллюзия сильнее правды.",
            "Его лучшая разводка заключалась в том, что он заставил тебя поверить,",
            "что он — это ты."
        ].enumerated() {
            let start = finaleStart + Double(index) * 9.2
            segments.append(TranscriptSegment(start: start, end: start + 8.0, text: text, words: []))
        }

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: Transcript(segments: segments, language: "ru"),
            concept: makeIllusionConcept(),
            movieTitle: "Длинный фильм",
            targetDuration: 780.0
        )

        // Главная цель изменения: эссе не может быть короче 8 минут
        #expect(arc.totalDuration >= 480.0)
        // Все 4 акта наполнены материалом
        #expect(arc.acts.allSatisfy { !$0.segments.isEmpty })
        // Нарезка из нескольких сцен: хотя бы один акт собран из нескольких сегментов
        #expect(arc.acts.contains { $0.segments.count > 1 })
    }

    @Test("Act 4 keeps the complete-thought finale last when additional scenes are chained before it")
    func testAct4FinaleStaysLastCompleteThoughtWithChainedScenes() async throws {
        var segments = makeLongTranscriptSegments(sceneCount: 13)
        let finaleStart = segments[segments.count - 1].end + 120.0
        for (index, text) in [
            "Он заставил тебя поверить, что иллюзия сильнее правды.",
            "Его лучшая разводка заключалась в том, что он заставил тебя поверить,",
            "что он — это ты."
        ].enumerated() {
            let start = finaleStart + Double(index) * 9.2
            segments.append(TranscriptSegment(start: start, end: start + 8.0, text: text, words: []))
        }
        let finaleSceneEnd = finaleStart + 26.4

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: Transcript(segments: segments, language: "ru"),
            concept: makeIllusionConcept(),
            movieTitle: "Длинный фильм",
            targetDuration: 780.0
        )

        let act4 = arc.acts[3]
        #expect(act4.type == LongformActType.catharsis)
        guard let lastSeg = act4.segments.last else {
            Issue.record("Act 4 has no segments")
            return
        }
        // Дополнительные сцены добавлены ПЕРЕД финалом
        #expect(act4.segments.count > 1)
        // Последний сегмент акта 4 — законченная мысль-катарсис, а не предвестник
        #expect(lastSeg.start >= finaleStart - 2.0)
        #expect(lastSeg.end >= finaleSceneEnd && lastSeg.end < finaleSceneEnd + 2.0)
    }

    @Test("Concise 6.6s catharsis finale is still accepted when act 4 chains additional scenes")
    func testConciseCatharsisFinaleStillAccepted() async throws {
        var segments = makeLongTranscriptSegments(sceneCount: 13)
        let finaleStart = segments[segments.count - 1].end + 120.0
        // Лаконичный финал 6.6с (как в «Револьвере») — короче minSegmentDuration, но выше допуска 5.0с
        segments.append(TranscriptSegment(start: finaleStart, end: finaleStart + 4.3, text: "Его лучшая разводка заключалась в том, что он заставил тебя поверить,", words: []))
        segments.append(TranscriptSegment(start: finaleStart + 5.0, end: finaleStart + 6.6, text: "что он — это ты.", words: []))

        let director = LongformNarrativeDirector()
        let arc = try await director.buildArc(
            from: Transcript(segments: segments, language: "ru"),
            concept: makeIllusionConcept(),
            movieTitle: "Длинный фильм",
            targetDuration: 780.0
        )

        let act4 = arc.acts[3]
        guard let lastSeg = act4.segments.last else {
            Issue.record("Act 4 has no segments")
            return
        }
        // Краткий афоризм выбран финалом, а не вытеснен более длинными сценами
        #expect(lastSeg.start >= finaleStart - 2.0)
        #expect(lastSeg.end >= finaleStart + 6.6 && lastSeg.end < finaleStart + 8.0)
        // Финал остался лаконичным (6.6с речи + паддинги), несмотря на бюджет досборки в 85%
        #expect(lastSeg.duration < 12.0)
    }

    @Test("LongformAudioMasteringService safely schedules non-overlapping volume ramps without AVFoundation exception")
    func testLongformAudioMasteringServiceSafeRamps() async throws {
        let composition = AVMutableComposition()
        guard let speechTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 1),
              let musicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 2) else {
            Issue.record("Could not create audio tracks")
            return
        }

        let intervals = [
            TimeSegment(start: 1.0, end: 2.3),
            TimeSegment(start: 2.4, end: 2.8),
            TimeSegment(start: 3.0, end: 10.0),
            TimeSegment(start: 10.3, end: 12.0),
            TimeSegment(start: 12.2, end: 15.0),
            TimeSegment(start: 20.0, end: 25.0)
        ]
        let cuts = [2.5, 2.7, 10.1, 12.1, 18.0]

        let service = LongformAudioMasteringService()
        let mix = service.buildAudioMixParameters(
            composition: composition,
            musicTrack: musicTrack,
            speechTrack: speechTrack,
            speechIntervals: intervals,
            sceneCutPoints: cuts,
            totalDuration: 30.0,
            baseMusicVolume: 0.18,
            duckingEnabled: true,
            dialogueFocusEnabled: true,
            originalMusicDucking: 0.82
        )

        #expect(mix.inputParameters.count == 2)
    }

    /// Opt-in smoke test for a real HEVC source. It is intentionally gated so
    /// CI does not need a feature-length movie, while local investigations can
    /// exercise the same AVFoundation export path that the app uses.
    @Test("Longform pipeline exports a short composition from a real HEVC source when requested")
    func testLongformHEVCExportSmokeTest() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SHORTCAST_LONGFORM_SMOKE_TEST"] == "1",
              let sourcePath = environment["SHORTCAST_LONGFORM_SMOKE_SOURCE"],
              !sourcePath.isEmpty
        else {
            return
        }

        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            Issue.record("Smoke-test source does not exist: \(sourceURL.path)")
            return
        }

        let musicURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Shortcast/Resources/Music/Prrodan_Foggy_Night.m4a")
        guard FileManager.default.fileExists(atPath: musicURL.path) else {
            Issue.record("Bundled smoke-test music does not exist: \(musicURL.path)")
            return
        }

        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortcast-longform-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        let concept = ThematicConcept(
            word: "ВРЕМЯ",
            tagline: "Короткая проверка экспорта HEVC.",
            philosophicalPremise: "Проверяем совместимость финального кодера.",
            suggestedTitle: "Smoke test",
            accentColorHex: "#F5D020"
        )
        let starts: [Double] = [60, 1_600, 3_400, 5_900]
        let transcriptSegments = starts.map {
            TranscriptSegment(start: $0, end: $0 + 1.2, text: "Проверка экспорта.", words: [])
        }
        let actTypes: [LongformActType] = [.hook, .downfall, .struggle, .catharsis]
        let acts = zip(actTypes, starts).map { type, start in
            LongformAct(
                type: type,
                title: type.rawValue,
                dramaticBeat: "Smoke test",
                segments: [TimeSegment(start: start, end: start + 1.2)]
            )
        }
        let arc = LongformNarrativeArc(
            movieTitle: "HEVC smoke test",
            concept: concept,
            acts: acts,
            summary: "Short export smoke test"
        )
        let audioSettings = LongformAudioSettings(
            backgroundMusicURL: musicURL,
            musicVolume: 0.18,
            duckingEnabled: true,
            dialogueFocusEnabled: true,
            originalMusicDucking: 0.82,
            coldOpenEnabled: true,
            antiCopyrightEnabled: false
        )

        let result = try await LongformPipelineCoordinator().buildLongformVideo(
            sourceURL: sourceURL,
            movieTitle: "HEVC smoke test",
            transcript: Transcript(segments: transcriptSegments, language: "ru"),
            concept: concept,
            audioSettings: audioSettings,
            existingArc: arc,
            workingDirectory: workingDirectory,
            progressHandler: nil
        )

        #expect(FileManager.default.fileExists(atPath: result.outputURL.path))
        #expect(result.duration > 10)
    }
}
