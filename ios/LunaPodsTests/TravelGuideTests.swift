import XCTest
import UIKit
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
@testable import LunaPods

final class TravelGuideTests: XCTestCase {
    func testVoiceMotorControlsRequireExplicitSingleCommand() {
        XCTAssertEqual(TravelCommand.parse("请开启头追。"), .start)
        XCTAssertEqual(TravelCommand.parse("关闭头追"), .stop)
        XCTAssertEqual(TravelCommand.parse("确认回中"), .confirm)
        XCTAssertNil(TravelCommand.parse("不要开启头追"))
        XCTAssertNil(TravelCommand.parse("开启头追然后关闭头追"))
        XCTAssertEqual(TravelCommand.parse("还有什么机位？"), .ask(.viewpoint, "还有什么机位？"))
        XCTAssertEqual(TravelCommand.parse("这是哪里"), .ask(.scene, "这是哪里"))
        XCTAssertEqual(TravelCommand.parse("换成胶片"), .look(.film))
        XCTAssertEqual(TravelCommand.parse("请跟随左边的红色巴士"), .follow("左边的红色巴士"))
        XCTAssertEqual(TravelCommand.parse("停止跟随"), .stopSubject)
        XCTAssertNil(TravelCommand.parse("不要跟随红色巴士"))
        XCTAssertNil(TravelCommand.parse("跟随"))
        XCTAssertEqual(TravelCommand.parse("开始录像"), .startVideo)
        XCTAssertEqual(TravelCommand.parse("设计一个运镜，向右摇五秒"), .designMove("向右摇五秒"))
        XCTAssertEqual(TravelCommand.parse("Design a camera move: tilt up"), .designMove("tilt up"))
        XCTAssertEqual(TravelCommand.parse("记起点"), .markStart)
        XCTAssertEqual(TravelCommand.parse("记终点"), .markEnd)
        XCTAssertEqual(TravelCommand.parse("五秒走一遍"), .playMove(5))
        XCTAssertEqual(TravelCommand.parse("Mark start"), .markStart)
        XCTAssertEqual(TravelCommand.parse("mark the end point"), .markEnd)
        XCTAssertEqual(TravelCommand.parse("Replay the move in five seconds"), .playMove(5))
        XCTAssertEqual(TravelCommand.parse("replay in 8 seconds"), .playMove(8))
        XCTAssertEqual(TravelCommand.parse("再来一遍"), .repeatMove)
        XCTAssertEqual(TravelCommand.parse("Do it again"), .repeatMove)
        XCTAssertEqual(TravelCommand.parse("Cancel move"), .cancelMove)
        XCTAssertEqual(TravelCommand.parse("follow the red bus on my left"), .follow("red bus on my left"))
        XCTAssertEqual(TravelCommand.parse("Could you follow the green sign?"), .follow("green sign"))
        XCTAssertEqual(TravelCommand.parse("Please tell me about this place"), .ask(.scene, "Please tell me about this place"))
        XCTAssertNil(TravelCommand.parse("I have five seconds"))
        XCTAssertEqual(TravelCommand.parse("Please start head tracking"), .start)
        XCTAssertEqual(TravelCommand.parse("Stop recording"), .stopVideo)
        XCTAssertEqual(TravelCommand.parse("机内徕卡自然"), .cameraFilter(.leicaNatural))
        XCTAssertEqual(TravelCommand.parse("Leica Vivid"), .cameraFilter(.leicaVivid))
        XCTAssertEqual(TravelCommand.parse("Leica Chrome"), .cameraFilter(.leicaChrome))
        XCTAssertEqual(TravelCommand.parse("机内正片"), .cameraFilter(.posFilm))
        XCTAssertEqual(TravelCommand.parse("Neg Film"), .cameraFilter(.negFilm))
        XCTAssertEqual(TravelCommand.parse("CC Film"), .cameraFilter(.ccFilm))
        XCTAssertEqual(TravelCommand.parse("NC Film"), .cameraFilter(.ncFilm))
        XCTAssertEqual(TravelCommand.parse("机内清新"), .cameraFilter(.fresh))
        XCTAssertEqual(TravelCommand.parse("Cinematic"), .cameraFilter(.cinematic))
        XCTAssertEqual(TravelCommand.parse("滤镜强度弱"), .cameraFilterStrength(.low))
        XCTAssertEqual(TravelCommand.parse("filter strength medium"), .cameraFilterStrength(.medium))
        XCTAssertEqual(TravelCommand.parse("camera filter strength high"), .cameraFilterStrength(.high))
        XCTAssertEqual(TravelCommand.parse("换成胶片"), .look(.film))
    }
    func testFollowAxesAndCameraLetterbox() {
        let centered = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertEqual(SubjectFraming.command(for: centered), .stopped)
        let command = SubjectFraming.command(for: CGRect(x: 0.82, y: 0.76, width: 0.12, height: 0.1))
        XCTAssertGreaterThan(command.horizontal, 0)
        XCTAssertGreaterThan(command.vertical, 0)
        XCTAssertLessThanOrEqual(command.horizontal, 65)
        let drift = CGRect(x: 0.65, y: 0.45, width: 0.10, height: 0.10)
        XCTAssertEqual(SubjectFraming.command(for: drift, style: .relaxed), .stopped)
        XCTAssertGreaterThan(SubjectFraming.command(for: drift, style: .centered).horizontal, 0)
        let nearEdge = CGRect(x: 0.89, y: 0.45, width: 0.10, height: 0.10)
        XCTAssertGreaterThan(SubjectFraming.command(for: nearEdge, style: .relaxed).horizontal, 0)
        let rect = SubjectFraming.overlay(CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                                          sourceAspect: 2, canvas: CGSize(width: 100, height: 200), fill: false)
        XCTAssertEqual(rect, CGRect(x: 0, y: 75, width: 50, height: 25))
    }
    func testPhotoQuestionUsesSelectedServiceAndSingleExplicitImage() throws {
        let prompt = TravelQuestion.viewpoint.instruction(place: "伦敦", question: "推荐机位")
        let schema: [String: Any] = ["type": "OBJECT", "required": ["answer"], "properties": ["answer": ["type": "STRING"]]]
        let request = try CreativeAPI.makeRequest(key: "fixture", instruction: "Answer concisely.", text: prompt,
                                                  schema: schema, imageJPEG: Data([1, 2]))
        XCTAssertEqual(request.url?.host, "api.deepseek.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertTrue((content[0]["text"] as? String)?.contains("伦敦") == true)
        XCTAssertEqual((content[1]["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,AQI=")
        XCTAssertNil(request.url?.query)
    }
    func testLocalLooksProduceDifferentRealImages() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 25, height: 16)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 25, height: 16))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 1))
        let original = try TravelImage.prepare(data)
        let mono = try TravelImage.prepare(data, look: .mono)
        XCTAssertNotEqual(original, mono)
        XCTAssertEqual(UIImage(data: original)?.size, UIImage(data: mono)?.size)
        XCTAssertThrowsError(try TravelImage.prepare(Data([1, 2])))
    }
    func testSubjectWaitsForIdentificationReplaysFramesAndRejectsLowConfidence() async throws {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        let box = CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)
        let sequence = FollowSequence { bounds in
            var count = 0
            return { _ in
                count += 1
                return (bounds, count <= 3 ? 0.9 : 0.1)
            }
        }
        guard case .first(let jpeg) = try await sequence.frame(pixels) else { return XCTFail("Missing seed image") }
        XCTAssertNotNil(UIImage(data: jpeg))
        guard case .waiting = try await sequence.frame(pixels) else { return XCTFail("Moved before matching") }
        try await sequence.seed(box)
        guard case .tracked(let current) = try await sequence.frame(pixels) else { return XCTFail("No live box") }
        XCTAssertEqual(current, box)
        do { _ = try await sequence.frame(pixels); XCTFail("Weak observation accepted") }
        catch FollowFailure.lost {}
    }

    func testPortraitEXIFIsBakedOnceWhenFilteringAndExporting() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }
        let cg = try XCTUnwrap(image.cgImage)
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let normalized = try TravelImage.prepare(bytes as Data)
        let filtered = try TravelImage.prepare(normalized, look: .film)
        let result = try XCTUnwrap(UIImage(data: filtered)?.cgImage)
        XCTAssertEqual(result.width, cg.height)
        XCTAssertEqual(result.height, cg.width)
    }
}
