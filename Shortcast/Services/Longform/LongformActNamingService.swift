import Foundation

/// Адаптивное LLM-название и драматургическая задача одного акта
struct LongformActDescriptor: Equatable, Sendable {
    let type: LongformActType
    let title: String
    let beat: String
}

/// Генерация адаптивных названий и задач 4 актов кино-эссе под конкретный фильм и тему (SOLID).
/// Промпт и парсинг живут здесь, сам LLM-вызов — в MomentFinderService (владелец модели).
final class LongformActNamingService: Sendable {

    private static let requestTimeoutSeconds: TimeInterval = 45

    /// Подсказка для LLM: названия актов опираются на реальный сюжет и тему, а не на абстрактные шаблоны
    static func actNamingSystemPrompt(movieTitle: String, movieYear: String = "", concept: ThematicConcept) -> String {
        let year = movieYear.trimmingCharacters(in: .whitespacesAndNewlines)
        let filmLine = year.isEmpty ? "«\(movieTitle)»" : "«\(movieTitle)» (\(year))"

        return """
        Ты — драматург Shortcast Cinema, создающий глубокие кинематографические видео-эссе по мотивам фильмов.
        Твоя задача — придумать НАЗВАНИЯ и драматургические задачи для 4 актов сквозного монтажа фильма \(filmLine) вокруг выбранной темы эссе.

        ТЕМА ЭССЕ:
        Слово-лейтмотив: «\(concept.word)»
        Слоган: \(concept.tagline)
        Философский тезис: \(concept.philosophicalPremise)

        СТРОГАЯ СТРУКТУРА АКТОВ:
        1. hook — «Хук и Тезис»: сильнейший диалог или монолог, задающий главный конфликт.
        2. downfall — «Падение и Испытание»: разрушение стабильности, потеря, кризис и сомнения героя.
        3. struggle — «Борьба и Упорство»: пик напряжения, борьба вопреки всему, способность терпеть боль.
        4. catharsis — «Катарсис и Прорыв»: финальное откровение, триумф духа или пронзительное одиночество.

        ТРЕБОВАНИЯ:
        - Каждое название ОБЯЗАНО опираться на конкретный сюжет, сцены и героев фильма \(filmLine), а не на абстрактные шаблоны.
        - Название: 2-5 слов, ёмко и атмосферно, на русском языке, БЕЗ слова «Акт».
        - dramaticBeat: одно предложение о том, что происходит в акте драматургически.
        - Типы актов строго в заданном порядке: hook, downfall, struggle, catharsis.

        ФОРМАТ ВЫВОДА:
        Ответь СТРОГО валидным JSON-массивом из 4 объектов без markdown-оберток и пояснений:
        [
          {"type": "hook", "title": "...", "dramaticBeat": "..."},
          {"type": "downfall", "title": "...", "dramaticBeat": "..."},
          {"type": "struggle", "title": "...", "dramaticBeat": "..."},
          {"type": "catharsis", "title": "...", "dramaticBeat": "..."}
        ]
        """
    }

    /// Парсит массив актов из ответа модели. Принимает как чистый массив [...], так и объект {"acts": [...]}.
    /// Поле dramaticBeat опционально; при любом сбое или нарушении канонического порядка типов возвращает nil.
    static func parseActDescriptors(from jsonText: String) -> [LongformActDescriptor]? {
        var clean = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Снимаем markdown обертки ```json ... ```
        if clean.hasPrefix("```") {
            let lines = clean.components(separatedBy: "\n")
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") }
            clean = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        struct RawAct: Decodable {
            let type: String?
            let title: String?
            let dramaticBeat: String?
        }
        struct RawActsResponse: Decodable {
            let acts: [RawAct]?
        }

        let rawActs: [RawAct]?
        if let startArr = clean.range(of: "["),
           let endArr = clean.range(of: "]", options: .backwards),
           startArr.lowerBound <= endArr.lowerBound,
           let data = String(clean[startArr.lowerBound..<endArr.upperBound]).data(using: .utf8) {
            rawActs = try? JSONDecoder().decode([RawAct].self, from: data)
        } else if let data = clean.data(using: .utf8) {
            rawActs = (try? JSONDecoder().decode(RawActsResponse.self, from: data))?.acts
        } else {
            rawActs = nil
        }

        guard let rawActs, rawActs.count == 4 else { return nil }

        let canonicalOrder: [LongformActType] = [.hook, .downfall, .struggle, .catharsis]
        var descriptors: [LongformActDescriptor] = []
        for (raw, expectedType) in zip(rawActs, canonicalOrder) {
            guard let rawType = raw.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  actType(forKey: rawType) == expectedType,
                  let title = raw.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            descriptors.append(LongformActDescriptor(
                type: expectedType,
                title: title,
                beat: raw.dramaticBeat?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            ))
        }
        return descriptors
    }

    /// Запрашивает у локальной LLM адаптивные названия актов с таймаутом; при любом сбое возвращает nil —
    /// вызывающий код использует шаблонные дескрипторы (незаметная деградация без LLM)
    func suggestActDescriptors(
        movieTitle: String,
        movieYear: String = "",
        concept: ThematicConcept,
        modelManager: ModelManager? = nil,
        dossier: FilmDossier? = nil
    ) async -> [LongformActDescriptor]? {
        guard let modelManager else { return nil }
        await modelManager.prepareDirectorIfNeeded()

        return await withTaskGroup(of: [LongformActDescriptor]?.self) { group in
            group.addTask {
                await modelManager.momentFinder.analyzeActDescriptors(
                    movieTitle: movieTitle,
                    movieYear: movieYear,
                    concept: concept,
                    dossier: dossier
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.requestTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    /// Сопоставляет ключ типа акта из JSON (hook/downfall/struggle/catharsis или русское rawValue) с enum
    private static func actType(forKey key: String) -> LongformActType? {
        switch key {
        case "hook", "хук", "хук и тезис": return .hook
        case "downfall", "падение", "падение и испытание": return .downfall
        case "struggle", "борьба", "борьба и упорство": return .struggle
        case "catharsis", "катарсис", "катарсис и прорыв": return .catharsis
        default: return nil
        }
    }
}
