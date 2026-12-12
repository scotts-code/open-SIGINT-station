// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(MetalKit) && canImport(SwiftUI)
import MetalKit
import SIGINTDisplay

/// Draws the spectrum (top) and waterfall (bottom) with Metal (F-03, N-02).
///
/// The waterfall's rows live in a float texture used as a ring: each new
/// spectrum line is reduced to one value per screen column
/// (`WaterfallHistory.decimate`, which keeps peaks) and written into one
/// texture row, so a frame uploads a few kilobytes however large the FFT.
/// The fragment shader maps dB to color through a lookup texture, so
/// changing the color map or the dB range costs nothing. Zooming or
/// resizing rebuilds the texture from the full-resolution history.
final class WaterfallRenderer: NSObject, MTKViewDelegate {
    /// Share of the height given to the spectrum; the overlay uses the same.
    /// Default share of the height for the spectrum plot; the user can drag
    /// the divider (`StationController.spectrumFraction`).
    static let spectrumFraction: CGFloat = 0.3

    private let controller: StationController
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let waterfallPipeline: MTLRenderPipelineState
    private let tracePipeline: MTLRenderPipelineState

    private var rowTexture: MTLTexture?
    /// The dB scale each texture row was drawn with (floor, ceiling), so in
    /// auto range a line keeps its colors as the scale moves on.
    private var rowScales: MTLBuffer?
    private var lutTexture: MTLTexture?
    private var lutMap: ColorMap?
    private var columns = 0
    private var pendingColumns: Int?
    private var pendingSince = Date()
    /// Texture row that holds the newest line.
    private var newestRow = 0
    private var filledRows = 0
    private var uploadedCount = 0
    private var uploadedViewport: FrequencyViewport?
    private var uploadedGeneration = -1
    /// What the texture was last built from while scrolled back (nil: live).
    private var uploadedPaused: PausedKey?

    private struct PausedKey: Equatable {
        var anchor: Int
        var viewport: FrequencyViewport
        var columns: Int
        var rows: Int
    }

