import CryptoKit
import Darwin
import Foundation

/// Los dispositivos de root no pertenecen al inventario de usuario. Nunca aceptar
/// rutas de la petición privilegiada ni ejecutar simctl (arrancaría el servicio).
enum SimuladoresRoot {
    private static let dispositivos = "/private/var/root/Library/Developer/CoreSimulator/Devices"
    typealias Resultado = (ahorro: Int64, detalle: String, fallos: Int)
    private typealias Estado = Compresor.EstadoArchivo

    static func optimizar(continuar: () -> Bool = { true }) -> Resultado {
        guard geteuid() == 0, getuid() == 0, !Rutas.casaDePrueba else {
            return (0, "Simuladores · Se requiere el asistente de administrador.", 1)
        }
        var directorio = "/private/var/root"
        for nombre in ["", "/Library", "/Developer", "/CoreSimulator", "/Devices"] {
            directorio += nombre
            var st = stat()
            guard lstat(directorio, &st) == 0 else {
                return errno == ENOENT ? (0, "Simuladores · Sin dispositivos de administrador.", 0)
                    : (0, "Simuladores · No se pudo leer la ruta protegida.", 1)
            }
            guard carpeta(directorio, disco: st.st_dev) else {
                return (0, "Simuladores · La ruta de administrador no es segura.", 1)
            }
        }
        return ejecutar(en: dispositivos, ahora: Date(), libre: inactivos, continuar: continuar)
    }

