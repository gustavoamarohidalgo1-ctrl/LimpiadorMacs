import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class SimuladoresRootTests: XCTestCase {
    private let fm = FileManager.default
    private let base = URL(fileURLWithPath: "/private/tmp/lm-sim-\(UUID().uuidString)", isDirectory: true)
    private let datos = Data((0..<131072).map { UInt8(truncatingIfNeeded: $0) })
    private let futuro = Date(timeIntervalSinceNow: 3 * 86400)

    override func setUpWithError() throws {
        try XCTSkipIf(geteuid() == 0, "Esta prueba solo se ejecuta sin privilegios.")
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: base.path) { try fm.removeItem(at: base) }
    }

    private func crear(_ n: Int, _ parte: String = "DCIM/100APPLE/IMG_0001.JPG", contenido: Data? = nil) throws -> URL {
        let url = base.appendingPathComponent("00000000-0000-4000-8000-00000000000\(n)/data/Media/" + parte)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try (contenido ?? datos).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private func ejecutar(_ libre: () -> Bool = { true }) -> SimuladoresRoot.Resultado {
        SimuladoresRoot.ensayar(en: base.path, ahora: futuro, libre: libre)
    }

    private func comprobarDisco(_ url: URL) throws {
        try XCTSkipUnless((Privado.consultar(url.path)?.privado ?? 0) > 0, "Se necesita APFS con bloques privados.")
    }

    func testClonesConservanDatosMetadatosYRutasYSePuedenModificarPorSeparado() throws {
        let a = try crear(1)
        let b = try crear(2)
        let c = try crear(3, "DCIM/101APPLE/IMG_0003.JPG")
        try comprobarDisco(b)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567890),
                              .posixPermissions: 0o640], ofItemAtPath: b.path)
        let atributo = "org.limpiadormac.prueba"
        let valor = [UInt8]("etiqueta".utf8)
        XCTAssertEqual(setxattr(b.path, atributo, valor, valor.count, 0, XATTR_NOFOLLOW), 0)
        let anterior = try XCTUnwrap(Compresor.EstadoArchivo(ruta: b.path))
        let original = try XCTUnwrap(Compresor.EstadoArchivo(ruta: a.path))
        let resultado = ejecutar()
        XCTAssertEqual(resultado.fallos, 0, resultado.detalle)
        XCTAssertGreaterThan(resultado.ahorro, 0, resultado.detalle)
        let nuevo = try XCTUnwrap(Compresor.EstadoArchivo(ruta: b.path))
        XCTAssertEqual(nuevo.modo, anterior.modo)
        XCTAssertEqual(nuevo.modificado, anterior.modificado)
        XCTAssertEqual(nuevo.creado, anterior.creado)
        XCTAssertEqual(nuevo.accedido, anterior.accedido)
        XCTAssertEqual(Compresor.atributos(b.path)?[atributo], valor)
        XCTAssertEqual(Compresor.EstadoArchivo(ruta: a.path)?.inodo, original.inodo)
        for url in [a, b, c] {
            XCTAssertEqual(try Data(contentsOf: url), datos)
            XCTAssertEqual(Privado.consultar(url.path)?.clon, Privado.consultar(a.path)?.clon)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count, 1)
        }
        XCTAssertEqual(ejecutar().ahorro, 0)
        let f = try FileHandle(forWritingTo: b)
        try f.write(contentsOf: Data("editada".utf8))
        try f.close()
        XCTAssertEqual(try Data(contentsOf: a), datos)
        XCTAssertEqual(try Data(contentsOf: c), datos)
        XCTAssertNotEqual(try Data(contentsOf: b), datos)
    }

    func testTreintaYCuatroDispositivosConDoceRecursosCadaUno() throws {
        var originales = [URL: Data]()
        for n in 1...34 {
            let id = String(format: "00000000-0000-4000-8000-%012d", n)
            let dcim = base.appendingPathComponent(id + "/data/Media/DCIM/100APPLE")
            try fm.createDirectory(at: dcim, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for i in 1...12 {
                let ruta = dcim.appendingPathComponent("IMG_\(i).jpg")
                let contenido = Data(repeating: UInt8(i), count: 16_384)
                try contenido.write(to: ruta)
                originales[ruta] = contenido
            }
        }
        try comprobarDisco(try XCTUnwrap(originales.keys.first))
        let r = ejecutar()
        XCTAssertEqual(r.fallos, 0, r.detalle)
        XCTAssertEqual(r.ahorro, 33 * 12 * 16_384)
        var ids = Set<UInt64>()
        for (url, contenido) in originales {
            XCTAssertEqual(try Data(contentsOf: url), contenido)
            ids.insert(try XCTUnwrap(Privado.consultar(url.path)).clon)
        }
        XCTAssertEqual(ids.count, 12)
        XCTAssertEqual(ejecutar().ahorro, 0)
    }

    func testActividadTrasElIntercambioRevierteCadaInodoDelGrupo() throws {
        let urls = try [crear(1), crear(2), crear(3)]
        try comprobarDisco(urls[1])
        let antes = urls.map { Compresor.EstadoArchivo(ruta: $0.path)?.inodo }
        var comprobaciones = 0
        let r = ejecutar {
            comprobaciones += 1
            if comprobaciones == 3 {
                XCTAssertNotEqual(Compresor.EstadoArchivo(ruta: urls[1].path)?.inodo, antes[1])
                return false
            }
            return true
        }
        XCTAssertEqual(comprobaciones, 3, r.detalle)
        XCTAssertEqual(r.fallos, 1)
        XCTAssertEqual(r.ahorro, 0)
        XCTAssertEqual(urls.map { Compresor.EstadoArchivo(ruta: $0.path)?.inodo }, antes)
        for url in urls {
            XCTAssertEqual(try Data(contentsOf: url), datos)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count, 1)
        }
    }

    func testRechazaUnAlbumEnlazadoYConservaLosOriginales() throws {
        let a = try crear(1)
        let b = try crear(2, "PhotoData/IMG_0001.JPG")
        let media = b.deletingLastPathComponent().deletingLastPathComponent()
        let dcim = media.appendingPathComponent("DCIM")
        try fm.createDirectory(at: dcim, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: dcim.appendingPathComponent("100APPLE"),
                                  withDestinationURL: b.deletingLastPathComponent())
        let antes = Compresor.EstadoArchivo(ruta: b.path)?.inodo
        XCTAssertEqual(ejecutar().ahorro, 0)
        XCTAssertEqual(Compresor.EstadoArchivo(ruta: b.path)?.inodo, antes)
        XCTAssertEqual(try Data(contentsOf: a), datos)
        XCTAssertEqual(try Data(contentsOf: b), datos)
    }

    func testOmiteUsoActividadRecienteYReemplazoEntreInventarioYCambio() throws {
        let a = try crear(1)
        let b = try crear(2)
        try comprobarDisco(b)
        XCTAssertEqual(ejecutar { false }.ahorro, 0)
        XCTAssertEqual(SimuladoresRoot.ensayar(en: base.path, ahora: Date(), libre: { true }).ahorro, 0)
        let distintos = Data(repeating: 42, count: datos.count)
        var llamadas = 0
        let r = ejecutar {
            llamadas += 1
            if llamadas == 2 {
                do { try distintos.write(to: b, options: .atomic) } catch { XCTFail("\(error)") }
            }
            return true
        }
        XCTAssertEqual(r.ahorro, 0)
        XCTAssertEqual(try Data(contentsOf: b), distintos)
        XCTAssertEqual(try Data(contentsOf: a), datos)
    }

    func testIgnoraEnlacesPhotoDataBasesFotosPrivadasYCarpetasNoSeguras() throws {
        let una = try crear(1)
        let dura = try crear(2)
        try fm.linkItem(at: dura, to: base.appendingPathComponent("enlace"))
        let db = try crear(3, "DCIM/100APPLE/Photos.sqlite")
        let fuera = try crear(4, "PhotoData/IMG_0001.JPG")
        let publica = try crear(5)
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: publica.deletingLastPathComponent().path)
        let enlace = try crear(6)
        try fm.removeItem(at: enlace)
        try fm.createSymbolicLink(at: enlace, withDestinationURL: fuera)
        let otra = try crear(1, "DCIM/100APPLE/IMG_0002.JPG")
        let distinta = try crear(7, contenido: Data(repeating: 4, count: datos.count))
        let urls = [una, dura, db, fuera, publica, enlace, otra, distinta]
        let antes = urls.map { Compresor.EstadoArchivo(ruta: $0.path)?.inodo }
        XCTAssertEqual(ejecutar().ahorro, 0)
        XCTAssertEqual(urls.map { Compresor.EstadoArchivo(ruta: $0.path)?.inodo }, antes)
        XCTAssertEqual(try Data(contentsOf: fuera), datos)
    }
}
