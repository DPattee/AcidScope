import Foundation
import Metal
import Testing
@testable import AcidScopeRender

struct MetalUYVYConverterTests {
    private static func makeBGRA8Texture(device: MTLDevice, width: Int, height: Int, pixels: [UInt8]) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4
            )
        }
        return tex
    }

    private static func solidPixels(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            out[i * 4 + 0] = b
            out[i * 4 + 1] = g
            out[i * 4 + 2] = r
            out[i * 4 + 3] = 255
        }
        return out
    }

    private static func assertClose(_ actual: UInt8, _ expected: UInt8, label: String, tolerance: Int = 1) {
        let diff = abs(Int(actual) - Int(expected))
        #expect(diff <= tolerance, "\(label): expected \(expected) ±\(tolerance), got \(actual)")
    }

    @Test func rec709StudioSwingUYVYConversionMatchesReferenceValues() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            Issue.record("No Metal device available")
            return
        }
        let converter = try MetalUYVYConverter(device: device)

        let cases: [(name: String, r: UInt8, g: UInt8, b: UInt8, u: UInt8, y: UInt8, v: UInt8)] = [
            ("Black", 0, 0, 0, 128, 16, 128),
            ("White", 255, 255, 255, 128, 235, 128),
            ("Red", 255, 0, 0, 102, 63, 240),
            ("Green", 0, 255, 0, 42, 173, 26),
            ("Blue", 0, 0, 255, 240, 32, 118)
        ]

        let w = 8
        let h = 4
        guard let outBuf = device.makeBuffer(length: w * h * 2, options: .storageModeShared) else {
            Issue.record("Failed to allocate output MTLBuffer")
            return
        }

        for testCase in cases {
            let pixels = Self.solidPixels(width: w, height: h, r: testCase.r, g: testCase.g, b: testCase.b)
            guard let tex = Self.makeBGRA8Texture(device: device, width: w, height: h, pixels: pixels),
                  let cb = queue.makeCommandBuffer() else {
                Issue.record("Failed to create texture/command buffer for \(testCase.name)")
                return
            }

            #expect(converter.encodeUYVY(
                commandBuffer: cb,
                source: tex,
                destination: outBuf,
                outWidth: w,
                outHeight: h,
                flipY: true,
                hudState: nil
            ))
            cb.commit()
            cb.waitUntilCompleted()

            let ptr = outBuf.contents().assumingMemoryBound(to: UInt8.self)
            Self.assertClose(ptr[0], testCase.u, label: "\(testCase.name) U")
            Self.assertClose(ptr[1], testCase.y, label: "\(testCase.name) Y0")
            Self.assertClose(ptr[2], testCase.v, label: "\(testCase.name) V")
            Self.assertClose(ptr[3], testCase.y, label: "\(testCase.name) Y1")
        }
    }

    @Test func bgraYFlipAndScalingPlacesBandsInExpectedRows() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            Issue.record("No Metal device available")
            return
        }
        let converter = try MetalUYVYConverter(device: device)

        // Source 128x64: bottom half (y < 32 in GL/IOSurface row order) is blue; top half (y >= 32) is red.
        let srcW = 128
        let srcH = 64
        var srcPixels = [UInt8](repeating: 255, count: srcW * srcH * 4)
        for y in 0..<srcH {
            for x in 0..<srcW {
                let idx = (y * srcW + x) * 4
                if y < srcH / 2 {
                    srcPixels[idx + 0] = 255 // B
                    srcPixels[idx + 1] = 0   // G
                    srcPixels[idx + 2] = 0   // R
                } else {
                    srcPixels[idx + 0] = 0   // B
                    srcPixels[idx + 1] = 0   // G
                    srcPixels[idx + 2] = 255 // R
                }
                srcPixels[idx + 3] = 255
            }
        }

        let dstW = 256
        let dstH = 128
        guard let srcTex = Self.makeBGRA8Texture(device: device, width: srcW, height: srcH, pixels: srcPixels),
              let dstBuf = device.makeBuffer(length: dstW * dstH * 4, options: .storageModeShared),
              let cb = queue.makeCommandBuffer() else {
            Issue.record("Failed to allocate resources")
            return
        }

        #expect(converter.encodeBGRA(
            commandBuffer: cb,
            source: srcTex,
            destination: dstBuf,
            outWidth: dstW,
            outHeight: dstH,
            flipY: true,
            hudState: nil
        ))
        cb.commit()
        cb.waitUntilCompleted()

        let ptr = dstBuf.contents().assumingMemoryBound(to: UInt8.self)
        // After Y-flip, top rows (y=10) must be Red and bottom rows (y=dstH-10) must be Blue.
        let topIdx = (10 * dstW + dstW / 2) * 4
        #expect(ptr[topIdx + 2] > 240 && ptr[topIdx + 0] < 15)
        let botIdx = ((dstH - 10) * dstW + dstW / 2) * 4
        #expect(ptr[botIdx + 0] > 240 && ptr[botIdx + 2] < 15)
    }

    @Test func empiricalProjectMOrientationMatchesUYVYAndBGRAOutput() throws {
        guard let pool = IOSurfacePool(),
              let queue = pool.device.makeCommandQueue() else {
            Issue.record("No Metal device available")
            return
        }
        let converter = try MetalUYVYConverter(device: pool.device)
        let engine = try ProjectMOffscreenEngine(width: 256, height: 256)

        // Minimal MilkDrop preset drawing a solid bright green shape in the upper half (y = 0.85).
        let syntheticPreset = """
        MILKDROP_PRESET_VERSION=201
        [preset00]
        fRating=5.000
        fGammaAdj=1.000
        fDecay=0.500
        fVideoEchoZoom=1.000
        fVideoEchoAlpha=0.000
        fWaveAlpha=0.000
        ob_a=0.000
        ib_a=0.000
        mv_a=0.000
        shapecode_0_enabled=1
        shapecode_0_sides=4
        shapecode_0_additive=0
        shapecode_0_thickOutline=0
        shapecode_0_textured=0
        shapecode_0_num_inst=1
        shapecode_0_x=0.500
        shapecode_0_y=0.850
        shapecode_0_rad=0.250
        shapecode_0_ang=0.000
        shapecode_0_r=0.000
        shapecode_0_g=1.000
        shapecode_0_b=0.000
        shapecode_0_a=1.000
        shapecode_0_r2=0.000
        shapecode_0_g2=1.000
        shapecode_0_b2=0.000
        shapecode_0_a2=1.000
        shapecode_0_border_a=0.000
        """

        let presetURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-orient-\(UUID().uuidString).milk")
        try syntheticPreset.write(to: presetURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: presetURL) }

        engine.loadPreset(at: presetURL.path, smoothTransition: false)
        for _ in 0..<5 {
            try engine.render(intoSlot: 0)
        }
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)
        guard let lease = pool.acquireLatestTexture() else {
            Issue.record("Failed to acquire IOSurface texture")
            return
        }
        defer { lease.release() }

        let w = 256
        let h = 256
        guard let bgraBuf = pool.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let uyvyBuf = pool.device.makeBuffer(length: w * h * 2, options: .storageModeShared),
              let cb = queue.makeCommandBuffer() else {
            Issue.record("Failed to allocate conversion buffers")
            return
        }

        #expect(converter.encodeBGRA(commandBuffer: cb, source: lease.texture, destination: bgraBuf, outWidth: w, outHeight: h, flipY: true, hudState: nil))
        #expect(converter.encodeUYVY(commandBuffer: cb, source: lease.texture, destination: uyvyBuf, outWidth: w, outHeight: h, flipY: true, hudState: nil))
        cb.commit()
        cb.waitUntilCompleted()

        let bgraPtr = bgraBuf.contents().assumingMemoryBound(to: UInt8.self)
        var topGreenBGRA = 0
        var bottomGreenBGRA = 0
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let g = Int(bgraPtr[idx + 1])
                let r = Int(bgraPtr[idx + 2])
                let b = Int(bgraPtr[idx + 0])
                if g > 120 && g > r + 40 && g > b + 40 {
                    if y < h / 2 {
                        topGreenBGRA += 1
                    } else {
                        bottomGreenBGRA += 1
                    }
                }
            }
        }
        #expect(topGreenBGRA > 200, "Expected green shape in top half of BGRA output (top=\(topGreenBGRA), bottom=\(bottomGreenBGRA))")
        #expect(topGreenBGRA > bottomGreenBGRA * 4, "Expected green shape predominantly in top half (top=\(topGreenBGRA), bottom=\(bottomGreenBGRA))")

        // Verify UYVY output agrees: luma > 100 and chroma U < 90 & V < 90 indicate green.
        let uyvyPtr = uyvyBuf.contents().assumingMemoryBound(to: UInt8.self)
        var topGreenUYVY = 0
        var bottomGreenUYVY = 0
        for y in 0..<h {
            for pxPair in 0..<(w / 2) {
                let idx = (y * (w / 2) + pxPair) * 4
                let u = Int(uyvyPtr[idx + 0])
                let y0 = Int(uyvyPtr[idx + 1])
                let v = Int(uyvyPtr[idx + 2])
                if y0 > 80 && u < 100 && v < 100 {
                    if y < h / 2 {
                        topGreenUYVY += 1
                    } else {
                        bottomGreenUYVY += 1
                    }
                }
            }
        }
        #expect(topGreenUYVY > 100, "Expected green shape in top half of UYVY output (top=\(topGreenUYVY), bottom=\(bottomGreenUYVY))")
        #expect(topGreenUYVY > bottomGreenUYVY * 4, "Expected green shape predominantly in top half of UYVY output (top=\(topGreenUYVY), bottom=\(bottomGreenUYVY))")
    }

    @Test func hudBurnInUsesPremultipliedBlendingWithoutDarkFringing() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            Issue.record("No Metal device available")
            return
        }
        let converter = try MetalUYVYConverter(device: device)

        let w = 640
        let h = 360
        let whitePixels = Self.solidPixels(width: w, height: h, r: 255, g: 255, b: 255)
        guard let srcTex = Self.makeBGRA8Texture(device: device, width: w, height: h, pixels: whitePixels),
              let dstBuf = device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let cb = queue.makeCommandBuffer() else {
            Issue.record("Failed to allocate HUD test buffers")
            return
        }

        let hud = NDIHUDBurnInState(
            title: "Neon Test Preset",
            author: "AcidScope",
            audioSourceName: "Line In",
            playlistName: "Late Night",
            scanlinesEnabled: true,
            isLocked: true,
            isMuted: false,
            isVisible: true
        )
        #expect(converter.encodeBGRA(
            commandBuffer: cb,
            source: srcTex,
            destination: dstBuf,
            outWidth: w,
            outHeight: h,
            flipY: true,
            scalingMode: .aspectFill,
            hudState: hud
        ))
        cb.commit()
        cb.waitUntilCompleted()

        let ptr = dstBuf.contents().assumingMemoryBound(to: UInt8.self)

        // Pixels outside the compact bottom-left HUD strip (e.g. top-right) must remain pure white.
        let topRightIdx = (20 * w + (w - 20)) * 4
        #expect(ptr[topRightIdx + 0] == 255 && ptr[topRightIdx + 1] == 255 && ptr[topRightIdx + 2] == 255)

        // Inspect bottom-left quadrant containing the HUD strip:
        // Expect darkened translucent panel pixels AND bright crisp cyan/green title/border pixels
        // (proving premultiplied over avoids dark-fringing double-premultiplication).
        var sawDarkenedPanel = false
        var sawBrightAccent = false
        for y in (h - 100)..<h {
            for x in 0..<(w / 2 + 80) {
                let idx = (y * w + x) * 4
                let b = Int(ptr[idx + 0])
                let g = Int(ptr[idx + 1])
                let r = Int(ptr[idx + 2])
                if r < 100 && g < 100 && b < 100 {
                    sawDarkenedPanel = true
                }
                if g > 200 && b > 140 && r < 100 {
                    sawBrightAccent = true
                }
            }
        }
        #expect(sawDarkenedPanel, "Expected translucent dark HUD panel over white source")
        #expect(sawBrightAccent, "Expected crisp bright cyan/green HUD title/border without dark fringing")
    }

    @Test func aspectFitLetterboxesUltrawideInto16x9NDI() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            Issue.record("No Metal device available")
            return
        }
        let converter = try MetalUYVYConverter(device: device)

        // 4:1 ultrawide solid red source mapped into 16:9 destination.
        let srcW = 256
        let srcH = 64
        let dstW = 256
        let dstH = 144
        let redPixels = Self.solidPixels(width: srcW, height: srcH, r: 255, g: 0, b: 0)
        guard let srcTex = Self.makeBGRA8Texture(device: device, width: srcW, height: srcH, pixels: redPixels),
              let fitBuf = device.makeBuffer(length: dstW * dstH * 4, options: .storageModeShared),
              let fillBuf = device.makeBuffer(length: dstW * dstH * 4, options: .storageModeShared),
              let cb = queue.makeCommandBuffer() else {
            Issue.record("Failed to allocate scaling test buffers")
            return
        }

        #expect(converter.encodeBGRA(
            commandBuffer: cb,
            source: srcTex,
            destination: fitBuf,
            outWidth: dstW,
            outHeight: dstH,
            flipY: true,
            scalingMode: .aspectFit,
            hudState: nil
        ))
        #expect(converter.encodeBGRA(
            commandBuffer: cb,
            source: srcTex,
            destination: fillBuf,
            outWidth: dstW,
            outHeight: dstH,
            flipY: true,
            scalingMode: .aspectFill,
            hudState: nil
        ))
        cb.commit()
        cb.waitUntilCompleted()

        let fitPtr = fitBuf.contents().assumingMemoryBound(to: UInt8.self)
        let topIdx = (5 * dstW + dstW / 2) * 4
        let midIdx = ((dstH / 2) * dstW + dstW / 2) * 4
        let botIdx = ((dstH - 6) * dstW + dstW / 2) * 4

        // Aspect fit produces black letterbox bars at top/bottom and red in the middle.
        #expect(fitPtr[topIdx + 0] == 0 && fitPtr[topIdx + 1] == 0 && fitPtr[topIdx + 2] == 0)
        #expect(fitPtr[botIdx + 0] == 0 && fitPtr[botIdx + 1] == 0 && fitPtr[botIdx + 2] == 0)
        #expect(fitPtr[midIdx + 2] > 240 && fitPtr[midIdx + 1] < 10 && fitPtr[midIdx + 0] < 10)

        // Aspect fill crops horizontally and fills top/bottom rows with red.
        let fillPtr = fillBuf.contents().assumingMemoryBound(to: UInt8.self)
        #expect(fillPtr[topIdx + 2] > 240 && fillPtr[topIdx + 0] < 10)
        #expect(fillPtr[botIdx + 2] > 240 && fillPtr[botIdx + 0] < 10)
    }
}
