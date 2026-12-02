import XCTest
@testable import Fil

/// Un serveur hostile, ou quelqu'un qui écrit dans un dossier partagé, choisit les noms. Aucun ne doit faire écrire
/// ni effacer quoi que ce soit hors du dossier que l'utilisateur a choisi (audit de sécurité du 2026-12-01, C1).
@MainActor
final class HostileNameTests: XCTestCase {
    func testLocalNamesNeverLeaveTheirFolder() throws {
        XCTAssertEqual(LocalNaming.safeComponent("../../.zshrc"), "..∕..∕.zshrc")
        XCTAssertEqual(LocalNaming.safeComponent("/etc/passwd"), "∕etc∕passwd")
        XCTAssertEqual(LocalNaming.safeComponent(".."), "Sans nom")
        XCTAssertEqual(LocalNaming.safeComponent("."), "Sans nom")
        XCTAssertEqual(LocalNaming.safeComponent(""), "Sans nom")
        XCTAssertEqual(LocalNaming.safeComponent("fdp\u{202E}exe.pdf"), "fdpexe.pdf", "une marque de sens d'écriture déguise l'extension")
        XCTAssertEqual(LocalNaming.safeComponent("a\u{0}b\nc"), "abc")
        XCTAssertEqual(LocalNaming.safeComponent("rapport été.pdf"), "rapport été.pdf")

        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let inside = folder.appendingPathComponent("dossier", isDirectory: true)
        for name in ["../x", "../../x", "/abs/x", "..", "a/b"] {
            let (final, partial) = try LocalNaming.reserveFile(named: name, in: inside)
            XCTAssertEqual(final.deletingLastPathComponent().standardizedFileURL, inside.standardizedFileURL, name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
            let reserved = try LocalNaming.reserveFolder(named: name, in: inside)
            XCTAssertEqual(reserved.deletingLastPathComponent().standardizedFileURL, inside.standardizedFileURL, name)
        }
        XCTAssertThrowsError(try LocalNaming.confined(folder.appendingPathComponent("../ailleurs"), to: folder))
        XCTAssertNoThrow(try LocalNaming.confined(folder.appendingPathComponent("ici"), to: folder))
    }

    func testListingsDropNamesThatAreNotOneEntry() {
        XCTAssertTrue(RemotePath.isEntryName("photo.jpg"))
        XCTAssertTrue(RemotePath.isEntryName("..photo"))
        for bad in ["", ".", "..", "a/b", "../x", "x\u{0}y"] { XCTAssertFalse(RemotePath.isEntryName(bad), bad) }

        let mega = MegaProvider.files(from: """
            ----  1  2000  2026-11-27T09:00:00  sain.bin
            ----  1  2000  2026-11-27T09:00:00  ../../.zshrc
            d---  -     -  2026-11-27T09:00:00  ..
            """, parent: RemotePath("/Partage"))
        XCTAssertEqual(mega.map(\.name), ["sain.bin"])

        let proton = ProtonDriveProvider.files(from: """
            [{"name": "sain.txt", "type": "file"}, {"name": "../../.zshrc", "type": "file"}, {"name": "..", "type": "folder"}]
            """, parent: RemotePath("/Partage"))
        XCTAssertEqual(proton.map(\.name), ["sain.txt"])
    }

    func testDownloadWithAHostileNameStaysInTheFolder() async throws {
        let parent = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = parent.appendingPathComponent("Téléchargements", isDirectory: true)
        let provider = MockProvider(files: ["/a.txt": "contenu"])
        let queue = TransferQueue()
        let hostile = RemoteFile(name: "../evasion.txt", path: RemotePath("/a.txt"), kind: .file, byteCount: 7)
        _ = queue.download([hostile], via: provider, into: folder)
        await waitUntil("terminé") { queue.items.first?.state == .done }
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("evasion.txt").path))
        let delivered = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(delivered, ["..∕evasion.txt"])
    }

    /// Le pire cas de l'audit : « Modifier » écrasait la cible du nom, puis « Abandonner » effaçait son dossier parent.
    func testEditingAHostileNameNeitherWritesNorDeletesOutside() async throws {
        let parent = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = parent.appendingPathComponent("Edits", isDirectory: true)
        let sentinel = parent.appendingPathComponent("sentinelle.txt")
        try Data("à garder".utf8).write(to: sentinel)

        let coordinator = EditCoordinator(cacheFolder: cache, pollInterval: .milliseconds(15)) { _ in true }
        let provider = MockProvider(files: ["/a.txt": "contenu"])
        let hostile = RemoteFile(name: "../../sentinelle.txt", path: RemotePath("/a.txt"), kind: .file, byteCount: 7)
        XCTAssertNil(coordinator.start(hostile, via: provider))
        await waitUntil("ouvert") { coordinator.sessions.first?.state == .editing }

        let session = try XCTUnwrap(coordinator.sessions.first)
        XCTAssertEqual(session.localURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL, cache.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "à garder")

        coordinator.discard(session.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path), "seul le dossier de la session s'efface")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.localURL.deletingLastPathComponent().path))
    }
}
