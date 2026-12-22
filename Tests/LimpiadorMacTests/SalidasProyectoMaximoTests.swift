import Foundation
import XCTest
@testable import LimpiadorMac

final class SalidasProyectoMaximoTests: XCTestCase {
    private let raiz = URL(fileURLWithPath: "/private/tmp/lm-entregas-\(UUID().uuidString)")
    private let fm = FileManager.default
    private let antigua = Date(timeIntervalSinceNow: -45 * 86_400)
    private let datos = Data(repeating: 97, count: 1_200_000)

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: raiz.path) { try fm.removeItem(at: raiz) }
        try super.tearDownWithError()
    }

    private func crear(_ ruta: String, _ contenido: Data) throws {
        let archivo = raiz.appendingPathComponent(ruta)
        try fm.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contenido.write(to: archivo)
    }

    private func clasificar(_ carpetas: [String], _ tipos: [(String, TipoArtefacto)], actividad: Date?) throws -> [Elemento] {
        let urls = try XCTUnwrap(fm.enumerator(at: raiz, includingPropertiesForKeys: nil))
        for case let u as URL in urls {
            try fm.setAttributes([.modificationDate: antigua], ofItemAtPath: u.path)
        }
        let c = Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: Procesos(), accesoTotal: false)
        var elementos = Escaner().clasificarRestoProyecto("Ejemplo", raiz: raiz.path,
            rutas: carpetas.map { raiz.appendingPathComponent($0) },
            artefactos: tipos.map { Artefacto(ruta: raiz.appendingPathComponent($0.0).path, tipo: $0.1) },
            actividad: actividad, perdidos: [], enGit: [], c)
        for i in elementos.indices {
            elementos[i].tamano = elementos[i].tamanosRutas.reduce(0, +)
            Evaluador.evaluar(&elementos[i], c)
        }
        return elementos
    }

    private func lote(_ elementos: [Elemento]) -> LoteMaximo {
        LoteMaximo(plan: PlanMaximo.calcular(elementos), visibles: elementos, indice: nil,
                   bloqueos: [], bloqueoGradle: nil, incluirOptIn: true, agresivos: true)
    }

    func testDistOutEInformesNuncaSeMarcanPorEdadNiPorFaltaDeFecha() throws {
        try crear("package.json", Data("{}".utf8))
        let zip = try XCTUnwrap(Data(base64Encoded:
            "UEsDBBQAAAAIABO2k11cRkuCGAAAABYAAAALAAAAZW50cmVnYS50eHQrzs/JV0ityCwuSVVILS5JVEjOL8hMBABQSwECFAMUAAAACAATtpNdXEZLghgAAAAWAAAACwAAAAAAAAAAAAAAgAEAAAAAZW50cmVnYS50eHRQSwUGAAAAAAEAAQA5AAAAQQAAAAAA"))
        try crear("dist/entrega.zip", zip)
        try crear("dist/programa.js", datos)
        try crear("out/unico.csv", datos)
        try crear("coverage/index.html", datos)
        try crear("build/modulo/reports/resultado.xml", datos)
        for actividad: Date? in [antigua, Date(timeIntervalSinceNow: -3 * 86_400), nil] {
            let elementos = try clasificar(["dist", "out", "coverage", "build/modulo/reports"],
                [("dist", .compilacion), ("out", .compilacion), ("coverage", .pruebas), ("build", .compilacion)],
                actividad: actividad)
            XCTAssertEqual(elementos.count, 4)
            XCTAssertTrue(lote(elementos).usuario.isEmpty)
            for el in elementos {
                XCTAssertEqual(el.nivel, .nunca)
                XCTAssertFalse(el.seleccionado)
                XCTAssertFalse(el.marcable)
                XCTAssertTrue(el.vaSiempreALaPapelera)
                XCTAssertTrue(PlanMaximo.borraSalidas([el]))
                XCTAssertFalse(Escaner.conservaRequisitosProyecto(el))
                if actividad == nil { XCTAssertTrue(el.motivos.contains { $0.etiqueta == "Actividad desconocida" }) }
            }
            var salida = try XCTUnwrap(elementos.first { $0.rutaPrincipal.lastPathComponent == "dist" })
            salida.seleccionado = true
            XCTAssertTrue(Escaner.conservaRequisitosProyecto(salida))
            XCTAssertEqual(lote([salida]).bytesInmediatos, 0)
            XCTAssertTrue(lote([salida]).aPapelera.contains(salida.rutaPrincipal.path))
            salida.riesgo = .seguro
            salida.marcable = true
            salida.nivel = .normal
            XCTAssertFalse(Escaner.conservaRequisitosProyecto(salida))
        }
    }

    func testLaEntregaNoArrastraUnaDependenciaVerificadaNiUnaCache() throws {
        try crear("package.json", Data(#"{"dependencies":{"demo":"1.0.0"}}"#.utf8))
        try crear("node_modules/demo/package.json", Data(#"{"name":"demo","version":"1.0.0"}"#.utf8))
        try crear("node_modules/demo/lib.js", datos)
        try crear("node_modules/.vite/deps/cache.js", datos)
        try crear("dist/entrega.zip", datos)
        let modulos = raiz.appendingPathComponent("node_modules")
        let rutas = ["dist", "node_modules/demo"]
        let tipos: [(String, TipoArtefacto)] = [("dist", .compilacion), ("node_modules", .node)]
        XCTAssertTrue(lote(try clasificar(rutas, tipos, actividad: antigua)).usuario.isEmpty)
        try crear("bun.lock", Data(#"{"packages":{"demo":["demo@1.0.0"]}}"#.utf8))
        let partes = Escaner.partesNode(modulos)
        let intermedios = Escaner.intermediosPorActividad(partes.caches, indice: Indice())
        XCTAssertEqual(intermedios.otros.map(\.lastPathComponent), [".vite"])
        let permitidos = lote(try clasificar(rutas, tipos, actividad: antigua)).usuario
        XCTAssertEqual(permitidos.flatMap(\.rutas).map(\.path), partes.dependencias.map(\.path))
        XCTAssertEqual(permitidos.count, 1)
        XCTAssertTrue(Escaner.conservaRequisitosProyecto(try XCTUnwrap(permitidos.first)))
    }
}
