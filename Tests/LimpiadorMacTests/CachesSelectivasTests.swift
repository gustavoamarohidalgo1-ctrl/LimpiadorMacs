import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CachesSelectivasTests: XCTestCase {
    private let fm = FileManager.default
    private var casa: URL!
    private var uv: URL { casa.appendingPathComponent(".cache/uv") }
    private var pypi: URL { uv.appendingPathComponent("simple-v24/pypi") }
    private var futuro: Date { Date(timeIntervalSinceNow: 3600) }
    private let zip = "electron-v45.3.4-darwin-arm64.zip"
    private let sha = "f3ac0124c48a6cc3aa9332caca0e913cc478cd3610a378881729ca33452caa72"

    override func setUpWithError() throws {
        casa = URL(fileURLWithPath: Rutas.tmp).appendingPathComponent("lm-selectivas-" + UUID().uuidString)
        try fm.createDirectory(at: pypi, withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: uv.appendingPathComponent("CACHEDIR.TAG"))
    }

    override func tearDownWithError() throws {
        if let casa { try fm.removeItem(at: casa) }
    }

    private func datos(_ paquete: String) -> Data {
        var cuerpo = Data("https://files.pythonhosted.org/packages/xy/\(paquete)-1.0.0-py3-none-any.whl".utf8)
        cuerpo.append(Data(repeating: 0, count: 256 - cuerpo.count))
        var politica = Data("https://pypi.org/simple/\(paquete)/\0application/vnd.pypi.simple.v1+json".utf8)
        politica.append(Data(repeating: 0, count: 256 - politica.count))
        return cuerpo + politica + Data([0, 1, 0, 0, 0, 0, 0, 0])
    }

    @discardableResult private func indice(_ nombre: String) throws -> URL {
        let archivo = pypi.appendingPathComponent(nombre + ".rkyv")
        try datos(nombre).write(to: archivo)
        return archivo
    }

    private func disponibles() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    private func candidatos(_ p: Procesos? = nil) -> [Elemento] {
        CachesSelectivas.candidatos(casa: casa, procesos: p ?? disponibles(), ahora: futuro)
    }

    private func permite(_ e: Elemento, _ p: Procesos? = nil) -> Bool {
        CachesSelectivas.permite(e, procesos: p ?? disponibles(), casa: casa, ahora: futuro)
    }

    func testIndicesIndependientesInclusoBajoUnMegabyte() throws {
        let a = try indice("alfa"), b = try indice("beta")
        try datos("otro").write(to: pypi.appendingPathComponent("mio.rkyv"))
        try datos("alfa").write(to: pypi.appendingPathComponent("alfa.rkyv.bak"))
        for subcarpeta in ["archive-v0/abcdefghijklmnop", "tools", "simple-v24/privado", "environments-v2", "simple-v25/pypi"] {
            let dir = uv.appendingPathComponent(subcarpeta)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try datos("alfa").write(to: dir.appendingPathComponent("alfa.rkyv"))
        }
        XCTAssertTrue(CachesSelectivas.candidatos(casa: casa, procesos: disponibles()).isEmpty)
        let lista = candidatos()
        XCTAssertEqual(lista.flatMap { $0.rutas.map(\.path) }, [a.path, b.path])
        XCTAssertTrue(lista.allSatisfy { $0.rutas.count == 1 && $0.nivel == .maximo && $0.seleccionado
            && $0.siempreVisible && $0.tamano > 0 && $0.tamanosRutas == [$0.tamano] && permite($0) })
        var primero = try XCTUnwrap(lista.first)
        primero.desmarcadoAMano = true
        XCTAssertFalse(permite(primero))
        XCTAssertTrue(permite(try XCTUnwrap(lista.last)))
    }

    func testNoAdmiteRaicesListasAmpliadasNiCambiosPosteriores() throws {
        let archivo = try indice("alfa")
        let original = try XCTUnwrap(candidatos().first)
        for rutas in [[uv], [pypi], [uv.deletingLastPathComponent()], [archivo, pypi],
                      [uv.appendingPathComponent("archive-v0/alfa")], [casa.appendingPathComponent("Library/Caches/electron")]] {
            var alterada = original
            alterada.rutas = rutas
            alterada.nombre = "Caché de uv"
            XCTAssertFalse(permite(alterada))
        }
        var fuera = original
        fuera.rutas = [casa.appendingPathComponent("otro")]
        XCTAssertFalse(permite(fuera))
        fuera.nombre = "Otro elemento"
        XCTAssertTrue(permite(fuera))
        try datos("alfa").write(to: archivo, options: .atomic)
        XCTAssertFalse(permite(original))
        XCTAssertEqual(candidatos().count, 1)
        try fm.removeItem(at: uv.appendingPathComponent("CACHEDIR.TAG"))
        XCTAssertTrue(candidatos().isEmpty)
    }

    func testRecalculoYEjecucionConservanElIndiceHermanoDesmarcado() throws {
        let a = try indice("pruebaalfa")
        let b = try indice("pruebabeta")
        let temporales = candidatos()
        let alfa = try XCTUnwrap(temporales.first { $0.rutas.first?.path == a.path })
        let beta = try XCTUnwrap(temporales.first { $0.rutas.first?.path == b.path })
        // Simular solo el plan con los nombres que reconoce la hoja. Ni la
        // comprobación de contenido ni el borrado salen de la carpeta temporal.
        let simulados = temporales.map { el -> Elemento in
            var e = el
            e.rutas = [Rutas.enHome(".cache/uv/simple-v24/pypi/" + el.rutaPrincipal.lastPathComponent)]
            e.marcable = true
            return e
        }
        var previa = PreparacionDirecta(visibles: simulados, inventario: simulados,
                                         indice: nil, sesion: .init(), deficit: 1_000_000_000)
        XCTAssertEqual(previa.activos, [alfa.id, beta.id])
        XCTAssertEqual(previa.revision.estimado, alfa.tamano + beta.tamano)
        var seleccion = previa.seleccion
        seleccion.excluidos.insert(alfa.id)
        previa.actualizar(seleccion)
        XCTAssertEqual(previa.activos, [beta.id])
        XCTAssertEqual(previa.revision.estimado, beta.tamano)
        let opciones = previa.opciones(informe: nil, objetivo: MaximoDirecto.meta)
        XCTAssertEqual(opciones.elementosUsuario.map(\.id), [beta.id])
        let revisados = opciones.seleccionDirecta.aplicar(a: temporales)
        let aptos = revisados.filter { permite($0) }
        XCTAssertEqual(aptos.map(\.id), [beta.id])
        let elegido = try XCTUnwrap(aptos.first)
        let borrado = try BorradoVerificado(elegido.rutaPrincipal, analizado: elegido.creadoParaAnalisis, protegerApps: true)
        try borrado.ejecutar(copias: [:], cancelado: { false }, sigueLibre: { self.permite(elegido) })
        XCTAssertEqual(borrado.retirados, 1)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        XCTAssertTrue(fm.fileExists(atPath: uv.appendingPathComponent("CACHEDIR.TAG").path))
    }

    func testProtegeEnlacesSimbolicosDurosYDirectoriosRedirigidos() throws {
        let a = try indice("alfa")
        let original = try XCTUnwrap(candidatos().first)
        let copia = casa.appendingPathComponent("copia")
        try fm.linkItem(at: a, to: copia)
        XCTAssertTrue(candidatos().isEmpty)
        XCTAssertFalse(permite(original))
        try fm.removeItem(at: a)
        try fm.createSymbolicLink(at: a, withDestinationURL: copia)
        XCTAssertTrue(candidatos().isEmpty)
        try fm.removeItem(at: a)
        try indice("alfa")
        let otra = casa.appendingPathComponent("otra")
        try fm.moveItem(at: pypi, to: otra)
        try fm.createSymbolicLink(at: pypi, withDestinationURL: otra)
        XCTAssertTrue(candidatos().isEmpty)
    }

    func testProtegeActividadYFalloDeCapturaTambienAlEjecutar() throws {
        let a = try indice("alfa")
        let original = try XCTUnwrap(candidatos().first)
        var incierto = disponibles(), python = disponibles(), abierto = disponibles(), uvx = disponibles()
        incierto.fiable = false
        python.lineas = ["python3 -m uv pip install ejemplo"]
        abierto.abiertos = .indexar(pids: [42], nombres: [42: "visor"], terminales: [], todos: true) { _ in (nil, [a.path]) }
        var apps: [String: Procesos.InfoApp] = [:]
        uvx.programas = [.init(pid: 43, ruta: "/usr/local/bin/uvx", apps: &apps)]
        for p in [Procesos(), incierto, python, abierto, uvx] {
            XCTAssertTrue(candidatos(p).isEmpty)
            XCTAssertFalse(permite(original, p))
        }
    }

    func testPoliticaHTTPDebeIdentificarLaMismaConsultaPublica() {
        let d = datos("alfa")
        XCTAssertTrue(CachesSelectivas.indicePublico(d, paquete: "alfa"))
        XCTAssertFalse(CachesSelectivas.indicePublico(d, paquete: "otro"))
        XCTAssertFalse(CachesSelectivas.indicePublico(d.dropLast(8) + Data(repeating: 255, count: 8), paquete: "alfa"))
        XCTAssertFalse(CachesSelectivas.indicePublico(d.prefix(20), paquete: "alfa"))
        var falso = d
        falso[0] = 0
        XCTAssertFalse(CachesSelectivas.indicePublico(falso, paquete: "alfa"))
    }

    func testElectronExigeVersionArquitecturaTamanoYHuellaPublicada() throws {
        let bytes: Int64 = 120_975_664
        XCTAssertTrue(CachesSelectivas.zipOficial(zip, longitud: bytes, sha256: sha))
        XCTAssertFalse(CachesSelectivas.zipOficial(zip, longitud: bytes - 1, sha256: sha))
        XCTAssertFalse(CachesSelectivas.zipOficial(zip, longitud: bytes, sha256: nil))
        XCTAssertFalse(CachesSelectivas.zipOficial(zip, longitud: bytes, sha256: String(repeating: "a", count: 64)))
        XCTAssertFalse(CachesSelectivas.zipOficial("electron-v45.3.4-darwin-x64.zip", longitud: bytes, sha256: sha))
        XCTAssertFalse(CachesSelectivas.zipOficial("electron-v45.3.5-darwin-arm64.zip", longitud: bytes, sha256: sha))
        let dir = casa.appendingPathComponent("Library/Caches/electron/7a59d5bd370c2958cab00938a19523aad37fb643e4ce440c8a33e5417aa3eb43")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("PK".utf8).write(to: dir.appendingPathComponent(zip))
        try Data("\(sha)  \(zip)\n".utf8).write(to: dir.appendingPathComponent("SHASUMS256.txt"))
        XCTAssertTrue(candidatos().isEmpty)
    }
}
