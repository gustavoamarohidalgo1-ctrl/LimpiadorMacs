import Foundation
import XCTest
@testable import LimpiadorMac

final class MantenimientoProtegidoTests: XCTestCase {
    func testDetenerInvalidaElControlDelAyudante() throws {
        let aviso = AvisoMantenimiento()
        defer { aviso.finalizar() }
        let accion = OptimizadorAppsRoot.SolicitudDirecta.registros.rawValue
        let permiso = try XCTUnwrap(aviso.iniciar(volumen: "prueba", accion: accion))
        XCTAssertTrue(AvisoMantenimiento.vigente(permiso, volumen: "prueba", accion: accion))
        XCTAssertFalse(AvisoMantenimiento.vigente(permiso, volumen: "otro", accion: accion))
        XCTAssertFalse(AvisoMantenimiento.vigente(permiso, volumen: "prueba", accion: "--directo=200000000000"))
        XCTAssertFalse(AvisoMantenimiento.vigente("--control=1:2", volumen: "prueba", accion: accion))
        AvisoMantenimiento.detener()
        XCTAssertFalse(AvisoMantenimiento.vigente(permiso, volumen: "prueba", accion: accion))
        XCTAssertNil(aviso.iniciar(volumen: "prueba", accion: accion))
    }

    func testElAyudanteExigeUnSoloPermisoSinInstalaciones() throws {
        typealias Solicitud = OptimizadorAppsRoot.SolicitudDirecta
        let aviso = AvisoMantenimiento()
        defer { aviso.finalizar() }
        let permiso = try XCTUnwrap(aviso.iniciar(volumen: "prueba", accion: Solicitud.mantenimiento.rawValue))
        XCTAssertNil(try Solicitud.leer(["--acciones=registros"]))
        for accion in [Solicitud.mantenimiento, .registros] {
            let flags = [accion.rawValue, permiso]
            XCTAssertEqual(try Solicitud.leer(flags)?.accion, accion)
            XCTAssertThrowsError(try Solicitud.leer([accion.rawValue]))
            for extra in ["--acciones=commandLineTools", "--optimizar-clt", "--acciones=registros",
                          "--apps-aprobadas=abc", Solicitud.mantenimiento.rawValue, permiso] {
                XCTAssertThrowsError(try Solicitud.leer(flags + [extra]))
                XCTAssertThrowsError(try Solicitud.leer([extra] + flags))
            }
        }
        XCTAssertThrowsError(try Solicitud.leer(["--registros-directos=190000000000", permiso]))
        XCTAssertThrowsError(try Solicitud.leer(["--directo=1000000000000", permiso]))
    }

    func testUmbralDeDiagnosticoSeRevalidaYCompruebaElDeficitDespuesDeMedir() {
        var ordenes = 0
        func emitir() -> Bool { ordenes += 1; return true }
        for bytes: Int64? in [nil, -1, 0, 499_999_999] {
            _ = MedicionAdicional.revisarRegistros(medir: { bytes }, continuar: { true }, ejecutar: emitir)
        }
        XCTAssertEqual(ordenes, 0)
        var activo = true
        let parada = MedicionAdicional.revisarRegistros(medir: {
            activo = false
            return 900_000_000
        }, continuar: { activo }, ejecutar: emitir)
        guard case .omitida = parada else { return XCTFail("La autorización no basta si ya no hay déficit") }
        _ = MedicionAdicional.revisarRegistros(medir: { XCTFail("Ya se canceló"); return nil },
                                               continuar: { false }, ejecutar: emitir)
        XCTAssertEqual(ordenes, 0)
        let aceptada = MedicionAdicional.revisarRegistros(medir: { 500_000_000 },
                                                         continuar: { true }, ejecutar: emitir)
        guard case .completada(1) = aceptada else { return XCTFail("La operación cumplía el umbral") }
        XCTAssertEqual(ordenes, 1)
        let fallo = MedicionAdicional.revisarRegistros(medir: { 800_000_000 },
                                                      continuar: { true }, ejecutar: { false })
        guard case .fallo = fallo else { return XCTFail("Una orden fallida no acredita el borrado") }
    }

    func testAceptaElDirectoSoloSinAccionesAdicionales() throws {
        let marca = "--directo=200000000000"
        XCTAssertEqual(try OptimizadorAppsRoot.objetivoDirecto(flags: [marca]), 200_000_000_000)
        XCTAssertNil(try OptimizadorAppsRoot.objetivoDirecto(flags: ["--acciones=registros"]))
    }

    func testNoSePuedenMezclarModosNiAmpliarLaSeleccion() {
        let marca = "--directo=200000000000"
        for flag in ["--optimizar-clt", "--apps-aprobadas=" + String(repeating: "a", count: 64),
                     "--acciones=registros", "--acciones=commandLineTools", "--acciones=restosXcodeSistema",
                     "--desactivar-sleepimage", "--servicios-aprobados=1234", "--directo", marca, "/tmp", ""] {
            XCTAssertThrowsError(try OptimizadorAppsRoot.objetivoDirecto(flags: [marca, flag]))
        }
        for numero in ["", "-1", "0", "1", "1000000000001", "99999999999999999999", " 200000000000", "1; ls"] {
            XCTAssertThrowsError(try OptimizadorAppsRoot.objetivoDirecto(flags: ["--directo=" + numero]))
        }
    }

    func testDestinosProtegidosSonCerrados() {
        let ruta = BorradoVerificado.destinoCache
        XCTAssertEqual(ruta(.simbolosSistema, "data"), MedicionAdicional.simbolos)
        XCTAssertEqual(ruta(.colaDeBorrado, "tmp.01"), MedicionAdicional.cola + "/tmp.01")
        XCTAssertNil(ruta(.simbolosSistema, "data2"))
        for nombre in ["", ".", "..", "../tmp", "/private/tmp", "a/b", "test\0", ".ssh", "key.p12"] {
            XCTAssertNil(ruta(.colaDeBorrado, nombre))
        }
        for accion in DatosDelSistema.AccionSistema.allCases where accion != .simbolosSistema && accion != .colaDeBorrado {
            XCTAssertNil(ruta(accion, "data"))
        }
    }

    func testElModoSinPermisosNoEjecutaNingunaAccion() throws {
        try XCTSkipIf(geteuid() == 0)
        guard case .fallo = MedicionAdicional.revisarComoRoot(.simbolosSistema, continuar: {
            XCTFail("No debe iniciarse la limpieza sin elevación")
            return false
        }) else { return XCTFail("Debe rechazar la ejecución sin autorización") }
    }

    func testIdentificaLaAccionFallidaSinAsumirExitoSiFaltaLaRespuesta() {
        let revisar = DatosDelSistema.fallosAdministrador
        let solicitadas: [DatosDelSistema.AccionSistema] = [.registros, .simbolosSistema]
        XCTAssertEqual(revisar("LIMPIEZA_RES\t2\t\n", solicitadas), [])
        XCTAssertEqual(revisar("Aviso\nLIMPIEZA_RES\t1\t,simbolosSistema\n", solicitadas), [.simbolosSistema])
        XCTAssertEqual(revisar("LIMPIEZA_RES\t0\t,registros,simbolosSistema\n", solicitadas), solicitadas)
        XCTAssertNil(revisar("LIMPIEZA_RES\t1\t,restosXcodeSistema\n", solicitadas))
        XCTAssertNil(revisar("LIMPIEZA_RES\t0\t,registros,registros\n", solicitadas))
        XCTAssertNil(revisar("LIMPIEZA_RES\t1\t\n", solicitadas))
        XCTAssertNil(revisar("", solicitadas))
    }
}
