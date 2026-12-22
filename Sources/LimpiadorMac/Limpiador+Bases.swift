import Foundation
import SQLite3

extension AccionLimpieza {
    var compactaBase: Bool {
        if case .comando(let programa, _, _, _) = self { return programa.hasSuffix("/sqlite3") }
        return false
    }
}

extension Limpiador {
    static func rutaDeRespaldo(_ ruta: String) -> String { ruta + ".limpiadormac-respaldo" }
}

/// SQLite lee los cambios confirmados del WAL y produce un respaldo autónomo. El limpiador nunca
/// sustituye la base ni retira sus diarios, ni siquiera cuando SQLite confirma daños.
struct RespaldoDeBase {
    let base: String
    let inicial: Estado
    private let copia: Estado
    static let diarios = ["-wal", "-journal"]
    static let sql = "VACUUM;"

    enum Integridad: Equatable { case valida, corrupta, desconocida }
    enum Comprobacion {
        case bien
        case sinDevolver(String)
    }

    struct Estado: Hashable, Sendable {
        /// SQLite actualiza los campos de lectura en memoria compartida incluso al leer en modo
        /// de solo lectura. Comprobamos que el índice siga siendo el mismo archivo y tenga el mismo
        /// tamaño, sin exigir fechas de escritura constantes. Los diarios se comparan completos.
        struct IndiceWAL: Hashable, Sendable {
            let dispositivo: Int32
            let inodo: UInt64
            let creado: Compresor.Tiempo
            let tamano: Int64
        }

        let archivo: IdentidadArchivoAnalizado
        let auxiliares: [String: IdentidadArchivoAnalizado]
        let indiceWAL: IndiceWAL?

        init?(_ ruta: String) {
            var st = stat()
            guard lstat(ruta, &st) == 0, let archivo = IdentidadArchivoAnalizado(st), st.st_size > 0 else { return nil }
            self.archivo = archivo
            var otros: [String: IdentidadArchivoAnalizado] = [:]
            var indice: IndiceWAL?
            for sufijo in RespaldoDeBase.diarios + ["-shm"] {
                guard lstat(ruta + sufijo, &st) == 0 else {
                    if errno == ENOENT { continue }
                    return nil
                }
                guard let identidad = IdentidadArchivoAnalizado(st) else { return nil }
                if sufijo == "-shm" {
                    let e = identidad.estado
                    indice = IndiceWAL(dispositivo: e.dispositivo, inodo: e.inodo, creado: e.creado, tamano: e.tamano)
                } else {
                    otros[sufijo] = identidad
                }
            }
            auxiliares = otros
            indiceWAL = indice
        }

        func mismoArchivo(que otro: Estado) -> Bool {
            let a = archivo.estado, b = otro.archivo.estado
            return a.dispositivo == b.dispositivo && a.inodo == b.inodo && a.creado == b.creado
        }

        var tamano: Int64 { archivo.estado.tamano + (auxiliares["-wal"]?.estado.tamano ?? 0) }
    }

    /// No reutilizar ni sobrescribir una copia previa, incluidos los diarios clonados por versiones anteriores.
    static func sinRespaldoPendiente(_ base: String) -> Bool {
        let destino = Limpiador.rutaDeRespaldo(base)
        let sufijos = diarios + ["-shm"]
        let rutas = [destino] + sufijos.map { destino + $0 } + sufijos.map { Limpiador.rutaDeRespaldo(base + $0) }
        return rutas.allSatisfy { ruta in
            var st = stat()
            return lstat(ruta, &st) != 0 && errno == ENOENT
        }
    }

