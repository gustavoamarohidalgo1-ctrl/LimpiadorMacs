import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class CierreConjuntoMaximoTests: XCTestCase {
    private let uno: pid_t = 901_200
    private let dos: pid_t = 901_201
    private let a = "local.uno"
    private let b = "local.dos"

    private func captura() -> Procesos {
        var p = Procesos()
        p.apps = [
            .init(nombre: "Uno", bundleID: a, pid: uno, url: URL(fileURLWithPath: "/Applications/Uno.app")),
            .init(nombre: "Dos", bundleID: b, pid: dos, url: URL(fileURLWithPath: "/Applications/Dos.app"))
        ]
        return p
    }

    private func identidad(_ pid: pid_t) -> PermisoCierreSesion.Identidad? {
        guard let u = captura().apps.first(where: { $0.pid == pid })?.url else { return nil }
        return .init(propietario: getuid(), segundos: 10, microsegundos: 0,
                     ejecutable: u.path + "/Contents/MacOS/Ficticia")
    }

    private func permisos(_ p: Procesos, _ elementos: [Elemento] = []) -> [PermisoCierreSesion] {
        PermisoCierreSesion.aplicaciones(elementos, p, raicesAndroid: [], identidad: identidad)
    }

    private func elemento(_ ids: [String]) -> Elemento {
        var el = Elemento(nombre: "Caché", detalle: "", consecuencia: "",
                          rutas: [URL(fileURLWithPath: "/inexistente/solo-prueba")],
                          tamanosRutas: [2_000_000], tamano: 2_000_000, categoria: .cachesApps,
                          riesgo: .seguro, marcable: true,
                          enUso: .app(nombre: "Ejemplo", claves: ids), abiertoAhora: true)
        el.nivel = .maximo
        return el
    }

    private func lote(_ p: Procesos, _ elementos: [Elemento] = [], saltar: Set<String> = [],
                      auto: Bool = true, deficit: Int64? = nil) -> LoteMaximo {
        LoteMaximo(plan: .calcular(elementos), visibles: elementos, indice: nil, bloqueos: [],
                   bloqueoGradle: nil, saltadas: saltar, propuesta: .init(activas: permisos(p, elementos), global: true),
                   cerrarApps: auto, deficit: deficit)
    }

    func testCerrarSoloAppsConAccionesOmiteLasQueNoLiberanNada() {
        let p = captura()
        let cache = elemento([a])
        let seleccion = LoteMaximo(plan: .calcular([cache]), visibles: [cache], indice: nil,
            bloqueos: [], bloqueoGradle: nil, propuesta: .init(activas: permisos(p, [cache]), global: true),
            soloAppsConAcciones: true)
        XCTAssertEqual(seleccion.apps.map(\.id), [a])
        XCTAssertEqual(seleccion.sesion.activas.map(\.bloqueo.id), [a])
        XCTAssertEqual(seleccion.bytesApps, cache.tamano)
    }

    func testIncluyeAppsSinCacheYExcluyeServiciosActualizadoresYLimpiador() {
        var p = captura()
        for (i, id) in ["com.apple.finder", "com.apple.dock", "com.gustavo.limpiadormac",
                        "com.apple.systempreferences", "com.apple.notificationcenterui"].enumerated() {
            p.apps.append(.init(nombre: "Sistema", bundleID: id, pid: dos + pid_t(i + 1),
                                url: URL(fileURLWithPath: "/Applications/App.app")))
        }
        p.apps.append(.init(nombre: "Servicio", bundleID: "local.servicio", normal: false, pid: dos + 20,
                            url: URL(fileURLWithPath: "/Applications/Servicio.app")))
        p.apps.append(.init(nombre: "Otro", bundleID: "local.otro", pid: dos + 21,
                            url: URL(fileURLWithPath: "/System/Library/CoreServices/Otro.app")))
        XCTAssertEqual(Set(lote(p).apps.map(\.id)), [a, b])
        XCTAssertTrue(lote(p, auto: false).sesion.vacios)
        XCTAssertTrue(lote(p, deficit: 0).sesion.vacios)
        XCTAssertEqual(lote(p, saltar: [a]).sesion.activas.map(\.bloqueo.id), [b])
        p.fiable = false
        XCTAssertTrue(permisos(p).isEmpty)
    }

    func testUnaCacheCompartidaCuentaSoloUnaVezYOmitirUnaAppLaExcluye() {
        let p = captura(), el = elemento([a, b])
        let ambos = lote(p, [el])
        XCTAssertEqual(ambos.apps.count, 2)
        XCTAssertEqual(ambos.apps.flatMap(\.elementos), [el.id, el.id])
        XCTAssertEqual(ambos.bytesApps, el.tamano)
        XCTAssertEqual(ambos.bytesInmediatos, el.tamano)
        XCTAssertEqual(lote(p, [el], saltar: [a]).bytesInmediatos, 0)
        XCTAssertEqual(lote(p, [el], auto: false).bytesInmediatos, 0)
    }

    func testSeFuerzanAmbosCierresAunqueFalleUnoYSeConservaLoBloqueado() {
        let p = captura(), el = elemento([a])
        let l = lote(p, [el])
        let c = CierreConjuntoMaximo(apps: l.apps, sesion: l.sesion, elementos: [el], niveles: [.maximo])
        var llamadas = [String]()
        let solicitudes = c.forzar(p, cancelado: { false }, identidad: identidad) { permiso in
            llamadas.append(permiso.bloqueo.id)
            return permiso.bloqueo.id == self.a ? [] : [self.dos]
        }
        XCTAssertEqual(Set(llamadas), [a, b])
        let resultado = c.resultado(solicitudes, salieron: [dos])
        XCTAssertEqual(resultado.pendientes.map(\.id), [a])
        XCTAssertEqual(resultado.cerradas.map(\.id), [b])
        XCTAssertEqual(resultado.excluidos, [el.id])
        XCTAssertTrue(c.recuperar(resultado, caches: [:], cancelado: { false }, capturar: { Procesos() }).isEmpty)
        XCTAssertEqual(resultado.registro.count, 2)
    }

    func testPlazoCompartidoYUnaAppQueNoSaleNoImpideLimpiarLaOtra() {
        let p = captura(), el = elemento([b])
        let l = lote(p, [el])
        let c = CierreConjuntoMaximo(apps: l.apps, sesion: l.sesion, elementos: [el], niveles: [.maximo])
        let peticiones = c.forzar(p, cancelado: { false }, identidad: identidad) { $0.pids }
        var tiempo: TimeInterval = 0
        let salidas = CierreConjuntoMaximo.esperar(peticiones.pendientes, segundos: 3,
            salio: { $0 == self.dos && tiempo >= 1 }, ahora: { tiempo }, pausa: { tiempo += 1 })
        XCTAssertEqual(tiempo, 3)
        XCTAssertEqual(salidas, [dos])
        let balance = c.resultado(peticiones, salieron: salidas)
        XCTAssertEqual(balance.pendientes.map(\.id), [a])
        XCTAssertEqual(c.recuperar(balance, caches: [:], cancelado: { false }, capturar: { Procesos() }).map(\.id), [el.id])
        XCTAssertTrue(c.recuperar(balance, caches: [:], cancelado: { true }).isEmpty)
    }

    func testNoSeCierraUnaInstanciaNuevaNiSeReabreUnaAusente() {
        var p = captura()
        let l = lote(p)
        let c = CierreConjuntoMaximo(apps: l.apps, sesion: l.sesion, elementos: [], niveles: [.normal])
        p.apps[0].pid += 9
        p.apps.removeLast()
        let solicitudes = c.forzar(p, cancelado: { false }, identidad: identidad) { _ in XCTFail("Instancia distinta"); return [] }
        let resultado = c.resultado(solicitudes, salieron: [])
        XCTAssertTrue(resultado.cerradas.isEmpty)
        XCTAssertEqual(resultado.pendientes.map(\.id), [a])
        XCTAssertEqual(solicitudes.ausentes, [b])
        let sinPedir = c.forzar(captura(), cancelado: { true }, identidad: identidad) { _ in XCTFail("Se canceló"); return [] }
        XCTAssertTrue(sinPedir.pendientes.isEmpty)
    }

    func testAppDeMenuSoloCuandoRetieneUnaSeleccion() {
        var p = captura()
        p.apps[0].normal = false
        p.apps[0].accesoria = true
        XCTAssertEqual(lote(p).apps.map(\.id), [b])
        XCTAssertEqual(Set(lote(p, [elemento([a])]).apps.map(\.id)), [a, b])
        p.apps[0].url = URL(fileURLWithPath: "/Applications/Uno.app/Contents/Helpers/Menu.app")
        XCTAssertEqual(lote(p, [elemento([a])]).apps.map(\.id), [b])
    }

    func testGradleRechazaOtroArranqueConElMismoPID() {
        var p = Procesos()
        p.pidsGradleDaemon = [uno]
        p.identidadesGradle = [uno: .init(clase: .gradle, segundos: 14, microsegundos: 1)]
        let plan = BloqueoDeGradle(versiones: [], pids: [uno], compilando: false,
                                   elementos: [UUID()], bytes: 2048, identidades: p.identidadesGradle)
        XCTAssertTrue(plan.mismasInstancias(p))
        p.identidadesGradle[uno] = .init(clase: .gradle, segundos: 14, microsegundos: 2)
        XCTAssertFalse(plan.mismasInstancias(p))
    }

    func testElClonDeFirmaNecesitaElMismoEjecutableInstalado() throws {
        guard let x = Rutas.clonesDeFirma, Rutas.casaDePrueba, x.hasPrefix(Rutas.home.path + "/")
        else { throw XCTSkip("Requiere la carpeta X de pruebas") }
        let id = "local.prueba." + UUID().uuidString.lowercased()
        let fm = FileManager.default
        let raiz = URL(fileURLWithPath: x).appendingPathComponent(id + ".code_sign_clone")
        let app = Rutas.enHome(id + ".app")
        let exe = app.appendingPathComponent("Contents/MacOS/Navegador")
        let copia = raiz.appendingPathComponent("code_sign_clone.A1b2C3/\(id).app.bundle/Contents/MacOS/Navegador")
        try fm.createDirectory(at: raiz, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: raiz) }
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: app) }
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: copia.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info = ["CFBundleExecutable": "Navegador", "CFBundleIdentifier": id]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data([0, 1, 2]).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        try fm.linkItem(at: exe, to: copia)
        XCTAssertTrue(PermisoCierreSesion.mismoEjecutableEnClon(copia.path, app: app, id: id))
        XCTAssertFalse(PermisoCierreSesion.mismoEjecutableEnClon(copia.path, app: app, id: "otro"))
        try fm.removeItem(at: copia)
        try fm.copyItem(at: exe, to: copia)
        XCTAssertFalse(PermisoCierreSesion.mismoEjecutableEnClon(copia.path, app: app, id: id))
    }
}
