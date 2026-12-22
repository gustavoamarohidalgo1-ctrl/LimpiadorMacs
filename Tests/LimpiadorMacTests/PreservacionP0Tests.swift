import Foundation
import SQLite3
import XCTest
@testable import LimpiadorMac

final class PreservacionP0Tests: XCTestCase {
    private let fm = FileManager.default
    private let dir = URL(fileURLWithPath: "/private/tmp/lm-preservacion-\(UUID().uuidString)", isDirectory: true)
    private var base: String { dir.appendingPathComponent("prueba.sqlite").path }
    private var copia: String { Limpiador.rutaDeRespaldo(base) }
    private var contexto: Contexto {
        Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: Procesos(), accesoTotal: false)
    }

    override func setUpWithError() throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: dir) }

    @discardableResult private func archivo(_ nombre: String, horas: Double = 25, bytes: Int = 1_048_576) throws -> URL {
        let url = dir.appendingPathComponent(nombre)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 42, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-horas * 3600)], ofItemAtPath: url.path)
        return url
    }

    private func ejecutar(_ sql: String) {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(base, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    private func entero(_ ruta: String, sql: String) -> Int32 {
        var db: OpaquePointer?, stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        guard sqlite3_open_v2(ruta, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return -1 }
        return sqlite3_column_int(stmt, 0)
    }

    private func filas(_ ruta: String) -> Int32 {
        entero(ruta, sql: "SELECT count(*) FROM t NOT INDEXED")
    }

    func testFalloDeLecturaConservaLaSegundaInsercionYElRespaldo() throws {
        ejecutar("CREATE TABLE t (id INTEGER PRIMARY KEY); INSERT INTO t VALUES (1)")
        let respaldo = try XCTUnwrap(RespaldoDeBase.preparar(base).respaldo)
        ejecutar("INSERT INTO t VALUES (2)")
        XCTAssertFalse(respaldo.sigueVigente())
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: base)
        if getuid() != 0 {
            XCTAssertEqual(RespaldoDeBase.integridad(base), .desconocida)
            if case .bien = respaldo.comprobar(compactacionCorrecta: true) { XCTFail("Lectura imposible") }
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: base)
        if case .bien = respaldo.comprobar() { XCTFail("No se confirmó el comando") }
        XCTAssertEqual(filas(base), 2)
        XCTAssertEqual(filas(copia), 1)
        XCTAssertNil(RespaldoDeBase.preparar(base).respaldo)
        XCTAssertEqual(filas(copia), 1)
    }

    func testBloqueoEsIncertidumbreYNoProvocaRestauracion() throws {
        ejecutar("CREATE TABLE t (id INTEGER PRIMARY KEY); INSERT INTO t VALUES (1)")
        let respaldo = try XCTUnwrap(RespaldoDeBase.preparar(base).respaldo)
        ejecutar("INSERT INTO t VALUES (2)")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(base, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(RespaldoDeBase.integridad(base), .desconocida)
        if case .bien = respaldo.comprobar(compactacionCorrecta: true) { XCTFail("Base bloqueada") }
        XCTAssertEqual(sqlite3_exec(db, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(filas(base), 2)
        XCTAssertEqual(filas(copia), 1)
    }

    func testLecturaDelEsquemaYRespaldoIncluyenElWAL() throws {
        ejecutar("PRAGMA journal_mode=WAL; CREATE TABLE t (id INTEGER PRIMARY KEY)")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(base, &db), SQLITE_OK)
        let sql = "PRAGMA wal_autocheckpoint=0; INSERT INTO t VALUES (1); CREATE TABLE sinClave (v TEXT)"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(fm.fileExists(atPath: base + "-wal"))
        XCTAssertFalse(Escaner.vacuumSinRiesgo(base))
        let preparada = RespaldoDeBase.preparar(base)
        XCTAssertTrue(fm.fileExists(atPath: base + "-wal"))
        XCTAssertFalse(fm.fileExists(atPath: copia + "-wal"))
        XCTAssertFalse(fm.fileExists(atPath: copia + "-shm"))
        XCTAssertEqual(filas(copia), 1)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        XCTAssertNotNil(preparada.respaldo, preparada.fallo ?? "")
        XCTAssertEqual(filas(base), 1)
        XCTAssertEqual(filas(copia), 1)
        XCTAssertFalse(Escaner.vacuumSinRiesgo(base))
        XCTAssertFalse(Escaner.vacuumSinRiesgo(copia))
    }

    func testIntegridadFallidaConservaAmbasVersiones() throws {
        ejecutar("CREATE TABLE t (id INTEGER PRIMARY KEY, valor TEXT); CREATE INDEX porValor ON t(valor); INSERT INTO t VALUES (1,'uno')")
        let respaldo = try XCTUnwrap(RespaldoDeBase.preparar(base).respaldo)
        ejecutar("INSERT INTO t VALUES (2,'dos')")
        // Dañar un único byte del índice en el archivo sintético cerrado. La tabla sigue teniendo dos filas.
        let pagina = Int(entero(base, sql: "PRAGMA page_size"))
        let raiz = Int(entero(base, sql: "SELECT rootpage FROM sqlite_master WHERE name='porValor'"))
        let datos = try Data(contentsOf: URL(fileURLWithPath: base))
        guard pagina > 0, raiz > 1, raiz * pagina <= datos.count else { return XCTFail("Índice no encontrado") }
        let rango = (raiz - 1) * pagina ..< raiz * pagina
        let pos = try XCTUnwrap(datos.range(of: Data("dos".utf8), in: rango))
        let archivo = try FileHandle(forWritingTo: URL(fileURLWithPath: base))
        try archivo.seek(toOffset: UInt64(pos.lowerBound))
        try archivo.write(contentsOf: Data("f".utf8))
        try archivo.close()
        XCTAssertEqual(RespaldoDeBase.integridad(base), .corrupta)
        if case .bien = respaldo.comprobar(compactacionCorrecta: true) { XCTFail("SQLite detectó un fallo") }
        XCTAssertEqual(filas(base), 2)
        XCTAssertEqual(filas(copia), 1)
    }

    func testRespaldoDeBaseWALCerradaToleraLaLecturaDelIndiceCompartido() throws {
        ejecutar("PRAGMA journal_mode=WAL; CREATE TABLE t (id INTEGER PRIMARY KEY); INSERT INTO t VALUES (1)")
        XCTAssertTrue(Escaner.vacuumSinRiesgo(base))
        let preparada = RespaldoDeBase.preparar(base)
        let respaldo = try XCTUnwrap(preparada.respaldo)
        XCTAssertTrue(Escaner.vacuumSinRiesgo(base))
        XCTAssertTrue(respaldo.sigueVigente())
        XCTAssertEqual(filas(copia), 1)
        ejecutar("INSERT INTO t VALUES (2)")
        XCTAssertFalse(respaldo.sigueVigente())
        XCTAssertEqual(filas(base), 2)
        XCTAssertEqual(filas(copia), 1)
    }

    func testUnaBaseSinClaveNoSeAdmitePorSuNombreNiPorTextoEnElEsquema() {
        ejecutar("CREATE TABLE t (id INTEGER PRIMARY KEY); CREATE TABLE sqliteLocal (v TEXT DEFAULT 'WITHOUT ROWID')")
        XCTAssertFalse(Escaner.vacuumSinRiesgo(base))
    }

    func testSoloRetiraSuPropioRespaldoDespuesDeVerificar() throws {
        ejecutar("CREATE TABLE t (id INTEGER PRIMARY KEY); INSERT INTO t VALUES (1)")
        let respaldo = try XCTUnwrap(RespaldoDeBase.preparar(base).respaldo)
        XCTAssertTrue(respaldo.sigueVigente())
        ejecutar("VACUUM")
        if case .sinDevolver(let motivo) = respaldo.comprobar(compactacionCorrecta: true) { XCTFail(motivo) }
        XCTAssertEqual(filas(base), 1)
        XCTAssertFalse(fm.fileExists(atPath: copia))
    }

    func testNoIncluyeVarCacheConNiSinBrew() throws {
        let informe = try archivo("var/cache/otra-herramienta/informe.pdf", horas: 22 * 24, bytes: 2_300_000)
        let c = contexto
        XCTAssertTrue(Escaner().homebrewAvanzado190(c, prefijos: [dir.path]).isEmpty)
        let brew = try archivo("bin/brew", bytes: 0)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
        XCTAssertTrue(Escaner().homebrewAvanzado190(c, prefijos: [dir.path]).isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: informe.path))
    }

    func testAgentForgeExcluyeDiariosAunqueLaBaseEsteVacia() throws {
        try archivo("state.sqlite", bytes: 0)
        try archivo("state.sqlite-wal")
        try archivo("state.sqlite-shm")
        XCTAssertTrue(Escaner().temporalesAgentForge190(en: dir).isEmpty)
        let temporal = try archivo("anterior.tmp")
        XCTAssertEqual(Escaner().temporalesAgentForge190(en: dir).flatMap(\.rutas), [temporal])
    }

    func testDesmarcarAntiguosConservaElArchivoYLosNuevos() throws {
        let id = "com.prueba.temporales"
        let prefijo = "." + id + "."
        let antiguo = try archivo(prefijo + "ABCDEF")
        let reciente = try archivo(prefijo + "ABC123", horas: 3)
        var grupos = Escaner().temporalesSueltos(de: id, en: dir.path, contexto)
        XCTAssertEqual(grupos.count, 2)
        for i in grupos.indices {
            grupos[i].marcable = true
            grupos[i].tamano = grupos[i].tamanoFijo ?? 0
            if grupos[i].nivel == .normal {
                grupos[i].desmarcadoAMano = true
                grupos[i].seleccionado = false
            }
        }
        let lote = LoteMaximo(plan: .calcular(grupos), visibles: grupos, indice: nil, bloqueos: [], bloqueoGradle: nil)
        XCTAssertEqual(lote.inmediatos.count, 1)
        let grupo = try XCTUnwrap(lote.inmediatos.first)
        XCTAssertEqual(grupo.inventarioSueltos.map(\.ruta), [reciente.path])
        let nuevo = try archivo(prefijo + "NUEVO1", horas: 3)
        let resultado = Limpiador.borrarSueltos(en: dir.path, prefijo: prefijo, minHoras: 2,
            inventario: grupo.inventarioSueltos, abiertos: { ArchivosAbiertos() })
        XCTAssertEqual(resultado.borrados, 1)
        XCTAssertEqual(resultado.bytes, lote.bytesInmediatos)
        XCTAssertTrue(fm.fileExists(atPath: antiguo.path))
        XCTAssertTrue(fm.fileExists(atPath: nuevo.path))
        XCTAssertFalse(fm.fileExists(atPath: reciente.path))
    }

    func testTemporalesSustituidosYSinVerificacionSeConservan() throws {
        let prefijo = ".com.prueba.temporales."
        let nombre = prefijo + "ABC123"
        let original = try archivo(nombre)
        let lista = TemporalesSueltos.listar(en: dir.path, prefijo: prefijo, minHoras: 2, abiertos: ArchivosAbiertos())
        let archivoInicial = try XCTUnwrap(lista.viejos.first)
        let sinVerificar = Limpiador.borrarSueltos(en: dir.path, prefijo: prefijo, minHoras: 2,
            inventario: lista.viejos, abiertos: { nil })
        XCTAssertEqual(sinVerificar.borrados, 0)
        try fm.moveItem(at: original, to: dir.appendingPathComponent("otro"))
        try archivo(nombre)
        try fm.setAttributes([.modificationDate: archivoInicial.modificado], ofItemAtPath: original.path)
        let resultado = Limpiador.borrarSueltos(en: dir.path, prefijo: prefijo, minHoras: 2,
            inventario: lista.viejos, abiertos: { ArchivosAbiertos() })
        XCTAssertEqual(resultado.borrados, 0)
        XCTAssertEqual(resultado.omitidos, 1)
        XCTAssertTrue(fm.fileExists(atPath: original.path))
    }
}
