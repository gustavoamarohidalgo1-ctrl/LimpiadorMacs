import Foundation
import XCTest
@testable import LimpiadorMac

final class HuellaRuntimeCodexTests: XCTestCase {
    private let fm = FileManager.default
    private let datos = Data(repeating: 0x47, count: 2_097_152)

    private func casaTemporal() throws -> URL {
        let temporal = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporal, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: temporal) }
        return URL(fileURLWithPath: Rutas.real(temporal))
    }

    private func preferencias() throws -> UserDefaults {
        let dominio = "PruebaHuellaCodex." + UUID().uuidString
        let resultado = try XCTUnwrap(UserDefaults(suiteName: dominio))
        addTeardownBlock { resultado.removePersistentDomain(forName: dominio) }
        return resultado
    }

    private func archivo(_ base: URL, _ ruta: String) throws -> URL {
        let url = base.appendingPathComponent(ruta)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try datos.write(to: url)
        return url
    }

    func testDetectaRegeneracionDespuesDeClonarConIgualTamanoAsignado() throws {
        let casa = try casaTemporal()
        let p = try preferencias()
        let base = casa.appendingPathComponent(HuellaRuntimeCodex.ruta)
        let original = try archivo(casa, "principal/node")
        let relativo = "runtime/bin/node"
        let antigua = "generation-anterior"
        let copia = try archivo(base, antigua + "/" + relativo)
        let inicial = try XCTUnwrap(HuellaRuntimeCodex.medir(en: casa))
        XCTAssertEqual(inicial.bytes, Int64(datos.count))

        try fm.removeItem(at: copia)
        XCTAssertEqual(clonefile(original.path, copia.path, UInt32(CLONE_NOFOLLOW)), 0)
        let final = HuellaMaximo.medirApps(["com.openai.codex"], en: casa)
        let alTerminar = try XCTUnwrap(final.codex)
        XCTAssertEqual(inicial.generaciones, alTerminar.generaciones)
        XCTAssertEqual(alTerminar.bytes, 0)
        let seguimiento = SeguimientoCodex(inicio: inicial, antesDeReabrir: alTerminar, final: alTerminar)
        final.guardar(seguimientoCodex: seguimiento, en: p)
        XCTAssertFalse(try XCTUnwrap(final.notaCodex(en: p)).contains("Volvieron"))

        _ = try archivo(base, "generation-nueva/" + relativo)
        try fm.removeItem(at: base.appendingPathComponent(antigua))
        let nueva = HuellaMaximo.medirApps(["com.openai.chat"], en: casa)
        XCTAssertEqual(nueva.codex?.bytes, inicial.bytes)
        XCTAssertNotEqual(nueva.codex?.generaciones, inicial.generaciones)
        let nota = try XCTUnwrap(nueva.notaCodex(en: p))
        XCTAssertTrue(nota.contains("Cambió la generación"))
        XCTAssertTrue(nota.contains("Volvieron a ocuparse " + Formato.bytes(inicial.bytes)))
        XCTAssertTrue(nueva.crecimiento(en: p).isEmpty)
        let guardado = String(decoding: try JSONEncoder().encode(seguimiento), as: UTF8.self)
        XCTAssertFalse(guardado.contains(antigua))
        XCTAssertFalse(guardado.contains(casa.path))
        XCTAssertFalse(guardado.contains("node"))
        nueva.guardar(en: p)
        XCTAssertNil(nueva.notaCodex(en: p))
    }

    func testNoSigueEnlacesNiMideExportacionesYRechazaMuestrasIncompletas() throws {
        let casa = try casaTemporal()
        let base = casa.appendingPathComponent(HuellaRuntimeCodex.ruta)
        let externo = try archivo(casa, "externo/runtime/bin/node")
        _ = try archivo(base, "exports/runtime/bin/node")
        _ = try archivo(base, "generation-a/exports/bin/node")
        let compartido = try archivo(base, "generation-a/runtime/node_modules/modulo.js")
        try fm.linkItem(at: compartido, to: casa.appendingPathComponent("otro"))
        try fm.createSymbolicLink(at: base.appendingPathComponent("generation-b"),
                                  withDestinationURL: casa.appendingPathComponent("externo"))
        try fm.createSymbolicLink(at: compartido.deletingLastPathComponent().appendingPathComponent("fs.js"),
                                  withDestinationURL: externo)
        XCTAssertEqual(HuellaRuntimeCodex.medir(en: casa)?.bytes, 0)
        XCTAssertNil(HuellaRuntimeCodex.medir(en: casa, limite: 1))
        XCTAssertNil(HuellaMaximo.medirApps(["com.brave.browser"], en: casa).codex)
        try fm.removeItem(at: base)
        try fm.createSymbolicLink(at: base, withDestinationURL: casa.appendingPathComponent("externo"))
        XCTAssertNil(HuellaRuntimeCodex.medir(en: casa))
    }

    func testReboteInmediatoLimitadoALaReduccionMedidaYSinDobleConteo() throws {
        func muestra(_ bytes: Int64) -> HuellaRuntimeCodex {
            .init(bytes: bytes, generaciones: Data([1]))
        }
        let grupo = "Entornos de artefactos de Codex"
        let inicio = muestra(225_000_000)
        let minima = muestra(5_000_000)
        let final = muestra(245_000_000)
        let seguimiento = SeguimientoCodex(inicio: inicio, antesDeReabrir: minima, final: final)
        let nota = try XCTUnwrap(seguimiento.nota())
        XCTAssertTrue(nota.contains("Volvieron a ocuparse " + Formato.bytes(220_000_000)))
        XCTAssertFalse(nota.contains("Cambió la generación"))
        let despues = HuellaMaximo(bytes: [grupo: final.bytes], codex: final)
        let antes = HuellaMaximo(bytes: [grupo: minima.bytes], codex: minima)
        XCTAssertTrue(despues.alReabrir(desde: antes, cierre: antes).isEmpty)
        let p = try preferencias()
        despues.guardar(seguimientoCodex: seguimiento, en: p)
        let siguiente = HuellaMaximo(bytes: [grupo: 450_000_000], codex: muestra(450_000_000))
        XCTAssertNotNil(siguiente.notaCodex(en: p))
        XCTAssertTrue(siguiente.crecimiento(en: p).isEmpty)
        XCTAssertNil(SeguimientoCodex(inicio: final, antesDeReabrir: nil, final: final).nota())
        XCTAssertNil(SeguimientoCodex(inicio: muestra(-1), antesDeReabrir: nil, final: final).nota())
    }
}
