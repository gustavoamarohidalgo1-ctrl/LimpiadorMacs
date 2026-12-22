import Foundation
import XCTest
@testable import LimpiadorMac

final class PurgaMaximoTests: XCTestCase {
    private typealias Oferta = DatosDelSistema.OfertaPurga
    private typealias Servicio = DatosDelSistema.ServicioPurga

    func testU4DistingueConsultaFallidaServicioAusenteCeroYVeto() {
        let servicio = Servicio.spotlight
        func preparar(_ respuesta: [String: Any]?, marcado: Bool = true) -> PurgaMaximo.Revision {
            var seleccion = SeleccionDirecta()
            seleccion.spotlight = marcado
            return PurgaMaximo.preparar(servicio, urgencia: 4, seleccion: seleccion,
                oferta: respuesta.flatMap { Oferta(urgencia: 4, respuesta: $0) })
        }
        let revisiones = [preparar(nil), preparar([:]), preparar([servicio.rawValue: 0]),
                          preparar([servicio.rawValue: 80], marcado: false)]
        var motivos = Set<String>()
        for revision in revisiones {
            guard case .omitir(let motivo) = revision else { return XCTFail("No se autorizó la solicitud") }
            motivos.insert(motivo)
            XCTAssertEqual(revision.solicitud(libre: 100, meta: 200), 0)
        }
        XCTAssertEqual(motivos.count, 4)
        XCTAssertEqual(preparar(nil, marcado: false), revisiones.last)
        XCTAssertEqual(preparar([servicio.rawValue: 80]), .disponible(80))
    }

    private func opciones() -> OpcionesMaximo {
        OpcionesMaximo(elementosUsuario: [], appsACerrar: [], nivelesApps: [], bloqueoGradle: nil,
            activarEscudoBrave: false,
            purgarMobileAssetU4: false, bytesMobileAssetU4: 600,
            purgarFSPurgeableU3: true, bytesFSPurgeableU3: 300, bytesContenedoresU3: 20,
            modoSpotlight: .conservadorU3, bytesSpotlightU3: 10, bytesSpotlightU4: 500,
            reconstruirCoreSpotlight: false, accionesRoot: [], limpiarServiciosHuerfanos: false,
            optimizarAppsRoot: false, optimizarCLT: false, desactivarSleepimage: false,
            objetivo: 200_000_000_000)
    }

    func testLaVistaPreviaNoAtribuyeElMaximoDeU4ALasCachesU3() throws {
        let d = try XCTUnwrap(DatosDelSistema.medirDesglosePurgable { nivel in
            Oferta(urgencia: nivel, respuesta: [
                "CACHE_DELETE_TOTAL_AVAILABLE": nivel == 3 ? 330 : 3_000,
                Servicio.sistema.rawValue: nivel == 3 ? 300 : 900,
                Servicio.contenedores.rawValue: nivel == 3 ? 20 : 100,
                Servicio.spotlight.rawValue: nivel == 3 ? 10 : 500,
                Servicio.mobileAsset.rawValue: nivel == 3 ? 0 : 600
            ])
        })
        XCTAssertEqual(d.fspurgeable, 300)
        XCTAssertEqual(d.appContainers, 20)
        XCTAssertEqual(d.spotlightUrgencia3, 10)
        XCTAssertEqual(d.spotlightUrgencia4, 500)
        XCTAssertEqual(d.mobileAssetUrgencia4, 600)
        XCTAssertEqual(d.urgencia3Total, 330)
        XCTAssertEqual(d.urgencia4Total, 3_000)
        XCTAssertNil(DatosDelSistema.medirDesglosePurgable { _ in nil })
    }

    func testNoSeAnadenServiciosNiSeEscalaLaUrgencia() {
        var o = opciones()
        o.bytesContenedoresU3 = 0
        XCTAssertEqual(PurgaMaximo.seleccionadas(o), [
            PurgaMaximo(servicio: .sistema, urgencia: 3, aprobado: 300),
            PurgaMaximo(servicio: .spotlight, urgencia: 3, aprobado: 10)
        ])
        o.purgarFSPurgeableU3 = false
        o.modoSpotlight = .completoU4
        o.purgarMobileAssetU4 = true
        XCTAssertEqual(PurgaMaximo.seleccionadas(o), [
            PurgaMaximo(servicio: .mobileAsset, urgencia: 4, aprobado: 600),
            PurgaMaximo(servicio: .spotlight, urgencia: 4, aprobado: 500)
        ])
        o.modoSpotlight = .noTocar
        o.bytesMobileAssetU4 = 0
        XCTAssertTrue(PurgaMaximo.seleccionadas(o).isEmpty)
    }

