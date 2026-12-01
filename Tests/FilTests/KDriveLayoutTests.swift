import XCTest
@testable import Fil

final class KDriveLayoutTests: XCTestCase {
    func testBaseFoldersAreOnlyAtTheDriveRoot() {
        XCTAssertTrue(KDriveLayout.isBaseFolder(RemotePath("/Common documents")))
        XCTAssertTrue(KDriveLayout.isBaseFolder(RemotePath("/Private")))
        XCTAssertTrue(KDriveLayout.isBaseFolder(RemotePath("/Shared")))
        XCTAssertFalse(KDriveLayout.isBaseFolder(RemotePath("/Common documents/Équipe")))
        XCTAssertFalse(KDriveLayout.isBaseFolder(RemotePath("/Photos/Private")))
        XCTAssertFalse(KDriveLayout.isBaseFolder(.root))
    }

    func testRefusedWritesSayWhereToDrop() throws {
        let atRoot = try XCTUnwrap(KDriveLayout.refusedWrite(in: .root))
        XCTAssertTrue(atRoot.contains("Common documents"))
        let inBase = try XCTUnwrap(KDriveLayout.refusedWrite(in: RemotePath("/Common documents")))
        XCTAssertTrue(inBase.contains("crée d'abord un dossier"))
        XCTAssertNil(KDriveLayout.refusedWrite(in: RemotePath("/Common documents/Équipe")))
    }

    /// Refusé avant toute requête : l'adresse ne répond pas, et rien ne doit partir.
    func testKDriveBaseFoldersAreNeitherRenamedNorDeleted() async throws {
        let kdrive = WebDAVProvider(connection: RemoteConnection(host: "123456", protocol: .kdrive, username: "moi@exemple.fr"), password: "x", root: URL(string: "https://kdrive.invalid")!)
        let common = RemoteFile(name: "Common documents", path: RemotePath("/Common documents"), kind: .directory)
        for attempt in [
            { try await kdrive.delete(common) },
            { try await kdrive.move(common.path, to: RemotePath("/Documents communs")) }
        ] as [() async throws -> Void] {
            do {
                try await attempt()
                XCTFail("un dossier de base de kDrive ne change pas")
            } catch {
                guard case .server(let reason) = error as? ProviderError else { return XCTFail("\(error)") }
                XCTAssertTrue(reason.contains("dossier de base de kDrive"))
            }
        }
    }

    /// La racine WebDAV choisie est déjà « Common documents » : ses dossiers ne sont pas des dossiers de base.
    func testRootPathCountsTowardsTheDrivePath() async throws {
        let kdrive = WebDAVProvider(connection: RemoteConnection(host: "123456", protocol: .kdrive, username: "moi@exemple.fr"), password: "x", root: URL(string: "https://kdrive.invalid/Common%20documents")!)
        do {
            try await kdrive.delete(RemoteFile(name: "Shared", path: RemotePath("/Shared"), kind: .directory))
            XCTFail("l'adresse ne répond pas : la suppression devait partir et échouer en route")
        } catch {
            if case .server(let reason) = error as? ProviderError { XCTAssertFalse(reason.contains("dossier de base"), reason) }
        }
    }

    func testPlainWebDAVKeepsItsFolders() async throws {
        let webdav = WebDAVProvider(connection: RemoteConnection(host: "dav.invalid", protocol: .webdav, username: "moi"), password: "x", root: URL(string: "https://dav.invalid")!)
        do {
            try await webdav.delete(RemoteFile(name: "Shared", path: RemotePath("/Shared"), kind: .directory))
            XCTFail("l'adresse ne répond pas")
        } catch {
            if case .server(let reason) = error as? ProviderError { XCTAssertFalse(reason.contains("kDrive"), reason) }
        }
    }
}
