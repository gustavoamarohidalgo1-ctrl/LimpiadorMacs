import Darwin
import Foundation

/// Inventario efímero de una sola raíz de borrado definitivo. El control de nombres
/// se completa antes del primer cambio. Al ejecutar se trabaja desde directorios
/// abiertos sin seguir enlaces y solo se retiran las entradas inspeccionadas.
final class BorradoVerificado {
    enum Fallo: String, Error {
        case protegida = "Contiene una ruta protegida."
        case cambio = "El contenido cambió desde el análisis."
        case incompleto = "No pude verificar todo el contenido."
        case enUso = "No pude confirmar que todo siga libre."
        case cancelado = "Se detuvo la limpieza."
        case copia = "La copia que había que conservar cambió o ya no está."
        case retirada = "No pude retirar una entrada comprobada."
    }

    /// Quitar el primer nombre de un enlace físico actualiza el ctime de sus hermanos. Aquí
    /// queda solo la transición que esta limpieza observó en el descriptor del mismo inodo.
    /// Se comparte entre raíces, porque un archivo puede tener un nombre en cada una.
    final class EnlacesPropios {
        private struct Clave: Hashable {
            let disco: dev_t
            let inodo: ino_t
        }
        private var cambios = [Clave: timespec]()

        fileprivate func anotar(_ s: stat) { cambios[Clave(disco: s.st_dev, inodo: s.st_ino)] = s.st_ctimespec }
        fileprivate func ultimo(_ inodo: ino_t, disco: dev_t) -> timespec? { cambios[Clave(disco: disco, inodo: inodo)] }
        fileprivate func explica(_ s: stat) -> Bool {
            guard s.st_mode & S_IFMT == S_IFREG, let propio = ultimo(s.st_ino, disco: s.st_dev) else { return false }
            return propio.tv_sec == s.st_ctimespec.tv_sec && propio.tv_nsec == s.st_ctimespec.tv_nsec
        }
    }

    private struct Nodo {
        let nombre: String
        let inodo: ino_t
        let tipo: mode_t
        let cambio: timespec
        let hijos: [Nodo]

        func coincide(_ s: stat, disco: dev_t, comprobarCambio: Bool = true) -> Bool {
            s.st_dev == disco && s.st_ino == inodo && s.st_mode & S_IFMT == tipo
                && (!comprobarCambio || (s.st_ctimespec.tv_sec == cambio.tv_sec && s.st_ctimespec.tv_nsec == cambio.tv_nsec))
        }
    }

    private static let abrirDirectorio = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private var padre: Int32
    private var raiz: Nodo
    private let disco: dev_t
    private let ruta: String
    private let enlaces: EnlacesPropios
    private(set) var retirados = 0
    /// De dónde salió, si se apartó antes de borrarla.
    private var origen: (padre: Int32, nombre: String)?
    /// Dónde está ahora. Solo difiere de su ruta mientras sigue apartada.
    private(set) var lugar: String

    var esCarpeta: Bool { raiz.tipo == S_IFDIR }

    deinit {
        close(padre)
        if let origen { close(origen.padre) }
    }

    // Los componentes también pueden estar fuera de un paquete .app.
    // La misma barrera protege los antecesores y el interior de cada lote.
    private static let extensionesProtegidas: Set<String> = [
        "app", "appex", "xpc", "plugin", "bundle", "framework", "xcframework",
        "kext", "systemextension", "driver", "dext", "prefpane", "qlgenerator",
        "mdimporter", "saver", "sdk", "xctoolchain", "xcodeproj", "xcworkspace"
    ]

    static func componenteProtegido(_ nombre: String) -> Bool {
        guard let punto = nombre.lastIndex(of: ".") else { return false }
        return extensionesProtegidas.contains(nombre[nombre.index(after: punto)...].lowercased())
    }

    static func dentroDeAplicacion(_ url: URL) -> Bool {
        url.pathComponents.contains(where: componenteProtegido)
    }

    /// Con `entera`, rechaza de antemano lo que contenga algo que no se podría quitar.
    convenience init(_ url: URL, analizado: Date, protegerApps: Bool = false, entera: Bool = false,
                     enlaces: EnlacesPropios = .init(), cancelado: () -> Bool = { false }) throws {
        guard Seguridad.sePuedeBorrar(url) else { throw Fallo.protegida }
        try self.init(destino: url, analizado: analizado, privilegiado: false, protegerApps: protegerApps,
                      entera: entera, enlaces: enlaces, cancelado: cancelado)
    }

