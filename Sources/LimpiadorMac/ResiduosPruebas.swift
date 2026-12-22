import CryptoKit
import Darwin
import Foundation

/// Al retirar los dominios temporales de estas dos suites, cfprefsd podía
/// dejar un plist binario vacío. No se interpretan preferencias con valores.
enum ResiduosPruebas {
    private static let prefijos = ["prueba.maximo.", "pruebas.limpiador."]
    private static let vacio = try? PropertyListSerialization.data(fromPropertyList: [String: String](),
                                                                  format: .binary, options: 0)
    private static let uso = EnUso.programas(nombre: "Pruebas de LimpiadorMac",
        ejecutables: ["xctest", "swift-test", "xcodebuild", "limpiadormacpackagetests"])

    private static func conocido(_ nombre: String) -> Bool {
        guard let inicio = prefijos.first(where: { nombre.hasPrefix($0) }), nombre.hasSuffix(".plist") else { return false }
        let id = String(nombre.dropFirst(inicio.count).dropLast(6))
        guard let uuid = UUID(uuidString: id), uuid.uuidString == id else { return false }
        return uuid.uuid.6 >> 4 == 4 && uuid.uuid.8 >> 6 == 2
    }

    private static func afecta(_ url: URL, casa: URL) -> Bool {
        let base = casa.appendingPathComponent("Library/Preferences").standardizedFileURL.path.lowercased()
        let ruta = url.standardizedFileURL.path.lowercased()
        guard ruta.hasPrefix(base + "/") else { return ruta == base }
        let nombre = ruta.dropFirst(base.count + 1)
        return prefijos.contains { nombre.hasPrefix($0) }
    }

    static func afecta(_ url: URL) -> Bool { afecta(url, casa: Rutas.home) }

    private static func titulo(_ url: URL) -> String {
        "Preferencia de prueba vacía · " + url.lastPathComponent
    }

    private static func reconoce(_ el: Elemento, casa: URL) -> Bool {
        guard el.huellaPrueba?.count == 32, el.accion == .borrar, el.nivel == .maximo,
              el.categoria == .sistema, el.enUso == uso, el.horasQuieto == nil,
              el.rutas.count == 1, let u = el.rutas.first, u.isFileURL, conocido(u.lastPathComponent),
              u.path == casa.appendingPathComponent("Library/Preferences/" + u.lastPathComponent).path
        else { return false }
        return el.nombre == titulo(u)
    }

    static func reconoce(_ el: Elemento) -> Bool { reconoce(el, casa: Rutas.home) }

    private static func carpeta(_ casa: URL, _ p: Procesos) -> URL? {
        guard p.fiable, p.abiertos.leidos, p.quienUsa(uso) == nil,
              !p.lineas.contains(where: { $0.lowercased().contains("limpiadormacpackagetests") }) else { return nil }
        let dir = casa.appendingPathComponent("Library/Preferences")
        for u in [casa, dir.deletingLastPathComponent(), dir] {
            var st = stat()
            guard lstat(u.path, &st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == S_IFDIR,
                  st.st_mode & 0o022 == 0, Rutas.real(u) == u.path else { return nil }
        }
        return dir
    }

    private static func inspeccionar(_ u: URL, procesos p: Procesos, limite: Date) -> Elemento? {
        let dominio = u.deletingPathExtension().lastPathComponent.lowercased()
        guard let vacio, vacio.count == 42, conocido(u.lastPathComponent),
              Seguridad.sePuedeBorrar(u), !BorradoVerificado.dentroDeAplicacion(u),
              !p.lineas.contains(where: { $0.contains(dominio) }), p.usando(u.path) == nil else { return nil }
        let fd = open(u.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = stat(), padre = stat(), final = stat()
        func cambio(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o7777 == 0o600,
              s.st_uid == getuid(), s.st_nlink == 1, s.st_flags == 0, s.st_size == vacio.count,
              s.st_blocks > 0, s.st_blocks <= 8,
              lstat(u.deletingLastPathComponent().path, &padre) == 0, padre.st_dev == s.st_dev,
              max(cambio(s.st_ctimespec), cambio(s.st_mtimespec)) <= limite.timeIntervalSince1970 else { return nil }
        // Excluir, entre otros, archivos con recursos, etiquetas o comentarios del usuario.
        var atributos = [CChar](repeating: 0, count: 256)
        let n = flistxattr(fd, &atributos, atributos.count, 0)
        guard n >= 0, atributos.prefix(n).split(separator: 0).allSatisfy({
            ["com.apple.macl", "com.apple.quarantine", "com.apple.provenance"].contains(String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }) else { return nil }
        var bytes = [UInt8](repeating: 0, count: vacio.count)
        let asignado = Int64(s.st_blocks) * 512
        guard read(fd, &bytes, bytes.count) == bytes.count, Data(bytes) == vacio,
              let bloques = Privado.consultar(u.path), bloques.copias <= 1, bloques.privado >= asignado,
              lstat(u.path, &final) == 0,
              Compresor.EstadoArchivo(final).sinCambios(desde: .init(s)) else { return nil }
        let huella = SHA256.hash(data: OportunidadesMaximo.identidad(u.path, s) + vacio)
        return Elemento(nombre: titulo(u), detalle: "Dominio temporal vacío de las pruebas de LimpiadorMac, sin cambios desde hace al menos un día.",
                        consecuencia: "Se elimina solo este archivo de prueba sin valores.",
                        rutas: [u], tamanosRutas: [asignado], tamano: asignado, liberable: asignado,
                        liberablesRutas: [asignado], categoria: .sistema, riesgo: .seguro, seleccionado: true,
                        enUso: uso, nivel: .maximo, siempreVisible: true, huellaPrueba: Data(huella))
    }

    static func candidatos(casa: URL = Rutas.home, procesos: Procesos, ahora: Date = Date()) -> [Elemento] {
        guard let dir = carpeta(casa, procesos),
              let lista = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return lista.filter(conocido).sorted().compactMap {
            inspeccionar(dir.appendingPathComponent($0), procesos: procesos, limite: ahora.addingTimeInterval(-86_400))
        }
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos,
                        casa: URL = Rutas.home, ahora: Date = Date()) -> Bool {
        guard reconoce(el, casa: casa), maximo, el.riesgo == .seguro, el.marcable, !el.desmarcadoAMano,
              let dir = carpeta(casa, procesos),
              let nuevo = inspeccionar(dir.appendingPathComponent(el.rutaPrincipal.lastPathComponent), procesos: procesos,
                                      limite: min(el.creadoParaAnalisis, ahora.addingTimeInterval(-86_400))) else { return false }
        return el.huellaPrueba == nuevo.huellaPrueba && el.tamanosRutas == nuevo.tamanosRutas
            && el.liberablesRutas == nuevo.liberablesRutas
    }
}
