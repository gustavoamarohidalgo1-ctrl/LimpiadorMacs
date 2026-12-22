import Darwin
import Foundation
import XCTest
import zlib
@testable import LimpiadorMac

final class CacheNodeMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private var futuro: Date { Date().addingTimeInterval(7205) }
    private var raiz: URL { CacheNodeMaximo.raiz! }
    private var carpeta: URL { raiz.appendingPathComponent("v24.18.0-arm64-cf738c9d-\(getuid())") }
    private var archivo: URL { carpeta.appendingPathComponent("0123abcd") }
    private var procesos: Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    override func setUpWithError() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/"),
              let dir = CacheNodeMaximo.raiz, dir.path.hasPrefix(Rutas.home.path + "/"),
              !fm.fileExists(atPath: dir.path) else { throw XCTSkip("Requiere temporales de prueba vacíos") }
        try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
        addTeardownBlock { try self.fm.removeItem(at: dir) }
        let datos = Data([0x89, 0x06, 0xde, 0xc0]) + Data(repeating: 42, count: 14_000)
        let crc = datos.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(datos.count)) }
        var registro = Data()
        for n: UInt32 in [0x8adfdbb2, 4096, UInt32(datos.count), 1, UInt32(crc)] {
            withUnsafeBytes(of: n.littleEndian) { registro.append(contentsOf: $0) }
        }
        try (registro + datos).write(to: archivo)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }

    private func lote(_ inventario: [Elemento] = []) -> [Elemento] {
        Escaner.adicionalesDirectos(inventario: inventario, indice: nil, procesos: procesos,
                                   ahora: futuro).filter { $0.huellaNode != nil }
    }

    func testPlazoHuellaCierreYExclusiones() throws {
        XCTAssertTrue(CacheNodeMaximo.candidatos(procesos: procesos).isEmpty)
        let el = try XCTUnwrap(lote().first)
        XCTAssertEqual(el.rutas.map(\.path), [carpeta.path])
        XCTAssertTrue(MaximoDirecto.admite(el))
        XCTAssertTrue(CacheNodeMaximo.permite(el, procesos: procesos, ahora: futuro))
        var veto = el
        veto.desmarcadoAMano = true
        veto.rutas = [raiz]
        XCTAssertTrue(lote([veto]).isEmpty)
        var p = procesos
        var apps = [String: Procesos.InfoApp]()
        p.programas = [.init(pid: 4242, ruta: "/opt/homebrew/bin/node", apps: &apps)]
        XCTAssertFalse(CacheNodeMaximo.permite(el, procesos: p, ahora: futuro))
        XCTAssertTrue(CacheNodeMaximo.candidatos(procesos: p, ahora: futuro).isEmpty)
        var sinHuella = el
        sinHuella.huellaNode = nil
        XCTAssertFalse(MaximoDirecto.admite(sinHuella))
        var plan = PreparacionDirecta(visibles: [el], inventario: [el], indice: nil, sesion: .init(), deficit: 1)
        XCTAssertEqual(plan.activos, [el.id])
        plan.actualizar(SeleccionDirecta(excluidos: [el.id]))
        XCTAssertEqual(plan.revision.estimado, 0)
        XCTAssertTrue(plan.lote.usuario.isEmpty)
        plan.actualizar(.init())
        XCTAssertEqual(plan.lote.usuario.map(\.id), [el.id])
        XCTAssertTrue(fm.fileExists(atPath: archivo.path))
        let orden = try BorradoVerificado(carpeta, analizado: el.creadoParaAnalisis, protegerApps: true)
        try orden.ejecutar(copias: [:], cancelado: { false }, sigueLibre: { true })
        XCTAssertFalse(fm.fileExists(atPath: carpeta.path))
        XCTAssertTrue(fm.fileExists(atPath: raiz.path))
    }

    func testCambioDespuesDeRevisionSeRegistraComoOmitido() throws {
        let el = try XCTUnwrap(lote().first)
        var datos = try Data(contentsOf: archivo)
        datos[datos.count - 1] ^= 1
        try datos.write(to: archivo)
        XCTAssertTrue(lote().isEmpty)
        XCTAssertFalse(CacheNodeMaximo.permite(el, procesos: procesos, ahora: futuro))
        let resultado = Limpiador.limpiar([el], modo: .definitivo, maximo: true, soloLoteRevisado: true,
            progreso: { _, _ in }, capturar: { self.procesos })
        XCTAssertEqual(resultado.evidencias[el.id]?.estado, .omitido)
        XCTAssertEqual(resultado.liberadoCalculado, 0)
        XCTAssertEqual(try Data(contentsOf: archivo), datos)
    }

    func testContenidoAjenoEnlaceOActividadInciertaProtegenElGrupo() throws {
        XCTAssertEqual(lote().count, 1)
        var p = procesos
        p.fiable = false
        XCTAssertTrue(CacheNodeMaximo.candidatos(procesos: p, ahora: futuro).isEmpty)
        let otro = carpeta.appendingPathComponent("adef0123")
        try fm.createSymbolicLink(at: otro, withDestinationURL: archivo)
        XCTAssertTrue(lote().isEmpty)
        try fm.removeItem(at: otro)
        try Data([1,2,3]).write(to: carpeta.appendingPathComponent("datos.txt"))
        XCTAssertTrue(lote().isEmpty)
    }
}
