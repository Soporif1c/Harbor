import XCTest
@testable import Harbor

final class HarborTests:XCTestCase {
    func testAddress() throws {
        let v6 = try Host.parse("ssh://dev@[2001:db8::1]:2200")
        XCTAssertEqual(v6.endpoint,"dev@[2001:db8::1]:2200")
        XCTAssertEqual(try Host.parse("ssh my-vps").port,"")
        XCTAssertEqual(try Host.parse("dev@vps").login,"dev")
        for bad in ["-V","-oProxyCommand=test","a; echo","a b","a:99999","b:0","a:","@server","test@a@b","user@a\nb"] {
            XCTAssertThrowsError(try Host.parse(bad),bad)
        }
    }
    func testConfig() {
        let content = "Host alpha beta *.test # Ignore\n HOST=stage\n Host !dev *\n Host \"prod\"\n User user\nHost alpha"
        XCTAssertEqual(Host.aliases(in:content),["alpha","beta","stage","prod"])
    }
    func testSSH() throws {
        var h = try Host.parse("demo@sample.invalid:2222")
        h.localPort = "15432"; h.remotePort = "5432"
        let args = try h.validated().sshArgs(socket:"/tmp/harbor-test")
        XCTAssertTrue(args.contains("127.0.0.1:15432:localhost:5432"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath:"/usr/bin/ssh")
        p.arguments = ["-G","-F","/dev/null"] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let settings = String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus,0)
        XCTAssertTrue(settings.contains("controlmaster true"))
        XCTAssertTrue(settings.contains("port 2222"))
        XCTAssertTrue(settings.contains("user demo"))
    }
    func testFolderSubtree() throws {
        var lib = Library()
        try lib.changeFolder("",to:"Клиенты/Москва/Тест")
        try lib.changeFolder("",to:"Клиенты/Москва/Тест2")
        var h = try Host.parse("db")
        h.group = "Клиенты/Москва/Тест"; h.key = "/private/test-key"
        lib.hosts = [h]
        lib.collapsed = ["Клиенты"]
        XCTAssertEqual(lib.rows(search:"").count,1)
        XCTAssertEqual(lib.rows(search:"db").count,4)
        XCTAssertThrowsError(try lib.changeFolder("Клиенты",to:"Клиенты/Москва/Тест/Цикл"))
        XCTAssertThrowsError(try lib.changeFolder("",to:"Клиенты/Москва"))
        XCTAssertThrowsError(try lib.changeFolder("",to:"Мои//Тест"))
        try lib.changeFolder("Клиенты/Москва/Тест",to:"Архив/Тест")
        XCTAssertTrue(lib.paths.contains("Клиенты/Москва/Тест2"))
        try lib.changeFolder("Архив",to:"Запас")
        XCTAssertEqual(lib.hosts.first?.group,"Запас/Тест")
        XCTAssertEqual(lib.hosts.first?.key,h.key)
        XCTAssertFalse(lib.isEmpty("Запас"))
        XCTAssertTrue(lib.isEmpty("Клиенты/Москва/Тест2"))
        let restored = try JSONDecoder().decode(Library.self,from:JSONEncoder().encode(lib))
        XCTAssertEqual(restored.paths,lib.paths)
        XCTAssertEqual(restored.collapsed,lib.collapsed)
        XCTAssertEqual(restored.hosts,lib.hosts)
    }
    func testKeyPair() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at:folder) }
        let path = folder.appendingPathComponent("test key").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath:"/usr/bin/ssh-keygen")
        p.arguments = ["-t","ed25519","-q","-N","","-f",path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus,0)
        try Keys.validate(path)
        XCTAssertTrue(try Keys.publicLine(path).hasPrefix("ssh-ed25519 "))
        XCTAssertThrowsError(try Keys.validate(path+".pub"))
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:path)
        XCTAssertThrowsError(try Keys.validate(path))
    }
    func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HarborTest-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return folder
    }
    func testSFTPMux() throws {
        guard let socket = ProcessInfo.processInfo.environment["HARBOR_TEST_SOCKET"] else {
            throw XCTSkip("Run zsh Tests/Integration/local-ssh.sh")
        }
        let client = try SFTP(host:"harbor.invalid",socket:socket)
        defer { client.stop() }
        try client.start()
        XCTAssertEqual(try client.list(".").0,"/demo")
    }
    func testSFTP() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at:folder) }
        let client = try SFTP(host:"",socket:"",localTest:folder)
        defer { client.stop() }
        try client.start()
        let local = folder.appendingPathComponent("input")
        let bytes = Data((0..<123456).map { UInt8(truncatingIfNeeded:$0) })
        try bytes.write(to:local)
        let (dir,_) = try client.list(".")
        let name = "данные [1] 'file'.bin"
        let path = dir + "/" + name
        try client.upload(local,to:path) { _ in }
        XCTAssertThrowsError(try client.upload(local,to:path) { _ in })
        let items = try client.list(dir).1
        let remote = try XCTUnwrap(items.first { $0.name == name })
        XCTAssertTrue(remote.regular)
        XCTAssertEqual(remote.size,UInt64(bytes.count))
        let out = folder.appendingPathComponent("download")
        try client.download(path,to:out,expected:remote.size) { _ in }
        XCTAssertEqual(try Data(contentsOf:out),bytes)
        XCTAssertThrowsError(try client.download(path,to:out,expected:1) { _ in })
        XCTAssertEqual(try Data(contentsOf:out),bytes)
    }
}
