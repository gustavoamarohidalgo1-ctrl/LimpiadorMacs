import CryptoKit
import Darwin
import Foundation
import Security

/// Una casilla por descarga identificada. Los directorios de instalación,
/// los .staging y las descargas reanudables nunca entran en el lote.
enum DescargasInterrumpidas {
    struct Informe {
        var candidatos: [Elemento] = []
        var detalle = ""
    }

    private static let motor = "Library/Application Support/co.anomaly.opencode/browser-engine"
    private static let cache = "/Library/Caches/com.microsoft.autoupdate.fba"
    private static let ubicacion = "Library/Application Support/Microsoft/MAU2.0"
    private static let recibo = "com.microsoft.package.Microsoft_AutoUpdate.app"
    private static let reposo: TimeInterval = 3 * 86_400

    // Solo distribuciones conocidas. Las huellas fijan el contenido completo,
    // además de comprobar la firma y versión de la instalación independiente.
    enum Descarga: CaseIterable {
        case microsoft, openCode

        var version: String { self == .microsoft ? "4.87.26121439" : "158.0.7.66" }
        var archivo: String {
            self == .microsoft ? "Microsoft_AutoUpdate_\(version)_Updater.pkg" : ".\(version)-4270dbcbc463fd18.part"
        }
        var longitud: Int { self == .microsoft ? 4_658_880 : 3_187_287 }
        var huella: String {
            self == .microsoft
                ? "1c46ce6153986c9edc72c247d49c46ead0aa7553680ac00611bd6ec7b93c6445"
                : "4270dbcbc463fd180ac4b98ca7f0da3b4164acdbba10f39a5cc08af7d631100c"
        }
        var dueno: String { self == .microsoft ? "Microsoft AutoUpdate" : "OpenCode" }
        var id: String { self == .microsoft ? "com.microsoft.autoupdate2" : "co.anomaly.opencode.browser-engine" }
        var equipo: String { self == .microsoft ? "UBF8T346G9" : "5NZ4Q7NXJ4" }
        var uso: EnUso {
            switch self {
            case .microsoft:
                return .programas(nombre: dueno, ejecutables: ["Microsoft AutoUpdate", "Microsoft Update Assistant",
                    "msupdate", "com.microsoft.autoupdate.helper", "Microsoft AutoUpdate Helper", "installer"])
            case .openCode:
                return .programas(nombre: dueno, ejecutables: ["OpenCode", "opencode-cli", "opencode-browser-engine"])
            }
        }

        func raiz(_ casa: URL) -> String? {
            switch self {
            case .microsoft:
                guard casa.path == Rutas.home.path, let sistema = Rutas.raizDelSistema else { return nil }
                return sistema + cache
            case .openCode: return casa.appendingPathComponent(motor).path
            }
        }

        func ruta(_ casa: URL) -> String? {
            guard let base = raiz(casa) else { return nil }
            return base + (self == .microsoft ? "/\(getuid())/MSau04/" : "/") + archivo
        }

        var nombre: String { "Descarga ya instalada de \(dueno) · \(version)" }
        func elemento(_ ruta: String, bytes: Int64) -> Elemento {
            Elemento(nombre: nombre, detalle: "Copia descargada de la misma versión ya instalada y con firma comprobada.",
                     consecuencia: "Solo se retira este archivo. Se conserva la instalación. Volver a descargarlo requiere conexión.",
                     rutas: [URL(fileURLWithPath: ruta)], tamanosRutas: [bytes], tamano: bytes,
                     categoria: .instaladores, riesgo: .seguro, seleccionado: true, enUso: uso, dueno: dueno,
                     nivel: .maximo, siempreVisible: true)
        }
    }

