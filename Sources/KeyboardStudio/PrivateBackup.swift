import Darwin
import Foundation

// mkstemp creates an exclusive 0600 file before the first password byte is written.
func writePrivateBackup(_ data: Data, to url: URL) throws {
    var template = url.deletingLastPathComponent().appendingPathComponent(".backup.XXXXXX").path.utf8CString
    let descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    defer { unlink(temporary) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.close()
    guard rename(temporary, url.path) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
