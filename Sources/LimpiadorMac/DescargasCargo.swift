import CryptoKit
import Darwin
import Foundation

/// Cargo busca el archivo en la ruta exacta de su registro al trabajar sin conexión.
/// Una extracción en src, otra versión o un archivo en otro registro no lo sustituyen.
/// Solo admitimos un temporal completo si el .crate canónico permanece en su lugar.
enum DescargasCargo {
    private static let registros = ["index.crates.io-1949cf8c6b5b557f", "index.crates.io-6f17d22bba15001f"]
    private static let raiz = ".cargo/registry"
    private static let prefijo = "Descarga temporal de Cargo · "
    private static let espera: TimeInterval = 7 * 86_400
    private static let limite = 16 * 1024 * 1024

    struct Informe {
        var candidatos: [Elemento] = []
        var bytesProtegidos: Int64 = 0
        var bytesRetiradosDelIndice: Int64 = 0
        var sinVerificar = 0
        var vigentes = 0
        var retirados = 0
        var ocupado = false
        var detalle: String {
            var partes: [String] = []
            if ocupado {
                partes.append("Se conserva la caché de Cargo por actividad o por falta de una lectura fiable de los procesos.")
            }
            if vigentes > 0 {
                partes.append("Cargo conserva \(vigentes) .crate verificados (\(Formato.bytes(bytesProtegidos)) privados) para trabajar sin conexión.")
            }
            if retirados > 0 {
                partes.append("También se conservan \(retirados) versiones retiradas según el índice local (\(Formato.bytes(bytesRetiradosDelIndice)) privados).")
            }
            if sinVerificar > 0 {
                partes.append("No se pudo verificar todo el registro y se conservaron las entradas dudosas.")
            }
            return partes.joined(separator: " ")
        }
    }

    private struct Paquete {
        let nombre: String
        let version: String
        var id: String { nombre + "-" + version }
        var archivo: String { id + ".crate" }

