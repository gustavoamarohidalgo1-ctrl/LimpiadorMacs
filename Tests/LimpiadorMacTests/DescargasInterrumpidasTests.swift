import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class DescargasInterrumpidasTests: XCTestCase {
    private typealias Regla = DescargasInterrumpidas
    private let fm = FileManager.default

    private func libres() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    private func temporal(_ cuerpo: (URL, URL) throws -> Void) throws {
        let casa = URL(fileURLWithPath: Rutas.real(URL(fileURLWithPath: Rutas.tmp)))
            .appendingPathComponent("lm-descargas-" + UUID().uuidString)
        try fm.createDirectory(at: casa, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: casa) }
        let base = try XCTUnwrap(Regla.Descarga.openCode.raiz(casa))
        let motor = URL(fileURLWithPath: base)
        try fm.createDirectory(at: motor, withIntermediateDirectories: true)
        try cuerpo(casa, motor)
    }

    func testSoloEsValidoElReciboDeLaMismaInstalacionPosteriorALaDescarga() {
        let inicio = Date(timeIntervalSince1970: 100_000)
        let limite = inicio.addingTimeInterval(300)
        let receta: [String: Any] = [
            "PackageIdentifier": "com.microsoft.package.Microsoft_AutoUpdate.app",
            "PackageVersion": "4.87.26121439",
            "InstallPrefixPath": "Library/Application Support/Microsoft/MAU2.0",
            "InstallDate": inicio.addingTimeInterval(12)
        ]
        XCTAssertTrue(Regla.reciboValido(receta, descarga: inicio, limite: limite))
        for campo in receta.keys {
            var alterada = receta
            alterada.removeValue(forKey: campo)
            XCTAssertFalse(Regla.reciboValido(alterada, descarga: inicio, limite: limite))
        }
        var otra = receta
        otra["PackageVersion"] = "4.88.26121439"
        XCTAssertFalse(Regla.reciboValido(otra, descarga: inicio, limite: limite))
        for fuera in [inicio.addingTimeInterval(-1), limite.addingTimeInterval(1)] {
            otra = receta
            otra["InstallDate"] = fuera
            XCTAssertFalse(Regla.reciboValido(otra, descarga: inicio, limite: limite))
        }
    }

    func testLaFirmaExigeEstadoYEquipoDeInstaladorDeMicrosoft() {
        let firma = """
         Status: signed by a developer certificate issued by Apple for distribution
         Certificate Chain:
          1. Developer ID Installer: Microsoft Corporation (UBF8T346G9)
          2. Developer ID Certification Authority
          3. Apple Root CA
        """
        XCTAssertTrue(Regla.instaladorFirmado(estado: 0, texto: firma))
        XCTAssertFalse(Regla.instaladorFirmado(estado: 1, texto: firma))
        for cambio in ["Installer", "Microsoft Corporation", "UBF8T346G9", "Apple Root CA", "Status:", "issued by Apple"] {
            XCTAssertFalse(Regla.instaladorFirmado(estado: 0, texto: firma.replacingOccurrences(of: cambio, with: "otra")))
        }
        XCTAssertFalse(Regla.instaladorFirmado(estado: 0, texto: firma + "\nStatus: unsigned"))
    }

    func testElNombreNoAutorizaUnPaqueteNiLaCarpetaDeMicrosoft() throws {
        try temporal { casa, _ in
            let falsa = casa.appendingPathComponent(Regla.Descarga.microsoft.archivo)
            try Data("xar!".utf8).write(to: falsa)
            XCTAssertFalse(Regla.esInstaladorMicrosoft(falsa.path))
            XCTAssertFalse(Regla.esInstaladorMicrosoft("/Library/Caches/com.microsoft.autoupdate.fba"))
            XCTAssertFalse(Regla.esInstaladorMicrosoft("/Library/Caches/com.microsoft.autoupdate.fba/0/MSau04/" + falsa.lastPathComponent))
            XCTAssertNil(Regla.Descarga.microsoft.raiz(casa))
            XCTAssertTrue(Regla.candidatos(casa: casa, procesos: libres()).isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: falsa.path))
        }
    }

    func testElMotorEnExtraccionYLaDescargaParcialDeCEFSeConservan() throws {
        try temporal { casa, motor in
            let d = Regla.Descarga.openCode
            let staging = motor.appendingPathComponent(".\(d.version).staging-5201-1/OpenCode Browser Engine.app")
            let cef = motor.appendingPathComponent("cef")
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.createDirectory(at: cef, withIntermediateDirectories: true)
            let archivos = [motor.appendingPathComponent(d.archivo), cef.appendingPathComponent(".158.0.7-dab5bda58479467b.part")]
            for u in archivos { try Data(repeating: 42, count: 65_536).write(to: u) }
            let informe = Regla.inspeccionar(casa: casa, procesos: libres())
            XCTAssertTrue(informe.candidatos.isEmpty)
            XCTAssertTrue(informe.detalle.contains("OpenCode"))
            XCTAssertTrue(informe.detalle.contains("reanudarse"))
            XCTAssertFalse(Regla.finalizada(d, base: motor.path, casa: casa))
            XCTAssertTrue(fm.fileExists(atPath: staging.path))
            for u in archivos { XCTAssertEqual(try Data(contentsOf: u).count, 65_536) }
        }
    }

    func testExigeDestinoFinalSinMarcasDeReanudacionYRechazaEnlaces() throws {
        try temporal { casa, motor in
            let d = Regla.Descarga.openCode
            let parcial = motor.appendingPathComponent(d.archivo)
            let version = motor.appendingPathComponent(d.version)
            let app = version.appendingPathComponent("OpenCode Browser Engine.app")
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(repeating: 1, count: d.longitud).write(to: parcial)
            XCTAssertTrue(Regla.finalizada(d, base: motor.path, casa: casa))
            XCTAssertTrue(Regla.candidatos(casa: casa, procesos: libres()).isEmpty)
            for marca in [".resume", ".\(d.version).staging-77-1", ".descarga.lock", "otro.part"] {
                let extra = motor.appendingPathComponent(marca)
                try Data([1]).write(to: extra)
                XCTAssertFalse(Regla.finalizada(d, base: motor.path, casa: casa))
                try fm.removeItem(at: extra)
            }
            let movida = casa.appendingPathComponent("instalacion")
            try fm.moveItem(at: version, to: movida)
            try fm.createSymbolicLink(at: version, withDestinationURL: movida)
            XCTAssertFalse(Regla.finalizada(d, base: motor.path, casa: casa))
            XCTAssertTrue(fm.fileExists(atPath: movida.path))
        }
    }

    func testNoSeOfreceSiHayUnActualizadorOUnMotorEnUso() {
        for (d, programa) in [(Regla.Descarga.microsoft, "msupdate"), (.openCode, "opencode-browser-engine")] {
            let base = "/private/tmp/lm-demo"
            XCTAssertFalse(Regla.sinActividad(d, base: base, procesos: Procesos()))
            var p = libres(), apps: [String: Procesos.InfoApp] = [:]
            XCTAssertTrue(Regla.sinActividad(d, base: base, procesos: p))
            p.programas = [.init(pid: 888_888, ruta: "/bin/" + programa, apps: &apps)]
            XCTAssertFalse(Regla.sinActividad(d, base: base, procesos: p))
        }
    }

    func testElPlanNuncaExtiendeUnaCasillaAlMotorOAlDirectorioContenedor() throws {
        let d = Regla.Descarga.openCode
        let ruta = try XCTUnwrap(d.ruta(Rutas.home))
        let base = try XCTUnwrap(d.raiz(Rutas.home))
        var el = d.elemento(ruta, bytes: 4096)
        el.marcable = true
        XCTAssertTrue(Regla.reconoce(el))
        XCTAssertTrue(el.seleccionado && el.siempreVisible && el.nivel == .maximo)
        XCTAssertFalse(Regla.permite(el, maximo: false, procesos: libres()))
        el.desmarcadoAMano = true
        XCTAssertFalse(Regla.reconoce(el))
        XCTAssertFalse(Regla.permite(el, maximo: true, procesos: libres()))
        el.desmarcadoAMano = false
        el.rutas.append(URL(fileURLWithPath: base))
        XCTAssertFalse(Regla.reconoce(el))
        XCTAssertFalse(Regla.permite(el, maximo: true, procesos: libres()))
        el.nombre = "Restos"
        for p in [base, base + "/cef", base + "/motor.app", Rutas.padre(base)] {
            el.rutas = [URL(fileURLWithPath: p)]
            XCTAssertFalse(Regla.permite(el, maximo: true, procesos: libres()))
        }
    }
}
