// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import MetalKit
import QuartzCore
import SIGINTDisplay

/// Draws the spectrum (top) and waterfall (bottom) with Metal (F-03, N-02).
///
/// The waterfall's rows live in a float texture used as a ring: each new
/// spectrum line is reduced to one value per screen column
/// (`WaterfallHistory.decimate`, which keeps peaks) and written into one
/// texture row, so a frame uploads a few kilobytes however large the FFT.
/// The graphics chip copies new rows in itself (`WaterfallRowStage`), after
/// the frames before have been drawn, so no frame waits for the last one.
/// The fragment shader maps dB to color through a lookup texture, so
/// changing the color map or the dB range costs nothing.
///
/// Texture rows are indexed by line number (`WaterfallSlots`), for the live
/// view and the scrolled-back history alike, so scrolling writes only the
/// lines that came into view. Zooming, panning or retuning redraws the rows
/// from the display history newest first, within a time budget per frame,
/// so the main thread never stalls on it.
///
/// With the time zoom squeezing several lines into a row (`TimeScale`), the
/// rows are indexed by row number instead, and `LineGroups` combines each
/// row's lines. Stretched lines keep one texture row each and the shader
/// shows fewer rows.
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
    /// Per texture row: the dB scale it was drawn with (floor, ceiling), so
    /// in auto range a line keeps its colors as the scale moves on, and
    /// whether the shader may show it (1) or must draw background (0).
    /// Each frame gets its own copy.
    private var rowInfo: [SIMD4<Float>] = []
    /// Rows written since the last frame.
    private var staged = WaterfallRowStage(columns: 0)
    private var lutTexture: MTLTexture?
    private var lutColors: WaterfallColors?
    private var columns = 0
    private var pendingColumns: Int?
    private var pendingSince = Date()
    /// Which line each texture row holds.
    private var slots = WaterfallSlots(rows: 1)
    /// Texture row of the line at the top of the view.
    private var topRow = 0
    private var uploadedViewport: FrequencyViewport?
    private var uploadedGeneration = -1
    private var uploadedAutoScale: Bool?
    /// Newest line written since the texture was made: newer lines are
    /// fresh live lines, drawn from the full-resolution rows.
    private var newestWritten = Int.min
    private var timeScale = TimeScale()
    private var groups = LineGroups(linesPerSecond: 30)
    /// Newest line when the rows were last checked.
    private var newestSeen = Int.min
    /// Column edges for the stored lines' spans, for the current view.
    private var columnMaps: [ColumnMap] = []
    private var scratch: [Float] = []
    private var fineScratch: [Float] = []
    /// Frames handed to the GPU and not finished yet.
    private var inFlight: [MTLCommandBuffer] = []
    /// Most frames in flight. On an M4 Pro a frame was finished only some
    /// 40 ms after it was handed over, so waiting for each held the
    /// waterfall to about 20 frames a second. The view has three pictures
    /// to draw into: with two in flight one is left for the screen.
    private static let mostInFlight = 2
    /// A new line was written that no frame has shown yet.
    private var newLineWaiting = false
    private var historyRevision = 0
    /// The last frame ran out of time before every row was redrawn.
    private var rowsWaiting = false
    /// Time allowed per frame for redrawing rows, so a zoom or a jump
    /// through the history never holds up the main thread.
    private static let rowBudget: Duration = .milliseconds(6)
    /// Whether anything the picture is made from has changed.
    private let gate = RedrawGate()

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

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }

    /// Draws the next frame even if nothing has changed.
    func redraw() { gate.markChanged() }

    func draw(in view: MTKView) {
        // MTKView calls this on the main thread, 60 times a second. Most
        // frames would show what is on the screen already: leave it there.
        let wanted = gate.tick()
        if inFlight.contains(where: { $0.status == .error }) {
            // Its rows may never have been copied: write them all again.
            slots.markAllStale()
        }
        inFlight.removeAll { $0.status == .completed || $0.status == .error }
        // Too many frames unfinished: try again at the next tick, not hold
        // up the main thread for it.
        let held = wanted && inFlight.count >= Self.mostInFlight
        MainActor.assumeIsolated {
            controller.displayProbe.tick(held: held)
            controller.waterfallRedraw.tick(changed: wanted && !held)
        }
        guard wanted, !held else { return }
        let size = view.drawableSize
        guard size.width > 1, size.height > 1 else { return }
        let snapshot = MainActor.assumeIsolated { gate.reading { Snapshot(controller) } }
        let before = newestWritten
        updateTextures(snapshot, width: Int(size.width))
        if newestWritten != before && newestWritten != .min { newLineWaiting = true }

        let asked = CACurrentMediaTime()
        let target = view.currentRenderPassDescriptor.flatMap { pass in view.currentDrawable.map { (pass: pass, drawable: $0) } }
        let drawableWait = CACurrentMediaTime() - asked
        // Rows not taken by a frame stay staged for the next.
        guard let target, let buffer = queue.makeCommandBuffer(), copyStagedRows(buffer),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: target.pass)
        else {
            MainActor.assumeIsolated { controller.displayProbe.noPicture() }
            gate.markChanged()
            return
        }

        let spectrumHeight = Double(size.height) * snapshot.spectrumFraction
        // The band plan bars, sized in points, lie between the two.
        let pixelsPerPoint = Double(size.height) / max(Double(view.bounds.height), 1)
        let waterfallTop = min(spectrumHeight + snapshot.barsHeight * pixelsPerPoint, Double(size.height) - 1)
        drawWaterfall(encoder, snapshot, viewport: MTLViewport(originX: 0, originY: waterfallTop, width: Double(size.width),
                                                                height: Double(size.height) - waterfallTop, znear: 0, zfar: 1))
        let traceViewport = MTLViewport(originX: 0, originY: 0, width: Double(size.width), height: spectrumHeight, znear: 0, zfar: 1)
        if snapshot.showPeakHold {
            drawTrace(encoder, levels: snapshot.peakHold, detail: snapshot.detailPeakHold, snapshot, viewport: traceViewport, color: SIMD4<Float>(1, 0.55, 0.2, 0.9))
        }
        drawTrace(encoder, levels: snapshot.spectrum, detail: snapshot.spectrumDetail, snapshot, viewport: traceViewport, color: SIMD4<Float>(0.35, 0.85, 1, 1))
        encoder.endEncoding()
        buffer.present(target.drawable)
        let showsNewLine = newLineWaiting
        let times = MainActor.assumeIsolated {
            controller.displayProbe.frame(showsNewLine: showsNewLine, drawableWait: drawableWait)
            return controller.displayProbe.times
        }
        let committed = CACurrentMediaTime()
        // Runs on a thread of Metal's own.
        buffer.addCompletedHandler { @Sendable done in
            times.finished(after: CACurrentMediaTime() - committed, drawing: done.gpuEndTime - done.gpuStartTime)
        }
        buffer.commit()
        inFlight.append(buffer)
        staged.removeAll()
        newLineWaiting = false
        // Rows left for the next frame, or a new width still settling.
        if rowsWaiting || pendingColumns != nil { gate.markChanged() }
    }

    // MARK: Textures

    /// Has the GPU copy the staged rows into the texture before it draws
    /// this frame. It finishes the frames before first, so none of them sees
    /// a row change under it. False if that could not be set up.
    private func copyStagedRows(_ buffer: MTLCommandBuffer) -> Bool {
        guard let rowTexture, !staged.isEmpty else { return true }
        let rowBytes = staged.columns * MemoryLayout<Float>.stride
        guard let source = device.makeBuffer(bytes: staged.values, length: staged.rows.count * rowBytes, options: .storageModeShared),
              let encoder = buffer.makeBlitCommandEncoder()
        else { return false }
        let size = MTLSize(width: staged.columns, height: 1, depth: 1)
        for (place, row) in staged.rows.enumerated() {
            encoder.copy(from: source, sourceOffset: place * rowBytes, sourceBytesPerRow: rowBytes, sourceBytesPerImage: rowBytes,
                         sourceSize: size, to: rowTexture, destinationSlice: 0, destinationLevel: 0,
                         destinationOrigin: MTLOrigin(x: 0, y: row, z: 0))
        }
        encoder.endEncoding()
        return true
    }

    private func updateTextures(_ snapshot: Snapshot, width: Int) {
        rowsWaiting = false
        if lutColors != snapshot.colors || lutTexture == nil {
            lutTexture = makeLUT(snapshot.colors)
            lutColors = snapshot.colors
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
        if rowTexture == nil || columns != wantedColumns || rowTexture?.height != rows {
            columns = wantedColumns
            rowTexture = makeRowTexture(columns: columns, rows: rows)
            rowInfo = [SIMD4<Float>](repeating: .zero, count: rows)
            staged = WaterfallRowStage(columns: columns)
            slots = WaterfallSlots(rows: rows)
            newestWritten = .min
            columnMaps = []
        }
        if timeScale != snapshot.timeScale {
            // The rows hold other lines now.
            timeScale = snapshot.timeScale
            slots.invalidate()
            groups = LineGroups(linesPerSecond: snapshot.linesPerSecond)
            newestWritten = .min
        }
        if uploadedViewport != snapshot.viewport || uploadedGeneration != snapshot.generation
            || uploadedAutoScale != snapshot.autoScale {
            // Same lines, new placement: redraw them, showing the old rows meanwhile.
            slots.markAllStale()
            columnMaps = []
            uploadedViewport = snapshot.viewport
            uploadedGeneration = snapshot.generation
            uploadedAutoScale = snapshot.autoScale
        }
        if historyRevision != snapshot.historyRevision {
            // Other lines under the same numbers (a recording being moved).
            historyRevision = snapshot.historyRevision
            slots.markAllStale()
            groups = LineGroups(linesPerSecond: snapshot.linesPerSecond)
            newestWritten = .min
        }
        guard let newest = snapshot.displayHistory.newestNumber else {
            updateShown(top: nil)
            return
        }
        let squeezed = timeScale.step > 0
        if squeezed {
            groups.update(linesPerSecond: snapshot.linesPerSecond)
            // Numbers that went back are another history: nothing held fits.
            if newest < newestSeen {
                groups = LineGroups(linesPerSecond: snapshot.linesPerSecond)
                slots.invalidate()
            }
            // The rows that got lines since the last frame.
            if newestSeen != .min, newest > newestSeen {
                let last = timeScale.row(ofLine: newest)
                for row in max(timeScale.row(ofLine: newestSeen + 1), last - slots.rows + 1) ... last { slots.markStale(row) }
            }
        }
        newestSeen = newest
        let top = squeezed ? timeScale.row(ofLine: snapshot.anchor ?? newest) : snapshot.anchor ?? newest
        let deadline = ContinuousClock.now + Self.rowBudget
        for (index, number) in slots.work(top: top, count: timeScale.shownRows(of: rows)).enumerated() {
            // A squeezed row can take a good part of the budget by itself.
            if squeezed ? index >= 1 : index >= 32 && index % 16 == 0, ContinuousClock.now > deadline { break }
            if squeezed {
                writeRow(number, newest: newest, snapshot)
            } else {
                writeLine(number, newest: newest, snapshot)
            }
        }
        if squeezed, groups.heldRuns > 2 * timeScale.linesOnScreen(rows: rows) / groups.linesPerRun + 64 {
            groups.dropRuns(before: timeScale.lines(inRow: top - rows).lowerBound)
        }
        topRow = slots.row(ofLine: top)
        // At worst one frame too many.
        rowsWaiting = ContinuousClock.now > deadline
        updateShown(top: top)
    }

    /// Draws line `number` into its texture row.
    private func writeLine(_ number: Int, newest: Int, _ snapshot: Snapshot) {
        let row = slots.row(ofLine: number)
        let age = newest - number
        defer {
            slots.markWritten(number)
            newestWritten = max(newestWritten, number)
        }
        // A new live line: from the full-resolution row, so zooming in on
        // what is arriving shows real detail. (The full-resolution rows and
        // the display history get each line together.)
        if number > newestWritten, age >= 0, age < snapshot.history.count, let full = snapshot.history.row(age: age) {
            let bins = snapshot.viewport.binRange(fftSize: full.powerDB.count)
            var values = WaterfallHistory.decimate(full.powerDB, binRange: bins, columns: columns)
            let scale = addDetail(snapshot.displayHistory.line(number: number), to: &values, lineScale: snapshot.lineScale, snapshot)
            write(values, row: row, floorDB: scale.floorDB, ceilingDB: scale.ceilingDB)
            return
        }
        // Anything else from the display history, each line placed by its
        // own frequencies: after a retune or zoom the overlapping part of
        // older lines stays, the rest is blank.
        if let stored = snapshot.displayHistory.line(number: number) {
            // The classic waterfall keeps each line where it was drawn.
            let line = stored.placed(followingTuning: snapshot.followTuning, currentCenter: snapshot.captureCenter)
            let map = columnMap(for: line, visible: snapshot.viewport.visible)
            map.resample(line, into: &scratch)
            let scale = addDetail(line, to: &scratch, lineScale: DisplayScale(floorDB: line.floorDB, ceilingDB: line.ceilingDB),
                                  snapshot)
            write(scratch, row: row, floorDB: scale.floorDB, ceilingDB: scale.ceilingDB)
            return
        }
        if scratch.count != columns { scratch = [Float](repeating: -300, count: columns) }
        for i in scratch.indices { scratch[i] = -300 }
        write(scratch, row: row, floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB)
    }

    /// Draws the lines of a squeezed row into its texture row. Parts from
    /// different tunings are laid over each other, the strongest on top.
    private func writeRow(_ number: Int, newest: Int, _ snapshot: Snapshot) {
        let row = slots.row(ofLine: number)
        let numbers = timeScale.lines(inRow: number)
        defer {
            slots.markWritten(number)
            newestWritten = max(newestWritten, min(numbers.upperBound, newest))
        }
        let history = snapshot.displayHistory
        let parts = groups.combined(numbers, newest: newest) { history.line(number: $0) }
        var values = [Float](repeating: -300, count: columns)
        var scale = snapshot.scale
        for (index, part) in parts.enumerated() {
            let line = part.placed(followingTuning: snapshot.followTuning, currentCenter: snapshot.captureCenter)
            columnMap(for: line, visible: snapshot.viewport.visible).resample(line, into: &scratch)
            if index == 0 {
                values = scratch
                scale = DisplayScale(floorDB: line.floorDB, ceilingDB: line.ceilingDB)
                // The fine part has levels of its own, so it only goes on a
                // row with nothing else in it.
                if parts.count == 1 { scale = addDetail(line, to: &values, lineScale: scale, snapshot) }
            } else {
                for i in 0 ..< columns { values[i] = max(values[i], scratch[i]) }
            }
        }
        write(values, row: row, floorDB: scale.floorDB, ceilingDB: scale.ceilingDB)
    }

    /// Lays the line's fine part, if it has one to show in this view, over
    /// its columns; returns the scale to color the row with.
    private func addDetail(_ line: HistoryLine?, to values: inout [Float], lineScale: DisplayScale,
                           _ snapshot: Snapshot) -> DisplayScale {
        guard let detail = line?.detail, detail.shows(in: snapshot.viewport.visible) else { return lineScale }
        let fine = HistoryLine(time: 0, sampleIndex: 0, samplesPerLine: 0,
                               centerFrequency: (detail.span.lowerBound + detail.span.upperBound) / 2,
                               sampleRate: detail.span.upperBound - detail.span.lowerBound, levels: detail.levels,
                               floorDB: detail.floorDB, ceilingDB: detail.ceilingDB)
        columnMap(for: fine, visible: snapshot.viewport.visible).resample(fine, into: &fineScratch)
        let scale = DisplayScale(floorDB: detail.floorDB, ceilingDB: detail.ceilingDB)
        HistoryDetail.overlay(fineScratch, on: &values, from: lineScale, to: scale, matchingScales: snapshot.autoScale)
        return scale
    }

    private func columnMap(for line: HistoryLine, visible: ClosedRange<Double>) -> ColumnMap {
        if let map = columnMaps.first(where: { $0.fits(line) && $0.visible == visible && $0.columns == columns }) { return map }
        let map = ColumnMap(span: line.span, stored: line.levels.count, visible: visible, columns: columns)
        // Lines between retunes share one; a tuning drag makes a few more.
        if columnMaps.count >= 8 { columnMaps.removeFirst() }
        columnMaps.append(map)
        return map
    }

    /// Tells the shader which rows hold the lines the view wants.
    private func updateShown(top: Int?) {
        guard rowInfo.count == slots.rows else { return }
        let shown = top.map { slots.shown(top: $0) } ?? [Bool](repeating: false, count: slots.rows)
        for row in 0 ..< slots.rows { rowInfo[row].z = shown[row] ? 1 : 0 }
    }

    /// Puts one line in line for its texture row.
    private func write(_ values: [Float], row: Int, floorDB: Float, ceilingDB: Float) {
        guard rowInfo.indices.contains(row), values.count >= columns else { return }
        rowInfo[row] = SIMD4<Float>(floorDB, ceilingDB, rowInfo[row].z, 0)
        staged.put(values, row: row)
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

    private func makeLUT(_ colors: WaterfallColors) -> MTLTexture? {
        let table = colors.rgbaTable()
        let size = table.count / 4
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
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
        /// Texture row of the line at the top of the view.
        var newestRow: Float
        var rows: Float
        /// 1: use each row's own scale (auto range); 0: the current scale.
        var perRowScale: Float
        /// Rows from the top of the view to its bottom: fewer than there are
        /// when lines are stretched.
        var shownRows: Float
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
        guard let rowTexture, let lutTexture, !rowInfo.isEmpty,
              let info = device.makeBuffer(bytes: rowInfo, length: rowInfo.count * MemoryLayout<SIMD4<Float>>.stride)
        else { return }
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(waterfallPipeline)
        var uniforms = WaterfallUniforms(floorDB: snapshot.scale.floorDB, ceilingDB: snapshot.scale.ceilingDB,
                                         newestRow: Float(topRow), rows: Float(rowTexture.height),
                                         perRowScale: snapshot.autoScale ? 1 : 0,
                                         shownRows: Float(timeScale.shownRows(of: rowTexture.height)))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaterfallUniforms>.stride, index: 0)
        encoder.setFragmentTexture(rowTexture, index: 0)
        encoder.setFragmentTexture(lutTexture, index: 1)
        encoder.setFragmentBuffer(info, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func drawTrace(_ encoder: MTLRenderCommandEncoder, levels: [Float], detail: WaterfallDetail?, _ snapshot: Snapshot,
                           viewport: MTLViewport, color: SIMD4<Float>) {
        guard levels.count > 1 else { return }
        let bins = snapshot.viewport.binRange(fftSize: levels.count)
        var points = WaterfallHistory.decimate(levels, binRange: bins, columns: min(columns, 4_096))
        if let detail { detail.overlay(on: &points, visible: snapshot.viewport.visible) }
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
    struct Snapshot: Sendable {
        /// Read so that each new line asks for a frame (`RedrawGate`).
        var linesShown: Int
        var history: WaterfallHistory
        var spectrum: [Float]
        var peakHold: [Float]
        var showPeakHold: Bool
        var viewport: FrequencyViewport
        var scale: DisplayScale
        /// The scale for a line's own levels, `scale` being the fine part's
        /// when there is one.
        var lineScale: DisplayScale
        var spectrumDetail: WaterfallDetail?
        var detailPeakHold: WaterfallDetail?
        var colors: WaterfallColors
        var generation: Int
        var autoScale: Bool
        var spectrumFraction: Double
        var barsHeight: Double
        var displayHistory: DisplayHistory
        var historyRevision: Int
        var anchor: Int?
        var timeScale: TimeScale
        var linesPerSecond: Double
        var followTuning: Bool
        var captureCenter: Double?

        @MainActor
        init(_ controller: StationController) {
            linesShown = controller.linesShown
            history = controller.history
            spectrum = controller.spectrum
            peakHold = controller.peakHold.levels
            showPeakHold = controller.waterfall.showPeakHold
            viewport = controller.viewport
            scale = controller.waterfall.scale
            lineScale = controller.coarseScale
            spectrumDetail = controller.spectrumDetail
            detailPeakHold = controller.spectrumDetail.map {
                WaterfallDetail(powerDB: controller.detailPeakHold.levels, span: $0.span)
            }
            colors = controller.waterfall.colors
            generation = controller.displayGeneration
            followTuning = controller.waterfall.historyFollowsTuning
            captureCenter = controller.captureCenter
            autoScale = controller.waterfall.autoScale
            spectrumFraction = controller.spectrumFraction
            barsHeight = controller.barGeometry(height: 0).barsHeight
            displayHistory = controller.displayHistory
            historyRevision = controller.historyRevision
            anchor = controller.historyAnchor
            timeScale = controller.timeScale
            linesPerSecond = controller.waterfall.rowsPerSecond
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
        float perRowScale;
        float shownRows;
    };

    // The top line of the view at the top; older lines below, read round the
    // ring. Rows not holding the line wanted there draw as background.
    fragment float4 waterfall_fragment(QuadOut in [[stage_in]],
                                       texture2d<float, access::read> rows [[texture(0)]],
                                       texture2d<float> lut [[texture(1)]],
                                       constant WaterfallUniforms &u [[buffer(0)]],
                                       const device float4 *rowInfo [[buffer(1)]]) {
        float age = min(floor(in.uv.y * u.shownRows), u.shownRows - 1);
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        uint row = uint(fmod(u.newestRow - age + u.rows, u.rows));
        float4 info = rowInfo[row];
        if (info.z < 0.5) {
            return lut.sample(nearest, float2(0, 0.5));
        }
        uint width = rows.get_width();
        uint column = min(uint(in.uv.x * float(width)), width - 1);
        float db = rows.read(uint2(column, row)).r;
        float2 scale = u.perRowScale > 0.5 ? info.xy : float2(u.floorDB, u.ceilingDB);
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
