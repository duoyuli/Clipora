import AppKit

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let controller = CliporaAppController()
application.delegate = controller
application.run()
