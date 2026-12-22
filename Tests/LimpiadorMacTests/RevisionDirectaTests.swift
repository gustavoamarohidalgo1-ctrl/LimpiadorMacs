import Foundation
import XCTest
@testable import LimpiadorMac

final class RevisionDirectaTests: XCTestCase {
    private func cache(_ nombre: String) -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: [Rutas.enHome("Library/Caches/" + nombre)],
            tamanosRutas: [5_000_000], tamano: 5_000_000, categoria: .cachesApps, riesgo: .seguro,
            seleccionado: true, marcable: true)
    }

    private func directo(_ lista: [Elemento]) -> LoteMaximo {
        MaximoDirecto.lote(visibles: lista, indice: nil, sesion: .init(), deficit: 1)
    }

    func testSoloElTiempoVisibleSinPausaAutorizaElInicio() {
        var oculta = EsperaDeRevision()
        for _ in 0..<100 { oculta.avanzar(visible: false) }
        XCTAssertEqual(oculta.segundos, 10)
        XCTAssertFalse(oculta.lista)
        var espera = EsperaDeRevision()
        XCTAssertEqual(espera.segundos, 10)
        for _ in 0..<4 { espera.avanzar() }
        espera.alternarPausa()
        for _ in 0..<120 { espera.avanzar() }
        XCTAssertEqual(espera.segundos, 9)
        XCTAssertFalse(espera.lista)
        espera.alternarPausa()
        for _ in 0..<35 { espera.avanzar() }
        XCTAssertFalse(espera.lista)
        espera.avanzar()
        XCTAssertTrue(espera.lista)
    }

    func testCancelarEsDefinitivoInclusoDuranteLaPausa() {
        var espera = EsperaDeRevision()
        espera.alternarPausa()
        espera.cancelar()
        espera.alternarPausa()
        for _ in 0..<100 { espera.avanzar() }
        XCTAssertTrue(espera.cancelada)
        XCTAssertFalse(espera.lista)
    }

    func testLaListaRespetaElLoteIncluidasExclusionesYPermisos() throws {
        let apta = cache("com.apple.helpd")
        var excluida = cache("com.apple.Safari")
        excluida.desmarcadoAMano = true
        var app = cache("com.prueba.Editor")
        app.categoria = .apps
        let lote = directo([apta, excluida, app])
        let plan = RevisionDirecta(lote: lote, fuentes: [])
        XCTAssertEqual(plan.filas.map(\.id), [apta.id])
        XCTAssertEqual(plan.estimado, lote.bytesInmediatos)
        let fila = try XCTUnwrap(plan.filas.first)
        XCTAssertEqual(fila.rutas, apta.rutas.map(\.path))
        XCTAssertEqual(fila.tamano, apta.tamano)
        XCTAssertNil(fila.resultado)
        XCTAssertEqual(fila.previsto, lote.bytesInmediatos)
    }

    func testNombresDuplicadosYRevalidacionSeComparanPorIdentidad() throws {
        let a = cache("com.apple.helpd"), b = cache("com.apple.Safari")
        let extra = cache("Codex")
        var plan = RevisionDirecta(lote: directo([a, b]), fuentes: [])
        let previsto = plan.estimado
        plan.incorporar([extra, extra, a])
        let datos: [UUID: EvidenciaMaximo] = [
            a.id: .init(estado: .eliminado, motivo: "", rutas: [a.rutaPrincipal.path], bytes: 42),
            extra.id: .init(estado: .parcial, motivo: "Archivo abierto", rutas: [], bytes: 0)
        ]
        plan.conciliar(lote: [a, extra], evidencias: datos, parada: nil)
        XCTAssertEqual(plan.estimado, previsto)
        XCTAssertEqual(plan.filas.count, 3)
        let eliminada = try XCTUnwrap(plan.filas.first { $0.id == a.id }?.resultado)
        XCTAssertEqual(eliminada.estado, .eliminado)
        XCTAssertEqual(eliminada.bytes, 42)
        let omitida = try XCTUnwrap(plan.filas.first { $0.id == b.id }?.resultado)
        XCTAssertEqual(omitida.estado, .omitido)
        XCTAssertFalse(omitida.motivo.isEmpty)
        XCTAssertTrue(omitida.rutas.isEmpty)
        XCTAssertEqual(plan.filas.last?.resultado?.estado, .parcial)
        XCTAssertTrue(plan.filas.last?.adicional == true)
    }

    func testUnaParadaNoConviertePrevisionesEnBorrados() {
        let a = cache("com.apple.helpd")
        let fuente = cache("com.prueba.paquete")
        for parada in [ControlMetaMaximo.Parada.cancelacion, .objetivo, .volumen] {
            var plan = RevisionDirecta(lote: directo([a]), fuentes: [fuente])
            plan.conciliar(lote: [a], evidencias: [:], parada: parada)
            plan.finalizar(cargo: [:], brave: [], parada: parada, autorizacionCancelada: false)
            XCTAssertEqual(plan.filas.count, 2)
            XCTAssertTrue(plan.filas.allSatisfy { $0.resultado?.estado == .omitido && $0.resultado?.motivo == parada.detalle })
        }
    }

    func testNoSeSumaUnaCopiaCondicionalAlAhorroInicial() {
        let fuente = cache("com.prueba.paquete")
        var plan = RevisionDirecta(lote: directo([]), fuentes: [fuente])
        XCTAssertEqual(plan.estimado, 0)
        XCTAssertNil(plan.filas.first?.previsto)
        plan.finalizar(cargo: [fuente.id: .init(estado: .eliminado, motivo: "", rutas: [fuente.rutaPrincipal.path], bytes: 9)],
                       brave: ["perfil/archivo"], parada: .objetivo, autorizacionCancelada: false)
        XCTAssertEqual(plan.filas.first?.resultado?.estado, .eliminado)
        XCTAssertEqual(plan.rutasBrave, ["perfil/archivo"])
        XCTAssertEqual(plan.estimado, 0)
    }
}
