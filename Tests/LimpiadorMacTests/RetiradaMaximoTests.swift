import Foundation
import XCTest
@testable import LimpiadorMac

final class RetiradaMaximoTests: XCTestCase {
    // Las pruebas sobre programas utilizan inventarios en memoria. No leen ni retiran los binarios del Mac.
    private func anterior(_ nombre: String = "agy.1234.old") -> Elemento {
        var el = Elemento(nombre: "Versión anterior de agy", detalle: "", consecuencia: "",
                         rutas: [Rutas.enHome(".local/bin/" + nombre)], tamano: 110_000_000,
                         categoria: .desarrollo, riesgo: .revisar, nivel: .nunca,
                         cambioAnalizado: .distantPast)
        el.oportunidad = .ejecutable(Data([1]), rutasPATH: [])
        return el
    }

    func testLosProgramasSeConservanTambienSiSeMarcaronAntes() {
        for nombre in ["agy", "agy.1234.old", "opencode-cli", "programa"] {
            var el = anterior(nombre)
            el.marcable = true
            el.seleccionado = true
            el.riesgo = .seguro
            el.nivel = .maximo
            XCTAssertFalse(MaximoDirecto.admite(el))
            XCTAssertTrue(AlternativasMaximo.fuentesCargo([el], vetos: .init(raices: [])).isEmpty)
        }
    }

    func testNoSeComprimenAppsHerramientasNiEntornosInstalados() {
        for ruta in ["/Applications/Prueba.app", Rutas.enHome("Applications/Editor.app").path,
                     "/Library/Developer/CommandLineTools", Rutas.enHome(".cache/codex-runtimes").path] {
            var el = Elemento(nombre: "Compresión", detalle: "", consecuencia: "",
                              rutas: [URL(fileURLWithPath: ruta)], tamano: 100,
                              categoria: .desarrollo, riesgo: .seguro, seleccionado: true, marcable: true)
            el.prevision = PrevisionCompresion([.init(ruta: ruta, ahorro: 10)], ocupan: 100)
            el.accion = .comprimir(.init(raices: [ruta], minDias: 1, apps: ruta.hasSuffix(".app")))
            XCTAssertFalse(MaximoDirecto.admite(el), ruta)
            let lote = MaximoDirecto.lote(visibles: [el], indice: nil, sesion: .init(), deficit: 50)
            XCTAssertTrue(lote.usuario.isEmpty)
        }
    }

    func testSoloFuentesDuplicadasDeCargoConCopiaYSinExclusiones() {
        let fuente = Rutas.enHome(".cargo/registry/src/index.crates.io-0123456789abcdef/prueba-1.0.0")
        let copia = Rutas.enHome(".cargo/registry/cache/index.crates.io-0123456789abcdef/prueba-1.0.0.crate")
        var el = Elemento(nombre: "Cargo", detalle: "", consecuencia: "", rutas: [fuente], tamano: 42,
                          categoria: .desarrollo, riesgo: .revisar, nivel: .nunca)
        el.oportunidad = .cargo(Data())
        XCTAssertTrue(AlternativasMaximo.fuentesCargo([el], vetos: .init(raices: [])).isEmpty)
        el.copiasExigidas = [.init(ruta: copia.path, de: fuente.path, tamano: 2, huella: "prueba")]
        XCTAssertEqual(AlternativasMaximo.fuentesCargo([el, el], vetos: .init(raices: [])).map(\.id), [el.id])
        let veto = ReservasMaximo(raices: [fuente.deletingLastPathComponent().path])
        XCTAssertTrue(AlternativasMaximo.fuentesCargo([el], vetos: veto).isEmpty)
        el.desmarcadoAMano = true
        XCTAssertTrue(AlternativasMaximo.fuentesCargo([el], vetos: .init(raices: [])).isEmpty)
    }

    func testPaqueteAnidadoImpideBorrarLaCacheCompleta() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let raiz = Rutas.enHome("Library/Caches/com.prueba." + UUID().uuidString)
        let app = raiz.appendingPathComponent("Versiones/Ejemplo.APP/Contents")
        let vecino = raiz.appendingPathComponent("datos.tmp")
        let fm = FileManager.default
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: raiz) }
        try Data([1, 2, 3]).write(to: vecino)
        XCTAssertTrue(BorradoVerificado.dentroDeAplicacion(app))
        XCTAssertThrowsError(try BorradoVerificado(raiz, analizado: .distantFuture, protegerApps: true)) {
            XCTAssertEqual($0 as? BorradoVerificado.Fallo, .protegida)
        }
        XCTAssertTrue(fm.fileExists(atPath: vecino.path))
        XCTAssertTrue(fm.fileExists(atPath: app.path))
    }

    func testOpenCodeExigeVersionYArquitecturaLocales() {
        #if arch(arm64)
        let cpu = "arm64"
        #else
        let cpu = "x64"
        #endif
        func admite(_ version: String) -> Bool {
            let url = Rutas.enHome("Library/Application Support/ai.opencode.desktop/cli/" + version + "/opencode-cli")
            return OportunidadesMaximo.esAnterior(url, nombre: "Versión anterior de OpenCode CLI")
        }
        XCTAssertTrue(admite("2.5.1-" + cpu))
        for version in ["actual", "2.5-" + cpu, "2.5.1-otra", "2.5.1-" + cpu + "/extra"] {
            XCTAssertFalse(admite(version))
        }
    }
}