    /// La operación privilegiada no recibe rutas de la interfaz. La cola solo
    /// admite subdirectorios inactivos y la raíz de la cola siempre se conserva.
    static func destinoCache(_ accion: DatosDelSistema.AccionSistema, nombre: String) -> String? {
        guard !nombre.isEmpty, !nombre.hasPrefix("."), !nombre.contains("/"), !nombre.contains("\0"),
              !Seguridad.nombreProtegido(nombre) else { return nil }
        switch accion {
        case .simbolosSistema: return nombre == "data" ? MedicionAdicional.simbolos : nil
        case .colaDeBorrado: return MedicionAdicional.cola + "/" + nombre
        default: return nil
        }
    }

    convenience init(cache: DatosDelSistema.AccionSistema, nombre: String) throws {
        guard geteuid() == 0, !Rutas.casaDePrueba,
              let destino = Self.destinoCache(cache, nombre: nombre) else { throw Fallo.protegida }
        let margen: TimeInterval = cache == .colaDeBorrado ? 86_400 : 60
        try self.init(destino: URL(fileURLWithPath: destino), analizado: Date().addingTimeInterval(-margen),
                      privilegiado: true, protegerApps: true, entera: false, enlaces: .init(), cancelado: { false })
        if cache == .colaDeBorrado && raiz.tipo != S_IFDIR { throw Fallo.protegida }
    }

    private init(destino url: URL, analizado: Date, privilegiado: Bool, protegerApps: Bool, entera: Bool,
                 enlaces: EnlacesPropios, cancelado: () -> Bool) throws {
        guard !protegerApps || !Self.dentroDeAplicacion(url) else { throw Fallo.protegida }
        let base = url.deletingLastPathComponent().path
        // Los alias de macOS son válidos, pero nunca atravesar un padre que se ha
        // convertido en un enlace dentro del proyecto o de una caché.
        let alias = ["/var", "/tmp", "/etc"].contains { base == $0 || base.hasPrefix($0 + "/") }
        let fisica = alias ? "/private" + base : base
        let fd = open(fisica, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Fallo.incompleto }
        do {
            var s = stat()
            guard fstat(fd, &s) == 0 else { throw Fallo.incompleto }
            if privilegiado {
                var datos = stat()
                guard s.st_uid == 0, s.st_mode & 0o022 == 0,
                      lstat("/System/Volumes/Data", &datos) == 0, s.st_dev == datos.st_dev else { throw Fallo.protegida }
            }
            var cantidad = 0
            let nodo = try Self.inspeccionar(url.lastPathComponent, en: fd, disco: s.st_dev,
                                             limite: analizado.timeIntervalSince1970, nivel: 0,
                                             cantidad: &cantidad, privilegiado: privilegiado, protegerApps: protegerApps,
                                             entera: entera, enlaces: enlaces, cancelado: cancelado)
            self.enlaces = enlaces
            padre = fd
            disco = s.st_dev
            raiz = nodo
            ruta = url.path
            lugar = url.path
        } catch {
            close(fd)
            throw error
        }
    }

    // En una caché completa también puede haber estados de sesión anidados.
    private static let datosPersistentes: Set<String> = [
        "localhistory", "service worker", "indexeddb", "local storage", "session storage", "webstorage",
        "sessions", "cookies", "login data", "bookmarks", "user data", "documents", "backups", "downloads",
        "history", "visited links", "current session", "last session", "sessionstore.jsonlz4"
    ]

    /// El análisis usa la misma lista. Lo que aquí se rechazaría no debe llegar a ofrecerse.
    static func datoPersistente(_ nombre: String) -> Bool { datosPersistentes.contains(nombre.lowercased()) }

