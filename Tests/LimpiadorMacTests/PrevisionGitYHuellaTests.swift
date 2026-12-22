import Foundation
import XCTest
@testable import LimpiadorMac

final class PrevisionGitYHuellaTests: XCTestCase {
    private let cuenta: [String: Int64] = [
        "count": 1_000, "size": 8_192, "in-pack": 25_000, "packs": 1,
        "size-pack": 140_000, "prune-packable": 0
    ]
    private let repo = "/prueba/Library/Taps/ejemplo/repositorio"

    private func preferencias() throws -> UserDefaults {
        let dominio = "PruebaGitYHuella." + UUID().uuidString
        let resultado = try XCTUnwrap(UserDefaults(suiteName: dominio))
        addTeardownBlock { resultado.removePersistentDomain(forName: dominio) }
        return resultado
    }

    private func objetos(_ repo: String) -> HistorialGit.Objetos? {
        .init(asignado: 152_000_000, privado: 152_000_000, desperdicio: 1_800_000)
    }

    func testUnPackGrandeSinSueltosNoAportaAhorro() throws {
        let prefs = try preferencias()
        var datos = cuenta
        datos["count"] = 0
        datos["size"] = 0
        for packs: Int64 in [1, 5] {
            datos["packs"] = packs
            let estado = try XCTUnwrap(GitHomebrew(datos))
            XCTAssertNil(estado.estimacion(repo: repo, minimo: 1_000_000, en: prefs) { _ in
                XCTFail("No se debe recorrer el historial ya empaquetado")
                return nil
            })
        }
        datos["size"] = .max
        XCTAssertNil(GitHomebrew(datos))
        datos["size"] = -1
        XCTAssertNil(GitHomebrew(datos))
        XCTAssertNil(GitHomebrew([:]))
    }

    func testSoloCuentaHolguraMedidaYDescuentaMargenDeIndice() throws {
        let prefs = try preferencias()
        let estado = try XCTUnwrap(GitHomebrew(cuenta))
        XCTAssertEqual(estado.estimacion(repo: repo, minimo: 1_000_000, en: prefs, analizar: objetos), 1_736_000)
        XCTAssertEqual(estado.necesario, 1_000_000_000 + (8_192 + 140_000) * 1024)
        XCTAssertNil(estado.estimacion(repo: repo, minimo: 1_000_000, en: prefs) { _ in nil })
        XCTAssertNil(estado.estimacion(repo: repo, minimo: 1_000_000, en: prefs) { _ in
            .init(asignado: 152_000_000, privado: 152_000_000, desperdicio: 1_000_000)
        })
        XCTAssertNil(estado.estimacion(repo: repo, minimo: 1_000_000, en: prefs) { _ in
            .init(asignado: 152_000_000, privado: 110_000_000, desperdicio: 1_800_000)
        })
    }

    func testTrasCeroSeUsanEstadisticasFinalesSoloDeEseRepositorio() throws {
        let prefs = try preferencias()
        let anterior = try XCTUnwrap(GitHomebrew(cuenta))
        var post = cuenta
        post["in-pack"] = 25_100
        let final = try XCTUnwrap(GitHomebrew(post))
        GitHomebrew.registrar(repo: repo, antes: 100, despues: 0, cuentaFinal: post, en: prefs)
        XCTAssertNotNil(final.estimacion(repo: repo, minimo: 1_000_000, en: prefs, analizar: objetos))
        GitHomebrew.registrar(repo: repo, antes: 100, despues: 100, cuentaFinal: post, en: prefs)
        XCTAssertNil(final.estimacion(repo: repo, minimo: 1_000_000, en: prefs) { _ in
            XCTFail("No se debe repetir el análisis costoso con estadísticas idénticas")
            return nil
        })
        XCTAssertNotNil(anterior.estimacion(repo: repo, minimo: 1_000_000, en: prefs, analizar: objetos))
        XCTAssertNotNil(final.estimacion(repo: repo + "2", minimo: 1_000_000, en: prefs, analizar: objetos))
        GitHomebrew.registrar(repo: repo, antes: 100, despues: 90, cuentaFinal: post, en: prefs)
        XCTAssertNotNil(final.estimacion(repo: repo, minimo: 1_000_000, en: prefs, analizar: objetos))
    }

    func testHuellaDistingueReaperturaYCrecimientoPosterior() throws {
        let prefs = try preferencias()
        let alCerrar = HuellaMaximo(bytes: ["Brave": 300_000_000, "ChatGPT": 100_000_000])
        let antes = HuellaMaximo(bytes: ["Brave": 0, "ChatGPT": 0])
        let despues = HuellaMaximo(bytes: ["Brave": 60_000_000, "Bun": 0])
        let avisos = despues.alReabrir(desde: antes, cierre: alCerrar)
        XCTAssertEqual(avisos.count, 1)
        XCTAssertTrue(avisos.first?.contains(Formato.bytes(240_000_000)) == true)
        despues.guardar(alCerrar: alCerrar, en: prefs)
        let siguiente = HuellaMaximo(bytes: ["Brave": 120_000_000, "Bun": 49_999_999, "Nueva": 90_000_000])
        let cambios = siguiente.crecimiento(en: prefs)
        XCTAssertEqual(cambios.count, 1)
        XCTAssertTrue(cambios.first?.contains(Formato.bytes(60_000_000)) == true)
        XCTAssertTrue(cambios.first?.contains(Formato.bytes(180_000_000)) == true)
        despues.guardar(en: prefs)
        XCTAssertEqual(siguiente.crecimiento(en: prefs), ["Brave +\(Formato.bytes(60_000_000))"])
    }

    func testHuellaSoloMideAppsCerradasSinSeguirEnlaces() throws {
        let fm = FileManager.default
        let temporal = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporal) }
        let casa = URL(fileURLWithPath: Rutas.real(temporal))
        let caches = casa.appendingPathComponent("Library/Caches")
        let codex = caches.appendingPathComponent("Codex")
        try fm.createDirectory(at: codex, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 16_384).write(to: codex.appendingPathComponent("temporal"))
        try fm.createSymbolicLink(at: caches.appendingPathComponent("BraveSoftware"), withDestinationURL: codex)
        let brave = HuellaMaximo.medirApps(["com.brave.browser"], en: casa)
        XCTAssertNil(brave.bytes["Brave"])
        XCTAssertNil(brave.bytes["ChatGPT"])
        let entorno = casa.appendingPathComponent("Library/Application Support/Codex/artifact-sessions/runtime-generations")
        try fm.createDirectory(at: entorno, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 32_768).write(to: entorno.appendingPathComponent("modulo"))
        let chat = HuellaMaximo.medirApps(["com.openai.codex"], en: casa)
        XCTAssertEqual(chat.bytes, ["ChatGPT": Tamanos.recorriendo(codex.path),
                                    "Entornos de artefactos de Codex": Tamanos.recorriendo(entorno.path)])
    }
}
