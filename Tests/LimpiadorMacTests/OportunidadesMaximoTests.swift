import Foundation
import XCTest
@testable import LimpiadorMac

final class OportunidadesMaximoTests: XCTestCase {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: "/private/tmp/lm-revision-\(UUID().uuidString)", isDirectory: true)
    let despues = Date(timeIntervalSinceNow: 3 * 3600)

    override func setUpWithError() throws {
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func candidatos(_ procesos: Procesos = Procesos(), existentes: [Elemento] = []) -> [Elemento] {
        OportunidadesMaximo.elementos(procesos: procesos, existentes: existentes, rutasPATH: [], casa: base, ahora: despues)
    }

    func testCargoSinBloqueoExigeIndiceArchivoYFuentesYEleccionIndividual() throws {
        let indice = "index.crates.io-1949cf8c6b5b557f"
        let registro = base.appendingPathComponent(".cargo/registry")
        let carpeta = registro.appendingPathComponent("src/\(indice)/prueba-1.2.3")
        let fuente = carpeta.appendingPathComponent("src/lib.rs")
        let comprimido = registro.appendingPathComponent("cache/\(indice)/prueba-1.2.3.crate")
        let config = registro.appendingPathComponent("index/\(indice)/config.json")
        let ficha = registro.appendingPathComponent("index/\(indice)/.cache/pr/ue/prueba")
        for url in [fuente, comprimido, ficha] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        // Mismo tar sintético de dos archivos que usa CargoVerificadoTests.
        let archivo = "H4sIAAAAAAAC/+3TsQ6CMBRA0c58RcOkg0AR2Jz8DONQCCIRKSngYvx3gUWjqyFR71le89a+29g+T/VKeaG39rfaFsbrzLkSnxQMkiia5uB1BkEcPd7jXqk4VkIGYgZ922krpfhTu0ZnJ13ke6fW51xupNtMF+E6l9y2panH1XQdriPwc5rn/lub+VWZeradt/9QvfWvEvqf5f/7VB5qeTSVXizl9UbkAAAAAAAAAAAAAAAA3+UOlSaTOgAoAAA="
        let huella = "26a1715a963fe07c72c522371924d80bbe6e3ae6c6335203f294b515a5fdf5e8"
        try XCTUnwrap(Data(base64Encoded: archivo)).write(to: comprimido)
        try Data("[package]\nname = \"prueba\"\nversion = \"1.2.3\"\n".utf8).write(to: carpeta.appendingPathComponent("Cargo.toml"))
        try Data("pub fn hola() {}\n".utf8).write(to: fuente)
        try Data(#"{"v":1}"#.utf8).write(to: carpeta.appendingPathComponent(".cargo-ok"))
        try Data(#"{"dl":"https://static.crates.io/crates","api":"https://crates.io"}"#.utf8).write(to: config)
        func indiceLocal(_ checksum: String) -> Data {
            let fila = "etag: abc\0" + "1.2.3\0{\"name\":\"prueba\",\"vers\":\"1.2.3\",\"cksum\":\"\(checksum)\"}\0"
            return Data([3, 2, 0, 0, 0]) + Data(fila.utf8)
        }
        try indiceLocal(String(repeating: "0", count: 64)).write(to: ficha)
        XCTAssertTrue(candidatos().isEmpty)
        try indiceLocal(huella).write(to: ficha)
        let el = try XCTUnwrap(candidatos().first)
        XCTAssertTrue(candidatos(existentes: [el]).isEmpty)
        XCTAssertTrue(ArchivosMaximo.opcional(el))
        XCTAssertFalse(el.seleccionado)
        XCTAssertTrue(el.vaSiempreALaPapelera)
        XCTAssertEqual(el.rutas.map(\.path), [carpeta.path])
        XCTAssertEqual(el.copiasExigidas.map(\.ruta), [comprimido.path])
        func permite(_ e: Elemento, maximo: Bool = true, procesos: Procesos = Procesos()) -> Bool {
            OportunidadesMaximo.permite(e, maximo: maximo, procesos: procesos, casa: base, ahora: despues)
        }
        XCTAssertTrue(permite(el))
        XCTAssertFalse(permite(el, maximo: false))
        var procesos = Procesos()
        procesos.abiertos = ArchivosAbiertos.indexar(pids: [91223], nombres: [91223: "Editor"],
            terminales: [], todos: true) { _ in (nil, [fuente.path]) }
        XCTAssertFalse(permite(el, procesos: procesos))
        var modificado = el
        modificado.riesgo = .seguro
        XCTAssertFalse(permite(modificado))
        modificado = el
        modificado.oportunidad = nil
        XCTAssertFalse(permite(modificado))
        try Data("pub fn otro() {}\n".utf8).write(to: fuente)
        XCTAssertFalse(permite(el))
        XCTAssertTrue(candidatos().isEmpty)
        try Data("pub fn hola() {}\n".utf8).write(to: fuente)
        try Data("{}".utf8).write(to: config)
        XCTAssertTrue(candidatos().isEmpty)
    }

    func testEnlaceAUnaCopiaImpideRetirarElComando() throws {
        let viejo = base.appendingPathComponent("agy.1234.old")
        try Data("archivo".utf8).write(to: viejo)
        XCTAssertTrue(OportunidadesMaximo.sinAlias(viejo.path, carpetas: [base.path]))
        try fm.createSymbolicLink(at: base.appendingPathComponent("utilidad"), withDestinationURL: viejo)
        XCTAssertFalse(OportunidadesMaximo.sinAlias(viejo.path, carpetas: [base.path]))
    }

    func testOpenCodeExigeInventarioYRechazaArchivosEjecutables() throws {
        let raiz = base.appendingPathComponent(".local/share/opencode/shell/" + String(repeating: "a", count: 40))
        let salida = raiz.appendingPathComponent("sh_1234567890ab.out")
        try fm.createDirectory(at: raiz, withIntermediateDirectories: true)
        try Data("salida".utf8).write(to: salida)
        var el = try XCTUnwrap(ArchivosMaximo.resultados(casa: base, ahora: despues).first)
        XCTAssertTrue(ArchivosMaximo.vigente(el, maximo: true, procesos: Procesos(), casa: base, ahora: despues))
        el.oportunidad = .salidas(Data([1]))
        XCTAssertFalse(ArchivosMaximo.vigente(el, maximo: true, procesos: Procesos(), casa: base, ahora: despues))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: salida.path)
        XCTAssertTrue(ArchivosMaximo.resultados(casa: base, ahora: despues).isEmpty)
    }

    func testCambioDelClientePlaywrightInvalidaElSelloSinCambiarLaRevisionHuerfana() throws {
        let cache = base.appendingPathComponent("ms-playwright")
        let links = cache.appendingPathComponent(".links")
        let cliente = base.appendingPathComponent("proyecto/playwright-core")
        for url in [links, cliente, cache.appendingPathComponent("chromium-1259")] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let enlace = links.appendingPathComponent(String(repeating: "a", count: 40))
        try Data((base.path + "/anterior/playwright-core").utf8).write(to: enlace)
        func inventario(_ rev: String) throws -> PlaywrightMaximo.InventarioClientes {
            let datos = "{\"browsers\":[{\"name\":\"chromium\",\"revision\":\"\(rev)\"}]}"
            try Data(datos.utf8).write(to: cliente.appendingPathComponent("browsers.json"))
            return try XCTUnwrap(PlaywrightMaximo.inventarioClientes(cache: cache.path, casa: base.path, clientes: [cliente.path], entorno: [:]))
        }
        let inicial = try inventario("1234")
        let cambiado = try inventario("1200")
        XCTAssertEqual(inicial.candidatas, ["chromium-1259"])
        XCTAssertEqual(inicial.candidatas, cambiado.candidatas)
        XCTAssertNotEqual(inicial.sello, cambiado.sello)
        let actual = try inventario("1259")
        XCTAssertTrue(actual.candidatas.isEmpty)
    }
}
