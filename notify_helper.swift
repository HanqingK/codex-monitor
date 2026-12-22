import AppKit
import Foundation

// 本机通知辅助程序，由 notify.py 用 swiftc 编译到 .monitor-cache/。
// 用法: notify_helper <标题> <正文>

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: notify_helper <title> <body>\n".utf8))
    exit(2)
}

let title = arguments[1].trimmingCharacters(in: .whitespacesAndNewlines)
let body = arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)
guard !title.isEmpty, !body.isEmpty else {
    FileHandle.standardError.write(Data("title and body must not be empty\n".utf8))
    exit(2)
}

let notification = NSUserNotification()
notification.title = title
notification.informativeText = body
notification.soundName = NSUserNotificationDefaultSoundName
NSUserNotificationCenter.default.deliver(notification)
// 给通知中心留出接收请求的时间，随后进程自行退出。
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
