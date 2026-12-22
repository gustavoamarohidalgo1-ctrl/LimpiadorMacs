import CryptoKit
import Darwin
import Foundation

/// Una versión descargada y su única entrada en el índice de Bun. El enlace
/// sale primero: cancelar entre las dos rutas nunca deja un enlace roto.
struct PaqueteCacheBun: Hashable, Sendable {
    let cache: String
    let nombre: String
    let rutas: [String]
    let bytes: Int64
    let ultimo: Date
    private let inventario: Data

    // Los iconos cloud-backup y database-backup activan la protección de
    // respaldos. Solo reconocer los conjuntos exactos publicados en npm 1.84.0.
    // Huella SHA-256 de las líneas ruta:sha256 ordenadas, separadas por LF,
    // obtenidas de los tarballs verificados con dist.integrity de cada paquete.
    private static let iconosPublicados = [
        "lucide-react-native@1.84.0": "8517884e2e6f1b1bcb40b1897f95895bdb96e088d3f8e9e2fc66506f08d42ae4",
        "lucide-solid@1.84.0": "af7debb4334ce847cac25f741beaaeb11b82b54656a428fd836bd75ece46a93c"
    ]

    private static func hex(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }

    private static let extensiones = Set("""
        js jsx ts tsx mjs mts cjs cts map json md txt css html svg yaml yml xml
        swift kt kts java cpp cc c h hpp m mm rb podspec gradle properties pro config
        def filters idl pbxproj props sln vcxproj xcscheme
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func archivoAdmitido(_ nombre: String) -> Bool {
        let n = nombre.lowercased()
        if ["license", "licence", "readme", "notice", "changelog", "authors"].contains(n) { return true }
        guard !["credentials.json", "google-services.json", "bun.lock", "bun.lockb"].contains(n),
              !n.hasPrefix("client_secret"), !n.hasPrefix("service-account") else { return false }
        return extensiones.contains((n as NSString).pathExtension)
    }

    private static func estado(_ ruta: String, tipo: mode_t) -> stat? {
        var s = stat()
        guard lstat(ruta, &s) == 0, s.st_mode & S_IFMT == tipo, s.st_uid == getuid(),
              s.st_flags & Clonador.banderasProhibidas == 0,
              tipo == S_IFLNK || s.st_mode & 0o6022 == 0 else { return nil }
        return s
    }

    init?(cache: String, ruta: String, hasta: Date) {
        guard cache.hasSuffix("/.bun/install/cache"), ruta.hasPrefix(cache + "/"),
              let raiz = Self.estado(cache, tipo: S_IFDIR),
              Rutas.real(URL(fileURLWithPath: cache)) == cache else { return nil }
        let relativo = String(ruta.dropFirst(cache.count + 1))
        guard relativo.range(of: #"^(?:@[a-z0-9][a-z0-9._-]{0,99}/)?[a-z0-9][a-z0-9._-]{0,127}@[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}@@@1\z"#,
                             options: .regularExpression) != nil else { return nil }
        let pieza = String(relativo.dropLast(4))
        guard let separador = pieza.lastIndex(of: "@") else { return nil }
        let id = String(pieza[..<separador]), version = String(pieza[pieza.index(after: separador)...])
        let indice = cache + "/" + id
        let enlace = indice + "/" + version + "@@@1"
        let pareja = [enlace, ruta]
        guard !Evaluador.pareceRespaldo(ruta), pareja.allSatisfy({
            let url = URL(fileURLWithPath: $0)
            return !BorradoVerificado.dentroDeAplicacion(url) && Seguridad.sePuedeBorrar(url)
        }), Self.estado(Rutas.padre(ruta), tipo: S_IFDIR) != nil,
            Self.estado(indice, tipo: S_IFDIR) != nil, Self.estado(ruta, tipo: S_IFDIR) != nil,
            Rutas.real(URL(fileURLWithPath: ruta)) == ruta, Rutas.real(URL(fileURLWithPath: indice)) == indice,
            let link = Self.estado(enlace, tipo: S_IFLNK), link.st_dev == raiz.st_dev, link.st_nlink == 1,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: enlace)) == ruta,
            let datos = ProgramaMaximo.leer(ruta + "/package.json", maximo: 1_000_000),
            let json = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
            json["name"] as? String == id, json["version"] as? String == version,
            json["bin"] == nil, json["workspaces"] == nil, json["private"] as? Bool != true else { return nil }

        func tiempo(_ t: timespec) -> TimeInterval {
            Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        }
        var ultimo = max(tiempo(link.st_ctimespec), tiempo(link.st_mtimespec))
        var primero = tiempo(link.st_ctimespec)
        var total: Int64 = 0, cantidad = 0
        var firma = SHA256()
        var iconos: [String] = []
        firma.update(data: OportunidadesMaximo.identidad(enlace, link))
        var pendientes = [ruta]
        while let p = pendientes.popLast() {
            guard let dir = Self.estado(p, tipo: S_IFDIR), dir.st_dev == raiz.st_dev,
                  Rutas.real(URL(fileURLWithPath: p)) == p,
                  let nombres = try? FileManager.default.contentsOfDirectory(atPath: p),
                  cantidad + nombres.count < 50_000 else { return nil }
            cantidad += nombres.count
            firma.update(data: OportunidadesMaximo.identidad(p, dir))
            ultimo = max(ultimo, tiempo(dir.st_ctimespec), tiempo(dir.st_mtimespec))
            primero = min(primero, tiempo(dir.st_ctimespec))
            for n in nombres.sorted() {
                let bajo = n.lowercased()
                guard !bajo.hasPrefix("."), !Seguridad.nombreProtegido(n), !BorradoVerificado.datoPersistente(bajo),
                      !["keychains", "node_modules"].contains(bajo),
                      !bajo.hasSuffix(".limpiadormac-respaldo") else { return nil }
                let f = p + "/" + n
                if Self.estado(f, tipo: S_IFDIR) != nil {
                    guard !Evaluador.pareceRespaldo("/" + n), !BorradoVerificado.componenteProtegido(n) else { return nil }
                    pendientes.append(f)
                    continue
                }
                guard Self.archivoAdmitido(n), let s = Self.estado(f, tipo: S_IFREG),
                      s.st_dev == raiz.st_dev, s.st_nlink == 1, s.st_mode & 0o111 == 0,
                      s.st_flags & UInt32(UF_COMPRESSED) == 0 else { return nil }
                if Evaluador.pareceRespaldo("/" + n) {
                    let relativa = String(f.dropFirst(ruta.count + 1))
                    guard Self.iconosPublicados[pieza] != nil, iconos.count < 16,
                          relativa.range(of: #"^dist/(esm|cjs|source|types)/icons/(database|cloud)-backup\.[a-z.]+\z"#,
                                         options: .regularExpression) != nil,
                          let datos = ProgramaMaximo.leer(f, maximo: 262_144, estado: s) else { return nil }
                    iconos.append(relativa + ":" + Self.hex(datos))
                }
                let ocupacion = Int64(s.st_blocks) * 512
                if ocupacion > 0 {
                    guard let info = Privado.consultar(f), info.privado >= ocupacion, info.copias <= 1 else { return nil }
                    total += ocupacion
                }
                firma.update(data: OportunidadesMaximo.identidad(f, s))
                ultimo = max(ultimo, tiempo(s.st_ctimespec), tiempo(s.st_mtimespec))
                primero = min(primero, tiempo(s.st_ctimespec))
            }
        }
        if !iconos.isEmpty || Self.iconosPublicados[pieza] != nil {
            guard Self.hex(Data(iconos.sorted().joined(separator: "\n").utf8)) == Self.iconosPublicados[pieza] else { return nil }
        }
        // Una modificación posterior aislada deja de parecer una extracción de Bun.
        guard total >= 1_000_000, ultimo <= hasta.timeIntervalSince1970, ultimo - primero <= 120 else { return nil }
        self.cache = cache
        nombre = pieza
        rutas = pareja
        bytes = total
        self.ultimo = Date(timeIntervalSince1970: ultimo)
        inventario = Data(firma.finalize())
    }
}