    private static func carpeta(_ ruta: String, propietario: uid_t) -> Bool {
        var s = stat()
        return lstat(ruta, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid == propietario
            && s.st_mode & 0o022 == 0 && Rutas.real(URL(fileURLWithPath: ruta)) == ruta
    }

    private static func contenido(_ ruta: String) -> [String]? {
        // No seguir un antecesor sustituido por un enlace ni asumir que
        // una lectura fallida significa que el actualizador no tiene cola.
        let fd = open(ruta, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        guard let dir = fdopendir(fd) else { close(fd); return nil }
        defer { closedir(dir) }
        var nombres = [String]()
        while nombres.count <= 256 {
            errno = 0
            guard let entrada = readdir(dir) else { return errno == 0 ? nombres : nil }
            let largo = Int(entrada.pointee.d_namlen)
            let nombre = withUnsafeBytes(of: &entrada.pointee.d_name) {
                String(bytes: $0.prefix(largo), encoding: .utf8)
            }
            guard let nombre else { return nil }
            if nombre != "." && nombre != ".." { nombres.append(nombre) }
        }
        return nil
    }

    private static func fecha(_ t: timespec) -> TimeInterval {
        Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// La excepción a la barrera de /Library solo alcanza el archivo conocido
    /// de este UID. Nunca admite otro paquete firmado ni una carpeta entera.
    static func esInstaladorMicrosoft(_ ruta: String) -> Bool {
        let d = Descarga.microsoft
        guard ruta == d.ruta(Rutas.home), let base = d.raiz(Rutas.home),
              carpeta(base, propietario: 0), carpeta(base + "/\(getuid())", propietario: getuid()),
              carpeta(Rutas.padre(ruta), propietario: getuid()) else { return false }
        return verificarArchivo(d, ruta: ruta, limite: Date().addingTimeInterval(-reposo)) != nil
    }

    private static func verificarArchivo(_ d: Descarga, ruta: String, limite: Date) -> stat? {
        var s = stat()
        guard getuid() != 0, geteuid() == getuid(), lstat(ruta, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
              s.st_uid == getuid(), s.st_mode & 0o6133 == 0, s.st_nlink == 1, s.st_blocks > 0,
              s.st_size == Int64(d.longitud), s.st_flags & Clonador.banderasProhibidas == 0,
              max(fecha(s.st_mtimespec), fecha(s.st_ctimespec)) <= limite.timeIntervalSince1970,
              Rutas.real(URL(fileURLWithPath: ruta)) == ruta, access(Rutas.padre(ruta), W_OK | X_OK) == 0,
              let datos = ProgramaMaximo.leer(ruta, maximo: d.longitud, estado: s), datos.count == d.longitud,
              SHA256.hash(data: datos).map({ String(format: "%02x", $0) }).joined() == d.huella,
              let apfs = Privado.consultar(ruta), apfs.copias <= 1, apfs.privado >= Int64(s.st_blocks) * 512
        else { return nil }
        return s
    }

    static func instaladorFirmado(estado: Int32, texto: String) -> Bool {
        guard estado == 0 else { return false }
        let lineas = texto.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let estados = lineas.filter { $0.hasPrefix("Status:") }
        guard estados == ["Status: signed by a developer certificate issued by Apple for distribution"]
                || estados == ["Status: signed by a certificate trusted by macOS"] else { return false }
        return lineas.filter { $0.hasPrefix("1. ") } == ["1. Developer ID Installer: Microsoft Corporation (UBF8T346G9)"]
            && lineas.contains("2. Developer ID Certification Authority") && lineas.contains("3. Apple Root CA")
    }

    private static func plist(_ ruta: String, propietario: uid_t) -> [String: Any]? {
        let fd = open(ruta, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let archivo = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? archivo.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == propietario,
              s.st_nlink == 1, s.st_size > 0, s.st_size < 1_000_000,
              let datos = try? archivo.read(upToCount: Int(s.st_size)), datos.count == s.st_size else { return nil }
        return (try? PropertyListSerialization.propertyList(from: datos, format: nil)) as? [String: Any]
    }

    static func reciboValido(_ datos: [String: Any], descarga: Date, limite: Date) -> Bool {
        guard let fecha = datos["InstallDate"] as? Date else { return false }
        return datos["PackageIdentifier"] as? String == recibo
            && datos["PackageVersion"] as? String == Descarga.microsoft.version
            && datos["InstallPrefixPath"] as? String == ubicacion && fecha >= descarga && fecha <= limite
    }

    private static func instalada(_ d: Descarga, en app: String) -> Bool {
        var codigo: SecStaticCode?, requisito: SecRequirement?
        let regla = "anchor apple generic and certificate leaf[subject.OU] = \"\(d.equipo)\" and identifier \"\(d.id)\""
        // No solicitar kSecCSAllowNetworkAccess. Basta la validación local de la firma.
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        let url = URL(fileURLWithPath: app)
        guard Rutas.real(url) == app,
              SecRequirementCreateWithString(regla as CFString, [], &requisito) == errSecSuccess, let requisito,
              SecStaticCodeCreateWithPath(url as CFURL, [], &codigo) == errSecSuccess, let codigo,
              SecStaticCodeCheckValidity(codigo, flags, requisito) == errSecSuccess,
              let datos = plist(app + "/Contents/Info.plist", propietario: d == .microsoft ? 0 : getuid())
        else { return false }
        return datos["CFBundleIdentifier"] as? String == d.id && datos["CFBundleVersion"] as? String == d.version
    }

    static func sinActividad(_ d: Descarga, base: String, procesos: Procesos) -> Bool {
        let claves = d == .microsoft ? [d.id, d.dueno] : [d.id, d.dueno, "co.anomaly.opencode", "ai.opencode.desktop"]
        guard procesos.fiable, procesos.abiertos.leidos, procesos.quienUsa(d.uso) == nil,
              procesos.appAbierta(claves) == nil, procesos.usando(base) == nil,
              procesos.actualizadorEnMarcha(id: d.id, ruta: base) == nil else { return false }
        if d == .microsoft {
            // Un servicio de notificaciones puede leer una traducción en Resources.
            // El paquete descargado, las colas y el código en ejecución son controles distintos.
            guard let sistema = Rutas.raizDelSistema else { return false }
            let instalacion = sistema + "/" + ubicacion + "/"
            guard !procesos.programas.contains(where: { $0.ruta.hasPrefix(instalacion) }),
                  procesos.usando(instalacion + "Microsoft AutoUpdate.app/Contents/MacOS/Microsoft AutoUpdate") == nil
            else { return false }
        }
        let marcas = d == .microsoft ? ["com.microsoft.autoupdate", "microsoft_autoupdate_", "/mau2.0/", "/msupdate "]
                                   : ["opencode-browser-engine", "opencode-cli", "ai.opencode.desktop", "co.anomaly.opencode"]
        return !procesos.lineas.contains { linea in marcas.contains(where: { linea.contains($0) }) }
    }

    /// Si hay otra descarga, una extracción a medias o un archivo de
    /// reanudación, se conserva todo. El propio sufijo .part no es evidencia.
    static func finalizada(_ d: Descarga, base: String, casa: URL) -> Bool {
        guard d.raiz(casa) == base, let nombres = contenido(base) else { return false }
        switch d {
        case .microsoft:
            guard let sistema = Rutas.raizDelSistema, casa.path == Rutas.home.path,
                  carpeta(base + "/\(getuid())", propietario: getuid()),
                  carpeta(base + "/\(getuid())/MSau04", propietario: getuid()),
                  nombres == [String(getuid())], contenido(base + "/\(getuid())") == ["MSau04"],
                  contenido(base + "/\(getuid())/MSau04") == [d.archivo],
                  contenido(sistema + "/" + ubicacion) == ["Microsoft AutoUpdate.app"] else { return false }
            let auxiliar = sistema + "/Library/Caches/com.microsoft.autoupdate.helper"
            var s = stat()
            if lstat(auxiliar, &s) != 0 { return errno == ENOENT }
            return carpeta(auxiliar, propietario: 0) && contenido(auxiliar) == []
        case .openCode:
            let esperados: Set<String> = [d.archivo, d.version]
            guard Set(nombres).subtracting(["cef"]) == esperados,
                  carpeta(base + "/" + d.version, propietario: getuid()),
                  contenido(base + "/" + d.version) == ["OpenCode Browser Engine.app"] else { return false }
            if !nombres.contains("cef") { return true }
            guard carpeta(base + "/cef", propietario: getuid()), let cef = contenido(base + "/cef") else { return false }
            return !cef.isEmpty && cef.allSatisfy { nombre in
                nombre.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil
                    && carpeta(base + "/cef/" + nombre, propietario: getuid())
            }
        }
    }

    private static func comprobar(_ d: Descarga, casa: URL, procesos: Procesos, hasta: Date) -> Elemento? {
        guard let base = d.raiz(casa), let ruta = d.ruta(casa),
              carpeta(base, propietario: d == .microsoft ? 0 : getuid()),
              sinActividad(d, base: base, procesos: procesos), finalizada(d, base: base, casa: casa),
              let s = verificarArchivo(d, ruta: ruta, limite: hasta) else { return nil }
        switch d {
        case .microsoft:
            guard let sistema = Rutas.raizDelSistema, !Rutas.casaDePrueba,
                  procesos.usando(sistema + "/Library/Caches/com.microsoft.autoupdate.helper") == nil,
                  let ficha = plist(sistema + "/private/var/db/receipts/\(recibo).plist", propietario: 0),
                  reciboValido(ficha, descarga: Date(timeIntervalSince1970: fecha(s.st_mtimespec)), limite: hasta),
                  instalada(d, en: sistema + "/" + ubicacion + "/Microsoft AutoUpdate.app") else { return nil }
            let r = Shell.comando("/usr/sbin/pkgutil", ["--check-signature", ruta],
                                  entorno: ["LANG": "C", "LC_ALL": "C"], limite: 10)
            guard !r.agotado, instaladorFirmado(estado: r.estado, texto: r.salida) else { return nil }
        case .openCode:
            guard instalada(d, en: base + "/" + d.version + "/OpenCode Browser Engine.app") else { return nil }
        }
        guard Seguridad.sePuedeBorrar(URL(fileURLWithPath: ruta)),
              finalizada(d, base: base, casa: casa),
              Compresor.EstadoArchivo(ruta: ruta)?.sinCambios(desde: .init(s)) == true else { return nil }
        return d.elemento(ruta, bytes: Int64(s.st_blocks) * 512)
    }

    static func inspeccionar(casa: URL = Rutas.home, procesos: Procesos) -> Informe {
        var informe = Informe(), notas: [String] = []
        let limite = Date().addingTimeInterval(-reposo)
        for d in Descarga.allCases {
            guard let base = d.raiz(casa), let ruta = d.ruta(casa),
                  carpeta(base, propietario: d == .microsoft ? 0 : getuid()) else { continue }
            let el = comprobar(d, casa: casa, procesos: procesos, hasta: limite)
            if let el { informe.candidatos.append(el) }
            var archivos = [ruta]
            if d == .openCode {
                archivos = [base, base + "/cef"].flatMap { dir -> [String] in
                    guard carpeta(dir, propietario: getuid()) else { return [] }
                    return (contenido(dir) ?? []).filter {
                        $0.range(of: #"^\.[0-9]+(?:\.[0-9]+){2,3}-[a-f0-9]{16}\.part\z"#, options: .regularExpression) != nil
                    }.map { dir + "/" + $0 }
                }
            }
            let bloqueados = archivos.filter { $0 != el?.rutaPrincipal.path }.compactMap { archivo -> Int64? in
                var s = stat()
                guard lstat(archivo, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid() else { return nil }
                return Int64(s.st_blocks) * 512
            }
            if !bloqueados.isEmpty {
                let causa = d == .microsoft ? "No se confirmó la firma, la instalación o el fin de la actualización."
                    : "La descarga puede reanudarse o la instalación aún no está verificada."
                notas.append("\(d.dueno) · \(Formato.bytes(bloqueados.reduce(0, +))) conservados. \(causa)")
            }
        }
        informe.detalle = notas.joined(separator: " ")
        return informe
    }

    static func candidatos(casa: URL = Rutas.home, procesos: Procesos) -> [Elemento] {
        inspeccionar(casa: casa, procesos: procesos).candidatos
    }

    private static func tipo(_ el: Elemento) -> Descarga? {
        guard el.rutas.count == 1, el.rutas[0].isFileURL, (el.rutas[0].host ?? "").isEmpty,
              el.categoria == .instaladores, el.accion == .borrar, el.nivel == .maximo,
              el.riesgo == .seguro, !el.desmarcadoAMano, el.horasQuieto == nil else { return nil }
        return Descarga.allCases.first {
            $0.ruta(Rutas.home) == el.rutas[0].path && $0.uso == el.enUso && $0.nombre == el.nombre && $0.dueno == el.dueno
        }
    }

    static func reconoce(_ el: Elemento) -> Bool { tipo(el) != nil }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos) -> Bool {
        let reservas = ReservasMaximo(raices: Descarga.allCases.compactMap { $0.raiz(Rutas.home) })
        guard el.rutas.contains(where: { reservas.afecta($0.standardizedFileURL.path) }) else {
            return !Descarga.allCases.contains { $0.nombre == el.nombre }
        }
        guard maximo, el.marcable, let d = tipo(el),
              let actual = comprobar(d, casa: Rutas.home, procesos: procesos,
                                     hasta: min(el.creadoParaAnalisis, Date().addingTimeInterval(-reposo))) else { return false }
        return el.tamanosRutas == actual.tamanosRutas && el.tamano == actual.tamano
    }
}
