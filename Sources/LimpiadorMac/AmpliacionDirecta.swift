import Darwin
import Foundation

/// Lo que «Liberar al máximo» también puede retirar porque se vuelve a descargar o a
/// compilar: dependencias con archivo de bloqueo, intermedios, descargas de los gestores
/// de paquetes e instaladores ya usados. Cada fila aparece en la vista previa con su
/// casilla. «Limpiar» y la hoja de opciones no pasan por aquí.
enum AmpliacionDirecta {
    /// Lo que se comprobó del instalador y de la app que instaló.
    struct Instalador: Hashable, Sendable {
        let app: String
        let equipo: String
        let dispositivo: Int32
        let inodo: UInt64
        let bytes: Int64
        let cambio: Date
    }

    static func admite(_ el: Elemento) -> Bool {
        esDependencias(el) || esIntermedios(el) || esBunCompleta(el) || esElectron(el)
            || esCacheExacta(el) || esGradle(el) || esInstalador(el) || esResto(el)
    }

    /// Los paquetes publicados traen iconos y documentos de ejemplo. No son archivos
    /// personales cuando el propio gestor los puede volver a instalar.
    static func contenidoRegenerable(_ el: Elemento) -> Bool {
        esDependencias(el) || esIntermedios(el) || esBunCompleta(el)
    }

    // MARK: - Proyectos

    private static func raiz(_ el: Elemento) -> String? {
        guard el.accion == .borrar, el.categoria == .proyectos, el.riesgo == .seguro, el.cambioAnalizado != nil,
              el.horasQuieto == nil, el.tamanoFijo == nil, el.imagenMontada == nil, !el.rutas.isEmpty,
              !PlanMaximo.borraSalidas([el]), case .proyecto(_, let raiz) = el.enUso,
              raiz.hasPrefix(Rutas.home.path + "/") else { return nil }
        let dentro = raiz + "/"
        return el.rutas.allSatisfy { $0.path.hasPrefix(dentro) } ? raiz : nil
    }

    /// Paquetes de un único node_modules, con el archivo de bloqueo que permite reponerlos.
    static func esDependencias(_ el: Elemento) -> Bool {
        guard el.nivel == .maximo, el.nombre.hasPrefix("Dependencias de "), let raiz = raiz(el),
              let modulos = el.rutas.first.map({ Rutas.padre($0.path) }), Rutas.nombre(modulos) == "node_modules",
              !(Rutas.padre(modulos) + "/").contains("/node_modules/") else { return false }
        // Se consulta en cada cambio de casilla y puede haber miles de paquetes.
        let dentro = modulos + "/"
        let directos = el.rutas.allSatisfy { u in
            let ruta = u.path
            guard ruta.hasPrefix(dentro) else { return false }
            let nombre = ruta.dropFirst(dentro.count)
            return !nombre.isEmpty && !nombre.contains("/") && nombre != ".cache" && nombre != ".vite"
        }
        return directos && Escaner.reinstalable(modulos, raiz: raiz)
    }

    static func esIntermedios(_ el: Elemento) -> Bool {
        el.nombre.hasPrefix("Intermedios de compilación de ") && raiz(el) != nil
            && el.rutas.allSatisfy { Escaner.esIntermedio($0.path) }
    }

    // MARK: - Descargas de herramientas

    static func esBunCompleta(_ el: Elemento) -> Bool { CacheBun.esCompleta(el) && CacheBun.reconoce(el) }

    static func esElectron(_ el: Elemento) -> Bool {
        CacheElectronAPFS.esCache(el) && el.accion == .borrar && el.riesgo == .seguro && el.nivel == .maximo
            && (el.soloEnConjuntoAPFS || el.nombre == CachesMaximo200.electron)
    }

