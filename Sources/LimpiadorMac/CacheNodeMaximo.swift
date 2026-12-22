import CryptoKit
import Darwin
import Foundation
import zlib

/// Solo bytecode desechable en la T privada de Darwin. No se buscan
/// instalaciones de Node, directorios de proyecto ni cachés personalizadas.
enum CacheNodeMaximo {
    static let uso = EnUso.programas(nombre: "Node.js", ejecutables: ["node", "nodejs", "node.exe"])
    private static let nombre = "Caché de compilación de Node.js"
    static var raiz: URL? {
        Rutas.temporalesDelSistema.first { $0.hasSuffix("/T") }
            .map { URL(fileURLWithPath: $0).appendingPathComponent("node-compile-cache") }
    }
    private static let reservas = ReservasMaximo(raices: raiz.map { [$0.path] } ?? [])
    static func afecta(_ u: URL) -> Bool { reservas.afecta(u.standardizedFileURL.path) }

    private static func valida(_ u: URL) -> Bool {
        guard let base = raiz, u.deletingLastPathComponent().path == base.path else { return false }
        return u.lastPathComponent.range(of: #"^v24\.[0-9]{1,2}\.[0-9]{1,2}-arm64-[a-f0-9]{8}-"# +
            String(getuid()) + #"\z"#, options: .regularExpression) != nil
    }

    static func reconoce(_ el: Elemento) -> Bool {
        el.huellaNode?.count == 32 && el.nombre == nombre && el.rutas.count == 1 && valida(el.rutas[0])
            && el.enUso == uso && el.categoria == .sistema && el.accion == .borrar && el.nivel == .maximo
            && el.horasQuieto == nil && el.huellaPrueba == nil
    }

    private static func bytecode(_ datos: Data) -> Bool {
        guard datos.count >= 24 else { return false }
        return datos.withUnsafeBytes { b in
            func campo(_ offset: Int) -> UInt32 { UInt32(littleEndian: b.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            guard campo(0) == 0x8adfdbb2, campo(8) == datos.count - 20, campo(20) == 0xc0de0689,
                  let carga = b.bindMemory(to: Bytef.self).baseAddress else { return false }
            return crc32(0, carga.advanced(by: 20), uInt(datos.count - 20)) == campo(16)
        }
    }

    private static func inactiva(_ p: Procesos, _ base: URL) -> Bool {
        p.fiable && p.abiertos.leidos && p.quienUsa(uso) == nil && p.usando(base.path) == nil
    }

    private static func revisar(_ u: URL, limite: Date) -> Elemento? {
        guard let base = raiz, valida(u), Seguridad.sePuedeBorrar(u),
              let disco = Compresor.EstadoArchivo(ruta: Rutas.home.path)?.dispositivo,
              CachesMaximo200.directorio(base), CachesMaximo200.directorio(u) else { return nil }
        func estado(_ ruta: String, _ tipo: mode_t) -> stat? {
            var s = stat()
            guard lstat(ruta, &s) == 0, s.st_uid == getuid(), s.st_dev == disco, s.st_mode & S_IFMT == tipo,
                  s.st_flags & (Clonador.banderasProhibidas | UInt32(UF_COMPRESSED)) == 0,
                  s.st_mode & 0o6022 == 0 else { return nil }
            func segundos(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
            return max(segundos(s.st_mtimespec), segundos(s.st_ctimespec)) <= limite.timeIntervalSince1970 ? s : nil
        }
        guard let padre = estado(base.path, S_IFDIR), let carpeta = estado(u.path, S_IFDIR),
              let lista = try? FileManager.default.contentsOfDirectory(atPath: u.path),
              (1...8_192).contains(lista.count) else { return nil }
        var firma = SHA256()
        firma.update(data: OportunidadesMaximo.identidad(base.path, padre))
        firma.update(data: OportunidadesMaximo.identidad(u.path, carpeta))
        var bytes: Int64 = 0
        for hoja in lista.sorted() {
            let ruta = u.path + "/" + hoja
            guard hoja.range(of: #"^[a-f0-9]{8}\z"#, options: .regularExpression) != nil,
                  let s = estado(ruta, S_IFREG), s.st_nlink == 1, s.st_mode & 0o777 == 0o600,
                  s.st_blocks > 0, (24...8_388_608).contains(s.st_size),
                  bytes + s.st_size <= 128 * 1024 * 1024,
                  let bloques = Privado.consultar(ruta), bloques.copias <= 1, bloques.privado >= s.st_blocks * 512,
                  let datos = ProgramaMaximo.leer(ruta, maximo: Int(s.st_size), estado: s),
                  datos.count == s.st_size, bytecode(datos),
                  let fin = estado(ruta, S_IFREG), Compresor.EstadoArchivo(fin).sinCambios(desde: .init(s)) else { return nil }
            firma.update(data: OportunidadesMaximo.identidad(ruta, s))
            firma.update(data: datos)
            bytes += s.st_blocks * 512
        }
        guard let final = estado(u.path, S_IFDIR), Compresor.EstadoArchivo(final).sinCambios(desde: .init(carpeta)),
              let actual = estado(base.path, S_IFDIR), Compresor.EstadoArchivo(actual).sinCambios(desde: .init(padre))
        else { return nil }
        return Elemento(nombre: nombre, detalle: "Bytecode temporal verificado de Node.js 24 con dos horas sin cambios.",
            consecuencia: "Node.js lo recompilará cuando haga falta.", rutas: [u], tamanosRutas: [bytes], tamano: bytes,
            liberable: bytes, liberablesRutas: [bytes], categoria: .sistema, riesgo: .seguro, seleccionado: true,
            enUso: uso, dueno: "Node.js", nivel: .maximo, siempreVisible: true, huellaNode: Data(firma.finalize()))
    }

    static func candidatos(procesos p: Procesos, ahora: Date = Date()) -> [Elemento] {
        guard let base = raiz, inactiva(p, base), CachesMaximo200.directorio(base),
              let hijos = try? FileManager.default.contentsOfDirectory(atPath: base.path),
              hijos.count <= 32 else { return [] }
        return hijos.sorted().compactMap { revisar(base.appendingPathComponent($0), limite: ahora.addingTimeInterval(-7200)) }
    }

    static func permite(_ el: Elemento, procesos p: Procesos, ahora: Date = Date()) -> Bool {
        guard reconoce(el), el.marcable, !el.desmarcadoAMano, el.riesgo == .seguro, let base = raiz, inactiva(p, base),
              let nuevo = revisar(el.rutas[0], limite: min(el.creadoParaAnalisis, ahora.addingTimeInterval(-7200)))
        else { return false }
        return el.huellaNode == nuevo.huellaNode && el.tamanosRutas == nuevo.tamanosRutas
            && el.liberablesRutas == nuevo.liberablesRutas
    }
}
