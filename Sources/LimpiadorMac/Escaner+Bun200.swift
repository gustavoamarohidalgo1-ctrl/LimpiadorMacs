import Darwin
import Foundation

extension Elemento {
    /// La preferencia de conservar las instalaciones se aplica también cuando
    /// no hay grupos compartidos aptos para compresión.
    var retiraDependenciasNode: Bool {
        guard accion == .borrar || enPapeleraMaximo else { return false }
        return rutas.contains { $0.standardizedFileURL.pathComponents.contains { $0.lowercased() == "node_modules" } }
    }
}

extension Escaner {
    /// Todas las instalaciones que pueden estar hechas de enlaces a la caché de Bun,
    /// estén en un proyecto, en una carpeta oculta o en los datos de una aplicación.
    private static func instalaciones(_ indice: Indice) -> [String] {
        let proyectos = indice.artefactos.filter { $0.tipo == .node }.map(\.ruta)
        return Set(proyectos + indice.modulosNode).filter { !$0.hasPrefix(CacheBun.raizGlobal + "/") }.sorted()
    }

    func cachesBunMaximo(_ c: Contexto) -> [Elemento] {
        let modulos = Self.instalaciones(c.indice)
        // La caché global puede contener una app o una herramienta junto a
        // descargas independientes. No ofrecer su raíz ni solapar dos reglas.
        let global = Rutas.enHome(".bun/install/cache").path
        let candidatos = c.indice.carpetas.compactMap { ruta, info -> String? in
            guard ruta.hasPrefix(global + "/"), ruta.hasSuffix("@@@1"),
                  info.bytes - info.compartido >= minimo, !c.indice.conEntradasProtegidas.contains(ruta),
                  !c.indice.tieneSinLeer(ruta) else { return nil }
            return ruta
        }
        let paquetes = CacheBun.paquetes(candidatos, modulos: modulos, procesos: c.procesos)
        let locales: [Elemento] = c.indice.carpetas.keys.filter(CacheBun.esRuta).sorted().compactMap { ruta in
            guard let info = c.indice.info(ruta), info.bytes >= minimo,
                  !c.indice.conEntradasProtegidas.contains(ruta), !c.indice.tieneSinLeer(ruta) else { return nil }
            let url = URL(fileURLWithPath: ruta)
            if ruta == global {
                // Formatos antiguos sin paquetes versionados. Solo se informa
                // del tamaño en el análisis, sin habilitar una retirada global.
                guard paquetes.isEmpty, let nombres = try? FileManager.default.contentsOfDirectory(atPath: ruta),
                      nombres.allSatisfy({ !$0.contains("@") }) else { return nil }
                return Elemento(nombre: "Caché de Bun", detalle: "Formato de caché sin versiones verificables.",
                                consecuencia: "Se conserva la carpeta completa.", rutas: [url],
                                categoria: .desarrollo, riesgo: .seguro, nivel: .nunca)
            }
            let sensibles = c.indice.sensibles(dentro: [url]).map(\.ruta)
            guard let el = CacheBun.elemento(ruta, modulos: modulos, sensibles: sensibles,
                                            bytes: info.bytes, ultimo: info.masReciente) else { return nil }
            c.memoria.copias.formUnion(el.copiasExigidas.map(\.de))
            return el
        }
        return paquetes + locales
    }

    /// La descarga entera de Bun no figura en el análisis ni en «Limpiar». Se prepara
    /// aquí para medir lo que comparte con las dependencias. Solo puede ofrecerla la
    /// vista previa de «Liberar al máximo», con su casilla.
    func reservaDirecta(_ c: Contexto) -> [Elemento] {
        let ruta = CacheBun.raizGlobal
        guard let info = c.indice.info(ruta), info.bytes >= minimo, !c.indice.tieneSinLeer(ruta) else { return [] }
        guard var el = CacheBun.completa(modulos: Self.instalaciones(c.indice), bytes: info.bytes, ultimo: info.masReciente) else { return [] }
        // Los certificados de ejemplo de un paquete público vuelven con el paquete.
        // Fuera de una entrada reconocida siguen impidiendo ofrecer la caché.
        let sensibles = c.indice.sensibles(dentro: el.rutas).map(\.ruta)
        guard CacheBun.dentroDePaquetes(sensibles) else { return [] }
        c.memoria.copias.formUnion(sensibles)
        medir(&el, c)
        Evaluador.evaluar(&el, c)
        // Lo que no comparte con nadie ya compensa por sí solo. Conservar las dependencias
        // no debe dejarla fuera: únicamente deja de sumar los bloques compartidos.
        if el.bytesLiberables >= minimo { el.soloEnConjuntoAPFS = false }
        return el.riesgo == .seguro && el.marcable && el.soloAvisosDeUso ? [el] : []
    }
}

