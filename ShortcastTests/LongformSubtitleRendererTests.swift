import Testing
import Foundation
import CoreGraphics
import QuartzCore
import AppKit
@testable import Shortcast

@Suite("Longform Subtitle Renderer Tests")
struct LongformSubtitleRendererTests {

    @Test("Renderer builds overlay layer containing concept, subtitles, intro tagline, logo flash and subtle watermark")
    func testOverlayLayerStructure() async throws {
        let renderer = LongformSubtitleRenderer()
        let renderSize = CGSize(width: 1920, height: 1080)

        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let timedPhrases = [
            TimedSubtitlePhrase(start: 1.0, end: 3.5, text: "Эй. Никогда не позволяй никому говорить,"),
            TimedSubtitlePhrase(start: 3.6, end: 5.5, text: "что ты не сможешь чего-то сделать.")
        ]

        let overlay = await renderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: [],
            actStartTimes: [],
            totalDuration: 120.0,
            movieTitle: "В погоне за счастьем"
        )

        #expect(overlay.frame.size == renderSize)
        guard let sublayers = overlay.sublayers else {
            Issue.record("Expected overlay to have sublayers")
            return
        }

        // 1. Concept layer
        // 2. Subtitle phrases layer
        // 3. Intro tagline layer
        // 4. Logo flash layer
        // 5. Full length watermark layer
        // 6. Act cards layer
        #expect(sublayers.count >= 5)

        // Проверяем наличие слоя с водяным знаком (с анимацией watermarkFullLengthFade)
        let hasWatermark = sublayers.contains { layer in
            layer.animation(forKey: "watermarkFullLengthFade") != nil
        }
        #expect(hasWatermark, "Overlay must include a full-length subtle watermark")

