import Foundation

/// La aplicación que lanzó una prueba puede estar varios procesos por encima de
/// Gradle o del emulador. Incluso un cierre suave puede interrumpir esa prueba.
struct TrabajoAndroid {
    var apps = Set<String>()
    var pids = Set<pid_t>()

    init(_ procesos: Procesos, raices: [String]? = nil) {
        let sesiones = raices ?? Rutas.tuyoEnTmp().filter(SesionAndroidTemporal.reservada)
        guard !sesiones.isEmpty else { return }
        for ruta in sesiones {
            pids.formUnion(procesos.abiertos.procesos(dentroDe: ruta))
            let prefijo = ruta.lowercased() + "/"
            let alias = prefijo.hasPrefix("/private/tmp/") ? String(prefijo.dropFirst(8)) : prefijo
            for (pid, linea) in zip(procesos.pidsDeLineas, procesos.lineas)
                where linea.contains(prefijo) || linea.contains(alias) {
                pids.insert(pid)
            }
            for prog in procesos.programas where prog.ruta.hasPrefix(ruta + "/") { pids.insert(prog.pid) }
        }
        var pendientes = Array(pids)
        while let pid = pendientes.popLast() {
            guard let padre = procesos.padres[pid], padre > 1, pids.insert(padre).inserted else { continue }
            pendientes.append(padre)
        }
        for app in procesos.apps where app.normal && pids.contains(app.pid) {
            apps.insert(app.bundleID.lowercased())
        }
    }
}

/// Usa la misma captura que el plan. Un servidor de agentes o un ayudante
/// gráfico puede vivir tanto como la app. Una sesión abierta o un comando
/// descendiente son indicios de trabajo que un ⌘Q podría interrumpir.
struct ProteccionAgentes {
    private let fiable: Bool
    private let protegidas: Set<String>
    let nombres: [String]

    private static let ejecutables: Set<String> = [
        "codex", "claude", "claude-code", "cursor-agent", "gemini", "opencode", "aider",
        "swift", "swiftc", "swift-frontend", "swift-build", "xcodebuild", "clang", "clang++",
        "cargo", "rustc", "rustup", "tsrs", "biome", "javac", "java", "gradle", "gradlew",
        "kotlinc", "aapt2", "emulator", "adb", "make", "cmake", "ninja", "git", "docker",
        "node", "deno", "bun", "npm", "npx", "pnpm", "yarn", "python", "python3",
        "ruby", "perl", "php", "go", "dotnet", "ffmpeg", "rsync", "curl", "wget", "unzip"
    ]

    private static func esPuente(_ nombre: String, ruta: String, linea: String) -> Bool {
        if nombre == "codex" {
            let args = linea.split(separator: " ")
            guard !args.contains("exec") else { return false }
            return args.contains("app-server") || args.contains("exec-server") || args.contains("mcp-server")
        }
        let ruta = ruta.lowercased()
        if nombre == "node" && ruta.contains("/codex/artifact-sessions/") {
            return linea.contains("/host-daemon.mjs")
        }
        guard ruta.contains("/contents/resources/") else { return false }
        if nombre == "node" && ruta.contains("/cua_node/bin/") { return linea.contains("/server.mjs") }
        return nombre == "node_repl" || nombre == "codex-code-mode-host"
    }

