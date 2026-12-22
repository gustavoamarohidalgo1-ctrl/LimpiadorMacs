import Darwin
import Foundation
import zlib

/// Solo archivos estáticos de Simple Cache. Ninguna de estas rutas entra en
/// el plan de borrado. El historial no incluye URL, perfil ni origen web.
enum CompresionWebMaximo {
    private static let relativa = "Library/Application Support/BraveSoftware/Brave-Browser"
    private static let perfil = #"^(Default|Profile [0-9]{1,6})\z"#
    private static let origen = #"^[0-9a-f]{40}\z"#
    private static let bloque = #"^[0-9a-f]{16}_[01]\z"#
    private static let umbralGrande: Int64 = 32 * 1024

    static func disponible(_ procesos: Procesos, base: URL) -> Bool {
        guard procesos.fiable, procesos.abiertos.leidos, procesos.usando(base.path) == nil,
              procesos.appAbierta(["com.brave.browser", "Brave Browser"]) == nil,
              !procesos.programas.contains(where: { $0.ruta.contains("/Brave Browser.app/") }) else { return false }
        return true
    }

    /// Formato versión 5 de Chromium. Solo se leen la cabecera y los cierres.
    /// https://github.com/chromium/chromium/blob/main/net/disk_cache/simple/simple_entry_format.h
    static func entradaCerrada(_ ruta: String, estado: Compresor.EstadoArchivo, minimo: Int64 = 4_097) -> Bool {
        let nombre = Rutas.nombre(ruta)
        guard nombre.range(of: bloque, options: .regularExpression) != nil,
              estado.esRegular, estado.enlaces == 1, estado.dueno == getuid(), estado.modo & 0o6111 == 0,
              estado.banderas & (Clonador.banderasProhibidas | UInt32(UF_COMPRESSED)) == 0,
              estado.tamano >= max(48, minimo), estado.tamano <= 268_435_456 else { return false }
        let fd = open(ruta, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        func intacto() -> Bool {
            fstat(fd, &st) == 0 && Compresor.EstadoArchivo(st).sinCambios(desde: estado)
        }
        func registro(_ posicion: Int64) -> (UInt64, UInt32, UInt32, UInt32)? {
            var bytes = [UInt8](repeating: 0, count: 24)
            guard posicion >= 0, pread(fd, &bytes, 24, posicion) == 24 else { return nil }
            return bytes.withUnsafeBytes { b in
                (b.loadUnaligned(as: UInt64.self), b.loadUnaligned(fromByteOffset: 8, as: UInt32.self),
                 b.loadUnaligned(fromByteOffset: 12, as: UInt32.self), b.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            }
        }
        let fin: UInt64 = 0xf4fa6f45970d41d8
        guard intacto(), let cabecera = registro(0), cabecera.0 == 0xfcfb6d1ba7725c30,
              cabecera.1 == 5, (1...65_536).contains(cabecera.2),
              let pie = registro(estado.tamano - 24), pie.0 == fin, pie.1 <= 3 else { return false }
        if nombre.hasSuffix("_0") {
            let otro = estado.tamano - 48 - Int64(pie.3) - (pie.1 & 2 == 0 ? 0 : 32)
            guard otro >= 24 + Int64(cabecera.2), let cierre = registro(otro),
                  cierre.0 == fin, cierre.1 <= 1, cierre.3 == 0 else { return false }
        } else if pie.1 > 1 || pie.3 != 0 || estado.tamano < 48 + Int64(cabecera.2) { return false }
        return intacto()
    }

    // ScriptCache no tiene index.txt con el origen. En su lugar exigimos que
    // ambos índices de Simple Cache sean coherentes y que la entrada figure
    // en el índice binario. No se leen las claves web ni el registro de sitios.
    // https://github.com/chromium/chromium/blob/main/net/disk_cache/simple/simple_index_file.cc
    static func clavesScript(marca: String, indice: String) -> Set<UInt64>? {
        let maximo = 32_768
        guard let datos = ProgramaMaximo.leer(marca, maximo: 24), datos.count == 24,
              datos.withUnsafeBytes({ b in
                  b.loadUnaligned(as: UInt64.self) == 0xfcfb6d1ba7725c30
                      && b.loadUnaligned(fromByteOffset: 8, as: UInt32.self) == 9
                      && b[12...].allSatisfy { $0 == 0 }
              }),
              let real = ProgramaMaximo.leer(indice, maximo: 48 + 24 * maximo),
              real.count >= 48 else { return nil }
        // Cabecera Pickle (longitud y CRC32), metadatos del índice, registros
        // con la clave de 64 bits y, al final, fecha del directorio.
        return real.withUnsafeBytes { b -> Set<UInt64>? in
            let cantidad = b.loadUnaligned(fromByteOffset: 20, as: UInt64.self)
            guard cantidad > 0, cantidad <= UInt64(maximo),
                  b.count == 48 + 24 * Int(cantidad),
                  b.loadUnaligned(as: UInt32.self) == UInt32(b.count - 8),
                  b.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0x656e74657220796f,
                  b.loadUnaligned(fromByteOffset: 16, as: UInt32.self) == 9,
                  b.loadUnaligned(fromByteOffset: 36, as: UInt32.self) < 4,
                  let inicio = b.bindMemory(to: Bytef.self).baseAddress,
                  zlib.crc32(0, inicio + 8, uInt(b.count - 8)) == uLong(b.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            else { return nil }
            var claves = Set<UInt64>()
            for i in 0..<Int(cantidad) {
                let clave = b.loadUnaligned(fromByteOffset: 40 + 24 * i, as: UInt64.self)
                guard claves.insert(clave).inserted else { return nil }
            }
            return claves
        }
    }

    fileprivate struct Grupo: Sendable {
        let controles: [String: Compresor.EstadoArchivo]
        let claves: Set<UInt64>?

        func vigente() -> Bool {
            controles.allSatisfy { ruta, anterior in
                Compresor.EstadoArchivo(ruta: ruta)?.sinCambios(desde: anterior) == true
            }
        }
    }

    private static func grupo(_ raiz: URL, casa: URL) -> Grupo? {
        let base = casa.appendingPathComponent(relativa)
        let piezas = raiz.pathComponents.dropFirst(base.pathComponents.count)
        guard raiz.path.hasPrefix(base.path + "/"),
              let nombre = piezas.first, nombre.range(of: perfil, options: .regularExpression) != nil,
              let disco = Compresor.EstadoArchivo(ruta: casa.path)?.dispositivo else { return nil }
        let script = piezas.dropFirst().elementsEqual(["Service Worker", "ScriptCache"])
        if !script {
            guard piezas.count == 5,
                  piezas.dropFirst().prefix(2).elementsEqual(["Service Worker", "CacheStorage"]),
                  Rutas.nombre(Rutas.padre(raiz.path)).range(of: origen, options: .regularExpression) != nil,
                  UUID(uuidString: raiz.lastPathComponent)?.uuidString.lowercased() == raiz.lastPathComponent
            else { return nil }
        }
        var controles: [String: Compresor.EstadoArchivo] = [:]
        var padre = raiz
        while padre.path != casa.path {
            guard padre.path.hasPrefix(casa.path + "/"), CachesMaximo200.directorio(padre),
                  let e = Compresor.EstadoArchivo(ruta: padre.path), e.dispositivo == disco,
                  e.modo & 0o022 == 0, e.banderas & Clonador.banderasProhibidas == 0 else { return nil }
            padre.deleteLastPathComponent()
        }
        let indice = Rutas.padre(raiz.path) + "/index.txt"
        let dir = raiz.appendingPathComponent("index-dir")
        guard CachesMaximo200.directorio(dir), let estadoDir = Compresor.EstadoArchivo(ruta: dir.path),
              estadoDir.dispositivo == disco, estadoDir.modo & 0o022 == 0,
              estadoDir.banderas & Clonador.banderasProhibidas == 0,
              (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["the-real-index"]
        else { return nil }
        let marca = raiz.path + "/index", real = dir.path + "/the-real-index"
        for ruta in (script ? [marca, real] : [indice, marca, real]) {
            guard let e = Compresor.EstadoArchivo(ruta: ruta), e.esRegular, e.enlaces == 1,
                  e.dueno == getuid(), e.dispositivo == disco, e.modo & 0o6133 == 0,
                  e.banderas & Clonador.banderasProhibidas == 0 else { return nil }
            controles[ruta] = e
        }
        if script {
            guard let claves = clavesScript(marca: marca, indice: real) else { return nil }
            return Grupo(controles: controles, claves: claves)
        }
        guard let datos = ProgramaMaximo.leer(indice, maximo: 262_144),
              InventarioSitiosBrave.origen(datos) != nil,
              datos.range(of: Data([0x12, 36]) + Data(raiz.lastPathComponent.utf8)) != nil else { return nil }
        return Grupo(controles: controles, claves: nil)
    }

    static func entradas(en raiz: URL, casa: URL, ahora: Date, reservas: ReservasMaximo) -> [String: Compresor.EstadoArchivo] {
        guard !reservas.afecta(raiz.path), let grupo = grupo(raiz, casa: casa) else { return [:] }
        return entradas(en: raiz, grupo: grupo, ahora: ahora, cancelado: { false })
    }

    private static func entradas(en raiz: URL, grupo: Grupo, ahora: Date, recientes: Bool = false,
                                 autorizadas: [String: Compresor.EstadoArchivo]? = nil,
                                 cancelado: () -> Bool) -> [String: Compresor.EstadoArchivo] {
        guard let nombres = try? FileManager.default.contentsOfDirectory(atPath: raiz.path),
              nombres.count <= 32_768 else { return [:] }
        var admitidas = [String: Compresor.EstadoArchivo]()
        let limite = Int(ahora.timeIntervalSince1970) - 86_400
        for nombre in nombres {
            guard !cancelado() else { return [:] }
            if nombre == "index" || nombre == "index-dir" { continue }
            let ruta = raiz.path + "/" + nombre
            guard nombre.range(of: bloque, options: .regularExpression) != nil,
                  let e = Compresor.EstadoArchivo(ruta: ruta), e.esRegular, e.enlaces == 1,
                  e.dueno == getuid(), e.modo & 0o022 == 0 else { return [:] }
            if let claves = grupo.claves {
                guard let clave = UInt64(nombre.prefix(16), radix: 16), claves.contains(clave) else { continue }
            }
            if let autorizadas, autorizadas[ruta]?.sinCambios(desde: e) != true { continue }
            let cambio = max(e.cambiado.s, e.modificado.s)
            guard e.ocupa >= 8_192, cambio <= Int(ahora.timeIntervalSince1970),
                  recientes ? (cambio >= limite && e.tamano >= umbralGrande) : cambio < limite,
                  entradaCerrada(ruta, estado: e), let bloques = Privado.consultar(ruta),
                  bloques.copias <= 1, bloques.privado >= e.ocupa else { continue }
            // En las pequeñas se estima un bloque completo de 64 KiB como máximo.
            // Solo el resultado verificado de la ejecución se acredita como ahorro.
            if e.tamano < umbralGrande {
                guard !cancelado(), Compresor.estimar(ruta, tamano: e.tamano, ocupa: e.ocupa) >= 4_096 else { continue }
            }
            guard Compresor.EstadoArchivo(ruta: ruta)?.sinCambios(desde: e) == true else { continue }
            admitidas[ruta] = e
        }
        return grupo.vigente() ? admitidas : [:]
    }

    struct Lote: Sendable, Identifiable {
        let raiz: URL
        let archivos: [String: Compresor.EstadoArchivo]
        fileprivate let grupo: Grupo?
        var esScriptCache: Bool { raiz.lastPathComponent == "ScriptCache" }
        var id: String { raiz.path }
        var rutas: [String] { archivos.keys.sorted() }
        var ocupan: Int64 { archivos.values.reduce(0) { $0 + $1.ocupa } }

        init(raiz: URL, archivos: [String: Compresor.EstadoArchivo]) {
            self.raiz = raiz
            self.archivos = archivos
            self.grupo = nil
        }

        fileprivate init(raiz: URL, archivos: [String: Compresor.EstadoArchivo], grupo: Grupo) {
            self.raiz = raiz
            self.archivos = archivos
            self.grupo = grupo
        }

        func vigentes(_ actuales: [String: Compresor.EstadoArchivo]) -> [String: Compresor.EstadoArchivo] {
            guard grupo?.vigente() == true else { return [:] }
            return archivos.filter { ruta, estado in actuales[ruta]?.sinCambios(desde: estado) == true }
        }
    }

    private static func vetos(_ inventario: [Elemento]) -> ReservasMaximo {
        ReservasMaximo(raices: inventario.flatMap(\.rutasVetadas)
                       + inventario.flatMap { $0.copiasExigidas.map(\.ruta) })
    }

    private static func recorrer(inventario: [Elemento], casa: URL, excluidas: Set<String> = [],
                                 cancelado: () -> Bool, visitar: (URL, Grupo) -> Void) {
        let base = casa.appendingPathComponent(relativa)
        guard !cancelado(), CachesMaximo200.directorio(base) else { return }
        let reservas = vetos(inventario)
        var grupos = 0
        func revisar(_ raiz: URL) {
            guard !excluidas.contains(raiz.path), !reservas.afecta(raiz.path),
                  let grupo = grupo(raiz, casa: casa) else { return }
            visitar(raiz, grupo)
        }
        for p in Rutas.hijos(base).prefix(256) {
            if cancelado() { return }
            let worker = p.appendingPathComponent("Service Worker")
            guard p.lastPathComponent.range(of: perfil, options: .regularExpression) != nil,
                  CachesMaximo200.directorio(p), CachesMaximo200.directorio(worker) else { continue }
            revisar(worker.appendingPathComponent("ScriptCache"))
            if cancelado() { return }
            let cache = worker.appendingPathComponent("CacheStorage")
            guard CachesMaximo200.directorio(cache) else { continue }
            for sitio in Rutas.hijos(cache).prefix(4096) {
                if cancelado() { return }
                guard sitio.lastPathComponent.range(of: origen, options: .regularExpression) != nil,
                      CachesMaximo200.directorio(sitio) else { continue }
                for raiz in Rutas.hijos(sitio) where UUID(uuidString: raiz.lastPathComponent) != nil {
                    guard !cancelado(), grupos < 4096 else { return }
                    grupos += 1
                    revisar(raiz)
                }
            }
        }
    }

    // La hoja solo enseña entradas cerradas, estables y con bloques privados.
    // Se congela su identidad antes de cerrar el navegador. No se incluye el origen web.
    static func preparar(inventario: [Elemento], casa: URL = Rutas.home, ahora: Date = Date(),
                         cancelado: () -> Bool = { false }) -> [Lote] {
        var lotes: [Lote] = []
        recorrer(inventario: inventario, casa: casa, cancelado: cancelado) { raiz, grupo in
            let validas = entradas(en: raiz, grupo: grupo, ahora: ahora, cancelado: cancelado)
            if !validas.isEmpty, grupo.vigente() {
                lotes.append(Lote(raiz: raiz, archivos: validas, grupo: grupo))
            }
        }
        return cancelado() ? [] : lotes.sorted { $0.id < $1.id }
    }

    /// Los archivos recientes solo se cuentan para orientar la siguiente pasada.
    /// No se estima su compresión ni se incorporan a la selección en curso.
    static func pendientes(inventario: [Elemento], seleccion: SeleccionDirecta,
                           casa: URL = Rutas.home, ahora: Date = Date(),
                           cancelado: () -> Bool = { false }) -> String? {
        guard seleccion.brave, !seleccion.appsExcluidas.contains("com.brave.browser") else { return nil }
        var cantidad = 0, ultimo = 0
        var bytes: Int64 = 0
        recorrer(inventario: seleccion.aplicar(a: inventario), casa: casa, excluidas: seleccion.webExcluidas,
                 cancelado: cancelado) { raiz, grupo in
            let nuevas = entradas(en: raiz, grupo: grupo, ahora: ahora, recientes: true, cancelado: cancelado)
            for e in nuevas.values {
                cantidad += 1
                bytes += e.ocupa
                ultimo = max(ultimo, e.cambiado.s, e.modificado.s)
            }
        }
        guard cantidad > 0, !cancelado() else { return nil }
        // El filtro usa segundos enteros y exige superar el plazo.
        let fecha = Date(timeIntervalSince1970: ceil((Double(ultimo) + 86_401) / 60) * 60)
        let texto = cantidad == 1 ? "1 entrada reciente" : "\(cantidad) entradas recientes"
        return "Brave · \(texto) de caché (\(Formato.bytes(bytes)) por revisar). El ahorro queda por comprobar. "
            + "Si siguen sin cambios, cumplen las 24 h el \(fecha.formatted(date: .abbreviated, time: .shortened))"
    }

    struct Resultado: Sendable {
        var ahorro: Int64 = 0
        var detalle = ""
        var fallos = 0
        var rutas: [String] = []
        var motivos: [String: String] = [:]
    }

    static func optimizar(_ lotes: [Lote], inventario: [Elemento], cancelado: () -> Bool,
                          continuar: () -> Bool, progreso: (String) -> Void) -> Resultado {
        let casa = Rutas.home, base = casa.appendingPathComponent(relativa)
        var r = Resultado()
        guard !lotes.isEmpty, !cancelado(), continuar(), geteuid() != 0, !Rutas.casaDePrueba,
              !CommandLine.arguments.contains("--diagnostico"), CachesMaximo200.directorio(base) else { return r }
        let procesos = Procesos.capturar()
        guard disponible(procesos, base: base) else {
            r.detalle = "Se conservó el almacenamiento web. No se pudo confirmar el cierre de Brave."
            return r
        }
        let reservas = vetos(inventario)
        for lote in lotes {
            guard !cancelado(), continuar() else { break }
            let raiz = lote.raiz
            progreso(raiz.path)
            guard !reservas.afecta(raiz.path), let grupo = lote.grupo, grupo.vigente(),
                  let actual = Self.grupo(raiz, casa: casa) else {
                for ruta in lote.rutas { r.motivos[ruta] = "El índice cambió o la selección protege esta caché." }
                continue
            }
            let actuales = entradas(en: raiz, grupo: actual, ahora: Date(), autorizadas: lote.archivos, cancelado: cancelado)
            let validas = lote.vigentes(actuales)
            for ruta in lote.rutas where validas[ruta] == nil {
                r.motivos[ruta] = "Cambió el archivo o el índice, o se excluyó una ruta relacionada."
            }
            guard !validas.isEmpty, !cancelado(), continuar() else { continue }
            let c = Compresion(raices: [raiz.path], minDias: 1)
            let b = Compresor.buscar(c, abiertos: procesos.abiertos, autorizados: validas)
            for ruta in validas.keys { r.motivos[ruta] = "Sin ahorro verificable, en uso o con bloques compartidos." }
            guard b.ahorro > 0 else { continue }
            guard !cancelado(), continuar(), grupo.vigente(), disponible(Procesos.capturar(), base: base) else {
                r.detalle = "Se detuvo la compresión al cambiar el estado de la caché, del navegador o del disco."
                break
            }
            let prevision = PrevisionCompresion(b.candidatos.map {
                .init(ruta: $0.ruta, ahorro: $0.ahorro, estado: $0.estado)
            }, ocupan: b.ocupan)
            let resultado = Compresor.comprimir(c, cancelado: cancelado, enUso: {
                grupo.vigente() && disponible(Procesos.capturar(), base: base) && continuar() ? nil : "Brave"
            }, prevision: prevision, soloLoteRevisado: true, verificarWeb: true)
            r.rutas += resultado.archivos
            r.ahorro += resultado.ahorro
            r.fallos += resultado.fallos.count
            let cambiados = Set(resultado.archivos)
            for ruta in cambiados { r.motivos.removeValue(forKey: ruta) }
            let parada: String? = resultado.detenido ? "Compresión interrumpida." :
                (resultado.enUsoPor == nil ? nil : "Cambió el índice, el disco o el estado de Brave.")
            for candidato in b.candidatos where !cambiados.contains(candidato.ruta) {
                r.motivos[candidato.ruta] = parada ?? resultado.fallos.first ?? resultado.omisionesApp
                    ?? (resultado.sinEspacio ? "Espacio de trabajo insuficiente." : "No se confirmó el ahorro.")
            }
            if resultado.enUsoPor != nil || resultado.sinEspacio || resultado.detenido { break }
        }
        let archivos = r.rutas.count == 1 ? "1 archivo comprimido" : "\(r.rutas.count) archivos comprimidos"
        let errores = r.fallos == 1 ? "1 error" : "\(r.fallos) errores"
        let resumen = "Brave · \(archivos) sin eliminar datos de sitios. \(errores)."
        r.detalle = [resumen, r.detalle].filter { !$0.isEmpty }.joined(separator: " ")
        if !r.rutas.isEmpty || r.fallos > 0 { Historial.registrar(["compresión web\t\(r.ahorro)\t\(resumen)"]) }
        return r
    }
}