enum CacheBun {
    struct Verificacion: Hashable, Sendable {
        fileprivate let ruta: String
        fileprivate let proyecto: String?
        fileprivate let modulos: [String]
        fileprivate let copias: [CopiaExigida]
        fileprivate var paquete: PaqueteCacheBun? = nil
        /// Toda la descarga, entrada por entrada. Es lo mismo que «bun pm cache rm».
        fileprivate var completa = false
    }

    private static let global = Rutas.enHome(".bun/install/cache").path
    static var raizGlobal: String { global }
    private static let uso = EnUso.programas(nombre: "Bun", ejecutables: ["bun", "bunx", "bun-debug"])

    /// No se buscan carpetas de nombre parecido a lo largo de todo el disco.
    /// Debe haber una estructura local conocida y marcadores de instalación.
    static func raizLocal(_ ruta: String) -> String? {
        let raiz: String
        if ruta.hasSuffix("/.bun/install/cache") {
            raiz = String(ruta.dropLast("/.bun/install/cache".count))
        } else if ruta.hasSuffix("/bun-cache") {
            let padre = Rutas.padre(ruta)
            let salida = padre.hasSuffix("/.openbot-build") ? padre : Rutas.padre(padre)
            guard salida.hasSuffix("/.openbot-build") else { return nil }
            raiz = Rutas.padre(salida)
        } else { return nil }
        guard raiz.hasPrefix(Rutas.home.path + "/"), !Evaluador.pareceRespaldo(raiz),
              !raiz.hasPrefix(Rutas.home.path + "/Library/"),
              !raiz.split(separator: "/").contains(where: { $0 == "node_modules" || $0 == ".git" || $0.hasSuffix(".app") })
        else { return nil }
        return raiz
    }

    static func esRuta(_ ruta: String) -> Bool { ruta == global || raizLocal(ruta) != nil }

    static func contieneCache(_ salida: String) -> Bool {
        let gestor = FileManager.default
        if gestor.fileExists(atPath: salida + "/bun-cache") { return true }
        guard let hijos = try? gestor.contentsOfDirectory(atPath: salida) else { return true }
        return hijos.contains { gestor.fileExists(atPath: salida + "/" + $0 + "/bun-cache") }
    }

    private static func propio(_ ruta: String, tipo: mode_t, hasta: Date) -> Bool {
        var s = stat()
        guard lstat(ruta, &s) == 0, s.st_mode & S_IFMT == tipo, s.st_uid == getuid(),
              s.st_flags & UInt32(SF_DATALESS | SF_IMMUTABLE | UF_IMMUTABLE) == 0,
              tipo != S_IFREG || (s.st_nlink == 1 && s.st_size > 0) else { return false }
        let t = s.st_ctimespec
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 <= hasta.timeIntervalSince1970
    }

