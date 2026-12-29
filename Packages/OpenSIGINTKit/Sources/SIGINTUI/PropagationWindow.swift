// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTPropagation
import SwiftUI

/// The propagation timeline: space weather and the followed ionosonde on
/// one time axis with the station's own carrier log and background surveys,
/// so a change in band occupancy or noise can be lined up with its likely
/// cause. Hover to read every row at one time.
struct PropagationWindow: View {
    static let windowID = "propagation"
    let controller: StationController
    @State private var span: Span = .day
    @State private var cursor: Date?
    @State private var now = Date()

    enum Span: Double, CaseIterable, Identifiable {
        case sixHours = 21_600, day = 86_400, threeDays = 259_200, week = 604_800, month = 2_592_000
        var id: Double { rawValue }
        var name: String {
            switch self {
            case .sixHours: return "6 hours"
            case .day: return "24 hours"
            case .threeDays: return "3 days"
            case .week: return "7 days"
            case .month: return "30 days"
            }
        }
        /// Bin for the carrier-log counts.
        var bin: TimeInterval { rawValue <= 86_400 ? 900 : (rawValue <= 604_800 ? 3_600 : 21_600) }
    }

    var body: some View {
        let range = now.addingTimeInterval(-span.rawValue) ... now
        let data = TimelineData(controller: controller, range: range, bin: span.bin)
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { geometry in
                let axis = TimeAxis(range: range, width: geometry.size.width - TimelineRow.labelWidth)
                ScrollView {
                    VStack(spacing: 0) {
                        TimelineRow(title: "Kp", subtitle: "planetary K index", height: 70, axis: axis, cursor: cursor) { context, size in
                            data.drawKp(context, size: size, axis: axis)
                            data.drawHistoryStart(context, size: size, axis: axis, first: data.kpStart)
                        }
                        TimelineRow(title: "X-rays", subtitle: "GOES 0.1-0.8 nm, flares", height: 90, axis: axis, cursor: cursor) { context, size in
                            data.drawXrays(context, size: size, axis: axis)
                            data.drawHistoryStart(context, size: size, axis: axis, first: data.xrayStart)
                        }
                        TimelineRow(title: "Ionosonde", subtitle: data.stationLabel, height: 100, axis: axis, cursor: cursor) { context, size in
                            data.drawIonosonde(context, size: size, axis: axis, tuned: controller.captureCenter)
                            data.drawHistoryStart(context, size: size, axis: axis, first: data.ionosondeStart)
                        }
                        TimelineRow(title: "F10.7", subtitle: "solar flux, sfu", height: 50, axis: axis, cursor: cursor) { context, size in
                            data.drawFlux(context, size: size, axis: axis, cursor: cursor)
                        }
                        TimelineRow(title: "Carrier log", subtitle: "records per \(Int(span.bin / 60)) min", height: 70, axis: axis, cursor: cursor) { context, size in
                            data.drawCarriers(context, size: size, axis: axis)
                        }
                        TimelineRow(title: "Surveys", subtitle: "noise floor, dB", height: 60, axis: axis, cursor: cursor) { context, size in
                            data.drawSurveys(context, size: size, axis: axis)
                        }
                        TimeAxisView(axis: axis)
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): cursor = axis.time(x: point.x - TimelineRow.labelWidth)
                        case .ended: cursor = nil
                        }
                    }
                }
            }
            Divider()
            readout(data)
            Text(controller.propagation.attribution)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .bottom], 8)
        }
        // Moves the window along once a minute.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = Date()
            }
        }
    }

    private var header: some View {
        let propagation = controller.propagation
        return HStack {
            Picker("Span", selection: $span) {
                ForEach(Span.allCases) { span in Text(span.name).tag(span) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .help("How far back the timeline reaches. Data is kept for the days set in Propagation settings.")
            Spacer()
            if !propagation.settings.enabled {
                Text("Fetching is off").foregroundStyle(.orange)
            }
            Button("Refresh") { propagation.refreshNow() }
                .disabled(!propagation.settings.enabled || propagation.isRefreshing)
                .help("Fetch the latest values now")
        }
        .padding(8)
    }

    /// Everything at the cursor (or now), with the explanations.
    private func readout(_ data: TimelineData) -> some View {
        let time = cursor ?? now
        let notes = controller.propagation.notes(at: time, frequency: controller.captureCenter)
        let count = data.carrierCount(at: time)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(PropagationStyle.utcClock.string(from: time)).font(.headline).monospacedDigit()
                if cursor == nil { Text("(now; hover the timeline for another time)").foregroundStyle(.secondary) }
                Spacer()
                if let count { Text("\(count) carrier log records in this bin").foregroundStyle(.secondary) }
            }
            if notes.isEmpty {
                Text("No propagation data for this time.").foregroundStyle(.secondary)
            }
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 1) {
                    Text(note.title).foregroundStyle(note.level == .info ? Color.primary : PropagationStyle.color(note.level))
                    Text(note.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let line = fluxReadings(at: time) {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
}

extension PropagationWindow {
    /// Every F10.7 reading of the day under the cursor, with the official
    /// one marked.
    func fluxReadings(at time: Date) -> String? {
        guard let day = controller.propagation.archive.solarFluxDay(containing: time) else { return nil }
        let daily = day.daily
        let parts = day.readings.map { reading in
            String(format: "%.1f", reading.flux) + " at " + Self.hourFormatter.string(from: reading.time)
                + (reading == daily ? " (daily value)" : "")
        }
        return "F10.7 on " + Self.dayFormatter.string(from: day.day) + ": " + parts.joined(separator: ", ") + " UTC"
    }

    static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d"
        return f
    }()
}

// MARK: Axis

struct TimeAxis {
    let range: ClosedRange<Date>
    let width: CGFloat

    func x(_ date: Date) -> CGFloat {
        let total = range.upperBound.timeIntervalSince(range.lowerBound)
        guard total > 0 else { return 0 }
        return CGFloat(date.timeIntervalSince(range.lowerBound) / total) * width
    }

    func time(x: CGFloat) -> Date? {
        guard x >= 0, x <= width, width > 0 else { return nil }
        let total = range.upperBound.timeIntervalSince(range.lowerBound)
        return range.lowerBound.addingTimeInterval(Double(x / width) * total)
    }

    /// Tick times: whole hours or days, about 6 to 12 across.
    var ticks: [Date] {
        let total = range.upperBound.timeIntervalSince(range.lowerBound)
        let steps: [TimeInterval] = [3_600, 7_200, 10_800, 21_600, 43_200, 86_400, 172_800, 432_000]
        let step = steps.first { total / $0 <= 12 } ?? 864_000
        let start = (range.lowerBound.timeIntervalSince1970 / step).rounded(.up) * step
        var out: [Date] = []
        var t = start
        while t <= range.upperBound.timeIntervalSince1970 {
            out.append(Date(timeIntervalSince1970: t))
            t += step
        }
        return out
    }
}

struct TimeAxisView: View {
    let axis: TimeAxis
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d HH:mm"
        return f
    }()

    var body: some View {
        Canvas { context, size in
            for tick in axis.ticks {
                let x = TimelineRow.labelWidth + axis.x(tick)
                let text = Text(Self.formatter.string(from: tick)).font(.caption2).foregroundStyle(Color.secondary)
                context.draw(text, at: CGPoint(x: x, y: size.height / 2))
            }
        }
        .frame(height: 20)
        .help("Times are UTC")
    }
}

/// One labeled row of the timeline.
struct TimelineRow: View {
    static let labelWidth: CGFloat = 110
    let title: String
    let subtitle: String
    let height: CGFloat
    let axis: TimeAxis
    let cursor: Date?
    let draw: (GraphicsContext, CGSize) -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption).bold()
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(.leading, 6)
            .frame(width: Self.labelWidth, alignment: .leading)
            Canvas { context, size in
                let gridColor = Color.gray.opacity(0.25)
                for tick in axis.ticks {
                    var line = Path()
                    let x = axis.x(tick)
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: .color(gridColor), lineWidth: 1)
                }
                draw(context, size)
                if let cursor {
                    var line = Path()
                    let x = axis.x(cursor)
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: .color(Color.accentColor), lineWidth: 1)
                }
            }
        }
        .frame(height: height)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: Data and drawing

