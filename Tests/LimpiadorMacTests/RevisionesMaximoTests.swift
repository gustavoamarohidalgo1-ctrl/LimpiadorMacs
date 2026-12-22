import Foundation
import XCTest
@testable import LimpiadorMac

final class RevisionesMaximoTests: XCTestCase {
    private let fecha = Date(timeIntervalSince1970: 1_800_000_000)
    private let base = "/private/tmp/lm-ejemplo"
    private func lote(_ elementos: [Elemento]) -> LoteMaximo {
        LoteMaximo(plan: PlanMaximo.calcular(elementos), visibles: elementos, indice: nil,
                   bloqueos: [], bloqueoGradle: nil)
    }

    func testCargoRespetaRetirosParcialesYExclusionesSinModificarLaSesion() throws {
        var retirada = Elemento(nombre: "caché", detalle: "", consecuencia: "",
            rutas: [URL(fileURLWithPath: base + "/sale")], tamanosRutas: [20_000_000],
            tamano: 20_000_000, categoria: .desarrollo, riesgo: .seguro, seleccionado: true, marcable: true)
        let actual = lote([retirada])
        let pendientes = ["sale/a", "queda/a", "queda/a", "queda/b"].map {
            CompresionLocalMaximo.PendienteCargo(tipo: .cargo, ruta: base + "/" + $0,
                ahorro: 3_000_000, disponibleDesde: fecha)
        }
        let filas = RevisionesMaximo.calcular(lote: actual, visibles: [retirada], cargo: pendientes)
        XCTAssertEqual(filas.count, 1)
        let fila = try XCTUnwrap(filas.first)
        XCTAssertEqual(fila.grupo, .cargo)
        XCTAssertEqual(fila.bytes, 6_000_000)
        XCTAssertEqual(fila.cuando(ahora: fecha), "Volver a analizar")
        XCTAssertEqual(actual.bytesInmediatos, 20_000_000)
        XCTAssertTrue(RevisionesMaximo.calcular(lote: actual, visibles: [retirada], cargo: pendientes, comprimir: false).isEmpty)
        retirada.desmarcadoAMano = true
        XCTAssertEqual(RevisionesMaximo.calcular(lote: lote([retirada]), visibles: [retirada], cargo: pendientes).first?.bytes, 6_000_000)
    }

    func testModuloRequiereAnalisisNuevoInclusoTrasCumplirPlazo() throws {
        let aviso = Elemento(nombre: "Módulos inactivos de Clang y Swift", detalle: "", consecuencia: "",
            rutas: [URL(fileURLWithPath: base + "/archivo.swiftmodule")], tamano: 2_000_000,
            categoria: .sistema, riesgo: .seguro, nivel: .maximo, cambioAnalizado: fecha,
            horasQuieto: 2, requiereReposoMaximo: true)
        let actual = lote([aviso])
        let revision = try XCTUnwrap(RevisionesMaximo.calcular(lote: actual, visibles: [aviso], cargo: []).first)
        XCTAssertEqual(revision.desde, fecha.addingTimeInterval(7200))
        XCTAssertEqual(revision.grupo, .modulos)
        XCTAssertEqual(actual.bytesInmediatos, 0)
        XCTAssertNotNil(RevisionesMaximo.modulosPendientes([aviso], revision: nil, ahora: fecha))
        var excluido = aviso
        excluido.desmarcadoAMano = true
        XCTAssertNil(RevisionesMaximo.modulosPendientes([excluido], revision: nil, ahora: fecha))
        XCTAssertTrue(RevisionesMaximo.calcular(lote: actual, visibles: [aviso], cargo: [], recompilar: false).isEmpty)
    }

    func testClonesRecientesNoSeConfundenConClonesAutorizados() throws {
        let origen = Clonacion.Archivo(ruta: base + "/a", tamano: 2_000_000, modificado: .init(timespec()))
        let copia = Clonacion.Archivo(ruta: base + "/b", tamano: 2_000_000, modificado: .init(timespec()))
        var el = Elemento(nombre: "Unir copias del runtime de Codex (1 archivo)", detalle: "", consecuencia: "",
            rutas: [URL(fileURLWithPath: copia.ruta)], tamano: 2_000_000, ultimoUso: fecha,
            categoria: .duplicados, riesgo: .revisar, accion: .clonar(.init(original: origen, copias: [copia])),
            motivos: [.aviso(Evaluador.iconoActividad, "En uso", "")], dueno: "Codex", nivel: .maximo)
        let actual = lote([el])
        let revision = try XCTUnwrap(RevisionesMaximo.calcular(lote: actual, visibles: [el], cargo: []).first)
        XCTAssertEqual(AreaMaximo.identificar(el), .codex)
        XCTAssertEqual(revision.desde, fecha.addingTimeInterval(3600))
        XCTAssertEqual(actual.bytesInmediatos, 0)
        XCTAssertTrue(RevisionesMaximo.calcular(lote: actual, visibles: [el], cargo: [], saltadas: ["com.openai.codex"]).isEmpty)
        el.motivos.append(.aviso("shield", "Revisar", ""))
        XCTAssertTrue(RevisionesMaximo.calcular(lote: actual, visibles: [el], cargo: []).isEmpty)
    }

    func testRespaldoOLoteInterrumpidoBloqueaInventarioDeCarpetaSuperior() throws {
        let fm = FileManager.default
        let base = Rutas.enHome("lm-recuperacion-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let fecha = Date().addingTimeInterval(15)
        _ = try BorradoVerificado(base, analizado: fecha)
        for nombre in [".limpiador-" + UUID().uuidString, "datos.sqlite.limpiadormac-respaldo"] {
            let entrada = base.appendingPathComponent(nombre)
            try Data([1, 2, 3]).write(to: entrada)
            XCTAssertThrowsError(try BorradoVerificado(base, analizado: fecha))
            XCTAssertEqual(try Data(contentsOf: entrada), Data([1, 2, 3]))
            try fm.removeItem(at: entrada)
        }
    }

    func testReaperturaSoloPuedeOmitirsePorEleccionYConExito() {
        let ids: Set<String> = ["com.brave.browser", "com.openai.codex", "com.apple.music"]
        XCTAssertTrue(ReaperturaMaximo.omitir("com.brave.Browser", elegidas: ids, interrumpida: false))
        XCTAssertTrue(ReaperturaMaximo.omitir("com.openai.codex", elegidas: ids, interrumpida: false))
        XCTAssertFalse(ReaperturaMaximo.omitir("com.openai.chat", elegidas: ids, interrumpida: false))
        XCTAssertFalse(ReaperturaMaximo.omitir("com.apple.music", elegidas: ids, interrumpida: false))
        for id in ids {
            XCTAssertFalse(ReaperturaMaximo.omitir(id, elegidas: ids, interrumpida: true))
            XCTAssertFalse(ReaperturaMaximo.omitir(id, elegidas: [], interrumpida: false))
        }
    }
}