    /// Las entradas con el formato que escribe Bun: primero los índices, que solo
    /// contienen enlaces, después los paquetes y por último los manifiestos. Lo que no
    /// se reconoce no figura en ninguna lista, así que nunca se retira.
    static func entradas(_ cache: String = global, hasta: Date = .distantFuture)
        -> (rutas: [String], paquetes: Int, ajenas: Int)? {
        guard let hijos = try? FileManager.default.contentsOfDirectory(atPath: cache), hijos.count < 50_000 else { return nil }
        func esPaquete(_ p: String, _ nombre: String) -> Bool {
            nombre.contains("@@@1") && propio(p, tipo: S_IFDIR, hasta: hasta)
                && propio(p + "/package.json", tipo: S_IFREG, hasta: hasta)
        }
        func esIndice(_ p: String, _ nombre: String) -> Bool {
            guard !nombre.contains("@"), propio(p, tipo: S_IFDIR, hasta: hasta),
                  let enlaces = try? FileManager.default.contentsOfDirectory(atPath: p) else { return false }
            return enlaces.allSatisfy { propio(p + "/" + $0, tipo: S_IFLNK, hasta: hasta) }
        }
        var indices = [String](), paquetes = [String](), manifiestos = [String]()
        var cantidad = 0, ajenas = 0
        for nombre in hijos.sorted() {
            let p = cache + "/" + nombre
            if nombre.range(of: #"^[0-9a-f]{1,16}(-[0-9a-f]{1,16})?\.npm\z"#, options: .regularExpression) != nil,
               propio(p, tipo: S_IFREG, hasta: hasta) {
                manifiestos.append(p)
            } else if nombre.hasPrefix(".") {
                ajenas += 1
            } else if esPaquete(p, nombre) {
                paquetes.append(p)
                cantidad += 1
            } else if nombre.hasPrefix("@"), !nombre.dropFirst().contains("@"), propio(p, tipo: S_IFDIR, hasta: hasta),
                      let ambito = try? FileManager.default.contentsOfDirectory(atPath: p), !ambito.isEmpty,
                      ambito.allSatisfy({ !$0.hasPrefix(".") && (esPaquete(p + "/" + $0, $0) || esIndice(p + "/" + $0, $0)) }) {
                // Un ámbito sale entero, con sus índices y sus paquetes.
                paquetes.append(p)
                cantidad += ambito.filter { $0.contains("@@@1") }.count
            } else if esIndice(p, nombre) {
                indices.append(p)
            } else {
                ajenas += 1
            }
        }
        return (indices + paquetes + manifiestos, cantidad, ajenas)
    }

    /// `<paquete>@<versión>@@@1/…`, con o sin ámbito.
    static func dentroDePaquetes(_ rutas: [String]) -> Bool {
        rutas.allSatisfy { ruta in
            guard ruta.hasPrefix(global + "/") else { return false }
            let partes = ruta.dropFirst(global.count + 1).split(separator: "/")
            let i = partes.first?.hasPrefix("@") == true && partes.first?.contains("@@@1") == false ? 1 : 0
            return partes.count > i + 1 && partes[i].contains("@@@1")
        }
    }

    static func esCompleta(_ el: Elemento) -> Bool { el.verificacionBun?.completa == true }
    static func esPaquete(_ el: Elemento) -> Bool { el.verificacionBun?.paquete != nil }

    /// Ningún proyecto ni programa de Bun puede depender de un enlace a la caché.
    /// Una instalación normal en macOS son clones: siguen intactos sin ella.
    private static func sinDependientes(_ cache: String, modulos: [String]) -> Bool {
        let bun = Rutas.padre(Rutas.padre(cache))
        return (modulos + [bun + "/bin", bun + "/install/global"]).allSatisfy { dir in
            var s = stat()
            if lstat(dir, &s) != 0 { return errno == ENOENT }
            return s.st_mode & S_IFMT == S_IFDIR && Rutas.real(URL(fileURLWithPath: dir)) == dir
                && independiente(dir, de: cache)
        }
    }

    private static func completaValida(_ v: Verificacion, hasta: Date) -> Bool {
        let url = URL(fileURLWithPath: v.ruta)
        guard v.ruta == global, propio(global, tipo: S_IFDIR, hasta: hasta), Rutas.real(url) == global,
              Seguridad.sePuedeBorrar(url), let contenido = entradas(hasta: hasta), contenido.paquetes > 0 else { return false }
        return sinDependientes(global, modulos: v.modulos)
    }

    static func completa(modulos: [String], bytes: Int64, ultimo: Int) -> Elemento? {
        var v = Verificacion(ruta: global, proyecto: nil, modulos: modulos, copias: [])
        v.completa = true
        guard ultimo > 0, completaValida(v, hasta: .distantFuture), let contenido = entradas() else { return nil }
        let fecha = Date(timeIntervalSince1970: TimeInterval(ultimo))
        let aparte = contenido.ajenas == 0 ? "" : contenido.ajenas == 1
            ? " Se conserva una entrada que no reconozco." : " Se conservan \(contenido.ajenas) entradas que no reconozco."
        return Elemento(nombre: "Caché completa de Bun",
                        detalle: "\(Formato.numero(contenido.paquetes)) paquetes descargados que Bun copia al instalar." + aparte,
                        consecuencia: "Bun los vuelve a descargar con «bun install». Se conservan Bun, sus programas globales y tus proyectos.",
                        rutas: [URL(fileURLWithPath: global)], ultimoUso: fecha, categoria: .desarrollo,
                        riesgo: .seguro, seleccionado: true, enUso: uso, dueno: "Bun", nivel: .maximo,
                        costes: [.descarga(bytes: bytes)], cambioAnalizado: fecha, verificacionBun: v)
    }

    private static func almacenLocal(_ cache: String, proyecto: String, hasta: Date) -> Bool {
        guard propio(proyecto + "/package.json", tipo: S_IFREG, hasta: hasta),
              ["bun.lock", "bun.lockb"].contains(where: { propio(proyecto + "/" + $0, tipo: S_IFREG, hasta: hasta) })
        else { return false }

        // Bun guarda índices de versiones con enlaces y los paquetes en
        // nombre@versión@@@1. También puede incluir el registro y parches.
        var cantidad = 0
        func comprobar(_ raiz: String, ambito: Bool) -> Bool {
            guard let hijos = try? FileManager.default.contentsOfDirectory(atPath: raiz),
                  hijos.count < 50_000 else { return false }
            for nombre in hijos {
                let p = raiz + "/" + nombre
                if !ambito && nombre.hasSuffix(".npm") && nombre.range(
                    of: #"^[0-9a-f]{1,16}(-[0-9a-f]{1,16})?\.npm\z"#, options: .regularExpression) != nil {
                    guard propio(p, tipo: S_IFREG, hasta: hasta) else { return false }
                    continue
                }
                guard !nombre.hasPrefix("."), propio(p, tipo: S_IFDIR, hasta: hasta) else { return false }
                if nombre.hasPrefix("@") && !ambito {
                    guard comprobar(p, ambito: true) else { return false }
                } else if nombre.contains("@") {
                    guard nombre.contains("@@@1"), propio(p + "/package.json", tipo: S_IFREG, hasta: hasta)
                    else { return false }
                    cantidad += 1
                } else {
                    guard let links = try? FileManager.default.contentsOfDirectory(atPath: p),
                          links.allSatisfy({ propio(p + "/" + $0, tipo: S_IFLNK, hasta: hasta) }) else { return false }
                }
            }
            return true
        }
        return comprobar(cache, ambito: false) && cantidad > 0
    }

    /// El índice sigue identificando certificados. Solo puede retirarse una
    /// muestra del paquete si la instalación conserva su copia byte por byte.
    private static func copia(_ ruta: String, cache: String, proyecto: String) -> CopiaExigida? {
        guard ruta.hasPrefix(cache + "/"), ["pem", "key"].contains((ruta as NSString).pathExtension.lowercased())
        else { return nil }
        var partes = ruta.dropFirst(cache.count + 1).split(separator: "/").map(String.init)
        let i = partes.first?.hasPrefix("@") == true ? 1 : 0
        guard partes.count > i + 1, partes[i].contains("@@@1"), let separador = partes[i].firstIndex(of: "@"),
              separador > partes[i].startIndex else { return nil }
        partes[i] = String(partes[i][..<separador])
        let destino = proyecto + "/node_modules/" + partes.joined(separator: "/")
        guard Rutas.real(URL(fileURLWithPath: ruta)) == ruta, Rutas.real(URL(fileURLWithPath: destino)) == destino,
              propio(ruta, tipo: S_IFREG, hasta: .distantFuture), propio(destino, tipo: S_IFREG, hasta: .distantFuture),
              let estado = Compresor.EstadoArchivo(ruta: ruta), estado.tamano <= 1_000_000,
              let huella = Huella.sha256(URL(fileURLWithPath: ruta)) else { return nil }
        let copia = CopiaExigida(ruta: destino, de: ruta, tamano: estado.tamano, huella: huella)
        return copia.sigueIgual ? copia : nil
    }

    /// No seguir enlaces del proyecto, ni las referencias internas de la propia
    /// caché. Se comprueban los destinos directos, relativos y encadenados.
    private static func independiente(_ raiz: String, de cache: String, indice: Bool = false) -> Bool {
        guard let base = strdup(raiz) else { return false }
        defer { free(base) }
        var args: [UnsafeMutablePointer<CChar>?] = [base, nil]
        guard let fts = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return false }
        defer { fts_close(fts) }
        let clave = cache.lowercased()
        func apunta(_ ruta: String) -> Bool {
            let p = ruta.lowercased()
            return p == clave || p.hasPrefix(clave + "/")
        }
        while true {
            errno = 0
            guard let e = fts_read(fts) else { return errno == 0 }
            switch Int32(e.pointee.fts_info) {
            case FTS_D:
                if !indice && String(cString: e.pointee.fts_path) == cache { fts_set(fts, e, FTS_SKIP) }
            case FTS_SL, FTS_SLNONE:
                let p = String(cString: e.pointee.fts_path)
                guard let destino = try? FileManager.default.destinationOfSymbolicLink(atPath: p) else { return false }
                if indice {
                    // Un segundo alias, incluso desde un paquete que se conserva,
                    // impediría retirar el destino sin dejar referencias rotas.
                    let partes = p.dropFirst(cache.count + 1).split(separator: "/")
                    guard partes.count == 2 || (partes.count == 3 && partes[0].hasPrefix("@")),
                          destino == Rutas.padre(p) + "@" + Rutas.nombre(p),
                          Rutas.real(URL(fileURLWithPath: p)) == destino else { return false }
                    continue
                }
                let url = URL(fileURLWithPath: destino.hasPrefix("/") ? destino : Rutas.padre(p) + "/" + destino)
                if apunta(url.standardizedFileURL.path) || apunta(Rutas.real(url)) { return false }
            case FTS_ERR, FTS_NS, FTS_DNR, FTS_DC: return false
            default: break
            }
        }
    }

