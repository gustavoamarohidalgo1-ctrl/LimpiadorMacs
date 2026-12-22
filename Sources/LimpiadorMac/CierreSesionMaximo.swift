import Darwin
import Foundation

/// La autorización de cierre pertenece a una sola ejecución.
/// La autorización identifica las instancias mostradas, no futuras aperturas de la app.
struct PermisoCierreSesion: Hashable, Sendable {
    let bloqueo: BloqueoDeApp
    private let instancias: [pid_t: Identidad]
    private(set) var accesoria = false
    var pids: Set<pid_t> { Set(instancias.keys) }

    func estabaAbierta(en iniciales: [pid_t: Identidad]) -> Bool {
        !instancias.isEmpty && instancias.allSatisfy { iniciales[$0.key] == $0.value }
    }

    func coincide(_ pid: pid_t, identidad: Identidad) -> Bool {
        instancias[pid] == identidad
    }

    /// Incluir una app de la barra de menús solo si retiene material del lote.
    /// Excluir agentes internos, extensiones, servicios del sistema y paquetes anidados.
    private static func deMenu(_ a: Procesos.AppAbierta) -> Bool {
        guard a.accesoria, !a.normal, !a.bundleID.lowercased().hasPrefix("com.apple."),
              let u = a.url?.standardizedFileURL, !u.path.contains(".app/Contents/") else { return false }
        return ["/Applications", Rutas.enHome("Applications").path].contains(u.deletingLastPathComponent().path)
    }

    func contiene(_ app: Procesos.AppAbierta) -> Bool {
        app.bundleID.lowercased() == bloqueo.id && (accesoria ? Self.deMenu(app) : app.normal)
    }

    struct Identidad: Hashable, Sendable {
        let propietario: uid_t
        let segundos: UInt64
        let microsegundos: UInt64
        let ejecutable: String

