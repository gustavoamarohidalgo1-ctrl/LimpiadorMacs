import Foundation
import XCTest
@testable import LimpiadorMac

final class SeleccionDirectaTests: XCTestCase {
    private let meta: Int64 = 200_000_000_000

    private func cache(_ carpeta: String, bytes: Int64 = 5_000_000) -> Elemento {
        Elemento(nombre: "Caché", detalle: "", consecuencia: "",
                 rutas: [Rutas.enHome("Library/Caches/" + carpeta)], tamanosRutas: [bytes], tamano: bytes,
                 categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
    }

    private func preparar(_ lista: [Elemento], sesion: CierresDeSesion = .init()) -> PreparacionDirecta {
        PreparacionDirecta(visibles: lista, inventario: lista, indice: nil, sesion: sesion, deficit: 1_000_000_000)
    }

    private var sinRevisiones: SeleccionDirecta {
        SeleccionDirecta(modulos: false, brave: false, sistema: false, contenedores: false,
                         spotlight: false, recursos: false, protegidos: false, registros: false)
    }

    func testRenovarConservaVetosPorRutaAunqueCambienIdentificadores() {
        var veto = cache("Codex")
        var ausente = cache("otra")
        veto.desmarcadoAMano = true
        ausente.desmarcadoAMano = true
        let nueva = cache("Codex")
        let libre = cache("com.apple.helpd")
        let lote = MaximoDirecto.conservar([veto, ausente, libre], en: [nueva, libre])
        XCTAssertEqual(lote.actuales.map(\.id), [nueva.id, libre.id])
        XCTAssertEqual(lote.actuales.map(\.desmarcadoAMano), [true, false])
        XCTAssertEqual(lote.actuales.map(\.seleccionado), [false, true])
        XCTAssertEqual(lote.ausentes.map(\.id), [ausente.id])
    }

    func testRenovarConservaVetoSiCambiaLaAgrupacion() {
        var veto = cache("Codex/Cache")
        veto.desmarcadoAMano = true
        let lote = MaximoDirecto.conservar([veto], en: [cache("Codex"), cache("Codex/Cache/Cache_Data"),
                                                        cache("Codex/Cache2")])
        XCTAssertEqual(lote.actuales.map(\.desmarcadoAMano), [true, true, false])
        XCTAssertEqual(lote.ausentes.map(\.id), [veto.id])
    }

    func testCadaPasadaEmpiezaConTodoLoPermitidoMarcado() {
        let apta = cache("com.apple.helpd")
        var vetada = cache("com.apple.Safari")
        vetada.desmarcadoAMano = true
        var programa = cache("com.prueba.Editor")
        programa.categoria = .apps
        let lista = [apta, vetada, programa]
        var primera = preparar(lista)
        var ninguna = sinRevisiones
        ninguna.excluidos = [apta.id]
        ninguna.appsExcluidas = ["com.brave.browser"]
        primera.actualizar(ninguna)
        XCTAssertFalse(primera.hayTareas)

        let segunda = preparar(lista)
        let s = segunda.seleccion
        XCTAssertTrue(s.excluidos.isEmpty && s.appsExcluidas.isEmpty)
        XCTAssertTrue(s.modulos && s.brave && s.sistema && s.contenedores)
        XCTAssertTrue(s.spotlight && s.recursos && s.protegidos && s.registros)
        XCTAssertEqual(segunda.activos, [apta.id])
        XCTAssertEqual(segunda.original.filas.map(\.id), [apta.id])
        XCTAssertTrue(segunda.hayTareas)
    }

    func testVetoPorIdentidadRecalculaElPlanYSeConservaEnElInventario() throws {
        let a = cache("com.apple.helpd"), b = cache("com.apple.Safari", bytes: 8_000_000)
        var p = preparar([a, b])
        XCTAssertEqual(p.revision.estimado, a.tamano + b.tamano)
        var s = p.seleccion
        s.excluidos.insert(a.id)
        p.actualizar(s)
        XCTAssertEqual(p.activos, [b.id])
        XCTAssertEqual(p.revision.estimado, b.tamano)
        let o = p.opciones(informe: nil, objetivo: meta)
        XCTAssertEqual(o.elementosUsuario.map(\.id), [b.id])
        let inventario = o.seleccionDirecta.aplicar(a: [b, a])
        XCTAssertFalse(inventario[0].desmarcadoAMano)
        XCTAssertTrue(inventario[1].desmarcadoAMano)
        XCTAssertFalse(inventario[1].seleccionado)
        let omitida = try XCTUnwrap(p.revision.filas.first { $0.id == a.id }?.resultado)
        XCTAssertEqual(omitida.estado, .omitido)
        XCTAssertFalse(omitida.motivo.isEmpty)
        XCTAssertEqual(omitida.bytes, 0)
        XCTAssertTrue(omitida.rutas.isEmpty)
    }

    func testDesmarcarYReactivarUnGrupoRespetaVetosDelAnalisis() {
        let a = cache("com.apple.helpd"), b = cache("com.apple.Safari")
        var vetada = cache("Codex")
        vetada.desmarcadoAMano = true
        var p = preparar([a, b, vetada])
        let grupo = Set(p.original.filas.map(\.id))
        XCTAssertEqual(grupo, [a.id, b.id])
        var s = sinRevisiones
        s.excluidos.formUnion(grupo)
        p.actualizar(s)
        XCTAssertFalse(p.hayTareas)
        XCTAssertEqual(p.revision.estimado, 0)
        XCTAssertTrue(p.opciones(informe: nil, objetivo: meta).elementosUsuario.isEmpty)
        s.excluidos.subtract(grupo)
        p.actualizar(s)
        XCTAssertTrue(p.hayTareas)
        XCTAssertEqual(p.activos, grupo)
        XCTAssertEqual(p.revision.estimado, a.tamano + b.tamano)
        XCTAssertTrue(p.revision.filas.allSatisfy { $0.resultado == nil })
        XCTAssertEqual(Set(p.opciones(informe: nil, objetivo: meta).elementosUsuario.map(\.id)), grupo)
    }

    func testExcluirElCierreProtegeSuCacheInclusoTrasLaNuevaBusqueda() throws {
        let id = "com.brave.browser"
        let url = URL(fileURLWithPath: "/Applications/Brave Browser.app")
        var procesos = Procesos()
        procesos.apps = [.init(nombre: "Brave Browser", bundleID: id, pid: 98701, url: url)]
        var brave = cache("BraveSoftware/Brave-Browser/Default/Cache")
        brave.enUso = .app(nombre: "Brave Browser", claves: [id])
        brave.abiertoAhora = true
        let otra = cache("com.apple.helpd")
        let lista = [brave, otra]
        let permisos = PermisoCierreSesion.aplicaciones(lista, procesos, raicesAndroid: []) { _ in
            .init(propietario: getuid(), segundos: 10, microsegundos: 0, ejecutable: url.path + "/Contents/MacOS/Ficticia")
        }
        var p = preparar(lista, sesion: .init(activas: permisos, global: true))
        XCTAssertEqual(p.lote.apps.map(\.id), [id])
        XCTAssertEqual(p.activos, [brave.id, otra.id])
        var s = p.seleccion
        s.appsExcluidas.insert(id)
        p.actualizar(s)
        let o = p.opciones(informe: nil, objetivo: meta)
        XCTAssertTrue(o.appsACerrar.isEmpty && o.cierresDeSesion.activas.isEmpty)
        XCTAssertEqual(p.activos, [otra.id])
        XCTAssertEqual(p.revision.estimado, otra.tamano)
        XCTAssertTrue(o.seleccionDirecta.excluidos.contains(brave.id))
        let omitida = try XCTUnwrap(p.revision.filas.first { $0.id == brave.id }?.resultado)
        XCTAssertEqual(omitida.estado, .omitido)
        XCTAssertTrue(omitida.motivo.contains("cierre"))
        var liberada = brave
        liberada.abiertoAhora = false
        XCTAssertFalse(MaximoDirecto.admite(o.seleccionDirecta.aplicar(a: [liberada])[0]))
        s.appsExcluidas.remove(id)
        p.actualizar(s)
        XCTAssertEqual(p.lote.apps.map(\.id), [id])
        XCTAssertTrue(p.activos.contains(brave.id))
        XCTAssertFalse(p.opciones(informe: nil, objetivo: meta).seleccionDirecta.excluidos.contains(brave.id))
    }

    func testRevisionesConPermisoNoHabilitanCambiosEnInstalaciones() {
        var p = preparar([])
        p.actualizar(sinRevisiones)
        XCTAssertFalse(p.hayTareas)
        XCTAssertFalse(p.opciones(informe: nil, objetivo: meta).requiereAdministrador)
        var s = sinRevisiones
        s.protegidos = true
        p.actualizar(s)
        let o = p.opciones(informe: nil, objetivo: meta)
        XCTAssertTrue(p.hayTareas && o.requiereAdministrador)
        XCTAssertFalse(o.seleccionDirecta.registros)
        XCTAssertTrue(o.conservarInstalaciones && o.accionesRoot.isEmpty && o.appsAprobadas.isEmpty)
        XCTAssertFalse(o.optimizarAppsRoot || o.optimizarCLT || o.desactivarSleepimage)
        s.protegidos = false
        s.registros = true
        p.actualizar(s)
        XCTAssertTrue(p.hayTareas)
        XCTAssertEqual(p.opciones(informe: nil, objetivo: meta).seleccionDirecta, s)
    }

    func testLasPurgasInicialesYFinalesRespetanElMismoVeto() {
        typealias Servicio = DatosDelSistema.ServicioPurga
        let oferta = [Servicio.sistema.rawValue: 30, Servicio.contenedores.rawValue: 20,
                      Servicio.spotlight.rawValue: 10, Servicio.mobileAsset.rawValue: 40]
        let u3 = PurgaMaximo.directas(.init(urgencia: 3, respuesta: oferta))
        let u4 = AlternativasMaximo.purgasFinales(.init(urgencia: 4, respuesta: oferta))
        var informe = DatosDelSistema.Informe()
        informe.purgableDetalle = .init(urgencia3Total: 60, urgencia4Total: 100, spotlightUrgencia3: 10,
                                        spotlightUrgencia4: 10, fspurgeable: 30, mobileAssetUrgencia4: 40,
                                        appContainers: 20)
        var p = preparar([])
        var s = p.seleccion
        XCTAssertEqual((u3 + u4).filter { $0.permitida(s) }.count, 5)
        s.sistema = false
        s.spotlight = false
        p.actualizar(s)
        let o = p.opciones(informe: informe, objetivo: meta)
        XCTAssertEqual(PurgaMaximo.seleccionadas(o).map(\.servicio), [.contenedores])
        XCTAssertEqual(u3.filter { $0.permitida(o.seleccionDirecta) }.map(\.servicio), [.contenedores])
        XCTAssertEqual(u4.filter { $0.permitida(o.seleccionDirecta) }.map(\.servicio), [.mobileAsset])
        p.actualizar(sinRevisiones)
        let vacias = p.opciones(informe: informe, objetivo: meta)
        XCTAssertTrue(PurgaMaximo.seleccionadas(vacias).isEmpty)
        XCTAssertFalse((u3 + u4).contains { $0.permitida(vacias.seleccionDirecta) })
    }

    func testReiniciarPlazoTrasEditarRespetaPausaYCancelacion() {
        var reloj = EsperaDeRevision()
        for _ in 0..<39 { reloj.avanzar() }
        reloj.alternarPausa()
        reloj.reiniciarPlazo()
        for _ in 0..<50 { reloj.avanzar() }
        XCTAssertTrue(reloj.pausada)
        XCTAssertEqual(reloj.segundos, 10)
        reloj.alternarPausa()
        for _ in 0..<39 { reloj.avanzar() }
        XCTAssertFalse(reloj.lista)
        reloj.avanzar()
        XCTAssertTrue(reloj.lista)

        var cancelado = EsperaDeRevision()
        cancelado.cancelar()
        cancelado.reiniciarPlazo()
        cancelado.iniciarAhora()
        XCTAssertTrue(cancelado.cancelada)
        XCTAssertFalse(cancelado.lista)
    }
}
