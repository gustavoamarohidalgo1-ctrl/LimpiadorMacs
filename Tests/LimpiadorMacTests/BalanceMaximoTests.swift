import Foundation
import XCTest
@testable import LimpiadorMac

final class BalanceMaximoTests: XCTestCase {
    func testBalanceSoloDelMismoVolumenYSesionSinSumarGanancias() throws {
        let p = PreferenciasDePrueba()
        let inicial = LecturaDiscoMaximo(volumen: "uno", libre: 188_000_000_000)
        let b = try XCTUnwrap(BalanceMaximo(inicial: inicial, fin: 189_000_000_000, administrador: 66_670_592))
        b.guardar(en: p)
        XCTAssertNil(BalanceMaximo.leer(actual: inicial, en: p))
        p.set(b.fin, forKey: LoteMaximo.claveUltimoLibre)
        XCTAssertEqual(BalanceMaximo.leer(actual: inicial, en: p), b)
        XCTAssertNil(BalanceMaximo.leer(actual: .init(volumen: "otro", libre: inicial.libre), en: p))
        XCTAssertNil(BalanceMaximo.leer(actual: nil, en: p))
        XCTAssertNil(b.resumen(actual: 0))
        let resumen = try XCTUnwrap(b.resumen(actual: inicial.libre - 150_000_000))
        XCTAssertTrue(resumen.contains("−" + Formato.bytes(150_000_000)))
        p.set(b.fin - 1, forKey: LoteMaximo.claveUltimoLibre)
        XCTAssertNil(BalanceMaximo.leer(actual: inicial, en: p))
        XCTAssertNil(BalanceMaximo(inicial: inicial, fin: -1, administrador: nil))
        XCTAssertNil(BalanceMaximo(inicial: nil, fin: b.fin, administrador: 0))
    }

    func testSoloSeRecuperaLaFaseAdyacenteDelHistorialAnterior() {
        let fin: Int64 = 189_085_265_920
        let root = "2026-12-20T04:08:18Z\tmodo máximo administrador\t66670592\tRegistros"
        let maxima = "2026-12-20T04:08:19Z\torquestador máximo\t1033957376\tlibre 188.05 GB → \(Formato.bytes(fin)) (7 fases, detenido=false, parada por meta=false)"
        let historial = root + "\n" + maxima + "\n"
        XCTAssertEqual(BalanceMaximo.administradorAnterior(texto: historial, fin: fin), 66_670_592)
        XCTAssertNil(BalanceMaximo.administradorAnterior(texto: historial, fin: 0))
        XCTAssertNil(BalanceMaximo.administradorAnterior(texto: historial + maxima, fin: fin))
        XCTAssertNil(BalanceMaximo.administradorAnterior(texto: historial.replacingOccurrences(of: "detenido=false", with: "detenido=true"), fin: fin))
        XCTAssertNil(BalanceMaximo.administradorAnterior(texto: historial.replacingOccurrences(of: "04:08:18", with: "02:08:18"), fin: fin))
    }

    func testSugerirUnaPasadaConCasiTodoSinAdelantarLosPlazos() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let filas: [RevisionesMaximo.Fila] = [
            .init(grupo: .cargo, bytes: 2_600_000, desde: base.addingTimeInterval(60_000)),
            .init(grupo: .codex, bytes: 225_900_000, desde: base),
            .init(grupo: .modulos, bytes: 363_700_000, desde: base.addingTimeInterval(2700)),
            .init(grupo: .cargo, bytes: 184_000_000, desde: base.addingTimeInterval(8999))
        ]
        let momento = try XCTUnwrap(RevisionesMaximo.sugerencia(filas))
        XCTAssertEqual(momento.acumulado, 773_600_000)
        XCTAssertEqual(momento.resto, 2_600_000)
        XCTAssertEqual(momento.desde, base.addingTimeInterval(9000))
        XCTAssertFalse(momento.texto(ahora: base).contains("analizar ya"))
        XCTAssertTrue(momento.texto(ahora: momento.desde).contains("analizar ya"))
        XCTAssertNil(RevisionesMaximo.sugerencia([]))
        XCTAssertNil(RevisionesMaximo.sugerencia(filas + [.init(grupo: .cargo, bytes: .max, desde: base)]))
    }

    func testNoSeDividenLasFilasDelMismoMinuto() throws {
        let fecha = Date(timeIntervalSince1970: 1_800_000_000)
        let r = RevisionesMaximo.sugerencia([
            .init(grupo: .cargo, bytes: 95, desde: fecha.addingTimeInterval(1)),
            .init(grupo: .codex, bytes: 1, desde: fecha.addingTimeInterval(55)),
            .init(grupo: .modulos, bytes: 4, desde: fecha.addingTimeInterval(130))
        ])
        XCTAssertEqual(r?.acumulado, 96)
        XCTAssertEqual(r?.resto, 4)
    }
}
