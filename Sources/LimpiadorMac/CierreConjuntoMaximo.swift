import Darwin
import Foundation

/// Máximo fuerza la salida de las instancias verificadas en una sola pasada.
/// Las cachés siguen bloqueadas hasta comprobar que terminaron todos sus procesos.
struct CierreConjuntoMaximo {
    let apps: [BloqueoDeApp]
    let permisos: [String: PermisoCierreSesion]
    let elementos: [Elemento]

    init(apps: [BloqueoDeApp], sesion: CierresDeSesion, elementos: [Elemento], niveles: Set<NivelMarcado>) {
        var vistos = Set<String>()
        self.apps = apps.filter { vistos.insert($0.id).inserted }
        var permitidas = [String: PermisoCierreSesion]()
        for permiso in sesion.activas { permitidas[permiso.bloqueo.id] = permiso }
        permisos = permitidas
        let ids = Set(apps.flatMap(\.elementos))
        self.elementos = elementos.filter { ids.contains($0.id) && niveles.contains($0.nivel)
            && !$0.desmarcadoAMano && $0.marcable && $0.riesgo == .seguro && $0.soloAvisosDeUso }
    }

    struct Cierres {
        var enviados: [String: Set<pid_t>] = [:]
        var ausentes = Set<String>()
        var pendientes: Set<pid_t> { Set(enviados.values.flatMap { $0 }) }
    }

    func forzar(_ actual: Procesos, solo id: String? = nil, cancelado: () -> Bool,
                identidad: (pid_t) -> PermisoCierreSesion.Identidad? = PermisoCierreSesion.Identidad.leer,
                cerrar: (PermisoCierreSesion) -> Set<pid_t>) -> Cierres {
        var r = Cierres()
        guard actual.fiable else { return r }
        for app in apps where id == nil || id == app.id {
            if cancelado() { break }
            guard let permiso = permisos[app.id], let url = app.url, permiso.bloqueo.url == url,
                  !CierreDeApps.nunca.contains(app.id), app.id != Bundle.main.bundleIdentifier?.lowercased(),
                  Set(app.elementos).isSubset(of: permiso.bloqueo.elementos) else { continue }
            let presentes = Set(actual.apps.filter(permiso.contiene).map(\.pid))
            if presentes.isEmpty {
                r.ausentes.insert(app.id)
                continue
            }
            guard permiso.vigente(app.id, procesos: actual, actuales: presentes, identidad: identidad),
                  !cancelado(), cerrar(permiso) == presentes else { continue }
            r.enviados[app.id] = presentes
        }
        return r
    }

    /// El plazo es solo para comprobar la salida después del cierre forzado.
    /// Si todos terminaron se continúa en la primera comprobación.
    static func esperar(_ pids: Set<pid_t>, segundos: TimeInterval = 5,
                        cancelado: () -> Bool = { false },
                        salio: (pid_t) -> Bool = { kill($0, 0) != 0 && errno == ESRCH },
                        ahora: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                        pausa: () -> Void = { Thread.sleep(forTimeInterval: 0.2) }) -> Set<pid_t> {
        let fin = ahora() + segundos
        var pendientes = pids
        repeat {
            pendientes = pendientes.filter { !salio($0) }
            if pendientes.isEmpty || cancelado() || ahora() >= fin { break }
            pausa()
        } while true
        return pids.subtracting(pendientes)
    }

    struct Balance {
        var cerradas = [BloqueoDeApp]()
        var pendientes = [BloqueoDeApp]()
        var excluidos = Set<UUID>()
        var registro = [String]()
    }

    func resultado(_ cierres: Cierres, salieron: Set<pid_t>) -> Balance {
        var r = Balance()
        for app in apps {
            let estado: String
            if cierres.ausentes.contains(app.id) {
                estado = "ya cerrada"
            } else if let pids = cierres.enviados[app.id], !pids.isEmpty, pids.isSubset(of: salieron) {
                r.cerradas.append(app)
                estado = "cierre forzado confirmado"
            } else {
                r.pendientes.append(app)
                r.excluidos.formUnion(app.elementos)
                estado = cierres.enviados[app.id] == nil ? "instancia modificada o cierre forzado fallido" : "salida sin confirmar"
            }
            let id = app.id.components(separatedBy: .controlCharacters).joined(separator: " ")
            r.registro.append("cierre máximo\t0\t\(id) · \(estado)")
        }
        return r
    }

    func preparar(cancelado: () -> Bool) -> [String: CacheTrasCierre] {
        var caches = [String: CacheTrasCierre]()
        for app in apps where !app.elementos.isEmpty {
            if cancelado() { break }
            let ids = Set(app.elementos)
            caches[app.id] = CacheTrasCierre.preparar(elementos.filter { ids.contains($0.id) },
                                                      bundleID: app.id, cancelado: cancelado)
        }
        return caches
    }

    func recuperar(_ balance: Balance, caches: [String: CacheTrasCierre], ahora: Date = Date(), cancelado: () -> Bool,
                   capturar: () -> Procesos = { Procesos.capturar() }) -> [Elemento] {
        let posibles = elementos.filter { !balance.excluidos.contains($0.id) }
        guard !posibles.isEmpty, !cancelado() else { return [] }
        let final = CierreDeApps.esperarQueSuelte(posibles, maximo: 5, capturar: capturar)
        guard final.fiable, !cancelado() else { return [] }
        // También si la cerró Gustavo durante la vista previa: al salir reescribe su índice igual.
        let ajustes = Array(caches.values)
        return posibles.compactMap { el in
            guard final.quienUsa(el) == nil else { return nil }
            var vigente = el
            for cache in ajustes {
                guard let ajustado = cache.ajustar(vigente, procesos: final, ahora: ahora, cancelado: cancelado) else { return nil }
                vigente = ajustado
            }
            return vigente
        }
    }
}
