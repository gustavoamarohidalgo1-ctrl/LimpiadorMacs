import Darwin
import Foundation

/// Una raíz identificada por estructura, dispositivo e inodo. Solo permite compresión
/// transparente dentro del inventario de Máximo, nunca el borrado de la herramienta.
struct CompresionLocalMaximo: Hashable, Sendable {
    enum Tipo: Hashable, Sendable {
        case openCode, cargo, indiceCargo, gemini(String), tecla

        var nombre: String {
            switch self {
            case .openCode: return "salidas de OpenCode"
            case .cargo: return "fuentes, bibliotecas y documentación de Cargo"
            case .indiceCargo: return "índice local de crates.io"
            case .gemini: return "Python de Gemini"
            case .tecla: return "herramientas del SDK de Tecla"
            }
        }

        var uso: EnUso {
            switch self {
            case .openCode: return .app(nombre: "OpenCode", claves: ["ai.opencode.desktop", "OpenCode", "opencode"])
            case .cargo, .indiceCargo: return CargoVerificado.uso
            case .gemini: return .programas(nombre: "Gemini", ejecutables: ["agy", "gemini", "antigravity", "antigravity-cli", "uv", "uvx"])
            case .tecla: return .programas(nombre: "SDK de Tecla", ejecutables: ["aapt2", "zipalign", "apksigner", "d8", "tecla"])
            }
        }
    }

    let tipo: Tipo
    let raiz: String
    private let dispositivo: dev_t
    private let inodo: ino_t

