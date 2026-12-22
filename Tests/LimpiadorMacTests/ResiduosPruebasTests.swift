import Foundation
import XCTest
@testable import LimpiadorMac

final class ResiduosPruebasTests: XCTestCase {
    private let fm = FileManager.default
    private var dir: URL { Rutas.enHome("Library/Preferences") }
    private var futuro: Date { Date().addingTimeInterval(2 * 86_400) }
    private var procesos: Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    override func setUpWithError() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Requiere una cuenta de prueba temporal.")
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func crear(_ prefijo: String = "prueba.maximo.", valores: [String: String] = [:],
                       formato: PropertyListSerialization.PropertyListFormat = .binary) throws -> URL {
        let u = dir.appendingPathComponent(prefijo + UUID().uuidString + ".plist")
        let datos = try PropertyListSerialization.data(fromPropertyList: valores, format: formato, options: 0)
        try datos.write(to: u, options: .withoutOverwriting)
        addTeardownBlock { if self.fm.fileExists(atPath: u.path) { try self.fm.removeItem(at: u) } }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        return u
    }

    private func analizado(_ u: URL) throws -> Elemento {
        var el = try XCTUnwrap(ResiduosPruebas.candidatos(procesos: procesos, ahora: futuro).first { $0.rutaPrincipal == u })
        el.marcable = true
        return el
    }

    func testSoloDiccionariosVaciosDeLosDosDominiosInactivos() throws {
        let uno = try crear()
        let dos = try crear("pruebas.limpiador.")
        let otros = try [crear("prueba.maximo.ajena."), crear("com.gustavo.LimpiadorMac."),
                         crear(valores: ["valor": "conservar"]), crear(formato: .xml)]
        XCTAssertFalse(ResiduosPruebas.candidatos(procesos: procesos).contains { $0.rutaPrincipal == uno })
        let rutas = ResiduosPruebas.candidatos(procesos: procesos, ahora: futuro).map(\.rutaPrincipal)
        XCTAssertTrue(rutas.contains(uno))
        XCTAssertTrue(rutas.contains(dos))
        XCTAssertTrue(Set(rutas).isDisjoint(with: otros))
        let el = try analizado(uno)
        XCTAssertTrue(ResiduosPruebas.reconoce(el))
        XCTAssertTrue(MaximoDirecto.admite(el))
        XCTAssertGreaterThan(el.bytesLiberables, 0)
        XCTAssertTrue(ResiduosPruebas.permite(el, maximo: true, procesos: procesos, ahora: futuro))
        XCTAssertFalse(ResiduosPruebas.permite(el, maximo: false, procesos: procesos, ahora: futuro))
        XCTAssertFalse(ResiduosPruebas.permite(el, maximo: true, procesos: Procesos(), ahora: futuro))
        var p = procesos
        p.lineas = ["xctest LimpiadorMacPackageTests.xctest"]
        XCTAssertFalse(ResiduosPruebas.permite(el, maximo: true, procesos: p, ahora: futuro))
    }

    func testNoSeAdmitenEnlacesPermisosInsegurosNiSustituciones() throws {
        let uno = try crear()
        let el = try analizado(uno)
        let enlace = dir.appendingPathComponent("prueba.maximo." + UUID().uuidString + ".plist")
        try fm.linkItem(at: uno, to: enlace)
        defer { try? fm.removeItem(at: enlace) }
        XCTAssertFalse(ResiduosPruebas.permite(el, maximo: true, procesos: procesos, ahora: futuro))
        try fm.removeItem(at: enlace)
        try fm.createSymbolicLink(at: enlace, withDestinationURL: uno)
        let actual = try analizado(uno)
        try Data(contentsOf: uno).write(to: uno, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: uno.path)
        XCTAssertFalse(ResiduosPruebas.permite(actual, maximo: true, procesos: procesos, ahora: futuro))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: uno.path)
        let rutas = ResiduosPruebas.candidatos(procesos: procesos, ahora: futuro).map(\.rutaPrincipal)
        XCTAssertFalse(rutas.contains(uno))
        XCTAssertFalse(rutas.contains(enlace))
    }

    func testCadaCasillaRetiraSoloSuPreferenciaYElVetoPrevalece() throws {
        let a = try crear(), b = try crear("pruebas.limpiador.")
        let uno = try analizado(a), dos = try analizado(b)
        var plan = PreparacionDirecta(visibles: [uno, dos], inventario: [uno, dos], indice: nil, sesion: .init(), deficit: 1)
        XCTAssertEqual(plan.activos, Set([uno.id, dos.id]))
        var seleccion = SeleccionDirecta()
        seleccion.excluidos.insert(dos.id)
        plan.actualizar(seleccion)
        XCTAssertEqual(plan.revision.estimado, uno.bytesLiberables)
        XCTAssertEqual(plan.opciones(informe: nil, objetivo: MaximoDirecto.meta).elementosUsuario.map(\.id), [uno.id])
        var falso = dos
        falso.desmarcadoAMano = true
        XCTAssertFalse(ResiduosPruebas.permite(falso, maximo: true, procesos: procesos, ahora: futuro))
        falso = dos
        falso.huellaPrueba = nil
        XCTAssertFalse(ResiduosPruebas.permite(falso, maximo: true, procesos: procesos, ahora: futuro))
        guard ResiduosPruebas.permite(uno, maximo: true, procesos: procesos, ahora: futuro) else {
            XCTFail("La preferencia de prueba ya no coincide con la revisada")
            return
        }
        let orden = try BorradoVerificado(a, analizado: uno.creadoParaAnalisis, protegerApps: true)
        try orden.ejecutar(copias: [:], cancelado: { false }, sigueLibre: { true })
        XCTAssertFalse(fm.fileExists(atPath: a.path))
        XCTAssertTrue(fm.fileExists(atPath: b.path))
    }

    func testPreparacionDirectaOmiteVetosYRechazaElCambioDeContenido() throws {
        let a = try crear(), b = try crear("pruebas.limpiador.")
        var veto = try analizado(a)
        veto.desmarcadoAMano = true
        let extras = Escaner.adicionalesDirectos(inventario: [veto], indice: nil, procesos: procesos, ahora: futuro)
        let el = try XCTUnwrap(extras.first { $0.rutaPrincipal.path == b.path })
        XCTAssertFalse(extras.contains { $0.rutaPrincipal.path == a.path })
        let previa = PreparacionDirecta(visibles: extras, inventario: extras, indice: nil, sesion: .init(), deficit: 1)
        let fila = try XCTUnwrap(previa.original.filas.first { $0.id == el.id })
        XCTAssertTrue(fila.preferenciaDePrueba)
        XCTAssertFalse(fila.requiereDescarga)
        XCTAssertTrue(previa.activos.contains(el.id))
        let conDatos = try PropertyListSerialization.data(fromPropertyList: ["valor": 1], format: .binary, options: 0)
        try conDatos.write(to: b)
        let resultado = Limpiador.limpiar([el], modo: .definitivo, maximo: true, soloLoteRevisado: true,
                                         progreso: { _, _ in }, capturar: { self.procesos })
        XCTAssertEqual(resultado.evidencias[el.id]?.estado, .omitido)
        XCTAssertEqual(try Data(contentsOf: b), conDatos)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
    }
}
