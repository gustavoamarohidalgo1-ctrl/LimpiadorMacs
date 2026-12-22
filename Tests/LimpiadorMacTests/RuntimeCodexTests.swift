import Foundation
import XCTest
@testable import LimpiadorMac

final class RuntimeCodexTests: XCTestCase {
    private let fm = FileManager.default
    private let generaciones = "Library/Application Support/Codex/artifact-sessions/runtime-generations"
    private let principal = ".cache/codex-runtimes/codex-primary-runtime"
    private let pieza = "runtime/node_modules/paquete/lib/modulo.wasm"
    private let datos = Data(repeating: 0x47, count: 1_048_576)

    private func entorno() throws -> URL {
        let temporal = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporal, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: temporal) }
        return URL(fileURLWithPath: Rutas.real(temporal))
    }

    private func archivo(_ casa: URL, _ rel: String, _ contenido: Data) throws -> URL {
        let url = casa.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try contenido.write(to: url)
        return url
    }

    private func generacion(_ nombre: String) -> String { "\(generaciones)/generation-\(nombre)" }

    func testSinPrincipalSeUsaUnOrigenPorRutaSinCadenasNiDobleConteo() throws {
        let casa = try entorno()
        let a = try archivo(casa, generacion("a") + "/" + pieza, datos)
        let b = try archivo(casa, generacion("b") + "/" + pieza, datos)
        let c = try archivo(casa, generacion("c") + "/" + pieza, datos)
        let elementos = Escaner().copiasDelRuntimeCodex(en: casa, procesos: Procesos())
        XCTAssertEqual(elementos.count, 1)
        let el = try XCTUnwrap(elementos.first)
        guard case .clonar(let g) = el.accion else { return XCTFail("Solo debe ofrecer clones APFS") }
        XCTAssertEqual(el.nivel, .maximo)
        XCTAssertEqual(el.enUso, .app(nombre: "ChatGPT", claves: ["com.openai.codex", "com.openai.chat", "codex"]))
        XCTAssertNotNil(el.ultimoUso)
        XCTAssertEqual(g.original.ruta, a.path)
        XCTAssertEqual(g.otros.map(\.original.ruta), [a.path])
        XCTAssertEqual(g.todasLasCopias.map(\.ruta), [b.path, c.path])
        XCTAssertEqual(el.rutas.map(\.path), [b.path, c.path])
        let prevision = try XCTUnwrap(el.prevision)
        XCTAssertEqual(prevision.ahorro, Int64(datos.count * 2))
        XCTAssertEqual(prevision.ahorro(sin: [b.path]), Int64(datos.count))
        XCTAssertEqual(prevision.ahorro(sin: [casa.appendingPathComponent(generacion("a")).path]), 0)
        XCTAssertEqual(try Data(contentsOf: a), datos)
        XCTAssertEqual(try Data(contentsOf: b), datos)
        XCTAssertEqual(try Data(contentsOf: c), datos)
    }

    func testPrincipalTienePrioridadYSeSumanPiezasPequenasSinContarClonesExistentes() throws {
        let casa = try entorno()
        let origen = try archivo(casa, principal + "/dependencies/modulo.wasm", datos)
        let a = try archivo(casa, generacion("a") + "/" + pieza, datos)
        let b = try archivo(casa, generacion("b") + "/" + pieza, datos)
        let c = casa.appendingPathComponent(generacion("c") + "/" + pieza)
        try fm.createDirectory(at: c.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(clonefile(origen.path, c.path, UInt32(CLONE_NOFOLLOW)), 0)
        let pequeno = Data(repeating: 0x62, count: 16_384)
        let fuente = try archivo(casa, principal + "/dependencies/chunk.mjs", pequeno)
        let modulo = try archivo(casa, generacion("b") + "/runtime/node_modules/lib/chunk.mjs", pequeno)
        let elementos = Escaner().copiasDelRuntimeCodex(en: casa, procesos: Procesos())
        XCTAssertEqual(elementos.count, 1)
        let el = try XCTUnwrap(elementos.first)
        guard case .clonar(let g) = el.accion else { return XCTFail("Solo debe ofrecer clones APFS") }
        XCTAssertEqual(Set(([g] + g.otros).map(\.original.ruta)), [origen.path, fuente.path])
        XCTAssertEqual(Set(el.rutas.map(\.path)), [a.path, b.path, modulo.path])
        XCTAssertEqual(el.prevision?.ahorro, Int64(datos.count * 2 + pequeno.count))
    }

    func testMismoNombreOUnEnlaceNoAcreditanIdentidad() throws {
        let casa = try entorno()
        _ = try archivo(casa, generacion("a") + "/" + pieza, datos)
        var distinta = datos
        distinta[distinta.count / 2] ^= 1
        _ = try archivo(casa, principal + "/dependencies/modulo.wasm", distinta)
        _ = try archivo(casa, generacion("b") + "/" + pieza, distinta)
        _ = try archivo(casa, generacion("c") + "/runtime/node_modules/otro/modulo.wasm", datos)
        _ = try archivo(casa, "privado/" + pieza, datos)
        try fm.createSymbolicLink(at: casa.appendingPathComponent(generacion("d")),
                                  withDestinationURL: casa.appendingPathComponent("privado"))
        _ = try archivo(casa, generaciones + "/exports/" + pieza, datos)
        _ = try archivo(casa, generacion("e") + "/exports/" + pieza, datos)
        let enlace = try archivo(casa, generacion("f") + "/" + pieza, datos)
        try fm.linkItem(at: enlace, to: casa.appendingPathComponent("otra"))
        // El único emparejamiento válido es b con el principal, ambos con el byte distinto.
        let escaner = Escaner()
        let elementos = escaner.copiasDelRuntimeCodex(en: casa, procesos: Procesos())
        XCTAssertEqual(elementos.count, 1)
        let copia = try XCTUnwrap(elementos.first)
        XCTAssertEqual(copia.rutas.map(\.path), [casa.appendingPathComponent(generacion("b") + "/" + pieza).path])
        var procesos = Procesos()
        procesos.fiable = false
        XCTAssertTrue(escaner.copiasDelRuntimeCodex(en: casa, procesos: procesos).isEmpty)
    }

    func testElUmbralDelGrupoSigueSiendoUnMegabyte() throws {
        let casa = try entorno()
        for letra in ["a", "b"] {
            _ = try archivo(casa, generacion(letra) + "/" + pieza, Data(repeating: 1, count: 32_768))
        }
        XCTAssertTrue(Escaner().copiasDelRuntimeCodex(en: casa, procesos: Procesos()).isEmpty)
    }

    func testMaximoReservaElOrigenAlternativoSinBloquearLaClonacion() throws {
        let casa = try entorno()
        let origen = try archivo(casa, generacion("a") + "/" + pieza, datos)
        _ = try archivo(casa, generacion("b") + "/" + pieza, datos)
        _ = try archivo(casa, generacion("c") + "/" + pieza, datos)
        var union = try XCTUnwrap(Escaner().copiasDelRuntimeCodex(en: casa, procesos: Procesos()).first)
        XCTAssertEqual(union.copiasExigidas.map(\.ruta), [origen.path])
        let reserva = try XCTUnwrap(union.copiasExigidas.first)
        XCTAssertTrue(reserva.sigueIgual)
        union.marcable = true
        union.tamano = try XCTUnwrap(union.tamanoFijo)
        let borrado = Elemento(nombre: "Carpeta del origen", detalle: "", consecuencia: "",
                               rutas: [casa.appendingPathComponent(generacion("a"))], tamanosRutas: [1_048_576],
                               tamano: 1_048_576, categoria: .cachesApps, riesgo: .seguro, marcable: true)
        let visibles = [union, borrado]
        let lote = LoteMaximo(plan: .calcular(visibles), visibles: visibles, indice: nil, bloqueos: [], bloqueoGradle: nil)
        XCTAssertEqual(lote.inmediatos.map(\.id), [union.id])
        XCTAssertTrue(lote.excluidos.contains(borrado.id))
        XCTAssertEqual(lote.bytesInmediatos, union.tamano)
        try Data(repeating: 0x48, count: datos.count).write(to: origen)
        XCTAssertFalse(reserva.sigueIgual)
    }
}