    /// Carpetas que sus programas crean de nuevo. Rutas exactas de la casa del usuario.
    /// `.yarn/berry/cache` y `.cache/uv` no figuran porque Yarn PnP y uv ejecutan programas desde ahí.
    private static let exactas: Set<String> = Set([
        "Library/Caches/Homebrew", "Library/Caches/com.apple.python", "Library/Caches/com.apple.AMPLibraryAgent",
        "Library/Caches/pip", "Library/Caches/Yarn", "Library/Caches/node-gyp",
        "Library/Caches/org.swift.swiftpm", "Library/Caches/go-build",
        ".cache/pip", ".cache/fontconfig", ".cache/mesa_shader_cache",
        ".npm/_npx", ".npm/_cacache", ".npm/_logs"
    ].map { Rutas.enHome($0).path })
    // En estas cuatro se retira cada entrada por separado.
    private static let homebrew = Rutas.enHome("Library/Caches/Homebrew").path
    private static let npx = Rutas.enHome(".npm/_npx").path
    private static let yarn = Rutas.enHome("Library/Caches/Yarn").path
    private static let python = Rutas.enHome("Library/Caches/com.apple.python").path
    private static let sugerencias = Rutas.enHome("Library/Caches/com.apple.parsecd").path
    private static let mapas = Rutas.enHome("Library/Containers/com.apple.geod/Data/tmp").path

    static func esCacheExacta(_ el: Elemento) -> Bool {
        guard el.accion == .borrar, el.riesgo == .seguro, el.tamanoFijo == nil, el.imagenMontada == nil,
              [.desarrollo, .cachesApps, .registros].contains(el.categoria), !el.rutas.isEmpty else { return false }
        return el.rutas.allSatisfy { u in
            if exactas.contains(u.path) { return true }
            // Con el servicio parado, el análisis ofrece la carpeta entera.
            if u.path == sugerencias { return el.horasQuieto == nil }
            // Los archivos de un servicio en marcha se comprueban uno por uno al limpiar.
            guard el.horasQuieto != nil, !u.pathComponents.contains("..") else { return false }
            return u.path.hasPrefix(sugerencias + "/")
                || (Rutas.padre(u.path) == mapas && UUID(uuidString: u.lastPathComponent) != nil)
        }
    }

    private static let gradle = Rutas.enHome(".gradle/caches").path

    /// Dependencias y transformaciones enteras, con Gradle parado. El programa que descarga
    /// el wrapper es una herramienta instalada y no entra.
    static func esGradle(_ el: Elemento) -> Bool {
        guard el.accion == .borrar, el.riesgo == .seguro, el.categoria == .desarrollo, el.tamanoFijo == nil,
              el.horasQuieto == nil, !el.rutas.isEmpty else { return false }
        switch el.enUso {
        case .gradle, .gradleVersion: break
        default: return false
        }
        return el.rutas.allSatisfy { u in
            let padre = Rutas.padre(u.path)
            return !u.pathComponents.contains("..") && (padre == gradle
                || (Rutas.padre(padre) == gradle && Rutas.nombre(padre).first?.isNumber == true))
        }
    }

    // MARK: - Instaladores

    static func esInstalador(_ el: Elemento) -> Bool {
        el.instalador != nil && el.categoria == .instaladores && el.accion == .borrar && el.riesgo == .seguro
            && el.nivel == .maximo && el.imagenMontada == nil && el.rutas.count == 1 && enDescargas(el.rutas[0])
    }

    /// La fila del análisis solo duda de si el nombre es el de la app, y aquí se comprueban además la firma
    /// y las fechas. Una entrega, un proyecto o una versión más nueva siguen reservados.
    static func soloDudaDelNombre(_ el: Elemento) -> Bool {
        el.categoria == .instaladores && el.riesgo == .revisar && !el.desmarcadoAMano && el.avisos.isEmpty
            && el.imagenMontada == nil && el.rutas.count == 1
            && el.motivos.contains { $0.etiqueta.hasPrefix("Coincidencia por revisar") }
    }

    private static func enDescargas(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "dmg"
            && ["Downloads", "Desktop"].contains { Rutas.enHome($0).path == Rutas.padre(url.path) }
    }

