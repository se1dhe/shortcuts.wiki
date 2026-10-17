import Foundation
import MLXLMCommon
import OSLog

/// Предлагает 3-7 культовых/узнаваемых моментов фильма локальной LLM (Director) строго под
/// утверждённую тему эссе. Промпт и парсинг живут здесь, вызов модели — домашняя гонка
/// «генерация vs таймаут». При любом сбое возвращает [], но каждая
/// деградация оставляет .notice строку с числами — молчание три прогона маскировало таймаут.
/// Никаких захардкоженных названий фильмов.
struct CultMomentProposalService: Sendable {

    private static let logger = Logger(subsystem: "app.shortcast", category: "CultMoments")

    /// Общий бюджет стадии: 3 попытки внутри обязаны уложиться (TaskGroup-гонка).
    static let requestTimeoutSeconds: TimeInterval = 180
    static let maxAttempts = 3
    /// Попытка, съевшая больше этой доли бюджета, не оставляет времени на повтор.
    private static let earlyOutBudgetShare = 0.6
    private static let maxContextChars = 6_000
    private static let maxDossierChars = 4_000
    /// Каноничный суффикс повтора (паттерн MomentFinderService/TranscriptCorrectionService).
    private static let invalidJSONRetrySuffix =
        "\n\nВНИМАНИЕ: предыдущий ответ был невалидным. Ответь ТОЛЬКО валидным JSON-массивом объектов без markdown, без пояснений и без текста до или после массива."

    /// Подсказка для LLM в роли киноведа: культовые моменты, усиливающие ВЫБРАННУЮ тему
    static func cultMomentsSystemPrompt(movieTitle: String, year: Int?, concept: ThematicConcept) -> String {
        let yearPart = year.map { " (\($0))" } ?? ""
        return """
        Ты — элитный киновед, драматург и автор глубоких философских видео-эссе на YouTube для Shortcast Cinema.
        Твоя задача — предложить от 3 до 7 культовых, узнаваемых или виральных моментов фильма «\(movieTitle)»\(yearPart), \
        которые КОНКРЕТНО УСИЛИВАЮТ уже выбранную тему эссе. Тему менять нельзя — моменты подбираются ПОД неё.

        ТЕМА ЭССЕ (утверждена автором):
        Слово-лейтмотив: «\(concept.word)»
        Слоган: \(concept.tagline)
        Философский тезис: \(concept.philosophicalPremise)

        ТРЕБОВАНИЯ:
        - Предлагай только РЕАЛЬНЫЕ знаменитые моменты этого фильма (иконические реплики, монологи, сцены-откровения). Не выдумывай.
        - Используй ТОЛЬКО имена героев и события из транскрипта и досье; не добавляй персонажей и сцены, которых нет в фильме.
        - Каждый момент должен работать на выбранную тему: объясни, как именно он её усиливает.
        - quoteFragments: 2-4 варианта одной и той же ключевой фразы по 2-6 слов, как она могла прозвучать \
        в русском дубляже фильма. Варианты нужны из-за ошибок автоматического распознавания речи: \
        дай близкие написания (с опечатками распознавания, другим порядком слов, частичными совпадениями).
        - position: одно слово из «начало», «первая треть», «середина», «финал» — где в фильме находится момент.
        - positionPercent: целое число 0-100 — твоя лучшая оценка позиции момента в фильме \
        (0 = самый первый кадр, 100 = самый конец; приблизительно, это нормально).
        - ВАЖНО: некоторые культовые моменты почти не содержат слов (например, безмолвный финал). \
        Для них НЕ выдумывай цитаты: выведи "quoteFragments": [] и укажи позицию; \
        rationale опиши визуально (что происходит в кадре).
        - rationale: почему этот момент культовый или виральный (1-2 предложения).
        - thesisRelevance: как именно момент усиливает тему эссе (1-2 предложения).

        ФОРМАТ ВЫВОДА:
        Ответь СТРОГО валидным JSON-массивом объектов без markdown-обёрток, без комментариев и без текста до или после массива:
        [
          {
            "quoteFragments": ["вариант фразы 1", "вариант фразы 2"],
            "rationale": "почему момент культовый/виральный",
            "thesisRelevance": "как усиливает тему эссе",
            "position": "середина",
            "positionPercent": 50
          },
          {
            "quoteFragments": [],
            "rationale": "визуальное описание безмолвной культовой сцены",
            "thesisRelevance": "как усиливает тему эссе",
            "position": "финал",
            "positionPercent": 96
          }
        ]
        """
    }

