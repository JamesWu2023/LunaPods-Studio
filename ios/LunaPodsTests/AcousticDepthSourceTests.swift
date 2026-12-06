import CoreGraphics
import XCTest
import simd
@testable import LunaPods

final class AcousticDepthSourceTests: XCTestCase {
    private let size = CGSize(width: 1000, height: 800)
    private let k = simd_float3x3(columns: (SIMD3(600, 0, 0), SIMD3(0, 600, 0), SIMD3(500, 400, 1)))

    func testAxialDepthIsNotOffAxisRange() {
        let center = AcousticDepthMath.cameraPoint(uv: CGPoint(x: 0.5, y: 0.5), axialDepth: 2, size: size, intrinsics: k)
        let offAxis = AcousticDepthMath.cameraPoint(uv: CGPoint(x: 0.8, y: 0.5), axialDepth: 2, size: size, intrinsics: k)
        XCTAssertEqual(center, SIMD3<Float>(0, 0, -2))
        XCTAssertEqual(offAxis.x, 1, accuracy: 0.0001)
        XCTAssertEqual(simd_length(offAxis), sqrt(5), accuracy: 0.0001)
    }

    func testOutlineAndDepthUseIdenticalProjectionForAllDisplayRotations() throws {
        let sensor = CGPoint(x: 0.75, y: 0.25)
        let p = AcousticDepthMath.cameraPoint(uv: sensor, axialDepth: 1.7, size: size, intrinsics: k)
        for display in [CGAffineTransform.identity, CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0),
                        CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1),
                        CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)] {
            let actual = try XCTUnwrap(AcousticDepthMath.displayPoint(camera: p, size: size, intrinsics: k, display: display))
            let expected = sensor.applying(display)
            XCTAssertEqual(actual.x, expected.x, accuracy: 0.00001)
            XCTAssertEqual(actual.y, expected.y, accuracy: 0.00001)
        }
        XCTAssertNil(AcousticDepthMath.displayPoint(camera: SIMD3(0, 0, 1), size: size, intrinsics: k, display: .identity))
    }

    func testMetricBasisAgreesWithProjectionAndPreservesMetersAcrossOrientations() throws {
        let camera = SIMD3<Float>(0.6, 0.3, -2)
        let cases: [(CGAffineTransform, SIMD3<Float>)] = [
            (.identity, SIMD3(0.6, 0.3, 2)),
            (.init(a: 0, b: 3, c: -2, d: 0, tx: 1.3, ty: -0.2), SIMD3(0.3, -0.6, 2)),
            (.init(a: 0, b: -3, c: 2, d: 0, tx: -0.2, ty: 1.2), SIMD3(-0.3, 0.6, 2)),
            (.init(a: -3, b: 0, c: 0, d: -2, tx: 1.4, ty: 1), SIMD3(-0.6, -0.3, 2))
        ]
        for (display, expected) in cases {
            let basis = try XCTUnwrap(AcousticDisplayBasis(display))
            let actual = basis.position(camera)
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(simd_length(actual), simd_length(camera), accuracy: 0.00001)
            let other = SIMD3<Float>(-0.3, 0.5, -1.2)
            XCTAssertEqual(simd_distance(actual, basis.position(other)), simd_distance(camera, other), accuracy: 0.00001)
            let mapped = try XCTUnwrap(AcousticDepthMath.displayPoint(camera: camera, size: size, intrinsics: k, display: display))
            let axis = try XCTUnwrap(AcousticDepthMath.displayPoint(camera: SIMD3(0, 0, -2), size: size, intrinsics: k, display: display))
            XCTAssertEqual(mapped.x > axis.x, actual.x > 0)
            XCTAssertEqual(mapped.y < axis.y, actual.y > 0)
        }
        XCTAssertNil(AcousticDisplayBasis(CGAffineTransform(scaleX: 0, y: 1)))
        XCTAssertNil(AcousticDisplayBasis(CGAffineTransform(scaleX: -1, y: 1)))
    }

    func testPlaneAssociationTestsActualPolygon() {
        let triangle: [SIMD2<Float>] = [SIMD2(0,0), SIMD2(1,0), SIMD2(0,1)]
        XCTAssertTrue(AcousticDepthMath.inside(SIMD2(0.2, 0.4), polygon: triangle))
        XCTAssertFalse(AcousticDepthMath.inside(SIMD2(0.8, 0.8), polygon: triangle))
        XCTAssertFalse(AcousticDepthMath.inside(SIMD2(0,0), polygon: []))
    }

    func testMotionGateRejectsYawRollTranslationAndMissingInterval() {
        let identity = matrix_identity_float4x4
        XCTAssertFalse(AcousticDepthMath.rapidChange(from: identity, to: identity, dt: 0.14))
        for axis in [SIMD3<Float>(0,1,0), SIMD3<Float>(0,0,1)] {
            let abrupt = simd_float4x4(simd_quatf(angle: 0.4, axis: axis))
            XCTAssertTrue(AcousticDepthMath.rapidChange(from: identity, to: abrupt, dt: 0.14))
        }
        var shift = identity; shift.columns.3.x = 0.18
        XCTAssertTrue(AcousticDepthMath.rapidChange(from: identity, to: shift, dt: 0.14))
        XCTAssertTrue(AcousticDepthMath.rapidChange(from: identity, to: identity, dt: 1))
    }

    func testColorPlanesUseNativePixelCentersBeforeDisplayRotation() {
        let u = (CGFloat(48) + 0.5) / 256
        XCTAssertEqual(AcousticDepthMath.pixel(at: u, count: 1920), 363)
        XCTAssertEqual(AcousticDepthMath.pixel(at: u, count: 960), 181)
        XCTAssertEqual(AcousticDepthMath.pixel(at: 1, count: 960), 959)
    }

    func testConservativeColorBucketsAndAbstention() {
        func classify(_ y: UInt8, _ cb: UInt8, _ cr: UInt8, lux: CGFloat = 900, matrix: AcousticYCbCrMatrix = .bt601) -> AcousticColor? {
            AcousticColorMath.category(y: y, cb: cb, cr: cr, matrix: matrix, ambientIntensity: lux)
        }
        XCTAssertEqual(classify(76, 85, 255), .red)
        XCTAssertEqual(classify(226, 1, 149), .yellow)
        XCTAssertEqual(classify(182, 30, 12, matrix: .bt709), .green)
        XCTAssertEqual(classify(29, 255, 107), .blue)
        XCTAssertEqual(classify(120, 128, 128), .neutral)
        XCTAssertEqual(classify(218, 128, 128), .light)
        XCTAssertEqual(classify(29, 128, 128), .dark)
        XCTAssertNil(classify(76, 85, 255, lux: 40))
        XCTAssertNil(classify(1, 128, 128))
        XCTAssertNil(classify(151, 43, 201)) // orange, between accepted red and yellow bands
        XCTAssertNil(classify(105, 128, 139)) // weak chroma, below a reliable hue
    }
}
