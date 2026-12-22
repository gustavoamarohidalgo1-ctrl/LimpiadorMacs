import Foundation
import XCTest
@testable import LimpiadorMac

final class MantenimientoDirectoTests: XCTestCase {
    let meta: Int64 = 200_000_000_000
    let disco = LecturaDiscoMaximo(volumen: "Mac", libre: 197_000_000_000)

    func testLoteDeUsuarioVacioTambienInspeccionaProtegidos() {
        let lote = MaximoDirecto.lote(visibles: [], indice: nil, sesion: .init(), deficit: 3_000_000_000)
        var opciones = MaximoDirecto.opciones(lote: lote, informe: nil, objetivo: meta)
        XCTAssertTrue(opciones.elementosUsuario.isEmpty)
        XCTAssertTrue(opciones.accionesRoot.isEmpty)
        XCTAssertTrue(opciones.mantenimientoDirecto)
        XCTAssertFalse(opciones.optimizarCLT)
        XCTAssertFalse(opciones.optimizarAppsRoot)
        XCTAssertTrue(opciones.appsAprobadas.isEmpty)
        XCTAssertTrue(opciones.requiereAdministrador)
        opciones.mantenimientoDirecto = false
        XCTAssertFalse(opciones.requiereAdministrador)
    }

    func testSiUnaEstimacionBastabaOtrasOpcionesSiguenDisponibles() {
        let entradas = ["com.apple.helpd", "com.apple.Safari"].map { nombre in
            Elemento(nombre: "Caché", detalle: "", consecuencia: "",
                     rutas: [Rutas.enHome("Library/Caches/" + nombre)], tamanosRutas: [55_000_000],
                     tamano: 55_000_000, categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
        }
        let lote = MaximoDirecto.lote(visibles: entradas, indice: nil, sesion: .init(), deficit: 1)
        XCTAssertEqual(lote.usuario.count, 2)
        XCTAssertTrue(lote.omitidosPorMeta.isEmpty)
        XCTAssertTrue(MaximoDirecto.lote(visibles: entradas, indice: nil, sesion: .init(), deficit: 0).usuario.isEmpty)
    }

    func testReboteSoloDuranteElDirectoYAntesDeLasFasesPendientes() {
        var s = ControlMetaMaximo(inicial: disco, objetivo: meta)
        s.comprobar(cancelado: false, leer: { .init(volumen: "Mac", libre: self.meta) })
        XCTAssertEqual(s.parada, .objetivo)
        s.confirmarMetaDirecta(estable: meta - 1, cancelado: false)
        XCTAssertNil(s.parada)
        s.comprobar(cancelado: false, leer: { .init(volumen: "Mac", libre: self.meta) })
        s.confirmarMetaDirecta(estable: nil, cancelado: false)
        XCTAssertEqual(s.parada, .volumen)
        s.confirmarMetaDirecta(estable: meta - 1, cancelado: false)
        XCTAssertEqual(s.parada, .volumen)
    }

    func testElClicYaEnLaMetaNoAdmiteReintentos() {
        var s = ControlMetaMaximo(inicial: .init(volumen: "Mac", libre: meta), objetivo: meta)
        s.confirmarMetaDirecta(estable: meta - 99, cancelado: false)
        XCTAssertEqual(s.parada, .objetivo)
    }

    func testAlternativasSeDetienenSiCambiaElDiscoOSeCancela() {
        var s = AlternativasMaximo.Seguimiento(base: disco, meta: meta)
        XCTAssertEqual(s.pendiente(disco, cancelado: false), 3_000_000_000)
        XCTAssertEqual(s.pendiente(.init(volumen: "Otro", libre: 0), cancelado: false), 0)
        XCTAssertTrue(s.resultado.volumenPerdido)
        XCTAssertEqual(s.pendiente(disco, cancelado: false), 0)
        var c = AlternativasMaximo.Seguimiento(base: disco, meta: meta)
        XCTAssertEqual(c.pendiente(disco, cancelado: true), 0)
        XCTAssertFalse(c.resultado.volumenPerdido)
        XCTAssertEqual(c.pendiente(disco, cancelado: false), 0)
    }

    func testAlternativasSoloAcreditanMedicionesComparables() {
        var s = AlternativasMaximo.Seguimiento(base: disco, meta: meta)
        s.registrar("A", "Confirmada", exito: true, desde: disco,
                    hasta: .init(volumen: "Mac", libre: disco.libre + 20))
        XCTAssertEqual(s.resultado.fases.first?.liberado, 20)
        s.registrar("B", "Perdida", exito: true, desde: disco, hasta: nil)
        XCTAssertTrue(s.resultado.volumenPerdido)
        XCTAssertEqual(s.resultado.fases.count, 2)
        XCTAssertEqual(s.resultado.fases.last?.titulo, "B")
        XCTAssertEqual(s.resultado.fases.last?.exito, false)
        XCTAssertEqual(s.resultado.fases.last?.liberado, 0)
    }

    func testNoAtribuyeUnAumentoAjenoAUnaSolicitudFallidaOSinRespuestaPositiva() {
        var s = AlternativasMaximo.Seguimiento(base: disco, meta: meta)
        let despues = LecturaDiscoMaximo(volumen: disco.volumen, libre: disco.libre + 50)
        s.registrar("A", "Fallida", exito: false, desde: disco, hasta: despues)
        s.registrar("B", "Cero", exito: true, desde: disco, hasta: despues, acreditar: false)
        XCTAssertEqual(s.resultado.fases.map(\.liberado), [0, 0])
    }

    func testUnPicoPasajeroNoImpideLaOperacionQueSiguePendiente() {
        func medir(_ restantes: [Int64]) -> Int64? {
            var muestras = restantes
            return disco.libreConfirmado(meta: meta, leer: {
                guard !muestras.isEmpty else { return nil }
                return .init(volumen: self.disco.volumen, libre: muestras.removeFirst())
            }, esperar: { _ in })
        }
        XCTAssertEqual(medir([meta - 1]), meta - 1)
        XCTAssertEqual(medir([meta, meta - 1, meta - 1]), meta - 1)
        XCTAssertEqual(medir([meta, meta + 1, meta + 1]), meta + 1)
        XCTAssertNil(medir([meta, meta]))
        XCTAssertNil(disco.libreConfirmado(meta: meta, leer: {
            .init(volumen: "Otro", libre: self.meta)
        }, esperar: { _ in }))
    }

    func testMedicionEstableEnLaMetaDetieneElTramoFinal() {
        var s = AlternativasMaximo.Seguimiento(base: disco, meta: meta)
        s.registrar("Purga", "Completada", exito: true, desde: disco, hasta: .init(volumen: "Mac", libre: meta))
        XCTAssertTrue(s.parada)
        XCTAssertFalse(s.resultado.volumenPerdido)
        XCTAssertEqual(s.pendiente(disco, cancelado: false), 0)
    }

    func testRegistroFinalExigeMedicionYUmbralInclusoSiHayHerramientas() {
        var informe = DatosDelSistema.Informe()
        informe.restos = [.init(id: "clt", titulo: "CLT", detalle: "", bytes: 5_000_000_000,
                                comando: "prueba", destino: nil, accion: .commandLineTools)]
        XCTAssertFalse(AlternativasMaximo.admiteRegistros(informe))
        informe.registros = .init(bytes: 499_999_999, masAntiguo: nil, horasPersist: nil)
        XCTAssertFalse(AlternativasMaximo.admiteRegistros(informe))
        informe.registros?.bytes = 500_000_000
        XCTAssertTrue(AlternativasMaximo.admiteRegistros(informe))
        informe.registrosMedibles = false
        XCTAssertFalse(AlternativasMaximo.admiteRegistros(informe))
    }

    func testPrimeraPasadaUsaSoloUrgenciaTres() {
        typealias Servicio = DatosDelSistema.ServicioPurga
        let respuesta = [Servicio.sistema.rawValue: 7, Servicio.mobileAsset.rawValue: 900,
                         Servicio.spotlight.rawValue: 15, Servicio.contenedores.rawValue: 2]
        XCTAssertTrue(PurgaMaximo.directas(nil).isEmpty)
        XCTAssertTrue(PurgaMaximo.directas(.init(urgencia: 4, respuesta: respuesta)).isEmpty)
        let jobs = PurgaMaximo.directas(.init(urgencia: 3, respuesta: respuesta))
        XCTAssertEqual(jobs.map(\.aprobado), [7, 2, 15])
        XCTAssertFalse(jobs.contains { $0.servicio == .mobileAsset })
    }

    func testFinalAutomaticoSoloSolicitaElDeficitALosServiciosPermitidos() throws {
        typealias Servicio = DatosDelSistema.ServicioPurga
        let respuesta = [Servicio.sistema.rawValue: 7, Servicio.mobileAsset.rawValue: 900,
                         Servicio.spotlight.rawValue: 15, Servicio.contenedores.rawValue: 2]
        let oferta = DatosDelSistema.OfertaPurga(urgencia: 4, respuesta: respuesta)
        XCTAssertTrue(AlternativasMaximo.purgasFinales(nil).isEmpty)
        XCTAssertTrue(AlternativasMaximo.purgasFinales(.init(urgencia: 3, respuesta: respuesta)).isEmpty)
        let trabajos = AlternativasMaximo.purgasFinales(oferta)
        XCTAssertEqual(trabajos.map(\.servicio), [.spotlight, .mobileAsset])
        let indice = try XCTUnwrap(trabajos.first)
        let revision = indice.revalidar(consultar: { _ in oferta })
        XCTAssertEqual(revision.solicitud(libre: meta - 10, meta: meta), 10)
        XCTAssertEqual(revision.solicitud(libre: meta, meta: meta), 0)
        let recursos = try XCTUnwrap(trabajos.last)
        let protegida = recursos.revalidar(consultar: { _ in oferta }, tieneXcode: { true })
        XCTAssertEqual(protegida.solicitud(libre: 1, meta: meta), 0)
    }

    func testUnaCasaDePruebaNuncaAplicaAccionesReales() throws {
        guard Rutas.casaDePrueba else { throw XCTSkip("Solo en simulación") }
        let final = AlternativasMaximo.revisar(inventario: [], indice: nil, base: disco,
                                               meta: meta, cancelacion: Cancelacion())
        XCTAssertTrue(final.fases.isEmpty)
        let resultado = OptimizadorAppsRoot.lanzarMaximoRootConContrasena(acciones: [], serviciosHuerfanos: false,
            optimizarAppsRoot: false, optimizarCLT: false, desactivarSleepimage: false, resumenPrompt: "",
            appsAprobadas: [], serviciosAprobados: [], mantenimientoDirecto: true, objetivo: meta)
        XCTAssertFalse(resultado.ok)
        XCTAssertFalse(resultado.errores.isEmpty)
    }
}
