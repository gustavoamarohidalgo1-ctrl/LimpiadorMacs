import Foundation
import XCTest
@testable import LimpiadorMac

final class CompresionWebMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private let sitio = String(repeating: "b", count: 40)
    private let datos = "abcdef0123456789_0"
    private let codigo = "abcdef0123456789_1"

    private func entrada(_ primaria: Bool, bytes: Int = 131_072) -> Data {
        var bloque = Data(count: bytes)
        func poner<T: FixedWidthInteger>(_ valor: T, en offset: Int) {
            withUnsafeBytes(of: valor.littleEndian) { bytes in
                bloque.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
            }
        }
        poner(UInt64(0xfcfb6d1ba7725c30), en: 0)
        poner(UInt32(5), en: 8)
        poner(UInt32(10), en: 12)
        let fin = bloque.count - 24
        poner(UInt64(0xf4fa6f45970d41d8), en: fin)
        if primaria {
            poner(UInt32(3), en: fin + 8)
            poner(UInt32(64), en: fin + 16)
            poner(UInt64(0xf4fa6f45970d41d8), en: fin - 32 - 64 - 24)
        }
        return bloque
    }

    private func entorno(en base: URL = URL(fileURLWithPath: "/private/tmp")) throws -> (URL, URL) {
        let casa = base.appendingPathComponent("lm-brave-" + UUID().uuidString)
        let perfil = casa.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/Default")
        let raiz = perfil.appendingPathComponent("Service Worker/CacheStorage/" + sitio).appendingPathComponent(UUID().uuidString.lowercased())
        try fm.createDirectory(at: raiz, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: casa) }
        let web = Data("https://uno.example".utf8)
        let sub = Data([0x12, 36]) + Data(raiz.lastPathComponent.utf8)
        let indice = Data([0x0a, UInt8(sub.count)]) + sub + Data([0x1a, UInt8(web.count)]) + web
        try indice.write(to: raiz.deletingLastPathComponent().appendingPathComponent("index.txt"))
        try Data([1]).write(to: raiz.appendingPathComponent("index"))
        let indices = raiz.appendingPathComponent("index-dir")
        try fm.createDirectory(at: indices, withIntermediateDirectories: false)
        try Data([2]).write(to: indices.appendingPathComponent("the-real-index"))
        try entrada(true).write(to: raiz.appendingPathComponent(datos))
        try entrada(false).write(to: raiz.appendingPathComponent(codigo))
        return (casa, raiz)
    }

    private func scripts(_ casa: URL) throws -> URL {
        let raiz = casa.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/Default/Service Worker/ScriptCache")
        let dir = raiz.appendingPathComponent("index-dir")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let marca = Data([0x30, 0x5c, 0x72, 0xa7, 0x1b, 0x6d, 0xfb, 0xfc, 9]) + Data(count: 15)
        try marca.write(to: raiz.appendingPathComponent("index"))
        // Índice v9 de una clave, con CRC32 calculado por separado.
        let indice = Data([
            64, 0, 0, 0, 106, 186, 252, 134, 111, 121, 32, 114, 101, 116, 110, 101,
            9, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0,
            0, 0, 0, 0, 2, 0, 0, 0, 137, 103, 69, 35, 1, 239, 205, 171,
            0, 160, 230, 89, 170, 165, 46, 0, 0, 0, 1, 0, 0, 0, 0, 0,
            1, 160, 230, 89, 170, 165, 46, 0
        ])
        try indice.write(to: dir.appendingPathComponent("the-real-index"))
        try entrada(true, bytes: 32_768).write(to: raiz.appendingPathComponent(datos))
        try entrada(false, bytes: 32_768).write(to: raiz.appendingPathComponent(codigo))
        return raiz
    }

    private func candidatas(_ casa: URL, _ raiz: URL, veto: [String] = [], espera: Double = 86_405) -> Set<String> {
        let candidatas = CompresionWebMaximo.entradas(en: raiz, casa: casa, ahora: Date(timeIntervalSinceNow: espera),
                                                         reservas: ReservasMaximo(raices: veto))
        return Set(candidatas.keys.map { Rutas.nombre($0) })
    }

    func testRespetaEsperaExclusionesIndicesYBloqueos() throws {
        let (casa, raiz) = try entorno()
        XCTAssertEqual(candidatas(casa, raiz), [datos, codigo])
        XCTAssertTrue(candidatas(casa, raiz, espera: 86_390).isEmpty)
        XCTAssertTrue(candidatas(casa, raiz, veto: [raiz.deletingLastPathComponent().path]).isEmpty)
        XCTAssertTrue(candidatas(casa, raiz, veto: [raiz.appendingPathComponent(datos).path]).isEmpty)
        try Data("nuevo".utf8).write(to: raiz.appendingPathComponent("LOCK"))
        XCTAssertTrue(candidatas(casa, raiz).isEmpty)
        XCTAssertEqual(try Data(contentsOf: raiz.appendingPathComponent(datos)), entrada(true))
        XCTAssertEqual(try Data(contentsOf: raiz.appendingPathComponent("index")), Data([1]))
    }

    func testDesde4097BytesYUnLoteIndependienteParaScripts() throws {
        let (casa, raiz) = try entorno()
        try entrada(true, bytes: 4_097).write(to: raiz.appendingPathComponent(datos))
        try entrada(false, bytes: 4_096).write(to: raiz.appendingPathComponent(codigo))
        XCTAssertEqual(candidatas(casa, raiz), [datos])
        let script = try scripts(casa)
        try entrada(false, bytes: 32_767).write(to: script.appendingPathComponent(codigo))
        XCTAssertEqual(candidatas(casa, script), [datos, codigo])
        XCTAssertTrue(candidatas(casa, script, espera: 86_390).isEmpty)
        XCTAssertTrue(candidatas(casa, script, veto: [script.appendingPathComponent(datos).path]).isEmpty)
        let lotes = CompresionWebMaximo.preparar(inventario: [], casa: casa, ahora: Date(timeIntervalSinceNow: 86_410))
        XCTAssertEqual(lotes.count, 2)
        let a = try XCTUnwrap(lotes.first { $0.esScriptCache })
        let b = try XCTUnwrap(lotes.first { !$0.esScriptCache })
        XCTAssertEqual(a.raiz.path, script.path)
        XCTAssertEqual(b.raiz.path, raiz.path)
        XCTAssertEqual(a.rutas.count, 2)
        XCTAssertEqual(b.rutas.count, 1)
        var s = SeleccionDirecta()
        XCTAssertTrue(lotes.allSatisfy(s.admiteWeb))
        s.webExcluidas.insert(a.id)
        XCTAssertFalse(s.admiteWeb(a))
        XCTAssertTrue(s.admiteWeb(b))
        s.appsExcluidas.insert("com.brave.browser")
        XCTAssertFalse(lotes.contains(where: s.admiteWeb))
    }

    func testPequenasExigenAlMenosUnBloqueDeAhorroYSeRevalidan() throws {
        let (casa, raiz) = try entorno()
        let primaria = raiz.appendingPathComponent(datos)
        let secundaria = raiz.appendingPathComponent(codigo)
        try entrada(true, bytes: 12_288).write(to: primaria)
        // Datos deterministas poco compresibles. El encabezado y el cierre siguen intactos.
        var ruido = entrada(false, bytes: 8_192)
        var estado: UInt64 = 23
        for i in 24..<(ruido.count - 24) {
            estado = estado &* 6364136223846793005 &+ 1442695040888963407
            ruido[i] = UInt8(estado >> 56)
        }
        try ruido.write(to: secundaria)
        let e = try XCTUnwrap(Compresor.EstadoArchivo(ruta: secundaria.path))
        XCTAssertTrue(CompresionWebMaximo.entradaCerrada(secundaria.path, estado: e))
        XCTAssertEqual(Compresor.estimar(secundaria.path, tamano: e.tamano, ocupa: e.ocupa), 0)
        XCTAssertTrue(candidatas(casa, raiz, espera: 86_390).isEmpty)
        let fecha = Date(timeIntervalSinceNow: 86_410)
        let lote = try XCTUnwrap(CompresionWebMaximo.preparar(inventario: [], casa: casa, ahora: fecha).first)
        XCTAssertEqual(lote.rutas, [primaria.path])
        try entrada(true, bytes: 12_288).write(to: primaria, options: .atomic)
        try entrada(false, bytes: 8_192).write(to: secundaria)
        let actuales = CompresionWebMaximo.entradas(en: raiz, casa: casa, ahora: fecha, reservas: .init(raices: []))
        XCTAssertEqual(actuales.count, 2)
        XCTAssertTrue(lote.vigentes(actuales).isEmpty)
    }

    func testPendientesNoAmplianElLoteYRespetanVetosYCasillas() throws {
        let (casa, raiz) = try entorno()
        let script = try scripts(casa)
        try entrada(false, bytes: 32_767).write(to: raiz.appendingPathComponent(codigo))
        var seleccion = SeleccionDirecta()
        func nota(_ inventario: [Elemento] = []) -> String? {
            CompresionWebMaximo.pendientes(inventario: inventario, seleccion: seleccion, casa: casa)
        }
        XCTAssertTrue(CompresionWebMaximo.preparar(inventario: [], casa: casa).isEmpty)
        let texto = try XCTUnwrap(nota())
        XCTAssertTrue(texto.contains("3 entradas recientes"))
        XCTAssertFalse(texto.contains(sitio))
        XCTAssertNil(CompresionWebMaximo.pendientes(inventario: [], seleccion: seleccion, casa: casa,
                                                     ahora: Date(timeIntervalSinceNow: 86_410)))
        XCTAssertNil(CompresionWebMaximo.pendientes(inventario: [], seleccion: seleccion, casa: casa, cancelado: { true }))
        seleccion.brave = false
        XCTAssertNil(nota())
        seleccion.brave = true
        seleccion.appsExcluidas.insert("com.brave.browser")
        XCTAssertNil(nota())
        seleccion.appsExcluidas.removeAll()
        seleccion.webExcluidas.insert(script.path)
        XCTAssertTrue(nota()?.contains("1 entrada reciente") == true)
        let veto = Elemento(nombre: "Caché", detalle: "", consecuencia: "",
                            rutas: [raiz.appendingPathComponent(datos)], tamano: 131_072,
                            categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
        seleccion.excluidos.insert(veto.id)
        XCTAssertNil(nota([veto]))
        seleccion.excluidos.removeAll()
        try Data(count: 131_072).write(to: raiz.appendingPathComponent(datos))
        XCTAssertNil(nota())
    }

    func testScriptCacheValidaIndiceCRCVersionMiembrosYCarpeta() throws {
        let (casa, _) = try entorno()
        let raiz = try scripts(casa)
        let indice = raiz.appendingPathComponent("index-dir/the-real-index")
        let marca = raiz.appendingPathComponent("index")
        let original = try Data(contentsOf: indice)
        let fake = try Data(contentsOf: marca)
        try entrada(false).write(to: raiz.appendingPathComponent("0000000000000001_1"))
        XCTAssertEqual(candidatas(casa, raiz), [datos, codigo])
        for i in [0, 4, 8, 16, 20, 36, 43, 69] {
            var mala = original
            mala[i] ^= 1
            try mala.write(to: indice)
            XCTAssertTrue(candidatas(casa, raiz).isEmpty)
        }
        try original.write(to: indice)
        for i in [0, 8, 12, 20] {
            var mala = fake
            mala[i] ^= 1
            try mala.write(to: marca)
            XCTAssertTrue(candidatas(casa, raiz).isEmpty)
        }
        try fake.write(to: marca)
        let ajena = raiz.deletingLastPathComponent().appendingPathComponent("Sessions")
        try fm.copyItem(at: raiz, to: ajena)
        XCTAssertTrue(candidatas(casa, ajena).isEmpty)
        try Data([0]).write(to: raiz.appendingPathComponent("LOCK"))
        XCTAssertTrue(candidatas(casa, raiz).isEmpty)
    }

    func testUnIndiceSustituidoTrasLaHojaInvalidaElLoteAunqueTengaLosMismosBytes() throws {
        let (casa, _) = try entorno()
        _ = try scripts(casa)
        let fecha = Date(timeIntervalSinceNow: 86_410)
        let lotes = CompresionWebMaximo.preparar(inventario: [], casa: casa, ahora: fecha)
        XCTAssertEqual(lotes.count, 2)
        for lote in lotes {
            let indice = lote.raiz.appendingPathComponent("index-dir/the-real-index")
            let datos = try Data(contentsOf: indice)
            try datos.write(to: indice, options: .atomic)
            let actuales = CompresionWebMaximo.entradas(en: lote.raiz, casa: casa, ahora: fecha, reservas: .init(raices: []))
            XCTAssertEqual(actuales.count, 2)
            XCTAssertTrue(lote.vigentes(actuales).isEmpty)
        }
    }

    func testComprimeSoloLaEntradaRevisadaYRevierteSiSeReabreElNavegador() throws {
        try verificarCompresion(bytes: 32_768)
    }

    func testComprimeUnaEntradaPequenaYRevierteSiSeReabreElNavegador() throws {
        try verificarCompresion(bytes: 12_288)
    }

    private func verificarCompresion(bytes: Int) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Requiere una carpeta personal de pruebas en el directorio temporal.")
        }
        let (casa, _) = try entorno(en: Rutas.home)
        let raiz = try scripts(casa)
        let archivo = raiz.appendingPathComponent(datos)
        let conservado = raiz.appendingPathComponent(codigo)
        try entrada(true, bytes: bytes).write(to: archivo)
        let original = try Data(contentsOf: archivo)
        let sinCambios = try XCTUnwrap(Compresor.EstadoArchivo(ruta: conservado.path))
        let c = Compresion(raices: [raiz.path], minDias: 0)
        func plan() throws -> PrevisionCompresion {
            let e = try XCTUnwrap(Compresor.EstadoArchivo(ruta: archivo.path))
            return PrevisionCompresion([.init(ruta: archivo.path, ahorro: 4096, estado: e)], ocupan: e.ocupa)
        }
        var abierta = false
        let detenido = Compresor.comprimir(c, enUso: { abierta ? "Brave" : nil }, prevision: try plan(),
                                             soloLoteRevisado: true, verificarWeb: true, simular: { fase, _ in
            if case .cambiado = fase { abierta = true }
            return .seguir
        })
        XCTAssertEqual(detenido.enUsoPor, "Brave")
        XCTAssertTrue(detenido.archivos.isEmpty)
        XCTAssertEqual(detenido.ahorro, 0)
        XCTAssertEqual(try Data(contentsOf: archivo), original)
        let res = Compresor.comprimir(c, prevision: try plan(), soloLoteRevisado: true, verificarWeb: true)
        XCTAssertEqual(res.archivos, [archivo.path])
        XCTAssertGreaterThanOrEqual(res.ahorro, 4_096)
        XCTAssertEqual(try Data(contentsOf: archivo), original)
        XCTAssertTrue(Compresor.EstadoArchivo(ruta: conservado.path)?.sinCambios(desde: sinCambios) == true)
    }

    func testSoloAutorizaLaInstantaneaMostradaYRespetaLasCasillas() throws {
        let (casa, raiz) = try entorno()
        let fecha = Date(timeIntervalSinceNow: 86_410)
        let grupos = CompresionWebMaximo.preparar(inventario: [], casa: casa, ahora: fecha)
        let g = try XCTUnwrap(grupos.first)
        XCTAssertEqual(g.rutas.count, 2)
        let a = raiz.appendingPathComponent(datos)
        let b = raiz.appendingPathComponent(codigo)
        XCTAssertEqual(Set(g.rutas), [a.path, b.path])
        var p = PreparacionDirecta(visibles: [], inventario: [], indice: nil, sesion: .init(),
                                    deficit: 30_000_000, web: grupos)
        var s = p.seleccion
        XCTAssertTrue(s.admiteWeb(g))
        s.webExcluidas.insert(g.id)
        p.actualizar(s)
        XCTAssertFalse(p.opciones(informe: nil, objetivo: MaximoDirecto.meta).seleccionDirecta.admiteWeb(g))
        var plan = p.revision
        plan.registrarWeb(.init(), seleccion: s, parada: nil)
        XCTAssertEqual(Set(plan.motivosWeb.keys), [a.path, b.path])
        s.webExcluidas.remove(g.id)
        s.appsExcluidas.insert("com.brave.browser")
        XCTAssertFalse(s.admiteWeb(g))
        s.appsExcluidas.removeAll()
        p.actualizar(s)
        XCTAssertTrue(p.seleccion.admiteWeb(g))
        try entrada(true).write(to: a, options: .atomic)
        try entrada(false).write(to: raiz.appendingPathComponent("0123456789abcdef_1"))
        let actuales = CompresionWebMaximo.entradas(en: raiz, casa: casa, ahora: fecha, reservas: .init(raices: []))
        XCTAssertEqual(Set(g.vigentes(actuales).keys), [b.path])
        XCTAssertTrue(CompresionWebMaximo.preparar(inventario: [], casa: casa, ahora: fecha, cancelado: { true }).isEmpty)
        XCTAssertTrue(SeleccionDirecta().admiteWeb(g))
    }

    func testSoloEntradasConCabeceraVersionYCierresConocidos() throws {
        let (casa, raiz) = try entorno()
        let original = entrada(true)
        let ruta = raiz.appendingPathComponent(datos)
        for offset in [0, 8, original.count - 24, original.count - 144] {
            var parcial = original
            parcial[offset] ^= 1
            try parcial.write(to: ruta)
            XCTAssertEqual(candidatas(casa, raiz), [codigo])
        }
        try Data(repeating: 0, count: 131_072).write(to: ruta)
        XCTAssertEqual(candidatas(casa, raiz), [codigo])
        try Data([0]).write(to: raiz.deletingLastPathComponent().appendingPathComponent("index.txt"))
        XCTAssertTrue(candidatas(casa, raiz).isEmpty)
    }

    func testExcluyeEnlacesYDirectoriosFueraDelPerfil() throws {
        let (casa, raiz) = try entorno()
        let ruta = raiz.appendingPathComponent(datos)
        let otra = casa.appendingPathComponent("copia")
        try fm.linkItem(at: ruta, to: otra)
        XCTAssertTrue(candidatas(casa, raiz).isEmpty)
        try fm.removeItem(at: ruta)
        try fm.createSymbolicLink(at: ruta, withDestinationURL: otra)
        XCTAssertTrue(candidatas(casa, raiz).isEmpty)
        XCTAssertTrue(candidatas(casa, raiz.deletingLastPathComponent()).isEmpty)
    }

    func testNoSeActuaConBraveAbiertoOSinCapturaFiable() {
        let base = URL(fileURLWithPath: "/private/tmp/lm-sin-perfil")
        var p = Procesos()
        XCTAssertFalse(CompresionWebMaximo.disponible(p, base: base))
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        XCTAssertTrue(CompresionWebMaximo.disponible(p, base: base))
        p.apps = [.init(nombre: "Brave Browser", bundleID: "com.brave.browser")]
        XCTAssertFalse(CompresionWebMaximo.disponible(p, base: base))
        p.apps = []
        p.fiable = false
        XCTAssertFalse(CompresionWebMaximo.disponible(p, base: base))
    }
}

