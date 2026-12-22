import Foundation
import Darwin
import Security

/// Alternativas individuales de Máximo. Cada una conserva un inventario y tiene
/// una única raíz, de modo que un fallo nunca autoriza retirar solo sus hijos.
enum OportunidadesMaximo {
    enum Plan: Hashable, Sendable {
        case salidas(Data)
        case cargo(Data)
        case ejecutable(Data, rutasPATH: [String])
    }

    private static let cargo = "Revisar fuentes de Cargo · "
    private static let agy = "Versión anterior de agy"
    private static let cli = "Versión anterior de OpenCode CLI"
    private static let directorioCLI = "Library/Application Support/ai.opencode.desktop/cli"
    private static let app = "/Applications/OpenCode.app"
    private static let recursos = app + "/Contents/Resources"
    private static let version = #"^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}\z"#

    /// Leer el contenido durante el análisis puede cambiar atime. Los cambios
    /// de contenido o permisos sí invalidan el inventario, incluso en el mismo segundo.
    static func identidad(_ ruta: String, _ s: stat) -> Data {
        let m = s.st_mtimespec, c = s.st_ctimespec
        return Data("\(ruta)\0\(s.st_dev) \(s.st_ino) \(s.st_mode) \(s.st_uid) \(s.st_gid) \(s.st_nlink) \(s.st_flags) \(s.st_size) \(m.tv_sec) \(m.tv_nsec) \(c.tv_sec) \(c.tv_nsec)\n".utf8)
    }

    private static func propio(_ ruta: String, carpeta: Bool = false) -> stat? {
        var s = stat()
        guard BibliotecaDePrueba.propio(ruta, carpeta: carpeta), lstat(ruta, &s) == 0,
              s.st_flags & Clonador.banderasProhibidas == 0, s.st_mode & 0o6022 == 0,
              Rutas.real(URL(fileURLWithPath: ruta)) == ruta else { return nil }
        return s
    }

