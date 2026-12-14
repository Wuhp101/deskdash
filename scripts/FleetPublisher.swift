import Foundation
import CryptoKit

/// Invoked only by the publisher. Use the same index parser and iCloud
/// readiness checks as the updater. Never install or launch the disk image.
@main
struct FleetPublisher {
    static func main() {
        do { try run(CommandLine.arguments) }
        catch {
            fputs("Private update publication stopped (\(error)). Check iCloud and the current release before retrying.\n", stderr)
            exit(1)
        }
    }

    static func run(_ args: [String]) throws {
        guard [3, 6].contains(args.count), let build = Int(args[2]),
              (1...99_999_999_999_999).contains(build) else { throw Problem.invalid }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        if args.count == 6, mkdir(folder.path, 0o700) != 0, errno != EEXIST {
            throw Problem.unavailable
        }
        let dir = open(folder.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        if dir < 0 && errno == ENOENT && args.count == 3 { print("empty"); return }
        guard dir >= 0 else { throw Problem.invalid }
        defer { close(dir) }
        func exists(_ name: String) throws -> Bool {
            var info = stat()
            if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
            guard errno == ENOENT else { throw Problem.invalid }
            return false
        }
        func baseline() throws -> String {
            var current = stat(), original = stat()
            guard fstat(dir, &original) == 0, lstat(folder.path, &current) == 0,
                  current.st_ino == original.st_ino, current.st_dev == original.st_dev,
                  try !exists(".latest.json.icloud") else { throw Problem.unavailable }
            guard try exists("latest.json") else { return "empty" }
            let release = try ReleaseChannel(directory: folder).latest()
            guard release.build < build else { throw Problem.invalid }
            return "\(release.build)-\(release.sha256)"
        }
        if args.count == 3 { print(try baseline()); return }
        let release = Release(build: build, sha256: args[5])
        let index = try JSONEncoder().encode(release)
        _ = try Release.parse(index)
        let destination = folder.appendingPathComponent("latest.json")
        var coordination: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordination) { _ in
            result = Result {
                guard try baseline() == args[3], try !exists(release.filename),
                      try !exists("." + release.filename + ".icloud") else { throw Problem.busy }
                let image = "." + UUID().uuidString + ".partial"
                let manifest = "." + UUID().uuidString + ".partial"
                try stage(image, in: dir) { output in
                    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: args[4]))
                    defer { try? input.close() }
                    var size = 0
                    while let chunk = try autoreleasepool(invoking: { try input.read(upToCount: 1 << 20) }), !chunk.isEmpty {
                        size += chunk.count
                        guard size <= 512 * 1024 * 1024 else { throw Problem.invalid }
                        try output.write(contentsOf: chunk)
                    }
                    guard size > 0 else { throw Problem.invalid }
                    try output.synchronize()
                    try output.seek(toOffset: 0)
                    var hash = SHA256()
                    while let chunk = try autoreleasepool(invoking: { try output.read(upToCount: 1 << 20) }), !chunk.isEmpty {
                        hash.update(data: chunk)
                    }
                    try release.verify(hash.finalize())
                }
                try stage(manifest, in: dir) { try $0.write(contentsOf: index) }
                guard try baseline() == args[3],
                      renameatx_np(dir, image, dir, release.filename, UInt32(RENAME_EXCL)) == 0,
                      renameat(dir, manifest, dir, "latest.json") == 0 else { throw Problem.busy }
            }
        }
        if let coordination { throw coordination }
        guard let result else { throw Problem.unavailable }
        try result.get()
    }

    static func stage(_ name: String, in dir: Int32, write: (FileHandle) throws -> Void) throws {
        let fd = openat(dir, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem.unavailable }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        try write(output)
        try output.synchronize()
    }
}