    /// Lo que impide quitar un archivo aunque sea tuyo: el «Bloqueado» del Finder y sus variantes.
    private static let bloqueos = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_NOUNLINK | SF_RESTRICTED)

    private static func inspeccionar(_ nombre: String, en fd: Int32, disco: dev_t, limite: TimeInterval,
                                     nivel: Int, cantidad: inout Int, privilegiado: Bool, protegerApps: Bool, entera: Bool,
                                     enlaces: EnlacesPropios, cancelado: () -> Bool) throws -> Nodo {
        // Cualquier exceso de tamaño o profundidad deja la raíz entera sin tocar.
        guard nivel < 128, cantidad < 1_000_000 else { throw Fallo.incompleto }
        if cantidad % 128 == 0 && cancelado() { throw Fallo.cancelado }
        cantidad += 1
        guard !nombre.isEmpty, nombre != ".", nombre != "..", !nombre.contains("/"),
              !Seguridad.nombreProtegido(nombre),
              !Compresor.esCarpetaTemporal(nombre),
              !nombre.lowercased().hasSuffix(".limpiadormac-respaldo"),
              nombre.lowercased() != "keychains" else { throw Fallo.protegida }
        var s = stat()
        // Un archivo que acaba de irse es un cambio normal. Lo que no se puede leer seguirá igual.
        guard fstatat(fd, nombre, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw errno == ENOENT ? Fallo.cambio : Fallo.incompleto }
        guard s.st_dev == disco, s.st_flags & UInt32(SF_DATALESS) == 0 else { throw Fallo.incompleto }
        let tipo = s.st_mode & S_IFMT
        // Rechazar toda la raíz antes de borrar el primer archivo.
        if protegerApps {
            let n = nombre.lowercased()
            if tipo == S_IFDIR && Self.componenteProtegido(n) { throw Fallo.protegida }
            if Self.datosPersistentes.contains(n) { throw Fallo.protegida }
        }
        guard tipo == S_IFDIR || tipo == S_IFREG || tipo == S_IFLNK else { throw Fallo.incompleto }
        guard !entera || s.st_flags & bloqueos == 0 else { throw Fallo.retirada }
        if privilegiado {
            guard s.st_uid == 0, s.st_flags & Clonador.banderasProhibidas == 0,
                  tipo == S_IFDIR || (tipo == S_IFREG && s.st_nlink == 1),
                  s.st_mode & 0o022 == 0 || (tipo == S_IFDIR && s.st_mode & 0o1000 != 0),
                  Double(s.st_mtimespec.tv_sec) <= limite else { throw Fallo.protegida }
        }
        // ctime detecta entradas añadidas con mtime antiguo y sustituciones del mismo segundo.
        let cambio = s.st_ctimespec
        guard Double(cambio.tv_sec) + Double(cambio.tv_nsec) / 1e9 <= limite || enlaces.explica(s) else { throw Fallo.cambio }
        var hijos: [Nodo] = []
        if tipo == S_IFDIR {
            let dir = openat(fd, nombre, abrirDirectorio)
            guard dir >= 0 else { throw errno == ENOENT ? Fallo.cambio : Fallo.incompleto }
            guard let listado = fdopendir(dir) else { close(dir); throw Fallo.incompleto }
            defer { closedir(listado) }
            var actual = stat()
            guard fstat(dir, &actual) == 0, actual.st_dev == disco, actual.st_ino == s.st_ino else { throw Fallo.cambio }
            while true {
                errno = 0
                guard let entrada = readdir(listado) else {
                    if errno != 0 { throw Fallo.incompleto }
                    break
                }
                let longitud = Int(entrada.pointee.d_namlen)
                let hijo = withUnsafeBytes(of: &entrada.pointee.d_name) {
                    String(bytes: $0.prefix(longitud), encoding: .utf8)
                }
                guard let hijo else { throw Fallo.incompleto }
                if hijo == "." || hijo == ".." { continue }
                hijos.append(try inspeccionar(hijo, en: dir, disco: disco, limite: limite, nivel: nivel + 1,
                                              cantidad: &cantidad, privilegiado: privilegiado, protegerApps: protegerApps,
                                              entera: entera, enlaces: enlaces, cancelado: cancelado))
            }
            // Sin permiso de escritura en una carpeta no se puede quitar lo que contiene.
            guard !entera || hijos.isEmpty || faccessat(dir, ".", W_OK | X_OK, AT_EACCESS) == 0 else { throw Fallo.retirada }
            guard fstat(dir, &actual) == 0, actual.st_ctimespec.tv_sec == cambio.tv_sec,
                  actual.st_ctimespec.tv_nsec == cambio.tv_nsec else { throw Fallo.cambio }
        }
        return Nodo(nombre: nombre, inodo: s.st_ino, tipo: tipo, cambio: cambio, hijos: hijos)
    }

    /// Saca la raíz entera de su sitio con un solo cambio de nombre, dentro del mismo
    /// volumen. Quien la usaba ve el paquete completo o no lo ve: nunca a medias.
    /// No sigue enlaces ni sustituye nada que ya exista en el destino.
    func apartar(en carpeta: String) throws {
        guard origen == nil, retirados == 0 else { throw Fallo.incompleto }
        let destino = open(carpeta, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard destino >= 0 else { throw Fallo.incompleto }
        var listo = false
        defer { if !listo { close(destino) } }
        var s = stat(), antes = stat(), despues = stat()
        guard fstat(destino, &s) == 0, s.st_dev == disco, s.st_uid == getuid(), s.st_mode & 0o022 == 0
        else { throw Fallo.incompleto }
        guard fstatat(padre, raiz.nombre, &antes, AT_SYMLINK_NOFOLLOW) == 0,
              raiz.coincide(antes, disco: disco) else { throw Fallo.cambio }
        let nombre = UUID().uuidString
        guard renameatx_np(padre, raiz.nombre, destino, nombre, UInt32(RENAME_EXCL)) == 0 else { throw Fallo.retirada }
        // Entre la comprobación y el cambio de nombre pudo entrar otra carpeta en su lugar.
        guard fstatat(destino, nombre, &despues, AT_SYMLINK_NOFOLLOW) == 0,
              raiz.coincide(despues, disco: disco, comprobarCambio: false) else {
            _ = renameatx_np(destino, nombre, padre, raiz.nombre, UInt32(RENAME_EXCL))
            throw Fallo.cambio
        }
        listo = true
        origen = (padre, raiz.nombre)
        padre = destino
        lugar = carpeta + "/" + nombre
        // El cambio de nombre actualiza el ctime de la raíz. El de su contenido no cambia.
        raiz = Nodo(nombre: nombre, inodo: raiz.inodo, tipo: raiz.tipo, cambio: despues.st_ctimespec, hijos: raiz.hijos)
    }

    /// Solo si sigue íntegra y su sitio continúa libre. Con `incompleta`, devuelve también lo que quede.
    @discardableResult func devolver(incompleta: Bool = false) -> Bool {
        guard let sitio = origen, incompleta || retirados == 0 else { return false }
        var s = stat()
        guard fstatat(padre, raiz.nombre, &s, AT_SYMLINK_NOFOLLOW) == 0,
              raiz.coincide(s, disco: disco, comprobarCambio: false),
              renameatx_np(padre, raiz.nombre, sitio.padre, sitio.nombre, UInt32(RENAME_EXCL)) == 0,
              fstatat(sitio.padre, sitio.nombre, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        close(padre)
        padre = sitio.padre
        raiz = Nodo(nombre: sitio.nombre, inodo: raiz.inodo, tipo: raiz.tipo, cambio: s.st_ctimespec, hijos: raiz.hijos)
        origen = nil
        lugar = ruta
        return true
    }

    /// Lo que queda puede ser lo único que hay de un archivo. Con otro nombre, la pasada
    /// siguiente no lo confunde con los restos de un borrado que se cortó.
    func conservarAparte() {
        guard origen != nil else { return }
        let nombre = "conservado-" + raiz.nombre
        guard renameatx_np(padre, raiz.nombre, padre, nombre, UInt32(RENAME_EXCL)) == 0 else { return }
        raiz = Nodo(nombre: nombre, inodo: raiz.inodo, tipo: raiz.tipo, cambio: raiz.cambio, hijos: raiz.hijos)
        lugar = Rutas.padre(lugar) + "/" + nombre
    }

    /// Cargo crea .cargo-ok al terminar de extraer el paquete. Si se interrumpe
    /// la retirada, no debe quedar un árbol parcial marcado como completo.
    /// Solo aplica a la raíz con su copia .crate acreditada por CargoVerificado.
    private func esPaqueteCargo(_ copias: [CopiaExigida]?) -> Bool {
        guard let copias else { return false }
        let indice = Rutas.padre(ruta)
        let fuentes = Rutas.padre(indice)
        guard fuentes.hasSuffix("/.cargo/registry/src"),
              Rutas.nombre(indice).range(of: #"^index\.crates\.io-[0-9a-f]{16}$"#, options: .regularExpression) != nil
        else { return false }
        let archivo = Rutas.padre(fuentes) + "/cache/" + Rutas.nombre(indice) + "/" + raiz.nombre + ".crate"
        return copias.contains { $0.de == ruta && $0.ruta == archivo }
    }

    func ejecutar(copias necesarias: [String: [CopiaExigida]],
                  cancelado: () -> Bool, sigueLibre: () -> Bool) throws {
        func retirar(_ nodo: Nodo, en fd: Int32, rutaActual: String) throws {
            if cancelado() { throw Fallo.cancelado }
            if retirados % 128 == 0 && !sigueLibre() { throw Fallo.enUso }
            if let grupo = necesarias[rutaActual], !grupo.allSatisfy(\.sigueIgual) { throw Fallo.copia }
            var actual = stat()
            // Aceptar únicamente la transición que observamos en el descriptor del mismo inodo.
            let esperado = (nodo.tipo == S_IFREG ? enlaces.ultimo(nodo.inodo, disco: disco) : nil) ?? nodo.cambio
            guard fstatat(fd, nodo.nombre, &actual, AT_SYMLINK_NOFOLLOW) == 0,
                  nodo.coincide(actual, disco: disco, comprobarCambio: false),
                  actual.st_ctimespec.tv_sec == esperado.tv_sec,
                  actual.st_ctimespec.tv_nsec == esperado.tv_nsec else { throw Fallo.cambio }
            let esCarpeta = nodo.tipo == S_IFDIR
            if esCarpeta {
                let dir = openat(fd, nodo.nombre, Self.abrirDirectorio)
                guard dir >= 0 else { throw Fallo.cambio }
                defer { close(dir) }
                guard fstat(dir, &actual) == 0, nodo.coincide(actual, disco: disco) else { throw Fallo.cambio }
                var hijos = nodo.hijos
                if rutaActual == ruta && esPaqueteCargo(necesarias[ruta]) {
                    guard let marca = hijos.firstIndex(where: { $0.nombre == ".cargo-ok" }),
                          hijos[marca].tipo == S_IFREG else { throw Fallo.cambio }
                    hijos.swapAt(0, marca)
                }
                for hijo in hijos {
                    let destino = necesarias.isEmpty ? "" : rutaActual + "/" + hijo.nombre
                    try retirar(hijo, en: dir, rutaActual: destino)
                }
                // Al retirar hijos cambió el ctime del directorio. Comprobar la identidad
                // y exigir que esté vacío, sin volver a enumerar ni borrar altas nuevas.
                guard fstatat(fd, nodo.nombre, &actual, AT_SYMLINK_NOFOLLOW) == 0,
                      nodo.coincide(actual, disco: disco, comprobarCambio: false) else { throw Fallo.cambio }
            }
            var enlace: Int32 = -1
            defer { if enlace >= 0 { close(enlace) } }
            if nodo.tipo == S_IFREG && actual.st_nlink > 1 {
                enlace = openat(fd, nodo.nombre, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                var previa = stat()
                guard enlace >= 0, fstat(enlace, &previa) == 0,
                      nodo.coincide(previa, disco: disco, comprobarCambio: false),
                      previa.st_ctimespec.tv_sec == esperado.tv_sec, previa.st_ctimespec.tv_nsec == esperado.tv_nsec
                else { throw Fallo.cambio }
            }
            guard unlinkat(fd, nodo.nombre, esCarpeta ? AT_REMOVEDIR : 0) == 0 else { throw Fallo.retirada }
            retirados += 1
            if enlace >= 0 {
                var posterior = stat()
                guard fstat(enlace, &posterior) == 0, posterior.st_nlink == actual.st_nlink - 1,
                      posterior.st_size == actual.st_size, posterior.st_mode == actual.st_mode,
                      posterior.st_uid == actual.st_uid, posterior.st_gid == actual.st_gid,
                      posterior.st_flags == actual.st_flags,
                      posterior.st_mtimespec.tv_sec == actual.st_mtimespec.tv_sec,
                      posterior.st_mtimespec.tv_nsec == actual.st_mtimespec.tv_nsec
                else { throw Fallo.cambio }
                enlaces.anotar(posterior)
            }
        }
        try retirar(raiz, en: padre, rutaActual: ruta)
    }
}