    func testCadaOperacionVuelveAMedirYRespetaElDeficitYElTope() {
        var llamadas = [Int]()
        let solicitudes = PurgaMaximo.seleccionadas(opciones()).map { trabajo in
            let revision = trabajo.revalidar(consultar: { nivel in
                llamadas.append(nivel)
                return Oferta(urgencia: nivel, respuesta: [
                    Servicio.sistema.rawValue: 95, Servicio.contenedores.rawValue: llamadas.count == 1 ? 20 : 0,
                    Servicio.spotlight.rawValue: 800
                ])
            }, tieneXcode: { XCTFail("No se autorizó MobileAsset"); return true })
            XCTAssertEqual(revision.solicitud(libre: 200, meta: 200), 0)
            XCTAssertLessThanOrEqual(revision.solicitud(libre: 197, meta: 200), 3)
            return revision.solicitud(libre: 0, meta: 200)
        }
        XCTAssertEqual(llamadas, [3, 3, 3])
        XCTAssertEqual(solicitudes, [95, 0, 10])
    }

    func testMobileAssetExigeMedidaActualDelServicioYAusenciaDeXcode() {
        let p = PurgaMaximo(servicio: .mobileAsset, urgencia: 4, aprobado: 900)
        let clave = Servicio.mobileAsset.rawValue
        let sinOferta: [Oferta?] = [
            nil,
            Oferta(urgencia: 4, respuesta: [clave: 0]),
            Oferta(urgencia: 3, respuesta: [clave: 500]),
            Oferta(urgencia: 4, respuesta: ["CACHE_DELETE_ITEMIZED_NONPURGEABLE": [clave: 500]]),
            Oferta(urgencia: 4, respuesta: ["CACHE_DELETE_AMOUNT": 900]),
            Oferta(urgencia: 4, respuesta: ["CACHE_DELETE_TOTAL_AVAILABLE": 0, clave: 500]),
            Oferta(urgencia: 4, respuesta: ["CACHE_DELETE_VOLUME": "/Volumes/Otro", clave: 500]),
            Oferta(urgencia: 4, respuesta: ["CACHE_DELETE_ERROR": 1, clave: 500]),
            Oferta(urgencia: 4, respuesta: [clave: true]),
            Oferta(urgencia: 4, respuesta: [clave: -1])
        ]
        for oferta in sinOferta {
            let r = p.revalidar(consultar: { _ in oferta }, tieneXcode: { false })
            XCTAssertEqual(r.solicitud(libre: 0, meta: 1_000), 0)
        }
        let bloqueo = p.revalidar(consultar: { _ in XCTFail("Xcode ya se detectó"); return nil },
                                   tieneXcode: { true })
        XCTAssertEqual(bloqueo.solicitud(libre: 0, meta: 1_000), 0)
        XCTAssertEqual(p.revalidar(consultar: { Oferta(urgencia: $0, respuesta: [clave: 800]) },
                                   tieneXcode: { false }), .disponible(800))
    }

    func testElTotalGlobalNoSustituyeAlServicioYLiberadoEsSoloElCambioNetoComparable() {
        let p = PurgaMaximo(servicio: .sistema, urgencia: 3, aprobado: 300)
        let r = p.revalidar(consultar: { Oferta(urgencia: $0, respuesta: ["CACHE_DELETE_TOTAL_FSPURGEABLE": 999]) })
        XCTAssertEqual(r.solicitud(libre: 0, meta: 1_000), 0)
        let antes = LecturaDiscoMaximo(volumen: "inicio", libre: 100)
        XCTAssertEqual(PurgaMaximo.cambioNeto(desde: antes, hasta: .init(volumen: "inicio", libre: 125)), 25)
        XCTAssertEqual(PurgaMaximo.cambioNeto(desde: antes, hasta: .init(volumen: "inicio", libre: 75)), 0)
        XCTAssertNil(PurgaMaximo.cambioNeto(desde: antes, hasta: .init(volumen: "otro", libre: 900)))
        XCTAssertNil(PurgaMaximo.cambioNeto(desde: antes, hasta: nil))
    }
}
