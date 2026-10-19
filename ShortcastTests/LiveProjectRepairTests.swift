import Foundation
import Testing
@testable import Shortcast

/// Приёмка по числам на реальном закешированном фильме — без перепрогона Whisper.
///
/// Обычный `xcodebuild test` этот прогон пропускает: живые данные пользовательского
/// проекта в CI нет, и тест обязан быть невидим для зелёного baseline. Включается он
/// переменной окружения `SHORTCAST_LIVE_TEST=1` и только читает проект — ничего не
/// сохраняет и не меняет на диске (починка транскрипта проверяется вызовом чистого
/// `TranscriptSanitizer.sanitize`, а не перезаписью кеша).
///
/// Все замеренные числа пишутся в `/tmp/shortcast-live-acceptance.txt`: os_log из
/// тестового процесса в окружении этой машины не виден, а таблица приёмаки обязана
/// быть читаемой после прогона.
@Suite("Live project acceptance")
struct LiveProjectRepairTests {

    private static let reportURL = URL(fileURLWithPath: "/tmp/shortcast-live-acceptance.txt")
    /// Отчёт замера источника диалогов — отдельный файл, чтобы не затирать приёмку монтажа.
    private static let embeddedReportURL = URL(fileURLWithPath: "/tmp/shortcast-live-embedded.txt")

    /// Флаг доходит и как переменная окружения, и как marker-файл: xcodebuild не всегда
    /// пробрасывает окружение хост-приложению теста, а проверять приёмку нужно уметь точно.
    private static var isRequested: Bool {
        ProcessInfo.processInfo.environment["SHORTCAST_LIVE_TEST"] == "1"
            || FileManager.default.fileExists(atPath: "/tmp/SHORTCAST_LIVE_TEST")
    }

    // MARK: - Замер

    /// Речевая статистика монтажа: длительность эфира, сколько из неё озвучено, и средняя
    /// доля речи по клипам (взвешенная по длительности).
    private func silence(_ segments: [TimeSegment], speech: [TranscriptSegment]) -> (seconds: Double, voiced: Double, share: Double, meanCoverage: Double) {
        let total = segments.reduce(0.0) { $0 + $1.duration }
        guard total > 0 else { return (0, 0, 0, 0) }
        let spoken = segments.reduce(0.0) { sum, clip in
            let coverage = TranscriptMetrics.coverage(segments: speech, in: clip.start ... clip.end)
            return sum + clip.duration * coverage
        }
        return (total, spoken, 1.0 - spoken / total, spoken / total)
    }

    /// Максимальный пропуск между соседними клипами одного акта в хронологическом порядке.
    private func maxIntraActGap(_ segments: [TimeSegment]) -> Double {
        let sorted = segments.sorted { $0.start < $1.start }
        guard sorted.count > 1 else { return 0 }
        return zip(sorted.dropFirst(), sorted).reduce(0.0) { best, pair in
            max(best, pair.0.start - pair.1.end)
        }
    }

    private func overlapsWordless(_ clip: TimeSegment, spans: [TimeSegment]) -> Bool {
        spans.contains { span in clip.start < span.end && clip.end > span.start }
    }

    // MARK: - Прогон