        init?(_ archivo: String) {
            guard archivo.hasSuffix(".crate"), archivo.utf8.count <= 180 else { return nil }
            let base = String(archivo.dropLast(6))
            guard let corte = base.range(of: #"-[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z"#,
                                         options: .regularExpression) else { return nil }
            let nombre = String(base[..<corte.lowerBound])
            guard nombre.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_-]{0,63}\z"#, options: .regularExpression) != nil,
                  !Seguridad.nombreProtegido(nombre), !Evaluador.pareceRespaldo("/" + nombre),
                  !["credential", "credentials", "token", "tokens", "secret", "secrets", "auth", "password", "passwords"].contains(nombre.lowercased())
            else { return nil }
            self.nombre = nombre
            version = String(base[base.index(after: corte.lowerBound)...])
        }
    }

    private struct Ficha: Decodable {
        let name: String
        let vers: String
        let cksum: String
        let yanked: Bool
    }

    /// Formato sparse v3. La versión tiene su propia clave antes del JSON.
    /// Ante una fila ambigua o truncada se rechaza el índice completo.
    private static func ficha(_ datos: Data, paquete: Paquete) -> Ficha? {
        guard datos.starts(with: [3, 2, 0, 0, 0]), datos.last == 0 else { return nil }
        var resto = datos.dropFirst(5)
        func campo() -> Data? {
            guard let fin = resto.firstIndex(of: 0), fin > resto.startIndex else { return nil }
            defer { resto = resto[(fin + 1)...] }
            return resto[..<fin]
        }
        guard let etiqueta = campo(), etiqueta.starts(with: "etag: ".utf8), etiqueta.count > 6 else { return nil }
        var resultado: Ficha?
        let lector = JSONDecoder()
        while !resto.isEmpty {
            guard let clave = campo(), let fila = campo(),
                  let f = try? lector.decode(Ficha.self, from: fila),
                  f.name.lowercased() == paquete.nombre.lowercased(), clave.elementsEqual(f.vers.utf8) else { return nil }
            guard f.vers == paquete.version else { continue }
            guard resultado == nil, f.name == paquete.nombre,
                  f.cksum.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { return nil }
            resultado = f
        }
        return resultado
    }

    private static func libre(_ casa: URL, _ p: Procesos) -> Bool {
        p.fiable && p.abiertos.leidos && p.quienUsa(CargoVerificado.uso) == nil
            && p.usando(casa.appendingPathComponent(raiz).path) == nil
            && p.usando(casa.appendingPathComponent(".cargo/.package-cache").path) == nil
    }

    private struct Registro {
        let carpeta: String
        let indice: String
        let disco: dev_t

        init?(casa: URL, id: String) {
            guard registros.contains(id), !BorradoVerificado.dentroDeAplicacion(casa),
                  Rutas.real(casa) == casa.path, let estado = Compresor.EstadoArchivo(ruta: casa.path) else { return nil }
            disco = estado.dispositivo
            let base = casa.appendingPathComponent(raiz).path
            carpeta = base + "/cache/" + id
            indice = base + "/index/" + id
            guard directorio(carpeta), directorio(indice + "/.cache"),
                  let datos = leer(indice + "/config.json", maximo: 4096)?.datos,
                  let json = try? JSONDecoder().decode([String: String].self, from: datos),
                  json == ["dl": "https://static.crates.io/crates", "api": "https://crates.io"] else { return nil }
        }

        private func directorio(_ ruta: String) -> Bool {
            var s = stat()
            return lstat(ruta, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid == getuid()
                && s.st_dev == disco && s.st_mode & 0o022 == 0 && s.st_flags & Clonador.banderasProhibidas == 0
                && Rutas.real(URL(fileURLWithPath: ruta)) == ruta
        }

        private func leer(_ ruta: String, maximo: Int = limite) -> (datos: Data, estado: stat)? {
            var s = stat(), fin = stat()
            guard lstat(ruta, &s) == 0, s.st_dev == disco, s.st_mode & S_IFMT == S_IFREG,
                  s.st_nlink == 1, s.st_mode & 0o6133 == 0, s.st_uid == getuid(),
                  s.st_flags & Clonador.banderasProhibidas == 0, s.st_size > 0, s.st_size <= maximo,
                  Rutas.real(URL(fileURLWithPath: ruta)) == ruta,
                  let datos = ProgramaMaximo.leer(ruta, maximo: maximo, estado: s), datos.count == s.st_size,
                  lstat(ruta, &fin) == 0, Compresor.EstadoArchivo(fin).sinCambios(desde: .init(s)) else { return nil }
            return (datos, s)
        }

        func original(_ paquete: Paquete) -> (ficha: Ficha, datos: Data, estado: stat, privados: Int64)? {
            let ruta = carpeta + "/" + paquete.archivo
            let entrada = indice + "/.cache/" + CompresionLocalMaximo.rutaIndice(paquete.nombre.lowercased())
            guard let datos = leer(entrada)?.datos, let f = ficha(datos, paquete: paquete),
                  let archivo = leer(ruta), archivo.datos.starts(with: [31, 139, 8]),
                  SHA256.hash(data: archivo.datos).map({ String(format: "%02x", $0) }).joined() == f.cksum,
                  let info = Privado.consultar(ruta) else { return nil }
            return (f, archivo.datos, archivo.estado, min(Int64(archivo.estado.st_blocks) * 512, info.privado))
        }

        func temporal(_ nombre: String, hasta: Date) -> Elemento? {
            let u = URL(fileURLWithPath: carpeta).appendingPathComponent(nombre)
            guard let paquete = temporalDe(nombre), Seguridad.sePuedeBorrar(u),
                  let original = original(paquete), !original.ficha.yanked,
                  let copia = leer(u.path), copia.datos == original.datos,
                  copia.estado.st_ino != original.estado.st_ino,
                  let info = Privado.consultar(u.path), info.copias == 1,
                  copia.estado.st_blocks > 0, info.privado == Int64(copia.estado.st_blocks) * 512,
                  copia.estado.st_flags & UInt32(UF_COMPRESSED) == 0 else { return nil }
            func fecha(_ t: timespec) -> Date {
                Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9)
            }
            let ultima = max(fecha(copia.estado.st_mtimespec), fecha(copia.estado.st_ctimespec),
                             fecha(original.estado.st_mtimespec), fecha(original.estado.st_ctimespec))
            guard ultima <= hasta,
                  let tar = CargoVerificado.descomprimir(original.datos),
                  let ficheros = CargoVerificado.inventario(tar, paquete: paquete.id),
                  ficheros["Cargo.toml"] != nil else { return nil }
            let prueba = CopiaExigida(ruta: carpeta + "/" + paquete.archivo, de: u.path,
                                       tamano: original.estado.st_size, huella: original.ficha.cksum)
            return Elemento(nombre: prefijo + nombre,
                detalle: "El archivo temporal coincide byte por byte con el .crate y con la huella de su versión en el índice local de crates.io.",
                consecuencia: "Se conserva el .crate de Cargo en su ruta original para trabajar sin conexión.",
                rutas: [u], tamanosRutas: [info.privado], tamano: info.privado, ultimoUso: ultima,
                categoria: .desarrollo, riesgo: .seguro, seleccionado: true, enUso: CargoVerificado.uso,
                dueno: "Rust", nivel: .maximo, cambioAnalizado: ultima, copiasExigidas: [prueba], siempreVisible: true)
        }
    }

    private static func temporalDe(_ nombre: String) -> Paquete? {
        guard nombre.hasSuffix(".crate.part") || nombre.hasSuffix(".crate.tmp") else { return nil }
        return Paquete((nombre as NSString).deletingPathExtension)
    }

    static func inspeccionar(casa: URL = Rutas.home, procesos: Procesos, ahora: Date = Date()) -> Informe {
        var informe = Informe()
        for id in registros {
            guard let registro = Registro(casa: casa, id: id) else { continue }
            guard libre(casa, procesos) else { informe.ocupado = true; break }
            guard let nombres = try? FileManager.default.contentsOfDirectory(atPath: registro.carpeta),
                  nombres.count <= 20_000 else { informe.sinVerificar += 1; continue }
            let hasta = ahora.addingTimeInterval(-espera)
            var disponibles = 512 * 1024 * 1024
            for nombre in nombres.sorted() {
                guard disponibles > 0 else { informe.sinVerificar += 1; break }
                if let paquete = Paquete(nombre) {
                    guard let original = registro.original(paquete) else { informe.sinVerificar += 1; continue }
                    disponibles -= original.datos.count
                    if original.ficha.yanked {
                        informe.retirados += 1
                        informe.bytesRetiradosDelIndice += original.privados
                    } else {
                        informe.vigentes += 1
                        informe.bytesProtegidos += original.privados
                    }
                } else if let el = registro.temporal(nombre, hasta: hasta) {
                    informe.candidatos.append(el)
                    disponibles -= Int(el.tamano)
                }
            }
        }
        return informe
    }

    static func candidatos(casa: URL = Rutas.home, procesos: Procesos) -> [Elemento] {
        inspeccionar(casa: casa, procesos: procesos).candidatos
    }

    static func reconoce(_ el: Elemento, casa: URL = Rutas.home) -> Bool {
        guard el.accion == .borrar, el.riesgo == .seguro, el.categoria == .desarrollo,
              el.nivel == .maximo, !el.desmarcadoAMano, el.enUso == CargoVerificado.uso,
              el.rutas.count == 1, el.copiasExigidas.count == 1, el.horasQuieto == nil,
              let u = el.rutas.first, u.isFileURL, (u.host ?? "").isEmpty,
              el.nombre == prefijo + u.lastPathComponent, let paquete = temporalDe(u.lastPathComponent) else { return false }
        let carpeta = u.deletingLastPathComponent()
        let prueba = el.copiasExigidas[0]
        return registros.contains(carpeta.lastPathComponent)
            && carpeta.deletingLastPathComponent().path == casa.appendingPathComponent(raiz + "/cache").path
            && prueba.ruta == carpeta.appendingPathComponent(paquete.archivo).path && prueba.de == u.path
    }

    static func permite(_ el: Elemento, maximo: Bool, procesos: Procesos, casa: URL = Rutas.home,
                        ahora: Date = Date()) -> Bool {
        let reserva = ReservasMaximo(raices: [casa.appendingPathComponent(raiz + "/cache").path])
        guard el.rutas.contains(where: { reserva.afecta($0.standardizedFileURL.path) }) else {
            return !el.nombre.hasPrefix(prefijo)
        }
        guard maximo, el.marcable, reconoce(el, casa: casa), libre(casa, procesos),
              let registro = Registro(casa: casa, id: el.rutaPrincipal.deletingLastPathComponent().lastPathComponent),
              let actual = registro.temporal(el.rutaPrincipal.lastPathComponent,
                  hasta: min(el.creadoParaAnalisis, ahora.addingTimeInterval(-espera))) else { return false }
        return el.rutas == actual.rutas && el.cambioAnalizado == actual.cambioAnalizado
            && el.copiasExigidas == actual.copiasExigidas && el.tamanosRutas == actual.tamanosRutas
    }
}