    static func preparar(_ base: String) -> (respaldo: RespaldoDeBase?, fallo: String?) {
        guard sinRespaldoPendiente(base) else { return (nil, "revisa el respaldo anterior y sus diarios") }
        guard let inicial = Estado(base), integra(base), inicial == Estado(base) else {
            return (nil, "no pude confirmar que la base esté íntegra y sin cambios")
        }
        let destino = Limpiador.rutaDeRespaldo(base)
        let fd = open(destino, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return (nil, "no pude reservar un respaldo nuevo") }
        var st = stat()
        let propia = fstat(fd, &st) == 0
        close(fd)
        guard propia, copiar(base, a: destino), integra(destino), let copia = Estado(destino),
              copia.archivo.estado.dispositivo == st.st_dev, copia.archivo.estado.inodo == st.st_ino,
              copia.auxiliares.isEmpty, copia.indiceWAL == nil, inicial == Estado(base) else {
            return (nil, "el respaldo puede estar incompleto o la base cambió. Revisa \(Formato.rutaCorta(destino))")
        }
        return (RespaldoDeBase(base: base, inicial: inicial, copia: copia), nil)
    }

    private static func copiar(_ ruta: String, a destino: String) -> Bool {
        var origen: OpaquePointer?, salida: OpaquePointer?
        defer { sqlite3_close(salida); sqlite3_close(origen) }
        guard sqlite3_open_v2(ruta, &origen, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              sqlite3_open_v2(destino, &salida, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              // Solo la salida recién reservada usa bloqueo exclusivo. Así SQLite mantiene en memoria
              // el índice WAL al pasar la copia a DELETE, sin dejar un archivo -shm junto al respaldo.
              sqlite3_exec(salida, "PRAGMA locking_mode=EXCLUSIVE", nil, nil, nil) == SQLITE_OK,
              let trabajo = sqlite3_backup_init(salida, "main", origen, "main") else { return false }
        let paso = sqlite3_backup_step(trabajo, -1)
        let fin = sqlite3_backup_finish(trabajo)
        // Solo sobre la copia, para que no dependa de archivos auxiliares.
        return paso == SQLITE_DONE && fin == SQLITE_OK
            && sqlite3_exec(salida, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK
    }

    func sigueVigente() -> Bool {
        Estado(Limpiador.rutaDeRespaldo(base)) == copia && Estado(base) == inicial
    }

    /// Solo un comando completado y verificado permite retirar la copia que acabamos de hacer.
    func comprobar(compactacionCorrecta: Bool = false) -> Comprobacion {
        let destino = Limpiador.rutaDeRespaldo(base)
        let aviso = "No sustituí la base ni retiré sus diarios. Revisa el respaldo en \(Formato.rutaCorta(destino))."
        guard compactacionCorrecta, let actual = Estado(base), inicial.mismoArchivo(que: actual) else {
            return .sinDevolver("no se confirmó la compactación de la base original. \(aviso)")
        }
        switch Self.integridad(base) {
        case .desconocida: return .sinDevolver("no se pudo completar la comprobación de SQLite. \(aviso)")
        case .corrupta: return .sinDevolver("SQLite detectó daños. \(aviso)")
        case .valida: break
        }
        guard actual == Estado(base), Estado(destino) == copia, unlink(destino) == 0 else {
            return .sinDevolver("cambió un archivo o no pude retirar el respaldo. \(aviso)")
        }
        return .bien
    }

    static func integra(_ base: String) -> Bool { integridad(base) == .valida }

    /// Abrir, bloquear o leer puede fallar incluso con una base sana. Un archivo vacío también da «ok»
    /// en SQLite, así que Estado exige que el original tenga contenido.
    static func integridad(_ base: String) -> Integridad {
        guard Estado(base) != nil else { return .desconocida }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(base, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else {
            return .desconocida
        }
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        let inicio = sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &st, nil)
        guard inicio == SQLITE_OK else { return inicio == SQLITE_CORRUPT ? .corrupta : .desconocida }
        var ok = false
        while true {
            switch sqlite3_step(st) {
            case SQLITE_DONE: return ok ? .valida : .desconocida
            case SQLITE_CORRUPT: return .corrupta
            case SQLITE_ROW:
                guard let texto = sqlite3_column_text(st, 0) else { return .desconocida }
                if String(cString: texto) != "ok" { return .corrupta }
                if ok { return .desconocida }
                ok = true
            default: return .desconocida
            }
        }
    }
}
