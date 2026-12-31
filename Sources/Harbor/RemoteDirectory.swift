import Foundation

// Only SFTP interprets these paths. Never write terminal output into a shell.
enum RemoteDirectory {
    static func valid(_ value: String) -> String? {
        guard value.hasPrefix("/"), value.utf8.count <= 4096,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              PastePolicy.permitted(value) else { return nil }
        return value
    }

    static func osc7(_ text: String) -> String? {
        if text.hasPrefix("/") { return valid(text) }
        guard text.hasPrefix("file://"), let url = URLComponents(string: text),
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, !url.percentEncodedPath.contains("%00"),
              let decoded = url.percentEncodedPath.removingPercentEncoding else { return nil }
        return valid(decoded)
    }

    // Default Ubuntu Bash titles use user@host: ~/path. A relative SFTP
    // request starts in the remote home directory, never in the Mac home.
    static func shellTitle(_ title: String) -> String? {
        guard let colon = title.firstIndex(of: ":") else { return nil }
        let prefix = String(title[..<colon])
        guard prefix.matches(#"\A[^@\s:/]+@[^@\s:/]+\z"#) else { return nil }
        let value = String(title[title.index(after: colon)...].drop(while: { $0 == " " }))
        if value == "~" { return value }
        if value.hasPrefix("~/"), valid(String(value.dropFirst())) != nil { return value }
        return valid(value)
    }

    static func sftpPath(_ path: String) -> String {
        if path == "~" { return "." }
        return path.hasPrefix("~/") ? "." + path.dropFirst() : path
    }
}

extension Session {
    func receiveDirectory(_ path: String, explicit: Bool) {
        guard host != nil, live, explicit || !hasOSC7 else { return }
        if explicit { hasOSC7 = true }
        guard path != remoteDirectory else { return }
        remoteDirectory = path
        syncFiles()
    }

    func syncFiles() {
        guard let files else { return }
        guard live, ready, showFiles, followTerminal, let remoteDirectory else {
            files.follow(nil)
            return
        }
        files.follow(RemoteDirectory.sftpPath(remoteDirectory))
    }
}
