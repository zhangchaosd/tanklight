import Foundation
import os

nonisolated enum AppInfo {
    static let identifier = "io.github.zhangchaosd.tanklight"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    static let website = URL(string: "https://github.com/zhangchaosd/tanklight")!
}

nonisolated enum Log {
    static let app = Logger(subsystem: AppInfo.identifier, category: "app")
    static let homeKit = Logger(subsystem: AppInfo.identifier, category: "homekit")
    static let lamp = Logger(subsystem: AppInfo.identifier, category: "lamp")
}
