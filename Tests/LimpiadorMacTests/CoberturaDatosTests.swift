import XCTest
@testable import LimpiadorMac

final class CoberturaDatosTests: XCTestCase {
    typealias Sistema = DatosDelSistema

    private func informe() -> Sistema.Informe {
        var i = Sistema.Informe()
        i.usadoDatos = 31_550_000_000
        i.visto = 18_539_987_712
        i.papelera = 12_288
        i.recursosTotal = 14_180_000_000
        i.recursosIlegibles = 8_980_000_000
        i.soloRoot = 4_030_000_000
        i.purgable = 354_800_000
        i.rosetta = .init(bytes: 6_550_000_000, appsIntel: [], bytesPrivados: 0)
        i.coreSpotlight = .init(bytesFisicos: 199_700_000, bytesPipeline: 132_000_000,
            docIDs: nil, objetosVivos: nil, ratioInflado: nil, pipelinesAtascados: [],
            ahorroEstimado: 0, resumen: "Índice")
        i.coreSpotlightEnDatos = true
        return i
    }

    func testRecursosLegiblesPrebootPurgableYPipelineNoSeSumanOtraVez() throws {
        let i = informe()
        let c = try XCTUnwrap(CoberturaDatos(i))
        XCTAssertEqual(c.sinRevisar, 13_010_000_000)
        XCTAssertEqual(c.partes.map(\.bytes), [8_980_000_000, 199_700_000])
        XCTAssertEqual(c.sinAtribuir, 3_830_300_000)
        XCTAssertEqual(c.sinRevisar, c.partes.reduce(c.sinAtribuir) { $0 + $1.bytes })
        XCTAssertFalse(c.medidasIncompatibles)
        XCTAssertEqual(i.total, 18_210_000_000)
        XCTAssertEqual(i.bytesComponentesCondicionales, 0)
    }

    func testCarpetaPersonalEnOtroVolumenYCuentasGuardadas() throws {
        var i = informe()
        i.coreSpotlightEnDatos = false
        i.cuentasBorradas = 500_000_000
        i.soloRoot = 3_530_000_000
        let c = try XCTUnwrap(CoberturaDatos(i))
        XCTAssertEqual(c.partes.map(\.bytes), [8_980_000_000, 500_000_000])
        XCTAssertEqual(c.sinAtribuir, 3_530_000_000)
    }

    func testSoloMedidasAdmitidasOcultasYSinDuplicar() throws {
        var i = informe()
        let indice = "/System/Volumes/Data/.Spotlight-V100"
        let privada = "/private/var/db/AppleIntelligencePlatform"
        i.ocultos = [.init(ruta: indice, que: "Índice", protegida: false),
                     .init(ruta: privada, que: "Privada", protegida: true)]
        let c = try XCTUnwrap(CoberturaDatos(i, medidas: [
            .init(ruta: indice, bytes: 600_000_000),
            .init(ruta: indice, bytes: 600_000_000),
            .init(ruta: indice + "/sub", bytes: 500_000_000),
            .init(ruta: privada, bytes: 100_000_000),
            .init(ruta: "/private/var/db/uuidtext", bytes: 600_000_000),
            .init(ruta: "/Users/Deleted Users", bytes: 500_000_000),
            .init(ruta: "/System/Library/AssetsV2", bytes: 14_180_000_000)
        ]))
        XCTAssertEqual(c.sinAtribuir, 3_230_300_000)
        XCTAssertEqual(c.partes.last?.bytes, 600_000_000)
        XCTAssertFalse(c.medidasIncompatibles)
    }

    func testLecturasDesfasadasNoAgotanElResidualYNoDesbordan() throws {
        var i = informe()
        let ruta = "/private/var/dirs_cleaner"
        i.ocultos = [.init(ruta: ruta, que: "Temporales", protegida: false)]
        let c = try XCTUnwrap(CoberturaDatos(i, medidas: [.init(ruta: ruta, bytes: .max)]))
        XCTAssertTrue(c.medidasIncompatibles)
        XCTAssertEqual(c.sinAtribuir, 3_830_300_000)
        XCTAssertTrue(Sistema.medidasRoot("\(Int64.max)\t\(ruta)").isEmpty)
        i.cuentasBorradas = 4_000_000_000
        i.soloRoot = 30_000_000
        let sinIndice = try XCTUnwrap(CoberturaDatos(i))
        XCTAssertTrue(sinIndice.medidasIncompatibles)
        XCTAssertEqual(sinIndice.sinAtribuir, 30_000_000)
    }

    func testNoSePresentanEstimacionesSinAnalisisRecienteOConDatosInvalidos() {
        var i = informe()
        i.accesoTotal = false
        XCTAssertNil(CoberturaDatos(i))
        i = informe()
        i.soloRoot = nil
        XCTAssertNil(CoberturaDatos(i))
        i = informe()
        i.visto = nil
        XCTAssertNil(CoberturaDatos(i))
        i = informe()
        i.recursosIlegibles = Int64.max
        XCTAssertNil(CoberturaDatos(i))
        i = informe()
        i.papelera = -1
        XCTAssertNil(CoberturaDatos(i))
    }
}
