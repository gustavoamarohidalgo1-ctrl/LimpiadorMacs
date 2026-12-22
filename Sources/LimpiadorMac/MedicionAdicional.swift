import Foundation

/// Solo lectura. La ventana de autenticación pertenece a macOS. El comando
/// es fijo y no recibe nombres del inventario ni argumentos del usuario.
struct MedicionAdicional: Sendable {
    typealias Accion = DatosDelSistema.AccionSistema
    static let simbolos = "/System/Library/Caches/com.apple.coresymbolicationd/data"
    static let cola = "/private/var/dirs_cleaner"
    static let fechaLimite: TimeInterval = 300
    let fecha: Date
    private let medidos: [Accion: Int64]

    init(salida: String, fecha: Date = Date()) {
        self.fecha = fecha
        var tamano = [Accion: Int64]()
        for linea in salida.split(whereSeparator: \.isNewline) {
            let partes = linea.split(separator: "\t")
            guard partes.count == 2, let kb = Int64(partes[0].trimmingCharacters(in: .whitespaces)),
                  kb >= 0, kb <= Int64.max / 1024 else { continue }
            let accion: Accion
            if partes[1] == Self.simbolos { accion = .simbolosSistema }
            else if partes[1] == Self.cola { accion = .colaDeBorrado }
            else { continue }
            tamano[accion] = min(tamano[accion] ?? Int64.max, kb * 1024)
        }
        medidos = tamano
    }

    func bytes(_ accion: Accion, ahora: Date = Date()) -> Int64 {
        guard (0...Self.fechaLimite).contains(ahora.timeIntervalSince(fecha)), let b = medidos[accion] else { return 0 }
        return b
    }

    static func leer() -> Self? {
        let comando = """
        do shell script "for d in /System/Library/Caches/com.apple.coresymbolicationd/data /private/var/dirs_cleaner; do if test -e $d && test ! -L $d; then /usr/bin/du -skx $d 2>/dev/null; fi; done; exit 0" with prompt "LimpiadorMac quiere medir las cachés de símbolos y temporales pendientes. Esta consulta no borra nada." with administrator privileges without altering line endings
        """
        let r = Shell.ejecutar("/usr/bin/osascript", ["-e", comando], limite: 120)
        return r.estado == 0 ? Self(salida: r.salida) : nil
    }
}

/// Revisión posterior a la autorización. Solo utiliza rutas constantes del
/// proceso elevado y nombres locales de la cola, nunca la medición de la UI.
extension MedicionAdicional {
    static let umbralRegistros: Int64 = 500_000_000

    /// Una lectura incompleta no demuestra que se alcance el umbral. Solo
    /// inspeccionar los dos directorios fijos, sin atravesar enlaces ni montajes.
    static func bytesRegistros() -> Int64? {
        guard OptimizadorAppsRoot.permiteAdministrador else { return nil }
        var datos = stat()
        guard lstat("/System/Volumes/Data", &datos) == 0 else { return nil }
        var suma: Int64 = 0
        for carpeta in ["/private/var/db/diagnostics", "/private/var/db/uuidtext"] {
            var st = stat()
            if lstat(carpeta, &st) != 0 {
                if errno == ENOENT { continue }
                return nil
            }
            guard st.st_mode & S_IFMT == S_IFDIR, st.st_dev == datos.st_dev,
                  Rutas.real(URL(fileURLWithPath: carpeta)) == carpeta else { return nil }
            let r = Shell.ejecutar("/usr/bin/du", ["-skx", carpeta], limite: 60, prioridad: .utility)
            let columnas = r.salida.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
            guard r.estado == 0, columnas.count == 2, columnas[1] == carpeta,
                  let kb = Int64(columnas[0]), kb >= 0, kb <= (Int64.max - suma) / 1024 else { return nil }
            suma += kb * 1024
        }
        return suma
    }

