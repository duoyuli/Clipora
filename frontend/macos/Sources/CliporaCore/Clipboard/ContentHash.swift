import CryptoKit
import Foundation

public enum ContentHash {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    /// Content hash includes the kind prefix so identical bytes of different kinds never collide (同类型同内容).
    public static func hash(kind: ClipKind, payload: Data) -> String {
        var data = Data((kind.rawValue + "\u{0}").utf8)
        data.append(payload)
        return sha256Hex(data)
    }

    public static func hash(kind: ClipKind, payload: String) -> String {
        hash(kind: kind, payload: Data(payload.utf8))
    }
}