    init(_ p: Procesos, raicesAndroid: [String]? = nil) {
        fiable = p.fiable
        guard p.fiable else {
            protegidas = []
            nombres = []
            return
        }
        let apps = p.apps.filter { $0.normal && !$0.bundleID.isEmpty && $0.pid > 1 }
        var activas = TrabajoAndroid(p, raices: raicesAndroid).apps
        var pids = Set<pid_t>()
        for carpeta in [".codex/sessions", ".claude/projects", ".local/share/opencode/storage/session"] {
            pids.formUnion(p.abiertos.procesos(dentroDe: Rutas.enHome(carpeta).path))
        }
        var argumentos = [pid_t: String]()
        for (pid, linea) in zip(p.pidsDeLineas, p.lineas) where pid > 1 { argumentos[pid] = linea }
        let ventanas = Set(apps.map(\.pid))
        var puentes = Set<pid_t>()
        func registrar(_ pid: pid_t, ruta: String, linea: String) {
            let nombre = Rutas.nombre(ruta).lowercased()
            if Self.esPuente(nombre, ruta: ruta, linea: linea) {
                puentes.insert(pid)
            } else if Self.ejecutables.contains(nombre) || ArchivosAbiertos.terminales.contains(nombre)
                || nombre.hasPrefix("python3.") || nombre.hasPrefix("qemu-system-")
                || nombre.hasPrefix("cargo-") || nombre.hasPrefix("gradle-") {
                pids.insert(pid)
            }
        }
        for programa in p.programas {
            let linea = argumentos.removeValue(forKey: programa.pid) ?? ""
            guard !ventanas.contains(programa.pid) else { continue }
            registrar(programa.pid, ruta: programa.ruta, linea: linea)
        }
        // Una captura parcial puede incluir el proceso de ps sin su ruta en
        // libproc. No dejar desprotegido un comando por esa diferencia.
        for (pid, linea) in argumentos where !ventanas.contains(pid) {
            guard let primero = linea.split(separator: " ", maxSplits: 1).first else { continue }
            registrar(pid, ruta: String(primero), linea: linea)
        }
        // También hay ejecutables propios del proyecto lanzados directamente
        // por el servidor de tareas, sin una shell ni un intérprete de por medio.
        for (pid, padre) in p.padres where puentes.contains(padre) && !puentes.contains(pid) {
            pids.insert(pid)
        }

        // La tarea puede proceder de una terminal dentro de un editor, con
        // varios procesos intermedios. Los PID repetidos no forman un bucle.
        var pendientes = Array(pids)
        while let pid = pendientes.popLast() {
            guard let padre = p.padres[pid], padre > 1, pids.insert(padre).inserted else { continue }
            pendientes.append(padre)
        }
        // Si se perdió el padre, la ruta del agente dentro del paquete aún
        // identifica a la app. Nunca se buscan coincidencias parciales de nombre.
        let editores = Set(p.proyectosEnEditores.values).union(p.editoresSinLeer)
        for app in apps {
            let dentroDelPaquete = app.url.map { url in
                p.programas.contains { pids.contains($0.pid) && $0.ruta.hasPrefix(url.path + "/") }
            } ?? false
            if pids.contains(app.pid) || editores.contains(app.nombre) || dentroDelPaquete {
                activas.insert(app.bundleID.lowercased())
            }
        }
        protegidas = activas
        nombres = Set(apps.filter { activas.contains($0.bundleID.lowercased()) }.map(\.nombre)).sorted()
    }

    func impideCerrar(_ bundleID: String) -> Bool {
        !fiable || bundleID.isEmpty || protegidas.contains(bundleID.lowercased())
    }

    /// No cerrar otra instancia que se haya iniciado tras la captura revisada.
    func permiteCerrar(_ bundleID: String, captura: Procesos, actuales: Set<pid_t>) -> Bool {
        let id = bundleID.lowercased()
        guard captura.fiable, !impideCerrar(id), !CierreDeApps.nunca.contains(id),
              Bundle.main.bundleIdentifier?.lowercased() != id else { return false }
        let vistos = Set(captura.apps.filter { $0.normal && $0.bundleID.lowercased() == id }.map(\.pid))
        return !actuales.isEmpty && actuales.allSatisfy { $0 > 1 && $0 != getpid() } && vistos == actuales
    }
}

