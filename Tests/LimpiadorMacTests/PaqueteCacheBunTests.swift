import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class PaqueteCacheBunTests: XCTestCase {
    private let fm = FileManager.default

    private func entorno(_ cuerpo: (URL, String, String, String) throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Requiere una carpeta personal de pruebas en el directorio temporal.")
        }
        let casa = Rutas.enHome("lm-bun-versiones-" + UUID().uuidString)
        try fm.createDirectory(at: casa, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: casa) }
        let cache = casa.path + "/.bun/install/cache"
        let modulo = casa.path + "/proyecto/node_modules"
        try fm.createDirectory(atPath: modulo, withIntermediateDirectories: true)
        for nombre in ["@grupo/uno", "dos", "intocable"] {
            let ruta = cache + "/" + nombre + "@1.2.3@@@1"
            try fm.createDirectory(atPath: ruta, withIntermediateDirectories: true)
            try fm.createDirectory(atPath: cache + "/" + nombre, withIntermediateDirectories: true)
            let datos = try JSONSerialization.data(withJSONObject: ["name": nombre, "version": "1.2.3"])
            try datos.write(to: URL(fileURLWithPath: ruta + "/package.json"))
            try Data(repeating: 42, count: 1_048_576).write(to: URL(fileURLWithPath: ruta + "/datos.js"))
            try fm.createSymbolicLink(atPath: cache + "/" + nombre + "/1.2.3@@@1", withDestinationPath: ruta)
        }
        try fm.createDirectory(atPath: cache + "/intocable@1.2.3@@@1/vendor/A.app", withIntermediateDirectories: true)
        try cuerpo(casa, cache, modulo, cache + "/@grupo/uno@1.2.3@@@1")
    }

    private func procesos() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    private func detectar(_ casa: URL, _ cache: String, _ modulos: String) -> [Elemento] {
        let rutas = ["@grupo/uno", "dos", "intocable"].map { cache + "/" + $0 + "@1.2.3@@@1" }
        return CacheBun.paquetes(rutas, modulos: [modulos], procesos: procesos(), casa: casa,
                                 ahora: Date().addingTimeInterval(Escaner.esperaProyecto + 10)).map {
            var el = $0
            el.marcable = true
            return el
        }
    }

    func testUnaCasillaRetiraElIndiceAntesDelPaqueteYConservaLosDemas() throws {
        try entorno { casa, cache, modulos, ruta in
            let enlace = cache + "/@grupo/uno/1.2.3@@@1"
            let instalacion = modulos + "/datos.js"
            try Data("instalado".utf8).write(to: URL(fileURLWithPath: instalacion))
            var lista = detectar(casa, cache, modulos)
            XCTAssertEqual(lista.count, 2)
            let el = try XCTUnwrap(lista.first { $0.rutas.last?.path == ruta })
            XCTAssertEqual(el.rutas.map(\.path), [enlace, ruta])
            XCTAssertTrue(Seguridad.sePuedeBorrar(el.rutaPrincipal))
            XCTAssertTrue(MaximoDirecto.admite(el))
            XCTAssertTrue(CacheBun.permite(el, maximo: true, procesos: procesos()))
            XCTAssertFalse(CacheBun.permite(el, maximo: false, procesos: procesos()))
            for i in lista.indices where lista[i].id != el.id { lista[i].desmarcadoAMano = true }
            let lote = MaximoDirecto.lote(visibles: lista, indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(lote.usuario.map(\.id), [el.id])
            XCTAssertEqual(lote.bytesInmediatos, el.tamano)
            let activo = Historial.registroActivo
            Historial.registroActivo = false
            defer { Historial.registroActivo = activo }
            let p = procesos()
            var operaciones: [UUID] = []
            let res = Limpiador.limpiar(lote.usuario, modo: .definitivo, maximo: true, soloLoteRevisado: true,
                                        progreso: { _, _ in }, continuarMaximo: {
                                            operaciones.append($0.id)
                                            return true
                                        }, capturar: { p })
            XCTAssertEqual(operaciones, [el.id])
            var revision = RevisionDirecta(lote: lote, fuentes: [])
            revision.conciliar(lote: lote.usuario, evidencias: res.evidencias, parada: nil)
            let final = try XCTUnwrap(revision.filas.first?.resultado)
            XCTAssertEqual(final.estado, .eliminado)
            XCTAssertEqual(Set(final.rutas), [enlace, ruta])
            XCTAssertEqual(res.elementosLimpiados, 1, "\(res.omitidos) \(res.errores)")
            var st = stat()
            XCTAssertNotEqual(lstat(enlace, &st), 0)
            XCTAssertFalse(fm.fileExists(atPath: ruta))
            XCTAssertTrue(fm.fileExists(atPath: cache + "/dos/1.2.3@@@1/datos.js"))
            XCTAssertTrue(fm.fileExists(atPath: cache + "/intocable/1.2.3@@@1/vendor/A.app"))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: instalacion)), Data("instalado".utf8))
        }
    }

    func testRevalidaEnlacesProcesosManifiestoYOrden() throws {
        try entorno { casa, cache, modulos, ruta in
            var el = try XCTUnwrap(detectar(casa, cache, modulos).first { $0.rutas.last?.path == ruta })
            let p = procesos()
            el.rutas.reverse()
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: p))
            el.rutas.reverse()
            el.desmarcadoAMano = true
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: p))
            el.desmarcadoAMano = false
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: Procesos()))
            var conBun = p, apps: [String: Procesos.InfoApp] = [:]
            conBun.programas = [.init(pid: 342, ruta: "/bin/bun", apps: &apps)]
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: conBun))
            for enlace in [modulos + "/version", cache + "/extra"] {
                try fm.createSymbolicLink(atPath: enlace, withDestinationPath: ruta)
                XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: p))
                try fm.removeItem(atPath: enlace)
            }
            try Data("{}".utf8).write(to: URL(fileURLWithPath: ruta + "/package.json"))
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: p))
            XCTAssertEqual(detectar(casa, cache, modulos).count, 1)
            XCTAssertTrue(fm.fileExists(atPath: cache + "/@grupo/uno/1.2.3@@@1/datos.js"))
        }
    }

    func testNoAdmiteCambiosEjecutablesClonesNiHistorial() throws {
        try entorno { casa, cache, modulos, ruta in
            let el = try XCTUnwrap(detectar(casa, cache, modulos).first { $0.rutas.last?.path == ruta })
            let datos = ruta + "/datos.js"
            try Data(repeating: 21, count: 1_048_576).write(to: URL(fileURLWithPath: datos))
            XCTAssertFalse(CacheBun.permite(el, maximo: true, procesos: procesos()))
            XCTAssertEqual(chmod(datos, 0o755), 0)
            XCTAssertEqual(detectar(casa, cache, modulos).count, 1)
            XCTAssertEqual(chmod(datos, 0o644), 0)
            try fm.createDirectory(atPath: ruta + "/Sessions", withIntermediateDirectories: false)
            XCTAssertEqual(detectar(casa, cache, modulos).count, 1)
            try fm.removeItem(atPath: ruta + "/Sessions")
            XCTAssertEqual(clonefile(datos, modulos + "/datos.js", UInt32(CLONE_NOFOLLOW)), 0)
            XCTAssertEqual(detectar(casa, cache, modulos).count, 1)
        }
    }

    func testUnArchivoLlamadoComoUnIconoNoPermiteBorrarUnRespaldo() throws {
        try entorno { casa, cache, modulos, ruta in
            let iconos = URL(fileURLWithPath: ruta).appendingPathComponent("dist/types/icons")
            try fm.createDirectory(at: iconos, withIntermediateDirectories: true)
            try Data("privado".utf8).write(to: iconos.appendingPathComponent("cloud-backup.d.ts"))
            XCTAssertFalse(detectar(casa, cache, modulos).contains { $0.rutas.last?.path == ruta })
        }
    }
}
