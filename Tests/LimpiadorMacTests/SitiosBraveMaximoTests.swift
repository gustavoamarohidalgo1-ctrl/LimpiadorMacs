import Foundation
import XCTest
@testable import LimpiadorMac

final class SitiosBraveMaximoTests: XCTestCase {
    private let fm = FileManager.default

    private func entorno() throws -> URL {
        let temporal = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporal, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: temporal) }
        return URL(fileURLWithPath: Rutas.real(temporal))
    }

    private func campo(_ numero: UInt8, _ texto: String) -> Data {
        let bytes = Data(texto.utf8)
        return Data([(numero << 3) | 2, UInt8(bytes.count)]) + bytes
    }

    func testSoloAceptaOrigenesWebEnCamposDePrimerNivel() {
        let indice = campo(1, "https://desconocido.example") + campo(2, "https://UNO.example:443/")
            + campo(3, "https://uno.example/")
        XCTAssertEqual(InventarioSitiosBrave.origen(indice), "https://uno.example")
        XCTAssertEqual(InventarioSitiosBrave.origen(campo(3, "http://localhost:8080/")), "http://localhost:8080")
        XCTAssertNil(InventarioSitiosBrave.origen(campo(1, "https://uno.example")))
        XCTAssertNil(InventarioSitiosBrave.origen(campo(2, "https://uno.example") + campo(3, "https://dos.example")))
        XCTAssertNil(InventarioSitiosBrave.origen(indice + campo(3, "https://uno.example")))
        XCTAssertNil(InventarioSitiosBrave.origen(indice.dropLast()))
        XCTAssertNil(InventarioSitiosBrave.origen(indice + Data(repeating: 0xff, count: 11)))
        XCTAssertNil(InventarioSitiosBrave.origen(indice + Data(repeating: 0, count: 262_145)))
        for sitio in ["https://usuario@uno.example/", "chrome-extension://extension", "https://uno.example/ruta",
                      "https://uno.example/?token", "https://uno.example/^0https://dos.example", "https://uno.example:70000"] {
            XCTAssertNil(InventarioSitiosBrave.origen(campo(3, sitio)))
        }
    }

    func testAgregaPorPerfilYOrigenSinSeguirEnlacesNiIncluirOtrasBases() throws {
        let base = try entorno()
        let perfil = base.appendingPathComponent("Brave-Browser/Default")
        let cubos = perfil.appendingPathComponent("Service Worker/CacheStorage")
        let a = cubos.appendingPathComponent(String(repeating: "a", count: 40))
        let b = perfil.appendingPathComponent("WebStorage/2/CacheStorage")
        let c = base.appendingPathComponent("Brave-Browser/Profile 1/WebStorage/4/CacheStorage")
        let d = perfil.appendingPathComponent("WebStorage/3/CacheStorage")
        let ajena = perfil.appendingPathComponent("WebStorage/2/IndexedDB")
        let indice = campo(3, "https://uno.example")
        for carpeta in [a, b, c, d, ajena] {
            try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try Data(repeating: 0x20, count: 8192).write(to: carpeta.appendingPathComponent("datos"))
            if carpeta != d { try indice.write(to: carpeta.appendingPathComponent("index.txt")) }
        }
        try fm.createSymbolicLink(at: cubos.appendingPathComponent(String(repeating: "b", count: 40)),
                                  withDestinationURL: ajena)
        try fm.createSymbolicLink(at: d.appendingPathComponent("index.txt"),
                                  withDestinationURL: ajena.appendingPathComponent("index.txt"))
        let inventario = InventarioSitiosBrave.medir(en: base)
        XCTAssertFalse(inventario.parcial)
        XCTAssertEqual(inventario.filas.count, 3)
        let porSitio = Dictionary(uniqueKeysWithValues: inventario.filas.map { ($0.id, $0.bytes) })
        XCTAssertEqual(porSitio[.init(perfil: "Principal", origen: "https://uno.example")],
                       Tamanos.recorriendo(a.path) + Tamanos.recorriendo(b.path))
        XCTAssertEqual(porSitio[.init(perfil: "Perfil 1", origen: "https://uno.example")], Tamanos.recorriendo(c.path))
        XCTAssertEqual(porSitio[.init(perfil: "Principal", origen: nil)], Tamanos.recorriendo(d.path))
        XCTAssertEqual(try Data(contentsOf: a.appendingPathComponent("index.txt")), indice)
    }

    func testNingunCanalDeBraveAdmiteDatosDeSitiosComoCacheInterna() {
        let base = Rutas.enHome("Library/Application Support/BraveSoftware")
        for canal in ["Brave-Browser", "Brave-Browser-Beta", "Brave-Browser-Nightly"] {
            let perfil = base.appendingPathComponent(canal + "/Profile 1")
            XCTAssertTrue(CachesMaximo200.admiteInterna(perfil.appendingPathComponent("Code Cache").path))
            for relativa in ["WebStorage/1/CacheStorage", "Service Worker/CacheStorage", "Service Worker/ScriptCache",
                             "IndexedDB/Cache", "Cookies", "Sessions", "Local Storage/Code Cache"] {
                XCTAssertFalse(CachesMaximo200.admiteInterna(perfil.appendingPathComponent(relativa).path))
            }
        }
    }

    func testRuntimeCodexExcluyeCarpetasProtegidasYDetectaReemplazosConLaMismaFecha() throws {
        let casa = try entorno()
        let principal = ".cache/codex-runtimes/codex-primary-runtime/dependencies"
        let modulos = "Library/Application Support/Codex/artifact-sessions/runtime-generations/generation-a/runtime/node_modules"
        let bytes = Data(repeating: 0x47, count: 1_048_576)
        let fecha = Date(timeIntervalSince1970: 1_620_000_000)
        for ruta in [principal, modulos, modulos + "/LocalHistory", modulos + "/.ssh"] {
            let carpeta = casa.appendingPathComponent(ruta)
            try fm.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let fichero = carpeta.appendingPathComponent("modulo.wasm")
            try bytes.write(to: fichero)
            try fm.setAttributes([.modificationDate: fecha], ofItemAtPath: fichero.path)
        }
        let el = try XCTUnwrap(Escaner().copiasDelRuntimeCodex(en: casa, procesos: Procesos()).first)
        guard case .clonar(let grupo) = el.accion else { return XCTFail("Se esperaba una clonación de Codex") }
        XCTAssertEqual(grupo.original.ruta, casa.appendingPathComponent(principal + "/modulo.wasm").path)
        XCTAssertEqual(grupo.todasLasCopias.map(\.ruta), [casa.appendingPathComponent(modulos + "/modulo.wasm").path])
        for archivo in [grupo.original] + grupo.todasLasCopias {
            let inicial = try XCTUnwrap(Compresor.EstadoArchivo(ruta: archivo.ruta))
            XCTAssertTrue(archivo.admite(inicial))
            try bytes.write(to: URL(fileURLWithPath: archivo.ruta), options: .atomic)
            try fm.setAttributes([.modificationDate: fecha], ofItemAtPath: archivo.ruta)
            let reemplazo = try XCTUnwrap(Compresor.EstadoArchivo(ruta: archivo.ruta))
            XCTAssertEqual(inicial.tamano, reemplazo.tamano)
            XCTAssertEqual(inicial.modificado, reemplazo.modificado)
            XCTAssertFalse(archivo.admite(reemplazo))
        }
    }
}
