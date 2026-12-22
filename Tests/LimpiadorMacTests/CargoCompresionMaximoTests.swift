import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CargoCompresionMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private let casa = Rutas.enHome("lm-cargo-comp-" + UUID().uuidString)
    private let id = "index.crates.io-1949cf8c6b5b557f"
    private var indice: String { ".cargo/registry/index/\(id)/" }
    private var paquete: String { ".cargo/registry/src/\(id)/ejemplo-1.2.3/" }
    private var despues: Date { Date(timeIntervalSinceNow: 90_000) }
    private let oficial = Data(#"{"dl":"https://static.crates.io/crates","api":"https://crates.io"}"#.utf8)
    private let documento = Data(repeating: 65, count: 1_500_000)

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

    private func entrada(_ nombre: String = "ejemplo") -> Data {
        var d = Data([3, 2, 0, 0, 0])
        d.append(contentsOf: "etag: \"prueba\"\0".utf8)
        let texto = String(repeating: "texto", count: 3_000)
        for i in 0..<100 {
            d.append(contentsOf: "1.0.\(i)\0".utf8)
            d.append(contentsOf: #"{"name":"\#(nombre)","vers":"1.0.\#(i)","features":{"a":["\#(texto)"]}}"#.utf8)
            d.append(0)
        }
        return d
    }

    private func analizar(_ p: Procesos = Procesos()) -> [Elemento] {
        CompresionLocalMaximo.elementos(procesos: p, casa: casa, ahora: despues)
    }

    func testIndicePublicoEnMaximoSinSolaparPendientesNiAmpliarLaAutorizacion() throws {
        let u = try crear(indice + ".cache/ej/em/ejemplo", entrada())
        let config = try crear(indice + "config.json", oficial)
        XCTAssertTrue(CompresionLocalMaximo.elementos(procesos: Procesos(), casa: casa).isEmpty)
        let pendientes = CompresionLocalMaximo.pendientesCargo(procesos: Procesos(), casa: casa)
        XCTAssertEqual(pendientes.map(\.ruta), [u.path])
        let pendiente = try XCTUnwrap(pendientes.first)
        XCTAssertEqual(pendiente.tipo, .indiceCargo)
        XCTAssertGreaterThan(pendiente.disponibleDesde, Date().addingTimeInterval(86_000))
        XCTAssertTrue(CompresionLocalMaximo.pendientesCargo(procesos: Procesos(), casa: casa, ahora: despues).isEmpty)

        var el = try XCTUnwrap(analizar().first)
        guard case .comprimir(let comp) = el.accion, let local = comp.localMaximo else { return XCTFail() }
        let prevision = try XCTUnwrap(el.prevision)
        XCTAssertEqual(prevision.archivos.map(\.ruta), [u.path])
        XCTAssertEqual(prevision.ahorro, pendiente.ahorro)
        XCTAssertGreaterThan(prevision.ahorro, 1_000_000)
        XCTAssertEqual(AreaMaximo.identificar(el), .cargo)
        XCTAssertTrue(comp.autoriza(casa.appendingPathComponent(indice + ".cache")))
        XCTAssertFalse(comp.autoriza(config.deletingLastPathComponent()))
        XCTAssertTrue(local.permite(el, maximo: true, procesos: Procesos()))
        XCTAssertFalse(local.permite(el, maximo: false, procesos: Procesos()))
        el.marcable = true
        el.seleccionado = false
        let lote = LoteMaximo(plan: PlanMaximo.calcular([el]), visibles: [el], indice: nil, bloqueos: [], bloqueoGradle: nil)
        XCTAssertEqual(lote.bytesInmediatos, prevision.ahorro)

        let autorizados = prevision.autorizados(omitirArboles: [])
        try crear(indice + ".cache/3/d/dos", entrada("dos"))
        try entrada().write(to: u, options: .atomic)
        XCTAssertTrue(Compresor.buscar(comp, abiertos: .init(), ahora: despues, autorizados: autorizados).candidatos.isEmpty)
        try Data("{}".utf8).write(to: config)
        XCTAssertFalse(local.permite(el, maximo: true, procesos: Procesos()))
    }

    func testIndiceRechazaRegistroPrivadoFormatoInvalidoNombreAjenoYEnlaces() throws {
        let entradaValida = entrada()
        let u = try crear(indice + ".cache/ej/em/ejemplo", entradaValida)
        let config = try crear(indice + "config.json", Data(#"{"dl":"https://privado.invalid"}"#.utf8))
        XCTAssertTrue(analizar().isEmpty)
        try oficial.write(to: config)
        try fm.linkItem(at: u, to: casa.appendingPathComponent("otro"))
        try crear(indice + ".cache/pr/ue/prueba", entradaValida)
        try crear(indice + ".cache/ma/la/ruta", entrada("ruta"))
        try crear(indice + ".cache/1/x", entrada("x").dropLast())
        try crear(indice + ".cache/2/xx", documento)
        try crear(indice + ".cache/credentials.toml", documento)
        try crear(".cargo/credentials.toml", documento)
        try crear(".cargo/registry/index/privado/config.json", oficial)
        try crear(".cargo/registry/index/privado/.cache/ej/em/ejemplo", entradaValida)
        XCTAssertTrue(analizar().isEmpty)
        XCTAssertTrue(CompresionLocalMaximo.pendientesCargo(procesos: Procesos(), casa: casa).isEmpty)
    }

    func testDocumentosSoloDentroDePaquetesVerificadosYConRustInactivo() throws {
        let manifiesto = try crear(paquete + "Cargo.toml", Data("[workspace]".utf8))
        let doc = try crear(paquete + "docs/README.md", documento)
        try crear(paquete + "credentials.toml", documento)
        try crear(paquete + ".cargo/config.toml", documento)
        let binario = try crear(paquete + "setup.py", documento)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)
        let marca = try crear(paquete + ".cargo-ok", Data(#"{"v":1}"#.utf8))
        XCTAssertTrue(analizar().isEmpty)
        try Data("[package]\nname = \"ejemplo\"\n".utf8).write(to: manifiesto)
        let el = try XCTUnwrap(analizar().first)
        XCTAssertEqual(el.prevision?.archivos.map(\.ruta), [doc.path])
        XCTAssertTrue(el.prevision?.autorizados(omitirArboles: [casa.appendingPathComponent(paquete).path]).isEmpty == true)
        try crear(indice + "config.json", oficial)
        try crear(indice + ".cache/ej/em/ejemplo", entrada())
        var p = Procesos()
        var apps: [String: Procesos.InfoApp] = [:]
        p.programas = [.init(pid: 80112, ruta: "/usr/bin/cargo", apps: &apps)]
        XCTAssertTrue(analizar(p).isEmpty)
        XCTAssertTrue(CompresionLocalMaximo.pendientesCargo(procesos: p, casa: casa).isEmpty)
        guard case .comprimir(let comp) = el.accion else { return XCTFail() }
        XCTAssertFalse(try XCTUnwrap(comp.localMaximo).permite(el, maximo: true, procesos: p))
        try fm.removeItem(at: marca)
        XCTAssertTrue(Compresor.buscar(comp, abiertos: .init(), ahora: despues).candidatos.isEmpty)
    }
}
