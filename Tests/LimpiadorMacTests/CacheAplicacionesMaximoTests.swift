import Foundation
import XCTest
@testable import LimpiadorMac

final class CacheAplicacionesMaximoTests: XCTestCase {
    private func cache(_ rutas: [String]) -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: rutas.map(Rutas.enHome),
                 categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
    }

    func testAdmiteBundlesYPerfilesDeAppsCerradas() {
        for ruta in [
            "Caches/com.example.Editor", "Caches/com.apple.helpd", "Caches/Codex",
            "Application Support/Code/CachedData", "Application Support/Slack/GPUCache",
            "Application Support/BraveSoftware/Brave-Browser/Default/adblock_cache",
            "Application Support/BraveSoftware/Brave-Browser-Beta/Profile 3/GPUCache",
            "Caches/BraveSoftware/Brave-Browser/Guest Profile/Cache",
            "Application Support/Google/Chrome/Profile 1/Code Cache",
            "Application Support/Microsoft Edge/Default/DawnCache",
            "Containers/com.example.Editor/Data/Library/Caches",
            "Group Containers/group.com.example.Editor/Library/Caches"
        ] {
            let el = cache(["Library/" + ruta])
            XCTAssertTrue(CacheAplicacionesMaximo.cacheConocida(el.rutaPrincipal), ruta)
            XCTAssertTrue(CacheAplicacionesMaximo.admite(el), ruta)
        }
    }

    func testNoAdmiteUnaRutaAjenaEnUnGrupoNiDatosDePerfil() {
        let base = "Library/Application Support/Google/Chrome/"
        for ruta in ["Documents/Cache", "Library/Caches", "Library/Caches/Desconocida",
                     "Library/Caches/com.apple.noIdentificada", "Library/Caches/org.example.Editor.ShipIt",
                     "Library/Application Support/Documentos/Cache", "Library/Caches/com.example.App/../Cache",
                     "Library/Containers/com.example.Editor/Data/tmp", base + "Profile X/Cache",
                     base + "Default", base + "Default/Service Worker/CacheStorage", base + "Default/Service Worker/Cache",
                     base + "Default/Local Storage", base + "Default/IndexedDB/Cache", base + "Default/Cookies"] {
            XCTAssertFalse(CacheAplicacionesMaximo.admite(cache(["Library/Caches/com.example.Editor", ruta])), ruta)
        }
        var el = cache(["Library/Application Support/Editor De Prueba/Code Cache"])
        XCTAssertFalse(CacheAplicacionesMaximo.admite(el))
        el.enUso = .app(nombre: "Editor De Prueba", claves: ["Editor De Prueba", "org.example.Editor"])
        XCTAssertTrue(CacheAplicacionesMaximo.admite(el))
        el.riesgo = .revisar
        XCTAssertFalse(CacheAplicacionesMaximo.admite(el))
    }

    func testRechazaEnlacesRoturasDeRutaEHistorialAunqueElNombreSeaValido() throws {
        let fm = FileManager.default
        let temporal = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporal) }
        let casa = URL(fileURLWithPath: Rutas.real(temporal))
        let app = casa.appendingPathComponent("Library/Caches/com.example.Editor")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        func permite(_ url: URL) -> Bool { CacheAplicacionesMaximo.reconocer(url, en: casa, claves: []) }
        XCTAssertTrue(permite(app))
        try fm.createDirectory(at: app.appendingPathComponent("LocalHistory"), withIntermediateDirectories: true)
        XCTAssertFalse(permite(app))
        let enlace = casa.appendingPathComponent("Library/Application Support")
        try fm.createSymbolicLink(at: enlace, withDestinationURL: app)
        XCTAssertFalse(permite(enlace.appendingPathComponent("Code/Cache")))
        let roto = casa.appendingPathComponent("Library/Caches/com.example.Otra")
        try fm.createSymbolicLink(at: roto, withDestinationURL: casa.appendingPathComponent("ausente"))
        XCTAssertFalse(permite(roto))
    }
}
