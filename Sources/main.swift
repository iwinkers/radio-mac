import AppKit
import SwiftUI

// 纯 AppKit 手动入口：直接持有 AppDelegate 实例，避开 SwiftUI @NSApplicationDelegateAdaptor
// 在 xcodebuild Release 下运行时反射未实例化适配 delegate 的问题。
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// 事件类 'CORE'（kCoreEventClass），事件 ID 'GURL'（kGetURL）；
// 事件类不能与事件 ID 混淆，否则 GetURL 深链接事件匹配不上、回调静默丢失。
NSAppleEventManager.shared().setEventHandler(
    delegate, andSelector: #selector(AppDelegate.handleGetURL(_:_:)),
    forEventClass: AEEventClass(0x434F5245),
    andEventID: AEEventID(0x4755524C))
app.run()
