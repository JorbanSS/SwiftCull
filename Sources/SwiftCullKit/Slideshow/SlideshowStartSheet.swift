import SwiftUI

/// Asks for the starting photo and playback order before entering full-screen slideshow.
struct SlideshowStartSheet: View {
    let library: Library
    let request: SlideshowRequest
    @ViewState private var startFromCurrent = false
    @ViewState private var shuffled = false
    @ViewState private var interval = SlideshowPreferences.defaultInterval
    @ViewState private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("播放幻灯片")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(request.scopeTitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if request.allowsCurrentStart {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("起始照片", selection: $startFromCurrent) {
                        Text("从头开始").tag(false)
                        Text("从当前照片开始").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    if let name = request.currentName {
                        Text("当前照片：\(name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            Picker("播放顺序", selection: $shuffled) {
                Text("顺序").tag(false)
                Text("随机").tag(true)
            }
            .pickerStyle(.segmented)
            Picker("间隔", selection: $interval) {
                ForEach(SlideshowPreferences.intervals, id: \.self) { seconds in
                    Text("\(Int(seconds)) 秒").tag(seconds)
                }
            }
            .pickerStyle(.segmented)
            Text("将全屏播放并隐藏工具栏。空格暂停，← → 切换，esc 退出。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { library.slideshowPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                Button("开始播放") {
                    library.startSlideshow(from: request, fromCurrent: startFromCurrent,
                                           shuffled: shuffled, interval: interval)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let defaults = UserDefaults.standard
            shuffled = defaults.bool(forKey: SlideshowPreferences.shuffleKey)
            let stored = defaults.object(forKey: SlideshowPreferences.intervalKey) as? Double
            interval = SlideshowPreferences.normalizedInterval(stored ?? SlideshowPreferences.defaultInterval)
        }
    }
}
