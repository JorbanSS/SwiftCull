import Charts
import SwiftUI

struct FilmStripView: View {
    let items: [AnalyticsSnapshot.ColorDNAItem]

    var body: some View {
        if items.isEmpty {
            Text("暂无法提取年度色调，需要更多照片")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        } else {
            let colors = Array(items.prefix(5))
            VStack(alignment: .leading, spacing: 10) {
                GeometryReader { geo in
                    let spacing: CGFloat = 3
                    let total = max(0.0001, colors.reduce(0) { $0 + $1.share })
                    let usable = max(40, geo.size.width - spacing * CGFloat(max(0, colors.count - 1)))
                    let widths = colors.map { max(4, usable * CGFloat($0.share / total)) }
                    HStack(alignment: .center, spacing: spacing) {
                        ForEach(Array(colors.enumerated()), id: \.element.id) { index, item in
                            FilmFrame(item: item, holes: max(2, Int(widths[index] / 14)))
                                .frame(width: widths[index])
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                }
                .frame(height: 78)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 8, alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(colors) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
                                    .frame(width: 8, height: 8)
                                Text(item.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                            }
                            Text("\(percentText(item.share)) · \(item.hex)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                    }
                }
            }
        }
    }
}

struct FilmFrame: View {
    let item: AnalyticsSnapshot.ColorDNAItem
    let holes: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
            VStack {
                sprockets
                Spacer(minLength: 0)
                sprockets
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private var sprockets: some View {
        HStack(spacing: 4) {
            ForEach(0..<holes, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(0.78))
                    .frame(maxWidth: .infinity)
                    .frame(height: 4)
            }
        }
    }
}

struct SunArcView: View {
    let hours: [AnalyticsSnapshot.HourStat]

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let baseline = size.height - 16
            let center = CGPoint(x: width / 2, y: baseline)
            let radius = min(width / 2 - 12, baseline - 8)
            guard radius > 10 else { return }
            func point(_ angle: Double, _ r: CGFloat? = nil) -> CGPoint {
                let distance = r ?? radius
                return CGPoint(x: center.x + cos(angle) * distance,
                               y: center.y - sin(angle) * distance)
            }
            let maxCount = max(1, hours.map(\.count).max() ?? 1)

            // Beam wedges per hour.
            for item in hours where item.count > 0 {
                let a0 = Double.pi * (1 - Double(item.hour) / 24)
                let a1 = Double.pi * (1 - Double(item.hour + 1) / 24)
                var wedge = Path()
                wedge.move(to: center)
                let steps = 4
                for step in 0...steps {
                    let angle = a0 + (a1 - a0) * Double(step) / Double(steps)
                    wedge.addLine(to: point(angle))
                }
                wedge.closeSubpath()
                let ratio = Double(item.count) / Double(maxCount)
                let golden = (16..<19).contains(item.hour)
                let opacity = (0.10 + 0.38 * ratio) * (golden ? 1.35 : 1.0)
                context.fill(wedge, with: .color(AnalyticsPalette.accent.opacity(min(0.78, opacity))))
            }

            // Horizon.
            var horizon = Path()
            horizon.move(to: CGPoint(x: center.x - radius - 6, y: baseline))
            horizon.addLine(to: CGPoint(x: center.x + radius + 6, y: baseline))
            context.stroke(horizon, with: .color(Color.secondary.opacity(0.35)), lineWidth: 0.8)

            // Sun path arc.
            var arc = Path()
            for step in 0...72 {
                let angle = Double.pi * Double(step) / 72
                let p = point(angle)
                if step == 0 { arc.move(to: p) } else { arc.addLine(to: p) }
            }
            context.stroke(arc, with: .color(Color.secondary.opacity(0.35)), lineWidth: 1)

            // Highlight the golden-hour arc segment.
            var goldenArc = Path()
            let start = Double.pi * (1 - 19.0 / 24)
            let end = Double.pi * (1 - 16.0 / 24)
            for step in 0...16 {
                let angle = start + (end - start) * Double(step) / 16
                let p = point(angle)
                if step == 0 { goldenArc.move(to: p) } else { goldenArc.addLine(to: p) }
            }
            context.stroke(goldenArc, with: .color(AnalyticsPalette.accent), lineWidth: 2)

            // Sun marker at the peak hour.
            if let peak = hours.max(by: { $0.count < $1.count }), peak.count > 0 {
                let angle = Double.pi * (1 - (Double(peak.hour) + 0.5) / 24)
                let p = point(angle)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                             with: .color(AnalyticsPalette.accent))
            }

            // Hour ticks and labels.
            for hour in [0, 6, 12, 18, 24] {
                let angle = Double.pi * (1 - Double(hour) / 24)
                let outer = point(angle)
                var tick = Path()
                tick.move(to: point(angle, radius - 3))
                tick.addLine(to: point(angle, radius + 2))
                context.stroke(tick, with: .color(Color.secondary.opacity(0.4)), lineWidth: 0.8)
                let label = context.resolve(Text(String(format: "%02d", hour))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor)))
                context.draw(label, at: CGPoint(x: outer.x, y: baseline + 10))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("24 小时光影时钟，黄金时刻为 16 点到 19 点")
    }
}

