import Foundation
import XCTest
@testable import LimpiadorMac

final class EvidenciaMaximoTests: XCTestCase {
    private let fm = FileManager.default

    private func temporal() throws -> URL {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Solo se ejecuta con un directorio personal temporal de prueba.")
        }
        let base = Rutas.enHome("Library/Caches/prueba-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }

    private func elemento(_ rutas: [URL]) -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: rutas,
                 tamanosRutas: Array(repeating: 4096, count: rutas.count),
                 tamano: Int64(4096 * rutas.count), categoria: .cachesApps, riesgo: .seguro,
                 seleccionado: true, marcable: true)
    }

    func testConservaArbolEnteroConSesionOAplicacionAnidada() throws {
        for tipo in ["Sessions", "IndexedDB", "Local Storage", "History", "Auxiliar.app",
                     "Motor.Framework", "Helper.xpc", "Equipo.xctoolchain", "Pruebas.xcworkspace"] {
            let base = try temporal()
            let sub = base.appendingPathComponent("nivel/otro/" + tipo)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            let archivo = sub.appendingPathComponent("intacto")
            let cache = base.appendingPathComponent("cache")
            try Data([1]).write(to: archivo)
            try Data([2]).write(to: cache)
            let el = elemento([base])
            let resultado = ejecutar([el])
            XCTAssertEqual(resultado.evidencias[el.id]?.estado, .omitido)
            XCTAssertEqual(try Data(contentsOf: archivo), Data([1]))
            XCTAssertEqual(try Data(contentsOf: cache), Data([2]))
        }
    }

    func testElBotonDescartaRutasInterioresDeComponentesAunqueSeAnuncienComoCache() throws {
        let base = try temporal()
        for nombre in ["B.app", "B.appex", "B.XCFramework", "B.bundle", "B.sdk", "B.xcodeproj"] {
            let url = base.appendingPathComponent(nombre + "/Cache/archivo")
            XCTAssertTrue(BorradoVerificado.dentroDeAplicacion(url))
            XCTAssertFalse(MaximoDirecto.admite(elemento([url])))
        }
        XCTAssertFalse(BorradoVerificado.dentroDeAplicacion(base.appendingPathComponent("archivo.sdk.json")))
    }

    private func ejecutar(_ lista: [Elemento], cancelado: Bool = false, meta: Bool = false) -> ResultadoLimpieza {
        let anterior = Historial.registroActivo
        Historial.registroActivo = false
        defer { Historial.registroActivo = anterior }
        return Limpiador.limpiar(lista, modo: .definitivo, maximo: true, progreso: { _, _ in },
                                cancelado: { cancelado }, continuarMaximo: { _ in !meta },
                                capturar: { Procesos() })
    }

    func testNombresIgualesConResultadosDiferentes() throws {
        let base = try temporal()
        let archivo = base.appendingPathComponent("archivo")
        try Data(repeating: 1, count: 4096).write(to: archivo)
        let a = elemento([archivo])
        let b = elemento([base.appendingPathComponent("ausente")])
        var c = elemento([base.appendingPathComponent("excluido")])
        c.desmarcadoAMano = true
        let r = ejecutar([a, b, c])
        let borrado = try XCTUnwrap(r.evidencias[a.id])
        XCTAssertEqual(borrado.estado, .eliminado)
        XCTAssertEqual(borrado.rutas, [archivo.path])
        XCTAssertEqual(borrado.bytes, 4096)
        XCTAssertTrue(borrado.motivo.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: archivo.path))
        for id in [b.id, c.id] {
            let omitido = try XCTUnwrap(r.evidencias[id])
            XCTAssertEqual(omitido.estado, .omitido)
            XCTAssertFalse(omitido.motivo.isEmpty)
            XCTAssertTrue(omitido.rutas.isEmpty)
            XCTAssertEqual(omitido.bytes, 0)
        }
        XCTAssertNotEqual(r.evidencias[b.id]?.motivo, r.evidencias[c.id]?.motivo)
    }

    func testParcialSoloAcreditaRutasRealmenteBorradas() throws {
        let base = try temporal()
        let archivo = base.appendingPathComponent("cache.tmp")
        let protegido = base.appendingPathComponent("firma.p12")
        try Data(repeating: 1, count: 4096).write(to: archivo)
        try Data([1]).write(to: protegido)
        let parcial = elemento([archivo, protegido])
        let error = elemento([protegido])
        let r = ejecutar([parcial, error])
        let fila = try XCTUnwrap(r.evidencias[parcial.id])
        XCTAssertEqual(fila.estado, .parcial)
        XCTAssertEqual(fila.rutas, [archivo.path])
        XCTAssertEqual(fila.bytes, 4096)
        XCTAssertFalse(fila.motivo.isEmpty)
        XCTAssertEqual(r.evidencias[error.id]?.estado, .error)
        XCTAssertTrue(fm.fileExists(atPath: protegido.path))
        XCTAssertFalse(fm.fileExists(atPath: archivo.path))
    }

    func testUnaParadaAntesDelInicioNoGeneraEvidencia() throws {
        let base = try temporal()
        let el = elemento([base])
        XCTAssertTrue(ejecutar([el], cancelado: true).evidencias.isEmpty)
        XCTAssertTrue(ejecutar([el], meta: true).evidencias.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: base.path))
    }

    func testCompresionSinArchivosNoAcreditaAhorro() throws {
        let base = try temporal()
        var el = elemento([base])
        el.accion = .comprimir(.init(raices: [base.path], minDias: 1))
        el.prevision = PrevisionCompresion([], ocupan: 0)
        let fila = try XCTUnwrap(ejecutar([el]).evidencias[el.id])
        XCTAssertEqual(fila.estado, .omitido)
        XCTAssertEqual(fila.bytes, 0)
        XCTAssertTrue(fila.rutas.isEmpty)
        XCTAssertFalse(fila.motivo.isEmpty)
    }

    func testTemporalesSoloSeAnotanAlConfirmarSuRetirada() throws {
        let base = try temporal()
        let prefijo = ".com.prueba.temporales."
        let ruta = base.appendingPathComponent(prefijo + "ABCDEF")
        try Data(repeating: 2, count: 4096).write(to: ruta)
        let lista = TemporalesSueltos.listar(en: base.path, prefijo: prefijo, minHoras: 0, abiertos: ArchivosAbiertos())
        var rutas = [String]()
        let r = Limpiador.borrarSueltos(en: base.path, prefijo: prefijo, minHoras: 0, inventario: lista.viejos,
                                        alEliminar: { rutas.append($0) }, abiertos: { ArchivosAbiertos() })
        XCTAssertEqual(r.borrados, 1)
        XCTAssertEqual(rutas, [ruta.path])
    }
}