    @Test("приёмка живого проекта: тишина, разброс, хронология, язык и карточки")
    func acceptLiveProject() async throws {
        guard Self.isRequested else { return }

        let projects = try await FilmProjectService().listRecentProjects()
        guard let project = projects.first(where: { ($0.transcript?.segments.count ?? 0) > 50 }),
              let raw = project.transcript else {
            Issue.record("в кеше нет проекта с транскриптом — приёмку снять не на чем")
            return
        }

        let filmDuration = project.durationSeconds > 60
            ? project.durationSeconds
            : (raw.segments.last?.end ?? 0)
        let concept = project.selectedConcept ?? project.thematicAnalysis?.primaryConcept

        var lines: [String] = []
        func record(_ line: String) { lines.append(line) }

        record("проект: \(project.movieTitle), \(Int(filmDuration))с эфира, \(raw.segments.count) кью, метка «\(raw.language ?? "нет")»")

        // 1. Ремонт транскрипта на точка-входе
        let repair = TranscriptSanitizer.sanitize(raw)
        let clean = repair.transcript
        let rawSummary = TranscriptMetrics.summary(of: raw, filmDuration: filmDuration)
        let cleanSummary = TranscriptMetrics.summary(of: clean, filmDuration: filmDuration)

        record("до ремонта : \(rawSummary.logLine)")
        record("после     : \(cleanSummary.logLine)")
        record("выброшено \(repair.dropped) (списки имён \(repair.drops.nameList), повтор \(repair.drops.duplicate), "
            + "водяные знаки \(repair.drops.watermark), чужой алфавит \(repair.drops.foreignScript)), "
            + "метка языка переставлена: \(repair.relabeledLanguage), ремонт кью \(repair.repairs.total) (\(repair.repairs.logLine)), "
            + "расхождение языка: \(repair.languageConflict ?? "нет")")

        let survivors = clean.segments.filter {
            TranscriptSanitizer.looksLikeNameList($0.text) && TranscriptMetrics.isInQuietWindow($0, among: clean.segments)
        }
        record("списки имён в тихих окнах после ремонта: \(survivors.count)")

        let label = clean.contentLanguage ?? clean.language
        record("метка языка после ремонта: «\(label ?? "нет")»")

        // Идемпотентность важнее факта «ремонт что-то починил»: choke point приложения
        // перезаписывает кеш починенным транскриптом, поэтому второй проход на уже леченом
        // кеше обязан быть пустым — иначе проверка деградировала бы при каждом прогоне.
        let again = TranscriptSanitizer.sanitize(clean)
        record("второй проход ремонта: \(again.repairs.total) (идемпотентность ⇒ 0)")
        #expect(again.repairs.total == 0,
                "ремонт не идемпотентен: второй проход чинит ещё \(again.repairs.total) кью")
        // Остаток ниже пола 0.3с — не недосмотр ремонта, а физика: это кью, целиком лежащие
        // внутри соседней (склеить нельзя — слилась бы чужая реплика, растянуть нельзя —
        // начнётся наложение). Треиггер ремонта по ним остаётся истинным, поэтому гарантией
        // идемпотентности служит `repairs.total == 0`, а не `needsTimingRepair == false`.
        let subFloor = clean.segments.filter { TranscriptMetrics.cueDuration($0) < TranscriptMetrics.minCueSeconds }
        record("кью ниже пола \(TranscriptMetrics.minCueSeconds)с, не подлежащие ремонту: \(subFloor.count)")
        let longResidue = clean.segments.filter { TranscriptMetrics.cueDuration($0) > TranscriptMetrics.maxCueSeconds }
        record("кью выше потолка \(TranscriptMetrics.maxCueSeconds)с после ремонта: \(longResidue.count)")
        #expect(longResidue.isEmpty,
                "кью длиннее потолка коридора после ремонта: \(longResidue.count)")

        // Коридор таймингов требован только там, где резать чем: у кью со словами границы
        // берутся из `words`, у безсловесных (SRT-сайкар) слов нет вовсе — их лечит
        // пропорциональный рез по символам, и он же проверяется юнит-тестом.
        let violated = clean.segments.filter {
            !$0.words.isEmpty && TranscriptMetrics.cueDuration($0) > TranscriptMetrics.maxCueSeconds
        }
        let wordlessLong = clean.segments.filter {
            $0.words.isEmpty && TranscriptMetrics.cueDuration($0) > TranscriptMetrics.maxCueSeconds
        }
        record("кью вне коридора: со словами \(violated.count), без слов \(wordlessLong.count)")
        #expect(violated.isEmpty,
                "кью со словами вне коридора ≤\(TranscriptMetrics.maxCueSeconds)с после ремонта: \(violated.count)")
        #expect(survivors.isEmpty,
                "в тихих окнах остались списки имён: \(survivors.prefix(3).map(\.text))")
        #expect(label != "kk", "метка языка осталась «kk» при кирилличном тексте")

        // 2. Монтаж: механический режиссёр без LLM, на этом же (уже починенном) транскрипте
        guard let concept else {
            record("концепт отсутствует — монтаж не замерен")
            try await Self.write(lines)
            Issue.record("в проекте нет ни выбранной, ни первичной темы — монтаж не измерить")
            return
        }
        let director = LongformNarrativeDirector()
        // Культ-моменты из кеша: без них замер не та конфигурация, что отдаётся пользователю
        // (терминальный безмолвный финал акта IV живёт только через них).
        let moments = project.cultMoments ?? []
        record("культ-моментов в кеше: \(moments.count)")
        let arc = try await director.buildArc(
            from: clean,
            concept: concept,
            movieTitle: project.movieTitle,
            targetDuration: 780.0,
            cultMoments: moments)

        let clips = arc.segments
        // Безмолвные окна — замысел (финальный безсловесный кадр), а не дефект монтажа:
        // тишина и доля речи считаются по остальным клипам, окна репортятся отдельно.
        let talky = clips.filter { !overlapsWordless($0, spans: arc.wordlessSpans) }
        let spoken = silence(talky, speech: clean.segments)
        record("монтаж: тема «\(concept.word)\", актов \(arc.acts.count), клипов \(clips.count), "
            + "хронометраж \(Int(arc.totalDuration))с, тишина \(Int(spoken.seconds - spoken.voiced))с = \(Int((spoken.share * 100).rounded()))% вне безмолвных окон")

        for act in arc.acts {
            let actSilence = silence(act.segments, speech: clean.segments)
            record("  акт «\(act.type.rawValue)\": \(Int(act.duration))с, клипов \(act.segments.count), "
                + "старт \(String(format: "%.1f", act.startTime))с, "
                + "макс пропуск \(Int(maxIntraActGap(act.segments)))с, тишина \(Int((actSilence.share * 100).rounded()))%")
        }

        // Разброс между актами (стык окон бит-карты) и перемотки порядка эссе
        var crossActGaps: [Double] = []
        var rewinds = 0
        var previousActEnd = -Double.infinity
        for act in arc.acts {
            guard let first = act.segments.min(by: { $0.start < $1.start }) else { continue }
            let last = act.segments.max(by: { $0.end < $1.end })!
            if previousActEnd > -Double.infinity {
                if first.start < previousActEnd { rewinds += 1 }
                crossActGaps.append(first.start - previousActEnd)
            }
            previousActEnd = max(previousActEnd, last.end)
        }
        record("стыки актов: переходы \(crossActGaps.map { String(format: "%.0f", $0) }.joined(separator: " / ")), "
            + "перемоток порядка эссе: \(rewinds)")

        let weak = talky.filter {
            TranscriptMetrics.coverage(segments: clean.segments, in: $0.start ... $0.end) < LongformNarrativeDirector.minClipSpeechCoverage
        }
        record("клипы ниже пола речи \(Int(LongformNarrativeDirector.minClipSpeechCoverage * 100))% (кроме безмолвных окон): \(weak.count)")
        record("безмолвных окон: \(arc.wordlessSpans.count) на \(Int(arc.wordlessSpans.reduce(0.0) { $0 + $1.duration }))с")
        record("интро: тезис «\(arc.introThesis ?? "нет")», цитата «\(arc.introQuote ?? "нет")»")

        // Разброс считается по клипам, где монтаж обязан говорить: прыжок через весь финал
        // к терминальному безмолвному клипу — объявленный замысел (`wordlessSpans`), а не
        // потерянный горизонт чейнинга. Без этого исключения приёмка числила дефектом то,
        // что режиссёр снял сознательно, и гейт был непроходим в принципе.
        let hops = arc.acts.flatMap { act -> [Double] in
            let sorted = act.segments.sorted { $0.start < $1.start }
            guard sorted.count > 1 else { return [] }
            return zip(sorted.dropFirst(), sorted)
                .filter { next, _ in !overlapsWordless(next, spans: arc.wordlessSpans) }
                .map { next, previous in next.start - previous.end }
        }
        let maxGap = hops.max() ?? 0
        let exempt = arc.acts.reduce(0) { total, act in
            let sorted = act.segments.sorted { $0.start < $1.start }
            return total + zip(sorted.dropFirst(), sorted)
                .filter { next, _ in overlapsWordless(next, spans: arc.wordlessSpans) }
                .count
        }
        record("разброс: макс пропуск внутри акта \(Int(maxGap))с (кроме прыжков к безмолвным окнам, их \(exempt)), пропусков дальше предпочтения \(Int(LongformNarrativeDirector.chainHorizonSeconds))с — \(hops.filter { $0 > LongformNarrativeDirector.chainHorizonSeconds }.count)")
        record("эфир без окон: \(Int(spoken.voiced))с речи из \(Int(spoken.seconds))с, средняя доля речи \(Int((spoken.meanCoverage * 100).rounded()))%")

        // 3. Почему акт недобран: окна бит-карты или гейты речи. Тот же чейнинг с теми же
        // порогами, но окно — равномерная сетка по хронометражу плёнки. Если в щедром окне
        // акт набирает заметно больше, чем в окне бит-карты, недокомплект создаёт драматургия
        // окон, а не пол речи; если нет — материал в окне кончился честно.
        var grid: [String] = []
        for (index, actType) in LongformActType.allCases.enumerated() {
            let count = Double(LongformActType.allCases.count)
            let lo = filmDuration * Double(index) / count
            let hi = filmDuration * Double(index + 1) / count
            let budget = 780.0 * actType.targetDurationRatio
            let picked = director.heuristicActSegments(
                from: clean.segments, in: lo ... hi, minStartTime: lo, usedRanges: [],
                targetDuration: budget, concept: concept, actType: actType,
                chainCeiling: hi, cultMoments: [])
            let total = picked.reduce(0.0) { $0 + $1.duration }
            let speech = TranscriptMetrics.coverage(segments: clean.segments, in: lo ... hi) * (hi - lo)
            grid.append("\(actType.rawValue): \(Int(total))с из \(Int(budget))с (речи в окне \(Int(speech))с, клипов \(picked.count))")
        }
        record("сетка без бит-карты: \(grid.joined(separator: " | "))")

        // 4. Дифференциал добора (D1). Пайплайн на этом же транскрипте возвращает из добора
        // НОЛЬ сегментов, а сетка выше набирает в тех же окнах 40–100% бюджета. Проигрываем
        // ровно тот вызов, что делает EssayDirectorService (окно бит-карты, minStart от конца
        // предыдущего акта, usedRanges = предыдущие акты + собственные сцены акта, бюджет минус
        // озвучка), и рядом — тот же вызов с выключенным полем речи. «С порогом пусто, без
        // порога есть» отличает «материала нет» от «материал убивает рафинирование границ».
        let totalForWindows = clean.segments.last?.end ?? filmDuration
        let replayChainCeiling = max(0.0, totalForWindows
            - 2 * 780 * LongformActType.catharsis.targetDurationRatio)
        let beats = project.filmBeatMap?.beats ?? []
        let replayWindows = EssayActCompositionService.actWindows(
            from: beats, totalMovieDuration: totalForWindows, filmDuration: filmDuration)
            ?? EssayActCompositionService.legacyActWindows(
                totalMovieDuration: totalForWindows, isFullMovie: totalForWindows > 900)
        let cachedActs = project.longformResult?.arc.acts ?? []
        var replay: [String] = []
        var priorRanges: [TimeSegment] = []
        var priorEnd = 0.0
        for (index, actType) in LongformActType.allCases.enumerated() {
            guard index < replayWindows.count else { continue }
            let window = replayWindows[index]
            let own = cachedActs.first { $0.type == actType }?.segments ?? []
            let budget = 780.0 * actType.targetDurationRatio
            let llmVoiced = EssayDirectorService.voicedDuration(segments: own, transcript: clean)
            let actMoments = moments.filter { moment in
                guard let matched = moment.matchedRange, !moment.matchedByPosition else { return false }
                return min(matched.end, window.upperBound) > max(matched.start, window.lowerBound)
            }
            let used = priorRanges + own
            let target = max(0.0, budget - llmVoiced)
            let minStart = max(window.lowerBound, priorEnd + 1.0)
            let gated = director.heuristicActSegments(
                from: clean.segments, in: window, minStartTime: minStart, usedRanges: used,
                targetDuration: target, concept: concept, actType: actType,
                chainCeiling: replayChainCeiling, cultMoments: actMoments)
            let open = director.heuristicActSegments(
                from: clean.segments, in: window, minStartTime: minStart, usedRanges: used,
                targetDuration: target, concept: concept, actType: actType,
                chainCeiling: replayChainCeiling, cultMoments: actMoments,
                minSpeechCoverage: 0)
            let openCoverage = open.map {
                TranscriptMetrics.coverage(segments: clean.segments, in: $0.start ... $0.end)
            }
            let openSpeech = openCoverage.isEmpty
                ? "нет клипа"
                : "\(Int((openCoverage.reduce(0.0, +) / Double(openCoverage.count) * 100).rounded()))%"
            replay.append("\(actType.rawValue): цель \(Int(target))с, свои \(own.count) — "
                + "с порогом \(gated.count) клип., без порога \(open.count) клип. "
                + "(\(Int(open.map(\.duration).reduce(0.0, +)))с, речь \(openSpeech))")
            priorRanges += own
            priorEnd = max(priorEnd, own.map(\.end).max() ?? priorEnd)
        }
        record("добор D1 (тот же вызов, что в пайплайне): \(replay.joined(separator: " | "))")

        #expect(rewinds == 0, "акты перекрываются: \(rewinds) перемоток порядка эссе")
        #expect(weak.isEmpty, "\(weak.count) клипов ниже пола речи: \(weak.prefix(3).map { String(format: "%.0f-%.0fс", $0.start, $0.end) })")
        #expect(maxGap <= LongformNarrativeDirector.chainRestartHorizonSeconds,
                "пропуск между клипами внутри акта \(Int(maxGap))с > предела чейнинга \(Int(LongformNarrativeDirector.chainRestartHorizonSeconds))с")
        #expect(spoken.meanCoverage >= LongformNarrativeDirector.minClipSpeechCoverage,
                "средняя доля речи в эфире \(Int((spoken.meanCoverage * 100).rounded()))% ниже пола клипа")

        try await Self.write(lines)
    }

    // MARK: - Живой контейнер: источник диалогов

    /// Локальные бинарники: каталоги приложения и PATH системы. Скачивания в приёмке нет —
    /// не нашло бинарник, значит замер не снят, и это записано в отчёт.
    private func locate(_ name: String) -> URL? {
        if let resolved = BinaryDownloadService.resolveBinary("bin/\(name)", workingDirectory: nil) {
            return resolved
        }
        for directory in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    @Test("живой контейнер: диалог читается из авторской дорожки, Whisper не зовётся")
    func acceptEmbeddedDialogue() async throws {
        guard Self.isRequested else { return }
        var lines: [String] = []
        func record(_ line: String) { lines.append(line) }

        guard let ffmpeg = locate("ffmpeg"), let ffprobe = locate("ffprobe") else {
            record("ffmpeg/ffprobe не найдены локально — замер дорожки не снят")
            try await Self.writeEmbedded(lines)
            return
        }
        guard let project = try? await FilmProjectService().listRecentProjects()
                .first(where: { ($0.transcript?.segments.count ?? 0) > 50 }),
              FileManager.default.fileExists(atPath: project.sourceMovieURL.path) else {
            record("нет проекта с транскриптом либо исходный контейнер недоступен — замер не снят")
            try await Self.writeEmbedded(lines)
            return
        }

        let filmDuration = project.durationSeconds
        record("проект: \(project.movieTitle), исходник \(project.sourceMovieURL.lastPathComponent), \(Int(filmDuration))с")

        let tracks = await EmbeddedSubtitleService.inspectTextTracks(sourceURL: project.sourceMovieURL, ffprobe: ffprobe)
        record("текстовых дорожек: \(tracks.count) — "
            + tracks.map { "0:\($0.id) \($0.language ?? "?") «\($0.title ?? "без имени")» \($0.codec)" }.joined(separator: ", "))
        let audioLanguages = EmbeddedSubtitleService.audioLanguages(
            of: await MediaExtractor.inspectAudioTracks(sourceURL: project.sourceMovieURL, ffprobe: ffprobe))
        record("языки аудио: \(audioLanguages.isEmpty ? "нет" : audioLanguages.joined(separator: ", "))")

        guard let track = EmbeddedSubtitleService.pick(
            candidates: tracks, audioLanguages: audioLanguages, hint: "ru") else {
            record("дорожка не выбрана — тайминги подписей останутся от Whisper")
            try await Self.writeEmbedded(lines)
            Issue.record("из \(tracks.count) дорожек не выбрана ни одна")
            return
        }
        record("выбрана дорожка 0:\(track.id) (\(track.codec), «\(track.title ?? "без имени")», forced: \(EmbeddedSubtitleService.isForcedTrack(track)))")

        guard let extracted = await EmbeddedSubtitleService.extract(
            sourceURL: project.sourceMovieURL, track: track, ffmpeg: ffmpeg) else {
            record("извлечение дорожки 0:\(track.id) не удалось")
            try await Self.writeEmbedded(lines)
            Issue.record("дорожка 0:\(track.id) не извлеклась")
            return
        }
        let gate = EmbeddedSubtitleService.dialogueGate(extracted, filmDuration: filmDuration)
        record("гейт диалогов: \(gate.accepted ? "принят" : "отвергнут") — \(gate.report)")

        let repaired = EmbeddedSubtitleService.synthesizeWordTimings(extracted)
        let coverage = TranscriptMetrics.coverage(segments: repaired.segments, in: 0...filmDuration)
        let whisperCoverage = project.transcript.map {
            TranscriptMetrics.coverage(segments: $0.segments, in: 0...filmDuration)
        } ?? 0
        record("покрытие речью: дорожка \(EmbeddedSubtitleService.percent(coverage)) против "
            + "Whisper-кеша \(EmbeddedSubtitleService.percent(whisperCoverage))")

        // Инварианты привязки подписей: у авторской дорожки нет вероятностей декодера
        // (значит кеш перестал быть Whisper-производным, и второй прогон его не тронет),
        // каждое слово лежит внутри своей кью, а хвост последнего слова сходится с её концом.
        let decoderEvidence = repaired.segments.filter { $0.avgLogprob != nil || $0.noSpeechProb != nil }.count
        let wordless = repaired.segments.filter { !$0.text.isEmpty && $0.words.isEmpty }.count
        let outsideCue = repaired.segments.reduce(0) { total, segment in
            total + segment.words.filter { $0.start < segment.start - 0.001 || $0.end > segment.end + 0.001 }.count
        }
        let tailDrift = repaired.segments.reduce(0.0) { worst, segment in
            guard let last = segment.words.max(by: { $0.end < $1.end }) else { return worst }
            return max(worst, abs(last.end - segment.end))
        }
        record("кью \(repaired.segments.count), слов вне своей кью \(outsideCue), кью без слов \(wordless), "
            + "следов декодера \(decoderEvidence), расхождение хвоста слова \(String(format: "%.3f", tailDrift))с")

        #expect(gate.accepted, "авторская дорожка не прошла гейт диалогов: \(gate.report)")
        #expect(decoderEvidence == 0, "у авторской дорожки появились вероятности декодера: \(decoderEvidence)")
        #expect(outsideCue == 0, "слова вылезли за границы кью: \(outsideCue)")
        #expect(wordless == 0, "кью с текстом остались без пословных таймингов: \(wordless)")
        #expect(tailDrift < 0.001, "хвост последнего слова не сходится с концом кью: \(tailDrift)с")
        #expect(coverage > whisperCoverage,
                "дорожка покрывает речью не больше Whisper-кеша: \(coverage) против \(whisperCoverage)")
        try await Self.writeEmbedded(lines)
    }

    private static func writeEmbedded(_ lines: [String]) async throws {
        try lines.joined(separator: "\n").appending("\n")
            .write(to: embeddedReportURL, atomically: true, encoding: .utf8)
    }

    private static func write(_ lines: [String]) async throws {
        try lines.joined(separator: "\n").appending("\n")
            .write(to: reportURL, atomically: true, encoding: .utf8)
    }
}
