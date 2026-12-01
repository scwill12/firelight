import Foundation

/// What the QR code on the reader's File Transfer screen says.
///
/// The code is the address of the reader's web page, `http://192.168.4.192/`.
/// Scanning it is the whole of Wi-Fi setup: the host is all Firelight needs.
public enum X4ReaderCode {
    /// The host in a scanned code, or nil if the code is not an address on a
    /// local network. A code from anywhere else is not a reader, and sending a
    /// book to it would be sending it to a stranger.
    public static func host(fromScanned text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "http",
              let host = components.host, !host.isEmpty
        else { return nil }
        guard isLocal(host), (try? X4Uploader(host: host)) != nil else { return nil }
        return host
    }

    /// Private IPv4 ranges, link-local, and `.local` names.
    static func isLocal(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower.hasSuffix(".local") { return true }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }),
              lower.split(separator: ".").count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }
}
