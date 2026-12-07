import Darwin
import Foundation

enum PhotoLibrary {
    private static let suffixes: Set<String> = [
        "photoslibrary", "photolibrary", "photoboothlibrary", "aplibrary", "migratedphotolibrary", "migratedaplibrary",
    ]
    private static let libraryNames: Set<String> = ["photos library", "iphoto library", "aperture library", "photo booth library"]
    private static let services = [
        "com.apple.photos", "com.apple.photobooth", "com.apple.photolibraryd", "com.apple.photoanalysisd", "com.apple.cloudphotosd",
    ]
    private static let dataDirectories = ["/library/photos/", "/library/photostreams/", "/library/application support/photos/"]

    static func excludes(_ component: some StringProtocol, in parent: String = "") -> Bool {
        let name = component.lowercased()
        if libraryNames.contains(name) { return true }
        if name == "photos" || name == "photostreams" {
            let path = parent.lowercased() + "/" + name + "/"
            return dataDirectories.contains { path.hasSuffix($0) }
        }
        guard let dot = name.lastIndex(of: ".") else { return false }
        if suffixes.contains(String(name[name.index(after: dot)...])) { return true }
        let id = name.hasPrefix("group.") ? String(name.dropFirst(6)) : name
        return services.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    static func excludesPath(_ path: String) -> Bool {
        let lower = path.lowercased() + "/"
        return dataDirectories.contains { lower.contains($0) } || path.split(separator: "/").contains { excludes($0) }
    }
}

enum DirectoryEntries {
    static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func openDirectory(_ name: String, at parent: Int32 = AT_FDCWD) -> UnsafeMutablePointer<DIR>? {
        let descriptor = openat(parent, name, openFlags)
        guard descriptor >= 0 else { return nil }
        guard let directory = fdopendir(descriptor) else {
            close(descriptor)
            return nil
        }
        return directory
    }

    /// Read only entry names, with no per-child stat or resource-value prefetch.
    static func names(at path: String, issue: (String) -> Void) -> [String]? {
        guard let directory = openDirectory(path) else { issue(path); return nil }
        defer { closedir(directory) }
        guard let names = names(in: directory) else { issue(path); return nil }
        return names
    }

    static func names(in directory: UnsafeMutablePointer<DIR>) -> [String]? {
        var names: [String] = []
        while !Task.isCancelled {
            errno = 0
            guard let entry = readdir(directory) else {
                return errno == 0 ? names : nil
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                let bytes = UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self)
                return String(bytes: UnsafeBufferPointer(start: bytes, count: length), encoding: .utf8)
            }
            guard let name else { return nil }
            if name != ".", name != ".." { names.append(name) }
        }
        return nil
    }
}