/// What the timeline draws, gathered once per update.
struct TimelineData {
    let archive: PropagationArchive
    let range: ClosedRange<Date>
    let station: String?
    let stationLabel: String
    let bin: TimeInterval
    /// Carrier log records per bin, keyed by bin start.
    let carrierBins: [Date: Int]
    let surveys: [(date: Date, floor: Double, name: String)]
    /// Oldest value kept for each propagation row, for the note where the
    /// span reaches back further than the data.
    let kpStart: Date?
    let xrayStart: Date?
    let ionosondeStart: Date?
    /// Why the ionosonde row is empty when the station has gone silent.
    let silentStationNote: String?

    @MainActor
    init(controller: StationController, range: ClosedRange<Date>, bin: TimeInterval) {
        let propagation = controller.propagation
        archive = propagation.archive
        self.range = range
        self.bin = bin
        station = propagation.settings.station
        stationLabel = propagation.stationName.map { "\($0): foF2, MUF(3000)" } ?? "no station picked"
        var bins: [Date: Int] = [:]
        let records = controller.carrierRecords(from: range.lowerBound.timeIntervalSinceReferenceDate,
                                                to: range.upperBound.timeIntervalSinceReferenceDate)
        for record in records {
            let start = (record.time / bin).rounded(.down) * bin
            bins[Date(timeIntervalSinceReferenceDate: start), default: 0] += 1
        }
        carrierBins = bins
        let kept = propagation.archive
        kpStart = [kept.kp.first?.time, kept.kpEstimate.first?.time].compactMap { $0 }.min()
        xrayStart = [kept.xrays.first?.time, kept.flares.first?.begin].compactMap { $0 }.min()
        ionosondeStart = propagation.settings.station.flatMap { code in kept.ionosonde.first { $0.station == code }?.time }
        silentStationNote = propagation.silentStationNote
        surveys = controller.backgroundSurveys.surveys
            .filter { range.contains($0.date) }
            .map { (date: $0.date, floor: Double($0.noiseFloorDB), name: $0.name) }
    }

