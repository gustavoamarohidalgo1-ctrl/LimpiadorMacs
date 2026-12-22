import CryptoKit
import Darwin
import Foundation

extension Escaner {
    func cachesSelectivas(_ c: Contexto) -> [Elemento] {
        CachesSelectivas.candidatos(casa: Rutas.home, procesos: c.procesos)
    }
}

/// Una ruta por casilla. Nunca se entrega la carpeta del gestor al borrador.
/// En particular, los entornos instalados con uv --link-mode=symlink pueden
/// depender de archive-v0 aunque el propio archivo tenga un solo enlace duro.
enum CachesSelectivas {
    private static let uv = ".cache/uv"
    private static let pypi = uv + "/simple-v24/pypi"
    private static let electron = "Library/Caches/electron"
    private static let usoUV = EnUso.programas(nombre: "uv", ejecutables: ["uv", "uvx", "pip", "pip3"])
    private static let usoElectron = EnUso.programas(nombre: "Electron",
        ejecutables: ["electron", "electron-builder", "electron-rebuild", "npm", "npx", "pnpm", "yarn"])

    // Metadatos públicos de https://api.github.com/repos/electron/electron/releases/tags/v45.3.4
    // y https://unpkg.com/electron@45.3.4/checksums.json. No confiar en un
    // manifiesto que el mismo proceso pueda escribir junto a un ZIP desconocido.
    private static let version = "45.3.4"
    private static let directorioElectron: String = {
        let origen = "https://github.com/electron/electron/releases/download/v" + version
        let id = SHA256.hash(data: Data(origen.utf8)).map { String(format: "%02x", $0) }.joined()
        return electron + "/" + id
    }()
    private static let descargas: [String: (longitud: Int64, sha256: String)] = [
        "electron-v45.3.4-darwin-arm64.zip": (120_975_664, "f3ac0124c48a6cc3aa9332caca0e913cc478cd3610a378881729ca33452caa72"),
        "electron-v45.3.4-darwin-x64.zip": (125_133_084, "c78311efcf842a973238c44a28a899592c9cc38727bb96660aca9bbeb9bf6b3d")
    ]

    static func zipOficial(_ nombre: String, longitud: Int64, sha256: @autoclosure () -> String?) -> Bool {
        guard let oficial = descargas[nombre], longitud == oficial.longitud else { return false }
        return sha256() == oficial.sha256
    }

    private enum Archivo {
        case indice(String), zip(String)

        init?(_ u: URL, casa: URL) {
            guard u.isFileURL, (u.host ?? "").isEmpty else { return nil }
            let padre = u.deletingLastPathComponent().path
            if padre == casa.appendingPathComponent(pypi).path,
               u.lastPathComponent.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*\.rkyv\z"#, options: .regularExpression) != nil {
                self = .indice(u.deletingPathExtension().lastPathComponent)
            } else if padre == casa.appendingPathComponent(directorioElectron).path,
                      descargas[u.lastPathComponent] != nil {
                self = .zip(u.lastPathComponent)
            } else { return nil }
        }

        var uso: EnUso {
            switch self {
            case .indice: return usoUV
            case .zip: return usoElectron
            }
        }

        var nombre: String {
            switch self {
            case .indice(let paquete): return "Índice de uv · " + paquete
            case .zip(let nombre): return "Descarga de Electron · " + nombre
            }
        }

