import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
@testable import AcidScopeRender

struct SnapshotEncoderTests {
    @Test func encodesValidJPEGWithAspectPreservationAndExactYFlip() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let pool = IOSurfacePool(device: device),
              let encoder = SnapshotEncoder(surfacePool: pool, minInterval: 0.5) else {
            return
        }

        // Source BGRA texture simulating OpenGL bottom-left IOSurface memory layout:
        // rows 0..<32 (bottom of GL frame) = BLUE (0, 0, 255)
        // rows 32..<64 (top of GL frame)   = GREEN (0, 255, 0)
        let srcWidth = 128
        let srcHeight = 64
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: srcWidth,
            height: srcHeight,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead]
        guard let srcTexture = device.makeTexture(descriptor: descriptor) else {
            Issue.record("Failed to allocate source Metal texture")
            return
        }

        var bgra = [UInt8](repeating: 0, count: srcWidth * srcHeight * 4)
        for y in 0..<srcHeight {
            let isTopOfGLFrame = y >= srcHeight / 2
            for x in 0..<srcWidth {
                let idx = (y * srcWidth + x) * 4
                if isTopOfGLFrame {
                    // Green in BGRA
                    bgra[idx + 0] = 0
                    bgra[idx + 1] = 255
                    bgra[idx + 2] = 0
                    bgra[idx + 3] = 255
                } else {
                    // Blue in BGRA
                    bgra[idx + 0] = 255
                    bgra[idx + 1] = 0
                    bgra[idx + 2] = 0
                    bgra[idx + 3] = 255
                }
            }
        }
        bgra.withUnsafeBytes { raw in
            srcTexture.replace(
                region: MTLRegionMake2D(0, 0, srcWidth, srcHeight),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: srcWidth * 4
            )
        }

        guard let jpegData = encoder.encodeJPEG(from: srcTexture, width: 64, quality: 90, flipY: true) else {
            Issue.record("SnapshotEncoder returned nil JPEG data")
            return
        }

        // Verify JPEG magic bytes (FF D8 FF)
        #expect(jpegData.count > 16)
        #expect(jpegData[0] == 0xFF)
        #expect(jpegData[1] == 0xD8)
        #expect(jpegData[2] == 0xFF)

        // Decode JPEG and verify aspect ratio (64x32) and top=green / bottom=blue orientation
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            Issue.record("Failed to decode generated JPEG")
            return
        }
        #expect(cgImage.width == 64)
        #expect(cgImage.height == 32)

        let bytesPerRow = cgImage.width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * cgImage.height)
        guard let ctx = CGContext(
            data: &rgba,
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create decode CGContext")
            return
        }
        // CGContext draws image row 0 at top of bitmap memory (y=0 in buffer)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))

        let topIdx = (4 * cgImage.width + cgImage.width / 2) * 4
        let bottomIdx = ((cgImage.height - 5) * cgImage.width + cgImage.width / 2) * 4

        let topR = Int(rgba[topIdx + 0])
        let topG = Int(rgba[topIdx + 1])
        let topB = Int(rgba[topIdx + 2])

        let botR = Int(rgba[bottomIdx + 0])
        let botG = Int(rgba[bottomIdx + 1])
        let botB = Int(rgba[bottomIdx + 2])

        // Top of JPEG must be GREEN, bottom must be BLUE
        #expect(topG > 200 && topR < 40 && topB < 40)
        #expect(botB > 200 && botR < 40 && botG < 40)
    }

    @Test func cachesFramesWithinMinIntervalAndReturnsNilWhenPoolEmpty() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let pool = IOSurfacePool(device: device),
              let encoder = SnapshotEncoder(surfacePool: pool, minInterval: 10.0) else {
            return
        }

        // Empty pool returns nil
        #expect(encoder.encodeJPEG(width: 240, quality: 70) == nil)

        // Render a single frame via ProjectMOffscreenEngine into pool
        let engine = try ProjectMOffscreenEngine(width: 320, height: 180)
        pool.updateSurfaces(from: engine)
        let slot = try engine.renderNextSlot()
        pool.publish(slot: slot)

        guard let first = encoder.encodeJPEG(width: 240, quality: 70),
              let second = encoder.encodeJPEG(width: 240, quality: 70) else {
            Issue.record("Expected valid JPEG from rendered IOSurfacePool slot")
            return
        }
        #expect(first == second)
        #expect(first[0] == 0xFF && first[1] == 0xD8 && first[2] == 0xFF)
    }
}
