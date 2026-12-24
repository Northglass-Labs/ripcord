import Foundation

/// Reads a file of the protocol test vectors, `protocol/vectors/<name>` at the
/// repository root, found relative to this source file.
func vectorFile(_ name: String) throws -> Data {
    let here = URL(fileURLWithPath: #filePath)
    let url = here
        .deletingLastPathComponent()  // RipcordCoreTests
        .appendingPathComponent("../../../../protocol/vectors/\(name)")
        .standardizedFileURL
    return try Data(contentsOf: url)
}