/// Solo cifras agregadas. El tamaño asignado puede incluir clones APFS. Nunca se
/// suma al plan ni se atribuye una variación del volumen a un proceso concreto.
struct HuellaMaximo: Sendable {
    static let clave = "maximo.tamanosPorGrupo.v1"
    private static let claveCierre = clave + ".alCerrar"
    private static let claveFecha = clave + ".fecha"
    private static let claveCodex = "maximo.privadoCodex.v1"
    private static let clavePrivados = "maximo.bloquesPrivados.v1"
    private static let grupoCodex = "Entornos de artefactos de Codex"
    private static let rutasRegenerables: [(String, String)] = [
        ("Brave", "Library/Caches/BraveSoftware"),
        ("Codex", "Library/Caches/Codex"),
        ("Ayuda de macOS", "Library/Caches/com.apple.helpd"),
        ("Índices locales de búsqueda", "Library/Metadata/CoreSpotlight"),
        ("Filtros de Brave", "Library/Application Support/BraveSoftware/Brave-Browser/Default/adblock_cache"),
        ("Gráficos de Brave", "Library/Application Support/BraveSoftware/Brave-Browser/GraphiteDawnCache"),
        ("Antigravity", "Library/Application Support/Antigravity/Cache")
    ]
    private static let apps: [(grupo: String, ruta: String, ids: Set<String>)] = [
        ("Brave", "Library/Caches/BraveSoftware", ["com.brave.browser"]),
        ("Componentes de Brave", "Library/Application Support/BraveSoftware/Brave-Browser/component_crx_cache",
         ["com.brave.browser"]),
        ("ChatGPT", "Library/Caches/Codex", ["com.openai.codex", "com.openai.chat"]),
        (grupoCodex, HuellaRuntimeCodex.ruta, ReaperturaMaximo.codex),
        ("Actualizaciones de Antigravity", "Library/Caches/com.google.antigravity", ["com.google.antigravity"])
    ]
    private static let caches = [
        "Electron de OpenBot": "Library/Caches/OpenBot/electron-dist",
        "Tectonic": "Library/Caches/TectonicProject.Tectonic",
        "Navegadores de Playwright": "Library/Caches/ms-playwright",
        "Entornos de Codex": ".cache/codex-runtimes",
        "Salidas de OpenCode": ".local/share/opencode/shell",
        "Compilación de OpenCode": "Library/Application Support/ai.opencode.desktop/compile-cache",
        "Fuentes de Cargo": ".cargo/registry/src",
        "Descargas de Cargo": ".cargo/registry/cache",
        "Python de Gemini": ".gemini/python-runtime",
        "SDK de Tecla": ".cache/tecla-sdk",
        "Bun": ".bun/install/cache",
        "Índices públicos de uv": ".cache/uv/simple-v24/pypi",
        "Descargas de Electron": "Library/Caches/electron",
        "Índices locales de búsqueda": "Library/Metadata/CoreSpotlight",
        "npm": ".npm",
        "Gradle": ".gradle/caches"
    ]
    let bytes: [String: Int64]
    var codex: HuellaRuntimeCodex? = nil
    var privados: [String: Int64] = [:]

