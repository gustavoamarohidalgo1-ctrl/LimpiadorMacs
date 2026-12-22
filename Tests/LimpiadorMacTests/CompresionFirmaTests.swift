import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CompresionFirmaTests: XCTestCase {
    private let fm = FileManager.default

    // Solo dos carpetas de prueba en el mismo volumen APFS. Ningún paquete instalado.
    private func entorno(_ prueba: (String, String, String, Compresor.EstadoArchivo) throws -> Void) throws {
        let raiz = Rutas.enHome("lm-firma-" + UUID().uuidString).path
        try fm.createDirectory(atPath: raiz, withIntermediateDirectories: false)
        defer { try? fm.removeItem(atPath: raiz) }
        let app = raiz + "/origen", clon = raiz + "/temporal", sufijo = "/Contents/recurso.js"
        for dir in [app, clon] {
            try fm.createDirectory(atPath: dir + "/Contents", withIntermediateDirectories: true)
        }
        try Data(repeating: 65, count: 131_072).write(to: URL(fileURLWithPath: app + sufijo))
        XCTAssertEqual(clonefile(app + sufijo, clon + sufijo, UInt32(CLONE_NOFOLLOW)), 0)
        let previo = try XCTUnwrap(Compresor.EstadoArchivo(ruta: app + sufijo))
        try prueba(app, clon, sufijo, previo)
    }

    func testEsperaAcotadaSinRetirarCopiaYCancelacion() throws {
        try entorno { app, clon, sufijo, previo in
            let ruta = app + sufijo
            func esperas(_ excluir: Set<String>, cancelar: Int = 100) -> Int {
                var n = 0
                Compresor.esperarClonDeFirma(app: app, clones: [clon], autorizados: [ruta: previo],
                                             excluir: excluir, cancelado: { n >= cancelar }, pausa: { n += 1 })
                return n
            }
            XCTAssertEqual(esperas([]), 10)
            XCTAssertEqual(esperas([], cancelar: 2), 2)
            XCTAssertEqual(esperas([ruta]), 0)
            XCTAssertEqual(Privado.consultar(ruta)?.copias, 2)
            XCTAssertTrue(fm.fileExists(atPath: clon + sufijo))
            let otra = clon + "/ajena.js"
            XCTAssertEqual(clonefile(ruta, otra, UInt32(CLONE_NOFOLLOW)), 0)
            XCTAssertEqual(esperas([]), 0)
            XCTAssertTrue(fm.fileExists(atPath: otra))
        }
    }

    func testSeLiberaElClonYSeVuelveAValidarSoloElArchivoPrevisto() throws {
        try entorno { app, clon, sufijo, previo in
            let ruta = app + sufijo
            let autorizados = [ruta: previo]
            let c = Compresion(raices: [app], minDias: 0, apps: true, ignorarCtime: true)
            func buscar() -> Compresor.Busqueda {
                Compresor.buscar(c, abiertos: ArchivosAbiertos(), autorizados: autorizados)
            }
            XCTAssertEqual(buscar().compartidos, 1)
            XCTAssertTrue(buscar().candidatos.isEmpty)
            var veces = 0
            Compresor.esperarClonDeFirma(app: app, clones: [clon], autorizados: autorizados, excluir: [],
                                         cancelado: { false }, pausa: {
                veces += 1
                if veces == 1 { XCTAssertEqual(unlink(clon + sufijo), 0) }
            })
            XCTAssertEqual(veces, 1)
            let datos = Data(repeating: 66, count: 131_072)
            try datos.write(to: URL(fileURLWithPath: app + "/Contents/nuevo.js"))
            let vigentes = buscar().candidatos
            XCTAssertEqual(vigentes.map(\.ruta), [ruta])
            let candidato = try XCTUnwrap(vigentes.first)
            XCTAssertTrue(candidato.conservaBloquesPrivados(en: ruta))
            XCTAssertEqual(clonefile(ruta, clon + sufijo, UInt32(CLONE_NOFOLLOW)), 0)
            XCTAssertFalse(candidato.conservaBloquesPrivados(en: ruta))
            try datos.write(to: URL(fileURLWithPath: ruta), options: .atomic)
            XCTAssertTrue(buscar().candidatos.isEmpty)
            XCTAssertEqual(buscar().cambiaronDesdeAnalisis, 1)
        }
    }

    func testAvisoDistingueArchivosCompartidosCambiadosYEnUso() {
        var resultado = Compresor.Resultado()
        XCTAssertNil(resultado.omisionesApp)
        resultado.compartidos = 15
        resultado.cambiaron = 2
        resultado.abiertos = 3
        XCTAssertTrue(resultado.omisionesApp?.contains("compartidos") == true)
        XCTAssertTrue(resultado.omisionesApp?.contains("cambios desde el análisis (2)") == true)
        XCTAssertTrue(resultado.omisionesApp?.contains("en uso (3)") == true)
        XCTAssertEqual(resultado.ahorro, 0)
    }

    func testUnionDeAppExigeTodasLasReferenciasYSoloSumaUnaVez() throws {
        try entorno { app, clon, sufijo, previo in
            let archivo = app + sufijo, segunda = clon + sufijo
            let copia = try XCTUnwrap(Compresor.EstadoArchivo(ruta: segunda))
            XCTAssertTrue(Clonador.destinosDeApp([(archivo, previo)]).isEmpty)
            XCTAssertTrue(Clonador.destinosDeApp([(archivo, previo), (archivo, previo)]).isEmpty)
            let grupo = [(archivo, previo), (segunda, copia)]
            let validos = Clonador.destinosDeApp(grupo)
            XCTAssertEqual(validos.count, 2)
            XCTAssertEqual(validos.values.reduce(0, +), previo.ocupa)
            let ajena = clon + "/ajena.js"
            XCTAssertEqual(clonefile(archivo, ajena, UInt32(CLONE_NOFOLLOW)), 0)
            XCTAssertTrue(Clonador.destinosDeApp(grupo).isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: ajena))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: ajena)), Data(repeating: 65, count: 131_072))
        }
    }
}