    private init?(_ tipo: Tipo, _ url: URL) {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return nil }
        self.tipo = tipo
        raiz = url.path
        dispositivo = s.st_dev
        inodo = s.st_ino
        guard raizVigente() else { return nil }
    }

    var compresion: Compresion {
        Compresion(raices: [raiz], minDias: 1, mirarPaquetes: tipo == .tecla, localMaximo: self)
    }

    private static let minimo: Int64 = 1_000_000
    private static let fuentes: Set<String> = ["rs", "h", "c", "hpp", "cpp", "cc", "wasm", "s", "asm", "inc", "a", "lib", "pl", "list"]
    private static let documentos: Set<String> = [
        "toml", "md", "rst", "txt", "csv", "json", "xml", "html", "js", "ts", "py",
        "yml", "yaml", "in", "cmake", "css", "svg", "go"
    ]
    private static let privadosCargo: Set<String> = [
        "credential", "credentials", "token", "tokens", "secret", "secrets", "password", "passwords", "auth"
    ]
    private static let bibliotecaPython: Set<String> = ["py", "pyc", "pyi", "h", "dylib", "so"]
    private static let piezasSDK: Set<String> = ["android.jar", "lib/d8.jar", "lib/apksigner.jar", "aapt2", "zipalign",
                                                "NOTICE.txt", "lib64/libc++.1.dylib", "lib64/libc++.dylib", "lib64/libc++abi.1.dylib"]

    private func marcador(_ relativa: String, limite: Int = 4096) -> Data? {
        ProgramaMaximo.leer(raiz + "/" + relativa, maximo: limite)
    }

    func raizVigente() -> Bool {
        var s = stat()
        guard lstat(raiz, &s) == 0, s.st_dev == dispositivo, s.st_ino == inodo,
              s.st_uid == getuid(), s.st_mode & S_IFMT == S_IFDIR, s.st_mode & 0o022 == 0,
              Rutas.real(URL(fileURLWithPath: raiz)) == raiz else { return false }
        switch tipo {
        case .openCode, .cargo: return true
        case .indiceCargo:
            // La raíz es únicamente .cache. La configuración vecina identifica el
            // registro público y nunca forma parte del lote de compresión.
            guard let datos = ProgramaMaximo.leer(Rutas.padre(raiz) + "/config.json", maximo: 4096),
                  let config = try? JSONSerialization.jsonObject(with: datos) as? [String: String]
            else { return false }
            return config == ["dl": "https://static.crates.io/crates", "api": "https://crates.io"]
        case .gemini(let version):
            guard let binario = Compresor.EstadoArchivo(ruta: raiz + "/bin/python" + version),
                  binario.esRegular, binario.modo & 0o111 != 0,
                  let bytes = ProgramaMaximo.leer(raiz + "/bin/python" + version, maximo: 32, prefijo: true),
                  ProgramaMaximo.machO(bytes, tamano: binario.tamano, biblioteca: false)
            else { return false }
            return Rutas.esCarpeta(URL(fileURLWithPath: raiz + "/lib/python" + version))
        case .tecla:
            guard let datos = marcador("source.properties"), let texto = String(data: datos, encoding: .utf8),
                  texto.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("Pkg.Revision=") })
            else { return false }
            return ["android.jar", "lib/d8.jar"].contains {
                ProgramaMaximo.leer(raiz + "/" + $0, maximo: 4, prefijo: true) == Data([0x50, 0x4b, 3, 4])
            }
        }
    }

    /// Los índices sparse v3 de crates.io son tablas de versiones y metadatos.
    /// El nombre de cada paquete determina tanto su ruta como los registros
    /// del archivo. Ante un formato nuevo o truncado, se conserva todo intacto.
    static func rutaIndice(_ nombre: String) -> String {
        let prefijo: String
        switch nombre.count {
        case 1, 2: prefijo = String(nombre.count)
        case 3: prefijo = "3/\(nombre.prefix(1))"
        default: prefijo = "\(nombre.prefix(2))/\(nombre.dropFirst(2).prefix(2))"
        }
        return prefijo + "/" + nombre
    }

    static func entradaPublica(_ ruta: String, relativa: String, estado: stat,
                               paquete: String? = nil) -> (valida: Bool, huella: String?) {
        let nombre = Rutas.nombre(relativa)
        guard estado.st_mode & 0o111 == 0, !privadosCargo.contains(nombre),
              nombre.range(of: #"^[a-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil else { return (false, nil) }
        guard relativa == rutaIndice(nombre),
              let datos = ProgramaMaximo.leer(ruta, maximo: 16 * 1024 * 1024, estado: estado),
              datos.count == estado.st_size, datos.starts(with: [3, 2, 0, 0, 0]), datos.last == 0 else { return (false, nil) }
        var resto = datos.dropFirst(5)
        func campo() -> Data? {
            guard let fin = resto.firstIndex(of: 0), fin > resto.startIndex else { return nil }
            defer { resto = resto[(fin + 1)...] }
            return resto[..<fin]
        }
        guard let etiqueta = campo(), etiqueta.starts(with: "etag: ".utf8), !resto.isEmpty else { return (false, nil) }
        struct Ficha: Decodable { let name: String, vers: String, cksum: String? }
        var huella: String?
        let lector = JSONDecoder()
        while !resto.isEmpty {
            guard let version = campo(), let json = campo(),
                  let ficha = try? lector.decode(Ficha.self, from: json),
                  ficha.name.lowercased() == nombre, version.elementsEqual(ficha.vers.utf8)
            else { return (false, nil) }
            if paquete == ficha.name + "-" + ficha.vers {
                guard huella == nil, let h = ficha.cksum,
                      h.range(of: #"^[a-f0-9]{64}\z"#, options: .regularExpression) != nil
                else { return (false, nil) }
                huella = h
            }
        }
        return (true, huella)
    }

    /// Se ejecuta en los dos recorridos. Una ruta nueva tampoco pasa la segunda
    /// búsqueda, que exige el EstadoArchivo aprobado en la vista previa.
    func admite(_ ruta: String, estado s: stat) -> Bool {
        guard ruta.hasPrefix(raiz + "/"), s.st_dev == dispositivo, s.st_uid == getuid(),
              s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o6022 == 0, s.st_nlink == 1,
              s.st_flags & UInt32(SF_DATALESS | UF_COMPRESSED) == 0 else { return false }
        let relativa = String(ruta.dropFirst(raiz.count + 1))
        let partes = relativa.split(separator: "/")
        guard !partes.isEmpty, partes.allSatisfy({ !$0.hasPrefix(".") && !Seguridad.nombreProtegido(String($0)) })
        else { return false }
        switch tipo {
        case .openCode:
            return partes.count == 1 && relativa.hasPrefix("sh_") && relativa.hasSuffix(".out") && s.st_mode & 0o111 == 0
        case .cargo:
            let ext = (relativa as NSString).pathExtension.lowercased()
            guard partes.count > 1, let paquete = partes.first,
                  Self.fuentes.contains(ext) || (Self.documentos.contains(ext) && s.st_mode & 0o111 == 0),
                  !partes.contains(where: { $0.lowercased().split(separator: ".").contains { Self.privadosCargo.contains(String($0)) } }),
                  let ok = marcador("\(paquete)/.cargo-ok", limite: 256),
                  let sello = try? JSONDecoder().decode([String: Int].self, from: ok),
                  sello == ["v": 1],
                  let manifiesto = ProgramaMaximo.leer(raiz + "/\(paquete)/Cargo.toml", maximo: 1024, prefijo: true)
            else { return false }
            return String(decoding: manifiesto, as: UTF8.self).split(whereSeparator: \.isNewline).contains("[package]")
        case .indiceCargo:
            return Self.entradaPublica(ruta, relativa: relativa, estado: s).valida
        case .gemini(let version):
            if relativa == "bin/python" + version { return true }
            guard relativa.hasPrefix("lib/python\(version)/") || relativa == "lib/libpython\(version).dylib"
                    || relativa.hasPrefix("include/python\(version)/") else { return false }
            return Self.bibliotecaPython.contains((relativa as NSString).pathExtension.lowercased())
        case .tecla:
            guard Self.piezasSDK.contains(relativa) else { return false }
            if relativa == "NOTICE.txt" { return true }
            guard let magia = ProgramaMaximo.leer(ruta, maximo: 4, prefijo: true, estado: s) else { return false }
            if relativa.hasSuffix(".jar") { return magia == Data([0x50, 0x4b, 3, 4]) }
            return magia == Data([0xcf, 0xfa, 0xed, 0xfe]) || magia == Data([0xca, 0xfe, 0xba, 0xbe])
        }
    }

    func disponible(_ procesos: Procesos) -> Bool {
        guard procesos.fiable, raizVigente(), procesos.quienUsa(tipo.uso) == nil,
              procesos.usando(tipo == .indiceCargo ? Rutas.padre(raiz) : raiz) == nil else { return false }
        if tipo == .tecla && procesos.gradleCompilando { return false }
        return true
    }

    func permite(_ el: Elemento, maximo: Bool, procesos: Procesos, ahora: Date = Date()) -> Bool {
        guard maximo, el.nivel == .maximo, el.riesgo == .seguro, !el.desmarcadoAMano,
              el.accion == .comprimir(compresion), el.rutas.map(\.path) == [raiz],
              el.enUso == tipo.uso, el.prevision?.archivos.isEmpty == false,
              disponible(procesos) else { return false }
        if tipo == .openCode {
            guard let cambio = el.cambioAnalizado,
                  ArchivosMaximo.salidaVigente(raiz, limite: min(cambio, ahora.addingTimeInterval(-86400))) == cambio
            else { return false }
        }
        return true
    }

    private static func raicesCargo(_ casa: URL) -> [(Tipo, URL)] {
        var raices: [(Tipo, URL)] = []
        for sub in ["src", "index"] {
            let base = casa.appendingPathComponent(".cargo/registry/" + sub)
            guard Rutas.real(base) == base.path else { continue }
            for indice in Rutas.hijos(base)
            where indice.lastPathComponent.range(of: #"^index\.crates\.io-[0-9a-f]{16}\z"#, options: .regularExpression) != nil {
                raices.append(sub == "src" ? (.cargo, indice) : (.indiceCargo, indice.appendingPathComponent(".cache")))
            }
        }
        return raices
    }

    struct PendienteCargo: Sendable {
        let tipo: Tipo
        let ruta: String
        let ahorro: Int64
        let disponibleDesde: Date
    }

    /// Estimación de lectura sin elemento ejecutable. Se aplican los mismos
    /// filtros y el mínimo del lote. La ejecución exige un análisis nuevo.
    static func pendientesCargo(procesos: Procesos, casa: URL = Rutas.home, ahora: Date = Date()) -> [PendienteCargo] {
        guard procesos.fiable else { return [] }
        var salida: [PendienteCargo] = []
        for (tipo, url) in raicesCargo(casa) {
            guard let local = Self(tipo, url), local.disponible(procesos) else { continue }
            let comp = local.compresion
            let espera = comp.minDias * 86_400
            let b = Compresor.buscar(comp, abiertos: procesos.abiertos, ahora: ahora.addingTimeInterval(espera))
            guard b.ahorro >= minimo else { continue }
            func fecha(_ c: Compresor.Candidato) -> Date {
                Date(timeIntervalSince1970: Double(max(c.estado.cambiado.s, c.estado.modificado.s)) + espera)
            }
            let candidatos = b.candidatos.sorted { fecha($0) < fecha($1) }
            var suma: Int64 = 0
            guard let primero = candidatos.first(where: { suma += $0.ahorro; return suma >= minimo }) else { continue }
            let umbral = fecha(primero)
            for c in candidatos {
                let desde = max(umbral, fecha(c))
                if desde > ahora {
                    salida.append(PendienteCargo(tipo: tipo, ruta: c.ruta, ahorro: c.ahorro, disponibleDesde: desde))
                }
            }
        }
        return salida
    }

    static func elementos(procesos: Procesos, casa: URL = Rutas.home, ahora: Date = Date()) -> [Elemento] {
        guard procesos.fiable else { return [] }
        var resultado: [Elemento] = []
        func agregar(_ tipo: Tipo, _ url: URL, cambio: Date? = nil) {
            guard let local = Self(tipo, url), local.disponible(procesos) else { return }
            let comp = local.compresion
            let b = Compresor.buscar(comp, abiertos: procesos.abiertos, ahora: ahora)
            guard b.ahorro >= minimo else { return }
            let prevision = PrevisionCompresion(b.candidatos.map {
                .init(ruta: $0.ruta, ahorro: $0.ahorro, estado: $0.estado)
            }, ocupan: b.ocupan)
            resultado.append(Elemento(
                nombre: "Comprimir \(tipo.nombre)", detalle: "\(Formato.numero(b.candidatos.count)) archivos estables durante un día o más.",
                consecuencia: "Conserva el contenido en su ruta original. Comprimirlo y verificarlo requiere tiempo de procesador.",
                rutas: [url], tamano: b.ahorro, tamanoFijo: b.ahorro, ultimoUso: b.masReciente,
                categoria: .comprimir, riesgo: .seguro, seleccionado: true, accion: .comprimir(comp),
                motivos: [.bien("archivebox", "Compresión sin pérdida", "Solo se incluyen archivos identificados con bloques privados.")],
                enUso: tipo.uso, dueno: tipo.uso.descripcion, nivel: .maximo, costes: [.tiempoCPU],
                cambioAnalizado: cambio, prevision: prevision))
        }
        for grupo in ArchivosMaximo.salidas(casa: casa, hasta: ahora.addingTimeInterval(-86400)) {
            agregar(.openCode, grupo.rutaPrincipal, cambio: grupo.cambioAnalizado)
        }
        for (tipo, url) in raicesCargo(casa) { agregar(tipo, url) }
        for version in Rutas.hijos(casa.appendingPathComponent(".gemini/python-runtime")) {
            let nombre = version.lastPathComponent
            guard nombre.range(of: #"^cpython-3\.[0-9]{1,2}\.[0-9]{1,3}\+[0-9]{8}\z"#, options: .regularExpression) != nil else { continue }
            let python = nombre.dropFirst("cpython-".count).split(separator: ".").prefix(2).joined(separator: ".")
            agregar(.gemini(python), version.appendingPathComponent("python"))
        }
        for sdk in Rutas.hijos(casa.appendingPathComponent(".cache/tecla-sdk"))
        where sdk.lastPathComponent.range(of: #"^android-[0-9]{1,3}\z"#, options: .regularExpression) != nil {
            agregar(.tecla, sdk)
        }
        return resultado
    }
}
