import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ReportSunArc: View {
    let hours: [AnalyticsSnapshot.HourStat]
    let theme: ReportTheme

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let baseline = size.height - 8
            let center = CGPoint(x: width / 2, y: baseline)
            let radius = min(width / 2 - 10, baseline - 6)
            guard radius > 10 else { return }
            func point(_ angle: Double, _ r: CGFloat? = nil) -> CGPoint {
                let distance = r ?? radius
                return CGPoint(x: center.x + cos(angle) * distance,
                               y: center.y - sin(angle) * distance)
            }
            let maxCount = max(1, hours.map(\.count).max() ?? 1)
            for item in hours where item.count > 0 {
                let a0 = Double.pi * (1 - Double(item.hour) / 24)
                let a1 = Double.pi * (1 - Double(item.hour + 1) / 24)
                var wedge = Path()
                wedge.move(to: center)
                for step in 0...4 {
                    let angle = a0 + (a1 - a0) * Double(step) / 4
                    wedge.addLine(to: point(angle))
                }
                wedge.closeSubpath()
                let ratio = Double(item.count) / Double(maxCount)
                let golden = (16..<19).contains(item.hour)
                let opacity = (0.10 + 0.38 * ratio) * (golden ? 1.35 : 1.0)
                context.fill(wedge, with: .color(theme.accent.opacity(min(0.78, opacity))))
            }
            var horizon = Path()
            horizon.move(to: CGPoint(x: center.x - radius - 5, y: baseline))
            horizon.addLine(to: CGPoint(x: center.x + radius + 5, y: baseline))
            context.stroke(horizon, with: .color(theme.secondary.opacity(0.5)), lineWidth: 0.8)

            var arc = Path()
            for step in 0...72 {
                let angle = Double.pi * Double(step) / 72
                let p = point(angle)
                if step == 0 { arc.move(to: p) } else { arc.addLine(to: p) }
            }
            context.stroke(arc, with: .color(theme.secondary.opacity(0.45)), lineWidth: 1)

            var goldenArc = Path()
            let start = Double.pi * (1 - 19.0 / 24)
            let end = Double.pi * (1 - 16.0 / 24)
            for step in 0...16 {
                let angle = start + (end - start) * Double(step) / 16
                let p = point(angle)
                if step == 0 { goldenArc.move(to: p) } else { goldenArc.addLine(to: p) }
            }
            context.stroke(goldenArc, with: .color(theme.accent), lineWidth: 2)

            if let peak = hours.max(by: { $0.count < $1.count }), peak.count > 0 {
                let angle = Double.pi * (1 - (Double(peak.hour) + 0.5) / 24)
                let p = point(angle)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                             with: .color(theme.accent))
            }
        }
    }
}

struct ReportViewfinder: View {
    let items: [AnalyticsSnapshot.FocalItem]
    let top: AnalyticsSnapshot.FocalItem?
    let theme: ReportTheme

    private func focalValue(_ short: String) -> CGFloat? {
        switch short {
        case "16": return 16
        case "24": return 24
        case "35": return 35
        case "50": return 50
        case "85": return 85
        case "135": return 135
        case "200": return 200
        case "300+": return 300
        default: return nil
        }
    }

    var body: some View {
        Canvas { context, size in
            let active = items.filter { $0.count > 0 }.compactMap { item -> (AnalyticsSnapshot.FocalItem, CGFloat)? in
                guard let focal = focalValue(item.shortLabel) else { return nil }
                return (item, focal)
            }.sorted { $0.1 < $1.1 }
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            context.stroke(Path(roundedRect: outer, cornerRadius: 4),
                           with: .color(theme.secondary.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            guard !active.isEmpty else {
                let text = context.resolve(Text("暂无焦距信息")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary))
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let maxWidth = min(outer.width - 24, (outer.height - 20) * 1.5)
            let maxHeight = maxWidth * 2 / 3
            let center = CGPoint(x: outer.midX, y: outer.midY)
            for (item, focal) in active {
                let scale = min(1, 24 / focal)
                let width = maxWidth * scale
                let height = maxHeight * scale
                let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2,
                                  width: width, height: height)
                let path = Path(roundedRect: rect, cornerRadius: 2)
                let isTop = item.shortLabel == top?.shortLabel
                context.fill(path, with: .color(isTop ? theme.accent.opacity(0.08)
                                                        : theme.primary.opacity(0.015)))
                context.stroke(path,
                               with: .color(isTop ? theme.accent : theme.secondary.opacity(0.4)),
                               lineWidth: isTop ? 2 : 1)
                if isTop {
                    var thirds = Path()
                    for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                        let x = rect.minX + rect.width * fraction
                        let y = rect.minY + rect.height * fraction
                        thirds.move(to: CGPoint(x: x, y: rect.minY))
                        thirds.addLine(to: CGPoint(x: x, y: rect.maxY))
                        thirds.move(to: CGPoint(x: rect.minX, y: y))
                        thirds.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                    context.stroke(thirds, with: .color(theme.accent.opacity(0.32)), lineWidth: 0.7)
                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - 4, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + 4, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - 4))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + 4))
                    context.stroke(cross, with: .color(theme.accent), lineWidth: 1)
                }
            }
        }
    }
}