    func carrierCount(at time: Date) -> Int? {
        let start = (time.timeIntervalSinceReferenceDate / bin).rounded(.down) * bin
        return carrierBins[Date(timeIntervalSinceReferenceDate: start)]
    }

    private func label(_ context: GraphicsContext, _ string: String, at point: CGPoint, color: Color = .secondary) {
        context.draw(Text(string).font(.system(size: 9)).foregroundStyle(color), at: point, anchor: .topLeading)
    }

    private func empty(_ context: GraphicsContext, size: CGSize, _ message: String) {
        let text = context.resolve(Text(message).font(.caption).foregroundStyle(Color.secondary))
        let box = CGSize(width: max(size.width - 40, 40), height: size.height)
        let fit = text.measure(in: box)
        context.draw(text, in: CGRect(x: (size.width - fit.width) / 2, y: (size.height - fit.height) / 2,
                                      width: fit.width, height: fit.height))
    }

    /// Shades the part of a row before the oldest value kept, with a note
    /// that the feeds only reach back a few days, when the span starts
    /// earlier than the data (the 30-day view after a few days of fetching).
    func drawHistoryStart(_ context: GraphicsContext, size: CGSize, axis: TimeAxis, first: Date?) {
        guard let first, first > range.lowerBound else { return }
        let edge = min(axis.x(first), size.width)
        guard edge > 24 else { return }
        context.fill(Path(CGRect(x: 0, y: 0, width: edge, height: size.height)), with: .color(Color.gray.opacity(0.08)))
        var line = Path()
        line.move(to: CGPoint(x: edge, y: 0))
        line.addLine(to: CGPoint(x: edge, y: size.height))
        context.stroke(line, with: .color(Color.gray.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        let day = PropagationWindow.dayFormatter.string(from: first)
        let candidates = ["No data before \(day): the feed only covers recent days, and older values build up while fetching is on",
                          "No data before \(day)", "Before \(day)"]
        let box = CGSize(width: edge - 12, height: size.height - 8)
        for candidate in candidates {
            let text = context.resolve(Text(candidate).font(.caption2).foregroundStyle(Color.secondary))
            let fit = text.measure(in: box)
            if fit.width <= box.width, fit.height <= box.height, fit.height <= 40 {
                context.draw(text, in: CGRect(x: (edge - fit.width) / 2, y: (size.height - fit.height) / 2,
                                              width: fit.width, height: fit.height))
                return
            }
        }
    }

    func drawKp(_ context: GraphicsContext, size: CGSize, axis: TimeAxis) {
        let official = archive.kp.filter { $0.time.addingTimeInterval(10_800) >= range.lowerBound && $0.time <= range.upperBound }
        let lastOfficial = official.last?.time.addingTimeInterval(10_800) ?? range.lowerBound
        let estimates = archive.kpEstimate.filter { $0.time >= lastOfficial && range.contains($0.time) }
        if official.isEmpty && estimates.isEmpty { return empty(context, size: size, "No Kp data") }
        func y(_ kp: Double) -> CGFloat { size.height - CGFloat(kp / 9) * (size.height - 4) }
        for reading in official {
            let x0 = max(axis.x(reading.time), 0)
            let x1 = min(axis.x(reading.time.addingTimeInterval(10_800)), size.width)
            let rect = CGRect(x: x0 + 0.5, y: y(reading.kp), width: max(x1 - x0 - 1, 1), height: size.height - y(reading.kp))
            context.fill(Path(rect), with: .color(PropagationStyle.color(kp: reading.kp).opacity(0.8)))
        }
        // The 1-minute estimate after the last official interval, as a line.
        var path = Path()
        for (index, reading) in estimates.enumerated() {
            let point = CGPoint(x: axis.x(reading.time), y: y(reading.kp))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(Color.white.opacity(0.8)), lineWidth: 1)
        // Storm threshold (G1, Kp 5).
        var storm = Path()
        storm.move(to: CGPoint(x: 0, y: y(4.67)))
        storm.addLine(to: CGPoint(x: size.width, y: y(4.67)))
        context.stroke(storm, with: .color(Color.orange.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        label(context, "G1", at: CGPoint(x: 2, y: y(4.67) - 11), color: .orange)
    }

    func drawXrays(_ context: GraphicsContext, size: CGSize, axis: TimeAxis) {
        let readings = archive.xrays.filter { range.contains($0.time) }
        let flares = archive.flares(in: range)
        if readings.isEmpty && flares.isEmpty { return empty(context, size: size, "No X-ray data") }
        // log10 flux from 1e-8 (A) to 1e-3 (X10).
        func y(_ flux: Double) -> CGFloat {
            let f = (log10(max(flux, 1e-9)) + 8) / 5
            return size.height - CGFloat(min(max(f, 0), 1)) * size.height
        }
        let classes: [(String, Double)] = [("B", 1e-7), ("C", 1e-6), ("M", 1e-5), ("X", 1e-4)]
        for (name, flux) in classes {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(flux)))
            line.addLine(to: CGPoint(x: size.width, y: y(flux)))
            context.stroke(line, with: .color(Color.gray.opacity(0.35)), lineWidth: 1)
            label(context, name, at: CGPoint(x: 2, y: y(flux) - 11))
        }
        for flare in flares {
            let x0 = axis.x(flare.begin)
            let end = flare.end ?? (flare.peak ?? flare.begin).addingTimeInterval(1_800)
            let x1 = max(axis.x(end), x0 + 2)
            let color = flare.blackoutLevel == nil ? PropagationStyle.flareColor.opacity(0.15) : Color.red.opacity(0.25)
            context.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)), with: .color(color))
            if flare.blackoutLevel != nil {
                label(context, flare.peakClass, at: CGPoint(x: x0 + 2, y: 2), color: .red)
            }
        }
        var path = Path()
        var started = false
        for reading in readings {
            guard let flux = reading.long else { continue }
            let point = CGPoint(x: axis.x(reading.time), y: y(flux))
            if started { path.addLine(to: point) } else { path.move(to: point); started = true }
        }
        context.stroke(path, with: .color(PropagationStyle.flareColor), lineWidth: 1)
    }

    func drawIonosonde(_ context: GraphicsContext, size: CGSize, axis: TimeAxis, tuned: Double?) {
        guard let station else { return empty(context, size: size, "Pick an ionosonde in Propagation settings") }
        let readings = archive.ionosonde(station, in: range)
        if readings.isEmpty {
            return empty(context, size: size, silentStationNote ?? "No values from this station in this span yet")
        }
        let highest = readings.compactMap { $0.mufD ?? $0.foF2 }.max() ?? 10
        let top = max(highest * 1.15, 10)
        func y(_ mhz: Double) -> CGFloat { size.height - CGFloat(mhz / top) * size.height }
        func series(_ value: (IonosondeReading) -> Double?, color: Color) {
            var path = Path()
            var previous: Date?
            for reading in readings {
                guard let mhz = value(reading) else { previous = nil; continue }
                let point = CGPoint(x: axis.x(reading.time), y: y(mhz))
                // Gaps of more than 90 minutes are not joined.
                if let previous, reading.time.timeIntervalSince(previous) < 5_400 { path.addLine(to: point) } else { path.move(to: point) }
                previous = reading.time
                context.fill(Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)), with: .color(color))
            }
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }
        series({ $0.mufD }, color: Color.cyan)
        series({ $0.foF2 }, color: Color.green)
        label(context, "MUF(3000)", at: CGPoint(x: 2, y: 2), color: .cyan)
        label(context, "foF2", at: CGPoint(x: 60, y: 2), color: .green)
        label(context, String(format: "%.0f MHz", top), at: CGPoint(x: size.width - 44, y: 2))
        if let tuned, tuned / 1e6 < top {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(tuned / 1e6)))
            line.addLine(to: CGPoint(x: size.width, y: y(tuned / 1e6)))
            context.stroke(line, with: .color(Color.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            label(context, String(format: "tuned %.3f MHz", tuned / 1e6), at: CGPoint(x: 110, y: y(tuned / 1e6) - 11), color: .white)
        }
    }

    /// One point per UTC day at the official 20:00 UTC reading, so the
    /// three daily readings don't pile up. Hovering a day shows all its
    /// readings as small rings and lists them below the timeline.
    func drawFlux(_ context: GraphicsContext, size: CGSize, axis: TimeAxis, cursor: Date?) {
        let days = archive.solarFluxDays(in: range)
        guard !days.isEmpty else {
            if let last = archive.solarFlux.last {
                label(context, String(format: "%.0f sfu on ", last.flux) + PropagationStyle.utcClock.string(from: last.time),
                      at: CGPoint(x: 4, y: size.height / 2 - 6))
                return
            }
            return empty(context, size: size, "No solar flux data")
        }
        let hovered = cursor.flatMap { archive.solarFluxDay(containing: $0) }
        let values: [Double] = days.flatMap { day -> [Double] in day.readings.map(\.flux) }
        let low = (values.min() ?? 60) - 10
        let high = (values.max() ?? 200) + 10
        func y(_ flux: Double) -> CGFloat { size.height - CGFloat((flux - low) / max(high - low, 1)) * size.height }
        // Thin line through the daily values.
        var path = Path()
        for (index, day) in days.enumerated() {
            let point = CGPoint(x: axis.x(day.daily.time), y: y(day.daily.flux))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(Color.orange.opacity(0.35)), lineWidth: 1)
        var lastLabelEnd = -CGFloat.infinity
        for day in days {
            let point = CGPoint(x: axis.x(day.daily.time), y: y(day.daily.flux))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)), with: .color(Color.orange))
            // Skip a label that would run into the previous one.
            let text = String(format: "%.0f", day.daily.flux)
            if point.x - 8 > lastLabelEnd {
                label(context, text, at: CGPoint(x: point.x - 8, y: max(point.y - 13, 0)))
                lastLabelEnd = point.x - 8 + CGFloat(text.count) * 6 + 4
            }
        }
        if let hovered {
            for reading in hovered.readings {
                let point = CGPoint(x: axis.x(reading.time), y: y(reading.flux))
                context.stroke(Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)),
                               with: .color(Color.primary), lineWidth: 1)
            }
        }
    }

    func drawCarriers(_ context: GraphicsContext, size: CGSize, axis: TimeAxis) {
        guard let most = carrierBins.values.max(), most > 0 else { return empty(context, size: size, "No carrier log records in this span") }
        for (start, count) in carrierBins {
            let x0 = axis.x(start)
            let x1 = axis.x(start.addingTimeInterval(bin))
            let h = CGFloat(count) / CGFloat(most) * (size.height - 4)
            context.fill(Path(CGRect(x: x0, y: size.height - h, width: max(x1 - x0 - 1, 1), height: h)),
                         with: .color(Color(red: 1, green: 0.3, blue: 1).opacity(0.7)))
        }
        label(context, "max \(most)", at: CGPoint(x: size.width - 44, y: 2))
    }

    func drawSurveys(_ context: GraphicsContext, size: CGSize, axis: TimeAxis) {
        guard !surveys.isEmpty else { return empty(context, size: size, "No saved background surveys in this span") }
        let floors = surveys.map(\.floor)
        let low = (floors.min() ?? 0) - 3
        let high = (floors.max() ?? 0) + 3
        for survey in surveys {
            let x = axis.x(survey.date)
            let f = (survey.floor - low) / max(high - low, 1)
            let y = size.height - CGFloat(f) * (size.height - 12) - 6
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(Color.gray.opacity(0.5)), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(Color.green))
            label(context, survey.name + String(format: " %.1f", survey.floor), at: CGPoint(x: x + 4, y: max(y - 12, 0)))
        }
    }
}

#endif
