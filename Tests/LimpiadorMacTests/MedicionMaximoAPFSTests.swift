import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class MedicionMaximoAPFSTests: XCTestCase {
    private let fm = FileManager.default
    private let raiz = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("lm-APFS-" + UUID().uuidString, isDirectory: true)

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: raiz.path) { try fm.removeItem(at: raiz) }
        try super.tearDownWithError()
    }

    func testLasCarpetasPequenasSinIndiceNoLiberanLosClonesQueSobreviven() throws {
        let carpetas = ["transforms", "kotlin-dsl"].map { raiz.appendingPathComponent($0) }
        for carpeta in carpetas {
            try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let original = carpeta.appendingPathExtension("origen")
            let clon = carpeta.appendingPathComponent("copia")
            try Data(repeating: 51, count: 819_200).write(to: original)
            guard clonefile(original.path, clon.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                throw XCTSkip("El volumen de pruebas no admite clonefile.")
            }
            XCTAssertNil(Privado.medirCarpeta(carpeta.path, maximo: 1))
        }
        let bytes = carpetas.map { Tamanos.recorriendo($0.path) }
        XCTAssertGreaterThan(bytes.reduce(0, +), 1_000_000)
        let resultado = Indice().liberables(de: carpetas, asignados: bytes)
        XCTAssertEqual(resultado.porRuta, [0, 0])
        XCTAssertEqual(resultado.retenido, bytes.reduce(0, +))
        XCTAssertEqual(resultado.comprimidosSinConfirmar, 0)
    }

    func testSinIndiceCuentaElArchivoPrivadoYExcluyeEnlaces() throws {
        let carpeta = raiz.appendingPathComponent("datos")
        try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let original = raiz.appendingPathComponent("externo")
        let unico = carpeta.appendingPathComponent("privado")
        try Data(repeating: 33, count: 200_000).write(to: original)
        try Data(repeating: 52, count: 65_536).write(to: unico)
        try fm.linkItem(at: original, to: carpeta.appendingPathComponent("enlace"))
        try fm.createSymbolicLink(at: carpeta.appendingPathComponent("simbolico"), withDestinationURL: original)
        let bytes = try XCTUnwrap(Privado.consultar(unico.path)?.privado)
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertEqual(Privado.deCarpeta(carpeta.path), bytes)
        let resultado = Indice().liberables(de: [carpeta], asignados: [Tamanos.recorriendo(carpeta.path)])
        XCTAssertEqual(resultado.porRuta, [bytes])
        XCTAssertGreaterThan(resultado.retenido, 0)
    }

    func testElRecursoComprimidoQuedaFueraDelAhorroDelArchivoYDeLaCarpeta() throws {
        let carpeta = raiz.appendingPathComponent("bin")
        try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let original = raiz.appendingPathComponent("origen")
        let copia = carpeta.appendingPathComponent("agy.123.old")
        try Data(repeating: 65, count: 2_000_000).write(to: original)
        let estado = try XCTUnwrap(Compresor.EstadoArchivo(ruta: original.path))
        XCTAssertTrue(Compresor.comprimirArchivoLZFSE(origen: original.path, destino: copia.path, estadoEsperado: estado))
        let bytes = Tamanos.recorriendo(copia.path)
        XCTAssertGreaterThan(bytes, 0)
        for rutas in [[copia], [carpeta], [copia, carpeta]] {
            let resultado = Indice().liberables(de: rutas, asignados: rutas.map { Tamanos.recorriendo($0.path) })
            XCTAssertEqual(resultado.porRuta.reduce(0, +), 0)
            XCTAssertEqual(resultado.comprimidosSinConfirmar, bytes)
        }
    }

    func testLaMetaNoDejaBunSinUnaAccionEnElProyectoQueSeCierra() {
        func crear(_ ruta: String, _ mb: Int64, _ categoria: Categoria) -> Elemento {
            let n = mb * 1_000_000
            return Elemento(nombre: ruta, detalle: "", consecuencia: "", rutas: [URL(fileURLWithPath: ruta)],
                            tamanosRutas: [n], tamano: n, categoria: categoria, riesgo: .seguro,
                            marcable: true, abiertoAhora: true)
        }
        var vite = crear("/proyecto/node_modules/.vite", 20, .proyectos)
        let bun = crear("/Library/Caches/bun", 150, .cachesApps)
        let ids = [vite.id, bun.id]
        let lote = [bun, vite]
        let plan = PlanMaximo.calcular(lote)
        func fuera(_ mb: Int64) -> Set<UUID> {
            LoteMaximo.innecesarios(lote, deficit: mb * 1_000_000, indice: nil, plan: plan,
                                    cierres: Set(ids), proyectos: [ids])
        }
        XCTAssertEqual(fuera(0), Set(ids))
        XCTAssertEqual(fuera(20), [bun.id])
        for mb: Int64 in [21, 100, 150, 170, 200] {
            XCTAssertTrue(fuera(mb).isEmpty)
        }
        XCTAssertTrue(LoteMaximo.sinBeneficio([bun], nil, proyectos: [ids]).contains(bun.id))
        vite.soloEnConjuntoAPFS = true
        XCTAssertEqual(LoteMaximo.sinBeneficio([vite, bun], nil, proyectos: [ids]), Set(ids))
    }
}