struct ReportFootprintMap: View {
    let points: [AnalyticsSnapshot.GeoPoint]
    let theme: ReportTheme

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let mapPath = Path(roundedRect: rect, cornerRadius: 8)
            context.fill(mapPath, with: .color(theme.primary.opacity(0.04)))
            context.stroke(mapPath, with: .color(theme.border), lineWidth: 0.8)
            context.drawLayer { layer in
                layer.clip(to: mapPath)
                for index in 0..<4 {
                    var contour = Path()
                    let baseY = rect.height * (0.18 + 0.21 * CGFloat(index))
                    let amplitude = rect.height * 0.055
                    let frequency = 1.4 + 0.45 * Double(index)
                    var x: CGFloat = 0
                    var first = true
                    while x <= rect.maxX {
                        let t = Double(x / rect.width)
                        let y = baseY + sin(t * Double.pi * frequency + Double(index) * 1.3) * amplitude
                        let point = CGPoint(x: x, y: y)
                        if first { contour.move(to: point); first = false } else { contour.addLine(to: point) }
                        x += 5
                    }
                    layer.stroke(contour, with: .color(theme.secondary.opacity(0.35)), lineWidth: 0.8)
                }
            }
            guard !points.isEmpty else {
                let text = context.resolve(Text("添加照片地址后显示足迹地图")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondary))
                context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                return
            }
            let inset = rect.insetBy(dx: 26, dy: 18)
            let lats = points.map(\.latitude), lons = points.map(\.longitude)
            var minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
            var minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
            if maxLat - minLat < 0.05 { minLat -= 0.5; maxLat += 0.5 }
            if maxLon - minLon < 0.05 { minLon -= 0.5; maxLon += 0.5 }
            let latPadding = (maxLat - minLat) * 0.12, lonPadding = (maxLon - minLon) * 0.12
            minLat -= latPadding; maxLat += latPadding; minLon -= lonPadding; maxLon += lonPadding
            for point in points.prefix(4) {
                let x = inset.minX + CGFloat((point.longitude - minLon) / max(0.0001, maxLon - minLon)) * inset.width
                let y = inset.maxY - CGFloat((point.latitude - minLat) / max(0.0001, maxLat - minLat)) * inset.height
                context.fill(Path(ellipseIn: CGRect(x: x - 7, y: y - 7, width: 14, height: 14)),
                             with: .color(theme.accent.opacity(0.18)))
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                             with: .color(theme.accent))
                context.stroke(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                               with: .color(theme.surface), lineWidth: 1)
                let label = context.resolve(Text("\(point.name) · \(point.count)")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(theme.primary))
                let labelX = min(max(x + 8, rect.minX + 40), rect.maxX - 40)
                let labelY = y < rect.minY + 20 ? y + 12 : y - 10
                context.draw(label, at: CGPoint(x: labelX, y: labelY))
            }
        }
    }
}

