import CryptoKit
import Darwin
import Foundation

/// Cada carpeta es independiente. Ninguna regla genérica puede ampliar
/// su alcance, ni siquiera si los archivos de una de ellas cambian de formato.
enum CachesGraficas {
    private struct Ubicacion {
        let app: String
        let relativa: String
        let qml: Bool
        let ejecutables: Set<String>
        var particion: Bool { relativa.contains("/Partitions/") }
        var simple: Bool { relativa.hasSuffix("/Cache_Data") || relativa.contains("/Code Cache/") }
        var nombre: String {
            let tipo = simple ? "Caché de disco" : "Caché gráfica"
            return "\(tipo) de \(app) · \(Rutas.nombre(relativa))"
        }
        var uso: EnUso {
            guard particion else { return .programas(nombre: app, ejecutables: ejecutables) }
            let claves = app == "Codex" ? ["com.openai.codex", "com.openai.chat"] : ["com.google.antigravity"]
            return .app(nombre: app, claves: claves + [app])
        }
    }

    private static let ubicaciones: [Ubicacion] = {
        var lista = [Ubicacion]()
        for app in ["Command Code", "Electron"] {
            for tipo in ["GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"] {
                lista.append(Ubicacion(app: app, relativa: "Library/Application Support/\(app)/\(tipo)",
                                       qml: false, ejecutables: [app.lowercased(), app.lowercased() + " helper", "electron"]))
            }
        }
        lista.append(Ubicacion(app: "BlueStacks Air", relativa: "Library/Caches/BlueStacks Air multi-instance manager/qmlcache",
                               qml: true, ejecutables: ["bluestacks", "bluestacks air", "bluestacks air multi-instance manager"]))
        return lista
    }()

