import XCTest
import UIKit
@testable import LunaPods

final class ColorRecipeTests: XCTestCase {
    private func swatch(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { renderer in
            color.setFill(); renderer.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        }.pngData()!
    }

    func testReferenceColourSignSerializationAndOriginal() throws {
        let original = swatch(.gray)
        let same = try ReferenceGrade.match(photo: original, reference: original)
        XCTAssertEqual(same.mid, [0, 0, 0])
        let warmer = try ReferenceGrade.match(photo: original, reference: swatch(.orange))
        XCTAssertGreaterThan(warmer.mid[0], 0); XCTAssertLessThan(warmer.mid[2], 0)
        var recipe = ColorRecipe(); recipe.reference = warmer
        XCTAssertEqual(try JSONDecoder().decode(ColorRecipe.self, from: JSONEncoder().encode(recipe)), recipe)
        XCTAssertNotNil(UIImage(data: try TravelImage.render(original, recipe: recipe)))
        recipe.strength = 0
        XCTAssertEqual(try TravelImage.render(original, recipe: recipe), original)
        XCTAssertThrowsError(try ReferenceGrade.match(photo: original, reference: Data([1,2])))
    }

    func testNeutralReferenceAndNamedPalettes() throws {
        let neutral = try ReferenceGrade.match(photo: swatch(.red), reference: swatch(.gray))
        XCTAssertEqual(neutral.chromaScale, 0)
        XCTAssertEqual(neutral.mid[0], neutral.mid[1], accuracy: 0.001)
        XCTAssertEqual(neutral.mid[1], neutral.mid[2], accuracy: 0.001)
        let amber = try XCTUnwrap(LookBaseline.resolve("Blade Runner 2049 Vegas haze", base: .init()))
        XCTAssertGreaterThan(amber.warmth, 0.8)
        XCTAssertNil(LookBaseline.resolve("warm highlights but keep the neon signs violet", base: amber))
        XCTAssertNil(LookBaseline.resolve("do not add warm highlights", base: amber))
        XCTAssertEqual(LookBaseline.resolve("less intense", base: amber)?.warmth, amber.warmth)
    }

    func testBilingualSpeechAndPreservingGradeAcrossTurns() throws {
        XCTAssertEqual(RecipeIntent.parse("set filter strength to forty percent"), .strength(0.4))
        XCTAssertEqual(RecipeIntent.parse("滤镜强度百分之四十"), .strength(0.4))
        XCTAssertEqual(RecipeIntent.parse("保存滤镜为雨夜"), .save("雨夜"))
        XCTAssertEqual(RecipeIntent.parse("undo last change"), .undo)
        let first = try XCTUnwrap(RecipeIntent.adjust("teal shadows, warm highlights", base: .init()))
        let next = try XCTUnwrap(RecipeIntent.adjust("再淡一点", base: first))
        XCTAssertGreaterThan(first.shadows, 0)
        XCTAssertEqual(next.highlights, first.highlights)
        XCTAssertEqual(next.shadows, first.shadows)
        XCTAssertEqual(next.strength, 0.8, accuracy: 0.0001)
        XCTAssertEqual(RecipeIntent.adjust("film noir", base: .init())?.saturation, -1)
    }

    @MainActor
    func testTwoQuickRevisionsQueueAndUndo() async throws {
        let studio = TravelStudio()
        let data = swatch(.gray)
        try studio.importWorkspacePhoto(data)
        studio.handleRecipe(.describe("teal shadows"))
        studio.handleRecipe(.describe("warm highlights"))
        for _ in 0..<100 where studio.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(studio.lookHistory, ["teal shadows", "warm highlights"])
        XCTAssertGreaterThan(studio.recipe.highlights, 0)
        studio.handleRecipe(.undo)
        XCTAssertEqual(studio.lookHistory, ["teal shadows"])
        XCTAssertEqual(studio.recipe.highlights, 0)
        XCTAssertGreaterThan(studio.recipe.shadows, 0)
        try studio.importWorkspacePhoto(data)
        XCTAssertTrue(studio.lookHistory.isEmpty)
    }
}