    /// Se ejecuta dentro del ayudante, una vez concedida la autorización.
    /// La medición puede tardar. La vigencia de la petición se comprueba al final.
    static func revisarRegistros(medir: () -> Int64? = bytesRegistros, continuar: () -> Bool,
                                 ejecutar: () -> Bool) -> Revision {
        guard continuar() else { return .omitida("Revisión detenida antes de medir el historial.") }
        guard let bytes = medir(), bytes >= 0 else {
            return .fallo("No se pudo medir el historial completo. Se conservó.")
        }
        guard bytes >= umbralRegistros else {
            return .omitida("El historial ocupa \(Formato.bytes(bytes)), menos de 500 MB. Se conservó.")
        }
        guard continuar() else { return .omitida("Se conservó el historial al detenerse la revisión.") }
        return ejecutar() ? .completada(1) : .fallo("macOS no confirmó la operación sobre el historial.")
    }

    enum Revision {
        case omitida(String)
        case completada(Int)
        case fallo(String)
    }

    static func revisarComoRoot(_ accion: Accion, continuar: () -> Bool) -> Revision {
        guard geteuid() == 0, OptimizadorAppsRoot.permiteAdministrador,
              accion == .simbolosSistema || accion == .colaDeBorrado else {
            return .fallo("No se autorizó esta operación.")
        }
        let esCola = accion == .colaDeBorrado
        let destino = esCola ? cola : simbolos
        var actual = stat()
        if lstat(destino, &actual) != 0 {
            return errno == ENOENT ? .omitida("Sin archivos pendientes.") : .fallo("macOS no permitió la inspección.")
        }
        guard actual.st_uid == 0, Rutas.real(URL(fileURLWithPath: destino)) == destino,
              actual.st_mode & S_IFMT == S_IFDIR || (!esCola && actual.st_mode & S_IFMT == S_IFREG)
        else { return .omitida("Destino no verificable.") }

        let nombres: [String]
        if esCola {
            guard let entradas = try? FileManager.default.contentsOfDirectory(atPath: cola) else {
                return .fallo("No se pudo enumerar la cola.")
            }
            nombres = entradas
        } else {
            nombres = ["data"]
        }
        guard !nombres.isEmpty else { return .omitida("Sin archivos pendientes.") }
        let procesos = Procesos.capturar()
        guard procesos.fiable, procesos.abiertos.leidos else { return .fallo("No se pudo comprobar la actividad.") }
        if !esCola && procesos.appAbierta(["com.apple.dt.Xcode", "com.apple.dt.Instruments", "Xcode", "Instruments"]) != nil {
            return .omitida("Xcode o Instruments en uso.")
        }

        var retirados = 0
        var omitidos = 0
        for nombre in nombres {
            guard continuar() else { break }
            guard let ruta = BorradoVerificado.destinoCache(accion, nombre: nombre),
                  procesos.usando(ruta) == nil else { omitidos += 1; continue }
            var preparado: BorradoVerificado?
            do {
                let plan = try BorradoVerificado(cache: accion, nombre: nombre)
                preparado = plan
                guard continuar() else { break }
                try plan.ejecutar(copias: [:], cancelado: { plan.retirados % 128 == 0 && !continuar() }, sigueLibre: {
                    let abiertos = ArchivosAbiertos.ahora()
                    return abiertos.leidos && abiertos.hayAbierto(dentroDe: ruta) == nil && continuar()
                })
                retirados += plan.retirados
            } catch let error as BorradoVerificado.Fallo {
                let parciales = preparado?.retirados ?? 0
                if parciales > 0 {
                    return .fallo("Cambio parcial en \(ruta). Se retiraron \(parciales) entradas de esta ruta y \(retirados) anteriores. \(error.rawValue)")
                }
                switch error {
                case .cancelado: return .omitida("Revisión detenida. Se retiraron \(retirados) entradas antes de detenerse.")
                case .protegida, .enUso, .cambio: omitidos += 1
                default: return .fallo("\(ruta) · \(error.rawValue) Entradas anteriores retiradas: \(retirados).")
                }
            } catch {
                return .fallo("No se pudo completar la inspección.")
            }
        }
        if omitidos > 0 {
            return .omitida("\(retirados) entradas retiradas y \(omitidos) grupos conservados por actividad, antigüedad o protección.")
        }
        return retirados > 0 ? .completada(retirados) : .omitida("Revisión detenida.")
    }
}
