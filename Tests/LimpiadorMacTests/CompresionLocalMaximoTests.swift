import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CompresionLocalMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private let casa = Rutas.enHome("lm-local-" + UUID().uuidString)
    private var despues: Date { Date(timeIntervalSinceNow: 90_000) }
    private let datos = Data(repeating: 65, count: 2_000_000)

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: casa.path) { try fm.removeItem(at: casa) }
        try super.tearDownWithError()
    }

    @discardableResult
    private func crear(_ ruta: String, _ contenido: Data) throws -> URL {
        let u = casa.appendingPathComponent(ruta)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contenido.write(to: u)
        return u
    }

    private func analizar(_ p: Procesos = Procesos()) -> [Elemento] {
        CompresionLocalMaximo.elementos(procesos: p, casa: casa, ahora: despues)
    }

    func testLaCopiaLZFSEConservaLosBytesSinReservaSobranteAlFinal() throws {
        // Mezclar datos compresibles y ruido para que la bifurcación crezca por partes.
        var semilla: UInt32 = 123
        var bloque = Data(repeating: 65, count: 32_768)
        for _ in 0..<32_768 {
            semilla = semilla &* 1_664_525 &+ 1_013_904_223
            bloque.append(UInt8(semilla >> 24))
        }
        var contenido = Data()
        for _ in 0..<46 { contenido.append(bloque) }
        let original = try crear("origen", contenido)
        let destino = casa.appendingPathComponent("comprimido")
        let estado = try XCTUnwrap(Compresor.EstadoArchivo(ruta: original.path))
        XCTAssertTrue(Compresor.comprimirArchivoLZFSE(origen: original.path, destino: destino.path, estadoEsperado: estado))
        XCTAssertEqual(try Data(contentsOf: destino), contenido)
        XCTAssertEqual(try Data(contentsOf: original), contenido)
        var info = stat()
        XCTAssertEqual(stat(destino.path + "/..namedfork/rsrc", &info), 0)
        XCTAssertGreaterThan(info.st_size, 1_000_000)
        XCTAssertLessThanOrEqual(Int64(info.st_blocks) * 512, ((info.st_size + 4095) / 4096) * 4096)
    }

    func testOpenCodeSoloUnaAccionYElMismoGrupo() throws {
        let raiz = ".local/share/opencode/shell/" + String(repeating: "a", count: 40)
        let u = try crear(raiz + "/sh_0123456789ab.out", datos)
        XCTAssertTrue(CompresionLocalMaximo.elementos(procesos: Procesos(), casa: casa).isEmpty)
        var el = try XCTUnwrap(analizar().first)
        guard case .comprimir(let c) = el.accion else { return XCTFail("Falta la compresión") }
        let local = try XCTUnwrap(c.localMaximo)
        XCTAssertEqual(el.prevision?.archivos.map(\.ruta), [u.path])
        XCTAssertFalse(local.permite(el, maximo: false, procesos: Procesos(), ahora: despues))
        XCTAssertTrue(local.permite(el, maximo: true, procesos: Procesos(), ahora: despues))
        el.marcable = true
        el.seleccionado = false
        let papelera = try XCTUnwrap(ArchivosMaximo.resultados(casa: casa, ahora: despues).first)
        let grupo = [el, papelera]
        func lote(_ elegir: Bool = false, comprimir: Bool = true) -> LoteMaximo {
            LoteMaximo(plan: PlanMaximo.calcular(grupo), visibles: grupo, indice: nil, bloqueos: [],
                       bloqueoGradle: nil, comprimir: comprimir, resultados: elegir ? [papelera.id] : [])
        }
        XCTAssertEqual(lote().usuario.map(\.id), [el.id])
        XCTAssertGreaterThan(lote().bytesInmediatos, 0)
        XCTAssertTrue(lote(comprimir: false).usuario.isEmpty)
        XCTAssertEqual(lote(true).usuario.map(\.id), [papelera.id])
        XCTAssertEqual(lote(true).bytesInmediatos, 0)
        try crear(raiz + "/historial.sqlite", datos)
        XCTAssertFalse(local.permite(el, maximo: true, procesos: Procesos(), ahora: despues))
        XCTAssertTrue(analizar().isEmpty)
    }

    func testCargoExigeRegistroYMarcadoresValidosYRespetaEnlaces() throws {
        let raiz = ".cargo/registry/src/index.crates.io-1949cf8c6b5b557f/prueba-1.2.3/"
        let lib = try crear(raiz + "x.lib", datos)
        let asm = try crear(raiz + "src/x.S", datos)
        try crear(raiz + "datos.sqlite", datos)
        try crear(raiz + "Cargo.toml", Data("[package]".utf8))
        XCTAssertTrue(analizar().isEmpty)
        let ok = try crear(raiz + ".cargo-ok", Data(#"{"v":1}"#.utf8))
        let el = try XCTUnwrap(analizar().first)
        XCTAssertEqual(Set(el.prevision?.archivos.map(\.ruta) ?? []), [asm.path, lib.path])
        try fm.linkItem(at: lib, to: casa.appendingPathComponent("copia"))
        XCTAssertEqual(analizar().first?.prevision?.archivos.map(\.ruta), [asm.path])
        try Data("{}".utf8).write(to: ok)
        XCTAssertTrue(analizar().isEmpty)
    }

    func testGeminiYTeclaNoAdmitenArbolesArbitrariosNiRaicesSustituidas() throws {
        let gemini = ".gemini/python-runtime/cpython-3.13.18+20261026/python/"
        let tecla = ".cache/tecla-sdk/android-35/"
        try crear(gemini + "lib/python3.13/modulo.py", datos)
        try crear(tecla + "android.jar", Data([0x50, 0x4b, 3, 4]) + datos)
        try crear(tecla + "privado.jar", datos)
        XCTAssertTrue(analizar().isEmpty)
        try crear(tecla + "source.properties", Data("Pkg.Revision=35.0.1\n".utf8))
        let cabecera = Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 8, 0, 0, 0])
        let binario = try crear(gemini + "bin/python3.13", cabecera + datos)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        var p = Procesos()
        p.fiable = false
        XCTAssertTrue(analizar(p).isEmpty)
        let elementos = analizar()
        XCTAssertEqual(elementos.count, 2)
        let sdk = try XCTUnwrap(elementos.first { $0.rutaPrincipal.lastPathComponent == "android-35" })
        XCTAssertEqual(sdk.prevision?.archivos.map { Rutas.nombre($0.ruta) }, ["android.jar"])
        guard case .comprimir(let comp) = sdk.accion else { return XCTFail("Falta el SDK") }
        let local = try XCTUnwrap(comp.localMaximo)
        XCTAssertTrue(local.disponible(Procesos()))
        try fm.moveItem(at: sdk.rutaPrincipal, to: casa.appendingPathComponent("antiguo"))
        try crear(tecla + "source.properties", Data("Pkg.Revision=35.0.1\n".utf8))
        try crear(tecla + "android.jar", Data([0x50, 0x4b, 3, 4]) + datos)
        XCTAssertFalse(local.disponible(Procesos()))
    }
}
