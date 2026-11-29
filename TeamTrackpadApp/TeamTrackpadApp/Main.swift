import SwiftUI
import PadUI

/// 入口。画面の本体はパッケージ ControlKit の PadUI（TeamRootView）にある。
@main
struct MainApp: App {
    var body: some Scene {
        WindowGroup { TeamRootView() }
    }
}
