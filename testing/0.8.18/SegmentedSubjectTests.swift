import Foundation

@main struct SegmentedSubjectTests {
    static func main() async throws {
        // Ultralytics' public bus.jpg shows a bus behind several pedestrians.
        let jpg = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let segmenter = SpokenSubjectSegmenter.shared
        func locate(_ prompt: String) async throws -> CGRect {
            try await segmenter.locate(jpg, query: SpokenSubjectQuery(prompt)!, compiledModel: url)
        }
        let bus = try await locate("the bus")
        print("Bus bounds:", bus)
        precondition(bus.width > 0.60 && bus.height > 0.28 && bus.midY > 0.48)
        let left = try await locate("跟拍左边的人")
        let right = try await locate("the rightmost person")
        print("Pedestrian centres:", left.midX, right.midX)
        precondition(left.midX < 0.40 && right.midX > 0.65)
        do { _ = try await locate("the person"); preconditionFailure("ambiguous person selected") }
        catch SpokenSubjectQuery.Issue.ambiguous {}
        do { _ = try await locate("小猫"); preconditionFailure("missing cat selected") }
        catch SpokenSubjectQuery.Issue.missing {}
        let mouse = SpokenSubjectQuery("跟拍白色鼠标")!
        precondition(mouse.category == 64 && mouse.colour == .white)
        let other = SpokenSubjectQuery("follow the white computer mouse")!
        precondition(other.category == mouse.category && other.colour == mouse.colour)
        let white = SpokenSubjectQuery.Candidate(bounds: left, colourFraction: 0.8)
        let black = SpokenSubjectQuery.Candidate(bounds: right, colourFraction: 0.03)
        let selection = try mouse.select([black,white])
        precondition(selection == left)
        precondition(SpokenSubjectQuery("the person holding the mouse") == nil)
        print("Passed on-device model replay, bilateral coordinates, colour selection, missing and ambiguous targets.")
    }
}