    private static func independienteGlobal(_ cache: String, modulos: [String]) -> Bool {
        let bun = Rutas.padre(Rutas.padre(cache))
        for dir in modulos + [bun + "/bin", bun + "/install/global"] {
            var s = stat()
            if lstat(dir, &s) != 0 && errno == ENOENT { continue }
            guard s.st_mode & S_IFMT == S_IFDIR, Rutas.real(URL(fileURLWithPath: dir)) == dir,
                  independiente(dir, de: cache) else { return false }
        }
        return independiente(cache, de: cache, indice: true)
    }

    static func paquetes(_ rutas: [String], modulos: [String], procesos: Procesos,
                         casa: URL = Rutas.home, ahora: Date = Date()) -> [Elemento] {
        let cache = casa.appendingPathComponent(".bun/install/cache").path
        guard !rutas.isEmpty, procesos.fiable, procesos.abiertos.leidos,
              procesos.quienUsa(uso) == nil, procesos.usando(cache) == nil,
              propio(cache, tipo: S_IFDIR, hasta: ahora), Rutas.real(URL(fileURLWithPath: cache)) == cache,
              independienteGlobal(cache, modulos: modulos) else { return [] }
        let hasta = ahora.addingTimeInterval(-Escaner.esperaProyecto)
        return Set(rutas).sorted().compactMap { ruta in
            guard let paquete = PaqueteCacheBun(cache: cache, ruta: ruta, hasta: hasta) else { return nil }
            let v = Verificacion(ruta: ruta, proyecto: nil, modulos: modulos, copias: [], paquete: paquete)
            return Elemento(nombre: "Caché de Bun · " + paquete.nombre,
                            detalle: "Descarga de Bun y enlace de esa versión en su índice local.",
                            consecuencia: "Bun podrá descargarla de nuevo. Se conservan las instalaciones y los proyectos.",
                            rutas: paquete.rutas.map { URL(fileURLWithPath: $0) }, tamanosRutas: [0, paquete.bytes],
                            tamano: paquete.bytes, ultimoUso: paquete.ultimo, categoria: .desarrollo, riesgo: .seguro,
                            seleccionado: true, enUso: uso, dueno: "Bun", nivel: .maximo,
                            costes: [.descarga(bytes: paquete.bytes)], cambioAnalizado: paquete.ultimo, verificacionBun: v)
        }
    }

