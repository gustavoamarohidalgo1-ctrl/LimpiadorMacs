import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CierreDirectoTests: XCTestCase {
    private let id = "local.ejemplo.editor"
    private let uno: pid_t = 98711
    private let dos: pid_t = 98712
    private let raiz = URL(fileURLWithPath: "/Applications/Editor.app")
    private func identidad(_ pid: pid_t) -> PermisoCierreSesion.Identidad? {
        .init(propietario: getuid(), segundos: UInt64(pid), microsegundos: 1,
              ejecutable: raiz.path + "/Contents/MacOS/Editor")
    }
    private func captura(_ pids: [pid_t]) -> Procesos {
        var p = Procesos()
        p.apps = pids.map { .init(nombre: "Editor", bundleID: id, pid: $0, url: raiz) }
        return p
    }
    private func conjunto(_ p: Procesos) -> CierreConjuntoMaximo {
        let permisos = PermisoCierreSesion.aplicaciones([], p, raicesAndroid: [], identidad: identidad)
        let lote = MaximoDirecto.lote(visibles: [], indice: nil, sesion: .init(activas: permisos), deficit: 50)
        return .init(apps: lote.apps, sesion: lote.sesion, elementos: [], niveles: [.normal, .maximo])
    }

    func testUnSoloCierreForzadoSinEsperaPrevia() throws {
        let p = captura([uno]), c = conjunto(p)
        let permiso = try XCTUnwrap(c.permisos[id])
        XCTAssertTrue(permiso.estabaAbierta(en: [uno: try XCTUnwrap(identidad(uno))]))
        XCTAssertFalse(permiso.estabaAbierta(en: [:]))
        XCTAssertFalse(permiso.estabaAbierta(en: [uno: try XCTUnwrap(identidad(dos))]))
        var llamadas = 0
        let enviados = c.forzar(p, cancelado: { false }, identidad: identidad) { permiso in
            llamadas += 1
            XCTAssertEqual(permiso.pids, [self.uno])
            return permiso.pids
        }
        XCTAssertEqual(llamadas, 1)
        XCTAssertEqual(enviados.pendientes, [uno])
        XCTAssertTrue(c.resultado(enviados, salieron: []).cerradas.isEmpty)
        let salidas = CierreConjuntoMaximo.esperar(enviados.pendientes, salio: { _ in true },
            pausa: { XCTFail("Si ya terminó, no debe esperar") })
        let balance = c.resultado(enviados, salieron: salidas)
        XCTAssertEqual(balance.cerradas.map(\.id), [id])
        XCTAssertTrue(balance.registro.first?.contains("cierre forzado confirmado") == true)
    }

    func testNoSeFuerzaSiCambioLaIdentidadFalloLaCapturaOSeCancelo() {
        let p = captura([uno]), c = conjunto(p)
        var fallo = p
        fallo.fiable = false
        for actual in [fallo, captura([dos]), captura([uno,dos]), captura([])] {
            _ = c.forzar(actual, cancelado: { false }, identidad: identidad) { _ in
                XCTFail("La autorización no cubre el nuevo estado"); return []
            }
        }
        _ = c.forzar(p, cancelado: { false }, identidad: { _ in self.identidad(self.dos) }) { _ in
            XCTFail("Se reutilizó el PID"); return []
        }
        var cancelado = false
        _ = c.forzar(p, cancelado: { cancelado }, identidad: { pid in
            cancelado = true
            return self.identidad(pid)
        }) { _ in
            XCTFail("Se canceló durante la verificación"); return []
        }
        let salidas = CierreConjuntoMaximo.esperar([uno], cancelado: { true }, salio: { _ in false },
                                                   pausa: { XCTFail("Debe interrumpir la espera") })
        XCTAssertTrue(salidas.isEmpty)
    }

    func testSalidaParcialNoPermiteLimpiarNiReintentarElCierre() {
        let p = captura([uno,dos]), c = conjunto(p)
        for respuesta: Set<pid_t> in [[], [uno], [dos], [uno,dos,123]] {
            var llamadas = 0
            let enviados = c.forzar(p, cancelado: { false }, identidad: identidad) { _ in
                llamadas += 1
                return respuesta
            }
            XCTAssertEqual(llamadas, 1)
            XCTAssertTrue(enviados.pendientes.isEmpty)
            XCTAssertEqual(c.resultado(enviados, salieron: [uno,dos]).pendientes.map(\.id), [id])
        }
        let enviados = c.forzar(p, cancelado: { false }, identidad: identidad) { $0.pids }
        XCTAssertTrue(c.resultado(enviados, salieron: [uno]).cerradas.isEmpty)
        XCTAssertEqual(c.resultado(enviados, salieron: [uno,dos]).cerradas.map(\.id), [id])
    }
}
