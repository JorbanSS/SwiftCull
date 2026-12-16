import SwiftUI

struct FilterPanel: View {
    @Binding var filter: PhotoFilter
    let cameras: Set<String>
    let lenses: Set<String>
    let days: Set<String>
    let readingRatings: Bool

    init(library: Library) {
        @Bindable var source = library
        self.init(filter: $source.filter, cameras: source.cameras, lenses: source.lenses,
                  days: source.days, readingRatings: source.readingRatings)
    }

    init(filter: Binding<PhotoFilter>, cameras: Set<String>, lenses: Set<String>, days: Set<String>, readingRatings: Bool) {
        _filter = filter
        self.cameras = cameras
        self.lenses = lenses
        self.days = days
        self.readingRatings = readingRatings
    }

    @ViewState private var showDates = false

    private var dateList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("全部日期") { filter.dates.removeAll() }.buttonStyle(.link)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(days.sorted(by: >), id: \.self) { day in
                        Toggle(day.isEmpty ? "未知日期" : day, isOn: Binding(
                            get: { filter.dates.contains(day) },
                            set: { selected in
                                if selected { filter.dates.insert(day) } else { filter.dates.remove(day) }
                            })).toggleStyle(.checkbox)
                    }
                }
            }.frame(height: min(280, CGFloat(max(1, days.count)) * 28))
        }.padding(12).frame(width: 180)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            panel(compact: false)
            panel(compact: true)
        }
    }

    private func panel(compact: Bool) -> some View {
        HStack(spacing: 5) {
            if readingRatings {
                ProgressView().controlSize(.small).help("正在读取星级和拍摄信息")
            } else {
                Image(systemName: "line.3.horizontal.decrease.circle").accessibilityLabel("筛选")
            }
            Picker("比较星级", selection: $filter.comparison) {
                ForEach(PhotoFilter.Comparison.allCases, id: \.self) { comparison in
                    Text(comparison.rawValue).tag(comparison)
                }
            }
            .labelsHidden().fixedSize()
            StarRating(stars: filter.rating ?? 0) { n in
                filter.rating = filter.rating == n ? 0 : n
            }
            .background {
                if filter.rating == 0 {
                    RoundedRectangle(cornerRadius: 5).fill(.tint.opacity(0.14))
                }
            }
            .help("再次点按当前星级设为零星，点右侧清除按钮重置筛选")
            if compact {
                Menu("相机、镜头和日期", systemImage: filter.active ? "slider.horizontal.3.circle.fill" : "slider.horizontal.3") {
                    choices("相机", cameras, $filter.camera)
                    choices("镜头", lenses, $filter.lens)
                    Button("勾选拍摄日期…") { showDates = true }
                }.labelStyle(.iconOnly).disabled(readingRatings).help("按相机、镜头和日期筛选").popover(isPresented: $showDates) { dateList }
            } else {
                Group {
                    field("相机", cameras, $filter.camera)
                    field("镜头", lenses, $filter.lens)
                    Button { showDates = true } label: {
                        HStack { Text(filter.dates.isEmpty ? "全部日期" : "已选 \(filter.dates.count) 天"); Image(systemName: "chevron.down") }
                    }.frame(width: 112).popover(isPresented: $showDates) { dateList }
                }.disabled(readingRatings)
            }
            Button("清除筛选", systemImage: "xmark.circle") { filter = PhotoFilter() }
                .labelStyle(.iconOnly).help("清除筛选").disabled(filter == PhotoFilter())
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func choices(_ title: String, _ options: Set<String>, _ selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("全部" + title).tag(nil as String?)
            ForEach(options.sorted(), id: \.self) { value in
                Text(value.isEmpty ? "未知" + title : value).tag(value)
            }
        }
    }

    private func field(_ title: String, _ options: Set<String>, _ selection: Binding<String?>) -> some View {
        choices(title, options, selection)
        .labelsHidden().frame(width: title == "日期" ? 112 : 108)
        .help(selection.wrappedValue ?? title)
    }
}
