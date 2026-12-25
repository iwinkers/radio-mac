import AppKit
import SwiftUI

// 纯 AppKit 手动入口：直接持有 AppDelegate 实例，避开 SwiftUI @NSApplicationDelegateAdaptor
// 在 xcodebuild Release 下运行时反射未实例化适配 delegate 的问题。
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
NSAppleEventManager.shared().setEventHandler(
    delegate, andSelector: #selector(AppDelegate.handleGetURL(_:_:)),
    forEventClass: AEEventClass(0x4755524C),
    andEventID: AEEventID(0x4755524C))
app.run()
