import Foundation
import XCTest
@testable import LimpiadorMac

/// Las pruebas de balance, actividad y meta solo necesitan valores durante
/// su ejecución. Quitar un dominio persistente aún podía dejar un plist vacío.
final class PreferenciasDePrueba: UserDefaults {
    private var valores: [String: Any] = [:]
    override func set(_ value: Any?, forKey key: String) { valores[key] = value }
    override func set(_ value: Int, forKey key: String) { valores[key] = value }
    override func removeObject(forKey key: String) { valores[key] = nil }
    override func object(forKey key: String) -> Any? { valores[key] }
    override func data(forKey key: String) -> Data? { valores[key] as? Data }
    override func dictionary(forKey key: String) -> [String: Any]? { valores[key] as? [String: Any] }
    override func integer(forKey key: String) -> Int { (valores[key] as? NSNumber)?.intValue ?? 0 }
}

final class ActividadMaximoTests: XCTestCase {
    private func conPreferencias(_ prueba: (UserDefaults) -> Void) throws {
        prueba(PreferenciasDePrueba())
    }

    func testRegeneracionNecesitaMedicionesPrivadasComparablesDeBraveOCodex() throws {
        try conPreferencias { p in
            let actual = HuellaMaximo(bytes: [:], privados: ["Brave": 4_000_000, "Codex": 2_000_000, "Bun": 5_000_000])
            XCTAssertTrue(actual.regeneradas(en: p).isEmpty)
            HuellaMaximo(bytes: [:], privados: ["Brave": 3_000_000, "Codex": 3_000_000, "Bun": 0]).guardar(en: p)
            let cambios = actual.regeneradas(en: p)
            XCTAssertEqual(cambios.count, 1)
            XCTAssertTrue(cambios.first?.hasPrefix("Brave") == true)
            HuellaMaximo(bytes: [:], privados: ["Brave": -1, "Codex": 1_000_001]).guardar(en: p)
            XCTAssertTrue(actual.regeneradas(en: p).isEmpty)
        }
    }

    func testRegeneracionPorCarpetaOrdenaSinSumarPaquetesNiEstimaciones() {
        let p = PreferenciasDePrueba()
        let inicio = HuellaMaximo(bytes: [:], privados: ["Clang y Swift": 1, "Node.js": 1,
            "Índices locales de búsqueda": 1, "Bun": 0, "Cargo": 0, "Codex": 9_000_000])
        inicio.guardar(en: p)
        let ahora = HuellaMaximo(bytes: [:], privados: ["Clang y Swift": 15_000_000, "Node.js": 2_000_000,
            "Índices locales de búsqueda": 9_000_000, "Bun": 9_000_000, "Cargo": 40_000_000,
            "Codex": 0, "Brave": 2_000_000])
        let filas = ahora.regeneradas(en: p)
        XCTAssertEqual(filas.count, 3)
        XCTAssertTrue(filas.first?.contains("ModuleCache") == true)
        XCTAssertTrue(filas.contains(where: { $0.contains("~/Library/Metadata/CoreSpotlight") }))
        XCTAssertTrue(filas.last?.contains("T/node-compile-cache") == true)
    }

