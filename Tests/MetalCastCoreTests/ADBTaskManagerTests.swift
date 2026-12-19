import Foundation
import Testing
@testable import MetalCastCore

@Suite("Android recent task parsing")
struct ADBTaskManagerTests {
    @Test("Parses real Android 14 recents and distinguishes foreground, running, stopped, home, and clones")
    func parseAndroid14Recents() {
        let sample = """
        __MC_TOP__
              topResumedActivity=ActivityRecord{5826af3 u0 com.paoyou.xiuxing.dev/com.unity3d.player.UnityPlayerActivity t732}
        __MC_RECENTS__
        ACTIVITY MANAGER RECENT TASKS (dumpsys activity recents)
          Recent tasks:
          * Recent #0: Task{c5d0dfb #5 type=home I=com.android.launcher/.Launcher}
            userId=0 effectiveUid=u0a167 mCallingUid=0
            intent={act=android.intent.action.MAIN cat=[android.intent.category.HOME] cmp=com.android.launcher/.Launcher}
            mActivityComponent=com.android.launcher/.Launcher
            activityType=2
            mRootProcess=ProcessRecord{6ab9bdf 2772:com.android.launcher/u0a167}
            taskId=5 rootTaskId=1
            lastActiveTime=288055273
          * Recent #1: Task{e762229 #732 type=standard A=10193:com.paoyou.xiuxing.dev}
            userId=0 effectiveUid=u0a193
            mActivityComponent=com.paoyou.xiuxing.dev/com.unity3d.player.UnityPlayerActivity
            activityType=1
            mRootProcess=ProcessRecord{fa56adc 26025:com.paoyou.xiuxing.dev/u0a193}
            taskId=732 rootTaskId=732
            lastActiveTime=288055261 (inactive for 45s)
          * Recent #2: Task{a111111 #740 type=standard A=10200:com.tencent.mm}
            userId=10 effectiveUid=u10a200
            mActivityComponent=com.tencent.mm/.ui.LauncherUI
            activityType=1
            mRootProcess=ProcessRecord{123456 28000:com.tencent.mm/u10a200}
            taskId=740 rootTaskId=740
            lastActiveTime=288050000
          * Recent #3: Task{b222222 #710 type=standard A=10180:com.autonavi.minimap}
            userId=0 effectiveUid=u0a180
            mActivityComponent=com.autonavi.minimap/com.autonavi.map.activity.SplashActivity
            activityType=1
            mRootProcess=null
            taskId=710 rootTaskId=710
            lastActiveTime=288040000
        Visible recent tasks (most recent first):
        """

        let tasks = AndroidTaskParser.parse(sample)
        #expect(tasks.count == 4)

        // Foreground app is placed first.
        #expect(tasks[0].id == "com.paoyou.xiuxing.dev")
        #expect(tasks[0].isForeground)
        #expect(tasks[0].isRunning)
        #expect(!tasks[0].isHome)
        #expect(tasks[0].inactiveSeconds == 45)

        // Running home and clone follow in recents order.
        let home = tasks.first { $0.isHome }
        #expect(home?.packageName == "com.android.launcher")
        #expect(home?.isProtectedSystem == true)

        let clone = tasks.first { $0.userId == 10 }
        #expect(clone?.id == "u10:com.tencent.mm")
        #expect(clone?.isRunning == true)
        #expect(clone?.isForeground == false)

        // Stopped app stays last with isRunning == false.
        let stopped = tasks.last
        #expect(stopped?.id == "com.autonavi.minimap")
        #expect(stopped?.isRunning == false)
        #expect(stopped?.isForeground == false)
    }

    @Test("Rejects invalid package names and preserves fallback RecentTaskInfo parsing")
    func fallbackParsingAndValidation() {
        #expect(AndroidTask.isValidPackage("com.tencent.mm"))
        #expect(!AndroidTask.isValidPackage("com.evil;rm -rf /"))
        #expect(!AndroidTask.isValidPackage("singleword"))

        let fallback = """
        __MC_TOP__
        __MC_RECENTS__
        Visible recent tasks (most recent first):
          * RecentTaskInfo #0:
            id=88 userId=0 hasTask=true lastActiveTime=12345
            baseActivity={tv.danmaku.bili/.MainActivityV2}
            topActivity={tv.danmaku.bili/.MainActivityV2}
            activityType=standard
        """
        let tasks = AndroidTaskParser.parse(fallback)
        #expect(tasks.count == 1)
        #expect(tasks[0].id == "tv.danmaku.bili")
        #expect(tasks[0].taskId == 88)
        #expect(!tasks[0].isHome)
    }
}
