import Foundation
import XCTest
@testable import LimpiadorMac

final class CachesGraficasTests: XCTestCase {
    private let fm = FileManager.default
    private var gpu: URL { Rutas.enHome("Library/Application Support/Command Code/GPUCache") }
    private var qml: URL { Rutas.enHome("Library/Caches/BlueStacks Air multi-instance manager/qmlcache") }
    private var ag: URL { Rutas.enHome("Library/Application Support/Antigravity/Partitions") }
    private var codex: URL { Rutas.enHome("Library/Application Support/Codex/Default/Partitions") }
    private var futuro: Date { Date().addingTimeInterval(2 * 86_400) }
    private var procesos: Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }
    private var lista: [Elemento] {
        CachesGraficas.candidatos(procesos: procesos, ahora: futuro).map {
            var e = $0
            e.marcable = true
            return e
        }
    }

    override func setUpWithError() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Requiere una cuenta de prueba temporal.")
        }
        for u in [gpu, qml] {
            guard !fm.fileExists(atPath: u.path) else { throw XCTSkip("El directorio de prueba está ocupado.") }
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            addTeardownBlock { if self.fm.fileExists(atPath: u.path) { try self.fm.removeItem(at: u) } }
        }
        try grafica(gpu)
        var compilado = Data("qv4cdata".utf8) + Data([0x3f,0,0,0])
        compilado.append(Data(repeating: 1, count: 32768))
        try compilado.write(to: qml.appendingPathComponent(String(repeating: "a", count: 40) + ".qmlc"))
    }

    private func grafica(_ gpu: URL) throws {
        var index = Data([0xc3,0xca,3,0xc1,0,0,3,0])
        index.append(Data(repeating: 0, count: 262_512 - index.count))
        try index.write(to: gpu.appendingPathComponent("index"))
        for i in 0...3 {
            var bloque = Data([0xc3,0xca,4,0xc1,0,0,2,0, UInt8(i),0,0,0])
            bloque.append(Data(repeating: UInt8(i), count: 8192 - bloque.count))
            try bloque.write(to: gpu.appendingPathComponent("data_\(i)"))
        }
    }

    private func particiones() throws {
        for raiz in [ag, codex] {
            guard !fm.fileExists(atPath: raiz.path) else { throw XCTSkip("Particiones de prueba ocupadas.") }
            try fm.createDirectory(at: raiz, withIntermediateDirectories: true)
            addTeardownBlock { try self.fm.removeItem(at: raiz) }
        }
    }

    private func cacheSimple(_ raiz: URL) throws {
        let dir = raiz.appendingPathComponent("index-dir")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let marca = Data([0x30, 0x5c, 0x72, 0xa7, 0x1b, 0x6d, 0xfb, 0xfc, 9]) + Data(count: 15)
        try marca.write(to: raiz.appendingPathComponent("index"))
        let indice = Data([
            64, 0, 0, 0, 106, 186, 252, 134, 111, 121, 32, 114, 101, 116, 110, 101,
            9, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0,
            0, 0, 0, 0, 2, 0, 0, 0, 137, 103, 69, 35, 1, 239, 205, 171,
            0, 160, 230, 89, 170, 165, 46, 0, 0, 0, 1, 0, 0, 0, 0, 0,
            1, 160, 230, 89, 170, 165, 46, 0
        ])
        try indice.write(to: dir.appendingPathComponent("the-real-index"))
        var entrada = Data([0x30, 0x5c, 0x72, 0xa7, 0x1b, 0x6d, 0xfb, 0xfc, 5, 0, 0, 0, 10, 0, 0, 0])
        entrada.append(Data(count: 2048))
        let cierre = Data([0xd8, 0x41, 0x0d, 0x97, 0x45, 0x6f, 0xfa, 0xf4]) + Data(count: 16)
        entrada.append(cierre)
        entrada.append(cierre)
        try entrada.write(to: raiz.appendingPathComponent("abcdef0123456789_0"))
    }

    func testParticionesSoloHojasConocidasSinAmpliarLaSeleccion() throws {
        try particiones()
        let una = ag.appendingPathComponent("hub-browser-a1b2c3d4/GPUCache")
        let otra = codex.appendingPathComponent("codex-browser-app/DawnWebGPUCache")
        for sitio in [una, otra, ag.appendingPathComponent("usuario/GPUCache"),
                      codex.appendingPathComponent("codex-browser-app/IndexedDB"),
                      codex.appendingPathComponent("personal/DawnWebGPUCache")] {
            try fm.createDirectory(at: sitio, withIntermediateDirectories: true)
            try grafica(sitio)
        }
        let nuevas = lista.filter { $0.rutaPrincipal.path.contains("/Partitions/") }
        XCTAssertEqual(Set(nuevas.map(\.rutaPrincipal.path)), Set([una.path, otra.path]))
        XCTAssertTrue(nuevas.allSatisfy(MaximoDirecto.admite))
        let a = try XCTUnwrap(nuevas.first { $0.rutaPrincipal.path == una.path })
        let c = try XCTUnwrap(nuevas.first { $0.rutaPrincipal.path == otra.path })
        var plan = PreparacionDirecta(visibles: nuevas, inventario: nuevas, indice: nil, sesion: .init(), deficit: 1)
        XCTAssertEqual(plan.activos, Set([a.id, c.id]))
        plan.actualizar(SeleccionDirecta(excluidos: [a.id]))
        XCTAssertEqual(plan.lote.usuario.map(\.id), [c.id])
        XCTAssertEqual(plan.revision.estimado, c.bytesLiberables)
        XCTAssertTrue(CachesGraficas.permite(c, maximo: true, procesos: procesos, ahora: futuro))
        var p = procesos, apps: [String: Procesos.InfoApp] = [:]
        p.programas = [.init(pid: 990_135, ruta: "/Applications/Codex.app/Contents/MacOS/Codex", apps: &apps)]
        XCTAssertFalse(CachesGraficas.permite(c, maximo: true, procesos: p, ahora: futuro))
        XCTAssertTrue(CachesGraficas.afecta(codex))
        XCTAssertFalse(CachesGraficas.afecta(Rutas.enHome("Library/Application Support/Codex/Default/Cache")))
        XCTAssertFalse(CachesGraficas.permite(a, maximo: true, procesos: procesos))
    }

    func testParticionAntigravityCompruebaIndiceCierresEnlacesYHuella() throws {
        try particiones()
        let raiz = ag.appendingPathComponent("hub-browser-anonymous")
        let red = raiz.appendingPathComponent("Cache/Cache_Data")
        let js = raiz.appendingPathComponent("Code Cache/js")
        let otra = codex.appendingPathComponent("codex-browser-app/Code Cache/js")
        for u in [red, js, otra] { try cacheSimple(u) }
        let nuevas = lista.filter { $0.rutaPrincipal.path.contains("/Partitions/") }
        XCTAssertEqual(Set(nuevas.map(\.rutaPrincipal.path)), Set([red.path, js.path]))
        let e = try XCTUnwrap(nuevas.first { $0.rutaPrincipal.path == red.path })
        XCTAssertTrue(CachesGraficas.permite(e, maximo: true, procesos: procesos, ahora: futuro))
        let original = red.appendingPathComponent("abcdef0123456789_0")
        let datos = try Data(contentsOf: original)
        try datos.write(to: original, options: .atomic)
        XCTAssertFalse(CachesGraficas.permite(e, maximo: true, procesos: procesos, ahora: futuro))
        try datos.dropLast().write(to: original)
        try fm.createSymbolicLink(at: js.appendingPathComponent("copia"), withDestinationURL: original)
        XCTAssertFalse(lista.contains { $0.rutaPrincipal.path.contains("/Partitions/") })
        try fm.removeItem(at: js.appendingPathComponent("copia"))
        try Data(count: 72).write(to: js.appendingPathComponent("index-dir/the-real-index"))
        XCTAssertFalse(lista.contains { $0.rutaPrincipal.path.contains("/Partitions/") })
    }

    func testSeleccionYBorradoDeUnaSolaCarpetaConRelojSimulado() throws {
        let elementos = lista
        XCTAssertEqual(elementos.count, 2)
        let uno = try XCTUnwrap(elementos.first { $0.rutaPrincipal.path == gpu.path })
        let dos = try XCTUnwrap(elementos.first { $0.rutaPrincipal.path == qml.path })
        var lote = PreparacionDirecta(visibles: elementos, inventario: elementos, indice: nil, sesion: .init(), deficit: 1)
        XCTAssertEqual(lote.activos, Set([uno.id, dos.id]))
        XCTAssertEqual(lote.original.estimado, uno.bytesLiberables + dos.bytesLiberables)
        var s = SeleccionDirecta()
        s.excluidos.insert(dos.id)
        lote.actualizar(s)
        XCTAssertEqual(lote.revision.estimado, uno.bytesLiberables)
        XCTAssertEqual(lote.revision.filas.first { $0.id == dos.id }?.resultado?.estado, .omitido)
        lote.actualizar(.init())
        XCTAssertEqual(lote.activos.count, 2)
        lote.actualizar(s)
        let previstos = lote.opciones(informe: nil, objetivo: MaximoDirecto.meta).elementosUsuario
        XCTAssertEqual(previstos.map(\.id), [uno.id])
        XCTAssertTrue(fm.fileExists(atPath: gpu.path))
        XCTAssertTrue(fm.fileExists(atPath: qml.path))
        var retiradas = [String]()
        for el in previstos {
            guard CachesGraficas.permite(el, maximo: true, procesos: procesos, ahora: futuro) else {
                XCTFail("No se pudo revalidar el elemento revisado")
                return
            }
            let orden = try BorradoVerificado(el.rutaPrincipal, analizado: el.creadoParaAnalisis, protegerApps: true)
            try orden.ejecutar(copias: [:], cancelado: { false }, sigueLibre: { true })
            retiradas.append(el.rutaPrincipal.path)
        }
        XCTAssertEqual(retiradas, [gpu.path])
        XCTAssertFalse(fm.fileExists(atPath: gpu.path))
        XCTAssertTrue(fm.fileExists(atPath: qml.path))
    }

    func testRespetaReposoUsoVetoYContenidoAnidado() throws {
        XCTAssertTrue(CachesGraficas.candidatos(procesos: procesos).isEmpty)
        let e = try XCTUnwrap(lista.first { $0.rutaPrincipal.path == gpu.path })
        XCTAssertFalse(CachesGraficas.permite(e, maximo: false, procesos: procesos, ahora: futuro))
        XCTAssertFalse(CachesGraficas.permite(e, maximo: true, procesos: Procesos(), ahora: futuro))
        var p = procesos, apps: [String: Procesos.InfoApp] = [:]
        p.programas = [.init(pid: 990_135, ruta: "/bin/electron", apps: &apps)]
        XCTAssertFalse(CachesGraficas.permite(e, maximo: true, procesos: p, ahora: futuro))
        var otro = e
        otro.desmarcadoAMano = true
        XCTAssertFalse(CachesGraficas.permite(otro, maximo: true, procesos: procesos, ahora: futuro))
        otro = e
        otro.rutas = [gpu.deletingLastPathComponent()]
        XCTAssertFalse(MaximoDirecto.admite(otro))
        XCTAssertFalse(CachesGraficas.permite(otro, maximo: true, procesos: procesos, ahora: futuro))
        try fm.createDirectory(at: gpu.appendingPathComponent("Sessions"), withIntermediateDirectories: false)
        XCTAssertFalse(CachesGraficas.permite(e, maximo: true, procesos: procesos, ahora: futuro))
        XCTAssertEqual(lista.map(\.rutaPrincipal.path), [qml.path])
    }

    func testMismoNombreYLongitudConIdentidadDistintaCancelaLaRetirada() throws {
        let e = try XCTUnwrap(lista.first { $0.rutaPrincipal.path == gpu.path })
        let archivo = gpu.appendingPathComponent("data_1")
        let d = try Data(contentsOf: archivo)
        try d.write(to: archivo, options: .atomic)
        XCTAssertFalse(CachesGraficas.permite(e, maximo: true, procesos: procesos, ahora: futuro))
        try Data(repeating: 1, count: d.count).write(to: archivo)
        XCTAssertFalse(lista.contains { $0.rutaPrincipal.path == gpu.path })
        try fm.createSymbolicLink(at: qml.appendingPathComponent("referencia"), withDestinationURL: archivo)
        XCTAssertTrue(lista.isEmpty)
    }
}
