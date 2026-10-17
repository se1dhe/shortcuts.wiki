import Testing
import Foundation
@testable import Shortcast

@Suite("EssayBeatMapService: парсер бит-карты и промпты (§2a)")
struct EssayBeatMapServiceTests {

    private func beat(_ name: String, _ s: Double, _ e: Double, oneLine: String = "Сцена") -> String {
        "{\"name\": \"\(name)\", \"positionPercentStart\": \(s), \"positionPercentEnd\": \(e), \"oneLine\": \"\(oneLine)\"}"
    }

    private let fourBeats = """
    {"analysis": "Разбор драматургии.", "beats": [
        {"name": "Точка отсчёта", "positionPercentStart": 50, "positionPercentEnd": 78, "oneLine": "Середина."},
        {"name": "Завязка", "positionPercentStart": 0, "positionPercentEnd": 22, "oneLine": "Начало."},
        {"name": "Кульминация", "positionPercentStart": 78, "positionPercentEnd": 100, "oneLine": "Финал."},
        {"name": "Слом", "positionPercentStart": 22, "positionPercentEnd": 50, "oneLine": "Поворот."}
    ]}
    """

    @Test("объект с analysis: 4 бита сортируются хронологически")
    func parsesObjectWithAnalysis() {
        let map = EssayBeatMapService.parseBeatMap(from: fourBeats, conceptWord: "Время", movieTitle: "Револьвер")
        #expect(map != nil)
        #expect(map?.conceptWord == "Время")
        #expect(map?.movieTitle == "Револьвер")
        #expect(map?.beats.count == 4)
        #expect(map?.beats.map { $0.positionPercentStart } == [0.0, 22.0, 50.0, 78.0])
        #expect(map?.beats.map(\.name) == ["Завязка", "Слом", "Точка отсчёта", "Кульминация"])
    }

    @Test("```-фенс снимается")
    func stripsCodeFence() {
        let fenced = "```json\n\(fourBeats)\n```"
        #expect(EssayBeatMapService.parseBeatMap(from: fenced, conceptWord: "Время", movieTitle: "Револьвер")?.beats.count == 4)
    }

    @Test("объект без analysis и голый массив — обе формы принимаются")
    func tolerantShapes() {
        let noAnalysis = "{\"beats\": [\(beat("A", 0, 25)), \(beat("B", 25, 50)), \(beat("C", 50, 75)), \(beat("D", 75, 100))]}"
        #expect(EssayBeatMapService.parseBeatMap(from: noAnalysis, conceptWord: "Эго", movieTitle: "Револьвер")?.beats.count == 4)

        let bareArray = "[\(beat("A", 0, 25)), \(beat("B", 25, 50)), \(beat("C", 50, 75)), \(beat("D", 75, 100))]"
        #expect(EssayBeatMapService.parseBeatMap(from: bareArray, conceptWord: "Эго", movieTitle: "Револьвер")?.beats.count == 4)
    }

    @Test("перценты клэмпятся в 0-100")
    func clampsPercents() {
        let json = "{\"beats\": [\(beat("A", -5, 22)), \(beat("B", 22, 50)), \(beat("C", 50, 78)), \(beat("D", 78, 150))]}"
        let map = EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")
        #expect(map?.beats.count == 4)
        #expect(map?.beats.first?.positionPercentStart == 0.0)
        #expect(map?.beats.last?.positionPercentEnd == 100.0)
    }

    @Test("end ≤ start: обмен границ, равные — дроп бита")
    func swapsOrDropsInverted() {
        let json = "{\"beats\": [" +
            "\(beat("A", 0, 10)), \(beat("B", 22, 10)), \(beat("C", 30, 30)), " +
            "\(beat("D", 40, 60)), \(beat("E", 60, 90)), \(beat("F", 90, 100))" +
            "]}"
        let map = EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")
        #expect(map?.beats.count == 5)
        #expect(map?.beats.contains { $0.name == "B" && $0.positionPercentStart == 10.0 && $0.positionPercentEnd == 22.0 } == true)
        #expect(map?.beats.contains { $0.name == "C" } == false)
    }

    @Test("меньше 4 битов → nil (фолбэк на легаси-окна)")
    func fewerThanFourIsNil() {
        let json = "{\"beats\": [\(beat("A", 0, 33)), \(beat("B", 33, 66)), \(beat("C", 66, 100))]}"
        #expect(EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер") == nil)
    }

    @Test("больше 6 битов → 6 крупнейших по размаху")
    func keepsSixLargestSpans() {
        let json = "{\"beats\": [" +
            "\(beat("A", 0, 10)), \(beat("B", 10, 30)), \(beat("C", 30, 60)), " +
            "\(beat("D", 60, 85)), \(beat("E", 85, 100)), \(beat("F", 41, 43)), \(beat("G", 20, 32))" +
            "]}"
        let map = EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")
        #expect(map?.beats.count == 6)
        #expect(map?.beats.contains { $0.name == "F" } == false)
        #expect(map?.beats.map { $0.positionPercentStart } == [0, 10, 20, 30, 60, 85])
    }

    @Test("пустые name дропаются")
    func dropsEmptyNames() {
        let json = "{\"beats\": [\(beat("", 0, 20)), \(beat("A", 0, 25)), \(beat("B", 25, 50)), \(beat("C", 50, 75)), \(beat("D", 75, 100))]}"
        #expect(EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")?.beats.count == 4)
    }

    @Test("дедуп стартов ближе 2%: живёт более ранний")
    func dedupesCloseStarts() {
        let json = "{\"beats\": [" +
            "\(beat("A", 0, 10)), \(beat("B", 10, 30)), \(beat("C", 30, 50)), " +
            "\(beat("D", 50, 70)), \(beat("E", 70, 90)), \(beat("F", 71, 100))" +
            "]}"
        let map = EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")
        #expect(map?.beats.count == 5)
        #expect(map?.beats.contains { $0.name == "F" } == false)
    }

    @Test("числа-строки и проценты разбираются снисходительно")
    func lenientNumbers() {
        let json = """
        {"beats": [
            {"name": "A", "positionPercentStart": "0%", "positionPercentEnd": "22,5", "oneLine": "x"},
            {"name": "B", "positionPercentStart": 25, "positionPercentEnd": 50, "oneLine": "x"},
            {"name": "C", "positionPercentStart": 50.0, "positionPercentEnd": 78, "oneLine": "x"},
            {"name": "D", "positionPercentStart": "78", "positionPercentEnd": 100, "oneLine": "x"}
        ]}
        """
        let map = EssayBeatMapService.parseBeatMap(from: json, conceptWord: "Эго", movieTitle: "Револьвер")
        #expect(map?.beats.count == 4)
        #expect(map?.beats.first?.positionPercentStart == 0.0)
        #expect(abs((map?.beats.first?.positionPercentEnd ?? 0) - 22.5) < 0.001)
    }

    @Test("промпт содержит анти-галлюцинационную строку")
    func promptHasAntiHallucinationLine() {
        let concept = ThematicConcept(
            word: "Эго", tagline: "Тег", philosophicalPremise: "Тезис",
            suggestedTitle: "Хук | «Револьвер»", accentColorHex: "#F5D020")
        let prompt = EssayBeatMapService.beatMapSystemPrompt(movieTitle: "Револьвер", concept: concept)
        #expect(prompt.contains("Используй ТОЛЬКО имена, события и реплики из среза диалогов и справки"))
        #expect(prompt.contains("Не выдумывай"))
        #expect(prompt.contains("«Револьвер»"))
    }
}
