// FineTune/Audio/Tabs/TabSecret.swift
import CryptoKit
import Foundation

/// The pairing code that Homewide and its browser add-on share. Each side proves that it knows the code before a tab's
/// title or sound is sent; the code itself never goes over the connection.
nonisolated enum TabSecret {
    /// The code of this Mac, made when it is first needed. Only this user can read the file.
    static func load(from folder: URL = .applicationSupportDirectory.appending(path: "Homewide")) throws -> String {
        let file = folder.appending(path: "tab-pairing-code")
        if let code = try? String(contentsOf: file, encoding: .utf8), code.count >= 40 { return code }
        let code = random()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        guard FileManager.default.createFile(atPath: file.path, contents: Data(code.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        return code
    }

    /// 256 random bits as text without characters that a double click would stop at.
    static func random() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "_").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// `side` keeps an answer of one side from being sent back as the answer of the other.
    static func proof(_ side: String, _ challenge: String, code: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data("\(side)|\(challenge)".utf8), using: SymmetricKey(data: Data(code.utf8)))).base64EncodedString()
    }

    static func isValid(_ proof: String?, _ side: String, _ challenge: String, code: String) -> Bool {
        guard let mac = proof.flatMap({ Data(base64Encoded: $0) }) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data("\(side)|\(challenge)".utf8), using: SymmetricKey(data: Data(code.utf8)))
    }
}
