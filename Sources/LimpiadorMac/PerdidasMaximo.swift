import Darwin
import Foundation

/// Lo que no vuelve solo: las versiones ya sustituidas de un programa, las imágenes que generó
/// Codex y la máquina virtual de Colima. Es la última etapa del botón directo. Solo se llega si
/// todo lo demás no bastó, la casilla sigue marcada y nadie canceló una autorización. Se mide
/// entre una y otra.
enum PerdidasMaximo {
    struct Perdida: Identifiable, Hashable, Sendable {
        enum Clase: Hashable, Sendable {
            case imagenes
            case colima(Colima)
        }
        let id: UUID
        let clase: Clase
        let nombre: String
        /// Qué deja de existir y qué se conserva.
        let aviso: String
        /// Lo mismo en pocas palabras, para la advertencia que encabeza la lista.
        let resumen: String
        let rutas: [String]
        let tamano: Int64
        let creada: Date

        /// Una máquina parada puede guardar cualquier cosa. Sin poder enseñarla no se ofrece.
        var seSabeQueGuarda: Bool {
            if case .colima(let maquina) = clase { return maquina.contenido != nil }
            return true
        }
    }

    struct Colima: Hashable, Sendable {
        let programa: String
        let perfil: String
        /// Contenedores y volúmenes que se enseñaron. nil si no se pudieron consultar.
        let contenido: [String]?
    }

    typealias Comando = (_ programa: String, _ argumentos: [String], _ limite: TimeInterval) -> (estado: Int32, salida: String, agotado: Bool)

    /// Colima busca `limactl` y `docker` en el PATH, que una app abierta desde el Finder no tiene.
    static let comandoReal: Comando = { programa, argumentos, limite in
        // Con una carpeta personal de pruebas nunca se llama al Colima de verdad.
        guard !Rutas.casaDePrueba else { return (127, "", false) }
        let carpetas = Rutas.homebrew.map { $0 + "/bin" } + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return Shell.comando(programa, argumentos, entorno: ["PATH": carpetas.joined(separator: ":")], limite: limite)
    }

    private static func propia(_ ruta: String, _ tipo: mode_t = S_IFDIR) -> stat? {
        var s = stat()
        guard lstat(ruta, &s) == 0, s.st_mode & S_IFMT == tipo, s.st_uid == getuid(),
              Rutas.real(URL(fileURLWithPath: ruta)) == ruta else { return nil }
        return s
    }

    /// Lo que se enseña en la vista previa, con las máquinas que no se pudieron mirar. No cambia ni abre nada.
    static func previstas(inventario: [Elemento], ahora: Date = Date(), comando: Comando = comandoReal) -> [Perdida] {
        let vetos = ReservasMaximo(raices: inventario.flatMap(\.rutasVetadas))
        return [imagenes(vetos: vetos, ahora: ahora)].compactMap { $0 } + maquinas(vetos: vetos, ahora: ahora, comando: comando)
    }

    // MARK: - Imágenes de Codex