    private static func inactivos() -> Bool {
        let pids = Procesos.todosLosPids()
        guard pids.contains(getpid()) else { return false }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids where proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let ruta = String(cString: buf)
            if ruta.contains("/CoreSimulator") || ruta.contains("/Simulator.app/") ||
                ["simctl", "Xcode", "xcodebuild", "launchd_sim"].contains(Rutas.nombre(ruta)) { return false }
        }
        let abiertos = ArchivosAbiertos.ahora()
        return abiertos.leidos && abiertos.hayAbierto(dentroDe: dispositivos) == nil
    }

    /// El recorrido solo admite carpetas que controla el dueño, sin concesiones de ACL.
    private static func carpeta(_ ruta: String, disco: dev_t) -> Bool {
        let fd = open(ruta, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_dev == disco, st.st_uid == geteuid(),
              st.st_mode & 0o022 == 0, st.st_flags & Clonador.banderasProhibidas == 0 else { return false }
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard let txt = acl_to_text(acl, nil) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(txt)) }
        return !String(cString: txt).contains(" allow ")
    }

    private struct Foto {
        let ruta: String
        let dispositivo: String
        let estado: Estado
        let privados: Int64
    }

    private static func huella(_ ruta: String, _ estado: Estado) -> SHA256.Digest? {
        let fd = open(ruta, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, Estado(st).sinCambios(desde: estado) else { return nil }
        var hash = SHA256()
        var buf = [UInt8](repeating: 0, count: 131072)
        var leidos = 0
        while leidos < estado.tamano {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            guard n > 0 else { return nil }
            buf.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
            leidos += n
        }
        guard leidos == estado.tamano, fstat(fd, &st) == 0, Estado(st).sinCambios(desde: estado) else { return nil }
        return hash.finalize()
    }

    /// No entrar en PhotoData, bibliotecas, bases de datos ni archivos de aplicaciones.
    private static func grupos(_ base: String, disco: dev_t, limite: Int) throws -> [[Foto]] {
        let fm = FileManager.default
        var porContenido: [SHA256.Digest: [Foto]] = [:]
        var bytes: Int64 = 0
        let extensiones: Set<String> = ["jpg", "jpeg", "heic", "png", "gif", "dng", "mov", "m4v", "mp4"]
        for id in try fm.contentsOfDirectory(atPath: base).sorted() where UUID(uuidString: id) != nil {
            let raiz = base + "/" + id
            let dcim = raiz + "/data/Media/DCIM"
            guard [raiz, raiz + "/data", raiz + "/data/Media", dcim].allSatisfy({ carpeta($0, disco: disco) }) else { continue }
            // Incluye recursos directamente en DCIM y álbumes DCF de un solo
            // nivel (100APPLE, 101APPLE...). Nunca recorre el árbol completo.
            let albumes = try fm.contentsOfDirectory(atPath: dcim).filter {
                $0.range(of: #"^[0-9]{3}[A-Z0-9_]{5}\z"#, options: .regularExpression) != nil
            }
            for dir in [dcim] + albumes.map({ dcim + "/" + $0 }) {
                guard carpeta(dir, disco: disco) else { continue }
                for nombre in try fm.contentsOfDirectory(atPath: dir) {
                    guard !nombre.hasPrefix("."), extensiones.contains((nombre as NSString).pathExtension.lowercased()) else { continue }
                    let ruta = dir + "/" + nombre
                    guard let e = Estado(ruta: ruta), e.dispositivo == disco, e.esRegular,
                          e.dueno == geteuid(), e.enlaces == 1, e.banderas == 0, e.modo & 0o7133 == 0,
                          max(e.modificado.s, e.cambiado.s) < limite, e.tamano > 0, e.tamano <= 64_000_000,
                          let info = Privado.consultar(ruta), info.privado > 0, info.copias <= 1,
                          getxattr(ruta, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) < 0,
                          errno == ENOATTR else { continue }
                    bytes += e.tamano
                    guard bytes <= 2_000_000_000 else { throw CocoaError(.fileReadTooLarge) }
                    guard let hash = huella(ruta, e) else { throw CocoaError(.fileReadUnknown) }
                    porContenido[hash, default: []].append(Foto(ruta: ruta, dispositivo: id, estado: e,
                                                               privados: min(e.ocupa, info.privado)))
                }
            }
        }
        // Solo imágenes repetidas entre dispositivos, nunca dos fotos del mismo álbum.
        return porContenido.values.filter { $0.count > 1 && $0.count <= 64 && Set($0.map(\.dispositivo)).count == $0.count }
    }

    private struct Cambio {
        let copia: Foto
        let fd: Int32
        let nombre: String
        let temporal: String
        let clon: Estado
        var resto: String { Rutas.padre(copia.ruta) + "/" + temporal }

        func intercambiar() -> Bool {
            renameatx_np(fd, nombre, fd, temporal, UInt32(RENAME_SWAP)) == 0
        }

        /// rename cambia ctime. Antes de retirar nada comprobar ambos inodos,
        /// metadatos y los bytes completos de las dos versiones.
        func coincide(_ nombre: String, _ e: Estado) -> Bool {
            var st = stat()
            guard fstatat(fd, nombre, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
            let observado = Estado(st)
            return observado.mismoContenido(que: e) && observado.enlaces == 1 &&
                observado.dueno == e.dueno && observado.grupo == e.grupo && observado.modo == e.modo &&
                observado.creado == e.creado && observado.banderas == e.banderas
        }

        func comprobar() -> Bool {
            coincide(nombre, clon) && coincide(temporal, copia.estado)
                && Compresor.mismoContenido(copia.ruta, resto, tamano: clon.tamano)
                && coincide(nombre, clon) && coincide(temporal, copia.estado)
        }

        /// Si alguien modificó la copia instalada, conservar ambas versiones.
        /// Si modificó el original mediante un descriptor que seguía abierto,
        /// devolver ese mismo inodo a su nombre y no borrar ninguna versión.
        func revertir() {
            var st = stat()
            guard coincide(nombre, clon), fstatat(fd, temporal, &st, AT_SYMLINK_NOFOLLOW) == 0,
                  st.st_dev == copia.estado.dispositivo, st.st_ino == copia.estado.inodo, intercambiar(),
                  coincide(temporal, clon), coincide(nombre, copia.estado),
                  Compresor.mismoContenido(copia.ruta, resto, tamano: clon.tamano),
                  coincide(temporal, clon) else { return }
            _ = unlinkat(fd, temporal, 0)
        }
    }

    /// Crear en el mismo álbum con nombre aleatorio y sin sobrescribir entradas.
    /// El original de la foto permanece intacto hasta el intercambio atómico.
    private static func cambiar(_ fuente: Foto, _ copia: Foto) -> Cambio? {
        let e = copia.estado
        let dir = Rutas.padre(copia.ruta)
        let nombre = Rutas.nombre(copia.ruta)
        let tmp = ".limpiadormac-sim-" + UUID().uuidString
        let ruta = dir + "/" + tmp
        let origen = open(fuente.ruta, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard origen >= 0 else { return nil }
        defer { close(origen) }
        var s = stat()
        guard fstat(origen, &s) == 0, Estado(s).sinCambios(desde: fuente.estado),
              carpeta(dir, disco: e.dispositivo), Estado(ruta: copia.ruta)?.sinCambios(desde: e) == true else { return nil }
        let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        var instalado = false
        defer { if !instalado { close(fd) } }
        guard fclonefileat(origen, fd, tmp, 0) == 0, let inicial = Estado(ruta: ruta) else { return nil }
        defer {
            if !instalado, fstatat(fd, tmp, &s, AT_SYMLINK_NOFOLLOW) == 0,
               s.st_ino == inicial.inodo, s.st_dev == inicial.dispositivo { _ = unlinkat(fd, tmp, 0) }
        }
        guard inicial.esRegular, inicial.dueno == e.dueno, inicial.enlaces == 1, inicial.grupo == e.grupo,
              inicial.banderas == e.banderas, Compresor.mismoContenido(copia.ruta, ruta, tamano: e.tamano),
              Compresor.igualarAtributos(de: copia.ruta, en: ruta), Compresor.igualarACL(de: copia.ruta, en: ruta),
              fchmodat(fd, tmp, e.modo & 0o777, AT_SYMLINK_NOFOLLOW) == 0,
              Compresor.ponerFechas(ruta, e), let clon = Estado(ruta: ruta), clon.inodo == inicial.inodo,
              clon.modo == e.modo, clon.creado == e.creado, clon.modificado == e.modificado,
              clon.accedido == e.accedido, clon.banderas == e.banderas, clon.grupo == e.grupo,
              let origenAPFS = Privado.consultar(fuente.ruta), let nuevo = Privado.consultar(ruta),
              origenAPFS.clon != 0, nuevo.clon == origenAPFS.clon, nuevo.copias > 1,
              nuevo.privado < copia.privados else { return nil }
        let cambio = Cambio(copia: copia, fd: fd, nombre: nombre, temporal: tmp, clon: clon)
        guard fstatat(fd, nombre, &s, AT_SYMLINK_NOFOLLOW) == 0, Estado(s).sinCambios(desde: e),
              cambio.coincide(tmp, clon), cambio.intercambiar() else { return nil }
        instalado = true
        return cambio
    }

    private static func ejecutar(en base: String, ahora: Date, libre: () -> Bool, continuar: () -> Bool = { true }) -> Resultado {
        guard let raiz = Estado(ruta: base), carpeta(base, disco: raiz.dispositivo) else {
            return (0, "Simuladores · No se pudo verificar la carpeta.", 1)
        }
        guard libre() else { return (0, "Simuladores · En uso o actividad sin verificar.", 0) }
        let anteriores = getiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS)
        guard anteriores >= 0, setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, IOPOL_ATIME_UPDATES_OFF) == 0
        else { return (0, "Simuladores · No se pudieron preservar las fechas de acceso.", 1) }
        defer { _ = setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, anteriores) }
        guard let candidatos = try? grupos(base, disco: raiz.dispositivo, limite: Int(ahora.timeIntervalSince1970) - 86400)
        else { return (0, "Simuladores · Inventario incompleto.", 1) }

        var ahorro: Int64 = 0
        var unidas = 0
        var fechas = FechasDeCarpetas()
        defer { fechas.restaurar() }
        for grupo in candidatos {
            guard continuar() else { break }
            guard libre() else { return (ahorro, "Simuladores · Se detectó actividad antes de unir las copias.", 0) }
            var cambios: [Cambio] = []
            defer { for c in cambios { close(c.fd) } }
            for foto in grupo.dropFirst() {
                fechas.anotar(Rutas.padre(foto.ruta))
                guard let cambio = cambiar(grupo[0], foto) else { break }
                cambios.append(cambio)
            }
            guard cambios.count == grupo.count - 1, cambios.allSatisfy({ $0.comprobar() }), libre() else {
                for c in cambios.reversed() { c.revertir() }
                return (ahorro, "Simuladores · Verificación fallida. Se conservaron las versiones en conflicto.", 1)
            }
            for (i, c) in cambios.enumerated() {
                guard let viejo = Privado.consultar(c.resto), let nuevo = Privado.consultar(c.copia.ruta),
                      nuevo.copias > 1, viejo.copias <= 1, viejo.privado >= c.copia.privados,
                      nuevo.privado < c.copia.privados, c.comprobar(), unlinkat(c.fd, c.temporal, 0) == 0 else {
                    for pendiente in cambios[i...].reversed() { pendiente.revertir() }
                    return (ahorro, "Simuladores · No se pudo confirmar todo el grupo. Se conservaron las versiones en conflicto.", 1)
                }
                ahorro += c.copia.privados - nuevo.privado
                unidas += 1
            }
        }
        return (ahorro, "Simuladores · \(unidas) copias multimedia unidas con APFS (\(Formato.bytes(ahorro))).", 0)
    }

    /// Pruebas en un directorio desechable sin privilegios. El asistente de
    /// administrador siempre usa la ruta fija y las comprobaciones reales.
    static func ensayar(en base: String, ahora: Date, libre: () -> Bool) -> Resultado {
        guard geteuid() != 0, Rutas.padre(base) == "/private/tmp",
              Rutas.nombre(base).hasPrefix("lm-sim-"), Rutas.real(URL(fileURLWithPath: base)) == base else {
            return (0, "Ruta de prueba no permitida.", 1)
        }
        return ejecutar(en: base, ahora: ahora, libre: libre)
    }
}
