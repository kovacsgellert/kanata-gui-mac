import Foundation
import Testing
@testable import KanataGUI

/// A throwaway home: app support dir, managed dir and one default folder.
@MainActor
final class Sandbox {
    let root: URL
    let appSupport: URL
    let managed: URL
    let config: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kanata-gui-tests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        appSupport = root.appendingPathComponent("support", isDirectory: true)
        managed = appSupport.appendingPathComponent("profiles", isDirectory: true)
        config = root.appendingPathComponent("config/kanata", isDirectory: true)
        for dir in [managed, config] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ url: URL, _ contents: String = "(defsrc)") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func store() -> ProfileStore {
        ProfileStore(locations: .init(appSupportDir: appSupport, managedDir: managed, defaultFolders: [config]))
    }
}

@MainActor
struct ProfileStoreTests {
    @Test func findsTopLevelAndOneLevelDown() throws {
        let box = try Sandbox()
        try box.file(box.config.appendingPathComponent("main.kbd"))
        try box.file(box.config.appendingPathComponent("laptop/work.kbd"))
        try box.file(box.config.appendingPathComponent("a/b/too-deep.kbd"))
        try box.file(box.config.appendingPathComponent("notes.txt"))
        #expect(box.store().profiles.map(\.name) == ["main", "work"])
    }

    @Test func sameNameProfilesAreBothListed() throws {
        let box = try Sandbox()
        try box.file(box.config.appendingPathComponent("main.kbd"))
        try box.file(box.config.appendingPathComponent("laptop/main.kbd"))
        try box.file(box.managed.appendingPathComponent("main.kbd"))
        let profiles = box.store().profiles
        #expect(profiles.count == 3)
        #expect(Set(profiles.map(\.displayName)).count == 3)
        #expect(profiles.allSatisfy { $0.detail != nil })
    }

    @Test func hidingOneProfileKeepsItsNamesake() throws {
        let box = try Sandbox()
        try box.file(box.managed.appendingPathComponent("main.kbd"))
        let scanned = try box.file(box.config.appendingPathComponent("main.kbd"))
        let store = box.store()
        let managed = try #require(store.profiles.first { $0.source == .managed })
        store.remove(managed)
        #expect(store.profiles.map(\.path) == [scanned.path])
        #expect(store.hiddenProfiles.map(\.path) == [managed.path])
        // and it stays hidden for the next launch
        #expect(box.store().profiles.map(\.path) == [scanned.path])
    }

    @Test func unhideRestoresWithoutTouchingFiles() throws {
        let box = try Sandbox()
        let file = try box.file(box.managed.appendingPathComponent("only.kbd"), "(defsrc caps)")
        let store = box.store()
        store.remove(try #require(store.profiles.first))
        #expect(store.profiles.isEmpty)
        store.unhide(try #require(store.hiddenProfiles.first))
        #expect(store.profiles.map(\.path) == [file.path])
        #expect(try String(contentsOf: file, encoding: .utf8) == "(defsrc caps)")
    }

    @Test func addingAFileReferencesItInPlace() throws {
        let box = try Sandbox()
        let elsewhere = try box.file(box.root.appendingPathComponent("elsewhere/custom.kbd"))
        let store = box.store()
        store.addFiles([elsewhere])
        #expect(store.profiles.map(\.path) == [elsewhere.path])
        #expect(store.profiles.first?.source == .added)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: box.managed.path))?.isEmpty == true)
        // Adding the same file again (or a file already found) is a no-op.
        store.addFiles([elsewhere, box.managed])
        #expect(store.profiles.count == 1)
        // Removing an added file forgets it instead of hiding it.
        store.remove(try #require(store.profiles.first))
        #expect(store.profiles.isEmpty)
        #expect(store.hiddenProfiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func addingAManagedFileDoesNotDeleteIt() throws {
        let box = try Sandbox()
        let file = try box.file(box.managed.appendingPathComponent("mine.kbd"))
        let store = box.store()
        store.remove(try #require(store.profiles.first))
        store.addFiles([file])
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(store.profiles.map(\.path) == [file.path])
    }

    @Test func extraFolders() throws {
        let box = try Sandbox()
        let folder = box.root.appendingPathComponent("dotfiles", isDirectory: true)
        try box.file(folder.appendingPathComponent("x.kbd"))
        let store = box.store()
        store.addFolder(folder)
        #expect(store.profiles.map(\.name) == ["x"])
        store.removeFolder(folder.path)
        #expect(store.profiles.isEmpty)
    }

    @Test func symlinkedDuplicatesAreListedOnce() throws {
        let box = try Sandbox()
        let real = try box.file(box.config.appendingPathComponent("main.kbd"))
        let link = box.root.appendingPathComponent("link.kbd")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = box.store()
        store.addFiles([link])
        #expect(store.profiles.count == 1)
    }

    @Test func migratesLegacyFiles() throws {
        let box = try Sandbox()
        let starter = try box.file(box.managed.appendingPathComponent("starter.kbd"))
        let kanata = try box.file(box.config.appendingPathComponent("kanata.kbd"))
        let imported = try box.file(box.root.appendingPathComponent("old/imported.kbd"))
        let enc = JSONEncoder()
        try enc.encode([starter.path]).write(to: box.appSupport.appendingPathComponent("ignored-profiles.json"))
        try enc.encode("kanata").write(to: box.appSupport.appendingPathComponent("active-profile.json"))
        let index = """
        [{"source":"autoDetected","configPath":"\(kanata.path)","name":"kanata","tcpPort":10000},
         {"configPath":"\(imported.path)","name":"imported","tcpPort":10000}]
        """
        try index.write(to: box.appSupport.appendingPathComponent("profiles.json"), atomically: true, encoding: .utf8)

        let store = box.store()
        #expect(store.profiles.map(\.path) == [imported.path, kanata.path])
        #expect(store.hiddenProfiles.map(\.path) == [starter.path])
        #expect(store.selectedPath == kanata.path)
        for legacy in ["ignored-profiles.json", "active-profile.json", "profiles.json"] {
            #expect(!FileManager.default.fileExists(atPath: box.appSupport.appendingPathComponent(legacy).path))
        }
        // The migrated state survives a relaunch.
        let again = box.store()
        #expect(again.profiles.map(\.path) == [imported.path, kanata.path])
        #expect(again.selectedPath == kanata.path)
    }
}
