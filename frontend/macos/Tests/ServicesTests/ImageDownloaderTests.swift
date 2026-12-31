import Foundation
import Testing
@testable import CliporaCore

@Suite("Image downloads")
struct ImageDownloaderTests {
    @Test("a copied address never reaches this Mac, the local network or plain http", arguments: [
        "http://example.com/a.png", "file:///etc/a.png", "https://localhost/a.png", "https://printer/a.png", "https://nas.local/a.png",
        "https://127.0.0.1/a.png", "https://2130706433/a.png", "https://10.0.0.1/a.png", "https://172.20.1.1/a.png", "https://192.168.1.1/a.png",
        "https://169.254.169.254/a.png", "https://100.100.1.1/a.png", "https://0.0.0.0/a.png", "https://[::1]/a.png", "https://[fe80::1]/a.png",
        "https://[fd00::1]/a.png", "https://[::ffff:192.168.1.1]/a.png", "https://user:secret@8.8.8.8/a.png"
    ])
    func refused(address: String) throws {
        #expect(!ImageDownloader.isAllowed(try #require(URL(string: address))))
    }

    @Test("public addresses are allowed, including the ones proxy apps answer with", arguments: [
        "https://8.8.8.8/a.png", "https://172.32.0.1/a.png", "https://198.18.0.5/a.png", "https://[2606:4700::1111]/a.png"
    ])
    func allowed(address: String) throws {
        #expect(ImageDownloader.isAllowed(try #require(URL(string: address))))
    }
}
