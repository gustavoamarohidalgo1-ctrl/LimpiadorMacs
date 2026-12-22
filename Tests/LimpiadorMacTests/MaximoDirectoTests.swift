import Foundation
import XCTest
@testable import LimpiadorMac

final class MaximoDirectoTests: XCTestCase {
    private func cache(_ relativa: String = "Library/Caches/com.apple.helpd") -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: [Rutas.enHome(relativa)],
                 tamanosRutas: [10_000_000], tamano: 10_000_000, categoria: .cachesApps,
                 riesgo: .seguro, seleccionado: true, marcable: true)
    }

    private func directo(_ lista: [Elemento], deficit: Int64 = 1_000_000_000) -> LoteMaximo {
        MaximoDirecto.lote(visibles: lista, indice: nil, sesion: .init(), deficit: deficit)
    }

    @MainActor
    func testElBotonConservaElAnalisisYLasExclusionesSinAbrirOtraHoja() throws {
        // Sin montar la vista, crear la solicitud no ejecuta cierres ni limpieza.
        let a = Almacen()
        var excluida = cache()
        excluida.seleccionado = false
        excluida.desmarcadoAMano = true
        a.elementos = [excluida]
        a.analizado = true

        a.iniciarMaximoDirecto()
        let inicial = try XCTUnwrap(a.solicitudMaximo)
        XCTAssertEqual(inicial.objetivo, 200_000_000_000)
        XCTAssertTrue(a.analizado)
        XCTAssertFalse(a.analizando)
        XCTAssertEqual(a.elementos.map(\.id), [excluida.id])
        XCTAssertTrue(a.elementos.first?.desmarcadoAMano == true)
        XCTAssertFalse(a.puedeIniciarMaximo)
        a.iniciarMaximoDirecto()
        a.configurarMaximo()
        XCTAssertEqual(a.solicitudMaximo?.id, inicial.id)
        XCTAssertFalse(a.mostrarMaximo)
        XCTAssertFalse(a.mostrarConfirmacion)
        XCTAssertFalse(OrquestadorMaximo.compartido.enMarcha)
    }

    @MainActor
    func testOpcionesYLimpiarManualNoInicianElCierreDeApps() {
        let a = Almacen()
        a.analizado = true
        a.mostrarConfirmacion = true
        a.iniciarMaximoDirecto()
        XCTAssertNil(a.solicitudMaximo)
        a.mostrarConfirmacion = false
        a.configurarMaximo()
        XCTAssertTrue(a.mostrarMaximo)
        XCTAssertFalse(a.analizando)
        a.iniciarMaximoDirecto()
        XCTAssertNil(a.solicitudMaximo)
        a.mostrarMaximo = false
        XCTAssertTrue(a.puedeIniciarMaximo)
        XCTAssertFalse(OrquestadorMaximo.compartido.enMarcha)
    }

    func testNoHeredaSeleccionesIrreversiblesNiOpcionales() {
        let valida = cache()
        var opciones = Array(repeating: 0, count: 8).map { _ in cache() }
        opciones[0].riesgo = .cuidado
        opciones[1].marcable = false
        opciones[2].desmarcadoAMano = true
        opciones[3].abiertoAhora = true
        opciones[4].accion = .vaciarPapelera
        opciones[5].accion = .comando(programa: "/usr/local/bin/docker", argumentos: ["image", "prune"], entorno: [:], limite: 5)
        opciones[6].requiereReposoMaximo = true
        opciones[7].categoria = .apps
        XCTAssertTrue(directo(opciones).usuario.isEmpty)
        XCTAssertEqual(directo([valida]).usuario.map(\.id), [valida.id])
        XCTAssertTrue(directo([valida], deficit: 0).inmediatos.isEmpty)
        XCTAssertTrue(PlanMaximo.calcular([opciones[4], opciones[5]]).aLimpiar().isEmpty)
    }

    func testDelimitaCachesSinTocarDatosDelSitioNiArchivosPersonales() {
        let base = "Library/Application Support/BraveSoftware/Brave-Browser/Default/"
        XCTAssertTrue(MaximoDirecto.admite(cache(base + "Cache")))
        for ruta in [base + "Service Worker/CacheStorage", base + "IndexedDB", base + "Local Storage",
                     base + "Service Worker/Cache", "Documents/Cache", ".codex/sessions", "Library/Caches",
                     "Downloads/datos/Cache", ".local/share/opencode/shell", ".cache/codex-runtimes/codex-primary-runtime"] {
            XCTAssertFalse(MaximoDirecto.admite(cache(ruta)), ruta)
        }
    }

    func testInspeccionDeAdministradorSinPoliticasPersistentes() {
        let o = MaximoDirecto.opciones(lote: directo([cache()]), informe: nil, objetivo: 200_000_000_000)
        XCTAssertEqual(o.elementosUsuario.count, 1)
        XCTAssertTrue(o.appsACerrar.isEmpty && o.cierresDeSesion.vacios && o.accionesRoot.isEmpty)
        XCTAssertFalse(o.activarEscudoBrave || o.optimizarAppsRoot || o.desactivarSleepimage)
        XCTAssertTrue(o.mantenimientoDirecto && o.requiereAdministrador)
        XCTAssertFalse(o.optimizarCLT)
        XCTAssertTrue(o.appsAprobadas.isEmpty)
        XCTAssertTrue(o.conservarInstalaciones)
        XCTAssertFalse(o.purgarMobileAssetU4 || o.reconstruirCoreSpotlight || o.purgarFSPurgeableU3)
        XCTAssertEqual(o.modoSpotlight, .noTocar)
        XCTAssertEqual(o.objetivo, 200_000_000_000)
    }

    @MainActor
    func testNadaIncluyeLotesTardiosYRespetaEleccionPosterior() {
        let a = Almacen()
        a.analizando = true
        let primera = cache()
        a.elementos = [primera]
        a.elegir(.cachesApps, decision: true) { _ in false }
        a.elementos.append(cache("Library/Caches/Codex"))
        a.alternar(primera.id)
        a.aplicarRecomendaciones()
        XCTAssertTrue(a.elementos[1].desmarcadoAMano)
        XCTAssertEqual(a.efectivos.map(\.id), [primera.id])
        XCTAssertEqual(directo(a.visibles).usuario.map(\.id), [primera.id])
    }

    @MainActor
    func testNoSeRetiraUnaExclusionJuntoConSuPadre() {
        let a = Almacen()
        var hija = cache("Library/Caches/com.apple.helpd/privado")
        hija.seleccionado = false
        hija.desmarcadoAMano = true
        a.elementos = [cache(), hija]
        XCTAssertTrue(a.efectivos.isEmpty)
        XCTAssertEqual(a.bytesSeleccionados, 0)
        XCTAssertTrue(directo(a.visibles).usuario.isEmpty)
    }

    func testConservaSDKPostgresYCopiasSinVerificar() {
        var datos = DatosDelSistema.Informe()
        datos.restos = [.init(id: "clt-sdk-anterior", titulo: "SDK", detalle: "", bytes: 3_000_000_000,
                              comando: "prueba", destino: nil, accion: .sdkAnteriorCLT)]
        let disco = InfoDisco(total: 245_000_000_000, libre: 190_000_000_000, libreImportante: 192_000_000_000,
                              usadoDatos: 38_000_000_000)
        let l = LimpiezaLocal(disco: disco, lote: directo([]), visibles: [], informe: datos)
        XCTAssertTrue(l.acciones.isEmpty)
        XCTAssertEqual(l.ahorro, 0)
        for nombre in ["Clúster vacío de postgresql@16", "Copia descomprimida de local.zip"] {
            var el = cache()
            el.riesgo = .revisar
            el.marcable = false
            el.nombre = nombre
            XCTAssertFalse(PlanMaximo.esOptInHuerfano(el))
            XCTAssertTrue(PlanMaximo.calcular([el]).aLimpiar(incluirOptIn: true, incluirAgresivos: true).isEmpty)
        }
    }

    func testElBotonIncluyeBraveYOtrasAppsSinCasilla() {
        var p = Procesos()
        p.apps = [
            .init(nombre: "Brave Browser", bundleID: "com.brave.browser", pid: 98701,
                  url: URL(fileURLWithPath: "/Applications/Brave Browser.app")),
            .init(nombre: "ChatGPT", bundleID: "com.openai.codex", pid: 98702,
                  url: URL(fileURLWithPath: "/Applications/ChatGPT.app"))
        ]
        var brave = cache("Library/Caches/BraveSoftware/Brave-Browser/Default/Cache")
        brave.enUso = .app(nombre: "Brave Browser", claves: ["com.brave.browser"])
        brave.abiertoAhora = true
        var otra = cache("Library/Caches/Codex")
        otra.enUso = .app(nombre: "ChatGPT", claves: ["com.openai.codex"])
        otra.abiertoAhora = true
        let lista = [brave, otra]
        let permisos = PermisoCierreSesion.aplicaciones(lista, p, raicesAndroid: []) { pid in
            guard let u = p.apps.first(where: { $0.pid == pid })?.url else { return nil }
            return .init(propietario: getuid(), segundos: 10, microsegundos: 0,
                         ejecutable: u.path + "/Contents/MacOS/Ficticia")
        }
        let sesion = CierresDeSesion(activas: permisos, global: true)
        let lote = MaximoDirecto.lote(visibles: lista, indice: nil, sesion: sesion, deficit: 2_000_000_000)
        XCTAssertEqual(Set(lote.apps.map(\.id)), ["com.brave.browser", "com.openai.codex"])
        XCTAssertEqual(Set(lote.inmediatos.map(\.id)), [brave.id, otra.id])
        XCTAssertTrue(lote.usuario.isEmpty)
        XCTAssertTrue(lote.sesion.proyectos.isEmpty)
        let opciones = MaximoDirecto.opciones(lote: lote, informe: nil, objetivo: 200_000_000_000)
        XCTAssertTrue(opciones.cierreDirecto)
        XCTAssertEqual(opciones.appsACerrar.count, 2)
        let cumplida = MaximoDirecto.lote(visibles: lista, indice: nil, sesion: sesion, deficit: 0)
        XCTAssertTrue(cumplida.apps.isEmpty)
        XCTAssertTrue(cumplida.sesion.vacios)
    }

    func testSoloBorraLaCacheSimuladaAutorizadaYRespetaCancelar() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else {
            throw XCTSkip("Requiere una carpeta personal de pruebas en el directorio temporal.")
        }
        let fm = FileManager.default
        let u = Rutas.enHome("Library/Caches/com.apple.helpd")
        let personal = Rutas.enHome("Documents/ensayo-\(UUID().uuidString).txt")
        guard !fm.fileExists(atPath: u.path) else { throw XCTSkip("El directorio de prueba ya estaba ocupado.") }
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: u) }
        try fm.createDirectory(at: personal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dato = Data("conservar".utf8)
        try dato.write(to: personal, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: personal) }
        try Data(repeating: 1, count: 65536).write(to: u.appendingPathComponent("cache.bin"))
        let historial = Historial.registroActivo
        Historial.registroActivo = false
        defer { Historial.registroActivo = historial }
        let ejemplo = cache()
        XCTAssertTrue(MaximoDirecto.cacheConocida(ejemplo.rutaPrincipal), "\(ejemplo.rutaPrincipal.standardizedFileURL.deletingLastPathComponent().path) \(Rutas.enHome("Library/Caches").path) \(ejemplo.rutaPrincipal.lastPathComponent)")
        XCTAssertTrue(MaximoDirecto.admite(ejemplo), "papelera \(ejemplo.enPapeleraMaximo), dependencias \(ejemplo.retiraDependenciasNode), personal \(ejemplo.contenido.esPersonal)")
        let propuesta = directo([ejemplo, cache("Documents/" + personal.lastPathComponent)])
        let o = MaximoDirecto.opciones(lote: propuesta, informe: nil, objetivo: 200_000_000_000)
        XCTAssertEqual(o.elementosUsuario.count, 1)
        func ejecutar(_ cancelar: Bool) -> ResultadoLimpieza {
            Limpiador.limpiar(o.elementosUsuario, modo: .definitivo, maximo: true,
                              progreso: { _, _ in }, cancelado: { cancelar }, capturar: { Procesos() })
        }
        XCTAssertEqual(ejecutar(true).elementosLimpiados, 0)
        XCTAssertTrue(fm.fileExists(atPath: u.path))
        let r = ejecutar(false)
        XCTAssertEqual(r.elementosLimpiados, 1, "\(r.omitidos) \(r.errores)")
        XCTAssertFalse(fm.fileExists(atPath: u.path))
        XCTAssertEqual(try Data(contentsOf: personal), dato)
    }

    func testReocupacionSeMideDesdeElFinalSinSumarseAlAhorro() throws {
        let anterior = try XCTUnwrap(BalanceMaximo(inicial: .init(volumen: "disco", libre: 180_000_000_000),
                                                 fin: 190_000_000_000, administrador: nil))
        XCTAssertNil(anterior.desdeCierre(actual: 0))
        XCTAssertNil(anterior.desdeCierre(actual: anterior.fin))
        XCTAssertTrue(anterior.desdeCierre(actual: anterior.fin - 200_000_000)?.contains("menos") == true)
        XCTAssertTrue(anterior.desdeCierre(actual: anterior.fin + 200_000_000)?.contains("más") == true)
    }
}