    private static let raices = ["Antigravity": "Library/Application Support/Antigravity/Partitions",
                                 "Codex": "Library/Application Support/Codex/Default/Partitions"]
    private static let graficas = ["GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]
    private static let disco = ["Cache/Cache_Data", "Code Cache/js", "Code Cache/wasm"]
    private static let reservadas = ReservasMaximo(raices: (ubicaciones.map(\.relativa) + Array(raices.values))
        .map { Rutas.enHome($0).path })
    static func afecta(_ url: URL) -> Bool { reservadas.afecta(url.standardizedFileURL.path) }

    /// Solo las particiones de navegador conocidas y sus hojas de caché.
    /// Quedan fuera los datos de sitios, extensiones, historiales y precargas de Electron.
    private static func particion(_ app: String, _ id: String, _ hoja: String) -> Ubicacion? {
        guard let raiz = raices[app], graficas.contains(hoja) || (app == "Antigravity" && disco.contains(hoja))
        else { return nil }
        if app == "Codex" {
            guard id == "codex-browser-app" else { return nil }
        } else {
            guard id.range(of: #"^hub-browser-(?:anonymous|[a-f0-9]{8})\z"#, options: .regularExpression) != nil
            else { return nil }
        }
        return Ubicacion(app: app, relativa: raiz + "/" + id + "/" + hoja, qml: false, ejecutables: [])
    }

    private static func ubicacion(_ ruta: URL, casa: URL) -> Ubicacion? {
        if let u = ubicaciones.first(where: { casa.appendingPathComponent($0.relativa).path == ruta.path }) {
            return u
        }
        for (app, raiz) in raices {
            let prefijo = casa.appendingPathComponent(raiz).path + "/"
            guard ruta.path.hasPrefix(prefijo) else { continue }
            let partes = ruta.path.dropFirst(prefijo.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard partes.count == 2 else { return nil }
            return particion(app, String(partes[0]), String(partes[1]))
        }
        return nil
    }
    static func reconoce(_ el: Elemento) -> Bool {
        guard el.huellaGrafica?.count == 32, el.accion == .borrar, el.categoria == .cachesApps,
              el.nivel == .maximo, el.rutas.count == 1, el.horasQuieto == nil else { return false }
        guard let sitio = ubicacion(el.rutas[0], casa: Rutas.home) else { return false }
        return sitio.nombre == el.nombre && sitio.uso == el.enUso
    }

    private static func validaCabecera(_ ruta: String, nombre: String, estado: stat, qml: Bool) -> Bool {
        let fd = open(ruta, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var s = stat()
        var bytes = [UInt8](repeating: 0, count: 12)
        guard read(fd, &bytes, bytes.count) == bytes.count, fstat(fd, &s) == 0,
              Compresor.EstadoArchivo(s).sinCambios(desde: .init(estado)) else { return false }
        if qml {
            return nombre.range(of: #"^[0-9a-f]{40}\.qmlc\z"#, options: .regularExpression) != nil
                && bytes == Array("qv4cdata".utf8) + [0x3f, 0, 0, 0]
        }
        if nombre == "index" {
            return estado.st_size == 262_512 && bytes.starts(with: [0xc3, 0xca, 0x03, 0xc1, 0, 0, 3, 0])
        }
        guard let n = nombre.last?.wholeNumberValue, n < 4 else { return false }
        return estado.st_size >= 8192 && bytes == [0xc3, 0xca, 0x04, 0xc1, 0, 0, 2, 0, UInt8(n), 0, 0, 0]
    }

    private static func inspeccionar(_ sitio: Ubicacion, casa: URL, procesos p: Procesos, limite: Date,
                                     previa: Bool = false) -> Elemento? {
        let u = casa.appendingPathComponent(sitio.relativa)
        guard p.fiable, p.abiertos.leidos,
              CachesMaximo200.directorio(u), Seguridad.sePuedeBorrar(u),
              let disco = Compresor.EstadoArchivo(ruta: casa.path)?.dispositivo else { return nil }
        // Una app abierta solo puede figurar en el plan de cierres ya autorizado.
        // Al ejecutar hay que confirmar su salida y comprobar de nuevo toda la partición.
        let activa = p.quienUsa(sitio.uso) != nil
        if previa && sitio.particion && activa {
            guard p.usando(u.path) == nil else { return nil }
        } else {
            let padre = sitio.simple ? u.deletingLastPathComponent().deletingLastPathComponent() : u.deletingLastPathComponent()
            guard !activa, p.appAbierta([sitio.app]) == nil, p.usando(padre.path) == nil,
                  !p.programas.contains(where: { $0.ruta.lowercased().contains("/" + sitio.app.lowercased() + ".app/") })
            else { return nil }
        }
        if sitio.particion {
            var padre = u.deletingLastPathComponent()
            while padre.path != casa.path {
                var st = stat()
                guard padre.path.hasPrefix(casa.path + "/"), lstat(padre.path, &st) == 0,
                      st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_dev == disco,
                      st.st_mode & 0o6022 == 0, st.st_flags & Clonador.banderasProhibidas == 0 else { return nil }
                padre.deleteLastPathComponent()
            }
        }
        func estado(_ ruta: String, tipo: mode_t) -> stat? {
            var s = stat()
            func fecha(_ t: timespec) -> TimeInterval { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
            guard lstat(ruta, &s) == 0, s.st_uid == getuid(), s.st_dev == disco, s.st_mode & S_IFMT == tipo,
                  s.st_mode & 0o6022 == 0, s.st_flags & Clonador.banderasProhibidas == 0,
                  max(fecha(s.st_mtimespec), fecha(s.st_ctimespec)) <= limite.timeIntervalSince1970 else { return nil }
            return s
        }
        guard let inicial = estado(u.path, tipo: S_IFDIR),
              let lista = try? FileManager.default.contentsOfDirectory(atPath: u.path),
              !lista.isEmpty, lista.count <= 2048,
              sitio.qml || sitio.simple || Set(lista) == ["index", "data_0", "data_1", "data_2", "data_3"] else { return nil }
        var firma = SHA256()
        firma.update(data: OportunidadesMaximo.identidad(u.path, inicial))
        var asignado: Int64 = 0, privado: Int64 = 0
        func agregar(_ ruta: String, comprobar: (stat) -> Bool) -> Bool {
            guard let s = estado(ruta, tipo: S_IFREG), s.st_nlink == 1, s.st_mode & 0o111 == 0,
                  s.st_flags & UInt32(UF_COMPRESSED) == 0, s.st_blocks > 0,
                  s.st_size <= 16_777_216, comprobar(s), let bloques = Privado.consultar(ruta)
            else { return false }
            let bytes = Int64(s.st_blocks) * 512
            asignado += bytes
            privado += min(bytes, max(0, bloques.privado))
            firma.update(data: OportunidadesMaximo.identidad(ruta, s))
            return true
        }
        if sitio.simple {
            let marca = u.path + "/index", carpeta = u.path + "/index-dir", indice = carpeta + "/the-real-index"
            guard lista.contains("index"), lista.contains("index-dir"),
                  let dir = estado(carpeta, tipo: S_IFDIR),
                  (try? FileManager.default.contentsOfDirectory(atPath: carpeta)) == ["the-real-index"],
                  agregar(marca, comprobar: { $0.st_size == 24 }), agregar(indice, comprobar: { $0.st_size >= 48 }),
                  let claves = CompresionWebMaximo.clavesScript(marca: marca, indice: indice)
            else { return nil }
            firma.update(data: OportunidadesMaximo.identidad(carpeta, dir))
            var primarias = Set<UInt64>()
            for nombre in lista.sorted() where nombre != "index" && nombre != "index-dir" {
                let ruta = u.path + "/" + nombre
                guard let clave = UInt64(nombre.prefix(16), radix: 16), claves.contains(clave),
                      agregar(ruta, comprobar: {
                        CompresionWebMaximo.entradaCerrada(ruta, estado: .init($0), minimo: 48)
                      }) else { return nil }
                if nombre.hasSuffix("_0") { primarias.insert(clave) }
            }
            guard !primarias.isEmpty, primarias == claves else { return nil }
        } else {
            for nombre in lista.sorted() {
                let ruta = u.path + "/" + nombre
                guard agregar(ruta, comprobar: {
                    $0.st_size >= 128 && validaCabecera(ruta, nombre: nombre, estado: $0, qml: sitio.qml)
                }) else { return nil }
            }
        }
        guard privado > 0, let final = estado(u.path, tipo: S_IFDIR),
              Compresor.EstadoArchivo(final).sinCambios(desde: .init(inicial)) else { return nil }
        return Elemento(nombre: sitio.nombre, detalle: "Solo archivos de caché con formato reconocido y al menos un día sin cambios.",
                        consecuencia: "La aplicación puede volver a generar la caché al iniciarse.",
                        rutas: [u], tamanosRutas: [asignado], tamano: asignado, liberable: privado,
                        liberablesRutas: [privado], retenido: asignado - privado, categoria: .cachesApps, riesgo: .seguro,
                        seleccionado: true, enUso: sitio.uso, dueno: sitio.app, nivel: .maximo, siempreVisible: true,
                        huellaGrafica: Data(firma.finalize()))
    }

    static func candidatos(casa: URL = Rutas.home, procesos: Procesos, ahora: Date = Date()) -> [Elemento] {
        var sitios = ubicaciones
        for app in raices.keys.sorted() {
            guard let raiz = raices[app] else { continue }
            let directorio = casa.appendingPathComponent(raiz)
            guard CachesMaximo200.directorio(directorio),
                  let lista = try? FileManager.default.contentsOfDirectory(atPath: directorio.path),
                  lista.count <= 128 else { continue }
            for id in lista.sorted() {
                sitios += (graficas + disco).compactMap { particion(app, id, $0) }
            }
        }
        return sitios.compactMap {
            inspeccionar($0, casa: casa, procesos: procesos, limite: ahora.addingTimeInterval(-86_400), previa: true)
        }
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos,
                        casa: URL = Rutas.home, ahora: Date = Date()) -> Bool {
        guard reconoce(el) else {
            return el.huellaGrafica == nil && (el.accion != .borrar || !el.rutas.contains(where: afecta))
        }
        guard maximo, el.accion == .borrar, el.categoria == .cachesApps, el.riesgo == .seguro, el.nivel == .maximo,
              el.marcable, !el.desmarcadoAMano, el.horasQuieto == nil,
              let sitio = ubicacion(el.rutas[0], casa: casa),
              el.rutas.map(\.path) == [casa.appendingPathComponent(sitio.relativa).path], el.enUso == sitio.uso,
              let nuevo = inspeccionar(sitio, casa: casa, procesos: procesos,
                                       limite: min(el.creadoParaAnalisis, ahora.addingTimeInterval(-86_400)))
        else { return false }
        return el.huellaGrafica == nuevo.huellaGrafica && el.tamanosRutas == nuevo.tamanosRutas
            && el.liberablesRutas == nuevo.liberablesRutas
    }
}