    func testMedicionDeMacOSRespetaCasillasYExcluyeEnlaces() throws {
        let fm = FileManager.default
        let temporal = URL(fileURLWithPath: Rutas.real(fm.temporaryDirectory), isDirectory: true)
        let casa = temporal.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: casa, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: casa) }
        let mapas = casa.appendingPathComponent("Library/Caches/GeoServices/Resources")
        let geo = casa.appendingPathComponent("Library/Containers/com.apple.geod/Data/tmp")
        for carpeta in [mapas, geo] {
            try fm.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try Data(repeating: 45, count: 65_536).write(to: carpeta.appendingPathComponent("muestra"))
        }
        let enlace = casa.appendingPathComponent("Library/Caches/com.apple.VisualIntelligenceCore")
        try fm.createSymbolicLink(at: enlace, withDestinationURL: mapas)
        var seleccion = SeleccionDirecta(sistema: false, contenedores: false)
        XCTAssertNil(HuellaMaximo.gestionadas(seleccion, casa: casa))
        seleccion.sistema = true
        let sistema = try XCTUnwrap(HuellaMaximo.gestionadas(seleccion, casa: casa))
        XCTAssertTrue(sistema.contains("Recursos de mapas"))
        XCTAssertFalse(sistema.contains("Inteligencia visual"))
        XCTAssertFalse(sistema.contains("Temporales de ubicación"))
        seleccion.sistema = false
        seleccion.contenedores = true
        let contenedores = try XCTUnwrap(HuellaMaximo.gestionadas(seleccion, casa: casa))
        XCTAssertTrue(contenedores.contains("Temporales de ubicación"))
        XCTAssertFalse(contenedores.contains("Recursos de mapas"))
        XCTAssertEqual(try Data(contentsOf: mapas.appendingPathComponent("muestra")), Data(repeating: 45, count: 65_536))
    }

    func testMetaInicialYPreferenciaExplicita() throws {
        try conPreferencias { p in
            XCTAssertEqual(LoteMaximo.metaGB(p), 200)
            p.set(200, forKey: LoteMaximo.claveMeta)
            XCTAssertEqual(LoteMaximo.metaGB(p), 200)
            p.set(190, forKey: LoteMaximo.claveMeta)
            XCTAssertEqual(LoteMaximo.metaGB(p), 190)
            p.set(160, forKey: LoteMaximo.claveMeta)
            XCTAssertEqual(LoteMaximo.metaGB(p), 160)
            p.set(180, forKey: LoteMaximo.claveMeta)
            XCTAssertEqual(LoteMaximo.metaGB(p), 180)
            p.set(-1, forKey: LoteMaximo.claveMeta)
            XCTAssertEqual(LoteMaximo.metaGB(p), 200)
        }
    }

    func testCrecimientoDistingueTamanoAsignadoDeBloquesPrivados() throws {
        try conPreferencias { p in
            let anterior = HuellaMaximo(bytes: ["Bun": 0], privados: ["Bun": 0])
            anterior.guardar(en: p)
            let inicial = HuellaMaximo(bytes: ["Bun": 3_780_000_000], privados: ["Bun": 435_000_000])
            let final = HuellaMaximo(bytes: ["Bun": 3_680_000_000], privados: ["Bun": 335_000_000])
            let notas = final.cambiosDirectos(desde: inicial, en: p)
            XCTAssertEqual(notas.count, 3)
            XCTAssertTrue(notas[1].contains("~/.bun/install/cache"))
            XCTAssertTrue(notas[1].contains("node_modules"))
            XCTAssertTrue(notas.first?.contains(Formato.bytes(435_000_000)) == true)
            XCTAssertTrue(notas.last?.contains(Formato.bytes(3_780_000_000)) == true)
            XCTAssertTrue(notas.last?.contains("compartidos") == true)
        }
    }

    private func capturaDeAgente() -> Procesos {
        var p = Procesos()
        p.apps = [.init(nombre: "ChatGPT", bundleID: "com.openai.codex", pid: 700_101),
                  .init(nombre: "Editor", bundleID: "com.e.editor", pid: 700_102)]
        p.lineas = ["/usr/local/bin/codex -c clave=true app-server", "/bin/codex exec-server",
                    "/opt/app/contents/resources/cua_node/bin/node /app/server.mjs",
                    "/ruta/codex/artifact-sessions/bin/node /ruta/host-daemon.mjs"]
        p.pidsDeLineas = [501, 502, 503, 505]
        p.padres = [501: 700_101, 502: 700_101, 503: 501, 505: 700_101, 700_101: 1, 700_102: 1]
        return p
    }

    func testEjecutablePropioEnUnServidorYEditorConProyecto() {
        var p = capturaDeAgente()
        var info: [String: Procesos.InfoApp] = [:]
        p.programas = [.init(pid: 506, ruta: "/tmp/proyecto/mi-binario", apps: &info)]
        p.padres[506] = 501
        p.proyectosEnEditores = ["/tmp/proyecto": "Editor"]
        XCTAssertEqual(ProteccionAgentes(p, raicesAndroid: []).nombres, ["ChatGPT", "Editor"])
    }

    func testSoloSeProtegeLaAppQueEjecutaUnaTarea() {
        var p = capturaDeAgente()
        var cache = Elemento(nombre: "Caché", detalle: "", consecuencia: "",
                             rutas: [URL(fileURLWithPath: "/inexistente/agente")],
                             tamano: 125_000_000, categoria: .cachesApps, riesgo: .seguro)
        cache.marcable = true
        cache.enUso = .app(nombre: "ChatGPT", claves: ["com.openai.codex"])
        XCTAssertEqual(CierreDeApps.bloqueosAhora([cache], p).map(\.nombre), ["ChatGPT"])
        p.lineas.append("/bin/zsh -lc build")
        p.pidsDeLineas.append(504)
        p.padres[504] = 502
        let proteccion = ProteccionAgentes(p, raicesAndroid: [])
        XCTAssertTrue(proteccion.impideCerrar("COM.OpenAI.Codex"))
        XCTAssertFalse(proteccion.impideCerrar("com.e.editor"))
        XCTAssertEqual(proteccion.nombres, ["ChatGPT"])
        XCTAssertTrue(CierreDeApps.bloqueosAhora([cache], p).isEmpty)
    }

    func testNoCerrarUnaInstanciaNuevaNiConCapturaIncierta() {
        var p = capturaDeAgente()
        let id = "com.openai.codex"
        let proteccion = ProteccionAgentes(p, raicesAndroid: [])
        XCTAssertTrue(proteccion.permiteCerrar(id, captura: p, actuales: [700_101]))
        XCTAssertFalse(proteccion.permiteCerrar(id, captura: p, actuales: [700_103]))
        XCTAssertFalse(proteccion.permiteCerrar(id, captura: p, actuales: [700_101, 700_103]))
        p.fiable = false
        XCTAssertTrue(ProteccionAgentes(p, raicesAndroid: []).impideCerrar(id))
        XCTAssertFalse(proteccion.permiteCerrar(id, captura: p, actuales: [700_101]))
    }

    func testCrecimientoExcluyeDisminucionesYGruposSinReferencia() throws {
        try conPreferencias { p in
            let antes = HuellaMaximo(bytes: ["Brave": 70_000_000, "Gradle": 200_000_000, "npm": 0])
            let despues = HuellaMaximo(bytes: ["Brave": 60_000_000, "Gradle": 600_000_000, "npm": 49_000_000, "Bun": 900_000_000])
            XCTAssertTrue(despues.crecimiento(en: p).isEmpty)
            antes.guardar(en: p)
            XCTAssertEqual(despues.crecimiento(en: p), ["Gradle +\(Formato.bytes(400_000_000))"])
            XCTAssertNil(LoteMaximo.cambioDesdeAnterior(actual: 100, preferencias: p))
        }
    }

    func testNoCerrarAlPadreDeUnEmuladorNiSuGradle() {
        var p = Procesos()
        p.apps = [.init(nombre: "Editor", bundleID: "com.e.editor", pid: 44),
                  .init(nombre: "Navegador", bundleID: "com.e.browser", pid: 22)]
        p.lineas = ["/usr/bin/java -p /tmp/android-speed.abcdef/gradle", "/tmp/android-speed.abcdefg/project"]
        p.pidsDeLineas = [55, 22]
        p.padres = [55: 51, 51: 44, 44: 44, 22: 1]
        let protegidas = TrabajoAndroid(p, raices: ["/private/tmp/android-speed.ABCDEF"])
        XCTAssertEqual(protegidas.apps, ["com.e.editor"])
        XCTAssertEqual(protegidas.pids, [44, 51, 55])
        XCTAssertTrue(TrabajoAndroid(p, raices: []).apps.isEmpty)
    }

    func testGradleExigeClasePrincipalJavaExacta() {
        let java = "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java"
        let daemon = Procesos.JVMGradle.gradle.rawValue
        let kotlin = Procesos.JVMGradle.kotlin.rawValue
        let args = [java, "--add-opens", "java.base/java.lang=ALL-UNNAMED", "-cp", "/ruta con espacios/gradle.jar"]
        XCTAssertEqual(Procesos.claseGradle(ejecutable: java, argumentos: args + [daemon, "8.13"]), .gradle)
        XCTAssertEqual(Procesos.claseGradle(ejecutable: java, argumentos: args + [kotlin]), .kotlin)
        XCTAssertNil(Procesos.claseGradle(ejecutable: "/bin/zsh", argumentos: args + [daemon]))
        XCTAssertNil(Procesos.claseGradle(ejecutable: java, argumentos: ["java", "MiPrograma", daemon]))
        XCTAssertNil(Procesos.claseGradle(ejecutable: java, argumentos: ["java", "-jar", daemon]))
        XCTAssertNil(Procesos.claseGradle(ejecutable: java, argumentos: ["java", "-cp", daemon]))
        XCTAssertNil(Procesos.claseGradle(ejecutable: java, argumentos: ["java", "-Dmencion=" + daemon]))
        XCTAssertNil(Procesos.claseGradle(ejecutable: java, argumentos: ["java", daemon + "Auxiliar"]))
        XCTAssertFalse(Procesos.JVMGradle.wrapper.daemon)
        XCTAssertFalse(Procesos.JVMGradle.cliente.daemon)
        XCTAssertFalse(Procesos.JVMGradle.worker.daemon)
    }

    func testArgumentosDeJavaConEspaciosNoIncluyenElEntorno() {
        let argumentos = ["java", "-cp", "/ruta con espacios/a.jar", "MiPrograma"]
        var cantidad = Int32(argumentos.count)
        var datos = withUnsafeBytes(of: &cantidad) { Array($0) }
        datos += Array("/usr/bin/java\0\0\0".utf8)
        for arg in argumentos { datos += Array(arg.utf8) + [0] }
        XCTAssertNil(Procesos.argumentosDeArranque(Array(datos.dropLast())))
        datos += Array(Procesos.JVMGradle.gradle.rawValue.utf8) + [0]
        XCTAssertEqual(Procesos.argumentosDeArranque(datos), argumentos)
        XCTAssertNil(Procesos.argumentosDeArranque([]))
    }

    func testUnPidRecicladoOClienteActivoNoSePuedeDetener() {
        var p = Procesos()
        let pid: Int32 = 700_999
        let inicial = Procesos.IdentidadGradle(clase: .gradle, segundos: 1_000, microsegundos: 52)
        p.pidsGradleDaemon = [pid]
        p.identidadesGradle[pid] = inicial
        XCTAssertTrue(CierreDeGradle.sigueSiendoDaemon(pid, captura: p, actual: inicial))
        XCTAssertFalse(CierreDeGradle.sigueSiendoDaemon(pid, captura: p, actual: nil))
        XCTAssertFalse(CierreDeGradle.sigueSiendoDaemon(pid, captura: p,
            actual: .init(clase: .gradle, segundos: 1_000, microsegundos: 53)))
        XCTAssertFalse(CierreDeGradle.sigueSiendoDaemon(pid, captura: p,
            actual: .init(clase: .wrapper, segundos: 1_000, microsegundos: 52)))
        p.gradleCompilando = true
        XCTAssertFalse(CierreDeGradle.sigueSiendoDaemon(pid, captura: p, actual: inicial))
        p.gradleCompilando = false
        p.fiable = false
        XCTAssertFalse(CierreDeGradle.sigueSiendoDaemon(pid, captura: p, actual: inicial))
    }

    func testSpotlightSoloSugiereU4ConUnGBAdicionalMedido() {
        func datos(_ u4: Int64, u3: Int64 = 580_000_000) -> DatosDelSistema.DesglosePurgable {
            .init(urgencia3Total: 1_000_000_000, urgencia4Total: 2_000_000_000, spotlightUrgencia3: u3,
                  spotlightUrgencia4: u4, fspurgeable: 0, mobileAssetUrgencia4: 0)
        }
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(nil), .conservadorU3)
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(datos(1_960_000_000, u3: -1)), .conservadorU3)
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(datos(0)), .conservadorU3)
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(datos(1_579_999_999)), .conservadorU3)
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(datos(1_580_000_000)), .completoU4)
        XCTAssertEqual(ModoSpotlightMaximo.sugerido(datos(1_960_000_000)), .completoU4)
    }
}
