import Foundation
import Testing
import Darwin

@main struct GuestTests {
    static func main() async {
        var model = [CChar](repeating: 0, count: 128)
        var size = model.count
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0,
              String(cString: model).hasPrefix("VirtualMac"), NSUserName() == "admin",
              FileManager.default.fileExists(atPath: "/private/tmp/clipora-macvm-session")
        else { exit(78) }
        let path = CommandLine.arguments[0] + ".xctest/Contents/MacOS/" + URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
        guard dlopen(path, RTLD_NOW | RTLD_GLOBAL) != nil else {
            fputs(String(cString: dlerror()), stderr)
            exit(1)
        }
        let status: CInt = await Testing.__swiftPMEntryPoint()
        exit(status)
    }
}
