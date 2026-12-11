import Foundation

struct StickFirmware {
    static let maximumImageBytes = 8 * 1024 * 1024
    private static let headerBytes = 7
    private static let maximumSignatureBytes = 72

    let metadata: Data
    let payload: Data

    init(_ data: Data, version: Version) throws {
        guard data.count > Self.headerBytes else { throw URLError(.cannotDecodeContentData) }
        let size = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        let signatureBytes = data.count - Self.headerBytes - size
        guard (1...Self.maximumImageBytes).contains(size),
              (1...Self.maximumSignatureBytes).contains(signatureBytes),
              data[4..<7].map(Int.init) == version.components else {
            throw URLError(.cannotDecodeContentData)
        }
        metadata = Data(data.prefix(Self.headerBytes))
        payload = Data(data.dropFirst(Self.headerBytes))
    }

    static func download(version: Version) async throws -> Self {
        let url = URL(string: "https://github.com/0libote/stick-s3-charm/releases/download/firmware-v\(version)/stick-s3.charmfw")!
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        let (file, response) = try await URLSession.shared.download(for: request)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard response.url?.scheme == "https", (response as? HTTPURLResponse)?.statusCode == 200,
              size <= maximumImageBytes + headerBytes + maximumSignatureBytes else {
            throw URLError(.badServerResponse)
        }
        return try Self(Data(contentsOf: file), version: version)
    }
}