    /// A falta de Cargo.lock, solo ofrecer la extracción si el índice local
    /// público permite verificar el .crate y cada archivo coincide con él.
    private static func paquete(_ carpeta: URL, registro: URL, procesos: Procesos, ahora: Date) -> Elemento? {
        let indice = carpeta.deletingLastPathComponent().lastPathComponent
        let id = carpeta.lastPathComponent
        let raiz = registro.path + "/index/" + indice
        guard indice.range(of: #"^index\.crates\.io-[0-9a-f]{16}\z"#, options: .regularExpression) != nil,
              carpeta.path == registro.path + "/src/" + indice + "/" + id,
              let corte = id.range(of: #"-[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?\z"#, options: .regularExpression),
              let s = propio(carpeta.path, carpeta: true), Seguridad.sePuedeBorrar(carpeta),
              procesos.quienUsa(CargoVerificado.uso) == nil, procesos.usando(registro.path) == nil,
              let config = ProgramaMaximo.leer(raiz + "/config.json", maximo: 4096),
              let json = try? JSONSerialization.jsonObject(with: config) as? [String: String],
              json == ["dl": "https://static.crates.io/crates", "api": "https://crates.io"]
        else { return nil }
        let nombre = id[..<corte.lowerBound].lowercased()
        guard nombre.range(of: #"^[a-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil else { return nil }
        let rel = CompresionLocalMaximo.rutaIndice(nombre)
        let entrada = raiz + "/.cache/" + rel
        let archivo = registro.path + "/cache/" + indice + "/" + id + ".crate"
        guard let se = propio(entrada), let sa = propio(archivo),
              let huella = CompresionLocalMaximo.entradaPublica(entrada, relativa: rel, estado: se, paquete: id).huella,
              let v = CargoVerificado.verificar(carpeta, archivo: archivo, huella: huella, ahora: ahora)
        else { return nil }
        var el = Elemento(nombre: cargo + id,
            detalle: "Cada archivo coincide con el paquete y la huella del índice local de crates.io. No se ha verificado con Cargo.lock.",
            consecuencia: "Las fuentes extraídas irán a la Papelera. Cargo puede volver a extraerlas del .crate que se conserva.",
            rutas: [carpeta], tamanosRutas: [v.bytes], ultimoUso: v.cambio, categoria: .desarrollo, riesgo: .revisar,
            enUso: CargoVerificado.uso, dueno: "Rust", nivel: .nunca, costes: [.tiempoCPU], cambioAnalizado: v.cambio,
            copiasExigidas: [v.copia])
        el.oportunidad = .cargo(identidad(carpeta.path, s) + identidad(entrada, se) + identidad(archivo, sa))
        return el
    }

    /// Un alias del nombre anterior todavía puede ser el comando habitual.
    static func sinAlias(_ ruta: String, carpetas: [String]) -> Bool {
        guard carpetas.count <= 128 else { return false }
        for dir in Set(carpetas) {
            var carpeta = stat()
            if stat(dir, &carpeta) != 0 {
                if errno == ENOENT { continue }
                return false
            }
            guard carpeta.st_mode & S_IFMT == S_IFDIR,
                  let hijos = try? FileManager.default.contentsOfDirectory(atPath: dir), hijos.count <= 8192
            else { return false }
            for n in hijos {
                var s = stat()
                let p = dir + "/" + n
                guard lstat(p, &s) == 0 else { return false }
                if s.st_mode & S_IFMT == S_IFLNK && Rutas.real(URL(fileURLWithPath: p)) == ruta { return false }
            }
        }
        return true
    }

    private static func firmado(_ ruta: String, equipo: String, identificador: String) -> Data? {
        var codigo: SecStaticCode?, info: CFDictionary?
        var requisito: SecRequirement?
        let regla = "anchor apple generic and certificate leaf[subject.OU] = \"\(equipo)\" and identifier \"\(identificador)\""
        let opciones = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard access(ruta, X_OK) == 0, let s = propio(ruta),
              SecRequirementCreateWithString(regla as CFString, [], &requisito) == errSecSuccess, let requisito,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: ruta) as CFURL, [], &codigo) == errSecSuccess,
              let codigo, SecStaticCodeCheckValidity(codigo, opciones, requisito) == errSecSuccess,
              SecCodeCopySigningInformation(codigo, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let campos = info as? [String: Any],
              let hash = campos[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty,
              let fin = propio(ruta), identidad(ruta, s) == identidad(ruta, fin) else { return nil }
        return identidad(ruta, s) + hash
    }

    static func esAnterior(_ url: URL, nombre: String, casa: URL = Rutas.home) -> Bool {
        let padre = Rutas.padre(url.path)
        if nombre == agy {
            return padre == casa.appendingPathComponent(".local/bin").path
                && url.lastPathComponent.range(of: #"^agy(?:\.[0-9]{1,24})?\.old\z"#, options: .regularExpression) != nil
        }
        #if arch(arm64)
        let arquitectura = "arm64"
        #else
        let arquitectura = "x64"
        #endif
        let partes = Rutas.nombre(padre).split(separator: "-", omittingEmptySubsequences: false)
        return nombre == cli && Rutas.padre(padre) == casa.appendingPathComponent(directorioCLI).path
            && url.lastPathComponent == "opencode-cli" && partes.count == 2 && partes[1] == arquitectura
            && String(partes[0]).range(of: version, options: .regularExpression) != nil
    }

    /// Con `enUso` solo devuelve lo que falla porque la app o la herramienta actual está en marcha.
    private static func binario(_ url: URL, casa: URL, procesos: Procesos, rutasPATH: [String], ahora: Date,
                                enUso: Bool = false) -> Elemento? {
        let ruta = url.path, padre = Rutas.padre(ruta)
        let nombre: String, equipo: String, identificador: String, actual: String, uso: EnUso, detalle: String
        if esAnterior(url, nombre: agy, casa: casa) {
            nombre = agy
            equipo = "EQHXZ8M8AV"
            identificador = "cli"
            actual = padre + "/agy"
            uso = .programas(nombre: "Antigravity", ejecutables: ["agy", "gemini", "antigravity", "antigravity-cli"])
            detalle = "La actualización dejó \(url.lastPathComponent). El comando agy tiene la misma firma de desarrollador y es más reciente."
        } else {
            let partes = Rutas.nombre(padre).split(separator: "-", omittingEmptySubsequences: false)
            guard esAnterior(url, nombre: cli, casa: casa),
                  !rutasPATH.contains(where: { Rutas.real(URL(fileURLWithPath: $0)) == padre }),
                  (try? FileManager.default.contentsOfDirectory(atPath: padre)) == ["opencode-cli"],
                  let datos = ProgramaMaximo.leer(recursos + "/opencode-cli.version", maximo: 128),
                  let texto = String(data: datos, encoding: .utf8) else { return nil }
            let nueva = texto.trimmingCharacters(in: .newlines)
            guard nueva.range(of: version, options: .regularExpression) != nil, AppsPropias.version(de: app) == nueva,
                  FirmaDeCodigo.equipo(app) == "5NZ4Q7NXJ4",
                  nueva.compare(String(partes[0]), options: .numeric) == .orderedDescending else { return nil }
            nombre = cli
            equipo = "5NZ4Q7NXJ4"
            identificador = "opencode-cli"
            actual = recursos + "/opencode-cli"
            uso = .app(nombre: "OpenCode", claves: ["ai.opencode.desktop", "OpenCode", "opencode", "opencode-cli"])
            detalle = "OpenCode incluye la versión \(nueva) de la herramienta. Queda una copia de la versión \(partes[0]) en tus archivos de soporte."
        }
        guard let s = propio(ruta), let t = propio(actual), propio(padre, carpeta: true) != nil,
              Seguridad.sePuedeBorrar(url), t.st_mtimespec.tv_sec > s.st_mtimespec.tv_sec,
              procesos.usando(ruta) == nil,
              (procesos.quienUsa(uso) != nil || procesos.usando(actual) != nil) == enUso else { return nil }
        let fecha = Date(timeIntervalSince1970: Double(max(s.st_ctimespec.tv_sec, s.st_mtimespec.tv_sec) + 1))
        let fechaActual = Date(timeIntervalSince1970: Double(max(t.st_ctimespec.tv_sec, t.st_mtimespec.tv_sec) + 1))
        let comandos = [".local/bin", ".bun/bin", ".cargo/bin", ".deno/bin", ".gemini/bin", "bin"]
            .map { casa.appendingPathComponent($0).path } + ["/opt/homebrew/bin", "/usr/local/bin"] + rutasPATH
        guard ahora.timeIntervalSince(fecha) >= 86400, ahora.timeIntervalSince(fechaActual) >= 600,
              sinAlias(ruta, carpetas: comandos), let a = firmado(ruta, equipo: equipo, identificador: identificador),
              let b = firmado(actual, equipo: equipo, identificador: identificador) else { return nil }
        var el = Elemento(nombre: nombre, detalle: detalle,
            consecuencia: "Solo el ejecutable anterior irá a la Papelera. Los scripts que usen esa ruta concreta podrían dejar de funcionar.",
            rutas: [url], tamanosRutas: [Int64(s.st_blocks) * 512], ultimoUso: fecha, categoria: .desarrollo,
            riesgo: .revisar, enUso: uso, dueno: nombre == agy ? "Antigravity" : "OpenCode", nivel: .nunca, cambioAnalizado: fecha)
        el.oportunidad = .ejecutable(a + b, rutasPATH: rutasPATH)
        return el
    }

    /// Tras un intercambio APFS cambian el inodo y el ctime. El identificador de
    /// código y la exigencia del desarrollador deben seguir siendo los mismos.
    static func selloAnterior(_ url: URL) -> Data? {
        let ruta = url.path
        let agy = Rutas.padre(ruta) == Rutas.enHome(".local/bin").path
        guard let estado = propio(ruta),
              let firma = firmado(ruta, equipo: agy ? "EQHXZ8M8AV" : "5NZ4Q7NXJ4",
                                 identificador: agy ? "cli" : "opencode-cli") else { return nil }
        let metadatos = identidad(ruta, estado)
        guard firma.starts(with: metadatos), firma.count > metadatos.count else { return nil }
        return Data(firma.dropFirst(metadatos.count))
    }

    static func elementos(procesos: Procesos, existentes: [Elemento], rutasPATH: [String],
                          casa: URL = Rutas.home, ahora: Date = Date(), soloEjecutables: Bool = false,
                          enUso: Bool = false) -> [Elemento] {
        guard procesos.fiable else { return [] }
        let cubiertas = Set(existentes.flatMap { $0.rutas.map(\.path) })
        let comandos = Rutas.hijos(casa.appendingPathComponent(".local/bin")).filter {
            $0.lastPathComponent.hasPrefix("agy.") && $0.lastPathComponent.hasSuffix(".old")
        }
        let versiones = Rutas.hijos(casa.appendingPathComponent(directorioCLI)).map { $0.appendingPathComponent("opencode-cli") }
        var lista = (comandos + versiones).prefix(64).compactMap {
            cubiertas.contains($0.path) ? nil
                : binario($0, casa: casa, procesos: procesos, rutasPATH: rutasPATH, ahora: ahora, enUso: enUso)
        }
        if soloEjecutables { return lista }
        let registro = casa.appendingPathComponent(".cargo/registry")
        guard procesos.quienUsa(CargoVerificado.uso) == nil, procesos.usando(registro.path) == nil else { return lista }
        var presupuesto = 256 * 1024 * 1024
        for indice in Rutas.hijos(registro.appendingPathComponent("src")).prefix(4) {
            guard propio(indice.path, carpeta: true) != nil else { continue }
            for carpeta in Rutas.hijos(indice).prefix(2000) where !cubiertas.contains(carpeta.path) {
                let archivo = registro.path + "/cache/" + indice.lastPathComponent + "/" + carpeta.lastPathComponent + ".crate"
                guard let s = propio(archivo), s.st_size <= 16 * 1024 * 1024 else { continue }
                presupuesto -= Int(s.st_size)
                if presupuesto < 0 { return lista }
                if let el = paquete(carpeta, registro: registro, procesos: procesos, ahora: ahora) { lista.append(el) }
            }
        }
        return lista
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos,
                        casa: URL = Rutas.home, ahora: Date = Date()) -> Bool {
        guard let plan = el.oportunidad else {
            return el.nombre != agy && el.nombre != cli && !el.nombre.hasPrefix(cargo) && el.nombre != ArchivosMaximo.consola
        }
        guard maximo, procesos.fiable, ArchivosMaximo.opcional(el), el.vaSiempreALaPapelera,
              el.nivel == .nunca, el.rutas.count == 1, let url = el.rutas.first,
              procesos.quienUsa(el) == nil, procesos.usando(url.path) == nil else { return false }
        let actual: Elemento?
        switch plan {
        case .salidas:
            // ArchivosMaximo.vigente repite el inventario del directorio de salidas.
            return el.nombre == ArchivosMaximo.consola
        case .cargo:
            actual = paquete(url, registro: casa.appendingPathComponent(".cargo/registry"), procesos: procesos, ahora: ahora)
        case .ejecutable(_, let rutas):
            actual = binario(url, casa: casa, procesos: procesos, rutasPATH: rutas, ahora: ahora)
        }
        guard let actual else { return false }
        return actual.nombre == el.nombre && actual.detalle == el.detalle && actual.enUso == el.enUso
            && actual.oportunidad == plan && actual.copiasExigidas == el.copiasExigidas
            && actual.tamanosRutas == el.tamanosRutas && actual.cambioAnalizado == el.cambioAnalizado
    }
}