        static func leer(_ pid: pid_t) -> Self? {
            var info = proc_bsdinfo()
            let tam = Int32(MemoryLayout<proc_bsdinfo>.size)
            var ruta = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard pid > 1, pid != getpid(),
                  proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, tam) == tam,
                  info.pbi_pid == UInt32(pid), info.pbi_uid == info.pbi_ruid,
                  proc_pidpath(pid, &ruta, UInt32(ruta.count)) > 0 else { return nil }
            return Self(propietario: info.pbi_uid, segundos: info.pbi_start_tvsec,
                        microsegundos: info.pbi_start_tvusec, ejecutable: String(cString: ruta))
        }
    }

    /// Máximo incluye cada aplicación verificada de la sesión, incluso
    /// cuando no tiene caché propia. Dos apps pueden retener el mismo elemento.
    /// El Guardián y el cierre individual siguen usando sus criterios habituales.
    static func aplicaciones(_ elementos: [Elemento], _ p: Procesos, raicesAndroid: [String]? = nil,
                             identidad: (pid_t) -> Identidad? = Identidad.leer) -> [Self] {
        guard p.fiable else { return [] }
        let raices = raicesAndroid ?? Rutas.tuyoEnTmp().filter(SesionAndroidTemporal.reservada)
        let android = TrabajoAndroid(p, raices: raices)
        let conActividad = ProteccionAgentes(p, raicesAndroid: raices)
        var candidatos = [String: Self]()
        var visibles = p
        for i in visibles.apps.indices where deMenu(visibles.apps[i]) { visibles.apps[i].normal = true }
        for app in p.apps where app.normal || deMenu(app) {
            let id = app.bundleID.lowercased()
            guard candidatos[id] == nil else { continue }
            let aviso = CierreDeApps.avisoAlCerrar(id, nombre: app.nombre, p)
                ?? (conActividad.impideCerrar(id) ? "Hay tareas en curso que pueden interrumpirse." : nil)
            let b = BloqueoDeApp(bundleID: id, nombre: app.nombre, url: app.url, elementos: [], aviso: aviso)
            guard let instancias = capturar(b, visibles, android, identidad) else { continue }
            candidatos[id] = Self(bloqueo: b, instancias: instancias, accesoria: !app.normal)
        }
        guard !candidatos.isEmpty else { return [] }
        var porID = [String: [UUID]]()
        let disponibles = Set(candidatos.keys)
        for el in elementos where el.riesgo == .seguro && el.marcable && !el.desmarcadoAMano
            && !el.usadoPorServicio && el.soloAvisosDeUso && (!el.esperaQuieto || el.categoria == .cachesApps)
            && (el.accion == .borrar || el.accion.comprime || el.accion.une) {
            guard let ids = CierreDeApps.appsQueLoBloquean(el, visibles), ids.isSubset(of: disponibles) else { continue }
            for id in ids { porID[id, default: []].append(el.id) }
        }
        return candidatos.keys.sorted().compactMap { id in
            guard let anterior = candidatos[id], !anterior.accesoria || porID[id] != nil else { return nil }
            let b = anterior.bloqueo
            let nuevo = BloqueoDeApp(bundleID: id, nombre: b.nombre, url: b.url,
                                      elementos: porID[id] ?? [], aviso: b.aviso)
            return Self(bloqueo: nuevo, instancias: anterior.instancias, accesoria: anterior.accesoria)
        }
    }

    /// Se aplica la misma excepción de antigüedad que en CierreDeApps.estadoCierres.
    /// Ser candidato no autoriza ningún cierre ni modifica los bloqueos automáticos.
    static func candidatos(_ elementos: [Elemento], _ procesos: Procesos,
                           raicesAndroid: [String]? = nil,
                           identidad: (pid_t) -> Identidad? = Identidad.leer) -> [Self] {
        guard procesos.fiable else { return [] }
        let aptos = elementos.filter {
            !$0.usadoPorServicio && (!$0.esperaQuieto || ($0.categoria == .cachesApps && $0.riesgo == .seguro))
        }
        let bloqueos = CierreDeApps.bloqueos(aptos, procesos)
        guard !bloqueos.isEmpty else { return [] }
        let raices = raicesAndroid ?? Rutas.tuyoEnTmp().filter(SesionAndroidTemporal.reservada)
        let proteccion = ProteccionAgentes(procesos, raicesAndroid: raices)
        let android = TrabajoAndroid(procesos, raices: raices)
        return bloqueos.compactMap { bloqueo in
            guard proteccion.impideCerrar(bloqueo.bundleID),
                  let instancias = capturar(bloqueo, procesos, android, identidad) else { return nil }
            return Self(bloqueo: bloqueo, instancias: instancias)
        }
    }

    /// La tarea puede haber terminado. La app debe seguir siendo exactamente la
    /// que se mostró, tanto en la captura nueva como en NSWorkspace y en el kernel.
    func vigente(_ id: String, procesos: Procesos, actuales: Set<pid_t>,
                 raicesAndroid: [String]? = nil,
                 identidad: (pid_t) -> Identidad? = Identidad.leer) -> Bool {
        guard procesos.fiable, id.lowercased() == bloqueo.bundleID,
              actuales == Set(instancias.keys) else { return false }
        let android = TrabajoAndroid(procesos, raices: raicesAndroid)
        var visibles = procesos
        if accesoria {
            for i in visibles.apps.indices where contiene(visibles.apps[i]) { visibles.apps[i].normal = true }
        }
        return Self.capturar(bloqueo, visibles, android, identidad) == instancias
    }

    private static func capturar(_ bloqueo: BloqueoDeApp, _ procesos: Procesos, _ android: TrabajoAndroid,
                                 _ identidad: (pid_t) -> Identidad?) -> [pid_t: Identidad]? {
        let id = bloqueo.bundleID.lowercased()
        guard !id.isEmpty, !CierreDeApps.nunca.contains(id), id != Bundle.main.bundleIdentifier?.lowercased(),
              !android.apps.contains(id),
              !(id.hasPrefix("com.google.android.studio") && (procesos.gradleCompilando
                || !procesos.avds.isEmpty || ProteccionAgentes(procesos, raicesAndroid: []).impideCerrar(id))),
              let app = bloqueo.url?.standardizedFileURL, app.isFileURL, app.pathExtension.lowercased() == "app",
              !app.path.hasPrefix("/System/") || app.path.hasPrefix("/System/Applications/"),
              !id.hasPrefix("com.apple.") || app.path.hasPrefix("/Applications/") || app.path.hasPrefix("/System/Applications/"),
              !app.path.contains(".app/Contents/"),
              app.path != Bundle.main.bundleURL.standardizedFileURL.path,
              procesos.actualizadorEnMarcha(id: id, ruta: app.path) == nil else { return nil }
        var resultado = [pid_t: Identidad]()
        for ventana in procesos.apps where ventana.normal && ventana.bundleID.lowercased() == id {
            let pid = ventana.pid
            guard pid > 1, pid != getpid(), resultado[pid] == nil,
                  ventana.url?.standardizedFileURL.path == app.path,
                  !procesos.editoresSinLeer.contains(ventana.nombre),
                  let info = identidad(pid), info.propietario != 0, info.propietario == getuid(), info.segundos > 0,
                  info.ejecutable.hasPrefix(app.path + "/Contents/MacOS/")
                    || mismoEjecutableEnClon(info.ejecutable, app: app, id: id) else { return nil }
            resultado[pid] = info
        }
        return resultado.isEmpty ? nil : resultado
    }

    /// Brave y otros navegadores arrancan desde un enlace físico en X. Se
    /// admite únicamente el mismo ejecutable de la app que identifica macOS.
    static func mismoEjecutableEnClon(_ ruta: String, app: URL, id: String) -> Bool {
        guard let x = Rutas.clonDeFirma(paraBundleID: id),
              ruta.hasPrefix(x + "/"), Rutas.real(URL(fileURLWithPath: ruta)) == ruta,
              let datos = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: datos, format: nil) as? [String: Any],
              (info["CFBundleIdentifier"] as? String)?.lowercased() == id,
              let nombre = info["CFBundleExecutable"] as? String,
              !nombre.isEmpty, nombre == Rutas.nombre(ruta) else { return false }
        let partes = ruta.dropFirst(x.count + 1).split(separator: "/")
        guard partes.count == 5, partes[1] == Substring(app.lastPathComponent + ".bundle"),
              partes[2] == "Contents", partes[3] == "MacOS",
              String(partes[0]).range(of: #"^code_sign_clone\.[a-zA-Z0-9]{6}\z"#, options: .regularExpression) != nil
        else { return false }
        var original = stat(), clon = stat()
        return lstat(app.appendingPathComponent("Contents/MacOS/" + nombre).path, &original) == 0
            && lstat(ruta, &clon) == 0 && original.st_mode & S_IFMT == S_IFREG && original.st_mode & 0o111 != 0
            && original.st_dev == clon.st_dev && original.st_ino == clon.st_ino && original.st_nlink > 1
    }
}
