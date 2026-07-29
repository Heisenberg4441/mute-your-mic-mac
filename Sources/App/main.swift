// main.swift — точка входа MicMute.

import AppKit

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
// LSUIElement в Info.plist даёт то же самое, но так бинарь остаётся
// проверяемым и без бандла: ни иконки в Dock, ни пункта в переключателе окон.
application.setActivationPolicy(.accessory)
application.run()