    private static func valida(_ v: Verificacion, hasta: Date) -> Bool {
        let ruta = v.ruta
        let url = URL(fileURLWithPath: ruta)
        guard propio(ruta, tipo: S_IFDIR, hasta: hasta), Rutas.real(url) == ruta, Seguridad.sePuedeBorrar(url)
        else { return false }
        if let raiz = v.proyecto {
            guard raizLocal(ruta) == raiz, almacenLocal(ruta, proyecto: raiz, hasta: hasta),
                  independiente(raiz, de: ruta) else { return false }
        } else { return false }
        return v.copias.allSatisfy { $0.sigueIgual && Rutas.real(URL(fileURLWithPath: $0.ruta)) == $0.ruta }
    }

    static func elemento(_ ruta: String, modulos: [String], sensibles: [String], bytes: Int64, ultimo: Int) -> Elemento? {
        guard ruta != global, esRuta(ruta) else { return nil }
        let raiz = raizLocal(ruta)
        let copias = sensibles.compactMap { p in raiz.flatMap { copia(p, cache: ruta, proyecto: $0) } }
        guard copias.count == sensibles.count else { return nil }
        let v = Verificacion(ruta: ruta, proyecto: raiz, modulos: raiz == nil ? modulos : [], copias: copias)
        guard valida(v, hasta: .distantFuture) else { return nil }
        let fecha = Date(timeIntervalSince1970: TimeInterval(ultimo))
        return Elemento(nombre: raiz.map { "Caché local de Bun · " + Rutas.nombre($0) } ?? "Caché de Bun",
                        detalle: "Paquetes descargados por Bun. Se descuentan los bloques que comparten con las instalaciones.",
                        consecuencia: "Se conserva node_modules. Bun puede volver a descargar los paquetes al instalar o actualizar.",
                        rutas: [URL(fileURLWithPath: ruta)], ultimoUso: fecha, categoria: .desarrollo,
                        riesgo: .seguro, seleccionado: true, enUso: uso, dueno: "Bun",
                        nivel: raiz == nil ? .normal : .maximo, costes: [.descarga(bytes: bytes)],
                        cambioAnalizado: fecha, copiasExigidas: copias, verificacionBun: v)
    }

