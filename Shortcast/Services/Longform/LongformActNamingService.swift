import Foundation

/// Название и драматургическая задача одного акта: носитель текста, который
/// генерирует уже пост-монтажная стадия (EssayTextGroundingService).
struct LongformActDescriptor: Equatable, Sendable {
    let type: LongformActType
    let title: String
    let beat: String
}

/// Разбор JSON-ответа с типизацией 4 актов (канонический порядок, непустые titles).
/// Генерация текстов актов переехала в EssayTextGroundingService: она видит реальный монтаж,
/// а не только название и тему фильма.
final class LongformActNamingService: Sendable {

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
