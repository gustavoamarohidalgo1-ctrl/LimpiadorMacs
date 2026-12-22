import Foundation
import XCTest
@testable import LimpiadorMac

final class CompresionRutasProtegidasTests: XCTestCase {
    private let fm = FileManager.default
    private let raiz = Rutas.enHome("lm-compresion-protegida-\(UUID().uuidString)")
    private let datos = Data(repeating: 65, count: 131_072)

    override func setUpWithError() throws {
        try fm.createDirectory(at: raiz, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: raiz) }

    private func escribir(_ nombre: String) throws -> URL {
        let archivo = raiz.appendingPathComponent(nombre)
        try fm.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try datos.write(to: archivo)
        return archivo
    }

    func testSoloCuentaElControlInclusoConUnaPrevisionQueIncluyeArchivosProtegidos() throws {
        let control = try escribir("resultados/publicos/repetido.txt")
        let ocultos = try ["resultados/.ssh/repetido.txt", "resultados/.GnuPG/datos/repetido.txt",
            "resultados/.git/objetos/repetido.txt", "resultados/fotos.PhotosLibrary/repetido.txt",
            "resultados/.env.local", "resultados/llave.p12", "resultados/id_ed25519"].map(escribir)
        let plan = Compresion(raices: [raiz.path], minDias: 7)
        let despues = Date(timeIntervalSinceNow: 10 * 86400)
        func buscar(_ aprobados: [String: Compresor.EstadoArchivo]? = nil) -> [String] {
            Compresor.buscar(plan, abiertos: ArchivosAbiertos(), ahora: despues, autorizados: aprobados)
                .candidatos.map(\.ruta)
        }
        XCTAssertEqual(buscar(), [control.path])
        var previstos = [String: Compresor.EstadoArchivo]()
        for archivo in ocultos + [control] {
            previstos[archivo.path] = try XCTUnwrap(Compresor.EstadoArchivo(ruta: archivo.path))
        }
        XCTAssertEqual(buscar(previstos), [control.path])
        XCTAssertTrue(buscar(previstos.filter { $0.key != control.path }).isEmpty)
        XCTAssertFalse(plan.autoriza(ocultos[2].deletingLastPathComponent()))
    }

    func testRevalidarElMismoArchivoTrasSustituirSuCarpetaPorUnEnlace() throws {
        let archivo = try escribir("resultados/visible/datos.txt")
        let inicial = Rutas.real(archivo)
        XCTAssertTrue(Compresor.rutaPermitidaParaComprimir(archivo.path, esperada: inicial))
        let visible = archivo.deletingLastPathComponent()
        let privada = raiz.appendingPathComponent("resultados/.ssh")
        try fm.moveItem(at: visible, to: privada)
        try fm.createSymbolicLink(at: visible, withDestinationURL: privada)
        XCTAssertFalse(Compresor.rutaPermitidaParaComprimir(archivo.path, esperada: inicial))
        XCTAssertFalse(Compresor.rutaPermitidaParaComprimir(archivo.path))
        let actuales = try Data(contentsOf: archivo)
        XCTAssertEqual(actuales, datos)
    }
}
