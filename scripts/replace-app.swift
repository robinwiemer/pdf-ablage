import Foundation
import Darwin

guard CommandLine.arguments.count == 3 else {
    fputs("Aufruf: replace-app.swift <neues App-Paket> <Ziel>\n", stderr)
    exit(1)
}
let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard source.standardizedFileURL != destination.standardizedFileURL,
      source.pathExtension == "app", destination.pathExtension == "app" else {
    fputs("Es werden zwei unterschiedliche App-Paketpfade benötigt.\n", stderr)
    exit(1)
}
if FileManager.default.fileExists(atPath: destination.path) {
    // Exchange directory entries atomically. A running process retains its old
    // executable inode, whose mapped code and signature must never be overwritten.
    guard renamex_np(source.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
} else {
    try FileManager.default.moveItem(at: source, to: destination)
}