struct ReportGeoStats: View {
    let countries: [AnalyticsSnapshot.GeoStat]
    let provinces: [AnalyticsSnapshot.GeoStat]
    let cities: [AnalyticsSnapshot.GeoStat]
    let theme: ReportTheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            column("国家", countries)
            column("省份", provinces)
            column("城市", cities)
        }
    }

    private func column(_ title: String, _ items: [AnalyticsSnapshot.GeoStat]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.secondary)
            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 9))
                    .foregroundStyle(theme.secondary.opacity(0.7))
            } else {
                ForEach(items.prefix(2)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 10))
                            .foregroundStyle(theme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text("\(item.count)")
                            .font(.system(size: 9, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReportYearHeatmap: View {
    let days: [AnalyticsSnapshot.DayStat]
    let theme: ReportTheme

    private struct Grid {
        struct Cell { let week: Int; let row: Int; let count: Int }
        var cells: [Cell] = []
        var weeks = 1
        var maxCount = 1
        var months: [(Int, Int)] = []
        var year = 0
    }

    private func makeGrid() -> Grid? {
        guard let year = days.compactMap({ Int($0.day.prefix(4)) }).max() else { return nil }
        let calendar = AnalyticsDate.calendar
        guard let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
        let leading = (calendar.component(.weekday, from: jan1) + 5) % 7
        let totalDays = calendar.range(of: .day, in: .year, for: jan1)?.count ?? 365
        var grid = Grid()
        grid.year = year
        grid.weeks = max(1, (leading + totalDays + 6) / 7)
        let yearDays = days.filter { $0.day.hasPrefix(String(year)) }
        grid.maxCount = max(1, yearDays.map(\.count).max() ?? 1)
        let stats = Dictionary(uniqueKeysWithValues: yearDays.map { ($0.day, $0) })
        for month in 1...12 {
            if let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                let offset = calendar.dateComponents([.day], from: jan1, to: first).day ?? 0
                grid.months.append((month, (leading + offset) / 7))
            }
        }
        for week in 0..<grid.weeks {
            for row in 0..<7 {
                let index = week * 7 + row - leading
                guard index >= 0, index < totalDays,
                      let date = calendar.date(byAdding: .day, value: index, to: jan1) else { continue }
                let key = AnalyticsDate.format(date)
                grid.cells.append(Grid.Cell(week: week, row: row, count: stats[key]?.count ?? 0))
            }
        }
        return grid
    }

    var body: some View {
        if let grid = makeGrid() {
            GeometryReader { geo in
                let left: CGFloat = 8
                let top: CGFloat = 16
                let stride = max(5, min(16, (geo.size.width - left) / CGFloat(grid.weeks)))
                let cell = stride - 2.4
                Canvas { context, size in
                    for (month, week) in grid.months {
                        let x = min(left + CGFloat(week) * stride, size.width - 14)
                        let text = context.resolve(Text("\(month)月")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.secondary))
                        context.draw(text, at: CGPoint(x: x, y: 8), anchor: .leading)
                    }
                    for item in grid.cells {
                        let rect = CGRect(x: left + CGFloat(item.week) * stride,
                                          y: top + CGFloat(item.row) * stride,
                                          width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: 2)
                        let color: Color = item.count > 0
                            ? theme.accent.opacity(0.16 + 0.79 * Double(item.count) / Double(grid.maxCount))
                            : theme.primary.opacity(0.07)
                        context.fill(path, with: .color(color))
                    }
                }
            }
        } else {
            Text("暂无带拍摄日期的照片")
                .font(.system(size: 12))
                .foregroundStyle(theme.secondary)
        }
    }
}

// MARK: - Receipt report
struct ReceiptReportView: View {
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private let ink = Color(red: 0.12, green: 0.11, blue: 0.10)
    private let paper = Color(red: 0.965, green: 0.945, blue: 0.895)
    private let accent = Color(red: 0.60, green: 0.31, blue: 0.06)

    private var goldenShare: Double {
        let total = snapshot.hours.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let golden = snapshot.hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        return Double(golden) / Double(total)
    }

    private var starLine: String {
        snapshot.stars.filter { $0.label != "未评星" }.map { "\($0.label)×\($0.count)" }.joined(separator: "  ")
    }

    private var colorLine: String {
        snapshot.colorDNA.isEmpty
            ? "—"
            : snapshot.colorDNA.prefix(5).map { "\($0.name) \(ReportFormat.percent($0.share))" }.joined(separator: " · ")
    }

    private var fullAddressLine: String {
        let country = snapshot.countries.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        let province = snapshot.provinces.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        let city = snapshot.cities.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        return "\(country) / \(province) / \(city)"
    }

    var body: some View {
        ZStack {
            paper
            VStack(spacing: 9) {
                Text("SWIFTCULL")
                    .font(.system(size: 32, weight: .heavy, design: .monospaced))
                    .tracking(5)
                Text("CAMERA RECEIPT · 摄影复盘小票")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                dashed
                row("DATE", reportDate(date))
                row("SCOPE", snapshot.scopeTitle)
                row("SHOTS", "\(snapshot.funnel.totalCount.formatted()) 张")
                row("KEPT", "\(snapshot.funnel.keptCount.formatted()) 张 · 留存 \(ReportFormat.percent(snapshot.funnel.retention))")
                row("PREMIUM", "\(snapshot.funnel.premiumCount.formatted()) 张 · 精品 \(ReportFormat.percent(snapshot.funnel.premiumRate))")
                dashed
                row("FREED TOTAL", "\(ReportFormat.gb(snapshot.ledger.totalFreedBytes)) GB")
                row("  DELETE", "\(ReportFormat.gb(snapshot.ledger.deletedBytes)) GB · \(snapshot.ledger.deletedCount) 张")
                row("  EXPORT", "\(ReportFormat.gb(snapshot.ledger.exportSavedBytes)) GB · \(snapshot.ledger.exportCount) 次")
                row("  BIN", "\(ReportFormat.bytes(snapshot.binBytes)) · \(snapshot.binCount) 张待清理")
                if let burst = snapshot.burstInsight {
                    row("  BURST", "\(max(1, Int(burst.duration.rounded()))) 秒 \(burst.maxShotCount) 连拍 · 留 \(burst.maxRunKept) 张 · 首图 \(ReportFormat.percent(burst.firstShotHitRate))")
                }
                dashed
                row("COLOR DNA", colorLine)
                row("GOLDEN HOUR", "16–19 点占 \(ReportFormat.percent(goldenShare))")
                if let focal = snapshot.topFocal {
                    row("TOP FOCAL", "\(focal.label) · 占比 \(ReportFormat.percent(focal.share))")
                }
                row("FOOTPRINT", fullAddressLine)
                if let lens = snapshot.lenses.first(where: { !$0.name.isEmpty }) {
                    row("TOP LENS", lens.name)
                    row("  USAGE", "占比 \(ReportFormat.percent(lens.share)) · 留存 \(ReportFormat.percent(lens.survival)) · 出片 \(ReportFormat.percent(lens.hitRate))")
                }
                let idle = snapshot.lenses.filter { ($0.daysIdle ?? 0) >= 180 }.max { ($0.daysIdle ?? 0) < ($1.daysIdle ?? 0) }
                if let idle, let days = idle.daysIdle {
                    row("  IDLE", "\(idle.name) 距上次拍摄 \(days) 天")
                }
                if let combo = snapshot.topCombo {
                    row("  COMBO", combo)
                }
                row("STREAK", "连续拍摄 \(snapshot.longestStreak) 天")
                dashed
                row("STARS", starLine.isEmpty ? "—" : starLine)
                if let photo = images.first {
                    HStack {
                        Spacer()
                        ReportPhoto(image: photo, width: 320, height: 174, corner: 4)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
                dashed
                Text("THANK YOU FOR CULLING")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .tracking(2.5)
                Text("请保留此小票，作为你的摄影成长凭证")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .opacity(0.68)
                barcode
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 70)
            .padding(.top, 40)
            .padding(.bottom, 28)
        }
    }

    private var dashed: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: 1)
            .overlay(Rectangle().stroke(ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
            .padding(.vertical, 1)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink.opacity(0.62))
                .frame(width: 144, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
    }

    private var barcode: some View {
        Canvas { context, size in
            var x: CGFloat = 0
            var index = 0
            let seed = snapshot.funnel.totalCount + snapshot.ledger.deletedCount + snapshot.funnel.premiumCount
            while x < size.width {
                let wide = ((index * 7 + seed) % 3) == 0
                let width: CGFloat = wide ? 4 : 2
                let height = size.height * (0.72 + CGFloat((index + seed) % 4) * 0.07)
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(rect), with: .color(ink.opacity(0.82)))
                x += width + ((index % 2 == 0) ? 3 : 5)
                index += 1
            }
        }
        .frame(width: 430, height: 42)
        .padding(.top, 2)
    }
}