    /// User-промпт стадии: фильм, утверждённая тема, досье и прореженный срез диалогов.
    static func cultMomentsUserPrompt(
        movieTitle: String,
        year: Int?,
        concept: ThematicConcept,
        transcriptSample: String,
        dossier: FilmDossier?
    ) -> String {
        var promptParts: [String] = []
        let yearPart = year.map { " (\($0))" } ?? ""
        promptParts.append("Фильм: «\(movieTitle)»\(yearPart)")
        promptParts.append("Тема эссе: «\(concept.word)»")
        promptParts.append("Слоган: \(concept.tagline)")
        promptParts.append("Философский тезис: \(concept.philosophicalPremise)")
        if let dossier {
            var dossierText = "ДОСЬЕ ФИЛЬМА (справочный материал из открытых источников; может содержать спойлеры сюжета — используй его только как опору, не пересказывай):\n"
            if !dossier.tmdbKeywords.isEmpty {
                dossierText += "Ключевые слова: \(dossier.tmdbKeywords.prefix(30).joined(separator: ", "))\n"
            }
            if !dossier.wikiExtract.isEmpty {
                dossierText += String(dossier.wikiExtract.prefix(maxDossierChars))
            }
            promptParts.append(dossierText)
        }
        let cappedSample = sampleForPrompt(transcriptSample)
        promptParts.append("Срез ключевых диалогов фильма (распознан автоматически, возможны ошибки):\n\"\"\"\n\(cappedSample)\n\"\"\"")
        promptParts.append("Предложи от 3 до 7 культовых/узнаваемых моментов фильма, которые усиливают выбранную тему. Для каждого момента верни quoteFragments (пустой массив для безмолвных сцен), rationale, thesisRelevance, position и positionPercent. Верни СТРОГО валидный JSON-массив:")
        return promptParts.joined(separator: "\n\n")
    }

    /// Запрашивает моменты у Director-модели с таймаутом; при любом сбое возвращает []
    func proposeMoments(
        movieTitle: String,
        year: Int? = nil,
        concept: ThematicConcept,
        transcriptSample: String,
        dossier: FilmDossier? = nil,
        llm: ModelContainer?,
        timeout: TimeInterval? = nil
    ) async -> [CultMoment] {
        guard let llm else {
            Self.logger.notice("proposeMoments: LLM недоступен — \(transcriptSample.count, privacy: .public) символов среза не использованы, фолбэк []")
            return []
        }
        let sample = transcriptSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else {
            Self.logger.notice("proposeMoments: пустой срез транскрипта (0 из \(transcriptSample.count, privacy: .public) символов) — фолбэк []")
            return []
        }

        // Системный промпт строится ровно здесь и живёт в замыкании раннера — seam его не дублирует.
        let instructions = Self.cultMomentsSystemPrompt(movieTitle: movieTitle, year: year, concept: concept)
        let outcome = await Self.proposeWithRunner(
            movieTitle: movieTitle,
            year: year,
            concept: concept,
            transcriptSample: sample,
            dossier: dossier,
            runner: { prompt, meter in
                await Self.streamOnce(prompt: prompt, instructions: instructions, llm: llm, meter: meter)
            },
            timeout: timeout ?? Self.requestTimeoutSeconds
        )
        // Итог-строка только когда деградацию ещё никто не описал: обрыв/таймаут уже
        // залогированы одной строкой внутри seam-гонки (повторы запрещены).
        if outcome.moments.isEmpty && !outcome.timedOut && !outcome.cut {
            Self.logger.notice("proposeMoments: 0 моментов из \(outcome.streamedChars, privacy: .public) символов — фолбэк без LLM")
        }
        return outcome.moments
    }

