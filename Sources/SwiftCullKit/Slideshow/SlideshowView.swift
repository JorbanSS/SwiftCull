import AppKit
import SwiftUI

/// Full-screen slideshow surface. Owns only temporary presentation state; playback lives in SlideshowSession.
struct SlideshowView: View {
    let library: Library
    let session: SlideshowSession
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @ViewState private var failedID: URL?
    @ViewState private var controlsVisible = true
    @ViewState private var hideTask: Task<Void, Never>?
    @ViewState private var activity: NSObjectProtocol?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let photo = current {
                photoLayer(photo, resolvedPreview(for: photo))
                    .id(photo.id)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            if session.isFinished {
                finishedPanel
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .contentShape(.rect)
        .overlay(alignment: .topLeading) {
            if !session.isFinished, controlsVisible, let photo = current {
                PhotoOverlay(name: photo.name, info: resolvedPreview(for: photo)?.info)
                    .padding(24)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !session.isFinished, controlsVisible, current != nil {
                SlideshowControls(library: library, session: session)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active = phase { revealControls() }
        }
        .task(id: current?.id) {
            await loadCurrentPreview()
        }
        .onChange(of: session.isPlaying) { _, playing in
            if playing { revealControls() } else { showControlsPermanently() }
        }
        .onChange(of: session.position) { _, _ in
            if let photo = current {
                AccessibilityNotification.Announcement(
                    "第 \(session.position + 1) 张，共 \(session.count) 张，\(photo.name)").post()
            }
        }
        .onAppear {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "播放幻灯片")
            revealControls()
        }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
            if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
            NSCursor.unhide()
            session.stop()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("幻灯片")
    }

    private var current: Photo? { session.current }

    private func resolvedPreview(for photo: Photo) -> Preview? {
        previewID == photo.id ? preview : library.cache.cached(photo.id)
    }

    private func photoLayer(_ photo: Photo, _ preview: Preview?) -> some View {
        ZStack {
            if let image = preview?.image {
                OrientedPhoto(image: image, transform: library.transform(for: photo))
                    .accessibilityLabel("第 \(session.position + 1) 张，共 \(session.count) 张，\(photo.name)")
            } else if failedID == photo.id {
                ContentUnavailableView("无法预览照片", systemImage: "photo.badge.exclamationmark",
                    description: Text("文件可能损坏，或当前系统不支持此 RAW 格式。"))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var finishedPanel: some View {
        VStack(spacing: 14) {
            Text("播放结束")
                .font(.title2.weight(.semibold))
            Text("已显示 \(session.count) 张照片")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("重新播放", systemImage: "arrow.counterclockwise") {
                    session.replay()
                    revealControls()
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                Button("退出幻灯片", systemImage: "xmark") {
                    library.endSlideshow()
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(28)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(20)
    }

    private func loadCurrentPreview() async {
        guard let photo = current else { return }
        if previewID != photo.id {
            preview = library.cache.cached(photo.id)
            previewID = photo.id
            failedID = nil
        }
        let loaded = await library.cache.preview(photo.id)
        guard !Task.isCancelled, session.current?.id == photo.id else { return }
        if let loaded {
            preview = loaded
            previewID = photo.id
            failedID = nil
        } else if library.cache.cached(photo.id) == nil {
            failedID = photo.id
        }
        library.cache.prefetch(session.upcoming.map(\.id))
    }

    private func revealControls() {
        if !controlsVisible {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { controlsVisible = true }
        }
        scheduleHide()
    }

    private func showControlsPermanently() {
        hideTask?.cancel()
        hideTask = nil
        controlsVisible = true
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = nil
        guard session.isPlaying, !session.isFinished else { return }
        hideTask = Task {
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard !Task.isCancelled, session.isPlaying, !session.isFinished else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { controlsVisible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

/// Floating Liquid Glass bars over the slideshow: transport, playback options and exit as separate groups.
private struct SlideshowControls: View {
    let library: Library
    let session: SlideshowSession
    @AppStorage(SlideshowPreferences.shuffleKey) private var shuffle = false
    @AppStorage(SlideshowPreferences.intervalKey) private var interval = SlideshowPreferences.defaultInterval

    private var currentInterval: Double {
        SlideshowPreferences.normalizedInterval(interval)
    }

    var body: some View {
        HStack(spacing: 10) {
            GlassBarSurface {
                GlassBarIconButton(title: "上一张", systemImage: "chevron.left", help: "上一张") {
                    session.previous()
                }
                .disabled(!session.canGoBack)
                GlassBarIconButton(title: session.isPlaying ? "暂停" : "播放",
                                   systemImage: session.isPlaying ? "pause.fill" : "play.fill",
                                   help: session.isPlaying ? "暂停" : "播放") {
                    session.togglePlay()
                }
                GlassBarIconButton(title: "下一张", systemImage: "chevron.right", help: "下一张") {
                    session.next()
                }
                .disabled(!session.canGoForward)
                GlassBarDivider()
                Text("\(session.position + 1) / \(session.count)")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: 46, minHeight: 32)
                    .fixedSize()
                    .accessibilityLabel("第 \(session.position + 1) 张，共 \(session.count) 张")
            }
            GlassBarSurface {
                Menu {
                    ForEach(SlideshowPreferences.intervals, id: \.self) { seconds in
                        Button {
                            interval = seconds
                            session.setInterval(seconds)
                        } label: {
                            if abs(currentInterval - seconds) < 0.001 {
                                Label("\(Int(seconds)) 秒", systemImage: "checkmark")
                            } else {
                                Text("\(Int(seconds)) 秒")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "timer")
                        Text("\(Int(currentInterval)) 秒")
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .contentShape(.capsule)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("自动播放间隔")
                .accessibilityLabel("自动播放间隔，当前 \(Int(currentInterval)) 秒")
                GlassBarDivider()
                Menu {
                    Button("顺序播放") { setShuffled(false) }
                    Button("随机播放") { setShuffled(true) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: session.isShuffled ? "shuffle" : "arrow.right")
                        Text(session.isShuffled ? "随机" : "顺序")
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .contentShape(.capsule)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("播放顺序：\(session.isShuffled ? "随机" : "顺序")")
                .accessibilityLabel("播放顺序，当前\(session.isShuffled ? "随机" : "顺序")")
            }
            GlassBarSurface {
                GlassBarIconButton(title: "退出幻灯片", systemImage: "xmark", help: "退出幻灯片") {
                    library.endSlideshow()
                }
            }
        }
        .padding(10)
    }

    private func setShuffled(_ value: Bool) {
        guard value != session.isShuffled else { return }
        shuffle = value
        session.setShuffled(value)
    }
}
