import Foundation

// Private iCloud Drive channel, separate from the folders a Mac can share with other people.
// No machine name, paths, command output or credentials in a receipt.
struct UpdateReceipt: Codable, Equatable, Sendable {
    enum Outcome: String, Codable { case installed, restored, failed, waiting, paused }
    let outcome: Outcome
    let build: Int64
    let checked: Date

    static func channel(home: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/deskdash Updates")
    }

    static func file(home: String, id: String) -> URL? {
        guard id.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil, id.count == 16 else { return nil }
        return channel(home: home).appendingPathComponent("receipts/\(id).json")
    }

    func valid(at now: Date) -> Bool {
        guard checked.timeIntervalSince1970.isFinite, checked.timeIntervalSince1970 >= 0, checked <= now + 120,
              (0...99_999_999_999_999).contains(build) else { return false }
        switch outcome {
        case .installed, .restored: return build > 0
        case .paused: return build == 0
        case .failed, .waiting: return true  // the manifest may still be unavailable
        }
    }

    #if os(macOS)
    // Pin both directory handles so replacing a path in the synced folder cannot
    // redirect the final read or rename. Do not create the private channel here.
    private static func withFolder<T>(home: String, create: Bool, _ body: (Int32) -> T?) -> T? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let channelFD = open(channel(home: home).path, flags)
        guard channelFD >= 0 else { return nil }
        defer { close(channelFD) }
        if create, mkdirat(channelFD, "receipts", 0o700) != 0 && errno != EEXIST { return nil }
        let dir = openat(channelFD, "receipts", flags)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        return body(dir)
    }

    private static func readRegular(_ dir: Int32, _ name: String) -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4096,
              let data = try? handle.read(upToCount: 4097), data.count <= 4096,
              data.count == info.st_size else { return nil }
        return data
    }

    typealias Request = (URL, URL?) -> Void

    /// A stale local receipt can still say installed after a rollback.
    private static func current(_ url: URL, in dir: Int32, request: Request?) -> Bool {
        var info = stat()
        let marker = "." + url.lastPathComponent + ".icloud"
        if fstatat(dir, marker, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            if fstatat(dir, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG else { return false }
            } else if errno != ENOENT { return false }
            request?(url, url.deletingLastPathComponent().appendingPathComponent(marker))
            return false
        }
        guard errno == ENOENT,
              fstatat(dir, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return false }
        var probe = url
        probe.removeAllCachedResourceValues()
        guard let values = try? probe.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]) else { return false }
        if let state = values.ubiquitousItemDownloadingStatus, state != .current {
            request?(url, nil)
            return false
        }
        return true
    }

    /// Display only. The updater independently verifies the downloaded image and publisher.
    static func target(home: String, request: Request? = nil) -> Int64? {
        struct Index: Decodable { let build: Int64; let sha256: String }
        let folder = channel(home: home)
        let dir = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let url = folder.appendingPathComponent("latest.json")
        guard current(url, in: dir, request: request),
              let data = readRegular(dir, "latest.json"), data.count < 4096, current(url, in: dir, request: request),
              let index = try? JSONDecoder().decode(Index.self, from: data),
              (1...99_999_999_999_999).contains(index.build), index.sha256.utf8.count == 64,
              index.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return index.build
    }

    static func read(home: String, id: String, now: Date = Date(), request: Request? = nil) -> Self? {
        guard let url = file(home: home, id: id) else { return nil }
        return withFolder(home: home, create: false) { dir in
            guard current(url, in: dir, request: request), let data = readRegular(dir, url.lastPathComponent),
                  current(url, in: dir, request: request),
                  let receipt = try? JSONDecoder().decode(Self.self, from: data), receipt.valid(at: now) else { return nil }
            return receipt
        }
    }

    @discardableResult
    func publish(home: String, id: String) -> Bool {
        guard valid(at: Date()), let name = Self.file(home: home, id: id)?.lastPathComponent,
              let data = try? JSONEncoder().encode(self) else { return false }
        return Self.withFolder(home: home, create: true) { dir in
            var info = stat()
            if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG else { return false }
            } else if errno != ENOENT { return false }
            let temp = ".receipt-" + UUID().uuidString
            let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return false }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
                if renameat(dir, temp, dir, name) == 0 { return true }
            } catch { try? handle.close() }
            unlinkat(dir, temp, 0)  // only our unpublished scratch file
            return false
        } ?? false
    }
    #endif
}
