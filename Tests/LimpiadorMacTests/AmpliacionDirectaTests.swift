import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

/// Lo que «Liberar al máximo» puede retirar además de las cachés: dependencias con
/// archivo de bloqueo, descargas de herramientas e instaladores ya usados.
final class AmpliacionDirectaTests: XCTestCase {
    private let fm = FileManager.default

    private func simulado(_ cuerpo: (URL) throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let raiz = Rutas.enHome("lm-ampliacion-" + UUID().uuidString)
        try fm.createDirectory(at: raiz, withIntermediateDirectories: false)
        let activo = Historial.registroActivo
        Historial.registroActivo = false
        defer {
            Historial.registroActivo = activo
            try? fm.removeItem(at: raiz)
            for r in ["Library/Caches/Homebrew", "Library/Caches/com.apple.python", "Library/Caches/Yarn", ".npm/_npx", ".bun"] {
                try? fm.removeItem(at: Rutas.enHome(r))
            }
            try? fm.removeItem(at: RetiradaPorPartes.carpeta)
        }
        try cuerpo(raiz)
    }

    @discardableResult private func escribir(_ u: URL, _ datos: Data = Data("{}".utf8)) throws -> URL {
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try datos.write(to: u)
        return u
    }

    private func existe(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

    private func limpiar(_ lista: [Elemento], revisado: Bool = true, cancelado: @escaping () -> Bool = { false }) -> ResultadoLimpieza {
        Limpiador.limpiar(lista, modo: .definitivo, maximo: true, soloLoteRevisado: revisado,
                          progreso: { _, _ in }, cancelado: cancelado, capturar: procesos)
    }

    private func procesos() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    private func cache(_ relativa: String, _ categoria: Categoria = .desarrollo) -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: [Rutas.enHome(relativa)], tamanosRutas: [9_000_000],
                 tamano: 9_000_000, categoria: categoria, riesgo: .seguro, seleccionado: true, marcable: true)
    }

    // MARK: - Dependencias

    /// Un proyecto con código propio, bloqueo de Bun y tres paquetes.
    private func proyecto(_ raiz: URL) throws -> Elemento {
        try escribir(raiz.appendingPathComponent("package.json"),
                     Data(#"{"dependencies":{"modulo":"^1.0.0","@grupo/paquete":"1.0.0","otro":"1.0.0"}}"#.utf8))
        try escribir(raiz.appendingPathComponent("bun.lock"),
                     Data(#"{"packages":{"modulo":["modulo@1.0.0"],"@grupo/paquete":["@grupo/paquete@1.0.0"],"otro":["otro@1.0.0"],}}"#.utf8))
        try escribir(raiz.appendingPathComponent("src/index.ts"), Data("mi código".utf8))
        let modulos = raiz.appendingPathComponent("node_modules")
        for n in ["modulo", "@grupo/paquete", "otro"] {
            try escribir(modulos.appendingPathComponent(n + "/package.json"), Data(#"{"name":"\#(n)","version":"1.0.0"}"#.utf8))
            try escribir(modulos.appendingPathComponent(n + "/lib.js"), Data(repeating: 77, count: 1_200_000))
        }
        try escribir(modulos.appendingPathComponent("enlazado-a-mano/package.json"), Data(#"{"name":"enlazado-a-mano","version":"0.0.1"}"#.utf8))
        let antes = Date().addingTimeInterval(-3 * 3600)
        for case let u as URL in try XCTUnwrap(fm.enumerator(at: modulos, includingPropertiesForKeys: nil)) {
            try fm.setAttributes([.modificationDate: antes], ofItemAtPath: u.path)
        }
        try fm.setAttributes([.modificationDate: antes], ofItemAtPath: modulos.path)
        let c = Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: procesos(), accesoTotal: false)
        var el = Escaner().restoDelProyecto("Dependencias de Web", raiz: raiz.path, Escaner.partesNode(modulos).dependencias,
                                            [Artefacto(ruta: modulos.path, tipo: .node)], actividad: Date(), inactivo: false,
                                            conSalidas: false, perdidos: [], enGit: [], c)
        el.tamano = el.tamanosRutas.reduce(0, +)
        Evaluador.evaluar(&el, c)
        return el
    }

    func testElBotonDirectoRetiraDependenciasYConservaElProyecto() throws {
        try simulado { raiz in
            let el = try proyecto(raiz)
            XCTAssertTrue(AmpliacionDirecta.esDependencias(el), el.nombre)
            let directo = MaximoDirecto.lote(visibles: [el], indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(directo.usuario.map(\.id), [el.id])
            // La hoja personalizada sigue conservando las instalaciones.
            let hoja = LoteMaximo(plan: .calcular([el]), visibles: [el], indice: nil, bloqueos: [], bloqueoGradle: nil,
                                  conservarInstalaciones: true)
            XCTAssertTrue(hoja.usuario.isEmpty)

            let r = limpiar(directo.usuario)
            XCTAssertEqual(r.elementosLimpiados, 1, "\(r.omitidos) \(r.parciales) \(r.errores)")
            let modulos = raiz.appendingPathComponent("node_modules")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: modulos.path), ["enlazado-a-mano"])
            for p in ["src/index.ts", "package.json", "bun.lock"] { XCTAssertTrue(existe(raiz.appendingPathComponent(p)), p) }
            XCTAssertEqual(r.evidencias[el.id]?.estado, .eliminado)
            XCTAssertEqual(Set(r.evidencias[el.id]?.rutas ?? []), Set(el.rutas.map(\.path)))
        }
    }

    func testSinArchivoDeBloqueoNoSeOfrecenNiSeRetiran() throws {
        try simulado { raiz in
            let el = try proyecto(raiz)
            try fm.removeItem(at: raiz.appendingPathComponent("bun.lock"))
            XCTAssertFalse(AmpliacionDirecta.esDependencias(el))
            XCTAssertTrue(MaximoDirecto.lote(visibles: [el], indice: nil, sesion: .init(), deficit: 1_000_000_000).usuario.isEmpty)
            _ = limpiar([el])
            XCTAssertTrue(el.rutas.allSatisfy(existe))
        }
    }

    /// Reinstalar devuelve el paquete publicado, no la corrección ni el archivo que alguien dejó dentro.
    func testUnPaqueteQueCambioDespuesDeInstalarseSeConserva() throws {
        try simulado { raiz in
            _ = try proyecto(raiz)
            let modulos = raiz.appendingPathComponent("node_modules"), despues = Date().addingTimeInterval(3600)
            func fechar(_ relativa: String, _ fecha: Date = Date().addingTimeInterval(3600)) throws {
                try fm.setAttributes([.modificationDate: fecha], ofItemAtPath: modulos.path + "/" + relativa)
            }
            func ofrecidos() -> (dependencias: Set<String>, modificados: [String]) {
                let p = Escaner.partesNode(modulos)
                return (Set(p.dependencias.map(\.lastPathComponent)), p.modificados.sorted())
            }
            XCTAssertEqual(ofrecidos().dependencias, ["modulo", "@grupo", "otro"])
            // Una corrección a mano.
            try fechar("modulo/lib.js", despues)
            XCTAssertEqual(ofrecidos().dependencias, ["@grupo", "otro"])
            XCTAssertEqual(ofrecidos().modificados, ["modulo"])
            // Un documento antiguo que alguien movió ahí: solo cambia la fecha de la carpeta.
            try escribir(modulos.appendingPathComponent("@grupo/paquete/notas/tesis.docx"))
            try fechar("@grupo/paquete/notas/tesis.docx", .distantPast)
            try fechar("@grupo/paquete/notas")
            XCTAssertEqual(ofrecidos().dependencias, ["otro"])
            XCTAssertEqual(ofrecidos().modificados, ["@grupo/paquete", "modulo"])
            // El motivo llega a la fila.
            let c = Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: procesos(), accesoTotal: false)
            c.memoria.paquetesModificados[modulos.path] = ofrecidos().modificados
            let fila = Escaner().restoDelProyecto("Web", raiz: raiz.path, Escaner.partesNode(modulos).dependencias,
                [Artefacto(ruta: modulos.path, tipo: .node)], actividad: Date(), inactivo: false, conSalidas: false, perdidos: [], enGit: [], c)
            XCTAssertTrue(fila.motivos.contains { $0.texto.contains("@grupo/paquete y modulo") })
        }
    }

    func testLoQueDejanFinderYLasCompilacionesNoCuentaComoCambio() throws {
        try simulado { raiz in
            let modulos = raiz.appendingPathComponent("node_modules"), despues = Date().addingTimeInterval(3600)
            func paquete(_ nombre: String, _ archivos: [String], tardios: [String]) throws -> String {
                let p = modulos.appendingPathComponent(nombre)
                for a in ["package.json"] + archivos { try escribir(p.appendingPathComponent(a)) }
                for t in tardios { try fm.setAttributes([.modificationDate: despues], ofItemAtPath: p.appendingPathComponent(t).path) }
                return p.path
            }
            let regenerados = [
                try paquete("finder", ["lib/.DS_Store"], tardios: ["lib/.DS_Store", "lib"]),
                try paquete("nativo", ["binding.gyp", "build/Release/x.node"], tardios: ["build/Release/x.node", "build", ""]),
                try paquete("movil", ["android/build.gradle", "android/build/x.aar", "android/.cxx/x"], tardios: ["android/build/x.aar", "android/.cxx", "android"]),
                try paquete("electron", ["path.txt", "dist/version"], tardios: ["path.txt", "dist/version", ""])
            ]
            for p in regenerados { XCTAssertFalse(Escaner.cambiadoTrasInstalar(p), p) }
            for (nombre, archivos, tardios) in [("sin-receta", ["build/mio.js"], ["build/mio.js"]), ("otro", ["dist/x.js"], ["dist/x.js"]),
                                                ("mixto", ["binding.gyp", "build/x", "src/a.cc"], ["src/a.cc"])] {
                XCTAssertTrue(Escaner.cambiadoTrasInstalar(try paquete(nombre, archivos, tardios: tardios)), nombre)
            }
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(modulos.path + "/no-existe"))
            // Junto a algo regenerado, la carpeta no delata un archivo llegado de fuera. Lo delata su propia fecha.
            let movil = modulos.appendingPathComponent("movil/android/mío.txt")
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(regenerados[2]))
            Thread.sleep(forTimeInterval: 1.1)
            try escribir(movil)
            try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: movil.path)
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(regenerados[2], margen: 0, copiado: 0))
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(regenerados[2]), "Los gestores dan permisos un poco después de escribir")
        }
    }

    /// Un archivo sustituido por otro con la fecha antigua (cp -p, una copia de seguridad). Comprimir o enlazar no es un cambio.
    func testUnaCopiaConSuFechaAntiguaTambienCuentaComoCambio() throws {
        try simulado { raiz in
            func paquete(_ nombre: String) throws -> URL {
                let p = raiz.appendingPathComponent("node_modules/" + nombre)
                for a in ["package.json", "lib.js"] { try escribir(p.appendingPathComponent(a), Data(repeating: 65, count: 60_000)) }
                return p
            }
            let sustituido = try paquete("sustituido"), comprimido = try paquete("comprimido"), enlazado = try paquete("enlazado")
            Thread.sleep(forTimeInterval: 1.1)
            let otro = try escribir(raiz.appendingPathComponent("lib.js"), Data("mi arreglo".utf8))
            try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: otro.path)
            let destino = sustituido.appendingPathComponent("lib.js")
            XCTAssertEqual(rename(otro.path, destino.path), 0)
            XCTAssertEqual(Compresor.comprimir(Compresion(raices: [comprimido.path], minDias: 0), cancelado: { false }).comprimidos, 2)
            XCTAssertEqual(link(enlazado.path + "/lib.js", raiz.path + "/enlace.js"), 0)
            // La fecha de la carpeta delata el cambio de nombre. Se quita para mirar solo los archivos.
            for p in [sustituido, comprimido] { try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: p.path) }
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(sustituido.path, margen: 60, copiado: 0))
            for p in [comprimido, enlazado] { XCTAssertFalse(Escaner.cambiadoTrasInstalar(p.path, margen: 60, copiado: 0), p.path) }
        }
    }

    /// Al copiar un proyecto entero, todas las fechas de llegada pasan a ser la de la copia. Las de escritura delatan el arreglo.
    func testUnaCorreccionSigueContandoTrasCopiarElProyecto() throws {
        try simulado { raiz in
            func paquete(_ nombre: String, corregido: TimeInterval?, en archivo: String = "lib/b.js", hace dias: Double = 20) throws -> String {
                let p = raiz.appendingPathComponent("node_modules/" + nombre), instalado = Date().addingTimeInterval(-dias * 86_400)
                for a in ["package.json", "lib/a.js", "lib/b.js"] {
                    let u = try escribir(p.appendingPathComponent(a))
                    try fm.setAttributes([.modificationDate: instalado], ofItemAtPath: u.path)
                }
                if let corregido {
                    try fm.setAttributes([.modificationDate: instalado.addingTimeInterval(corregido)], ofItemAtPath: p.path + "/" + archivo)
                }
                return p.path
            }
            let intacto = try paquete("intacto", corregido: nil)
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(intacto))
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(try paquete("lento", corregido: 40)), "Descargarlo lleva su tiempo")
            let grande = try paquete("grande", corregido: nil), empezo = Date().addingTimeInterval(-20 * 86_400)
            for i in 1...12 {
                let u = try escribir(URL(fileURLWithPath: grande + "/lib/\(i).bin"))
                try fm.setAttributes([.modificationDate: empezo.addingTimeInterval(Double(i) * 90)], ofItemAtPath: u.path)
            }
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(grande), "Uno grande se escribe seguido, aunque tarde 18 minutos")
            for (n, segundos) in [400.0, 86_400].enumerated() {
                XCTAssertTrue(Escaner.cambiadoTrasInstalar(try paquete("corregido-\(n)", corregido: segundos)))
            }
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(try paquete("ficha", corregido: 86_400, en: "package.json")))
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(try paquete("antiguo", corregido: -86_400)), "Lo sustituyó uno más viejo")
            let ambos = try paquete("ambos", corregido: 86_400, en: "package.json")
            let misma = try XCTUnwrap(fm.attributesOfItem(atPath: ambos + "/package.json")[.modificationDate] as? Date)
            try fm.setAttributes([.modificationDate: misma], ofItemAtPath: ambos + "/lib/b.js")
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(ambos), "La ficha y otro archivo se corrigieron a la vez")

            // Bun clona lo que descargó otro día, y cada paquete conserva la fecha de su descarga.
            _ = try paquete("intacto/node_modules/interno", corregido: nil, hace: 5)
            _ = try paquete("intacto/node_modules/@grupo/otro", corregido: nil, hace: 30)
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(intacto), "Nadie cambió nada")
            _ = try paquete("intacto/node_modules/@grupo/tercero", corregido: 86_400, hace: 9)
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(intacto), "Uno de los de dentro está corregido")

            // Un instalador enlaza el programa de otro paquete, que llegó más tarde.
            let nativo = try paquete("nativo", corregido: nil), plataforma = try paquete("plataforma", corregido: nil, hace: 19)
            XCTAssertEqual(link(plataforma + "/lib/a.js", nativo + "/enlazado"), 0)
            XCTAssertFalse(Escaner.cambiadoTrasInstalar(nativo))
            // Si descomprime uno con su fecha, no se distingue de un cambio a mano. El paquete se conserva.
            let antiguo = try escribir(URL(fileURLWithPath: nativo + "/vendor/lib/nativo.dylib"))
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-900 * 86_400)], ofItemAtPath: antiguo.path)
            XCTAssertTrue(Escaner.cambiadoTrasInstalar(nativo))
        }
    }

    /// `inBundle` solo basta si el paquete viaja dentro de otro. Con su propia dirección, se descarga de ahí.
    func testUnPaqueteIncluidoConOrigenPropioSeCompruebaIgual() throws {
        try simulado { raiz in
            let modulos = raiz.appendingPathComponent("node_modules")
            try escribir(raiz.appendingPathComponent("package.json"))
            for n in ["uno", "dos", "tres"] { try instalar(modulos, n) }
            func entrada(_ clave: String, _ origen: String?, incluido: Bool = false) -> String {
                #""node_modules/\#(clave)":{"version":"1.0.0","integrity":"sha512-x"\#(origen.map { #","resolved":"\#($0)""# } ?? "")\#(incluido ? #","inBundle":true"# : "")}"#
            }
            let publico = "https://registry.npmjs.org/x.tgz"
            let entradas = ["uno", "dos", "tres"].map { entrada($0, publico) } + [
                entrada("uno/node_modules/a", nil, incluido: true), entrada("dos/node_modules/b", publico, incluido: true),
                entrada("tres/node_modules/c", "https://npm.empresa.com/c.tgz", incluido: true)]
            try escribir(raiz.appendingPathComponent("package-lock.json"), Data(#"{"packages":{\#(entradas.joined(separator: ","))}}"#.utf8))
            XCTAssertEqual(Set(Escaner.partesNode(modulos).dependencias.map(\.lastPathComponent)), ["uno", "dos"])
        }
    }

    func testSoloSeOfreceLoQueUnRegistroPublicoPuedeReponer() throws {
        try simulado { raiz in
            let modulos = raiz.appendingPathComponent("node_modules")
            try escribir(raiz.appendingPathComponent("package.json"))
            let origenes: [(String, String?)] = [
                ("publico", "https://registry.npmjs.org/publico/-/publico-1.0.0.tgz"), ("espejo", "https://registry.yarnpkg.com/espejo/-/espejo-1.0.0.tgz"),
                ("empresa", "https://npm.empresa.com/empresa-1.0.0.tgz"), ("suelto", "https://codeload.github.com/x/suelto/tar.gz/abc"),
                ("parecido", "https://registry.npmjs.org.empresa.com/parecido-1.0.0.tgz"), ("claro", "http://registry.npmjs.org/claro-1.0.0.tgz"),
                ("local", "file:local-1.0.0.tgz"), ("equipo", "http://localhost:4873/equipo-1.0.0.tgz"), ("seguro", "https://localhost:4873/s.tgz"),
                ("casa", "https://nas.local/casa-1.0.0.tgz"), ("ip", "https://192.168.1.4/ip.tgz"), ("git", "git+ssh://git@github.com/x/git.git#abc"),
                ("ausente", nil)]
            for (n, _) in origenes { try escribir(modulos.appendingPathComponent(n + "/package.json"), Data(#"{"name":"\#(n)","version":"1.0.0"}"#.utf8)) }
            func ofrecidos() -> Set<String> { Set(Escaner.partesNode(modulos).dependencias.map(\.lastPathComponent)) }
            let npm = origenes.map { n, r in
                #""node_modules/\#(n)":{"version":"1.0.0","integrity":"sha512-x"\#(r.map { #","resolved":"\#($0)""# } ?? "")}"#
            }
            let bloqueo = try escribir(raiz.appendingPathComponent("package-lock.json"), Data(#"{"packages":{\#(npm.joined(separator: ","))}}"#.utf8))
            XCTAssertEqual(ofrecidos(), ["publico", "espejo"])
            try fm.removeItem(at: bloqueo)
            // Bun deja vacío el registro público y escribe la dirección de cualquier otro.
            let bun = origenes.map { n, r in
                #""\#(n)":["\#(n)@1.0.0","\#(n == "publico" ? "" : r ?? "")",{},"sha512-x"]"#
            }
            try escribir(raiz.appendingPathComponent("bun.lock"), Data(#"{"packages":{\#(bun.joined(separator: ","))}}"#.utf8))
            XCTAssertEqual(ofrecidos(), ["publico", "espejo", "ausente"])
        }
    }

    private func instalar(_ carpeta: URL, _ nombre: String, version: String = "1.0.0") throws {
        try escribir(carpeta.appendingPathComponent(nombre + "/package.json"), Data(#"{"name":"\#(nombre)","version":"\#(version)"}"#.utf8))
    }

    /// Retirar un paquete se lleva también los que tiene dentro.
    func testUnPaqueteConOtroPropioDentroSeConserva() throws {
        try simulado { raiz in
            let modulos = raiz.appendingPathComponent("node_modules"), publico = "https://registry.npmjs.org/x.tgz"
            try escribir(raiz.appendingPathComponent("package.json"))
            for n in ["marco", "limpio", "completo", "hondo", "@grupo/marco", "suelto"] { try instalar(modulos, n) }
            func ofrecidos() -> Set<String> { Set(Escaner.partesNode(modulos).dependencias.map(\.lastPathComponent)) }
            func npm(_ clave: String, _ origen: String?, _ extra: String = "") -> String {
                #""node_modules/\#(clave)":{"version":"1.0.0","integrity":"sha512-x"\#(origen.map { #","resolved":"\#($0)""# } ?? "")\#(extra)}"#
            }
            let dentro = "/node_modules/"
            let entradas = ["marco", "limpio", "completo", "hondo", "@grupo/marco", "suelto"].map { npm($0, publico) } + [
                npm("marco" + dentro + "interno", "https://npm.empresa.com/i.tgz"), npm("limpio" + dentro + "otro", publico),
                npm("completo" + dentro + "incluido", nil, #","inBundle":true"#), npm("hondo" + dentro + "a", publico),
                npm("hondo" + dentro + "a" + dentro + "b", "file:b.tgz"), npm("@grupo/marco" + dentro + "@otro/c", "git+ssh://git@github.com/x/c.git#1")]
            let bloqueo = try escribir(raiz.appendingPathComponent("package-lock.json"), Data(#"{"packages":{\#(entradas.joined(separator: ","))}}"#.utf8))
            XCTAssertEqual(ofrecidos(), ["limpio", "completo", "suelto"])
            try fm.removeItem(at: bloqueo)
            func bun(_ clave: String, _ id: String, _ origen: String = "") -> String { #""\#(clave)":["\#(id)","\#(origen)",{},"sha512-x"]"# }
            let lineas = ["marco", "limpio", "completo", "hondo", "@grupo/marco", "suelto"].map { bun($0, $0 + "@1.0.0") } + [
                bun("marco/interno", "interno@1.0.0", "https://npm.empresa.com/"), bun("limpio/otro", "otro@2.0.0"),
                bun("hondo/a", "a@1.0.0"), bun("hondo/a/b", "b@github:x/b#abc"), bun("@grupo/marco/@otro/c", "@otro/c@workspace:c")]
            try escribir(raiz.appendingPathComponent("bun.lock"), Data(#"{"packages":{\#(lineas.joined(separator: ","))}}"#.utf8))
            XCTAssertEqual(ofrecidos(), ["limpio", "completo", "suelto"])
        }
    }

    /// Un módulo del repositorio con su propia copia de un paquete, distinta de la de la raíz.
    func testCadaModuloDeUnRepositorioSeComparaConSuPropiaEntrada() throws {
        try simulado { raiz in
            let web = raiz.appendingPathComponent("packages/web"), modulos = web.appendingPathComponent("node_modules")
            try escribir(raiz.appendingPathComponent("package.json"))
            try escribir(web.appendingPathComponent("package.json"), Data(#"{"name":"@mio/web"}"#.utf8))
            try instalar(modulos, "lib", version: "2.0.0")
            try instalar(modulos, "comun")
            func ofrecidos() -> Set<String> { Set(Escaner.partesNode(modulos, raiz: raiz.path).dependencias.map(\.lastPathComponent)) }
            let bloqueo = raiz.appendingPathComponent("bun.lock")
            for (origen, esperados) in [("", ["lib", "comun"]), ("https://npm.empresa.com/", ["comun"])] {
                try escribir(bloqueo, Data(#"{"packages":{"lib":["lib@1.0.0",""],"comun":["comun@1.0.0",""],"@mio/web":["@mio/web@workspace:packages/web"],"@mio/web/lib":["lib@2.0.0","\#(origen)"]}}"#.utf8))
                XCTAssertEqual(ofrecidos(), Set(esperados), origen)
            }
            try fm.removeItem(at: bloqueo)
            func npm(_ clave: String, _ version: String, _ host: String) -> String {
                #""\#(clave)":{"version":"\#(version)","integrity":"sha512-x","resolved":"https://\#(host)/x.tgz"}"#
            }
            for (host, esperados) in [("registry.npmjs.org", ["lib"]), ("npm.empresa.com", [])] {
                let entradas = [npm("node_modules/lib", "1.0.0", "registry.npmjs.org"), npm("node_modules/comun", "1.0.0", "registry.npmjs.org"),
                                npm("packages/web/node_modules/lib", "2.0.0", host)]
                try escribir(raiz.appendingPathComponent("package-lock.json"), Data(#"{"packages":{\#(entradas.joined(separator: ","))}}"#.utf8))
                XCTAssertEqual(ofrecidos(), Set(esperados), host)
            }
        }
    }

    func testSoloSeOfreceLoQueInstaloElGestorDelBloqueo() throws {
        try simulado { raiz in
            let el = try proyecto(raiz), modulos = raiz.path + "/node_modules"
            XCTAssertTrue(AmpliacionDirecta.esDependencias(el))
            // Finder deja su archivo en las carpetas que se abren.
            try escribir(URL(fileURLWithPath: modulos + "/@grupo/.DS_Store"))
            XCTAssertTrue(Escaner.partesNode(URL(fileURLWithPath: modulos)).dependencias.contains { $0.lastPathComponent == "@grupo" })
            for marca in [".yarn-integrity", ".yarn-state.yml", ".modules.yaml"] {
                let u = try escribir(URL(fileURLWithPath: modulos + "/" + marca))
                XCTAssertFalse(AmpliacionDirecta.esDependencias(el), marca)
                try fm.removeItem(at: u)
            }
            XCTAssertTrue(AmpliacionDirecta.esDependencias(el))
            // En el formato binario de Bun no se ve de dónde vino cada paquete.
            try fm.moveItem(atPath: raiz.path + "/bun.lock", toPath: raiz.path + "/bun.lockb")
            XCTAssertFalse(AmpliacionDirecta.esDependencias(el))
        }
    }

    /// Con el sello en su sitio, «bun run dev» de OpenBot no reinstala aunque falten los paquetes.
    func testElSelloDeOpenBotSaleAntesQueLosPaquetes() throws {
        try simulado { raiz in
            let modulos = raiz.appendingPathComponent("node_modules"), sello = modulos.appendingPathComponent(Escaner.selloOpenBot)
            try escribir(sello, Data("0a1b2c3d\n".utf8))
            let el = try proyecto(raiz)
            XCTAssertEqual(el.rutas.first?.path, sello.path)
            XCTAssertTrue(AmpliacionDirecta.esDependencias(el) && MaximoDirecto.admite(el))
            XCTAssertTrue(AmpliacionDirecta.reparos(el).rechazadas.isEmpty)
            let r = limpiar([el], cancelado: { !self.existe(sello) })
            XCTAssertEqual(r.evidencias[el.id]?.rutas, [sello.path])
            XCTAssertTrue(existe(modulos.appendingPathComponent("modulo/lib.js")))
            // Ni vacío, ni enlazado, ni en un proyecto sin nada que retirar.
            try escribir(sello, Data())
            XCTAssertFalse(Escaner.partesNode(modulos).dependencias.contains { $0.path == sello.path })
            try fm.removeItem(at: sello)
            try fm.createSymbolicLink(at: sello, withDestinationURL: raiz.appendingPathComponent("package.json"))
            XCTAssertFalse(Escaner.partesNode(modulos).dependencias.contains { $0.path == sello.path })
            try fm.removeItem(at: sello)
            try escribir(sello, Data("0a1b2c3d\n".utf8))
            for n in ["modulo", "@grupo", "otro"] { try fm.removeItem(at: modulos.appendingPathComponent(n)) }
            XCTAssertTrue(Escaner.partesNode(modulos).dependencias.isEmpty)
        }
    }

    func testElSelloVaConLosPaquetesQueSeRetiranAunqueOtrosEsperen() throws {
        try simulado { base in
            let raiz = base.appendingPathComponent("OpenBot-prueba")
            try escribir(raiz.appendingPathComponent("node_modules/" + Escaner.selloOpenBot), Data("0a1b2c3d\n".utf8))
            _ = try proyecto(raiz)
            let modulos = raiz.appendingPathComponent("node_modules")
            let rutas = Escaner.selloPrimero(Escaner.partesNode(modulos).dependencias.reversed())
            XCTAssertEqual(rutas.first?.lastPathComponent, Escaner.selloOpenBot)
            // package.json y bun.lock acaban de crearse. Se mira como si hubieran pasado tres horas.
            func grupos(_ ahora: Date) -> [[String]] {
                Escaner.gruposNode(rutas, modulos: modulos.path, raiz: raiz.path, indice: Indice(), ahora: ahora).map { $0.map(\.lastPathComponent) }
            }
            let luego = Date().addingTimeInterval(3 * 3600)
            try fm.setAttributes([.modificationDate: luego], ofItemAtPath: modulos.path + "/otro/lib.js")
            XCTAssertEqual(grupos(luego).map(Set.init), [[Escaner.selloOpenBot, "modulo", "@grupo"], ["otro"]])
            XCTAssertEqual(grupos(luego).first?.first, Escaner.selloOpenBot)
        }
    }

    func testUnPaqueteConClavesSeConservaEnteroYSeExplica() throws {
        try simulado { raiz in
            let el = try proyecto(raiz)
            let clave = try escribir(raiz.appendingPathComponent("node_modules/otro/.env"), Data("CLAVE=1".utf8))
            let actual = Elemento(nombre: el.nombre, detalle: "", consecuencia: "", rutas: el.rutas, tamanosRutas: el.tamanosRutas,
                              tamano: el.tamano, categoria: .proyectos, riesgo: .seguro, seleccionado: true, marcable: true,
                              enUso: el.enUso, nivel: .maximo, cambioAnalizado: Date())
            let r = limpiar([actual])
            XCTAssertTrue(existe(clave) && existe(raiz.appendingPathComponent("node_modules/otro/lib.js")))
            XCTAssertFalse(existe(raiz.appendingPathComponent("node_modules/modulo")))
            let e = try XCTUnwrap(r.evidencias[actual.id])
            XCTAssertEqual(e.estado, .parcial, "\(r.omitidos) \(r.errores)")
            XCTAssertTrue(e.motivo.contains("otro") && e.motivo.contains("protegida"), e.motivo)
            XCTAssertEqual(e.rutas.count, 2)
        }
    }

    func testDetenerDejaLosPaquetesRestantesCompletos() throws {
        try simulado { raiz in
            let el = try proyecto(raiz)
            let primera = try XCTUnwrap(el.rutas.first)
            let r = limpiar([el], cancelado: { !self.existe(primera) })
            XCTAssertFalse(existe(primera))
            for u in el.rutas.dropFirst() { XCTAssertTrue(existe(u), u.path) }
            XCTAssertEqual(r.evidencias[el.id]?.estado, .parcial)
            XCTAssertEqual(r.evidencias[el.id]?.rutas, [primera.path])
            // El motivo no repite el nombre de la fila ni la misma frase.
            let motivo = try XCTUnwrap(r.evidencias[el.id]?.motivo)
            XCTAssertFalse(motivo.contains(el.nombre), motivo)
            XCTAssertEqual(motivo.components(separatedBy: "Se detuvo la limpieza.").count, 2, motivo)
        }
    }

    func testLosIntermediosDeLasVersionesAnterioresDeCargo() throws {
        try simulado { raiz in
            let target = raiz.appendingPathComponent("target/release")
            for d in ["deps", ".fingerprint"] { try escribir(target.appendingPathComponent(d + "/pieza-1a2b3c4d5e6f7a8b/dato.o")) }
            XCTAssertFalse(Escaner.esIntermedio(target.path + "/deps"), "Sin Cargo.toml no se sabe de quién es")
            try escribir(raiz.appendingPathComponent("Cargo.toml"))
            for d in ["deps", ".fingerprint"] { XCTAssertTrue(Escaner.esIntermedio(target.path + "/" + d), d) }
            for d in ["", "/herramienta", "/examples", "/deps/pieza"] { XCTAssertFalse(Escaner.esIntermedio(target.path + d), d) }
            XCTAssertFalse(Escaner.esIntermedio(raiz.path + "/target/x86_64/deps"))
        }
    }

    // MARK: - Caché de Bun

    private func cacheBun() throws -> URL {
        let cache = Rutas.enHome(".bun/install/cache")
        for n in ["@grupo/uno", "dos"] {
            let p = cache.appendingPathComponent(n + "@1.2.3@@@1")
            try escribir(p.appendingPathComponent("package.json"), Data(#"{"name":"\#(n)","version":"1.2.3"}"#.utf8))
            try escribir(p.appendingPathComponent("lib/datos.js"), Data(repeating: 42, count: 1_048_576))
            try fm.createDirectory(at: cache.appendingPathComponent(n), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: cache.appendingPathComponent(n + "/1.2.3@@@1"), withDestinationURL: p)
        }
        try escribir(cache.appendingPathComponent("1a2b3c4d.npm"))
        return cache
    }

    private func filaBun(_ modulos: [String] = []) throws -> Elemento {
        let hace = Int(Date().addingTimeInterval(-3 * 3600).timeIntervalSince1970)
        var el = try XCTUnwrap(CacheBun.completa(modulos: modulos, bytes: 2_097_152, ultimo: hace))
        el.marcable = true
        el.tamano = 2_097_152
        el.tamanosRutas = [2_097_152]
        return el
    }

    func testLaCacheCompletaDeBunSaleYLasInstalacionesSiguen() throws {
        try simulado { raiz in
            let cache = try cacheBun()
            let instalado = raiz.appendingPathComponent("node_modules/dos/datos.js")
            try fm.createDirectory(at: instalado.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertEqual(clonefile(cache.path + "/dos@1.2.3@@@1/lib/datos.js", instalado.path, 0), 0)
            let programa = try escribir(Rutas.enHome(".bun/bin/bun"))
            let el = try filaBun([raiz.path + "/node_modules"])
            XCTAssertTrue(AmpliacionDirecta.esBunCompleta(el) && MaximoDirecto.admite(el))
            XCTAssertFalse(CacheBun.permite(el, maximo: false, procesos: procesos()))
            let lote = MaximoDirecto.lote(visibles: [el], indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(lote.usuario.map(\.id), [el.id])
            let e = AmpliacionDirecta.retirar(el, capturar: procesos, cancelado: { false }, progreso: { _ in })
            XCTAssertNil(e?.aviso)
            XCTAssertEqual(e?.eliminadas.map(\.0), [cache.path])
            XCTAssertFalse(existe(cache))
            XCTAssertTrue(existe(programa))
            XCTAssertEqual(try Data(contentsOf: instalado).count, 1_048_576)
        }
    }

    func testUnaEntradaDesconocidaEnLaCacheDeBunSeQueda() throws {
        try simulado { _ in
            let cache = try cacheBun()
            let mia = try escribir(cache.appendingPathComponent("notas/mías.txt"), Data("importante".utf8))
            let el = try filaBun()
            XCTAssertTrue(el.detalle.contains("no reconozco"))
            let e = try XCTUnwrap(AmpliacionDirecta.retirar(el, capturar: procesos, cancelado: { false }, progreso: { _ in }))
            XCTAssertTrue(existe(mia))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.path), ["notas"])
            XCTAssertEqual(e.aviso?.contains("no reconozco"), true)
        }
    }

    func testUnProyectoEnlazadoALaCacheImpideOfrecerla() throws {
        try simulado { raiz in
            let cache = try cacheBun()
            let modulos = raiz.appendingPathComponent("node_modules")
            try fm.createDirectory(at: modulos, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: modulos.appendingPathComponent("dos"),
                                      withDestinationURL: cache.appendingPathComponent("dos@1.2.3@@@1"))
            let hace = Int(Date().addingTimeInterval(-3 * 3600).timeIntervalSince1970)
            XCTAssertNil(CacheBun.completa(modulos: [modulos.path], bytes: 1, ultimo: hace))
        }
    }

    /// Una herramienta hecha de enlaces casi no ocupa y puede estar en una carpeta oculta o en los datos de una app.
    func testUnaHerramientaOcultaEnlazadaTambienConservaLaCache() throws {
        try simulado { raiz in
            let cache = try cacheBun(), claude = Rutas.enHome("Library/Application Support/Claude")
            defer { try? fm.removeItem(at: claude) }
            try escribir(claude.appendingPathComponent("Cache.noindex/Cache_Data/f_1"), Data(repeating: 1, count: 1_200_000))
            try fm.createSymbolicLink(atPath: claude.path + "/Cache", withDestinationPath: "Cache.noindex")
            let antes = Date().addingTimeInterval(-3 * 86_400)
            for r in fm.enumerator(atPath: cache.path)?.allObjects as? [String] ?? [] where !r.hasSuffix("1.2.3@@@1") || r.contains("dos@") {
                try? fm.setAttributes([.modificationDate: antes], ofItemAtPath: cache.path + "/" + r)
            }
            func analisis() -> Contexto {
                Contexto(indice: Indice.construir(accesoTotal: true) { _ in }, apps: AppsInstaladas(), procesos: procesos(), accesoTotal: true)
            }
            let libre = analisis()
            XCTAssertEqual(libre.indice.cachesInternas.map(\.ruta).filter { $0.hasPrefix(claude.path + "/") }, [claude.path + "/Cache.noindex"])
            XCTAssertEqual(Escaner().reservaDirecta(libre).map(\.nombre), ["Caché completa de Bun"])
            let oculta = raiz.appendingPathComponent(".herramienta/node_modules")
            try fm.createDirectory(at: oculta.appendingPathComponent("dos/lib"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: oculta.path + "/dos/lib/datos.js", withDestinationPath: cache.path + "/dos@1.2.3@@@1/lib/datos.js")
            try fm.createDirectory(at: oculta.appendingPathComponent("dos/node_modules/tres"), withIntermediateDirectories: true)
            let enlazada = analisis()
            XCTAssertEqual(enlazada.indice.modulosNode.filter { $0.hasPrefix(raiz.path) }, [oculta.path])
            XCTAssertNil(enlazada.indice.info(oculta.path), "No llega al tamaño que registra el índice")
            XCTAssertTrue(Escaner().reservaDirecta(enlazada).isEmpty)
        }
    }

    func testUnaFilaDeCompilacionSigueSinLaRutaQueSeRechaza() throws {
        try simulado { raiz in
            try escribir(raiz.appendingPathComponent("build.gradle"))
            let buena = raiz.appendingPathComponent("build/intermediates"), mala = raiz.appendingPathComponent("build/tmp")
            try escribir(buena.appendingPathComponent("clases/a.dex"), Data(repeating: 1, count: 40_000))
            try escribir(mala.appendingPathComponent("Prueba.app/Contents/Info.plist"))
            var el = Elemento(nombre: "Intermedios de compilación de Web", detalle: "", consecuencia: "", rutas: [mala, buena],
                              tamanosRutas: [7_000_000, 3_000_000], tamano: 10_000_000, liberable: 9_000_000, liberablesRutas: [6_500_000, 2_500_000],
                              categoria: .proyectos, riesgo: .seguro, seleccionado: true, marcable: true,
                              enUso: .proyecto(nombre: "Web", raiz: raiz.path), cambioAnalizado: Date())
            XCTAssertTrue(AmpliacionDirecta.esIntermedios(el))
            let vista = try XCTUnwrap(MaximoDirecto.presentables([el]).first)
            XCTAssertEqual(vista.id, el.id)
            XCTAssertTrue(vista.marcable)
            XCTAssertEqual(vista.rutas, [buena])
            XCTAssertEqual([vista.tamano, vista.bytesLiberables], [3_000_000, 2_500_000])
            el.rutas = [mala]
            el.tamanosRutas = [7_000_000]
            XCTAssertEqual(MaximoDirecto.presentables([el]).map(\.marcable), [false])
        }
    }

    /// Una tubería no se puede comprobar y el enlace de Turborepo con su equipo es configuración.
    func testLoQueNuncaSePodraRetirarNoSeAnuncia() throws {
        try simulado { raiz in
            try escribir(raiz.appendingPathComponent("package.json"))
            for n in [".next/server/a.js", ".parcel-cache/b.bin", ".turbo/cache/c.tar"] { try escribir(raiz.appendingPathComponent(n)) }
            func vista(_ nombres: [String]) -> [String] {
                let el = Elemento(nombre: "Intermedios de compilación de Web", detalle: "", consecuencia: "",
                                  rutas: nombres.map(raiz.appendingPathComponent), tamanosRutas: nombres.map { _ in 5_000_000 },
                                  tamano: 5_000_000 * Int64(nombres.count), categoria: .proyectos, riesgo: .seguro, seleccionado: true, marcable: true,
                                  enUso: .proyecto(nombre: "Web", raiz: raiz.path), cambioAnalizado: Date())
                XCTAssertTrue(AmpliacionDirecta.esIntermedios(el))
                return MaximoDirecto.presentables([el]).filter(\.marcable).flatMap { $0.rutas.map(\.lastPathComponent) }
            }
            XCTAssertEqual(vista([".next", ".parcel-cache", ".turbo"]), [".next", ".parcel-cache", ".turbo"])
            XCTAssertEqual(mkfifo(raiz.path + "/.parcel-cache/tuberia", 0o600), 0)
            let enlace = try escribir(raiz.appendingPathComponent(".turbo/config.json"), Data(#"{"teamId":"equipo"}"#.utf8))
            XCTAssertEqual(vista([".next", ".parcel-cache", ".turbo"]), [".next"])
            XCTAssertTrue(vista([".turbo"]).isEmpty)
            XCTAssertTrue(existe(enlace))
        }
    }

    /// Una caché de una app son carpetas que no dependen entre sí.
    func testUnaCarpetaDeCacheQueCambioNoDejaFueraALasDemas() throws {
        try simulado { _ in
            let app = Rutas.enHome("Library/Application Support/Antigravity")
            defer { try? fm.removeItem(at: app) }
            func fila() throws -> Elemento {
                try? fm.removeItem(at: app)
                let rutas = ["CachedData", "Cache", "Code Cache"].map(app.appendingPathComponent)
                for u in rutas { try escribir(u.appendingPathComponent("datos/f_1"), Data(repeating: 1, count: 1_000_000)) }
                Thread.sleep(forTimeInterval: 0.02)
                return Elemento(nombre: "Caché interna de Antigravity", detalle: "", consecuencia: "", rutas: rutas, tamanosRutas: [1_000_000, 1_000_000, 1_000_000],
                                tamano: 3_000_000, categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true,
                                enUso: .app(nombre: "Antigravity", claves: ["com.google.antigravity"]), dueno: "Antigravity")
            }
            for cambia in 0..<3 {
                let el = try fila()
                XCTAssertTrue(MaximoDirecto.admite(el))
                Thread.sleep(forTimeInterval: 0.02)
                let nuevo = try escribir(el.rutas[cambia].appendingPathComponent("datos/nuevo"))
                let r = limpiar([el]), e = try XCTUnwrap(r.evidencias[el.id])
                XCTAssertEqual(e.estado, .parcial, "\(r.omitidos)")
                XCTAssertEqual(Set(e.rutas), Set(el.rutas.map(\.path)).subtracting([el.rutas[cambia].path]))
                XCTAssertTrue(existe(nuevo))
                // La lista se queda con lo que sigue ahí.
                let queda = try XCTUnwrap(r.sinLimpiados([el]).first)
                XCTAssertEqual(queda.rutas, [el.rutas[cambia]])
                XCTAssertEqual(queda.tamano, 1_000_000)
            }
            // Una con datos de sesión se rechazaría siempre. Las otras dos se anuncian sin ella.
            let el = try fila()
            try escribir(el.rutas[0].appendingPathComponent("Sessions/actual"))
            let vale = MaximoDirecto.presentables([el])
            XCTAssertEqual(vale.first?.rutas, Array(el.rutas.dropFirst()))
            // Al cerrar la app se parte de la fila del análisis. Sigue valiendo solo lo que se enseñó.
            let plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: vale, indice: nil, sesion: .init(), deficit: 1), fuentes: [])
            let otra = cache("Library/Caches/pip")
            XCTAssertEqual(plan.soloAnunciadas([el, otra]).map(\.rutas), [Array(el.rutas.dropFirst()), otra.rutas])
        }
    }

    /// Que una carpeta cambie puede ser la app que se acaba de abrir. No se sigue con las demás sin volver a mirar.
    func testTrasUnaCarpetaQueCambioSeMiraOtraVezQuienLaUsa() throws {
        try simulado { _ in
            let app = Rutas.enHome("Library/Application Support/Antigravity")
            defer { try? fm.removeItem(at: app) }
            let rutas = ["Cache", "Code Cache", "GPUCache"].map(app.appendingPathComponent)
            for u in rutas { try escribir(u.appendingPathComponent("datos/f_1"), Data(repeating: 1, count: 1_000_000)) }
            Thread.sleep(forTimeInterval: 0.02)
            let el = Elemento(nombre: "Caché interna de Antigravity", detalle: "", consecuencia: "", rutas: rutas, tamanosRutas: [1_000_000, 1_000_000, 1_000_000],
                              tamano: 3_000_000, categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true,
                              enUso: .app(nombre: "Antigravity", claves: ["com.google.antigravity"]), dueno: "Antigravity")
            Thread.sleep(forTimeInterval: 0.02)
            try escribir(rutas[0].appendingPathComponent("datos/nuevo"))
            for seAbre in [true, false] {
                var capturas = 0
                let r = Limpiador.limpiar([el], modo: .definitivo, maximo: true, soloLoteRevisado: true, progreso: { _, _ in }, capturar: {
                    capturas += 1
                    var p = self.procesos()
                    if seAbre && capturas > 1 { p.apps = [.init(nombre: "Antigravity", bundleID: "com.google.antigravity", pid: 700_300)] }
                    return p
                })
                XCTAssertEqual(capturas, 2)
                XCTAssertEqual(r.evidencias[el.id]?.estado, seAbre ? .omitido : .parcial, "\(r.omitidos) \(r.parciales)")
                XCTAssertEqual(rutas.map(existe), seAbre ? [true, true, true] : [true, false, false])
            }
        }
    }

    /// Con Brave abierto su caché cambia siempre. Al cerrarlo quedaban las entradas anteriores, que después se
    /// rechazaban todas, y la vista previa anunciaba un espacio que nunca salía.
    func testTrasCerrarBraveSalenLasEntradasQueNoCambiaron() throws {
        try simulado { _ in
            let caches = Rutas.enHome("Library/Caches"), perfil = caches.appendingPathComponent("BraveSoftware/Brave-Browser/Default")
            defer { try? fm.removeItem(at: caches.appendingPathComponent("BraveSoftware")) }
            let disco = perfil.appendingPathComponent("Cache/Cache_Data"), codigo = perfil.appendingPathComponent("Code Cache/js")
            let entrada = Data([0x30, 0x5c, 0x72, 0xa7, 0x1b, 0x6d, 0xfb, 0xfc, 5, 0, 0, 0, 12, 0, 0, 0]) + Data(repeating: 17, count: 400_000)
            let entradas = try [disco, disco, codigo, disco].enumerated().map { i, carpeta -> URL in
                let u = try escribir(carpeta.appendingPathComponent("0123456789abcde\(i)_0"), entrada)
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: u.path)
                return u
            }
            let antiguas = Array(entradas.prefix(3)), cambia = entradas[3]
            let indice = try escribir(disco.appendingPathComponent("index-dir/the-real-index"))
            Thread.sleep(forTimeInterval: 0.02)
            let id = "com.brave.browser", pid: pid_t = 700_400, app = URL(fileURLWithPath: "/Applications/Brave Browser.app")
            let rutas = ["Cache", "Code Cache"].map(perfil.appendingPathComponent), tamanos = rutas.map { Tamanos.recorriendo($0.path) }
            var el = Elemento(nombre: "Caché de disco de Brave", detalle: "", consecuencia: "", rutas: rutas, tamanosRutas: tamanos,
                              tamano: tamanos.reduce(0, +), liberable: tamanos.reduce(0, +), liberablesRutas: tamanos, categoria: .cachesApps, riesgo: .seguro,
                              seleccionado: true, marcable: true, enUso: .app(nombre: "Brave Browser", claves: ["com.brave.Browser"]), cambioAnalizado: Date())
            var p = procesos()
            p.apps = [.init(nombre: "Brave Browser", bundleID: id, pid: pid, url: app)]
            Evaluador.actualizarUso(&el, procesos: p)
            let cierres = CierresDeSesion(activas: PermisoCierreSesion.aplicaciones([el], p, raicesAndroid: []) {
                .init(propietario: getuid(), segundos: 1, microsegundos: UInt64($0), ejecutable: app.path + "/Contents/MacOS/Brave Browser")
            }, global: true)
            var plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [el], indice: nil, sesion: cierres, deficit: 1_000_000_000), fuentes: [])
            XCTAssertEqual(plan.filas.map(\.alCerrar), [true])

            let conjunto = CierreConjuntoMaximo(apps: cierres.activas.map(\.bloqueo), sesion: cierres, elementos: [el], niveles: [el.nivel])
            let preparadas = conjunto.preparar { false }, luego = Date().addingTimeInterval(3600)
            XCTAssertEqual(Array(preparadas.keys), [id])
            let previa = try XCTUnwrap(preparadas[id])
            // Brave escribe hasta el último momento.
            try entrada.write(to: cambia)
            try escribir(indice, Data("otro".utf8))
            let nueva = try escribir(disco.appendingPathComponent("ffffffffffffffff_0"), entrada)
            let final = try XCTUnwrap(previa.ajustar(el, procesos: procesos(), ahora: luego))
            XCTAssertEqual(Set(final.rutas.map(\.path)), Set(antiguas.map(\.path)))
            // Da igual quién la cerrara: el botón o Gustavo, mientras miraba la vista previa.
            for (estado, r) in [("botón", CierreConjuntoMaximo.Cierres(enviados: [id: [pid]])), ("Gustavo", .init(ausentes: [id]))] {
                let balance = conjunto.resultado(r, salieron: [pid])
                XCTAssertEqual(conjunto.recuperar(balance, caches: preparadas, ahora: luego, cancelado: { false }, capturar: procesos).map { Set($0.rutas) },
                               [Set(final.rutas)], estado)
            }
            XCTAssertTrue(conjunto.recuperar(conjunto.resultado(.init(), salieron: []), caches: preparadas, ahora: luego, cancelado: { false },
                                             capturar: procesos).isEmpty, "Si sigue abierta no se toca")
            // Y si se abrió y se cerró entre el análisis y el botón, que no llegó a verla abierta.
            let alDia = CacheTrasCierre.alDia(el, procesos: procesos(), ahora: luego)
            XCTAssertEqual(alDia.id, el.id)
            XCTAssertEqual(Set(alDia.rutas), Set(final.rutas))
            XCTAssertEqual(CacheTrasCierre.alDia(el, procesos: p, ahora: luego).rutas, el.rutas, "Con Brave abierto no se prepara nada")
            XCTAssertEqual(CacheTrasCierre.alDia(final, procesos: procesos(), ahora: luego).rutas, final.rutas)
            XCTAssertTrue(MaximoDirecto.admite(final) && AmpliacionDirecta.rutasIndependientes(final))
            for otra in ["Local State", "Default/Cookies", "Default/Cache/Cache_Data/index", "Default/Cache/Cache_Data/0123456789abcde0_1"] {
                var ajena = final
                ajena.rutas.append(perfil.deletingLastPathComponent().appendingPathComponent(otra))
                XCTAssertFalse(MaximoDirecto.admite(ajena), otra)
            }

            let r = limpiar([final]), e = try XCTUnwrap(r.evidencias[el.id])
            XCTAssertEqual(e.estado, .eliminado, "\(r.omitidos) \(r.parciales)")
            XCTAssertEqual(Set(e.rutas), Set(antiguas.map(\.path)))
            XCTAssertGreaterThanOrEqual(e.bytes, 1_200_000)
            XCTAssertFalse(antiguas.contains(where: existe))
            XCTAssertTrue(existe(nueva) && existe(indice) && existe(cambia))
            // El resultado no dice que saliera entera, y la lista deja de anunciar lo que ya salió.
            plan.conciliar(lote: [final], evidencias: r.evidencias, parada: nil)
            XCTAssertEqual(plan.filas[0].resultado?.estado, .parcial)
            XCTAssertEqual(plan.filas[0].resultado?.motivo, "La caché cambió al cerrar la app. Solo se retiraron las entradas verificadas.")
            var cerrada = el
            cerrada.comprobarUso(procesos())
            var sinCierre = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [cerrada], indice: nil, sesion: .init(), deficit: 1_000_000_000), fuentes: [])
            XCTAssertEqual(sinCierre.filas.map(\.alCerrar), [false])
            sinCierre.conciliar(lote: [alDia], evidencias: r.evidencias, parada: nil)
            XCTAssertEqual(sinCierre.filas.map { $0.resultado?.estado }, [.parcial], "Tampoco salió entera")
            let queda = try XCTUnwrap(r.sinLimpiados([el]).first)
            XCTAssertEqual(queda.rutas, el.rutas)
            XCTAssertEqual(queda.tamanosRutas, rutas.map { Tamanos.recorriendo($0.path) }.enumerated().map { min($1, tamanos[$0]) })
            XCTAssertEqual(queda.tamano, queda.tamanosRutas.reduce(0, +))
            XCTAssertEqual(queda.bytesLiberables, queda.tamano)
            XCTAssertLessThan(queda.tamano, el.tamano * 2 / 3)
        }
    }

    /// Codex guarda casi toda su caché en la partición de su navegador, con las mismas tres carpetas.
    func testTrasCerrarCodexSalenTambienLasEntradasDeSuNavegador() throws {
        try simulado { _ in
            let raiz = Rutas.enHome("Library/Caches/Codex"), perfil = raiz.appendingPathComponent("Default")
            defer { try? fm.removeItem(at: raiz) }
            let entrada = Data([0x30, 0x5c, 0x72, 0xa7, 0x1b, 0x6d, 0xfb, 0xfc, 5, 0, 0, 0, 12, 0, 0, 0]) + Data(repeating: 17, count: 40_000)
            let particion = "Partitions/codex-browser-app/"
            let debidas = try ["Cache/Cache_Data", "Code Cache/js", "Code Cache/wasm"].flatMap { [$0, particion + $0] }.map {
                try escribir(perfil.appendingPathComponent($0 + "/0123456789abcdef_0"), entrada)
            }
            let ajenas = try ["Partitions/otra/Cache/Cache_Data", particion + "Local Storage", particion + "Cache/No_Vary_Search"].map {
                try escribir(perfil.appendingPathComponent($0 + "/0123456789abcdef_0"), entrada)
            }
            for u in debidas + ajenas { try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 3600)], ofItemAtPath: u.path) }
            Thread.sleep(forTimeInterval: 0.02)
            let id = "com.openai.codex", ocupa = Tamanos.recorriendo(raiz.path)
            var el = Elemento(nombre: "Caché de Codex", detalle: "", consecuencia: "", rutas: [raiz], tamanosRutas: [ocupa], tamano: ocupa, liberable: ocupa,
                              liberablesRutas: [ocupa], categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true,
                              enUso: .app(nombre: "ChatGPT", claves: [id]), cambioAnalizado: Date())
            el.comprobarUso(procesos())
            let previa = try XCTUnwrap(CacheTrasCierre.preparar([el], bundleID: id))
            XCTAssertEqual(CacheTrasCierre.alDia(el, procesos: procesos()).rutas, [raiz], "Si nada cambió, sale entera")
            try escribir(perfil.appendingPathComponent("Cache/Cache_Data/index-dir/the-real-index"))
            XCTAssertEqual(Set(CacheTrasCierre.alDia(el, procesos: procesos(), ahora: Date().addingTimeInterval(3600)).rutas.map(\.path)),
                           Set(debidas.map(\.path)))
            let final = try XCTUnwrap(previa.ajustar(el, procesos: procesos(), ahora: Date().addingTimeInterval(3600)))
            XCTAssertEqual(Set(final.rutas.map(\.path)), Set(debidas.map(\.path)))
            XCTAssertTrue(MaximoDirecto.admite(final))
            for u in ajenas {
                var otra = final
                otra.rutas.append(u)
                XCTAssertFalse(MaximoDirecto.admite(otra), u.path)
            }
            XCTAssertEqual(limpiar([final]).evidencias[el.id]?.estado, .eliminado)
            XCTAssertFalse(debidas.contains(where: existe))
            XCTAssertTrue(ajenas.allSatisfy(existe))
        }
    }

    func testLaCacheCompletaSustituyeALosPaquetesSueltos() throws {
        try simulado { _ in
            let cache = try cacheBun()
            let futuro = Date().addingTimeInterval(Escaner.esperaProyecto + 10)
            let sueltos = CacheBun.paquetes([cache.path + "/dos@1.2.3@@@1"], modulos: [], procesos: procesos(), ahora: futuro).map {
                var el = $0
                el.marcable = true
                return el
            }
            XCTAssertEqual(sueltos.count, 1)
            let completa = try filaBun()
            let lote = MaximoDirecto.lote(visibles: sueltos + [completa], indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(lote.usuario.map(\.id), [completa.id])
        }
    }

    // MARK: - Cachés de herramientas

    func testSoloValenLasRutasExactasDeLaCasa() {
        for r in ["Library/Caches/Homebrew", ".cache/pip", ".npm/_npx", "Library/Caches/com.apple.parsecd"] {
            XCTAssertTrue(AmpliacionDirecta.esCacheExacta(cache(r)), r)
        }
        for r in ["Library/Caches/Homebrew/downloads", "Library/Caches", ".npm", ".yarn/berry/cache", ".cache/uv", "Downloads/Homebrew",
                  "copia/Library/Caches/Homebrew", "Library/Caches/com.apple.parsecd/CustomFeedback"] {
            XCTAssertFalse(AmpliacionDirecta.esCacheExacta(cache(r)), r)
        }
        var revisar = cache("Library/Caches/Homebrew")
        revisar.riesgo = .revisar
        XCTAssertFalse(AmpliacionDirecta.esCacheExacta(revisar))
    }

    func testDeUnServicioEnMarchaSoloLosArchivosQuietosDeSuCache() {
        let siri = "Library/Caches/com.apple.parsecd", mapas = "Library/Containers/com.apple.geod/Data/tmp"
        for r in [siri + "/bag.plist", siri + "/CustomFeedback/uno/dato.bin", mapas + "/6F9619FF-8B86-D011-B42D-00C04FC964FF"] {
            var el = cache(r)
            XCTAssertFalse(AmpliacionDirecta.esCacheExacta(el), "Sin la espera por archivo no se admite · " + r)
            el.horasQuieto = 24
            XCTAssertTrue(AmpliacionDirecta.esCacheExacta(el), r)
        }
        for r in [siri, siri + "-otra/dato.bin", siri + "/../com.apple.Safari/dato.bin", mapas + "/notas.txt", "Documents/dato.bin"] {
            var el = cache(r)
            el.horasQuieto = 24
            XCTAssertFalse(AmpliacionDirecta.esCacheExacta(el), r)
        }
    }

    func testHomebrewSeVaciaYLasDescargasDelUsuarioNoSeTocan() throws {
        try simulado { _ in
            let brew = Rutas.enHome("Library/Caches/Homebrew")
            let paquete = try escribir(brew.appendingPathComponent("downloads/" + String(repeating: "a", count: 64) + "--lima--2.3.1.tar.gz"),
                                       Data(repeating: 3, count: 900_000))
            try escribir(brew.appendingPathComponent("api/formula_names.txt"))
            try fm.createSymbolicLink(at: brew.appendingPathComponent("lima--2.3.1"), withDestinationURL: paquete)
            let mia = try escribir(Rutas.enHome("Downloads/factura-\(UUID().uuidString).pdf"))
            defer { try? fm.removeItem(at: mia) }
            let el = cache("Library/Caches/Homebrew")
            XCTAssertTrue(AmpliacionDirecta.reparos(el).rechazadas.isEmpty)
            XCTAssertTrue(existe(paquete))
            let r = limpiar([el])
            XCTAssertEqual(r.evidencias[el.id]?.estado, .eliminado, "\(r.omitidos) \(r.parciales)")
            XCTAssertFalse(existe(brew))
            XCTAssertTrue(existe(mia))
        }
    }

    func testUnaAppDentroDeHomebrewSeConserva() throws {
        try simulado { _ in
            let brew = Rutas.enHome("Library/Caches/Homebrew")
            let app = try escribir(brew.appendingPathComponent("downloads/Editor.app/Contents/Info.plist"))
            let normal = try escribir(brew.appendingPathComponent("downloads/paquete.tar.gz"))
            let el = cache("Library/Caches/Homebrew")
            XCTAssertEqual(AmpliacionDirecta.reparos(el).rechazadas.map { Rutas.nombre($0.ruta) }, ["Editor.app"])
            let r = limpiar([el])
            XCTAssertTrue(existe(app))
            XCTAssertFalse(existe(normal))
            XCTAssertEqual(r.evidencias[el.id]?.estado, .parcial)
        }
    }

    /// Solo se conoce lo que ocupaba la carpeta entera: a medias anotaba cero o de más.
    func testUnaCacheRetiradaAMediasAnotaLoQueDeVerdadSalio() throws {
        try simulado { _ in
            let brew = Rutas.enHome("Library/Caches/Homebrew")
            let grande = try escribir(brew.appendingPathComponent("downloads/grande.tar.gz"), Data(repeating: 1, count: 2_000_000))
            let app = try escribir(brew.appendingPathComponent("downloads/Editor.app/Contents/MacOS/editor"), Data(repeating: 2, count: 500_000))
            var el = cache("Library/Caches/Homebrew")
            el.tamano = Tamanos.recorriendo(brew.path)
            el.tamanosRutas = [el.tamano]
            let r = limpiar([el]), e = try XCTUnwrap(r.evidencias[el.id])
            XCTAssertTrue(existe(app) && !existe(grande))
            XCTAssertEqual(e.estado, .parcial)
            XCTAssertGreaterThanOrEqual(e.bytes, 2_000_000)
            XCTAssertLessThan(e.bytes, 2_100_000)
            XCTAssertEqual(r.sinLimpiados([el]).first?.tamano, el.tamano - e.bytes, "La lista ya no ofrece lo que salió")
        }
    }

    /// Lo que comparte con copias de fuera sale sin liberar espacio. La lista lo anunciaba como si siguiera ahí.
    func testLaListaVuelveAMedirLaCarpetaQueSeVacioEnParte() throws {
        try simulado { raiz in
            let brew = Rutas.enHome("Library/Caches/Homebrew/downloads")
            let copia = try escribir(brew.appendingPathComponent("con-copia.tar.gz"), Data(repeating: 1, count: 2_000_000))
            XCTAssertEqual(clonefile(copia.path, raiz.path + "/fuera", 0), 0)
            try escribir(brew.appendingPathComponent("sola.tar.gz"), Data(repeating: 2, count: 1_000_000))
            try escribir(brew.appendingPathComponent("Editor.app/Contents/MacOS/editor"), Data(repeating: 3, count: 500_000))
            var el = cache("Library/Caches/Homebrew")
            let ocupa = Tamanos.recorriendo(el.rutas[0].path), compartido = Tamanos.recorriendo(copia.path)
            (el.tamano, el.tamanosRutas, el.retenido) = (ocupa, [ocupa], compartido)
            (el.liberable, el.liberablesRutas) = (ocupa - compartido, [ocupa - compartido])
            let r = limpiar([el]), queda = try XCTUnwrap(r.sinLimpiados([el]).first)
            XCTAssertEqual(r.evidencias[el.id]?.estado, .parcial)
            XCTAssertEqual(queda.tamano, Tamanos.recorriendo(el.rutas[0].path))
            XCTAssertLessThan(queda.tamano, 600_000)
            XCTAssertTrue(queda.bytesLiberables <= queda.tamano && queda.retenido <= queda.tamano - queda.bytesLiberables)

            // También si lo que salió no recuperó nada, porque tenía una copia fuera.
            try escribir(brew.appendingPathComponent("con-copia.tar.gz"), Data(repeating: 1, count: 2_000_000))
            try fm.removeItem(at: raiz.appendingPathComponent("fuera"))
            XCTAssertEqual(clonefile(copia.path, raiz.path + "/fuera", 0), 0)
            var otra = cache("Library/Caches/Homebrew")
            let total = Tamanos.recorriendo(otra.rutas[0].path)
            (otra.tamano, otra.tamanosRutas, otra.retenido) = (total, [total], compartido)
            (otra.liberable, otra.liberablesRutas) = (total - compartido, [total - compartido])
            let s = limpiar([otra]), resto = try XCTUnwrap(s.sinLimpiados([otra]).first)
            XCTAssertEqual(s.evidencias[otra.id]?.estado, .parcial)
            XCTAssertLessThan(s.evidencias[otra.id]?.bytes ?? .max, 100_000)
            XCTAssertEqual(resto.tamano, Tamanos.recorriendo(otra.rutas[0].path))

            // De una carpeta que se detuvo a medias no consta cuánto se recuperó. Se mira qué comparte lo que queda.
            let quieta = try escribir(brew.appendingPathComponent("queda-con-copia.tar.gz"), Data(repeating: 4, count: 2_000_000))
            XCTAssertEqual(clonefile(quieta.path, raiz.path + "/otra-copia", 0), 0)
            let ahora = Tamanos.recorriendo(otra.rutas[0].path), exacto = AmpliacionDirecta.medir(otra.rutas[0].path)
            XCTAssertEqual(exacto.ocupa - exacto.libera, compartido)
            let nada = EvidenciaMaximo(estado: .parcial, motivo: "", rutas: [], bytes: 0), segunda = Rutas.enHome("Library/Caches/pip")
            var detenida = limpiar([])
            for varias in [false, true] {
                var fila = cache("Library/Caches/Homebrew")
                if varias { fila.rutas.append(segunda); try escribir(segunda.appendingPathComponent("x")) }
                let suyos = fila.rutas.dropFirst().map { Tamanos.recorriendo($0.path) }
                (fila.tamanosRutas, fila.liberablesRutas) = ([ahora + 5_000_000] + suyos, [exacto.libera + 5_000_000] + suyos)
                (fila.tamano, fila.liberable) = (fila.tamanosRutas.reduce(0, +), fila.liberablesRutas.reduce(0, +))
                fila.retenido = compartido
                detenida.evidencias[fila.id] = nada
                let vista = try XCTUnwrap(detenida.sinLimpiados([fila]).first)
                XCTAssertEqual(vista.tamanosRutas, [ahora] + suyos)
                XCTAssertEqual(vista.liberablesRutas, [exacto.libera] + suyos)
                XCTAssertEqual(vista.retenido, vista.tamano - vista.bytesLiberables)
            }
        }
    }

    /// Lo que quedó de otra pasada y comparte con una copia que se conserva no promete ese espacio.
    func testUnRestoNoPrometeLoQueComparte() throws {
        try simulado { raiz in
            let resto = RetiradaPorPartes.carpeta.appendingPathComponent(UUID().uuidString)
            let grande = try escribir(resto.appendingPathComponent("lib/grande.js"), Data(repeating: 1, count: 2_000_000))
            try escribir(resto.appendingPathComponent("lib/propio.js"), Data(repeating: 2, count: 1_000_000))
            XCTAssertEqual(clonefile(grande.path, raiz.path + "/copia.js", 0), 0)
            let el = try XCTUnwrap(Escaner.adicionalesDirectos(inventario: [], indice: nil, procesos: procesos()).first(where: AmpliacionDirecta.esResto))
            XCTAssertEqual(el.rutas.map(\.path), [resto.path])
            XCTAssertEqual(el.tamano, Tamanos.recorriendo(resto.path))
            XCTAssertTrue((1_000_000...1_100_000).contains(el.bytesLiberables), "\(el.bytesLiberables)")
            XCTAssertEqual(el.retenido, el.tamano - el.bytesLiberables)
            XCTAssertTrue(MaximoDirecto.admite(el))
            let r = limpiar([el])
            XCTAssertEqual(r.evidencias[el.id]?.estado, .eliminado, "\(r.omitidos)")
            XCTAssertFalse(existe(resto))
            XCTAssertTrue(existe(raiz.appendingPathComponent("copia.js")))
        }
    }

    /// Nadie usa lo que quedó a medias: sale aunque casi todo lo comparta una copia o lo comprimiera macOS, y se dice cuál de las dos.
    func testUnRestoSaleAunqueLibereMuyPoco() throws {
        try simulado { raiz in
            let base = RetiradaPorPartes.carpeta, resto = base.appendingPathComponent(UUID().uuidString)
            func fila() throws -> (Elemento, RevisionDirecta.Fila) {
                let extras = Escaner.adicionalesDirectos(inventario: [], indice: nil, procesos: procesos())
                let el = try XCTUnwrap(extras.first(where: AmpliacionDirecta.esResto))
                let previa = PreparacionDirecta(visibles: MaximoDirecto.presentables(extras), inventario: extras, indice: nil, sesion: .init(),
                                                deficit: 1_000_000_000, web: [], perdidas: [])
                return (el, try XCTUnwrap(previa.original.filas.first { previa.activos.contains($0.id) }))
            }
            let grande = try escribir(resto.appendingPathComponent("lib/grande.js"), Data(repeating: 1, count: 3_000_000))
            try escribir(resto.appendingPathComponent("lib/propio.js"))
            XCTAssertEqual(clonefile(grande.path, raiz.path + "/copia.js", 0), 0)
            let (clonado, suya) = try fila()
            XCTAssertLessThan(clonado.bytesLiberables, 20_000)
            XCTAssertEqual(clonado.comprimidosSinConfirmar, 0)
            XCTAssertGreaterThan(suya.compartido, 2_900_000)
            XCTAssertEqual(suya.aviso?.hasPrefix("Comparte "), true, "Se explica por qué libera tan poco")
            XCTAssertEqual(limpiar([clonado]).evidencias[clonado.id]?.estado, .eliminado)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)

            var generador = SystemRandomNumberGenerator()
            let medio = Data((0..<4_000_000).map { _ in UInt8.random(in: 0...15, using: &generador) })
            try escribir(resto.appendingPathComponent("dist/comprimido.js"), medio)
            XCTAssertEqual(Compresor.comprimir(Compresion(raices: [resto.path + "/dist"], minDias: 0), cancelado: { false }).comprimidos, 1)
            let (opaco, otra) = try fila()
            XCTAssertGreaterThan(opaco.comprimidosSinConfirmar, 1_000_000)
            XCTAssertEqual(opaco.retenido, opaco.comprimidosSinConfirmar)
            XCTAssertEqual(otra.compartido, 0, "Lo comprimido no lo comparte nadie")
            XCTAssertEqual(limpiar([opaco]).evidencias[opaco.id]?.estado, .eliminado)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    /// Un ejecutable enlazado dos veces dentro del mismo paquete, como hace esbuild, se recupera entero. Una copia de fuera lo retiene.
    func testLoEnlazadoDentroDeUnaEntradaCuentaUnaVez() throws {
        try simulado { raiz in
            let npx = Rutas.enHome(".npm/_npx"), datos = Data(repeating: 5, count: 1_000_000)
            func paquete(_ n: String) throws -> URL { try escribir(npx.appendingPathComponent(n + "/node_modules/esbuild/bin/esbuild"), datos) }
            func comprobar(_ n: String, ocupa: ClosedRange<Int64>, libera: ClosedRange<Int64>) {
                let m = AmpliacionDirecta.medir(npx.path + "/" + n)
                XCTAssertTrue(ocupa.contains(m.ocupa) && libera.contains(m.libera), "\(n) \(m)")
            }
            let uno = try paquete("enlazado"), dos = try paquete("copiado"), tres = try paquete("fuera")
            XCTAssertEqual(link(uno.path, uno.deletingLastPathComponent().path + "/otro"), 0)
            XCTAssertEqual(clonefile(dos.path, dos.deletingLastPathComponent().path + "/otro", 0), 0)
            XCTAssertEqual(link(tres.path, raiz.path + "/enlace"), 0)
            comprobar("enlazado", ocupa: 1_000_000...1_050_000, libera: 1_000_000...1_050_000)
            comprobar("copiado", ocupa: 2_000_000...2_100_000, libera: 1_000_000...1_050_000)
            comprobar("fuera", ocupa: 500_000...550_000, libera: 0...50_000)
            // Dos entradas enlazadas entre sí no suman más de lo que ocupaba la carpeta.
            XCTAssertEqual(link(uno.path, npx.path + "/enlace"), 0)
            var el = cache(".npm/_npx")
            el.tamano = Tamanos.recorriendo(npx.path)
            el.tamanosRutas = [el.tamano]
            let r = try XCTUnwrap(AmpliacionDirecta.retirar(el, capturar: procesos, cancelado: { false }, progreso: { _ in }))
            XCTAssertNil(r.aviso)
            XCTAssertLessThanOrEqual(r.registro.compactMap { Int64($0.split(separator: "\t")[1]) }.reduce(0, +), el.tamano)
            XCTAssertTrue((2_000_000...2_200_000).contains(r.liberado), "\(r.liberado)")
        }
    }

    /// Lo que otro programa quitó antes de llegar no lo liberó esta limpieza. Lo que se conserva tampoco.
    func testSoloCuentaLoQueRetiroEstaLimpieza() throws {
        try simulado { _ in
            let brew = Rutas.enHome("Library/Caches/Homebrew")
            let ajena = try escribir(brew.appendingPathComponent("downloads/ajena.tar.gz"), Data(repeating: 1, count: 3_000_000))
            for n in ["a", "b"] { try escribir(brew.appendingPathComponent("downloads/\(n).tar.gz"), Data(repeating: 2, count: 1_000_000)) }
            var el = cache("Library/Caches/Homebrew")
            el.tamano = Tamanos.recorriendo(brew.path)
            el.tamanosRutas = [el.tamano]
            try fm.removeItem(at: ajena)
            let e = try XCTUnwrap(AmpliacionDirecta.retirar(el, capturar: procesos, cancelado: { false }, progreso: { _ in }))
            XCTAssertFalse(existe(brew))
            XCTAssertGreaterThanOrEqual(e.liberado, 2_000_000)
            XCTAssertLessThan(e.liberado, 2_100_000)
        }
    }

    /// En la caché de Yarn cada paquete tiene su carpeta. Uno llamado «history» parecía el historial de un navegador.
    func testUnPaqueteLlamadoHistoryNoDejaFueraLaCacheDeYarn() throws {
        try simulado { _ in
            let v6 = Rutas.enHome("Library/Caches/Yarn/v6")
            func paquete(_ n: String) throws -> URL {
                try escribir(v6.appendingPathComponent("npm-\(n)-1.0.0-0a1b-integrity/node_modules/\(n)/index.js"), Data(repeating: 1, count: 300_000))
            }
            let otros = try ["lodash", "react"].map(paquete), historial = try paquete("history")
            let el = cache("Library/Caches/Yarn")
            XCTAssertEqual(MaximoDirecto.presentables([el]).map(\.marcable), [true])
            let r = limpiar([el]), e = try XCTUnwrap(r.evidencias[el.id])
            XCTAssertEqual(e.estado, .parcial, "\(r.omitidos)")
            XCTAssertTrue(existe(historial) && !otros.contains(where: existe))
            try fm.removeItem(at: v6)
            _ = try paquete("lodash")
            // El Finder deja uno al abrir la carpeta. Estaba antes de empezar.
            try escribir(v6.deletingLastPathComponent().appendingPathComponent(".DS_Store"))
            let otra = cache("Library/Caches/Yarn")
            XCTAssertEqual(limpiar([otra]).evidencias[otra.id]?.estado, .eliminado)
            XCTAssertFalse(existe(v6.deletingLastPathComponent()))
        }
    }

    /// Dos archivos iguales, cada uno copia del otro: al borrar el primero, el segundo es el único.
    /// Dos archivos iguales en los que cada uno exige que siga el otro: el segundo ya no se puede borrar.
    private func intermediosQueSeAtascan(_ raiz: URL) throws -> (build: URL, el: Elemento) {
        try escribir(raiz.appendingPathComponent("Package.swift"))
        let build = raiz.appendingPathComponent(".build")
        for n in ["a", "b"] { try escribir(build.appendingPathComponent("debug/" + n), Data("igual".utf8)) }
        let huella = try XCTUnwrap(Huella.sha256(build.appendingPathComponent("debug/a")))
        var s = stat()
        XCTAssertEqual(lstat(build.path + "/debug", &s), 0)
        // La carpeta por su número: la ruta sigue valiendo cuando sale de su sitio.
        let fija = "/.vol/\(s.st_dev)/\(s.st_ino)/"
        var el = Elemento(nombre: "Intermedios de compilación de Web", detalle: "", consecuencia: "", rutas: [build],
                          tamanosRutas: [5_000_000], tamano: 5_000_000, categoria: .proyectos, riesgo: .seguro, seleccionado: true,
                          marcable: true, enUso: .proyecto(nombre: "Web", raiz: raiz.path), cambioAnalizado: Date())
        el.copiasExigidas = [("a", "b"), ("b", "a")].map {
            .init(ruta: fija + $0.1, de: build.path + "/debug/" + $0.0, tamano: 5, huella: huella)
        }
        XCTAssertTrue(AmpliacionDirecta.esIntermedios(el) && el.copiasExigidas.allSatisfy(\.sigueIgual))
        return (build, el)
    }

    func testLoQueQuedaAMediasNoSeAnunciaComoBorrado() throws {
        try simulado { raiz in
            let (build, el) = try intermediosQueSeAtascan(raiz)
            let r = limpiar([el]), e = try XCTUnwrap(r.evidencias[el.id])
            XCTAssertEqual(e.estado, .parcial, "\(r.omitidos) \(r.errores)")
            XCTAssertTrue(e.rutas.isEmpty && e.bytes == 0)
            XCTAssertTrue(e.motivo.contains("No se terminó de borrar .build.") && e.motivo.contains(Formato.rutaCorta(build.path)), e.motivo)
            XCTAssertEqual(["a", "b"].filter { existe(build.appendingPathComponent("debug/" + $0)) }.count, 1)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    func testElHistorialDiceDondeEstaLoQueQuedoAMedias() throws {
        try simulado { raiz in
            let (build, el) = try intermediosQueSeAtascan(raiz)
            let r = try XCTUnwrap(AmpliacionDirecta.retirar(el, capturar: procesos, cancelado: { false }, progreso: { _ in }))
            XCTAssertTrue(r.eliminadas.isEmpty)
            XCTAssertEqual(r.registro.count, 1, "\(r.registro)")
            let linea = r.registro.first ?? ""
            XCTAssertTrue(linea.hasPrefix("retirada parcial\t0\t\(build.path) ("), linea)
            XCTAssertTrue(linea.contains("Lo que queda está en \(build.path))"), linea)
        }
    }

    func testLaCacheDePythonSaleSoloSiTodoEstaCompilado() throws {
        try simulado { _ in
            let raiz = Rutas.enHome("Library/Caches/com.apple.python")
            let marco = raiz.appendingPathComponent("Library/Frameworks/Python3.framework/Versions/3.9")
            let compilado = try escribir(marco.appendingPathComponent("site.cpython-39.pyc"))
            try escribir(raiz.appendingPathComponent(".DS_Store"))
            let nota = try escribir(marco.appendingPathComponent("nota.txt"), Data("mía".utf8))
            let el = cache("Library/Caches/com.apple.python")
            var r = limpiar([el])
            XCTAssertEqual(r.evidencias[el.id]?.estado, .omitido)
            XCTAssertTrue(existe(compilado) && existe(nota))
            try fm.removeItem(at: nota)
            let otra = cache("Library/Caches/com.apple.python")
            r = limpiar([otra])
            XCTAssertEqual(r.evidencias[otra.id]?.estado, .eliminado, "\(r.omitidos) \(r.parciales)")
            XCTAssertFalse(existe(raiz))
        }
    }

    /// Las librerías se descargan otra vez. El programa Gradle es una herramienta y se queda.
    func testLasDescargasDeGradleSalenConGradleParadoYElProgramaSeConserva() throws {
        try simulado { _ in
            defer { try? fm.removeItem(at: Rutas.enHome(".gradle")) }
            let datos = Data(repeating: 4, count: 900_000)
            let libreria = try escribir(Rutas.enHome(".gradle/caches/modules-2/files-2.1/androidx.media3/media3-session/1.4.1/ab12/media3-session-1.4.1.aar"), datos)
            let icono = try escribir(Rutas.enHome(".gradle/caches/8.13/transforms/0a1b/transformed/core/res/drawable/icono.png"), datos)
            // El nombre de una librería puede parecer el de una app o el de una sesión.
            for n in ["com.android.application.gradle.plugin", "sessions"] {
                try escribir(Rutas.enHome(".gradle/caches/modules-2/files-2.1/grupo/\(n)/1.0/ab12/\(n)-1.0.pom"))
            }
            let programa = try escribir(Rutas.enHome(".gradle/wrapper/dists/gradle-8.13-bin/ab/gradle-8.13/bin/gradle"))
            let ajustes = try escribir(Rutas.enHome(".gradle/gradle.properties"))
            func fila(_ relativa: String, _ uso: EnUso?) -> Elemento {
                var el = cache(relativa)
                el.enUso = uso
                return el
            }
            let filas = [fila(".gradle/caches/modules-2", .gradle), fila(".gradle/caches/8.13/transforms", .gradleVersion("8.13"))]
            for el in filas {
                XCTAssertTrue(MaximoDirecto.admite(el), el.rutas[0].path)
                XCTAssertTrue(AmpliacionDirecta.reparos(el).rechazadas.isEmpty, "\(AmpliacionDirecta.reparos(el).rechazadas)")
            }
            for r in [".gradle", ".gradle/caches", ".gradle/caches/modules-2/files-2.1", ".gradle/wrapper/dists/gradle-8.13-bin",
                      ".gradle/caches/../wrapper", "copia/.gradle/caches/modules-2"] {
                XCTAssertFalse(MaximoDirecto.admite(fila(r, .gradle)), r)
            }
            XCTAssertFalse(MaximoDirecto.admite(fila(".gradle/caches/modules-2", nil)), "Sin saber si Gradle trabaja no se ofrece")

            var trabajando = procesos()
            trabajando.gradle = true
            trabajando.versionesGradle = ["8.13"]
            let ocupado = Limpiador.limpiar(filas, modo: .definitivo, maximo: true, soloLoteRevisado: true,
                                            progreso: { _, _ in }, cancelado: { false }, capturar: { trabajando })
            XCTAssertEqual(ocupado.elementosLimpiados, 0)
            XCTAssertTrue(existe(libreria) && existe(icono))

            let r = limpiar(filas)
            XCTAssertEqual(r.elementosLimpiados, 2, "\(r.omitidos) \(r.parciales)")
            XCTAssertFalse(existe(libreria) || existe(icono))
            XCTAssertTrue(existe(programa) && existe(ajustes))
        }
    }

    /// Gradle sigue abierto unas horas después de compilar. Se detiene solo si alguna de sus filas sigue marcada.
    func testGradleInactivoSeDetieneSoloSiSusCachesSiguenMarcadas() {
        func fila(_ relativa: String, _ uso: EnUso) -> Elemento {
            var el = cache(relativa)
            el.enUso = uso
            el.abiertoAhora = true
            el.usadoPor = "Gradle"
            el.motivos = [.aviso("macwindow.badge.plus", "Gradle trabajando", "")]
            return el
        }
        let librerias = fila(".gradle/caches/modules-2", .gradle), transformadas = fila(".gradle/caches/8.13/transforms", .gradleVersion("8.13"))
        let programa = fila(".gradle/wrapper/dists/gradle-8.13-bin", .gradleVersion("8.13"))
        let filas = [librerias, transformadas, programa]
        func bloqueo(compilando: Bool = false) -> BloqueoDeGradle {
            BloqueoDeGradle(versiones: ["8.13"], pids: [4_194_000], compilando: compilando, elementos: filas.map(\.id), bytes: 27_000_000)
        }
        func preparar(_ gradle: BloqueoDeGradle?) -> PreparacionDirecta {
            PreparacionDirecta(visibles: filas, inventario: filas, indice: nil, sesion: .init(), deficit: 1_000_000_000, gradle: gradle)
        }
        var p = preparar(bloqueo())
        XCTAssertEqual(Set(p.original.filas.map(\.id)), [librerias.id, transformadas.id], "El programa Gradle no se ofrece")
        XCTAssertTrue(p.original.filas.allSatisfy { $0.alCerrar && $0.aviso?.contains("Se detiene") == true })
        XCTAssertEqual(Set(p.opciones(informe: nil, objetivo: 1).bloqueoGradle?.elementos ?? []), [librerias.id, transformadas.id])
        // Con una sola marcada se detiene por ella. Sin ninguna, Gradle sigue abierto.
        p.actualizar(SeleccionDirecta(excluidos: [librerias.id]))
        XCTAssertEqual(p.opciones(informe: nil, objetivo: 1).bloqueoGradle?.elementos, [transformadas.id])
        p.actualizar(SeleccionDirecta(excluidos: [librerias.id, transformadas.id]))
        XCTAssertNil(p.opciones(informe: nil, objetivo: 1).bloqueoGradle)
        p.actualizar(SeleccionDirecta())
        XCTAssertEqual(p.opciones(informe: nil, objetivo: 1).bloqueoGradle?.elementos.count, 2)
        // Mientras compila no se ofrece ni se detiene.
        for sin in [preparar(bloqueo(compilando: true)), preparar(nil)] {
            XCTAssertTrue(sin.original.filas.isEmpty)
            XCTAssertNil(sin.opciones(informe: nil, objetivo: 1).bloqueoGradle)
        }
    }

    /// Uno que terminó por su cuenta no impide retirar las cachés. Uno nuevo, sí.
    func testSoloCuentanLosDaemonsQueSiguenAbiertos() {
        func identidad(_ s: UInt64) -> Procesos.IdentidadGradle { .init(clase: .gradle, segundos: s, microsegundos: 0) }
        let b = BloqueoDeGradle(versiones: [], pids: [10, 11], compilando: false, elementos: [], bytes: 1,
                                identidades: [10: identidad(1), 11: identidad(2)])
        func abiertos(_ lista: [pid_t: UInt64], fiable: Bool = true) -> Set<pid_t>? {
            var p = Procesos()
            p.fiable = fiable
            p.pidsGradleDaemon = Array(lista.keys)
            p.identidadesGradle = lista.mapValues(identidad)
            return b.siguenAbiertos(p)
        }
        XCTAssertEqual(abiertos([10: 1, 11: 2]), [10, 11])
        XCTAssertEqual(abiertos([11: 2]), [11])
        XCTAssertEqual(abiertos([:]), [])
        XCTAssertNil(abiertos([11: 2, 12: 3]))
        XCTAssertNil(abiertos([11: 9]))
        XCTAssertNil(abiertos([11: 2], fiable: false))
    }

    /// Una compilación que lanzó un editor no deja más rastro que su conexión con el daemon.
    func testUnDaemonConUnClienteConectadoEstaTrabajando() throws {
        var direccion = sockaddr_in()
        direccion.sin_family = sa_family_t(AF_INET)
        direccion.sin_addr.s_addr = inet_addr("127.0.0.1")
        var largo = socklen_t(MemoryLayout<sockaddr_in>.size)
        func conDireccion(_ f: (UnsafeMutablePointer<sockaddr>) -> Int32) -> Int32 {
            withUnsafeMutablePointer(to: &direccion) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, f) }
        }
        let servidor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(servidor) }
        guard conDireccion({ Darwin.bind(servidor, $0, largo) }) == 0, listen(servidor, 4) == 0,
              conDireccion({ getsockname(servidor, $0, &largo) }) == 0 else { throw XCTSkip("Sin red local") }
        XCTAssertFalse(Procesos.atiende(getpid(), entre: []))
        let cliente = Process(), entrada = Pipe()
        cliente.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        cliente.arguments = ["127.0.0.1", String(UInt16(bigEndian: direccion.sin_port))]
        cliente.standardInput = entrada
        try cliente.run()
        defer { cliente.terminate(); cliente.waitUntilExit() }
        var espera = pollfd(fd: servidor, events: Int16(POLLIN), revents: 0)
        guard poll(&espera, 1, 3000) == 1 else { throw XCTSkip("Sin red local") }
        let conexion = accept(servidor, nil, nil)
        XCTAssertGreaterThanOrEqual(conexion, 0)
        XCTAssertTrue(Procesos.atiende(getpid(), entre: [getpid()]))
        XCTAssertFalse(Procesos.atiende(getpid(), entre: [getpid(), cliente.processIdentifier]), "Los daemons hablan entre ellos")
        close(conexion)
        XCTAssertFalse(Procesos.atiende(getpid(), entre: []))
        XCTAssertTrue(Procesos.atiende(1, entre: []), "Sin poder mirar se da por ocupado")
    }

    // MARK: - Instaladores

    func testElNombreDelInstaladorPierdeSoloVersionArquitecturaYCopia() {
        XCTAssertEqual(AmpliacionDirecta.nombreBase("Brave-Browser-1.2-universal (1)"), "bravebrowser")
        XCTAssertEqual(AmpliacionDirecta.nombreBase("Claude"), "claude")
        XCTAssertEqual(AmpliacionDirecta.nombreBase("Antigravity_2.4.1_arm64"), "antigravity")
        XCTAssertNotEqual(AmpliacionDirecta.nombreBase("Claude Extras"), "claude")
        XCTAssertEqual(AmpliacionDirecta.nombreBase("1.2.3"), "123")
    }

    func testSoloSobraElInstaladorDeLaAppInstaladaDespues() throws {
        try simulado { raiz in
            let dmg = try escribir(Rutas.enHome("Downloads/Editor-\(UUID().uuidString).dmg"), Data(repeating: 5, count: 50_000))
            defer { try? fm.removeItem(at: dmg) }
            Thread.sleep(forTimeInterval: 0.02)
            let app = raiz.path + "/Editor.app"
            let info = try escribir(URL(fileURLWithPath: app + "/Contents/Info.plist"))
            func probar(_ u: URL, montadas: Set<String> = [], equipo: @escaping (String) -> String? = { _ in "EQUIPO" },
                        firma: FirmaDeCodigo.Estado = .valida) -> AmpliacionDirecta.Instalador? {
                AmpliacionDirecta.instalador(u, app: app, montadas: montadas, equipo: equipo, firma: { _ in firma })
            }
            let datos = try XCTUnwrap(probar(dmg))
            XCTAssertEqual(datos.equipo, "EQUIPO")
            XCTAssertNil(probar(dmg, montadas: [dmg.path]))
            XCTAssertNil(probar(dmg, equipo: { $0.hasSuffix(".dmg") ? "OTRO" : "EQUIPO" }))
            XCTAssertNil(probar(dmg, equipo: { _ in nil }))
            XCTAssertNil(probar(dmg, firma: .sinFirma))
            XCTAssertNil(probar(try escribir(Rutas.enHome("Downloads/carpeta/Editor.dmg"))))
            try fm.removeItem(at: Rutas.enHome("Downloads/carpeta"))

            var el = cache("Downloads/" + dmg.lastPathComponent, .instaladores)
            el.nivel = .maximo
            XCTAssertFalse(MaximoDirecto.admite(el), "Sin la comprobación no basta con el nombre")
            el.instalador = datos
            XCTAssertTrue(MaximoDirecto.admite(el))
            // La firma real no existe en esta prueba: antes de borrar se vuelve a exigir y se conserva.
            XCTAssertFalse(AmpliacionDirecta.permite(el, maximo: true, procesos: procesos(), montadas: { [] }))
            _ = limpiar([el])
            XCTAssertTrue(existe(dmg))

            // Una descarga posterior a la app es una versión que todavía no se instaló.
            try fm.removeItem(at: dmg)
            Thread.sleep(forTimeInterval: 0.02)
            try escribir(dmg, Data(repeating: 6, count: 50_000))
            XCTAssertNil(probar(dmg))
            // Tocar los atributos de Info.plist no la convierte en instalada.
            Thread.sleep(forTimeInterval: 0.02)
            XCTAssertEqual(chmod(info.path, 0o600), 0)
            XCTAssertNil(probar(dmg))
            // Sustituir la app sí.
            try fm.removeItem(atPath: app)
            try escribir(info)
            XCTAssertNotNil(probar(dmg))
        }
    }

    func testElInstaladorDudosoSoloPorSuNombreCedeAlComprobado() throws {
        try simulado { _ in
            let dmg = try escribir(Rutas.enHome("Downloads/Lienzo-universal.dmg"), Data(repeating: 5, count: 50_000))
            defer { try? fm.removeItem(at: dmg) }
            func fila(_ motivos: [Motivo], _ riesgo: Riesgo = .revisar) -> Elemento {
                Elemento(nombre: dmg.lastPathComponent, detalle: "", consecuencia: "", rutas: [dmg], tamano: 50_000,
                         categoria: .instaladores, riesgo: riesgo, motivos: motivos)
            }
            let duda = Motivo.info("questionmark.app.fill", "Coincidencia por revisar (Lienzo)", "")
            let dudosa = fila([duda])
            XCTAssertTrue(AmpliacionDirecta.soloDudaDelNombre(dudosa))
            // Lo que el análisis reserva por otro motivo no lo cambia ninguna firma.
            XCTAssertFalse(AmpliacionDirecta.soloDudaDelNombre(fila([.info("arrow.up.circle.fill", "Versión más nueva", "")])))
            XCTAssertFalse(AmpliacionDirecta.soloDudaDelNombre(fila([.aviso("checkmark.seal.fill", "Entrega o respaldo", ""), duda])))
            XCTAssertFalse(AmpliacionDirecta.soloDudaDelNombre(fila([.peligro("shippingbox.fill", "Parte de tu proyecto", ""), duda], .cuidado)))
            var desmarcada = dudosa, montada = dudosa
            desmarcada.desmarcadoAMano = true
            montada.imagenMontada = "/dev/disk9"
            XCTAssertFalse([desmarcada, montada].contains(where: AmpliacionDirecta.soloDudaDelNombre))

            var comprobada = cache("Downloads/" + dmg.lastPathComponent, .instaladores)
            comprobada.nivel = .maximo
            comprobada.instalador = .init(app: "/Applications/Lienzo.app", equipo: "EQUIPO", dispositivo: 1, inodo: 1, bytes: 50_000, cambio: Date())
            XCTAssertTrue(AmpliacionDirecta.esInstalador(comprobada))
            XCTAssertEqual(MaximoDirecto.presentables([dudosa, comprobada]).map(\.id), [comprobada.id])
            XCTAssertEqual(MaximoDirecto.presentables([dudosa]).map(\.id), [dudosa.id])
            XCTAssertEqual(MaximoDirecto.presentables([desmarcada, comprobada]).count, 2)
        }
    }

    // MARK: - Orden y vista previa

    func testBunSaleAntesQueLasDependencias() throws {
        try simulado { raiz in
            _ = try cacheBun()
            let dependencias = try proyecto(raiz), bun = try filaBun()
            XCTAssertLessThan(AmpliacionDirecta.orden(bun), AmpliacionDirecta.orden(dependencias))
            XCTAssertEqual(AmpliacionDirecta.orden(cache("com.apple.helpd")), 0)
        }
    }

    func testLasFilasNuevasVienenMarcadasEnSuGrupoYSeExplican() throws {
        try simulado { raiz in
            let el = try proyecto(raiz), helpd = cache("Library/Caches/com.apple.helpd", .cachesApps)
            var p = PreparacionDirecta(visibles: [el, helpd], inventario: [el, helpd], indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(p.activos, [el.id, helpd.id])
            let fila = try XCTUnwrap(p.original.filas.first { $0.id == el.id })
            XCTAssertTrue(fila.requiereDescarga)
            XCTAssertEqual(fila.aviso?.contains("Tu código no cambia"), true)
            XCTAssertEqual(p.original.filas.first { $0.id == helpd.id }?.requiereDescarga, false)
            var s = p.seleccion
            s.excluidos = [el.id]
            p.actualizar(s)
            let o = p.opciones(informe: nil, objetivo: 200_000_000_000)
            XCTAssertEqual(o.elementosUsuario.map(\.id), [helpd.id])
            _ = limpiar(o.elementosUsuario)
            XCTAssertTrue(el.rutas.allSatisfy(existe))
        }
    }
}