struct SunArcCaption: View {
    let hours: [AnalyticsSnapshot.HourStat]

    private var peak: AnalyticsSnapshot.HourStat? {
        hours.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }
    }

    private var goldenShare: Double {
        let total = hours.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let golden = hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        return Double(golden) / Double(total)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("蓝调")
                Spacer()
                Text("正午硬光")
                Spacer()
                Text("黄金时刻")
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)

            if let peak {
                Text("16–19 点占 \(percentText(goldenShare)) · 峰值 \(String(format: "%02d:00", peak.hour))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text("暂无拍摄时间")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Focal viewfinder
struct FocalViewfinderCard: View {
    let snapshot: AnalyticsSnapshot

    private var subtitle: String {
        if let top = snapshot.topFocal {
            return "最常用 \(top.label) · 占比 \(percentText(top.share))"
        }
        return "常用视角与取景框线"
    }

    private var topItems: [AnalyticsSnapshot.FocalItem] {
        snapshot.focal.filter { $0.count > 0 }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.shortLabel < $1.shortLabel
        }.prefix(3).map { $0 }
    }

    var body: some View {
        DashboardCard(title: "焦段分布", subtitle: subtitle, minHeight: 320) {
            VStack(alignment: .leading, spacing: 12) {
                FocalViewfinderCanvas(items: snapshot.focal, top: snapshot.topFocal)
                    .frame(height: 190)
                if topItems.isEmpty {
                    Text("还没有可用的焦距信息")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 14) {
                        ForEach(topItems) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(item.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                Text("\(item.count.formatted()) 张 · \(percentText(item.share))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
        }
    }
}

struct FocalViewfinderCanvas: View {
    let items: [AnalyticsSnapshot.FocalItem]
    let top: AnalyticsSnapshot.FocalItem?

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
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 6)
            let dashed = Path(roundedRect: outer, cornerRadius: 4)
            context.stroke(dashed, with: .color(Color.secondary.opacity(0.28)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

            guard !active.isEmpty else {
                let text = context.resolve(Text("暂无焦距信息")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor)))
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }

            let maxWidth = min(outer.width - 22, (outer.height - 22) * 1.5)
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
                context.fill(path, with: .color(isTop ? AnalyticsPalette.accent.opacity(0.08)
                                                        : Color.secondary.opacity(0.025)))
                context.stroke(path,
                               with: .color(isTop ? AnalyticsPalette.accent : Color.secondary.opacity(0.35)),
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
                    context.stroke(thirds, with: .color(AnalyticsPalette.accent.opacity(0.32)), lineWidth: 0.7)

                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - 4, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + 4, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - 4))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + 4))
                    context.stroke(cross, with: .color(AnalyticsPalette.accent), lineWidth: 1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("焦段取景框线图，最常用 \(top?.label ?? "无")")
    }
}

// MARK: - Footprint & map
struct FootprintMapEntryButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "map")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(.circle)
        }
        .buttonStyle(FootprintGhostButtonStyle(hovering: hovering, reduceMotion: reduceMotion))
        .onHover { hovering = $0 }
        .help("打开足迹地图")
        .accessibilityLabel("打开足迹地图")
    }
}

struct FootprintGhostButtonStyle: ButtonStyle {
    let hovering: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? Color.primary : (hovering ? Color.primary : Color.secondary))
            .background(Color.primary.opacity(configuration.isPressed ? 0.18 : (hovering ? 0.09 : 0)),
                        in: Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    }
}

struct FootprintCard: View {
    let library: Library
    let snapshot: AnalyticsSnapshot
    let onOpenMap: () -> Void

    var body: some View {
        DashboardCard(title: "拍摄足迹",
                      subtitle: snapshot.locatedCount > 0 ? "已识别 \(snapshot.locatedCount) 张照片的地点" : "按国家、省份与城市统计",
                      minHeight: 320) {
            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if library.footprintLocatedCount > 0 {
                        FootprintMapPreview(library: library)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.055))
                            .overlay {
                                Text("添加照片地址后显示足迹地图")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(height: 142)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture(perform: onOpenMap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("拍摄足迹地图，共 \(library.footprintLocatedCount) 个地点")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onOpenMap() }
                GeoStatsView(countries: snapshot.countries,
                             provinces: snapshot.provinces,
                             cities: snapshot.cities)
            }
        }
        .overlay(alignment: .topTrailing) {
            FootprintMapEntryButton(action: onOpenMap)
                .padding(.top, 14)
                .padding(.trailing, 14)
        }
    }
}

struct GeoStatsView: View {
    let countries: [AnalyticsSnapshot.GeoStat]
    let provinces: [AnalyticsSnapshot.GeoStat]
    let cities: [AnalyticsSnapshot.GeoStat]

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            column("国家", items: countries)
            column("省份", items: provinces)
            column("城市", items: cities)
        }
    }

    private func column(_ title: String, items: [AnalyticsSnapshot.GeoStat]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(items.prefix(2)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(item.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text("\(item.count)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
