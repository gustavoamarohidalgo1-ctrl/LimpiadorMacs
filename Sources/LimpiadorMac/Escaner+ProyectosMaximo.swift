import Darwin
import Foundation

extension Escaner {
    static let esperaProyecto: TimeInterval = 2 * 3600

    private static func directorioProyecto(_ ruta: String) -> Bool {
        var st = stat()
        return lstat(ruta, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid()
    }

    /// Nunca aceptar un marcador vacío, remoto o enlazado. El ctime también detecta
    /// sustituciones que conservan el mtime después de preparar la lista.
    private static func marcador(_ ruta: String, hasta: Date? = nil, admiteVacio: Bool = false) -> Bool {
        var st = stat()
        guard lstat(ruta, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_flags & UInt32(SF_DATALESS) == 0, admiteVacio || st.st_size > 0 else { return false }
        guard let hasta else { return true }
        return Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9 <= hasta.timeIntervalSince1970
    }

    private static func archivoBloqueo(_ modulos: String, raiz: String, hasta: Date?) -> String? {
        var padre = Rutas.padre(modulos)
        guard directorioProyecto(modulos), marcador(padre + "/package.json", hasta: hasta) else { return nil }
        let nombres = ["bun.lock", "bun.lockb", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml"]
        while padre == raiz || padre.hasPrefix(raiz + "/") {
            for nombre in nombres where Rutas.existe(padre + "/" + nombre) {
                let ruta = padre + "/" + nombre
                return marcador(ruta, hasta: hasta) ? ruta : nil
            }
            if padre == raiz { break }
            padre = Rutas.padre(padre)
        }
        return nil
    }

    static func bloqueoNode(_ modulos: String, raiz: String, hasta: Date? = nil) -> Bool {
        archivoBloqueo(modulos, raiz: raiz, hasta: hasta) != nil
    }

    /// Bun y npm comprueban paquete por paquete y reponen los que falten. Yarn y pnpm
    /// pueden dar por buena una instalación incompleta, así que no se incluyen. En bun.lockb,
    /// que es binario, no se ve de qué registro vino cada paquete.
    static func reinstalable(_ modulos: String, raiz: String) -> Bool {
        guard let bloqueo = archivoBloqueo(modulos, raiz: raiz, hasta: nil),
              ["bun.lock", "package-lock.json", "npm-shrinkwrap.json"].contains(Rutas.nombre(bloqueo)) else { return false }
        // Un bloqueo de npm olvidado no cuenta si después instaló otro gestor.
        return !Set([modulos, Rutas.padre(bloqueo) + "/node_modules"]).contains { carpeta in
            [".yarn-integrity", ".yarn-state.yml", ".modules.yaml"].contains { Rutas.existe(carpeta + "/" + $0) }
        }
    }

    private static func metadatosNode(_ ruta: String) -> [String: Any]? {
        guard marcador(ruta) else { return nil }
        let fd = open(ruta, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let archivo = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? archivo.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 16_000_000,
              let datos = try? archivo.read(upToCount: Int(st.st_size)), datos.count == Int(st.st_size) else { return nil }
        return (try? JSONSerialization.jsonObject(with: datos, options: [.json5Allowed])) as? [String: Any]
    }

    private static let registrosPublicos: Set<String> = ["registry.npmjs.org", "registry.yarnpkg.com", "npm.jsr.io", "registry.npmmirror.com"]

    /// Una descarga pública se puede repetir. Un archivo local, el registro de una empresa, GitHub o un
    /// enlace suelto quizá ya no la tengan.
    private static func descargable(_ origen: String?) -> Bool {
        guard let u = origen.flatMap({ URLComponents(string: $0) }), u.scheme == "https", let host = u.host?.lowercased() else { return false }
        return registrosPublicos.contains(host)
    }

    /// `["paquete@1.0.0", "registro", …]` en bun.lock. Vacío o ausente, el registro es el público.
    private static func publicaDeBun(_ entrada: [Any]) -> Bool {
        guard let id = entrada.first as? String, let arroba = id.lastIndex(of: "@"), arroba != id.startIndex,
              id[id.index(after: arroba)...].first?.isNumber == true else { return false }
        guard entrada.count > 1, entrada[1] as? String != "" else { return true }
        return descargable(entrada[1] as? String)
    }

    /// Los paquetes que llevan dentro otro que no viene de un registro público. Se irían juntos.
    private static func conPaquetesPropios(_ entradas: [String: Any], bun: Bool) -> Set<String> {
        var r = Set<String>()
        for (clave, valor) in entradas {
            if bun {
                guard clave.contains("/"), let entrada = valor as? [Any], !publicaDeBun(entrada) else { continue }
                // «marco/interno» y «@grupo/marco/interno» están dentro de marco.
                var partes = clave.split(separator: "/").map(String.init)
                while partes.count > 1 {
                    partes.removeLast()
                    if partes.last?.hasPrefix("@") == true { partes.removeLast() }
                    if !partes.isEmpty { r.insert(partes.joined(separator: "/")) }
                }
            } else {
                // Lo que lleva `inBundle` y no dice de dónde salió viene en la descarga del propio paquete.
                guard let entrada = valor as? [String: Any], entrada["inBundle"] as? Bool != true || entrada["resolved"] is String,
                      !(entrada["integrity"] is String && descargable(entrada["resolved"] as? String)) else { continue }
                var padre = clave
                while let corte = padre.range(of: "/node_modules/", options: .backwards) {
                    padre = String(padre[..<corte.lowerBound])
                    r.insert(padre)
                }
            }
        }
        return r
    }

    /// Lo que dejan dentro de un paquete Finder, una compilación nativa o el instalador de Electron.
    private static func regenerado(_ nombre: String, en carpeta: @autoclosure () -> String) -> Bool {
        func hay(_ recetas: [String]) -> Bool {
            let base = carpeta()
            return recetas.contains { Rutas.existe(base + "/" + $0) }
        }
        switch nombre {
        case ".DS_Store", "__pycache__": return true
        case ".cxx", ".gradle": return hay(["build.gradle", "build.gradle.kts"])
        case "build": return hay(["build.gradle", "build.gradle.kts", "binding.gyp"])
        case "dist", "path.txt": return carpeta().hasSuffix("/node_modules/electron")
        default: return false
        }
    }

    /// Todo un paquete se escribe al instalarlo. Si algo cambió más de dos minutos después, alguien lo
    /// corrigió o guardó ahí un archivo suyo, y reinstalar no lo devuelve. Lo que llegó con su fecha antigua
    /// se nota en el ctime, que los gestores aún mueven al dar permisos: de ahí el segundo margen. Lo que no
    /// se puede leer también cuenta.
    static func cambiadoTrasInstalar(_ paquete: String, margen: Int = 120, copiado: Int = 600) -> Bool {
        guard let rutaC = strdup(paquete) else { return true }
        defer { free(rutaC) }
        var argumentos: [UnsafeMutablePointer<CChar>?] = [rutaC, nil]
        guard let fts = fts_open(&argumentos, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return true }
        defer { fts_close(fts) }
        var instalado = Int.max, escrito = 0, llegado = 0
        // Este paquete y los que lleva dentro van numerados. A cada nivel del recorrido le toca uno.
        var paquetes = 0, carpetas = [Int](), fechas = [(paquete: Int, escrita: Int)]()
        while let e = fts_read(fts) {
            let tipo = Int32(e.pointee.fts_info)
            if [FTS_DNR, FTS_ERR, FTS_NS].contains(tipo) { return true }
            let s = e.pointee.fts_statp.pointee
            // Se marca con 1 la carpeta que guarda algo regenerado, porque su fecha pudo cambiar por eso, y con 2 la regenerada.
            if tipo == FTS_DP {
                if e.pointee.fts_number == 0 { escrito = max(escrito, Int(s.st_mtimespec.tv_sec)) }
                continue
            }
            let ruta = e.pointee.fts_path!
            let nombre = String(cString: ruta + (Int(e.pointee.fts_pathlen) - Int(e.pointee.fts_namelen)))
            if e.pointee.fts_level > 0, let padre = e.pointee.fts_parent, regenerado(nombre, en: Rutas.padre(String(cString: ruta))) {
                padre.pointee.fts_number = 1
                e.pointee.fts_number = 2
                fts_set(fts, e, FTS_SKIP)
                continue
            }
            instalado = min(instalado, Int(s.st_ctimespec.tv_sec))
            let nivel = Int(e.pointee.fts_level)
            guard tipo != FTS_D else {
                let arriba = Rutas.padre(String(cString: ruta)), grupo = Rutas.nombre(arriba)
                let raiz = nivel == 0 || (grupo == "node_modules" && !nombre.hasPrefix("@"))
                    || (grupo.hasPrefix("@") && Rutas.nombre(Rutas.padre(arriba)) == "node_modules")
                if raiz { paquetes += 1 }
                carpetas.removeSubrange(nivel...)
                carpetas.append(raiz ? paquetes : carpetas[nivel - 1])
                continue
            }
            let escrita = Int(s.st_mtimespec.tv_sec)
            escrito = max(escrito, escrita)
            // Un ejecutable enlazado desde otro paquete lleva la fecha del otro.
            if tipo == FTS_F, s.st_nlink == 1, nivel > 0 { fechas.append((carpetas[nivel - 1], escrita)) }
            // Comprimirlo con esta app o enlazarlo desde otro proyecto también mueve el ctime.
            if s.st_flags & UInt32(UF_COMPRESSED) == 0, s.st_nlink == 1 { llegado = max(llegado, Int(s.st_ctimespec.tv_sec)) }
        }
        // Al copiar el proyecto entero, todos los ctime pasan a ser los de la copia. Las fechas de escritura siguen contando
        // qué se corrigió. Cada paquete se compara solo consigo mismo, porque Bun pudo descargar otro día el que lleva
        // dentro. Uno grande puede tardar en bajar, pero se escribe seguido: lo que delata un arreglo es el salto.
        var suyas = [Int: [Int]]()
        for f in fechas where f.escrita < instalado { suyas[f.paquete, default: []].append(f.escrita) }
        let corregido = suyas.values.contains { fechas in
            let orden = fechas.sorted()
            return zip(orden, orden.dropFirst()).contains { $1 - $0 > margen }
        }
        return corregido || instalado == .max || escrito > instalado + margen || llegado > instalado + copiado
    }

    /// Lo escribe OpenBot al instalar. Mientras exista, sus órdenes dan los paquetes por puestos.
    static let selloOpenBot = ".openbot-install-stamp"

    /// El sello se retira antes que nada. Si la limpieza se corta a mitad, OpenBot sabe que debe reinstalar.
    static func selloPrimero(_ rutas: [URL]) -> [URL] {
        rutas.filter { $0.lastPathComponent == selloOpenBot } + rutas.filter { $0.lastPathComponent != selloOpenBot }
    }

    /// El fichero transitorio de configuración de Vite suele dejar una carpeta
    /// vacía con mtime de hoy. No se borra ni se usa su fecha para los paquetes.
    /// Los documentos sueltos y los enlaces a paquetes de trabajo se quedan.
    static func partesNode(_ modulos: URL, raiz: String? = nil) -> (caches: [URL], dependencias: [URL], modificados: [String]) {
        guard directorioProyecto(modulos.path) else { return ([], [], []) }
        let padre = Rutas.padre(modulos.path)
        let bloqueo = archivoBloqueo(modulos.path, raiz: raiz ?? padre, hasta: nil)
        let tipo = bloqueo.map { Rutas.nombre($0) } ?? ""
        let versiones = ["bun.lock", "package-lock.json", "npm-shrinkwrap.json"].contains(tipo)
            ? bloqueo.flatMap { metadatosNode($0)?["packages"] as? [String: Any] } : nil
        let propios = conPaquetesPropios(versiones ?? [:], bun: tipo == "bun.lock")
        let manifiesto = metadatosNode(padre + "/package.json")
        // Cada módulo de un repositorio puede tener su propia copia de un paquete, con otra versión u otro origen.
        let base = bloqueo.map { Rutas.padre($0) } ?? padre
        let modulo = base == padre ? nil : manifiesto?["name"] as? String
        var modificados = [String]()
        func paquete(_ u: URL) -> Bool {
            guard publicado(u) else { return false }
            guard cambiadoTrasInstalar(u.path) else { return true }
            modificados.append(String(u.path.dropFirst(modulos.path.count + 1)))
            return false
        }
        func publicado(_ u: URL) -> Bool {
            let nombre = String(u.path.dropFirst(modulos.path.count + 1))
            guard manifiesto != nil, directorioProyecto(u.path),
                  let datos = metadatosNode(u.path + "/package.json"),
                  datos["name"] as? String == nombre, let version = datos["version"] as? String,
                  version.first?.isNumber == true else { return false }
            // Las transitivas también deben figurar en el bloqueo. Se conservan
            // los paquetes locales, aliases, versiones distintas y workspaces.
            if tipo == "bun.lock" {
                let suya = modulo.map { $0 + "/" + nombre }
                let clave = suya.flatMap { versiones?[$0] == nil ? nil : $0 } ?? nombre
                guard let entrada = versiones?[clave] as? [Any], entrada.first as? String == nombre + "@" + version else { return false }
                return publicaDeBun(entrada) && !propios.contains(clave)
            }
            if tipo == "package-lock.json" || tipo == "npm-shrinkwrap.json" {
                let clave = String(u.path.dropFirst(base.count + 1))
                let entrada = versiones?[clave] as? [String: Any]
                return entrada?["version"] as? String == version && entrada?["integrity"] is String
                    && descargable(entrada?["resolved"] as? String) && !propios.contains(clave)
            }
            // Para otros formatos, solo dependencias directas de registro.
            return ["dependencies", "devDependencies", "optionalDependencies"].contains { campo in
                guard let declaradas = manifiesto?[campo] as? [String: String], let rango = declaradas[nombre] else { return false }
                return rango == version || rango == "^" + version || rango == "~" + version
            }
        }
        var caches = [URL](), dependencias = [URL]()
        var bin: URL?
        for u in Rutas.hijos(modulos) {
            let nombre = u.lastPathComponent
            if nombre == ".vite" || nombre == ".cache" {
                if directorioProyecto(u.path) { caches.append(u) }
            } else if nombre == ".bin", directorioProyecto(u.path) {
                // Los lanzadores habituales son enlaces. No incluir scripts propios.
                let entradas = Rutas.hijos(u)
                if !entradas.isEmpty && entradas.allSatisfy({ hijo in
                    var st = stat()
                    return lstat(hijo.path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK
                }) { bin = u }
            } else if nombre.hasPrefix("@"), directorioProyecto(u.path) {
                let paquetes = Rutas.hijos(u).filter { $0.lastPathComponent != ".DS_Store" }
                if !paquetes.isEmpty && paquetes.allSatisfy(paquete) { dependencias.append(u) }
            } else if !nombre.hasPrefix("."), paquete(u) {
                dependencias.append(u)
            }
        }
        if !dependencias.isEmpty {
            if let bin { dependencias.append(bin) }
            let sello = modulos.appendingPathComponent(selloOpenBot)
            if marcador(sello.path) { dependencias.insert(sello, at: 0) }
        }
        return (caches, dependencias, modificados)
    }

    /// En OpenBot los binarios que instala Electron se actualizan por separado.
    /// Mantener la espera completa de cada paquete y de cada ámbito @grupo.
    /// La vigilancia de procesos sigue abarcando el proyecto entero.
    static func gruposNode(_ rutas: [URL], modulos: String, raiz: String, indice: Indice,
                           ahora: Date = Date()) -> [[URL]] {
        let hasta = ahora.addingTimeInterval(-esperaProyecto)
        guard !modulos.isEmpty, modulos == raiz + "/node_modules",
              Rutas.nombre(raiz).lowercased().hasPrefix("openbot"),
              rutas.allSatisfy({ Rutas.padre($0.path) == modulos }),
              bloqueoNode(modulos, raiz: raiz, hasta: hasta) else { return [rutas] }
        let limite = Int(hasta.timeIntervalSince1970)
        var estables = [URL](), recientes = [URL]()
        let sello = rutas.filter { $0.lastPathComponent == selloOpenBot }
        for u in rutas where !sello.contains(u) {
            let t = indice.info(u.path)?.masReciente ?? Fechas.ultimoCambio([u.path], despuesDe: limite)
            if t > 0 && t <= limite { estables.append(u) }
            else { recientes.append(u) }
        }
        guard !recientes.isEmpty else { return [rutas] }
        // Los lanzadores son comunes a ambos grupos. No retirarlos por separado.
        recientes += estables.filter { $0.lastPathComponent == ".bin" }
        estables.removeAll { $0.lastPathComponent == ".bin" }
        // El sello sale con los primeros paquetes que se retiren.
        return estables.isEmpty ? [sello + recientes] : [sello + estables, recientes]
    }

    /// Extraer lotes por paquete solo dentro de perfiles que Cargo ya haya
    /// generado. El candado persistente no indica por sí solo que esté libre.
    /// El elemento mantiene la vigilancia de todo el proyecto.
    static func esIntermedioCargo(_ carpeta: String) -> Bool {
        guard ["build", "incremental"].contains(Rutas.nombre(carpeta)) else { return false }
        let perfil = Rutas.padre(carpeta)
        return ["debug", "release"].contains(Rutas.nombre(perfil)) && Rutas.nombre(Rutas.padre(perfil)) == "target"
    }

    private static func perfilCargo(_ carpeta: String, hasta: Date? = nil) -> Bool {
        let perfil = Rutas.padre(carpeta), target = Rutas.padre(perfil)
        guard directorioProyecto(target), directorioProyecto(perfil), directorioProyecto(carpeta),
              marcador(Rutas.padre(target) + "/Cargo.toml", hasta: hasta),
              marcador(perfil + "/.cargo-lock", hasta: hasta, admiteVacio: true)
        else { return false }
        return marcador(target + "/.rustc_info.json", hasta: hasta) || marcador(target + "/CACHEDIR.TAG", hasta: hasta)
    }

    private static func paqueteCargo(_ u: URL, incremental: Bool) -> Bool {
        guard directorioProyecto(u.path), !u.lastPathComponent.hasPrefix(".") else { return false }
        func hash(_ s: String) -> Bool { s.utf8.count == 16 && s.allSatisfy(\.isHexDigit) }
        let nombre = u.lastPathComponent
        if let guion = nombre.lastIndex(of: "-"), guion != nombre.startIndex {
            let sufijo = String(nombre[nombre.index(after: guion)...])
            if incremental {
                return sufijo.utf8.count == 13 && sufijo.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
            }
            if hash(sufijo) { return true }  // Cargo con build/<paquete>-<hash>
        }
        // Cargo con build/<paquete>/<hash>.
        guard !incremental else { return false }
        let versiones = Rutas.hijos(u)
        return !versiones.isEmpty && versiones.allSatisfy { hash($0.lastPathComponent) && directorioProyecto($0.path) }
    }

    /// Mantiene las dos horas completas para cada paquete. Una escritura en un
    /// crate o en Vite no pospone todos los demás. Nunca se ofrecen a la vez
    /// la carpeta completa y sus hijos. Los casos ambiguos quedan fuera.
    static func intermediosPorActividad(_ rutas: [URL], indice: Indice, ahora: Date = Date())
        -> (otros: [URL], rust: [URL], recientes: [URL]) {
        var otros = [URL](), rust = [URL](), recientes = [URL]()
        let limite = Int(ahora.addingTimeInterval(-esperaProyecto).timeIntervalSince1970)
        func quieta(_ u: URL) -> Bool {
            let t = indice.info(u.path)?.masReciente ?? Fechas.ultimoCambio([u.path], despuesDe: limite)
            return t > 0 && t <= limite
        }
        for u in rutas {
            guard esIntermedioCargo(u.path) else {
                otros.append(u)
                continue
            }
            // Incluso si toda la carpeta lleva días en reposo, una entrada suelta
            // sin la estructura de Cargo no se considera regenerable.
            guard perfilCargo(u.path) else { continue }
            let incremental = u.lastPathComponent == "incremental"
            for hijo in Rutas.hijos(u) where !Evaluador.pareceRespaldo(hijo.path)
                && !indice.conEntradasProtegidas.contains(hijo.path) && paqueteCargo(hijo, incremental: incremental) {
                if quieta(hijo) { rust.append(hijo) }
                else { recientes.append(hijo) }
            }
        }
        return (otros, rust, recientes)
    }

    /// La autorización del análisis caduca si desaparece o se reemplaza un
    /// manifiesto, el archivo de bloqueo o un marcador del perfil de Cargo.
    static func conservaRequisitosProyecto(_ el: Elemento) -> Bool {
        guard el.categoria == .proyectos, el.accion == .borrar else { return true }
        // Un lote antiguo puede mezclar entregas con dependencias y seguir
        // marcado como Seguro. Solo se admite revisión expresa con Papelera.
        if PlanMaximo.borraSalidas([el]) {
            return el.seleccionado && !el.marcable && !el.desmarcadoAMano
                && el.nivel == .nunca && el.riesgo != .seguro
        }
        guard el.marcable, case .proyecto(_, let raiz) = el.enUso else { return true }
        var modulos = Set<String>(), carpetasCargo = Set<String>()
        for u in el.rutas {
            let padre = Rutas.padre(u.path)
            if Rutas.nombre(padre) == "node_modules" && ![".cache", ".vite"].contains(u.lastPathComponent) {
                modulos.insert(padre)
            }
            if esIntermedioCargo(u.path) { return false } // Nunca retirar un perfil entero.
            if esIntermedioCargo(padre) {
                carpetasCargo.insert(padre)
            }
        }
        for ruta in modulos {
            guard bloqueoNode(ruta, raiz: raiz, hasta: el.creadoParaAnalisis) else { return false }
            let actuales = Set(partesNode(URL(fileURLWithPath: ruta), raiz: raiz).dependencias.map(\.path))
            for u in el.rutas where Rutas.padre(u.path) == ruta && ![".cache", ".vite"].contains(u.lastPathComponent) {
                guard actuales.contains(u.path) else { return false }
            }
        }
        return carpetasCargo.allSatisfy { perfilCargo($0, hasta: el.creadoParaAnalisis) }
    }

    func anotarEsperaProyecto(_ el: Elemento, titulo: String, raiz: String, _ c: Contexto) {
        guard let cambio = el.cambioAnalizado, !el.seleccionado, el.riesgo == .seguro,
              c.procesos.fiable, c.procesos.quienUsa(el) == nil,
              !el.rutas.contains(where: { c.indice.conEntradasProtegidas.contains($0.path) }) else { return }
        let bytes = el.tamanosRutas.reduce(0, +)
        guard bytes >= minimo else { return }
        // Redondear hacia arriba para no sugerir el análisis unos segundos antes del umbral.
        let desde = Date(timeIntervalSince1970: ceil(cambio.addingTimeInterval(Self.esperaProyecto).timeIntervalSince1970 / 60) * 60)
        guard desde > Date() else { return }
        let hora = desde.formatted(date: .abbreviated, time: .shortened)
        c.indice.notas.append(NotaGrande(categoria: .proyectos, titulo: "En espera · " + titulo,
            texto: "Si el proyecto sigue sin uso, vuelve a analizar a partir del \(hora). El tamaño de estas carpetas puede incluir bloques compartidos.",
            ruta: raiz, bytes: bytes))
    }
}