        // Проверяем наличие слоя со вспышкой логотипа (с анимацией logoFlashFade)
        let hasLogoFlash = sublayers.contains { layer in
            layer.animation(forKey: "logoFlashFade") != nil
        }
        #expect(hasLogoFlash, "Overlay must include an intro logo flash layer")
    }

    @Test("Watermark mark is centered horizontally and placed below the subtitle stack")
    func testWatermarkCenteredBelowSubtitles() async throws {
        let renderer = LongformSubtitleRenderer()
        let renderSize = CGSize(width: 1920, height: 1080)

        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let timedPhrases = [
            TimedSubtitlePhrase(start: 1.0, end: 3.5, text: "Эй. Никогда не позволяй никому говорить,"),
            TimedSubtitlePhrase(start: 3.6, end: 5.5, text: "что ты не сможешь чего-то сделать.")
        ]

        let overlay = await renderer.makeOverlayLayer(
            renderSize: renderSize,
            concept: concept,
            timedPhrases: timedPhrases,
            acts: [],
            actStartTimes: [],
            totalDuration: 120.0,
            movieTitle: "В погоне за счастьем"
        )

        guard let watermarkContainer = overlay.sublayers?.first(where: { layer in
            layer.animation(forKey: "watermarkFullLengthFade") != nil
        }) else {
            Issue.record("Expected a full-length watermark container")
            return
        }
        guard let markLayer = watermarkContainer.sublayers?.first else {
            Issue.record("Expected watermark container to include a mark sublayer")
            return
        }
        guard let conceptLayer = overlay.sublayers?.first else {
            Issue.record("Expected overlay to include the central concept layer")
            return
        }

        // conceptY рендерера — это origin.y центрального слова концепта (первый саблейер оверлея)
        let conceptY = conceptLayer.frame.minY

        // 1. Метка строго по горизонтальному центру кадра
        #expect(abs(markLayer.frame.midX - renderSize.width / 2.0) < 0.5)

        // 2. Метка 3x размера: ровно 96x96pt (путь логотипа TelonyxLogo, не текстовый фолбэк)
        #expect(markLayer.frame.width == 96.0)
        #expect(markLayer.frame.height == 96.0)

        // 3. Новая формула высоты: markY = max(0, (subtitleBottomY - 14 - 96) * 0.5),
        //    где subtitleBottomY = conceptY - 18 - maxSubH, maxSubH >= 36.
        //    Арифметика верхней границы (maxSubH = 36, клэмп max(0,_) не активен при 1080p):
        //      subtitleBottomY <= conceptY - 18 - 36 = conceptY - 54
        //      markY <= (conceptY - 54 - 14 - 96) * 0.5 = (conceptY - 164) * 0.5 = conceptY/2 - 82
        //      maxY = markY + 96 <= conceptY/2 + 14   (допуск 1pt -> conceptY/2 + 15)
        #expect(markLayer.frame.maxY <= conceptY / 2.0 + 15.0)

        // 4. Метка не уходит выше верхнего края кадра (minY >= 0 — клэмп в формуле)
        #expect(markLayer.frame.minY >= 0.0)
    }

    @Test("Format screen lines wraps text correctly into cinema rhythm")
    func testFormatScreenLines() {
        let text = "Это очень важная и глубокая реплика главного героя фильма, меняющая всё восприятие картины"
        let lines = LongformSubtitleRenderer.formatScreenLines(text: text, maxChars: 32, maxWords: 4)
        #expect(!lines.isEmpty)
        for line in lines {
            #expect(!line.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    // MARK: Карточки актов (Act Transition Cards) — tagline от AI-режиссёра

    /// Контейнер карточки акта ищем по анимации actTypography_<index> среди субслоёв оверлея.
    private func findActCardContainer(in overlay: CALayer, actIndex: Int) -> CALayer? {
        let containers = overlay.sublayers?.flatMap { rootLayer -> [CALayer] in
            (rootLayer.sublayers ?? []).filter { layer in
                (layer.animationKeys() ?? []).contains { $0 == "actTypography_\(actIndex)" }
            }
        } ?? []
        return containers.first
    }

    private func makeActs(secondActTagline: String?) -> [LongformAct] {
        // tagline присваиваем мутацией: позиция поля в memberwise-инициализаторе
        // принадлежит агенту A (контракт — после dramaticBeat), тесту она безразлична.
        var second = LongformAct(
            type: .downfall,
            title: "Падение и Испытание",
            dramaticBeat: "Герой теряет опору",
            segments: [TimeSegment(start: 70, end: 150)])
        second.tagline = secondActTagline
        return [
            LongformAct(
                type: .hook,
                title: "Хук и Тезис",
                dramaticBeat: "Завязка истории",
                segments: [TimeSegment(start: 0, end: 60)]),
            second,
        ]
    }

    @Test("Карточка акта с tagline: три текстовых субслоя (надстрочник, tagline, заголовок) плюс линия")
    func testActCardWithTaglineHasThreeTextLayers() async throws {
        let renderer = LongformSubtitleRenderer()
        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let overlay = await renderer.makeOverlayLayer(
            renderSize: CGSize(width: 1920, height: 1080),
            concept: concept,
            timedPhrases: [],
            acts: makeActs(secondActTagline: "правила игры просты"),
            actStartTimes: [2.5, 70.0],
            totalDuration: 300.0,
            movieTitle: "В погоне за счастьем"
        )

        guard let container = findActCardContainer(in: overlay, actIndex: 1) else {
            Issue.record("Expected an act card container for act index 1")
            return
        }
        guard let sublayers = container.sublayers else {
            Issue.record("Expected the act card container to have sublayers")
            return
        }

        // Текстовые субслои несут отрисованный contents; линия — только backgroundColor
        let textLayers = sublayers.filter { $0.contents != nil }
        let lineLayers = sublayers.filter { $0.backgroundColor != nil }
        #expect(textLayers.count == 3, "Part + tagline + title expected as text sublayers")
        #expect(lineLayers.count == 1, "Exactly one accent line expected")
        #expect(sublayers.count == 4)

        // Порядок вёрстки сверху вниз: надстрочник → tagline → заголовок (y растет вверх)
        let partLayer = textLayers[0]
        let taglineLayer = textLayers[1]
        let titleLayer = textLayers[2]
        #expect(partLayer.frame.minY >= taglineLayer.frame.maxY, "Tagline must sit below the part overline")
        #expect(taglineLayer.frame.minY >= titleLayer.frame.maxY, "Tagline must sit above the act title")

        // Tagline строго по горизонтальному центру контейнера
        #expect(abs(taglineLayer.frame.midX - container.frame.width / 2.0) < 1.0)

        // Tagline мельче заголовка (Russo One 15pt против 34pt)
        #expect(taglineLayer.frame.height < titleLayer.frame.height)
    }

    @Test("Карточка акта без tagline: два текстовых субслоя плюс линия — как раньше")
    func testActCardWithoutTaglineHasTwoTextLayers() async throws {
        let renderer = LongformSubtitleRenderer()
        let concept = ThematicConcept(
            word: "СЧАСТЬЕ",
            tagline: "Никому не позволяй говорить, что ты не сможешь",
            philosophicalPremise: "Мечта и ответственность",
            suggestedTitle: "В погоне за счастьем",
            accentColorHex: "#FFE45C"
        )

        let overlay = await renderer.makeOverlayLayer(
            renderSize: CGSize(width: 1920, height: 1080),
            concept: concept,
            timedPhrases: [],
            acts: makeActs(secondActTagline: nil),
            actStartTimes: [2.5, 70.0],
            totalDuration: 300.0,
            movieTitle: "В погоне за счастьем"
        )

        guard let container = findActCardContainer(in: overlay, actIndex: 1) else {
            Issue.record("Expected an act card container for act index 1")
            return
        }
        guard let sublayers = container.sublayers else {
            Issue.record("Expected the act card container to have sublayers")
            return
        }

        let textLayers = sublayers.filter { $0.contents != nil }
        let lineLayers = sublayers.filter { $0.backgroundColor != nil }
        #expect(textLayers.count == 2, "Part + title only — today's shape")
        #expect(lineLayers.count == 1)
        #expect(sublayers.count == 3)
    }
}