    static func reconoce(_ el: Elemento) -> Bool {
        el.verificacionBun != nil || (el.accion == .borrar && el.rutas.contains { esRuta($0.path) })
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos) -> Bool {
        guard reconoce(el) else { return true }
        guard let v = el.verificacionBun, el.accion == .borrar, el.categoria == .desarrollo,
              el.rutas.map(\.path) == (v.paquete?.rutas ?? [v.ruta]), el.copiasExigidas == v.copias, el.enUso == uso,
              el.cambioAnalizado != nil, procesos.fiable, procesos.quienUsa(el) == nil,
              procesos.usando(v.ruta) == nil else { return false }
        if let paquete = v.paquete {
            return maximo && el.nivel == .maximo && el.riesgo == .seguro && el.marcable && !el.desmarcadoAMano
                && el.horasQuieto == nil && el.cambioAnalizado == paquete.ultimo
                && procesos.abiertos.leidos && procesos.usando(paquete.cache) == nil
                && independienteGlobal(paquete.cache, modulos: v.modulos)
                && PaqueteCacheBun(cache: paquete.cache, ruta: v.ruta, hasta: el.creadoParaAnalisis) == paquete
        }
        if v.completa {
            // La espera se cuenta hasta el análisis. `cambioAnalizado` detecta lo posterior.
            guard maximo, el.nivel == .maximo, el.riesgo == .seguro, el.marcable, !el.desmarcadoAMano,
                  el.horasQuieto == nil, let cambio = el.cambioAnalizado, procesos.abiertos.leidos,
                  el.creadoParaAnalisis.timeIntervalSince(cambio) >= Escaner.esperaProyecto else { return false }
            return completaValida(v, hasta: el.creadoParaAnalisis)
        }
        if let raiz = v.proyecto {
            guard maximo, el.nivel == .maximo, el.riesgo == .seguro, el.marcable,
                  procesos.quienUsa(.proyecto(nombre: "Bun", raiz: raiz)) == nil else { return false }
        }
        return valida(v, hasta: el.creadoParaAnalisis)
    }
}
