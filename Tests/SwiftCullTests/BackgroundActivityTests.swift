import Testing
@testable import SwiftCullKit

@Test @MainActor func backgroundActivityBatchControlsOnlyAffectMatchingActiveTasks() {
    let activity = BackgroundActivity()
    var paused: [BackgroundActivity.Kind] = []
    var cancelled: [BackgroundActivity.Kind] = []
    for kind in [BackgroundActivity.Kind.people, .quality] {
        activity.begin(kind, "识别", total: 10)
        activity.setCancelHandler(kind, control: .pause) {
            paused.append(kind)
            activity.finish(kind)
        }
    }
    for kind in [BackgroundActivity.Kind.card, .backup, .duplicates] {
        activity.setCancelHandler(kind) {
            cancelled.append(kind)
            activity.finish(kind)
        }
    }
    activity.begin(.card, "拷卡")
    activity.begin(.backup, "备份照片")
    activity.begin(.dataBackup, "备份应用数据")

    #expect(activity.count(for: .pause) == 2)
    #expect(activity.count(for: .cancel) == 2)
    activity.cancelAll(.pause)
    #expect(Set(paused) == [.people, .quality])
    #expect(cancelled.isEmpty)
    activity.cancelAll(.cancel)
    #expect(Set(cancelled) == [.card, .backup])
    #expect(activity.snapshots.map(\.kind) == [.dataBackup])
    activity.cancelAll(.cancel)
    #expect(cancelled.count == 2)
}
