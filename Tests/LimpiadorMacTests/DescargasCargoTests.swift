import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class DescargasCargoTests: XCTestCase {
    private let fm = FileManager.default
    private let casa = URL(fileURLWithPath: "/private/tmp/lm-descargas-cargo-" + UUID().uuidString)
    private let registro = "index.crates.io-1949cf8c6b5b557f"
    private let huella = "26a1715a963fe07c72c522371924d80bbe6e3ae6c6335203f294b515a5fdf5e8"
    // Mismo .crate artificial de CargoVerificadoTests. No depende de Rust ni de la red.
    private let paquete = Data(base64Encoded: "H4sIAAAAAAAC/+3TsQ6CMBRA0c58RcOkg0AR2Jz8DONQCCIRKSngYvx3gUWjqyFR71le89a+29g+T/VKeaG39rfaFsbrzLkSnxQMkiia5uB1BkEcPd7jXqk4VkIGYgZ922krpfhTu0ZnJ13ke6fW51xupNtMF+E6l9y2panH1XQdriPwc5rn/lub+VWZeradt/9QvfWvEvqf5f/7VB5qeTSVXizl9UbkAAAAAAAAAAAAAAAA3+UOlSaTOgAoAAA=")!
    private var raiz: URL { casa.appendingPathComponent(".cargo/registry") }
    private var config: URL { raiz.appendingPathComponent("index/" + registro + "/config.json") }
    private var indice: URL { raiz.appendingPathComponent("index/" + registro + "/.cache/pr/ue/prueba") }
    private var canonico: URL { raiz.appendingPathComponent("cache/" + registro + "/prueba-1.2.3.crate") }
    private var temporal: URL { canonico.appendingPathExtension("part") }
    private var futuro: Date { Date(timeIntervalSinceNow: 8 * 86_400) }

    private func ficha(nombre: String = "prueba", version: String = "1.2.3", clave: String = "1.2.3",
                       retirar: Bool = false, checksum: String? = nil) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: [
            "name": nombre, "vers": version, "cksum": checksum ?? huella, "yanked": retirar
        ] as [String: Any])
        return Data((clave + "\0").utf8) + json + Data([0])
    }

    private func tabla(_ datos: Data) -> Data {
        Data([3, 2, 0, 0, 0]) + Data("etag: \"pruebas\"\0".utf8) + datos
    }

    override func setUpWithError() throws {
        try fm.createDirectory(at: casa, withIntermediateDirectories: false)
        for u in [indice, canonico] {
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data(#"{"dl":"https://static.crates.io/crates","api":"https://crates.io"}"#.utf8).write(to: config)
        try tabla(ficha()).write(to: indice)
        try paquete.write(to: canonico)
        try paquete.write(to: temporal)
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: casa.path) { try fm.removeItem(at: casa) }
    }

    private func procesos() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    private func informe(_ p: Procesos? = nil) -> DescargasCargo.Informe {
        DescargasCargo.inspeccionar(casa: casa, procesos: p ?? procesos(), ahora: futuro)
    }

    private func elegido() throws -> Elemento {
        var el = try XCTUnwrap(informe().candidatos.first)
        el.marcable = true
        return el
    }

    private func permite(_ el: Elemento, _ p: Procesos? = nil, maximo: Bool = true) -> Bool {
        DescargasCargo.permite(el, maximo: maximo, procesos: p ?? procesos(), casa: casa, ahora: futuro)
    }

    func testConservaLaDescargaCanonicaYCuentaSolamenteElTemporalVerificado() throws {
        let info = informe()
        let el = try elegido()
        XCTAssertEqual(info.vigentes, 1)
        XCTAssertEqual(info.retirados, 0)
        XCTAssertGreaterThan(info.bytesProtegidos, 0)
        XCTAssertTrue(info.detalle.contains("sin conexión"))
        XCTAssertEqual(info.candidatos.count, 1)
        XCTAssertEqual(el.rutas, [temporal])
        XCTAssertEqual(el.copiasExigidas.map(\.ruta), [canonico.path])
        XCTAssertEqual(el.copiasExigidas.map(\.huella), [huella])
        XCTAssertEqual(el.tamanosRutas, [el.tamano])
        XCTAssertTrue(DescargasCargo.reconoce(el, casa: casa))
        XCTAssertTrue(permite(el))
        XCTAssertFalse(permite(el, maximo: false))
        XCTAssertTrue(DescargasCargo.candidatos(casa: casa, procesos: procesos()).isEmpty)
        let borrado = try BorradoVerificado(temporal, analizado: el.creadoParaAnalisis, protegerApps: true)
        try borrado.ejecutar(copias: [temporal.path: el.copiasExigidas], cancelado: { false },
                              sigueLibre: { self.permite(el) })
        XCTAssertFalse(fm.fileExists(atPath: temporal.path))
        XCTAssertEqual(try Data(contentsOf: canonico), paquete)
        XCTAssertTrue(informe().candidatos.isEmpty)
        XCTAssertEqual(informe().bytesProtegidos, info.bytesProtegidos)
    }

    func testSeConservanLasVersionesRetiradasYLasEntradasAmbiguas() throws {
        let el = try elegido()
        try tabla(ficha(retirar: true)).write(to: indice)
        XCTAssertTrue(informe().candidatos.isEmpty)
        XCTAssertEqual(informe().retirados, 1)
        XCTAssertGreaterThan(informe().bytesRetiradosDelIndice, 0)
        XCTAssertEqual(informe().bytesProtegidos, 0)
        XCTAssertFalse(permite(el))
        let fichaValida = try ficha()
        let invalidos = try [ficha(nombre: "otra"), ficha(version: "1.2.4"), ficha(clave: "1.2.4"),
                             ficha(checksum: String(repeating: "a", count: 64)), fichaValida + fichaValida,
                             Data(fichaValida.dropLast()), fichaValida + Data("incompleto".utf8)]
        for datos in invalidos {
            try tabla(datos).write(to: indice)
            XCTAssertFalse(permite(el))
            XCTAssertTrue(informe().candidatos.isEmpty)
            XCTAssertEqual(informe().vigentes, 0)
        }
        try tabla(fichaValida).write(to: indice)
        try Data(#"{"dl":"https://example.invalid","api":"https://crates.io"}"#.utf8).write(to: config)
        XCTAssertTrue(informe().candidatos.isEmpty)
        XCTAssertFalse(permite(el))
    }

    func testVetaCambiosDeSeleccionRaicesCompletasYPerdidaDeLaCopia() throws {
        let el = try elegido()
        var alterado = el
        alterado.desmarcadoAMano = true
        XCTAssertFalse(permite(alterado))
        alterado = el
        alterado.copiasExigidas = []
        XCTAssertFalse(permite(alterado))
        alterado = el
        alterado.rutas.append(canonico)
        XCTAssertFalse(permite(alterado))
        for u in [canonico, canonico.deletingLastPathComponent(), raiz.appendingPathComponent("cache"), raiz] {
            alterado = el
            alterado.nombre = "Caché"
            alterado.rutas = [u]
            XCTAssertFalse(permite(alterado))
        }
        let extraido = raiz.appendingPathComponent("src/" + registro + "/prueba-1.2.3")
        try fm.createDirectory(at: extraido, withIntermediateDirectories: true)
        try fm.removeItem(at: canonico)
        XCTAssertFalse(permite(el))
        XCTAssertTrue(informe().candidatos.isEmpty)
        XCTAssertEqual(try Data(contentsOf: temporal), paquete)
    }

    func testDescartaEnlacesClonesCambiosYRegistrosRedirigidos() throws {
        let el = try elegido()
        try Data("otro".utf8).write(to: temporal)
        XCTAssertFalse(permite(el))
        XCTAssertTrue(informe().candidatos.isEmpty)
        try fm.removeItem(at: temporal)
        try fm.createSymbolicLink(at: temporal, withDestinationURL: canonico)
        XCTAssertTrue(informe().candidatos.isEmpty)
        try fm.removeItem(at: temporal)
        try fm.linkItem(at: canonico, to: temporal)
        XCTAssertTrue(informe().candidatos.isEmpty)
        try fm.removeItem(at: temporal)
        XCTAssertEqual(clonefile(canonico.path, temporal.path, UInt32(CLONE_NOFOLLOW)), 0)
        XCTAssertTrue(informe().candidatos.isEmpty)
        try fm.removeItem(at: temporal)
        try paquete.write(to: temporal)
        XCTAssertFalse(permite(el))
        let origen = canonico.deletingLastPathComponent()
        let nuevo = casa.appendingPathComponent("otra")
        try fm.moveItem(at: origen, to: nuevo)
        try fm.createSymbolicLink(at: origen, withDestinationURL: nuevo)
        XCTAssertTrue(informe().candidatos.isEmpty)
    }

    func testRevalidaActividadDelGestorYDeLosArchivos() throws {
        let el = try elegido()
        var cargo = procesos(), abierto = procesos(), incierto = procesos()
        var apps: [String: Procesos.InfoApp] = [:]
        cargo.programas = [.init(pid: 100, ruta: "/usr/bin/cargo", apps: &apps)]
        abierto.abiertos = .indexar(pids: [42], nombres: [42: "lector"], terminales: [], todos: true) { _ in
            (nil, [self.canonico.path])
        }
        incierto.fiable = false
        for p in [cargo, abierto, incierto, Procesos()] {
            XCTAssertTrue(informe(p).ocupado)
            XCTAssertTrue(informe(p).candidatos.isEmpty)
            XCTAssertFalse(permite(el, p))
        }
    }
}
