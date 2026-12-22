import CryptoKit
import Foundation

/// La longitud de un módulo de Codex no cambia al compartirlo mediante APFS.
/// El informe mide bloques exclusivos, sin abrir archivos ni conservar rutas.
struct HuellaRuntimeCodex: Codable, Equatable, Sendable {
    static let ruta = "Library/Application Support/Codex/artifact-sessions/runtime-generations"
    let bytes: Int64
    let generaciones: Data

    /// Solo interesan generation-*/runtime/{bin,node_modules}. Un recorrido
    /// interrumpido o ilegible no debe parecer una caída a cero.
    static func medir(en casa: URL = Rutas.home, limite: Int = 100_000) -> Self? {
        let base = casa.appendingPathComponent(ruta)
        var raiz = stat(), usuario = stat()
        guard lstat(base.path, &raiz) == 0, raiz.st_mode & S_IFMT == S_IFDIR,
              raiz.st_uid == getuid(), Rutas.real(base) == base.path,
              lstat(casa.path, &usuario) == 0, raiz.st_dev == usuario.st_dev,
              let rutaC = strdup(base.path) else { return nil }
        defer { free(rutaC) }
        var args: [UnsafeMutablePointer<CChar>?] = [rutaC, nil]
        guard let fts = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(fts) }
        var vistos = 0, bytes: Int64 = 0
        var generaciones = [UInt64]()
        while true {
            errno = 0
            guard let e = fts_read(fts) else {
                var fin = stat()
                guard errno == 0, lstat(base.path, &fin) == 0, fin.st_dev == raiz.st_dev,
                      fin.st_ino == raiz.st_ino, fin.st_ctimespec.tv_sec == raiz.st_ctimespec.tv_sec,
                      fin.st_ctimespec.tv_nsec == raiz.st_ctimespec.tv_nsec else { return nil }
                // La huella cambia al sustituir una generación incluso si el
                // contenido y el tamaño asignado son idénticos.
                let ids = generaciones.sorted().map { String($0) }.joined(separator: ",")
                return Self(bytes: bytes, generaciones: Data(SHA256.hash(data: Data(ids.utf8))))
            }
            let tipo = Int32(e.pointee.fts_info)
            if tipo == FTS_DP { continue }
            vistos += 1
            guard vistos <= limite, tipo != FTS_DNR, tipo != FTS_ERR,
                  tipo != FTS_NS, tipo != FTS_DC else { return nil }
            guard tipo == FTS_D || tipo == FTS_F else { continue }
            let s = e.pointee.fts_statp.pointee
            guard s.st_dev == raiz.st_dev, s.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            let nivel = e.pointee.fts_level
            if tipo == FTS_D {
                if nivel == 0 { continue }
                let nombre = String(cString: e.pointee.fts_path + (Int(e.pointee.fts_pathlen) - Int(e.pointee.fts_namelen)))
                let valida: Bool
                switch nivel {
                case 1: valida = nombre.range(of: #"^generation-[a-zA-Z0-9_-]{1,64}\z"#, options: .regularExpression) != nil
                case 2: valida = nombre == "runtime"
                case 3: valida = nombre == "bin" || nombre == "node_modules"
                default: valida = !nombre.hasPrefix(".") && !nombre.lowercased().hasSuffix(".app")
                }
                if !valida || s.st_uid != getuid() {
                    guard fts_set(fts, e, FTS_SKIP) == 0 else { return nil }
                } else if nivel == 1 {
                    generaciones.append(s.st_ino)
                }
                continue
            }
            guard nivel >= 4, s.st_uid == getuid(), s.st_nlink == 1,
                  s.st_flags & UInt32(UF_COMPRESSED) == 0, s.st_blocks > 0 else { continue }
            guard let info = Privado.consultar(e.pointee.fts_path) else { return nil }
            if info.copias == 1 { bytes += min(info.privado, Int64(s.st_blocks) * 512) }
        }
    }
}

/// Comparación informativa. No modifica el lote ni atribuye al entorno
/// el cambio neto de espacio libre del volumen.
struct SeguimientoCodex: Codable, Sendable {
    let inicio: HuellaRuntimeCodex
    let antesDeReabrir: HuellaRuntimeCodex?
    let final: HuellaRuntimeCodex

    func nota(ahora: HuellaRuntimeCodex? = nil) -> String? {
        let actual = ahora ?? final
        let lecturas = [inicio, antesDeReabrir, final, ahora].compactMap { $0 }
        guard lecturas.allSatisfy({ $0.bytes >= 0 }) else { return nil }
        let minimo = min(inicio.bytes, antesDeReabrir?.bytes ?? final.bytes, final.bytes)
        let cambioGeneracion = lecturas.contains { $0.generaciones != inicio.generaciones }
        let diferencia = actual.bytes - minimo
        guard inicio.bytes - minimo >= 1_000_000 || abs(diferencia) >= 1_000_000 ||
                (cambioGeneracion && actual.bytes >= 1_000_000) else { return nil }
        var nota = "Codex · Bloques exclusivos antes \(Formato.bytes(inicio.bytes))"
        if let previa = antesDeReabrir, previa.bytes < final.bytes {
            nota += " · antes de reabrir \(Formato.bytes(previa.bytes))"
        }
        nota += " · al terminar \(Formato.bytes(final.bytes))"
        if let ahora { nota += " · ahora \(Formato.bytes(ahora.bytes))" }
        nota += "."
        if cambioGeneracion { nota += " Cambió la generación del entorno." }
        let vuelto = min(inicio.bytes - minimo, diferencia)
        if vuelto >= 1_000_000 {
            nota += " Volvieron a ocuparse \(Formato.bytes(vuelto)) de la reducción inicial."
        }
        return nota
    }
}