    static var carpetaImagenes: String { Rutas.enHome(".codex/generated_images").path }
    private static let formatos: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "txt"]

    /// Una carpeta por conversación, plana y solo con imágenes y sus descripciones. Se deja
    /// fuera la que tenga cualquier otra cosa o cambios de las últimas dos horas.
    private static func conversacion(_ url: URL, hasta: Date) -> (archivos: Int, bytes: Int64)? {
        guard UUID(uuidString: url.lastPathComponent) != nil, let carpeta = propia(url.path),
              let nombres = try? FileManager.default.contentsOfDirectory(atPath: url.path), !nombres.isEmpty else { return nil }
        let limite = Int(hasta.timeIntervalSince1970)
        guard carpeta.st_ctimespec.tv_sec <= limite else { return nil }
        var bytes: Int64 = 0
        for nombre in nombres {
            guard formatos.contains((nombre as NSString).pathExtension.lowercased()), !nombre.hasPrefix("."),
                  let s = propia(url.path + "/" + nombre, S_IFREG), s.st_nlink == 1,
                  s.st_flags & UInt32(SF_DATALESS) == 0,
                  max(s.st_mtimespec.tv_sec, s.st_ctimespec.tv_sec) <= limite else { return nil }
            bytes += Int64(s.st_blocks) * 512
        }
        return (nombres.count, bytes)
    }

    private static func imagenes(vetos: ReservasMaximo, ahora: Date) -> Perdida? {
        guard propia(carpetaImagenes) != nil else { return nil }
        let hasta = ahora.addingTimeInterval(-Escaner.esperaProyecto)
        var rutas = [String](), archivos = 0, bytes: Int64 = 0
        for u in Rutas.hijos(URL(fileURLWithPath: carpetaImagenes)).sorted(by: { $0.path < $1.path }) where !vetos.afecta(u.path) {
            guard let c = conversacion(u, hasta: hasta) else { continue }
            rutas.append(u.path)
            archivos += c.archivos
            bytes += c.bytes
        }
        guard bytes >= 1_000_000 else { return nil }
        let cuantas = archivos == 1 ? "1 archivo" : "\(Formato.numero(archivos)) archivos"
        let chats = rutas.count == 1 ? "una conversación" : "\(Formato.numero(rutas.count)) conversaciones"
        return Perdida(id: UUID(), clase: .imagenes, nombre: "Imágenes generadas por Codex",
            aviso: "\(cuantas) de \(chats). Codex no las puede volver a crear iguales y esos chats pueden dejar de mostrarlas. Los chats se conservan.",
            resumen: "las imágenes generadas por Codex (\(cuantas))", rutas: rutas, tamano: bytes, creada: ahora)
    }

    // MARK: - Colima

    private static var base: String { Rutas.enHome(".colima").path }

    private static func programa(_ nombre: String) -> String? {
        Rutas.homebrew.map { $0 + "/bin/" + nombre }.first { access($0, X_OK) == 0 }
    }

    /// `limite` es lo que se espera a Docker en cada consulta.
    private static func maquinas(vetos: ReservasMaximo, ahora: Date, limite: TimeInterval = 8, comando: Comando) -> [Perdida] {
        // Con otra ubicación no se puede saber qué carpetas son las suyas.
        guard ProcessInfo.processInfo.environment["COLIMA_HOME"] == nil, propia(base) != nil,
              let colima = programa("colima") else { return [] }
        let r = comando(colima, ["list", "--json"], 15)
        var maquinas = [(perfil: String, estado: String?, motores: [String])]()
        for linea in r.estado == 0 && !r.agotado ? r.salida.split(separator: "\n") : [] {
            guard let json = try? JSONSerialization.jsonObject(with: Data(linea.utf8)) as? [String: Any],
                  let perfil = json["name"] as? String, esPerfil(perfil) else { continue }
            // Con Kubernetes activado figura como «docker+k3s».
            maquinas.append((perfil, json["status"] as? String, (json["runtime"] as? String ?? "").split(separator: "+").map(String.init)))
        }
        // Las que están en el disco y Colima no menciona, por ejemplo porque no respondió.
        for carpeta in Rutas.hijos(URL(fileURLWithPath: base + "/_lima")).map(\.lastPathComponent).sorted() {
            let perfil = carpeta == "colima" ? "default" : carpeta.hasPrefix("colima-") ? String(carpeta.dropFirst(7)) : ""
            if esPerfil(perfil), !maquinas.contains(where: { $0.perfil == perfil }) { maquinas.append((perfil, nil, [])) }
        }
        return maquinas.compactMap { perfil, estado, motores -> Perdida? in
            let instancia = perfil == "default" ? "colima" : "colima-" + perfil
            let rutas = ["/_lima/" + instancia, "/_lima/_disks/" + instancia].map { base + $0 }.filter { propia($0) != nil }
            guard rutas.first == base + "/_lima/" + instancia, !rutas.contains(where: vetos.afecta) else { return nil }
            let dentro = estado == "Running" && motores.first == "docker"
                ? contenido(perfil, kubernetes: motores.contains("k3s"), limite: limite, comando: comando) : nil
            let nombre = perfil == "default" ? "Máquina virtual de Docker (Colima)" : "Máquina virtual de Docker (Colima · \(perfil))"
            let motivo = estado == "Stopped"
                ? "Está parada y no se puede ver qué guarda, así que se conserva. Para incluirla, ábrela con «colima start\(perfil == "default" ? "" : " " + perfil)» y vuelve a pulsar el botón."
                : estado == nil ? "Colima no respondió y no se puede ver qué guarda, así que se conserva."
                : "No pude ver qué guarda, así que se conserva."
            return Perdida(id: UUID(), clase: .colima(Colima(programa: colima, perfil: perfil, contenido: dentro?.nombres)),
                nombre: nombre,
                aviso: dentro.map { $0.aviso + " Las carpetas de tus proyectos en este Mac no se tocan." } ?? motivo,
                resumen: "la máquina virtual de Docker" + (dentro?.resumen ?? ""),
                rutas: rutas, tamano: rutas.reduce(0) { $0 + Tamanos.recorriendo($1) }, creada: ahora)
        }
    }

    private static func esPerfil(_ nombre: String) -> Bool {
        nombre.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,40}\z"#, options: .regularExpression) != nil
    }

    private static let basesDeDatos = ["postgres", "postgis", "pgvector", "timescale", "mysql", "mariadb", "percona", "mssql", "sql-edge",
                                       "mongo", "couchdb", "redis", "valkey", "cassandra", "cockroach", "clickhouse", "influx",
                                       "neo4j", "qdrant", "elasticsearch", "opensearch", "minio"]

    private static func contenido(_ perfil: String, kubernetes: Bool, limite: TimeInterval,
                                  comando: Comando) -> (nombres: [String], aviso: String, resumen: String)? {
        guard let docker = programa("docker") else { return nil }
        let destino = ["-H", "unix://" + base + "/" + perfil + "/docker.sock"]
        let c = comando(docker, destino + ["ps", "-a", "--format", #"{{.Names}}\#t{{.Image}}\#t{{.Label "com.docker.compose.project"}}"#], limite)
        let v = comando(docker, destino + ["volume", "ls", "--format", #"{{.Name}}\#t{{.Label "com.docker.compose.project"}}"#], limite)
        guard c.estado == 0, v.estado == 0, !c.agotado, !v.agotado else { return nil }
        let contenedores = c.salida.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            // Kubernetes cambia el nombre de los suyos cada vez que los reinicia.
            .filter { $0.count == 3 && !$0[0].isEmpty && !(kubernetes && $0[0].hasPrefix("k8s_")) }
        // Un aviso de Docker llega mezclado con la lista. El nombre de un volumen nunca lleva espacios.
        let deProyecto = v.salida.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            .filter { !$0[0].isEmpty && !$0[0].contains(" ") }
        let volumenes = deProyecto.map { $0[0] }
        // Docker da un nombre de 64 cifras a los volúmenes que nadie nombró.
        let conNombre = volumenes.filter { $0.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) == nil }
        let conDatos = contenedores.filter { fila in basesDeDatos.contains { fila[1].lowercased().contains($0) } }
        var partes = [String]()
        if !contenedores.isEmpty {
            partes.append((contenedores.count == 1 ? "Contenedor: " : "Contenedores: ")
                + Formato.lista(contenedores.map { "\($0[0]) (\($0[1]))" }) + ".")
        }
        if !volumenes.isEmpty {
            partes.append((volumenes.count == 1 ? "Volumen con datos: " : "Volúmenes con datos: ")
                + (conNombre.isEmpty ? "\(volumenes.count) sin nombre" : Formato.lista(conNombre)) + ".")
            if !conNombre.isEmpty && volumenes.count > conNombre.count {
                partes.append("Además, \(volumenes.count - conNombre.count) sin nombre.")
            }
        }
        if kubernetes { partes.append("También guarda un clúster de Kubernetes con sus datos.") }
        if partes.isEmpty { partes.append("No tiene contenedores ni volúmenes. Se pierden todas sus imágenes, también las creadas en este Mac.") }
        else { partes.insert("Se pierde todo lo que guarda dentro, también sus imágenes.", at: 0) }
        // La advertencia que encabeza la lista nombra cada base de datos y los volúmenes que no son de su proyecto.
        let duenos = Set(conDatos.map { $0[2].isEmpty ? $0[0] : $0[2] }).sorted()
        let suyos = Set(deProyecto.filter { $0.count > 1 && duenos.contains($0[1]) }.map { $0[0] })
        let sueltos = conNombre.filter { !suyos.contains($0) }
        let anonimos = volumenes.count - conNombre.count
        var perdidos = [String]()
        if !duenos.isEmpty { perdidos.append("la base de datos de " + Formato.lista(duenos)) }
        if !sueltos.isEmpty { perdidos.append((sueltos.count == 1 ? "el volumen " : "los volúmenes ") + Formato.lista(sueltos)) }
        if anonimos > 0 { perdidos.append(anonimos == 1 ? "un volumen sin nombre" : "\(anonimos) volúmenes sin nombre") }
        if kubernetes { perdidos.append("el clúster de Kubernetes") }
        let nombres = contenedores.map { "contenedor " + $0[0] } + volumenes.map { "volumen " + $0 } + (kubernetes ? ["Kubernetes"] : [])
        return (nombres.sorted(), partes.joined(separator: " "), perdidos.isEmpty ? "" : ", con " + Formato.lista(perdidos))
    }

    // MARK: - Ejecución

    /// La más pequeña que cubra lo que falta. Si ninguna basta, la mayor.
    static func siguiente(_ perdidas: [Perdida], falta: Int64) -> Int? {
        let bastan = perdidas.indices.filter { perdidas[$0].tamano >= falta }
        return bastan.min { perdidas[$0].tamano < perdidas[$1].tamano }
            ?? perdidas.indices.max { perdidas[$0].tamano < perdidas[$1].tamano }
    }

    /// Lo que se borra sigue ocupando mientras Time Machine conserve una instantánea en el disco.
    static let instantaneasReales: () -> Int? = { Rutas.casaDePrueba ? nil : Instantaneas.deTimeMachine() }

    static func ejecutar(_ perdidas: [Perdida], versiones: [Elemento] = [], base: LecturaDiscoMaximo, meta: Int64,
                         cancelado: @escaping () -> Bool,
                         leer: @escaping () -> LecturaDiscoMaximo? = LecturaDiscoMaximo.actual,
                         esperar: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                         capturar: () -> Procesos = { Procesos.capturar() }, comando: Comando = comandoReal,
                         instantaneas: () -> Int? = instantaneasReales,
                         progreso: (String) -> Void = { _ in }) -> AlternativasMaximo.Resultado {
        var s = AlternativasMaximo.Seguimiento(base: base, meta: meta)
        guard geteuid() != 0 else { return s.resultado }
        func medir() -> LecturaDiscoMaximo? {
            base.estabilizar(leer: leer, esperar: esperar).map { .init(volumen: base.volumen, libre: $0) }
        }
        guard s.pendiente(medir(), cancelado: cancelado()) > 0 else { return s.resultado }
        if let n = instantaneas(), n > 0 {
            let motivo = "Time Machine guarda \(n == 1 ? "una instantánea" : "\(n) instantáneas") en este disco y borrarlo no liberaría espacio ahora. Se conserva."
            for id in versiones.map(\.id) + perdidas.map(\.id) {
                s.resultado.evidencias[id] = .init(estado: .omitido, motivo: motivo, rutas: [], bytes: 0)
            }
            s.resultado.omitir("Lo que no se recupera", motivo: motivo)
            return s.resultado
        }
        // Primero lo que ya tiene sustituto.
        for el in versiones {
            let antes = medir()
            guard s.pendiente(antes, cancelado: cancelado()) > 0, let antes else { return s.resultado }
            progreso("Comprobando la copia anterior · \(el.nombre)")
            let evidencia = AlternativasMaximo.limpiarVersion(el, cancelado: cancelado)
            s.resultado.evidencias[el.id] = evidencia
            s.registrar(el.nombre, evidencia.motivo, exito: evidencia.estado == .eliminado, desde: antes, hasta: medir(),
                        acreditar: !evidencia.rutas.isEmpty)
        }
        var pendientes = perdidas
        while !pendientes.isEmpty {
            let antes = medir()
            let falta = s.pendiente(antes, cancelado: cancelado())
            guard falta > 0, let antes, let i = siguiente(pendientes, falta: falta) else { break }
            let p = pendientes.remove(at: i)
            progreso("Todavía faltan \(Formato.bytes(falta)). Borrando \(p.nombre)…")
            let evidencia: EvidenciaMaximo
            switch p.clase {
            case .imagenes: evidencia = borrarImagenes(p, cancelado: cancelado, capturar: capturar, progreso: progreso)
            case .colima(let maquina): evidencia = borrarMaquina(maquina, p, cancelado: cancelado, comando: comando)
            }
            s.resultado.evidencias[p.id] = evidencia
            s.registrar(p.nombre, evidencia.motivo.isEmpty ? "Se borraron \(evidencia.rutas.count) carpetas." : evidencia.motivo,
                        exito: evidencia.estado == .eliminado, desde: antes, hasta: medir(), acreditar: !evidencia.rutas.isEmpty)
        }
        return s.resultado
    }

    private static func borrarImagenes(_ p: Perdida, cancelado: () -> Bool, capturar: () -> Procesos,
                                       progreso: (String) -> Void) -> EvidenciaMaximo {
        var procesos: Procesos?, leidos = Date.distantPast
        let ocupan = p.rutas.map { Tamanos.recorriendo($0) }
        // En su sitio: si la app se cerrara a mitad, las que falten seguirían bajo esta misma casilla.
        let r = RetiradaPorPartes.ejecutar(p.rutas, analizado: p.creada, protegerApps: true, apartar: false, cancelado: cancelado, sigueLibre: {
            if Date().timeIntervalSince(leidos) > 3 {
                procesos = capturar()
                leidos = Date()
            }
            guard let procesos else { return false }
            return procesos.fiable && procesos.abiertos.leidos && procesos.usando(carpetaImagenes) == nil
        }, avance: { n, total in
            if n == 1 || n % 20 == 0 || n == total { progreso("\(p.nombre) · \(n) de \(total)") }
        })
        let hechas = r.retiradas.sorted()
        var motivos = [String]()
        if let parada = r.parada { motivos.append(parada.rawValue) }
        if !r.conservadas.isEmpty {
            motivos.append(r.conservadas.count == 1 ? "Se conservó una carpeta. \(r.conservadas[0].motivo.rawValue)"
                : "Se conservaron \(r.conservadas.count) carpetas porque cambiaron o no se pudieron comprobar.")
        }
        motivos += r.pendientes
        if r.ausentes > 0 {
            motivos.append(hechas.isEmpty && motivos.isEmpty ? "Las carpetas ya no estaban."
                : (r.ausentes == 1 ? "Una ya no estaba." : "\(r.ausentes) ya no estaban."))
        }
        let estado: EvidenciaMaximo.Estado = motivos.isEmpty ? .eliminado
            : (hechas.isEmpty && r.interrumpidas.isEmpty ? .omitido : .parcial)
        if !hechas.isEmpty && !motivos.isEmpty { motivos.insert("Se borraron \(hechas.count) de \(p.rutas.count) carpetas.", at: 0) }
        return .init(estado: estado, motivo: motivos.joined(separator: " "), rutas: hechas.map { p.rutas[$0] },
                     bytes: hechas.reduce(0) { $0 + ocupan[$1] })
    }

    private static func borrarMaquina(_ maquina: Colima, _ p: Perdida, cancelado: () -> Bool, comando: Comando) -> EvidenciaMaximo {
        func omitir(_ motivo: String) -> EvidenciaMaximo { .init(estado: .omitido, motivo: motivo, rutas: [], bytes: 0) }
        // El mismo perfil, las mismas carpetas y nada que no se hubiera enseñado.
        func consultar(_ limite: TimeInterval) -> Colima? {
            for actual in maquinas(vetos: ReservasMaximo(raices: []), ahora: Date(), limite: limite, comando: comando)
            where actual.rutas == p.rutas {
                if case .colima(let c) = actual.clase, c.perfil == maquina.perfil, c.programa == maquina.programa { return c }
            }
            return nil
        }
        guard let antes = maquina.contenido else { return omitir("La vista previa no pudo enseñar qué guarda. Se conserva.") }
        guard var vigente = consultar(8) else { return omitir("La máquina virtual cambió o Colima no respondió. Se conserva.") }
        if vigente.contenido == nil && !cancelado(), let otra = consultar(30) {
            // Docker puede tardar más con el disco ocupado.
            vigente = otra
        }
        // Parada o sin respuesta puede guardar algo nuevo.
        guard let ahora = vigente.contenido else { return omitir("No pude volver a comprobar qué guarda. Se conserva.") }
        guard Set(ahora).isSubset(of: antes) else {
            return omitir("Guarda contenedores o volúmenes que no figuraban en la vista previa. Se conserva.")
        }
        let ayuda = comando(maquina.programa, ["delete", "--help"], 15)
        guard ayuda.estado == 0, ayuda.salida.contains("--force") else { return omitir("No reconozco esta versión de Colima. Se conserva la máquina.") }
        // Colima borra también su configuración (CPU, memoria, disco). Se vuelve a dejar donde estaba.
        let configuracion = base + "/" + maquina.perfil + "/colima.yaml"
        let guardada = propia(configuracion, S_IFREG).flatMap { $0.st_size <= 1_000_000 ? FileManager.default.contents(atPath: configuracion) : nil }
        let datos = ayuda.salida.contains("--data") ? ["--data"] : []
        let ocupan = p.rutas.map { Tamanos.recorriendo($0) }
        // La última ocasión de detenerlo: a partir de aquí no hay vuelta atrás.
        guard !cancelado() else { return omitir(BorradoVerificado.Fallo.cancelado.rawValue) }
        let r = comando(maquina.programa, ["delete", "--force"] + datos + [maquina.perfil], 240)
        func existe(_ ruta: String) -> Bool {
            var s = stat()
            return lstat(ruta, &s) == 0 || errno != ENOENT
        }
        if let guardada, !existe(configuracion) {
            try? FileManager.default.createDirectory(atPath: Rutas.padre(configuracion), withIntermediateDirectories: true)
            try? guardada.write(to: URL(fileURLWithPath: configuracion), options: .withoutOverwriting)
        }
        let borradas = p.rutas.indices.filter { !existe(p.rutas[$0]) }
        let bytes = borradas.reduce(Int64(0)) { $0 + ocupan[$1] }
        if borradas.count == p.rutas.count {
            return .init(estado: .eliminado, motivo: "Se conserva su configuración. «colima start» crea una máquina nueva y vacía.",
                         rutas: p.rutas, bytes: bytes)
        }
        let ultima = r.salida.split(separator: "\n").last.map { String($0.prefix(200)).components(separatedBy: .controlCharacters).joined(separator: " ") } ?? ""
        let causa = r.agotado ? "Colima no terminó a tiempo." : "Colima no pudo borrarla." + (ultima.isEmpty ? "" : " " + ultima)
        return .init(estado: borradas.isEmpty ? .error : .parcial, motivo: causa, rutas: borradas.map { p.rutas[$0] }, bytes: bytes)
    }
}