    /// «Brave-Browser-1.2-universal (1)» → «bravebrowser». Solo se quitan del final la
    /// versión, la arquitectura y el número de copia. El resto tiene que coincidir entero.
    static func nombreBase(_ archivo: String) -> String {
        let ruido: Set<String> = ["arm64", "aarch64", "x64", "x86", "amd64", "universal", "universal2", "intel",
                                  "silicon", "mac", "macos", "osx", "darwin", "latest"]
        var partes = archivo.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
        while partes.count > 1, let ultima = partes.last,
              ruido.contains(ultima) || ultima.range(of: #"^v?[0-9][0-9.a-z]*\z"#, options: .regularExpression) != nil {
            partes.removeLast()
        }
        return partes.joined().filter { $0.isLetter || $0.isNumber }
    }

    /// Las imágenes de disco abiertas. nil si macOS no respondió.
    static func montadas() -> Set<String>? {
        let r = Shell.ejecutar("/usr/bin/hdiutil", ["info", "-plist"], limite: 15)
        guard r.estado == 0, let datos = r.salida.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: datos, format: nil) as? [String: Any]
        else { return nil }
        let imagenes = plist["images"] as? [[String: Any]] ?? []
        return Set(imagenes.compactMap { $0["image-path"] as? String })
    }

    /// Sobra si es la descarga del mismo desarrollador y la app se instaló o actualizó
    /// después de descargarla. Una versión nueva sin instalar no lo cumple.
    static func instalador(_ url: URL, app: String, montadas: Set<String>,
                           equipo: (String) -> String? = FirmaDeCodigo.equipo,
                           firma: (String) -> FirmaDeCodigo.Estado = FirmaDeCodigo.comprobar) -> Instalador? {
        var s = stat(), info = stat(), contenido = stat()
        func segundos(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
        guard enDescargas(url), Rutas.real(url) == url.path, Seguridad.sePuedeBorrar(url), !montadas.contains(url.path),
              lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(), s.st_nlink == 1,
              s.st_size > 0, s.st_flags & UInt32(SF_DATALESS) == 0,
              lstat(app + "/Contents/Info.plist", &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              lstat(app + "/Contents", &contenido) == 0, contenido.st_mode & S_IFMT == S_IFDIR,
              // Info.plist también cambia al tocar sus atributos. La carpeta, solo al sustituir la app.
              min(segundos(info.st_ctimespec), segundos(contenido.st_ctimespec)) >= segundos(s.st_birthtimespec),
              let suyo = equipo(url.path), suyo == equipo(app), firma(url.path) == .valida else { return nil }
        return Instalador(app: app, equipo: suyo, dispositivo: s.st_dev, inodo: s.st_ino, bytes: Int64(s.st_blocks) * 512,
                          cambio: Date(timeIntervalSince1970: max(segundos(s.st_mtimespec), segundos(s.st_ctimespec))))
    }

    static func instaladores(apps: [AppsPropias.App] = AppsPropias.candidatas()) -> [Elemento] {
        let imagenes = ["Downloads", "Desktop"].flatMap { Rutas.hijos(Rutas.enHome($0)) }.filter(enDescargas)
        guard !imagenes.isEmpty, !apps.isEmpty, let montadas = montadas() else { return [] }
        return imagenes.compactMap { url in
            let base = nombreBase(url.deletingPathExtension().lastPathComponent)
            let suyas = apps.filter { a in
                [a.nombre, URL(fileURLWithPath: a.ruta).deletingPathExtension().lastPathComponent].contains {
                    $0.lowercased().filter { $0.isLetter || $0.isNumber } == base
                }
            }
            guard !base.isEmpty, suyas.count == 1, let app = suyas.first,
                  let datos = instalador(url, app: app.ruta, montadas: montadas) else { return nil }
            let privado = Privado.consultar(url.path).map { max(0, min(datos.bytes, $0.privado)) } ?? datos.bytes
            return Elemento(nombre: url.lastPathComponent,
                detalle: "Instalador de \(app.nombre). La app se instaló o se actualizó después de descargarlo.",
                consecuencia: "\(app.nombre) no cambia. Para reinstalarla habría que descargarlo otra vez.",
                rutas: [url], tamanosRutas: [datos.bytes], tamano: datos.bytes, liberable: privado, liberablesRutas: [privado],
                ultimoUso: datos.cambio, categoria: .instaladores, riesgo: .seguro, seleccionado: true,
                motivos: [.bien("checkmark.circle.fill", "Ya está instalada",
                                "Lo firmó el mismo desarrollador que \(app.nombre) y la firma es válida.")],
                enUso: .rutas(nombre: "El instalador de \(app.nombre)", raiz: url.path), dueno: app.nombre,
                nivel: .maximo, costes: [.descarga(bytes: datos.bytes)], cambioAnalizado: datos.cambio, instalador: datos)
        }
    }

    // MARK: - Restos de una pasada cortada

    private static let nombreResto = "Restos de una retirada interrumpida"

    static func esResto(_ el: Elemento) -> Bool {
        el.nombre == nombreResto && el.categoria == .desarrollo && el.accion == .borrar && el.riesgo == .seguro
            && !el.rutas.isEmpty && el.rutas.allSatisfy(RetiradaPorPartes.esResto)
    }

    static func restos() -> [Elemento] {
        let rutas = RetiradaPorPartes.restos()
        guard !rutas.isEmpty else { return [] }
        let medidas = rutas.map { medir($0.path) }
        let total = medidas.reduce(0) { $0 + $1.ocupa }, libre = medidas.reduce(0) { $0 + $1.libera }
        return [Elemento(nombre: nombreResto,
            detalle: "Carpetas que una pasada anterior de «Liberar al máximo» sacó de su sitio y no terminó de borrar.",
            consecuencia: "Nada. Ya no forman parte de ningún proyecto.",
            rutas: rutas, tamanosRutas: medidas.map(\.ocupa), tamano: total, liberable: libre, liberablesRutas: medidas.map(\.libera),
            retenido: total - libre, categoria: .desarrollo, riesgo: .seguro, seleccionado: true, dueno: "LimpiadorMac",
            comprimidosSinConfirmar: medidas.reduce(0) { $0 + $1.comprimido })]
    }

    typealias Medida = (ocupa: Int64, libera: Int64, comprimido: Int64)

    /// Lo que ocupa una entrada y lo que se recupera al retirarla entera. Los enlaces y las copias que no
    /// salen de ella cuentan una vez. Los que también están fuera, no. De lo comprimido por macOS no se sabe.
    static func medir(_ ruta: String) -> Medida {
        guard let rutaC = strdup(ruta) else { return (0, 0, 0) }
        defer { free(rutaC) }
        var argumentos: [UnsafeMutablePointer<CChar>?] = [rutaC, nil]
        guard let fts = fts_open(&argumentos, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return (0, 0, 0) }
        defer { fts_close(fts) }
        var ocupa: Int64 = 0, retenido: Int64 = 0, comprimido: Int64 = 0, referencias = [ReferenciaAPFS]()
        while let e = fts_read(fts) {
            let tipo = Int32(e.pointee.fts_info)
            guard ![FTS_DP, FTS_DNR, FTS_ERR, FTS_NS].contains(tipo) else { continue }
            let s = e.pointee.fts_statp.pointee, bloques = Int64(s.st_blocks) * 512
            guard tipo == FTS_F, bloques > 0 else {
                ocupa += bloques
                continue
            }
            ocupa += bloques / Int64(max(s.st_nlink, 1))
            let opaco = s.st_flags & UInt32(UF_COMPRESSED) != 0
            let suyo = ReferenciaAPFS.medir(s, ruta: String(cString: e.pointee.fts_path),
                                            info: opaco ? nil : Privado.consultar(e.pointee.fts_path), referencias: &referencias)
            retenido += suyo
            if opaco { comprimido += suyo }
        }
        return (ocupa, ocupa - retenido + GruposAPFS(referencias).credito([ruta], retenidos: [retenido]).porRuta[0], comprimido)
    }

    // MARK: - Limpieza

    /// Lo barato primero. Bun antes que las dependencias: si se detiene entre las dos,
    /// el proyecto sigue instalado. Electron necesita que sus dependencias ya no estén.
    static func orden(_ el: Elemento) -> Int {
        if CacheElectronAPFS.esCache(el) { return 4 }
        if esDependencias(el) { return 3 }
        if esBunCompleta(el) { return 2 }
        return esIntermedios(el) ? 1 : 0
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos,
                        montadas: () -> Set<String>? = AmpliacionDirecta.montadas) -> Bool {
        guard let datos = el.instalador else { return true }
        guard maximo, esInstalador(el), procesos.fiable, procesos.quienUsa(el) == nil, let abiertas = montadas()
        else { return false }
        return instalador(el.rutas[0], app: datos.app, montadas: abiertas) == datos
    }

    struct Resultado {
        var eliminadas: [(String, Int64)] = []
        var registro: [String] = []
        /// Por qué no salió todo. nil si se retiró entero.
        var aviso: String?
        var detenido = false
        var liberado: Int64 = 0
        /// Algo empezó a borrarse y no se pudo terminar.
        var aMedias = false
        /// El paquete «electron» ya no está en el proyecto, aunque otro se conservara.
        var sinElectron = false
    }

    private struct Partes {
        var rutas: [String]
        /// Las que quedan vacías al final, de dentro afuera. La última es la de la fila.
        var carpetas: [String] = []
        var ajenas = 0
        /// Rechazar lo que por su nombre parezca una app o datos de una sesión.
        var protegerApps = false
    }

    private static func partes(_ el: Elemento) -> Partes? {
        if esDependencias(el) || esElectron(el) || esGradle(el) || esResto(el) { return Partes(rutas: el.rutas.map(\.path)) }
        if esIntermedios(el) { return Partes(rutas: el.rutas.map(\.path), protegerApps: true) }
        if esBunCompleta(el) {
            let e = CacheBun.entradas(hasta: el.creadoParaAnalisis)
            return Partes(rutas: e?.rutas ?? [], carpetas: [CacheBun.raizGlobal], ajenas: e?.ajenas ?? 0)
        }
        guard esCacheExacta(el), el.rutas.count == 1, let raiz = el.rutas.first?.path else { return nil }
        func hijos(_ ruta: String) -> [String] { Rutas.hijos(URL(fileURLWithPath: ruta)).map(\.path).sorted() }
        if raiz == npx { return Partes(rutas: hijos(raiz), carpetas: [raiz], protegerApps: true) }
        if raiz == yarn {
            // v6/npm-<paquete>-<versión>-…: un paquete que se llame «history» no deja fuera a los demás.
            let versiones = hijos(raiz).filter { Rutas.esCarpeta(URL(fileURLWithPath: $0)) }
            return Partes(rutas: hijos(raiz).filter { !versiones.contains($0) } + versiones.flatMap(hijos),
                          carpetas: versiones + [raiz], protegerApps: true)
        }
        if raiz == homebrew {
            // Su carpeta «downloads» no son las descargas del usuario. Cada archivo pasa por la comprobación.
            let descargas = raiz + "/downloads"
            return Partes(rutas: hijos(raiz).filter { $0 != descargas } + hijos(descargas),
                          carpetas: [descargas, raiz], protegerApps: true)
        }
        if raiz == python {
            // Refleja la ruta de cada programa, con carpetas como «Python3.framework», y solo guarda .pyc.
            return Partes(rutas: soloCompilados(raiz) ? hijos(raiz) : [], carpetas: [raiz])
        }
        return nil
    }

    private static func soloCompilados(_ raiz: String) -> Bool {
        guard let recorrido = FileManager.default.enumerator(atPath: raiz) else { return false }
        var vistos = 0
        while let relativa = recorrido.nextObject() as? String {
            vistos += 1
            var s = stat()
            guard vistos <= 200_000, lstat(raiz + "/" + relativa, &s) == 0 else { return false }
            switch s.st_mode & S_IFMT {
            case S_IFDIR: continue
            case S_IFREG where relativa.hasSuffix(".pyc") || Rutas.nombre(relativa) == ".DS_Store": continue
            default: return false
            }
        }
        return true
    }

    /// Ensayo de solo lectura: las rutas que la comprobación final rechazaría ahora mismo.
    static func reparos(_ el: Elemento) -> (total: Int, rechazadas: [(ruta: String, motivo: String)]) {
        guard el.accion == .borrar else { return (0, []) }
        let propias = partes(el), plan = propias ?? Partes(rutas: el.rutas.map(\.path), protegerApps: true)
        guard !plan.rutas.isEmpty else { return (1, [(el.rutaPrincipal.path, "No encontré ninguna entrada que pudiera comprobar.")]) }
        return (plan.rutas.count, plan.rutas.compactMap { ruta in
            do {
                _ = try BorradoVerificado(URL(fileURLWithPath: ruta), analizado: Date(), protegerApps: plan.protegerApps,
                                          entera: propias != nil)
                return nil
            } catch {
                return (ruta, (error as? BorradoVerificado.Fallo)?.rawValue ?? error.localizedDescription)
            }
        })
    }

    /// Una sola entrada protegida conserva entera la ruta que la contiene. No mira fechas ni uso.
    private static func rechazada(_ ruta: String, protegerApps: Bool, entera: Bool, cancelado: () -> Bool) -> Bool {
        do {
            _ = try BorradoVerificado(URL(fileURLWithPath: ruta), analizado: .distantFuture, protegerApps: protegerApps,
                                      entera: entera, cancelado: cancelado)
            return false
        } catch {
            let fallo = error as? BorradoVerificado.Fallo
            return fallo == .protegida || fallo == .retirada || fallo == .incompleto
        }
    }

    /// La fila sin las rutas que la comprobación final rechazaría. nil si las rechazaría todas y la
    /// limpieza no haría nada. En lo que se retira por partes, se detiene en la primera que vale.
    static func sinReparos(_ el: Elemento, cancelado: () -> Bool = { false }) -> Elemento? {
        guard el.accion == .borrar, el.horasQuieto == nil, !el.rutas.isEmpty else { return el }
        let propias = partes(el), plan = propias ?? Partes(rutas: el.rutas.map(\.path), protegerApps: true)
        func fuera(_ ruta: String) -> Bool {
            // «turbo link» guarda ahí a qué equipo está enlazado el proyecto.
            Rutas.nombre(ruta) == ".turbo" && Rutas.existe(ruta + "/config.json")
                || rechazada(ruta, protegerApps: plan.protegerApps, entera: propias != nil, cancelado: cancelado)
        }
        guard esIntermedios(el) || rutasIndependientes(el) else { return plan.rutas.allSatisfy(fuera) ? nil : el }
        let rechazadas = Set(plan.rutas.filter(fuera))
        guard rechazadas.count < plan.rutas.count else { return nil }
        var resto = el
        resto.quedarse { !rechazadas.contains($0.path) }
        return resto
    }

    /// Cachés de varias carpetas que no dependen entre sí. Una que cambió no deja fuera a las demás.
    static func rutasIndependientes(_ el: Elemento) -> Bool {
        el.rutas.count > 1 && (CacheAplicacionesMaximo.admite(el) || esCacheExacta(el) || CacheTrasCierre.reconoce(el))
    }

    /// nil si la fila se retira con el recorrido normal, ruta por ruta.
    static func retirar(_ el: Elemento, enlaces: BorradoVerificado.EnlacesPropios = .init(), capturar: () -> Procesos,
                        cancelado: () -> Bool, progreso: (String) -> Void) -> Resultado? {
        guard let plan = partes(el) else { return nil }
        var r = Resultado()
        guard !plan.rutas.isEmpty else {
            r.aviso = "No encontré ninguna entrada que pudiera comprobar."
            return r
        }
        // Preguntar recorre todas las rutas de la fila. La respuesta solo cambia con otra captura.
        func consultar() -> Bool {
            let procesos = capturar()
            return procesos.fiable && procesos.quienUsa(el) == nil
        }
        var disponible = consultar(), leidos = Date()
        func libre() -> Bool {
            if Date().timeIntervalSince(leidos) > 3 {
                disponible = consultar()
                leidos = Date()
            }
            return disponible
        }
        // Mirar solo los archivos abiertos es rápido. Una lectura vale para los paquetes seguidos.
        var lectura = ArchivosAbiertos(), mirada = Date.distantPast
        func abierta(_ sitios: [String]) -> Bool {
            if Date().timeIntervalSince(mirada) > 0.25 {
                lectura = ArchivosAbiertos.ahora()
                mirada = Date()
            }
            return !lectura.leidos || sitios.contains { lectura.hayAbierto(dentroDe: $0) != nil }
        }
        var medidas = [Int: (ocupa: Int64, libera: Int64, comprimido: Int64)]()
        let balance = RetiradaPorPartes.ejecutar(plan.rutas, analizado: el.creadoParaAnalisis, protegerApps: plan.protegerApps,
            copias: Dictionary(grouping: el.copiasExigidas, by: \.de), enlaces: enlaces, cancelado: cancelado, sigueLibre: libre,
            abierta: abierta, avance: { n, total in
                if !plan.carpetas.isEmpty { medidas[n - 1] = medir(plan.rutas[n - 1]) }
                if n == 1 || n % 20 == 0 || n == total {
                    progreso("\(el.nombre) · \(Formato.numero(n)) de \(Formato.numero(total))")
                }
            })
        r.detenido = balance.parada == .cancelado
        r.aMedias = !balance.interrumpidas.isEmpty
        r.sinElectron = balance.retiradas.contains { plan.rutas[$0].hasSuffix("/node_modules/electron") }
        // Solo desaparece vacía. Es lo que hace el propio gestor al borrar su caché.
        let entera = plan.carpetas.map { rmdir($0) == 0 }.last ?? false
        let retiradas = balance.retiradas.sorted().map { (indice: $0, ruta: plan.rutas[$0]) }
        if let carpeta = plan.carpetas.last {
            // La fila solo conoce la carpeta entera. Cada entrada se midió justo antes de retirarla:
            // lo que se queda o ya no estaba no cuenta. La suma se anota en la primera ruta.
            let suyas = balance.retiradas.compactMap { medidas[$0] }
            // Al salir una de dos entradas enlazadas, la otra pasa a ocupar por las dos.
            let ocupaban = min(el.tamano, suyas.reduce(0) { $0 + $1.ocupa })
            for (n, ruta) in (entera ? [carpeta] : retiradas.map(\.ruta)).enumerated() {
                r.eliminadas.append((ruta, n == 0 ? suyas.reduce(0) { $0 + $1.libera } : 0))
                r.registro.append("eliminado\t\(n == 0 ? ocupaban : 0)\t\(ruta)")
            }
        } else {
            for (i, ruta) in retiradas {
                r.eliminadas.append((ruta, el.liberable(ruta: i)))
                r.registro.append("eliminado\t\(i < el.tamanosRutas.count ? el.tamanosRutas[i] : 0)\t\(ruta)")
            }
        }
        for i in balance.interrumpidas {
            r.registro.append("retirada parcial\t0\t\(i.ruta) (\(i.motivo.rawValue) Lo que queda está en \(i.resto))")
        }
        r.liberado = Totales.sinRepetir(r.eliminadas)
        var motivos = [String]()
        if let parada = balance.parada { motivos.append(parada.rawValue) }
        for (motivo, lista) in Dictionary(grouping: balance.conservadas, by: \.motivo).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            motivos.append("Se conservó \(Formato.listaCorta(lista.map { Rutas.nombre($0.ruta) }.sorted(), maximo: 3)). \(motivo.rawValue)")
        }
        if plan.ajenas > 0 {
            motivos.append(plan.ajenas == 1 ? "Se conservó una entrada que no reconozco."
                : "Se conservaron \(Formato.numero(plan.ajenas)) entradas que no reconozco.")
        }
        motivos += balance.pendientes
        // Lo que ya no estaba al llegar no lo retiró esta limpieza.
        if balance.ausentes > 0 && !entera { motivos.append("No se pudieron localizar \(balance.ausentes) rutas del análisis.") }
        if motivos.isEmpty && !entera && !plan.carpetas.isEmpty {
            motivos.append("La carpeta se queda porque apareció algo nuevo mientras se vaciaba.")
        }
        guard !motivos.isEmpty else { return r }
        r.aviso = (retiradas.isEmpty ? "" : "Se retiraron \(Formato.numero(retiradas.count)) de \(Formato.numero(plan.rutas.count)) entradas. ")
            + motivos.joined(separator: " ")
        return r
    }
}