        func elemento(_ u: URL, bytes: Int64) -> Elemento {
            let detalle: String, dueno: String
            switch self {
            case .indice:
                detalle = "Índice público de PyPI guardado por uv. Se conservan los paquetes, los entornos y las herramientas."
                dueno = "uv"
            case .zip:
                detalle = "ZIP de la distribución oficial de Electron. Se comprobaron la ruta de descarga, el tamaño y la huella SHA-256."
                dueno = "Electron"
            }
            return Elemento(nombre: nombre, detalle: detalle,
                consecuencia: "Si vuelve a hacer falta, \(dueno) necesitará conexión para descargarlo de nuevo.",
                rutas: [u], tamanosRutas: [bytes], tamano: bytes, categoria: .desarrollo, riesgo: .seguro,
                seleccionado: true, enUso: uso, dueno: dueno, nivel: .maximo, siempreVisible: true)
        }
    }

    /// uv 0.12, DataWithCachePolicy: carga rkyv, política HTTP y longitud
    /// de la política como u64 little-endian. Otros formatos quedan fuera.
    static func indicePublico(_ datos: Data, paquete: String) -> Bool {
        guard datos.count >= 256 else { return false }
        let largo = datos.suffix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (128...65_536).contains(largo), largo < UInt64(datos.count - 8) else { return false }
        let cuerpo = datos.dropLast(Int(largo) + 8)
        let politica = datos.dropLast(8).suffix(Int(largo))
        let normalizado = paquete.replacingOccurrences(of: "-", with: "_")
        return politica.starts(with: "https://pypi.org/simple/\(paquete)/".utf8)
            && politica.range(of: Data("application/vnd.pypi.simple.v1+json".utf8)) != nil
            && cuerpo.count.isMultiple(of: 8) && cuerpo.contains(0)
            && cuerpo.starts(with: "https://files.pythonhosted.org/packages/".utf8)
            && cuerpo.range(of: Data("/\(normalizado)-".utf8)) != nil
            && cuerpo.range(of: Data(".whl".utf8)) != nil
    }

    private static func libre(_ raiz: URL, uso: EnUso, procesos p: Procesos) -> Bool {
        guard p.fiable, p.abiertos.leidos, p.quienUsa(uso) == nil, p.usando(raiz.path) == nil else { return false }
        // Los gestores también pueden ejecutarse a través de Node o Python.
        let patrones = uso == usoUV ? [" -m uv ", " -m pip ", "/uv ", "/uvx "]
            : ["@electron/get", "electron/install.js", "electron-builder", "/npm-cli.js", "/pnpm.cjs", "/yarn.js"]
        return !p.lineas.contains { linea in patrones.contains { linea.contains($0) } }
    }

    private static func raizUV(_ casa: URL) -> Bool {
        let raiz = casa.appendingPathComponent(uv)
        guard CachesMaximo200.directorio(raiz),
              let marca = ProgramaMaximo.leer(raiz.path + "/CACHEDIR.TAG", maximo: 4096),
              marca.starts(with: "Signature: 8a477f597d28d172789f06886806bc55".utf8)
        else { return false }
        return CachesMaximo200.directorio(casa.appendingPathComponent(pypi))
    }

    private static func comprobar(_ u: URL, tipo: Archivo, casa: URL, hasta: Date) -> Int64? {
        var s = stat(), hogar = stat()
        guard lstat(casa.path, &hogar) == 0, lstat(u.path, &s) == 0,
              s.st_dev == hogar.st_dev, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(),
              s.st_nlink == 1, s.st_mode & 0o6133 == 0, s.st_flags & Clonador.banderasProhibidas == 0,
              s.st_size > 0, s.st_blocks > 0, Rutas.real(u) == u.path,
              Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9 <= hasta.timeIntervalSince1970,
              Double(s.st_ctimespec.tv_sec) + Double(s.st_ctimespec.tv_nsec) / 1e9 <= hasta.timeIntervalSince1970
        else { return nil }
        switch tipo {
        case .indice(let paquete):
            guard let datos = ProgramaMaximo.leer(u.path, maximo: 16 * 1024 * 1024, estado: s),
                  datos.count == s.st_size, indicePublico(datos, paquete: paquete) else { return nil }
        case .zip(let nombre):
            guard zipOficial(nombre, longitud: s.st_size, sha256: Huella.sha256(u)) else { return nil }
        }
        var posterior = stat()
        guard lstat(u.path, &posterior) == 0,
              Compresor.EstadoArchivo(posterior).sinCambios(desde: .init(s)) else { return nil }
        return Int64(s.st_blocks) * 512
    }

    static func candidatos(casa: URL, procesos: Procesos, ahora: Date = Date()) -> [Elemento] {
        var rutas: [URL] = []
        if raizUV(casa), libre(casa.appendingPathComponent(uv), uso: usoUV, procesos: procesos) {
            rutas += Rutas.hijos(casa.appendingPathComponent(pypi))
        }
        let destino = casa.appendingPathComponent(directorioElectron)
        if CachesMaximo200.directorio(destino), libre(casa.appendingPathComponent(electron), uso: usoElectron, procesos: procesos) {
            rutas += descargas.keys.map { destino.appendingPathComponent($0) }
        }
        let limite = ahora.addingTimeInterval(-1800)
        return rutas.sorted { $0.path < $1.path }.compactMap { u in
            guard let tipo = Archivo(u, casa: casa),
                  let bytes = comprobar(u, tipo: tipo, casa: casa, hasta: limite) else { return nil }
            return tipo.elemento(u, bytes: bytes)
        }
    }

    private static func reconocer(_ el: Elemento, casa: URL) -> Archivo? {
        guard el.accion == .borrar, el.categoria == .desarrollo, el.nivel == .maximo, el.riesgo == .seguro,
              el.rutas.count == 1, let tipo = Archivo(el.rutas[0], casa: casa),
              el.nombre == tipo.nombre, el.enUso == tipo.uso, !el.desmarcadoAMano else { return nil }
        return tipo
    }

    static func reconoce(_ el: Elemento) -> Bool { reconocer(el, casa: Rutas.home) != nil }

    static func permite(_ el: Elemento, procesos: Procesos) -> Bool {
        if reconoce(el), !el.marcable { return false }
        return permite(el, procesos: procesos, casa: Rutas.home)
    }

    static func permite(_ el: Elemento, procesos: Procesos, casa: URL, ahora: Date = Date()) -> Bool {
        // Una regla genérica, un lote antiguo o una lista ampliada no pueden
        // llevarse ni las raíces reservadas ni los archivos que cuelgan de ellas.
        let reservas = ReservasMaximo(raices: [uv, electron].map { casa.appendingPathComponent($0).path })
        guard el.rutas.contains(where: { reservas.afecta($0.standardizedFileURL.path) }) else {
            return !el.nombre.hasPrefix("Índice de uv · ") && !el.nombre.hasPrefix("Descarga de Electron · ")
        }
        guard let tipo = reconocer(el, casa: casa) else { return false }
        switch tipo {
        case .indice:
            guard raizUV(casa), libre(casa.appendingPathComponent(uv), uso: usoUV, procesos: procesos) else { return false }
        case .zip:
            guard CachesMaximo200.directorio(casa.appendingPathComponent(directorioElectron)),
                  libre(casa.appendingPathComponent(electron), uso: usoElectron, procesos: procesos) else { return false }
        }
        let limite = min(el.creadoParaAnalisis, ahora.addingTimeInterval(-1800))
        guard let bytes = comprobar(el.rutas[0], tipo: tipo, casa: casa, hasta: limite) else { return false }
        return el.tamanosRutas == [bytes]
    }
}
