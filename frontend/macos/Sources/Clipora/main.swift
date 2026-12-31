import AppKit
import CliporaCore

if ImageText.runAsHelper() { exit(0) }

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let controller = CliporaAppController()
controller.imageTextHelper = Bundle.main.executableURL
application.delegate = controller
application.run()