    /// Cero si no existe. Una ruta redirigida o inaccesible no sirve de base.
    private static func medirDirectorio(_ url: URL) -> Int64? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return errno == ENOENT ? 0 : nil }
        guard st.st_mode & S_IFMT == S_IFDIR, Rutas.real(url) == url.path,
              access(url.path, R_OK | X_OK) == 0 else { return nil }
        return Tamanos.recorriendo(url.path)
    }

    /// Durante el cierre solo se recorren cachés de las apps que se cerraron.
    static func medirApps(_ ids: Set<String>? = nil, en casa: URL = Rutas.home) -> Self {
        var valores = [String: Int64]()
        for app in apps where ids?.isDisjoint(with: app.ids) != true {
            valores[app.grupo] = medirDirectorio(casa.appendingPathComponent(app.ruta))
        }
        let medirCodex = ids?.isDisjoint(with: ReaperturaMaximo.codex) != true
        return Self(bytes: valores, codex: medirCodex ? HuellaRuntimeCodex.medir(en: casa) : nil)
    }

    static func medir(incluirPrivados: Bool = false) -> Self {
        var valores = caches.compactMapValues { medirDirectorio(Rutas.enHome($0)) }
        if let cache = Rutas.temporalesDelSistema.first(where: { $0.hasSuffix("/C") }) {
            let raices = ["clang", "org.llvm.clang", "org.llvm.clang." + NSUserName()]
            let tamanos = raices.flatMap { directorio in
                ["ModuleCache", "ModuleCache.noindex"].compactMap {
                    medirDirectorio(URL(fileURLWithPath: cache + "/" + directorio + "/" + $0))
                }
            }
            if tamanos.count == raices.count * 2 {
                valores["Módulos de Clang y Swift"] = tamanos.reduce(0, +)
            }
        }
        let temporales = Rutas.tuyoEnTmp()
        valores["Pruebas de Android"] = temporales
            .filter(SesionAndroidTemporal.esRaiz)
            .reduce(Int64(0)) { $0 + Tamanos.recorriendo($1) }
        valores["Pruebas de SIGA"] = temporales.filter(OptimizacionSIGA.reservada)
            .reduce(Int64(0)) { $0 + Tamanos.recorriendo($1) }
        valores.merge(medirOpenBot(en: Rutas.enHome("Downloads"))) { _, nuevo in nuevo }
        // Al final para permitir que las apps recién abiertas regeneren sus cachés.
        let apps = medirApps()
        valores.merge(apps.bytes) { _, nuevo in nuevo }
        var medida = Self(bytes: valores, codex: apps.codex)
        if incluirPrivados {
            let paquetes = [("Bun", ".bun/install/cache"), ("Cargo", ".cargo/registry/cache"),
                            ("Electron", "Library/Caches/electron"), ("uv", ".cache/uv/simple-v24/pypi")]
            for (nombre, relativa) in Self.rutasRegenerables + paquetes {
                let u = Rutas.enHome(relativa)
                medida.privados[nombre] = medirPrivados(u)
            }
            if let nodo = CacheNodeMaximo.raiz {
                medida.privados["Node.js"] = medirPrivados(nodo)
            }
            if let cache = Rutas.temporalesDelSistema.first(where: { $0.hasSuffix("/C") }) {
                let raices = ["clang", "org.llvm.clang", "org.llvm.clang." + NSUserName()]
                let totales = raices.flatMap { raiz in
                    ["ModuleCache", "ModuleCache.noindex"].compactMap {
                        medirPrivados(URL(fileURLWithPath: cache + "/" + raiz + "/" + $0))
                    }
                }
                if totales.count == raices.count * 2 {
                    medida.privados["Clang y Swift"] = totales.reduce(0, +)
                }
            }
        }
        return medida
    }

    private static func medirPrivados(_ u: URL) -> Int64? {
        var s = stat()
        guard lstat(u.path, &s) == 0 else {
            return errno == ENOENT && Rutas.real(u) == u.path ? 0 : nil
        }
        guard CachesMaximo200.directorio(u) else { return nil }
        return Privado.medirCarpeta(u.path, maximo: 350_000)?.privados
    }

    /// Lectura final de carpetas concretas. Solo macOS decide qué puede
    /// purgar. Nunca se generan Elemento ni se suman al saldo del disco.
    static func gestionadas(_ seleccion: SeleccionDirecta, casa: URL = Rutas.home) -> String? {
        var carpetas: [(String, String)] = []
        if seleccion.sistema {
            carpetas += [("Recursos de mapas", "Library/Caches/GeoServices/Resources"),
                         ("Inteligencia visual", "Library/Caches/com.apple.VisualIntelligenceCore")]
        }
        if seleccion.contenedores {
            carpetas += [("Temporales de ubicación", "Library/Containers/com.apple.geod/Data/tmp"),
                         ("Temporales de análisis multimedia", "Library/Containers/com.apple.mediaanalysisd/Data/tmp")]
        }
        let cifras: [String] = carpetas.compactMap { nombre, ruta in
            let dir = casa.appendingPathComponent(ruta)
            guard CachesMaximo200.directorio(dir),
                  let bytes = Privado.medirCarpeta(dir.path, maximo: 12_000)?.privados, bytes > 0 else { return nil }
            return "\(nombre) · \(Formato.bytes(bytes))"
        }
        guard !cifras.isEmpty else { return nil }
        return "Bloques privados que siguen bajo control de macOS. Se excluyen del ahorro.\n"
            + cifras.joined(separator: "\n")
    }

    /// La salida de Cargo se regenera al compilar y está fuera de .openbot-build.
    /// Solo se guardan sumas por tipo de salida, sin nombres de proyectos ni rutas.
    static func medirOpenBot(en descargas: URL) -> [String: Int64] {
        let proyectos = Rutas.hijos(descargas).filter {
            $0.lastPathComponent.lowercased().hasPrefix("openbot") && Rutas.esCarpeta($0) && Rutas.real($0) == $0.path
        }
        let grupos = [
            "Dependencias de OpenBot": "node_modules",
            "Compilación y cachés de OpenBot": ".openbot-build",
            "Cargo de OpenBot": "native/target"
        ]
        return grupos.mapValues { ruta in
            proyectos.reduce(Int64(0)) { total, proyecto in
                let salida = proyecto.appendingPathComponent(ruta)
                guard Rutas.esCarpeta(salida), Rutas.real(salida) == salida.path else { return total }
                return total + Tamanos.recorriendo(salida.path)
            }
        }
    }

    func guardar(alCerrar cierre: Self? = nil, seguimientoCodex: SeguimientoCodex? = nil,
                 en preferencias: UserDefaults = .standard) {
        preferencias.set(bytes, forKey: Self.clave)
        preferencias.set(privados, forKey: Self.clavePrivados)
        preferencias.set(cierre?.bytes ?? [:], forKey: Self.claveCierre)
        preferencias.set(Date(), forKey: Self.claveFecha)
        if let seguimientoCodex, seguimientoCodex.final == codex,
           let datos = try? JSONEncoder().encode(seguimientoCodex) {
            preferencias.set(datos, forKey: Self.claveCodex)
        } else {
            preferencias.removeObject(forKey: Self.claveCodex)
        }
    }

    /// Compara siempre magnitudes homogéneas. El tamaño asignado de una
    /// dependencia puede contener exactamente los mismos bloques que Bun.
    func cambiosDirectos(desde inicial: Self, en preferencias: UserDefaults = .standard) -> [String] {
        let previos = preferencias.dictionary(forKey: Self.clavePrivados) as? [String: NSNumber] ?? [:]
        let regeneradas = inicial.regeneradas(en: preferencias)
        let cambios = inicial.privados.compactMap { nombre, bytes -> String? in
            guard let fin = privados[nombre], bytes >= 0, fin >= 0 else { return nil }
            let antes = previos[nombre]?.int64Value
            let anotarAnterior = antes.map { $0 >= 0 && abs(bytes - $0) >= 1_000_000 } ?? false
            guard abs(fin - bytes) >= 1_000_000 || anotarAnterior else { return nil }
            let anterior = anotarAnterior ? "Último cierre \(Formato.bytes(antes ?? 0)) · " : ""
            return "\(nombre) · \(anterior)Inicio \(Formato.bytes(bytes)) → fin \(Formato.bytes(fin))"
        }.sorted()
        let aumentos = inicial.crecimiento(en: preferencias)
        var notas = cambios.isEmpty ? [] : ["Bloques privados de cachés APFS. " + cambios.joined(separator: "\n")]
        if !regeneradas.isEmpty {
            notas.insert("Cachés que crecieron desde el cierre anterior hasta el inicio de esta pasada. "
                         + "Se muestran los bloques privados.\n" + regeneradas.joined(separator: "\n"), at: 0)
        }
        if let asignado = inicial.bytes["Bun"], let privado = inicial.privados["Bun"],
           privado >= 0, asignado > privado, asignado - privado >= 50_000_000 {
            notas.append("Bun · ~/.bun/install/cache · \(Formato.bytes(asignado)) asignados y "
                + "\(Formato.bytes(privado)) privados al inicio. Parte del espacio puede compartirse con node_modules. "
                + "Las dependencias de proyectos se conservan.")
        }
        if !aumentos.isEmpty {
            notas.append("Crecimiento desde la pasada anterior en tamaño asignado, con posibles bloques compartidos. "
                         + aumentos.joined(separator: " · "))
        }
        return notas
    }

    /// Solo comparar cachés de disco. Los perfiles, las sesiones y las
    /// descargas de paquetes no deben atribuirse a la reapertura de una app.
    func regeneradas(en preferencias: UserDefaults = .standard) -> [String] {
        guard let anterior = preferencias.dictionary(forKey: Self.clavePrivados) as? [String: NSNumber] else { return [] }
        let rutas = Self.rutasRegenerables.map { ($0.0, "~/" + $0.1) } +
            [("Node.js", "T/node-compile-cache"), ("Clang y Swift", "C/clang y org.llvm.clang · ModuleCache")]
        return rutas.compactMap { app, ruta -> (Int64, String)? in
            guard let antes = anterior[app]?.int64Value, antes >= 0, let ahora = privados[app],
                  ahora >= antes, ahora - antes >= 1_000_000 else { return nil }
            return (ahora - antes, "\(app) (+\(Formato.bytes(ahora - antes))) · \(ruta)")
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }.map(\.1)
    }

    func notaCodex(en preferencias: UserDefaults = .standard) -> String? {
        guard let codex, let datos = preferencias.data(forKey: Self.claveCodex),
              let seguimiento = try? JSONDecoder().decode(SeguimientoCodex.self, from: datos) else { return nil }
        return seguimiento.nota(ahora: codex)
    }

    /// Cambios de tamaño asignado, independientes de la variación neta de APFS.
    func alReabrir(desde previa: Self, cierre: Self) -> [String] {
        previa.bytes.keys.sorted().compactMap { grupo in
            guard grupo != Self.grupoCodex, let inicial = cierre.bytes[grupo], let antes = previa.bytes[grupo],
                  let despues = bytes[grupo], inicial >= 0, antes >= 0, despues >= 0,
                  despues - antes >= 1_000_000 || inicial - antes >= 1_000_000 else { return nil }
            let cambio = despues - inicial
            let saldo = cambio == 0 ? "igual que al cerrar"
                : "\(Formato.bytes(abs(cambio))) \(cambio < 0 ? "menos" : "más") que al cerrar"
            return "\(grupo) · \(Formato.bytes(antes)) antes de reabrir → \(Formato.bytes(despues)) después, \(saldo)."
        }
    }

    func crecimiento(en preferencias: UserDefaults = .standard) -> [String] {
        guard let anterior = preferencias.dictionary(forKey: Self.clave) as? [String: NSNumber] else { return [] }
        let cierre = preferencias.dictionary(forKey: Self.claveCierre) as? [String: NSNumber]
        return bytes.compactMap { (nombre, actual) -> (String, Int64)? in
            guard nombre != Self.grupoCodex, let antes = anterior[nombre]?.int64Value, antes >= 0, actual >= antes,
                  actual - antes >= 50_000_000 else { return nil }
            return (nombre, actual - antes)
        }
        .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        .prefix(3)
        .map { nombre, aumento in
            let texto = "\(nombre) +\(Formato.bytes(aumento))"
            guard let inicial = cierre?[nombre]?.int64Value, let actual = bytes[nombre],
                  inicial > actual else { return texto }
            return texto + " (aún \(Formato.bytes(inicial - actual)) menos que al cerrar)"
        }
    }
}

extension ModoSpotlightMaximo {
    /// Sugerir U4 solo si la medición de Spotlight supera a U3 en al menos 1 GB.
    static func sugerido(_ datos: DatosDelSistema.DesglosePurgable?) -> Self {
        guard let datos, datos.spotlightUrgencia3 >= 0,
              datos.spotlightUrgencia4 > datos.spotlightUrgencia3,
              datos.spotlightUrgencia4 - datos.spotlightUrgencia3 >= 1_000_000_000 else {
            return .conservadorU3
        }
        return .completoU4
    }
}