    // MARK: - Generation

    /// Гонка «генерация vs таймаут» с внедряемым runner'ом (образец
    /// TranscriptCorrectionService.correctChunksWithRunner): тесты ловят TIMEOUT без модели.
    /// runner возвращает текст ответа либо nil (стрим упал); метр он обязан кормить по мере
    /// стрима, иначе ветка таймаута рапортует 0 символов вместо фактической длины обрыва.
    /// При выигрыше таймаута результат отменённой задачи всё равно дождивается: он несёт
    /// моменты, спасённые из оборванного потока (замеренный случай D2). `cut` — обрыв
    /// зафиксирован самой задачей генерации (её .notice уже напечатан), молчание запрещено.
    static func proposeWithRunner(
        movieTitle: String,
        year: Int? = nil,
        concept: ThematicConcept,
        transcriptSample: String,
        dossier: FilmDossier? = nil,
        runner: @escaping @Sendable (String, StreamMeter) async -> String?,
        timeout: TimeInterval = CultMomentProposalService.requestTimeoutSeconds,
        attempts: Int = CultMomentProposalService.maxAttempts
    ) async -> (moments: [CultMoment], timedOut: Bool, streamedChars: Int, cut: Bool) {
        let sample = transcriptSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else {
            Self.logger.notice("proposeWithRunner: пустой срез транскрипта (0 из \(transcriptSample.count, privacy: .public) символов) — 0 моментов")
            return ([], false, 0, false)
        }

        let userPrompt = cultMomentsUserPrompt(
            movieTitle: movieTitle,
            year: year,
            concept: concept,
            transcriptSample: sample,
            dossier: dossier
        )
        let meter = StreamMeter()

        let raced: (generation: Generation?, timedOut: Bool) = await withTaskGroup(of: Generation?.self) { group in
            group.addTask {
                await Self.generate(
                    userPrompt: userPrompt,
                    runner: runner,
                    meter: meter,
                    timeout: timeout,
                    attempts: attempts
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first {
                return (first, false)
            }
            // Таймаут тикнул первым: сиротливый результат дочерней задачи дочитываем —
            // withTaskGroup и так ждёт её перед выходом, дополнительного ожидания нет.
            return (await group.next() ?? nil, true)
        }

        // Метр читаем после гонки: отменённая задача к этому моменту уже остановилась.
        let streamedChars = meter.chars
        guard let generation = raced.generation else {
            Self.logger.notice("proposeMoments TIMEOUT после \(Int(timeout), privacy: .public)с — поток оборван на \(streamedChars, privacy: .public) символах")
            return ([], true, streamedChars, false)
        }
        if raced.timedOut, !generation.cut, generation.moments.isEmpty {
            // Стрим успел завершиться за миг до тика таймаута: таймаут не имеет права остаться
            // без строки, но и противоречить уже напечатанному успешному логу не должен.
            Self.logger.notice("proposeMoments TIMEOUT после \(Int(timeout), privacy: .public)с — поток оборван на \(streamedChars, privacy: .public) символах")
        }
        return (generation.moments, raced.timedOut, streamedChars, generation.cut)
    }

    /// 3 попытки со свежим ChatSession на каждую. Отмена гонки — НЕ конец стадии, а
    /// замеренный случай D2: поток обрывается посреди JSON без исключения, поэтому
    /// накопленный огрызок спасается через parseMoments (внутри — balancedArrayPrefix).
    /// Одна notice на событие обрыва, число символов всегда из метра (единый источник).
    private static func generate(
        userPrompt: String,
        runner: @escaping @Sendable (String, StreamMeter) async -> String?,
        meter: StreamMeter,
        timeout: TimeInterval,
        attempts: Int
    ) async -> Generation {
        var moments: [CultMoment] = []
        var cut = false
        let stageStarted = Date()

        func logCut(attempt: Int) {
            cut = true
            Self.logger.notice("proposeMoments output ОБРВАН (attempt \(attempt, privacy: .public), \(meter.chars, privacy: .public) chars) — TIMEOUT после \(Int(timeout), privacy: .public)с")
        }

        for attempt in 1...max(1, attempts) {
            if Task.isCancelled {
                logCut(attempt: attempt)
                break
            }
            let prompt = attempt == 1 ? userPrompt : userPrompt + invalidJSONRetrySuffix
            guard let raw = await runner(prompt, meter) else {
                if Task.isCancelled {
                    logCut(attempt: attempt)
                } else {
                    Self.logger.notice("proposeMoments attempt \(attempt, privacy: .public) FAILED на \(meter.chars, privacy: .public) символах — фолбэк []")
                }
                break
            }
            if Task.isCancelled {
                logCut(attempt: attempt)
                // Notices парсера гасим: обрыв уже описан logCut, иначе одна деградация
                // печаталась бы дважды с разными числами.
                moments = Self.parseMoments(from: raw, logIssues: false)
                if !moments.isEmpty {
                    Self.logger.notice("proposeMoments: спасено \(moments.count, privacy: .public) моментов из \(meter.chars, privacy: .public) символов обрыва")
                }
                break
            }
            Self.logger.notice("proposeMoments output (attempt \(attempt, privacy: .public), \(raw.count, privacy: .public) chars)")

            moments = Self.parseMoments(from: raw)
            if !moments.isEmpty { break }

            // Ранний выход по времени всей стадии, не отдельной попытки: обещание
            // «3 попытки обязаны уложиться» считается от старта стадии.
            let spent = Date().timeIntervalSince(stageStarted)
            if spent > timeout * earlyOutBudgetShare {
                if attempt < attempts {
                    Self.logger.notice("proposeMoments: стадия заняла \(Int(spent), privacy: .public)с из \(Int(timeout), privacy: .public)с бюджета — попытки \(attempt + 1, privacy: .public)...\(attempts, privacy: .public) не запускаются")
                }
                break
            }
        }
        return Generation(moments: moments, cut: cut)
    }

    /// Один стрим одной попытки со свежим ChatSession (паттерн MomentFinderService).
    private static func streamOnce(
        prompt: String,
        instructions: String,
        llm: ModelContainer,
        meter: StreamMeter
    ) async -> String? {
        let params = GenerateParameters(
            maxTokens: 2048,
            temperature: 0.4,
            topP: 0.95,
            topK: 40,
            minP: 0.05,
            repetitionPenalty: 1.05
        )

        let session = ChatSession(
            llm,
            instructions: instructions,
            generateParameters: params,
            additionalContext: ["enable_thinking": false])

        var raw = ""
        do {
            for try await token in session.streamResponse(to: prompt) {
                raw += token
                meter.add(token.count)
            }
        } catch {
            // Единственная notice о сбое стрима печатается в generate (попытка + символы);
            // здесь только детали ошибки, чтобы не дублировать одно событие на двух уровнях.
            Self.logger.debug("proposeMoments stream error: \(String(describing: type(of: error)), privacy: .public) — \(error.localizedDescription, privacy: .public)")
            // Отмена стрима приходит исключением, а обрезанный буфер — единственный источник
            // спэйсэлла: отдаём его наружу, иначе обрыв молча остаётся без моментов.
            return raw.isEmpty ? nil : raw
        }
        return raw
    }

    // MARK: - Parsing

    /// Парсит строгий JSON-массив моментов; принимает как чистый массив [...], так и объект
    /// {"moments": [...]}; обрезанный по таймауту массив спасается через balancedArrayPrefix.
    /// `logIssues: false` глушит собственные notices парсера — для вызова с пути обрыва,
    /// где деградацию уже описала строка ОБРВАН (без дублей чисел на одно событие).
    static func parseMoments(from jsonText: String, logIssues: Bool = true) -> [CultMoment] {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)

        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
            clean = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        struct RawMoment: Decodable {
            let quoteFragments: [String]?
            let rationale: String?
            let thesisRelevance: String?
            let position: String?
            let positionPercent: Double?

            // У локального типа компилятор не синтезирует CodingKeys под кастомный init
            enum CodingKeys: String, CodingKey {
                case quoteFragments, rationale, thesisRelevance, position, positionPercent
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                quoteFragments = try container.decodeIfPresent([String].self, forKey: .quoteFragments)
                rationale = try container.decodeIfPresent(String.self, forKey: .rationale)
                thesisRelevance = try container.decodeIfPresent(String.self, forKey: .thesisRelevance)
                position = try container.decodeIfPresent(String.self, forKey: .position)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // LLM может выдать 96, "96" или "96%" — парсим снисходительно, мусор → nil
                let rawPercent = try? container.decodeIfPresent(LenientNumber.self, forKey: .positionPercent)
                positionPercent = CultMomentProposalService.clampedPositionPercent(rawPercent?.value)
            }
        }
        struct RawMomentsResponse: Decodable {
            let moments: [RawMoment]?
        }

        var rawMoments: [RawMoment]?
        if let startArr = clean.range(of: "["),
           let endArr = clean.range(of: "]", options: .backwards),
           startArr.lowerBound <= endArr.lowerBound,
           let data = String(clean[startArr.lowerBound..<endArr.upperBound]).data(using: .utf8) {
            rawMoments = try? JSONDecoder().decode([RawMoment].self, from: data)
        } else if let data = clean.data(using: .utf8) {
            rawMoments = (try? JSONDecoder().decode(RawMomentsResponse.self, from: data))?.moments
        }

        // Ответ часто обрывается посреди JSON (таймаут стадии, лимит токенов) — берём
        // префикс до последнего целого объекта: 2679 символов дают 2-4 момента вместо 0.
        if rawMoments == nil,
           let salvaged = balancedArrayPrefix(from: clean),
           let data = salvaged.data(using: .utf8) {
            rawMoments = try? JSONDecoder().decode([RawMoment].self, from: data)
            if logIssues, let rawMoments {
                Self.logger.notice("parseMoments: JSON обрезан — спасено \(rawMoments.count, privacy: .public) объект(ов) из \(clean.count, privacy: .public) символов")
            }
        }

        guard let rawMoments else {
            if logIssues {
                Self.logger.notice("parseMoments: JSON не разобран — 0 моментов из \(clean.count, privacy: .public) символов")
            }
            return []
        }

        let parsed = rawMoments.compactMap { item -> CultMoment? in
            let fragments = (item.quoteFragments ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let hint = (item.position?.isEmpty == false) ? item.position : nil
            // Безмолвные моменты (пустые quoteFragments) оставляем при наличии позиции:
            // их подтвердит якорь по позиции в TranscriptMomentSearchService.validateMoments
            guard !fragments.isEmpty || hint != nil || item.positionPercent != nil else { return nil }
            return CultMoment(
                quoteFragments: fragments,
                rationale: item.rationale?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                thesisRelevance: item.thesisRelevance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                positionHint: hint,
                positionPercent: item.positionPercent
            )
        }
        guard !parsed.isEmpty else {
            if logIssues {
                Self.logger.notice("parseMoments: \(rawMoments.count, privacy: .public) объект(ов) без цитат и позиции — 0 моментов")
            }
            return []
        }
        return Array(parsed.prefix(7))
    }

    /// Спасает массив, оборванный посреди JSON или заваленный мусором: стек по `[`/`{`
    /// с учётом экранировок. Якорь — первый `[`, за которым идёт `{`, чтобы проза вида
    /// «[см. also]» и чекбоксы «- [ ]» до массива не сбивали скан. Массив закрылся сам —
    /// отдаём его целиком, отбрасывая хвост с чужими скобками. nil — только когда в огрызе
    /// нет ни одного целого элемента.
    static func balancedArrayPrefix(from text: String) -> String? {
        let chars = Array(text)
        var anchor: Int?
        var probe = 0
        while probe < chars.count {
            if chars[probe] == "[" {
                var next = probe + 1
                while next < chars.count, chars[next].isWhitespace { next += 1 }
                if next < chars.count, chars[next] == "{" {
                    anchor = probe
                    break
                }
            }
            probe += 1
        }
        guard let start = anchor else { return nil }

        var stack: [Character] = []
        var inString = false
        var escaped = false
        var lastElementEnd: Int?
        var i = start
        while i < chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else {
                switch c {
                case "\"":
                    inString = true
                case "[", "{":
                    stack.append(c)
                case "]", "}":
                    guard stack.last == (c == "]" ? "[" : "{") else {
                        // Мусорная скобка внутри потока: спасаем префикс до последнего целого элемента
                        if let end = lastElementEnd { return String(chars[start..<end]) + "]" }
                        return nil
                    }
                    stack.removeLast()
                    if stack.isEmpty {
                        return String(chars[start...i])   // массив закрылся честно — хвост не нужен
                    }
                    if stack.count == 1 { lastElementEnd = i + 1 }
                default:
                    break
                }
            }
            i += 1
        }
        // Сюда доходят только оборванные потоки: берём префикс до последнего целого элемента
        guard let end = lastElementEnd else { return nil }
        return String(chars[start..<end]) + "]"
    }

    // MARK: - Helpers

    /// Исход задачи генерации в гонке; nil-обёртка в Group = первым тикнул таймаут
    /// (тот же приём, что ChunkRun у TranscriptCorrectionService). `cut` — обрыв потока
    /// замечен и залогирован самой задачей; длина стрима сюда не кладётся: единственный
    /// источник числа — StreamMeter, читаемый после гонки.
    private struct Generation: Sendable {
        let moments: [CultMoment]
        let cut: Bool
    }

    /// Длина потока в реальном времени: генератор пишет по мере токенов, ветка таймаута
    /// читает — иначе в логе было бы «оборван на 0 символах» вместо фактических 2679.
    final class StreamMeter: @unchecked Sendable {
        private let lock = NSLock()
        private var counted = 0

        func add(_ characters: Int) {
            lock.lock()
            counted += characters
            lock.unlock()
        }

        var chars: Int {
            lock.lock()
            defer { lock.unlock() }
            return counted
        }
    }

    /// Снисходительный разбор числа из ответа LLM: Double, Int или строка ("96", "96%",
    /// "96,5"); любой мусор отбрасывается исключением → позиция станет nil
    private struct LenientNumber: Decodable {
        let value: Double

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let double = try? container.decode(Double.self) { value = double; return }
            if let int = try? container.decode(Int.self) { value = Double(int); return }
            if let string = try? container.decode(String.self) {
                let cleaned = string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .replacingOccurrences(of: ",", with: ".")
                if let double = Double(cleaned) { value = double; return }
            }
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Неразборчивое число positionPercent"
            ))
        }
    }

    /// Зажимает позицию 0-100; nil и нечисловые значения проходят как nil
    private static func clampedPositionPercent(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite else { return nil }
        return min(max(raw, 0.0), 100.0)
    }

    private static func sampleForPrompt(_ sample: String) -> String {
        guard sample.count > maxContextChars else { return sample }
        let lines = sample.components(separatedBy: "\n")
        let targetLines = max(1, lines.count * maxContextChars / sample.count)
        let step = max(1, lines.count / targetLines)
        let sampled = stride(from: 0, to: lines.count, by: step).map { lines[$0] }
        return String(sampled.joined(separator: "\n").prefix(maxContextChars))
    }
}