    init?(view: MTKView, controller: StationController) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else { return nil }
        self.device = device
        self.queue = queue
        self.controller = controller
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            waterfallPipeline = try Self.pipeline(device: device, library: library, vertex: "quad_vertex",
                                                  fragment: "waterfall_fragment", format: view.colorPixelFormat)
            tracePipeline = try Self.pipeline(device: device, library: library, vertex: "trace_vertex",
                                              fragment: "trace_fragment", format: view.colorPixelFormat)
        } catch {
            return nil
        }
        super.init()
        view.device = device
    }

    private static func pipeline(device: MTLDevice, library: MTLLibrary, vertex: String, fragment: String,
                                 format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // MTKView calls this on the main thread.
        let snapshot = MainActor.assumeIsolated { Snapshot(controller) }
        let size = view.drawableSize
        guard size.width > 1, size.height > 1 else { return }
        updateTextures(snapshot, width: Int(size.width))

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }

        let spectrumHeight = Double(size.height) * snapshot.spectrumFraction
        drawWaterfall(encoder, snapshot, viewport: MTLViewport(originX: 0, originY: spectrumHeight, width: Double(size.width),
                                                                height: Double(size.height) - spectrumHeight, znear: 0, zfar: 1))
        let traceViewport = MTLViewport(originX: 0, originY: 0, width: Double(size.width), height: spectrumHeight, znear: 0, zfar: 1)
        if snapshot.showPeakHold {
            drawTrace(encoder, levels: snapshot.peakHold, snapshot, viewport: traceViewport, color: SIMD4<Float>(1, 0.55, 0.2, 0.9))
        }
        drawTrace(encoder, levels: snapshot.spectrum, snapshot, viewport: traceViewport, color: SIMD4<Float>(0.35, 0.85, 1, 1))
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    // MARK: Textures

    private func updateTextures(_ snapshot: Snapshot, width: Int) {
        if lutMap != snapshot.colorMap || lutTexture == nil {
            lutTexture = makeLUT(snapshot.colorMap)
            lutMap = snapshot.colorMap
        }
        // Columns come in powers of two, so resizing the window rebuilds the
        // texture from the history only when the width crosses one, not on
        // every frame of a live resize. The shader stretches to fit.
        var wantedColumns = 512
        while wantedColumns < width && wantedColumns < 4_096 { wantedColumns *= 2 }
        // While the window is being resized, keep stretching the old texture;
        // rebuild once the width has settled for a moment.
        if rowTexture != nil && wantedColumns != columns {
            let now = Date()
            if pendingColumns != wantedColumns {
                pendingColumns = wantedColumns
                pendingSince = now
            }
            if now.timeIntervalSince(pendingSince) < 0.3 { wantedColumns = columns }
        } else {
            pendingColumns = nil
        }
        let rows = snapshot.history.capacity
        if let anchor = snapshot.anchor {
            updatePausedTexture(snapshot, anchor: anchor, columns: wantedColumns, rows: rows)
            return
        }
        let wasPaused = uploadedPaused != nil
        uploadedPaused = nil
        let rebuild = rowTexture == nil || columns != wantedColumns || rowTexture?.height != rows
            || uploadedViewport != snapshot.viewport || uploadedGeneration != snapshot.generation
            || snapshot.history.appendedCount - uploadedCount > rows || wasPaused
        if rebuild {
            columns = wantedColumns
            rowTexture = makeRowTexture(columns: columns, rows: rows)
            rowScales = device.makeBuffer(length: rows * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)
            filledRows = 0
            newestRow = rows - 1
            if let newest = snapshot.displayHistory.newestNumber {
                // From the long history, each line placed by its own absolute
                // frequencies: after a retune or zoom the overlapping part of
                // older lines stays, the rest is blank.
                let empty = [Float](repeating: -300, count: columns)
                for age in stride(from: rows - 1, through: 0, by: -1) {
                    if let line = snapshot.displayHistory.line(number: newest - age) {
                        let values = DisplayHistory.resample(line, visible: snapshot.viewport.visible, columns: columns)
                        write(values, floorDB: line.floorDB, ceilingDB: line.ceilingDB)
                    } else if age < snapshot.displayHistory.count {
                        write(empty, floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB)
                    }
                }
            } else {
                // Oldest first, so the newest ends up in `newestRow`.
                let count = snapshot.history.count
                for age in stride(from: count - 1, through: 0, by: -1) {
                    if let row = snapshot.history.row(age: age) { upload(row, snapshot) }
                }
            }
        } else {
            let fresh = snapshot.history.appendedCount - uploadedCount
            for age in stride(from: fresh - 1, through: 0, by: -1) {
                if let row = snapshot.history.row(age: age) { upload(row, snapshot) }
            }
        }
        uploadedCount = snapshot.history.appendedCount
        uploadedViewport = snapshot.viewport
        uploadedGeneration = snapshot.generation
    }

    /// Scrolled back: draws the stored display lines ending at `anchor`
    /// (at the top), rebuilt only when the anchor, zoom or size changes.
    private func updatePausedTexture(_ snapshot: Snapshot, anchor: Int, columns wanted: Int, rows: Int) {
        let key = PausedKey(anchor: anchor, viewport: snapshot.viewport, columns: wanted, rows: rows)
        guard key != uploadedPaused else { return }
        uploadedPaused = key
        if rowTexture == nil || columns != wanted || rowTexture?.height != rows {
            columns = wanted
            rowTexture = makeRowTexture(columns: columns, rows: rows)
            rowScales = device.makeBuffer(length: rows * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)
        }
        filledRows = 0
        newestRow = rows - 1
        let empty = [Float](repeating: -300, count: columns)
        for age in stride(from: rows - 1, through: 0, by: -1) {
            if let line = snapshot.displayHistory.line(number: anchor - age) {
                let values = DisplayHistory.resample(line, visible: snapshot.viewport.visible, columns: columns)
                write(values, floorDB: line.floorDB, ceilingDB: line.ceilingDB)
            } else {
                write(empty, floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB)
            }
        }
        // Force a full live rebuild when the view goes back to live.
        uploadedViewport = nil
    }

    private func upload(_ row: WaterfallRow, _ snapshot: Snapshot) {
        let bins = snapshot.viewport.binRange(fftSize: row.powerDB.count)
        let values = WaterfallHistory.decimate(row.powerDB, binRange: bins, columns: columns)
        write(values, floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB)
    }

    /// Writes one line into the next texture row.
    private func write(_ values: [Float], floorDB: Float, ceilingDB: Float) {
        guard let texture = rowTexture else { return }
        newestRow = (newestRow + 1) % texture.height
        filledRows = min(filledRows + 1, texture.height)
        if let rowScales {
            let scales = rowScales.contents().bindMemory(to: SIMD2<Float>.self, capacity: texture.height)
            scales[newestRow] = SIMD2<Float>(floorDB, ceilingDB)
        }
        values.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, newestRow, columns, 1), mipmapLevel: 0,
                            withBytes: base, bytesPerRow: columns * MemoryLayout<Float>.stride)
        }
    }

    private func makeRowTexture(columns: Int, rows: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: columns, height: rows, mipmapped: false)
        descriptor.usage = [.shaderRead]
        #if os(macOS)
        descriptor.storageMode = .managed
        #else
        descriptor.storageMode = .shared
        #endif
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        // Start below any floor so unused rows draw as the floor color.
        let empty = [Float](repeating: -300, count: columns)
        empty.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for row in 0 ..< rows {
                texture.replace(region: MTLRegionMake2D(0, row, columns, 1), mipmapLevel: 0, withBytes: base,
                                bytesPerRow: columns * MemoryLayout<Float>.stride)
            }
        }
        return texture
    }

    private func makeLUT(_ map: ColorMap) -> MTLTexture? {
        let size = 256
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let table = map.rgbaTable(size: size)
        table.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, size, 1), mipmapLevel: 0, withBytes: base, bytesPerRow: 4 * size)
        }
        return texture
    }

    // MARK: Drawing

    /// Matches `WaterfallUniforms` in the shader.
    private struct WaterfallUniforms {
        var floorDB: Float
        var ceilingDB: Float
        var newestRow: Float
        var rows: Float
        var filledRows: Float
        /// 1: use each row's own scale (auto range); 0: the current scale.
        var perRowScale: Float
    }

    /// Matches `TraceUniforms` in the shader.
    private struct TraceUniforms {
        var floorDB: Float
        var ceilingDB: Float
        var count: Float
        var padding: Float = 0
        var color: SIMD4<Float>
    }

    private func drawWaterfall(_ encoder: MTLRenderCommandEncoder, _ snapshot: Snapshot, viewport: MTLViewport) {
        guard let rowTexture, let lutTexture, let rowScales else { return }
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(waterfallPipeline)
        var uniforms = WaterfallUniforms(floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB,
                                         newestRow: Float(newestRow), rows: Float(rowTexture.height), filledRows: Float(filledRows),
                                         perRowScale: snapshot.autoScale ? 1 : 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaterfallUniforms>.stride, index: 0)
        encoder.setFragmentTexture(rowTexture, index: 0)
        encoder.setFragmentTexture(lutTexture, index: 1)
        encoder.setFragmentBuffer(rowScales, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func drawTrace(_ encoder: MTLRenderCommandEncoder, levels: [Float], _ snapshot: Snapshot, viewport: MTLViewport,
                           color: SIMD4<Float>) {
        guard levels.count > 1 else { return }
        let bins = snapshot.viewport.binRange(fftSize: levels.count)
        let points = WaterfallHistory.decimate(levels, binRange: bins, columns: min(columns, 4_096))
        guard points.count > 1,
              let buffer = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<Float>.stride)
        else { return }
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(tracePipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        var uniforms = TraceUniforms(floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB,
                                     count: Float(points.count), color: color)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<TraceUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<TraceUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .lineStrip, vertexStart: 0, vertexCount: points.count)
    }

    /// What one frame needs from the controller, read on the main actor.
    private struct Snapshot: Sendable {
        var history: WaterfallHistory
        var spectrum: [Float]
        var peakHold: [Float]
        var showPeakHold: Bool
        var viewport: FrequencyViewport
        var scale: DisplayScale
        var colorMap: ColorMap
        var generation: Int
        var autoScale: Bool
        var spectrumFraction: Double
        var displayHistory: DisplayHistory
        var anchor: Int?

        @MainActor
        init(_ controller: StationController) {
            history = controller.history
            spectrum = controller.spectrum
            peakHold = controller.peakHold.levels
            showPeakHold = controller.waterfall.showPeakHold
            viewport = controller.viewport
            scale = controller.waterfall.scale
            colorMap = controller.waterfall.colorMap
            generation = controller.displayGeneration
            autoScale = controller.waterfall.autoScale
            spectrumFraction = controller.spectrumFraction
            displayHistory = controller.displayHistory
            anchor = controller.historyAnchor
        }
    }

    // MARK: Shaders

    /// Compiled at run time so the package needs no Metal build step.
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct QuadOut {
        float4 position [[position]];
        float2 uv;
    };

    // A full-viewport quad; uv.y is 0 at the top.
    vertex QuadOut quad_vertex(uint vid [[vertex_id]]) {
        const float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        QuadOut out;
        out.position = float4(corners[vid], 0, 1);
        out.uv = float2((corners[vid].x + 1) * 0.5, (1 - corners[vid].y) * 0.5);
        return out;
    }

    struct WaterfallUniforms {
        float floorDB;
        float ceilingDB;
        float newestRow;
        float rows;
        float filledRows;
        float perRowScale;
    };

    // Newest line at the top; older lines below, read round the ring.
    fragment float4 waterfall_fragment(QuadOut in [[stage_in]],
                                       texture2d<float, access::read> rows [[texture(0)]],
                                       texture2d<float> lut [[texture(1)]],
                                       constant WaterfallUniforms &u [[buffer(0)]],
                                       const device float2 *rowScales [[buffer(1)]]) {
        float age = floor(in.uv.y * u.rows);
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        if (age >= u.filledRows) {
            return lut.sample(nearest, float2(0, 0.5));
        }
        uint row = uint(fmod(u.newestRow - age + u.rows, u.rows));
        uint width = rows.get_width();
        uint column = min(uint(in.uv.x * float(width)), width - 1);
        float db = rows.read(uint2(column, row)).r;
        float2 scale = u.perRowScale > 0.5 ? rowScales[row] : float2(u.floorDB, u.ceilingDB);
        float level = clamp((db - scale.x) / max(scale.y - scale.x, 1.0), 0.0, 1.0);
        constexpr sampler linear(filter::linear, address::clamp_to_edge);
        return lut.sample(linear, float2(level, 0.5));
    }

    struct TraceUniforms {
        float floorDB;
        float ceilingDB;
        float count;
        float padding;
        float4 color;
    };

    vertex float4 trace_vertex(uint vid [[vertex_id]],
                               const device float *levels [[buffer(0)]],
                               constant TraceUniforms &u [[buffer(1)]]) {
        float x = float(vid) / max(u.count - 1, 1.0) * 2 - 1;
        float level = clamp((levels[vid] - u.floorDB) / max(u.ceilingDB - u.floorDB, 1.0), 0.0, 1.0);
        return float4(x, level * 2 - 1, 0, 1);
    }

    fragment float4 trace_fragment(constant TraceUniforms &u [[buffer(0)]]) {
        return u.color;
    }
    """
}
#endif
