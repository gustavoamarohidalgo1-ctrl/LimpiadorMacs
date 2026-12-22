import AppKit
import Foundation
import SwiftUI

extension CierreDeApps {
    /// Solo Máximo. Volver a identificar cada proceso justo antes de forzar la salida.
    @MainActor
    static func forzarCierreVerificado(_ permiso: PermisoCierreSesion, cancelado: () -> Bool) -> Set<pid_t> {
        let id = permiso.bloqueo.id
        guard !cancelado(), !nunca.contains(id), id != Bundle.main.bundleIdentifier?.lowercased(),
              let url = permiso.bloqueo.url?.standardizedFileURL else { return [] }
        let abiertas = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == (permiso.accesoria ? .accessory : .regular)
                && $0.bundleIdentifier?.lowercased() == id
        }
        guard abiertas.count == permiso.pids.count, Set(abiertas.map(\.processIdentifier)) == permiso.pids,
              abiertas.allSatisfy({ $0.bundleURL?.standardizedFileURL == url }) else { return [] }
        var enviadas = Set<pid_t>()
        for app in abiertas {
            let pid = app.processIdentifier
            guard pid != getpid(), !app.isTerminated,
                  let identidad = PermisoCierreSesion.Identidad.leer(pid),
                  permiso.coincide(pid, identidad: identidad), !cancelado() else { break }
            if app.forceTerminate() { enviadas.insert(pid) }
        }
        return enviadas
    }
}

/// Estrategia para purgar el índice purgable de Spotlight durante «Liberar al máximo».
enum ModoSpotlightMaximo: String, CaseIterable, Identifiable, Sendable {
    case noTocar
    case conservadorU3
    case completoU4

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .noTocar: return "No tocar"
        case .conservadorU3: return "Conservador (U3, sin reindexar)"
        case .completoU4: return "Completo (U4, reindexa 1–4 h)"
        }
    }
}

/// La selección solo afecta a apps cuya salida confirmó esta ejecución.
/// Es temporal, se ignora en caso de error y no autoriza ningún cierre nuevo.
enum ReaperturaMaximo {
    static let codex: Set<String> = ["com.openai.codex", "com.openai.chat"]
    static let opcionales = codex.union(["com.brave.browser"])

    static func omitir(_ id: String, elegidas: Set<String>, interrumpida: Bool) -> Bool {
        !interrumpida && opcionales.contains(id.lowercased()) && elegidas.contains(id.lowercased())
    }
}

/// Configuración explícita y completa de una ejecución unificada de «Liberar al máximo».
struct OpcionesMaximo: Sendable {
    var elementosUsuario: [Elemento]
    var appsACerrar: [BloqueoDeApp]
    var nivelesApps: Set<NivelMarcado>
    var bloqueoGradle: BloqueoDeGradle?
    var activarEscudoBrave: Bool
    var purgarMobileAssetU4: Bool
    var bytesMobileAssetU4: Int64
    var purgarFSPurgeableU3: Bool
    var bytesFSPurgeableU3: Int64
    var bytesContenedoresU3: Int64 = 0
    var modoSpotlight: ModoSpotlightMaximo
    var bytesSpotlightU3: Int64
    var bytesSpotlightU4: Int64
    var reconstruirCoreSpotlight: Bool
    var accionesRoot: [DatosDelSistema.AccionSistema]
    var limpiarServiciosHuerfanos: Bool
    var optimizarAppsRoot: Bool
    var optimizarCLT: Bool
    var desactivarSleepimage: Bool
    var appsAprobadas: [String] = []
    var serviciosAprobados: [String] = []
    var conservarInstalaciones = true
    var archivoSIGA: ArchivoSIGA.Plan? = nil
    /// Queda fijado al confirmar. Cambiar las preferencias después no amplía el lote.
    var objetivo: Int64 = LoteMaximo.objetivo
    var cierresDeSesion = CierresDeSesion()
    var dejarCerradas: Set<String> = []
    /// El botón principal deja cerradas todas las apps, incluso al cancelar.
    var cierreDirecto = false
    /// La inspección requiere privilegios aunque el primer inventario esté vacío.
    var mantenimientoDirecto = false
    var seleccionDirecta = SeleccionDirecta()
    /// Lo que no se recupera y sigue marcado en la vista previa. Solo si al final falta espacio.
    var perdidas: [PerdidasMaximo.Perdida] = []
    var requiereAdministrador: Bool {
        (mantenimientoDirecto && seleccionDirecta.protegidos) || !accionesRoot.isEmpty || limpiarServiciosHuerfanos
            || optimizarAppsRoot || optimizarCLT || desactivarSleepimage
    }
}

/// Resultado estructurado de cada fase del pipeline de 7 fases de `OrquestadorMaximo`.
struct ResultadoFaseMaximo: Identifiable, Sendable {
    let id = UUID()
    let titulo: String
    let icono: String
    let exito: Bool
    let omitido: Bool
    let liberado: Int64
    let detalle: String
}

/// Resumen final de una ejecución de `OrquestadorMaximo`, con medición real en disco y notas honestas de rebote.
struct ResumenEjecucionMaximo: Sendable {
    let libreAntes: Int64
    let libreDespues: Int64
    let liberadoReal: Int64
    let fases: [ResultadoFaseMaximo]
    let appsReabiertas: [String]
    let appsNoCerradas: [String]
    let notasRebote: [String]
    let detenido: Bool
    var archivoSIGA: ArchivoSIGA.Resultado? = nil
    var objetivo: Int64 = LoteMaximo.objetivo
    var paradaPorObjetivo = false
    var medicionValida = true
    var revision: RevisionDirecta? = nil
    var volumenNoVerificado: Bool { !medicionValida }
    var objetivoAlcanzado: Bool { medicionValida && objetivo > 0 && libreDespues >= objetivo }
}

/// La raíz identifica el volumen de arranque durante toda la ejecución. Una URL
/// nueva evita reutilizar el valor en caché. Nunca se incluye el espacio purgable.
struct LecturaDiscoMaximo: Sendable {
    let volumen: String
    let libre: Int64

    static func actual() -> Self? {
        let raiz = URL(fileURLWithPath: "/")
        guard let datos = try? raiz.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeAvailableCapacityKey, .volumeIsInternalKey]),
              datos.volumeIsInternal == true,
              let volumen = datos.volumeUUIDString, !volumen.isEmpty,
              let libre = datos.volumeAvailableCapacity, libre >= 0 else { return nil }
        return Self(volumen: volumen, libre: Int64(libre))
    }

    func comparable(_ otra: Self?) -> Int64? {
        guard !volumen.isEmpty, libre >= 0, let otra, otra.volumen == volumen, otra.libre >= 0 else { return nil }
        return otra.libre
    }

    func estabilizar(leer: () -> Self? = Self.actual,
                     esperar: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Int64? {
        var valida = true
        let bytes = Medidor.estabilizar(leer: {
            guard valida, let libres = comparable(leer()) else {
                valida = false
                return 0
            }
            return libres
        }, esperar: esperar)
        return valida ? bytes : nil
    }
}

/// Una parada termina el lote. Solo el botón directo puede proseguir con fases
/// pendientes si se comprueba que el espacio libre volvió a caer antes del cierre.
struct ControlMetaMaximo: Sendable {
    enum Parada: Equatable, Sendable {
        case objetivo, cancelacion, volumen

        var detalle: String {
            switch self {
            case .objetivo: return "Se alcanzó la meta de espacio libre. Se omitieron las acciones restantes."
            case .cancelacion: return "Omitido porque pediste detener la ejecución."
            case .volumen: return "Se omitieron las acciones restantes porque no pude verificar el espacio del volumen inicial."
            }
        }
    }

    let inicial: LecturaDiscoMaximo?
    let objetivo: Int64
    private(set) var parada: Parada?

    init(inicial: LecturaDiscoMaximo?, objetivo: Int64) {
        self.inicial = inicial
        self.objetivo = objetivo
        comprobar(cancelado: false, leer: { inicial })
    }

    mutating func confirmarMetaDirecta(estable: Int64?, cancelado: Bool) {
        guard parada == .objetivo, let inicial, inicial.libre < objetivo else { return }
        if cancelado { parada = .cancelacion }
        else if let estable, estable >= 0 { parada = estable < objetivo ? nil : .objetivo }
        else { parada = .volumen }
    }

    @discardableResult
    mutating func comprobar(cancelado: Bool, leer: () -> LecturaDiscoMaximo? = LecturaDiscoMaximo.actual) -> Parada? {
        if let parada { return parada }
        if cancelado {
            parada = .cancelacion
        } else if objetivo > 0, let libre = inicial?.comparable(leer()) {
            if libre >= objetivo { parada = .objetivo }
        } else {
            parada = .volumen
        }
        return parada
    }
}

/// El lote conserva el orden de Limpiador. Los borrados seguros con ahorro
/// condicionado por APFS y las uniones de SIGA se revisan en bloque.
struct ControlLoteMaximo: Sendable {
    private(set) var meta: ControlMetaMaximo
    private let hayParejas: Bool
    /// En el botón directo, una lectura puntual por encima de la meta no basta para dejar filas sin hacer.
    private let confirmar: Bool
    private(set) var inicioCompresion = false
    private(set) var inicioUsuario = false
    private var grupo: Grupo?
    private enum Grupo: Sendable { case borrados, siga }

    init(meta: ControlMetaMaximo, elementos: [Elemento], confirmar: Bool = false) {
        self.meta = meta
        self.confirmar = confirmar
        // El botón directo mide entre fila y fila: lo que obliga a descargar espera a que haga falta.
        hayParejas = !confirmar && elementos.contains(where: \.soloEnConjuntoAPFS)
    }

    mutating func continuar(_ el: Elemento, leer: () -> LecturaDiscoMaximo? = LecturaDiscoMaximo.actual,
                            esperar: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        guard meta.parada == nil else { return false }
        let siguiente: Grupo?
        if hayParejas && el.riesgo == .seguro && !el.accion.noBorraNada && el.accion.lineaDeComando == nil
            && el.accion != .vaciarPapelera {
            siguiente = .borrados
        } else if !el.originalesSIGA.isEmpty {
            siguiente = .siga
        } else {
            siguiente = nil
        }
        if siguiente == nil || siguiente != grupo {
            if meta.comprobar(cancelado: false, leer: leer) == .objetivo, confirmar {
                meta.confirmarMetaDirecta(estable: meta.inicial?.estabilizar(leer: leer, esperar: esperar), cancelado: false)
            }
            guard meta.parada == nil else { return false }
        }
        grupo = siguiente
        if el.accion.comprime || el.accion.une { inicioCompresion = true } else { inicioUsuario = true }
        return true
    }
}

/// Orquestador unificado y determinista en 7 fases para «Liberar al máximo» (v3.8.0):
/// 1. Cierre forzado de las aplicaciones verificadas. Gradle usa su control independiente.
/// 2. Limpieza de usuario (`uid 501`) + reconstrucción opcional de CoreSpotlight (sin contraseña).
/// 3. Compresión APFS LZFSE y clones CoW (combinada en una única pasada atómica con Fase 2 en `Limpiador.limpiar`).
/// 4. Límite de caché de Brave, solo con autorización para esta sesión.
/// 5. Purga selectiva `CacheDelete` (`uid 501`, 0 contraseñas): MobileAsset U4, fspurgeable U3, Spotlight U3/U4.
/// 6. Inspección privilegiada y, si hay déficit, revisión final de acciones con coste.
/// 7. Reapertura si corresponde, medición final y resumen.
@MainActor
final class OrquestadorMaximo: ObservableObject {
    static let compartido = OrquestadorMaximo()

    @Published private(set) var enMarcha = false
    @Published private(set) var deteniendo = false
    @Published private(set) var faseActual = 0
    @Published private(set) var totalFases = 7
    @Published private(set) var progreso: Double = 0
    @Published private(set) var mensaje = ""
    @Published private(set) var detalle = ""
    @Published private(set) var fasesCompletadas: [ResultadoFaseMaximo] = []
    @Published private(set) var resumen: ResumenEjecucionMaximo? = nil

    private let cancelacion = Cancelacion()

    private init() {}

    /// Finaliza la operación atómica en curso, evita nuevos cierres y publica
    /// el resumen parcial.
    func detener() {
        guard enMarcha else { return }
        deteniendo = true
        mensaje = "Deteniendo de forma segura…"
        detalle = "Termino el paso en curso. No se solicitarán más cierres."
        cancelacion.pedir()
        AvisoMantenimiento.detener()
    }

    /// Limpia el resumen publicado para preparar una nueva configuración en la hoja.
    func limpiarResumen() {
        guard !enMarcha else { return }
        resumen = nil
        fasesCompletadas = []
        faseActual = 0
        progreso = 0
        mensaje = ""
        detalle = ""
    }

    /// Ejecuta el pipeline determinista de 7 fases con exclusión mutua respecto a `Almacen` y `EstadoSistema`.
    func ejecutar(_ opciones: OpcionesMaximo, almacen: Almacen, previa: RevisionDirecta? = nil) {
        guard !enMarcha, !almacen.ocupado else { return }

        enMarcha = true
        deteniendo = false
        faseActual = 1
        totalFases = 7
        progreso = 0
        mensaje = "Preparando «Liberar al máximo»…"
        detalle = ""
        fasesCompletadas = []
        resumen = nil
        cancelacion.reiniciar()

        let inicio = ControlMetaMaximo(inicial: LecturaDiscoMaximo.actual(), objetivo: opciones.objetivo)
        let libreAntes = inicio.inicial?.libre ?? 0
        let seleccion = opciones.seleccionDirecta
        let elementosAlmacen = opciones.mantenimientoDirecto ? seleccion.aplicar(a: almacen.inventarioDirecto) : almacen.elementos
        let indice = almacen.indice
        let reservasSIGA = ReservasMaximo(raices: opciones.archivoSIGA?.raices ?? [])
        let raicesConRestos = (indice?.raicesConRestos ?? []).filter { !reservasSIGA.afecta($0) }
        let cancelacion = self.cancelacion

        // Una limpieza larga no debe quedarse a medias porque el Mac entre en reposo.
        let despierto = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Liberar al máximo")

        Task { @MainActor [weak self] in
            defer { ProcessInfo.processInfo.endActivity(despierto) }
            var control = inicio
            // La meta se dio por alcanzada, se dejaron pasos sin hacer y después se perdió. Lo que no
            // se recupera no puede adelantarse a ellos.
            var metaPerdida = false
            var revision = previa
            var rutasBrave: [String] = []
            var evidenciasCargo = [UUID: EvidenciaMaximo]()
            var appsParaReabrir: [(nombre: String, url: URL)] = []
            var idsCerrados = Set<String>()
            var appsNoCerradas: [String] = []
            var idsPorURL: [URL: String] = [:]
            var appsReabiertasYa = false
            var resultadoLimpiador: ResultadoLimpieza? = nil
            var resultadoSIGA: ArchivoSIGA.Resultado?
            var falloSIGA: String?
            var coreSpotlightReconstruido = false
            var fspurgeablePurgado = false
            var purgasAutorizadas = true
            var mobileAssetPurgado = false
            var spotlightCompletoEjecutado = false
            var sleepimageDesactivadoEnEjecucion = false
            var administradorMedido: Int64?
            var fases: [ResultadoFaseMaximo] = []

            // Solo la pasada personalizada intenta restaurar las aplicaciones.
            defer {
                if !opciones.cierreDirecto && !appsReabiertasYa && !appsParaReabrir.isEmpty {
                    Self.reabrirAppsSinEsperar(appsParaReabrir)
                }
                self?.enMarcha = false
                self?.deteniendo = false
            }

            @MainActor func registrarFase(_ fase: ResultadoFaseMaximo) {
                fases.append(fase)
                self?.fasesCompletadas = fases
            }

            func comprobar() -> ControlMetaMaximo.Parada? {
                control.comprobar(cancelado: cancelacion.pedido)
            }

            // No repetir un cierre ni un borrado. Recuperar solamente las fases
            // aún pendientes si la meta fugaz no se confirmó en el mismo volumen.
            func confirmarAntesDeContinuar() async {
                let habiaParado = control.parada == .objetivo
                guard opciones.mantenimientoDirecto, comprobar() == .objetivo,
                      inicio.parada == nil, !cancelacion.pedido else { return }
                let estable = await Task.detached(priority: .utility) { inicio.inicial?.estabilizar() }.value
                control.confirmarMetaDirecta(estable: estable, cancelado: cancelacion.pedido)
                if habiaParado && control.parada == nil { metaPerdida = true }
            }

            @MainActor func omitir(_ titulo: String, _ icono: String, por motivo: ControlMetaMaximo.Parada) {
                registrarFase(ResultadoFaseMaximo(titulo: titulo, icono: icono,
                    exito: motivo == .objetivo, omitido: true, liberado: 0, detalle: motivo.detalle))
            }

            // Lote deduplicado por Elemento.ID (las versiones desbloqueadas tras cierre reemplazan las anteriores).
            var loteUsuario: [Elemento] = []
            var indicePorID: [Elemento.ID: Int] = [:]
            func agregarALote(_ lista: [Elemento], reemplazar: Bool = false) {
                for el in lista {
                    if opciones.mantenimientoDirecto && seleccion.omite(el.id) { continue }
                    if reservasSIGA.interfiereConArchivo(el) { continue }
                    if opciones.conservarInstalaciones && el.retiraDependenciasNode
                        && !(opciones.mantenimientoDirecto && AmpliacionDirecta.admite(el)) { continue }
                    if let idx = indicePorID[el.id] {
                        if reemplazar { loteUsuario[idx] = el }
                    } else {
                        indicePorID[el.id] = loteUsuario.count
                        loteUsuario.append(el)
                    }
                }
            }
            agregarALote(opciones.mantenimientoDirecto ? opciones.elementosUsuario.filter(MaximoDirecto.admite) : opciones.elementosUsuario)

            // =========================================================================
            // FASE 1: Cierres confirmados de apps, procesos de proyecto y Gradle
            // =========================================================================
            self?.faseActual = 1
            self?.progreso = 0.02
            self?.mensaje = "Fase 1/7 · Cierre de apps y procesos"

            let bundlePropio = Bundle.main.bundleIdentifier?.lowercased()
            let appsElegibles = opciones.appsACerrar.filter { b in
                if opciones.mantenimientoDirecto && seleccion.appsExcluidas.contains(b.id) { return false }
                let id = b.bundleID.lowercased()
                return !CierreDeApps.nunca.contains(id) && id != bundlePropio
            }
            let sesion = opciones.cierresDeSesion
            let hayGradleOcioso = opciones.bloqueoGradle.map { !$0.compilando } ?? false
            // Un cierre puede retirar por sí solo una generación. Medir antes
            // de forzarlo y comprobar de nuevo el control tras la lectura.
            var codexInicial: HuellaRuntimeCodex?
            var tamanosIniciales: HuellaMaximo?
            if comprobar() == nil {
                if opciones.mantenimientoDirecto {
                    self?.detalle = "Midiendo los bloques privados de las cachés antes del cierre…"
                    tamanosIniciales = await Task.detached(priority: .utility) { HuellaMaximo.medir(incluirPrivados: true) }.value
                    codexInicial = tamanosIniciales?.codex
                } else {
                    codexInicial = await Task.detached(priority: .utility) { HuellaRuntimeCodex.medir() }.value
                }
            }

            if let parada = comprobar() {
                omitir("Cierre de apps y procesos", "macwindow.badge.minus", por: parada)
            } else if !appsElegibles.isEmpty || hayGradleOcioso || !sesion.proyectos.isEmpty {
                var notasProyectos: [String] = []
                var falloProyecto = false
                var cerradasNombres: [String] = []
                var elementosDesbloqueadosApps = 0
                var notaGradle: String? = nil
                var omitidosApps = 0
                if !appsElegibles.isEmpty {
                    // Validar las raíces antes de convertirlas a archivos de caché tras el cierre.
                    let admitidas = opciones.mantenimientoDirecto ? elementosAlmacen.filter(MaximoDirecto.admite) : elementosAlmacen
                    let candidatas = previa?.soloAnunciadas(admitidas) ?? admitidas
                    let conjunto = CierreConjuntoMaximo(apps: appsElegibles, sesion: sesion,
                                                        elementos: candidatas, niveles: opciones.nivelesApps)
                    self?.detalle = "Comprobando las apps y sus cachés antes del cierre…"
                    let (caches, actual) = await Task.detached(priority: .userInitiated) {
                        let previas = conjunto.preparar(cancelado: { cancelacion.pedido })
                        return (previas, Procesos.capturar())
                    }.value
                    if comprobar() == nil {
                        var solicitudes = CierreConjuntoMaximo.Cierres()
                        for app in conjunto.apps {
                            self?.detalle = "Forzando el cierre de \(app.nombre)…"
                            // Dar paso a Detener entre dos aplicaciones. Revalidar las
                            // instancias tras ceder el actor antes de enviar cada orden.
                            await Task.yield()
                            guard comprobar() == nil else { break }
                            let parcial = conjunto.forzar(actual, solo: app.id, cancelado: { cancelacion.pedido }) { permiso in
                                CierreDeApps.forzarCierreVerificado(permiso, cancelado: { cancelacion.pedido })
                            }
                            solicitudes.ausentes.formUnion(parcial.ausentes)
                            solicitudes.enviados.merge(parcial.enviados) { previas, _ in previas }
                        }
                        let enviadas = solicitudes
                        self?.progreso = 0.06
                        self?.detalle = "Comprobando que las apps se hayan cerrado…"
                        let salieron = await Task.detached(priority: .userInitiated) {
                            CierreConjuntoMaximo.esperar(enviadas.pendientes, cancelado: { cancelacion.pedido })
                        }.value
                        let balance = conjunto.resultado(enviadas, salieron: salieron)
                        revision?.registrarCierres(balance, enviados: enviadas)
                        for app in balance.cerradas {
                            guard let url = app.url else { continue }
                            appsParaReabrir.append((nombre: app.nombre, url: url))
                            idsPorURL[url] = app.id
                            idsCerrados.insert(app.id)
                            cerradasNombres.append(app.nombre)
                        }
                        appsNoCerradas += balance.pendientes.map(\.nombre)
                        Historial.registrar(balance.registro)
                        if comprobar() == nil {
                            self?.detalle = "Verificando los archivos que dejaron de estar en uso…"
                            let libres = await Task.detached(priority: .userInitiated) {
                                conjunto.recuperar(balance, caches: caches, cancelado: { cancelacion.pedido })
                            }.value
                            elementosDesbloqueadosApps = libres.count
                            omitidosApps = conjunto.elementos.count - libres.count
                            agregarALote(libres, reemplazar: true)
                        }
                    }
                }

                for bloqueo in sesion.proyectos {
                    guard comprobar() == nil else { break }
                    self?.detalle = "Deteniendo \(bloqueo.descripcion) en \(bloqueo.nombre)…"
                    let ids = Set(bloqueo.elementos)
                    let elegidos = elementosAlmacen.filter {
                        ids.contains($0.id) && opciones.nivelesApps.contains($0.nivel)
                            && !$0.desmarcadoAMano && !(opciones.conservarInstalaciones && $0.retiraDependenciasNode)
                            && !reservasSIGA.interfiereConArchivo($0)
                    }
                    guard !ids.isEmpty, elegidos.count == ids.count else {
                        notasProyectos.append("La selección de \(bloqueo.nombre) cambió. Se omitió el cierre.")
                        falloProyecto = true
                        continue
                    }
                    let resultado = await Task.detached(priority: .userInitiated) {
                        CierreProyectoMaximo.detener(bloqueo, elementos: elegidos, cancelado: { cancelacion.pedido })
                    }.value
                    notasProyectos.append(resultado.detalle)
                    if !resultado.exito { falloProyecto = true }
                    agregarALote(resultado.libres.filter { ids.contains($0.id) }, reemplazar: true)
                }

                if let bg = opciones.bloqueoGradle, !bg.compilando, comprobar() == nil {
                    self?.detalle = "Deteniendo daemons ociosos de Gradle (SIGTERM)…"
                    self?.progreso = 0.10
                    let idsGradle = Set(bg.elementos)
                    let listaGradle = elementosAlmacen.filter {
                        idsGradle.contains($0.id) && opciones.nivelesApps.contains($0.nivel) && !$0.desmarcadoAMano
                    }
                    let directo = opciones.mantenimientoDirecto
                    let resGradle = await Task.detached(priority: .userInitiated) { () -> (ok: Bool, lista: [Elemento], motivo: String) in
                        let pActual = Procesos.capturar()
                        // En el botón directo, uno que ya terminó por su cuenta no impide retirar las cachés.
                        let siguen = directo ? bg.siguenAbiertos(pActual) : bg.mismasInstancias(pActual) ? Set(bg.pids) : nil
                        guard !listaGradle.isEmpty, pActual.fiable, !cancelacion.pedido, let siguen else {
                            return (false, [], "Cambió el estado de Gradle. Se conservaron sus cachés.")
                        }
                        if pActual.gradleCompilando || !TrabajoAndroid(pActual).pids.isDisjoint(with: siguen) {
                            return (false, [], "Gradle empezó una compilación activa; no se detuvo ni se tocaron sus cachés.")
                        }
                        guard siguen.isEmpty || CierreDeGradle.detenerDaemons(Array(siguen), captura: pActual) else {
                            return (false, [], "Gradle siguió en marcha o empezó a compilar. Sus cachés se dejaron intactas.")
                        }
                        let trasDetener = CierreDeApps.esperarQueSuelte(listaGradle, maximo: 8)
                        let listaFinal = listaGradle.filter {
                            trasDetener.fiable && !trasDetener.gradleCompilando && trasDetener.quienUsa($0) == nil
                        }
                        return (true, listaFinal, (siguen.isEmpty ? "Gradle ya había terminado" : "Daemons de Gradle detenidos")
                            + " (\(listaFinal.count) elementos desbloqueados).")
                    }.value
                    notaGradle = resGradle.motivo
                    if !resGradle.ok { falloProyecto = true }
                    if resGradle.ok {
                        agregarALote(resGradle.lista, reemplazar: true)
                    }
                }

                var partesFase1: [String] = []
                if !cerradasNombres.isEmpty {
                    partesFase1.append("Cierre forzado · \(Formato.lista(cerradasNombres)). Elementos disponibles para limpiar · \(elementosDesbloqueadosApps).")
                }
                if !appsNoCerradas.isEmpty {
                    partesFase1.append("No se confirmó el cierre de \(Formato.lista(appsNoCerradas)). Se conservaron sus archivos.")
                }
                if omitidosApps > 0 {
                    partesFase1.append("Se omitieron \(omitidosApps) elementos por actividad o cambios durante el cierre.")
                }
                partesFase1.append(contentsOf: notasProyectos)
                if let notaGradle {
                    partesFase1.append(notaGradle)
                }
                if !notasProyectos.isEmpty || notaGradle != nil || omitidosApps > 0 {
                    Historial.registrar(["procesos máximo\t0\tproyectos=\(notasProyectos.count), gradle=\(notaGradle != nil), fallo=\(falloProyecto), omitidos=\(omitidosApps)"])
                }
                if let parada = control.parada { partesFase1.append(parada.detalle) }
                if partesFase1.isEmpty {
                    partesFase1.append(cancelacion.pedido ? "Cancelado antes de cerrar apps." : "Las apps seleccionadas ya estaban cerradas.")
                }
                registrarFase(ResultadoFaseMaximo(
                    titulo: "Cierre de apps y procesos",
                    icono: "macwindow.badge.minus",
                    exito: appsNoCerradas.isEmpty && !falloProyecto && !cancelacion.pedido && control.parada != .volumen,
                    omitido: false,
                    liberado: 0,
                    detalle: partesFase1.joined(separator: " ")
                ))
            } else {
                registrarFase(ResultadoFaseMaximo(
                    titulo: "Cierre de apps y procesos",
                    icono: "macwindow.badge.minus",
                    exito: true,
                    omitido: true,
                    liberado: 0,
                    detalle: "No había apps bloqueantes ni daemons ociosos de Gradle que cerrar."
                ))
            }

            // =========================================================================
            // FASES 2 y 3 (combinadas en Limpiador.limpiar + CoreSpotlight uid 501)
            // Limpieza de usuario (borrado/Papelera/comandos) + Compresión APFS LZFSE y Clones CoW
            // =========================================================================
            let idsMedibles = idsCerrados
            var huellaCierre: HuellaMaximo?
            if !idsMedibles.isEmpty && comprobar() == nil {
                huellaCierre = await Task.detached(priority: .utility) {
                    HuellaMaximo.medirApps(idsMedibles)
                }.value
            }
            self?.faseActual = 2
            self?.progreso = 0.12
            self?.mensaje = "Fase 2/7 · Limpieza de usuario y CoreSpotlight"
            self?.detalle = ""

            await confirmarAntesDeContinuar()
            if opciones.mantenimientoDirecto, seleccion.modulos, comprobar() == nil, let indice {
                self?.detalle = "Revisando módulos de Clang y Swift tras el cierre…"
                let actuales = loteUsuario
                let nuevos = await Task.detached(priority: .utility) {
                    Escaner().revisarTrasCierre(actuales, inventario: elementosAlmacen, descartados: seleccion.descartados,
                                              indice: indice, cancelado: { cancelacion.pedido })
                }.value
                agregarALote(nuevos)
                revision?.incorporar(nuevos)
            }
            // Una app puede reabrirse mientras se cierra otra. Revalidar todo el lote
            // y las parejas APFS con una sola captura, sin ampliar la autorización.
            if !loteUsuario.isEmpty, comprobar() == nil {
                self?.detalle = "Verificando qué archivos quedaron libres…"
                let confirmados = loteUsuario, directo = opciones.mantenimientoDirecto
                loteUsuario = await Task.detached(priority: .userInitiated) {
                    let actual = Procesos.capturar()
                    let alDia = !directo ? confirmados : confirmados.map {
                        CacheTrasCierre.alDia($0, procesos: actual, cancelado: { cancelacion.pedido })
                    }
                    return CierresDeSesion.revalidar(alDia, procesos: actual, indice: indice,
                                                     proyectos: sesion.proyectos.map(\.elementos))
                }.value
                let omitidos = confirmados.count - loteUsuario.count
                if omitidos > 0 {
                    registrarFase(ResultadoFaseMaximo(titulo: "Verificación tras el cierre", icono: "shield",
                        exito: false, omitido: true, liberado: 0,
                        detalle: "Se omitieron \(omitidos) elementos cuyo uso o ahorro no se pudo verificar."))
                }
            }
            let tieneBorradoOComando = loteUsuario.contains { !$0.accion.noBorraNada || $0.accion.quitaDescarga }
            let tieneCompresionOClon = loteUsuario.contains { $0.accion.comprime || $0.accion.une }

            if let parada = comprobar() {
                omitir("Limpieza de usuario y CoreSpotlight", "sparkles", por: parada)
                omitir("Compresión APFS (LZFSE) y clones CoW", "rectangle.compress.vertical", por: parada)
            } else {
                // Antes del borrado general y con el mismo inventario que se mostró en la hoja.
                // Si falla, las demás operaciones siguen excluyendo las raíces reservadas.
                if let plan = opciones.archivoSIGA {
                    self?.detalle = "Verificando las pruebas temporales de SIGA…"
                    do {
                        guard indice?.archivoSIGA == plan,
                              !elementosAlmacen.contains(where: { $0.desmarcadoAMano && reservasSIGA.interfiereConArchivo($0) }) else {
                            throw CocoaError(.userCancelled)
                        }
                        resultadoSIGA = try await Task.detached(priority: .userInitiated) { [weak self] in
                            let orq = self
                            return try ArchivoSIGA.ejecutar(plan, cancelado: { cancelacion.pedido }) { mensaje in
                                Task { @MainActor [weak orq] in
                                    guard let orq, orq.enMarcha, !orq.deteniendo, orq.faseActual == 2 else { return }
                                    orq.detalle = mensaje
                                }
                            }
                        }.value
                    } catch {
                        falloSIGA = cancelacion.pedido ? "Se detuvo el archivo de SIGA." : "SIGA · \(error.localizedDescription)"
                    }
                }
                var inicioCompresion = false
                var inicioUsuario = false
                if !loteUsuario.isEmpty && comprobar() == nil {
                    let loteParaEjecutar = loteUsuario
                    let (res, estado) = await Task.detached(priority: .userInitiated) { [weak self, control] in
                        let orqRef = self
                        var seguimiento = ControlLoteMaximo(meta: control, elementos: loteParaEjecutar,
                                                            confirmar: opciones.mantenimientoDirecto)
                        let resultado = Limpiador.limpiar(
                            loteParaEjecutar,
                            modo: .definitivo,
                            maximo: true,
                            soloLoteRevisado: opciones.mantenimientoDirecto,
                            raicesConRestos: raicesConRestos,
                            progreso: { fraccion, msg in
                                let low = msg.lowercased()
                                let esCompresion = low.hasPrefix("comprimir") || low.hasPrefix("unir")
                                Task { @MainActor [weak orqRef] in
                                    guard let orq = orqRef, orq.enMarcha, !orq.deteniendo,
                                          (2...3).contains(orq.faseActual) else { return }
                                    if esCompresion && orq.faseActual < 3 {
                                        orq.faseActual = 3
                                        orq.mensaje = "Fase 3/7 · Compresión APFS (LZFSE) y clones CoW"
                                    }
                                    orq.progreso = 0.12 + min(max(fraccion, 0), 1) * 0.34
                                    orq.detalle = msg
                                }
                            },
                            cancelado: { cancelacion.pedido },
                            continuarMaximo: { elemento in
                                guard seguimiento.continuar(elemento) else { return false }
                                if opciones.mantenimientoDirecto {
                                    let ruta = elemento.inventarioSueltos.first?.ruta ?? elemento.rutas.first?.path
                                    let operacion = elemento.accion.comprime ? "Comprimiendo" : "Limpiando"
                                    let texto = "\(operacion) · \(elemento.nombre)" + (ruta.map { " · " + Formato.rutaCorta($0) } ?? "")
                                    Task { @MainActor [weak orqRef] in
                                        guard let orq = orqRef, orq.enMarcha, !orq.deteniendo,
                                              (2...3).contains(orq.faseActual), orq.progreso < 0.47 else { return }
                                        orq.detalle = texto
                                    }
                                }
                                return true
                            }
                        )
                        return (resultado, seguimiento)
                    }.value
                    resultadoLimpiador = res
                    control = estado.meta
                    inicioCompresion = estado.inicioCompresion
                    inicioUsuario = estado.inicioUsuario
                }

                var csResultado: (ok: Bool, liberado: Int64, detalle: String)? = nil
                if opciones.reconstruirCoreSpotlight && comprobar() == nil {
                    self?.faseActual = 2
                    self?.progreso = 0.47
                    self?.mensaje = "Fase 2/7 · Reconstruyendo índice de CoreSpotlight"
                    self?.detalle = "Sin contraseña · no borra correos, notas ni mensajes."
                    let cs = await Task.detached(priority: .userInitiated) {
                        CoreSpotlightDiagnostico.reconstruir()
                    }.value
                    csResultado = cs
                    if cs.ok || cs.liberado > 0 {
                        coreSpotlightReconstruido = true
                    }
                }

                // Registro estructurado de Fase 2 (Limpieza de usuario + CoreSpotlight).
                if let parada = control.parada, !inicioUsuario, opciones.archivoSIGA == nil, csResultado == nil {
                    omitir("Limpieza de usuario y CoreSpotlight", "sparkles", por: parada)
                } else if tieneBorradoOComando || csResultado != nil || opciones.archivoSIGA != nil {
                    let liberadoUsuarioSinComp: Int64 = resultadoLimpiador.map { max(0, $0.liberadoMedido - $0.comprimido) } ?? 0
                    let liberadoFase2 = liberadoUsuarioSinComp + (csResultado?.liberado ?? 0) + (resultadoSIGA?.ahorro ?? 0)
                    var detallesFase2: [String] = []
                    if let resultadoSIGA {
                        detallesFase2.append("SIGA · Archivo verificado en Descargas. Ahorro neto estimado de \(Formato.bytes(resultadoSIGA.ahorro)).")
                        if let aviso = resultadoSIGA.aviso { detallesFase2.append(aviso) }
                    }
                    if let falloSIGA { detallesFase2.append(falloSIGA) }
                    if let res = resultadoLimpiador {
                        if res.elementosLimpiados > 0 {
                            detallesFase2.append("\(res.elementosLimpiados) \(res.elementosLimpiados == 1 ? "elemento procesado" : "elementos procesados")")
                        }
                        if liberadoUsuarioSinComp > 0 {
                            detallesFase2.append("\(Formato.bytes(liberadoUsuarioSinComp)) de aumento durante esta fase")
                        }
                        if res.enPapelera > 0 {
                            detallesFase2.append("\(Formato.bytes(res.enPapelera)) movidos a la Papelera (recuperables)")
                        }
                        if res.quitadoDeICloud > 0 {
                            detallesFase2.append("\(Formato.bytes(res.quitadoDeICloud)) liberados de copias locales de iCloud")
                        }
                        if !res.omitidos.isEmpty {
                            detallesFase2.append("\(res.omitidos.count) omitidos por seguridad")
                        }
                        if let primero = res.parciales.first {
                            detallesFase2.append("Resultados parciales (\(res.parciales.count)). \(primero)")
                        }
                        if !res.errores.isEmpty {
                            detallesFase2.append("\(res.errores.count) avisos/errores")
                        }
                    }
                    if let cs = csResultado {
                        detallesFase2.append("CoreSpotlight: \(cs.ok ? "+\(Formato.bytes(cs.liberado))" : cs.detalle)")
                    }
                    if let parada = control.parada { detallesFase2.append(parada.detalle) }
                    let exitoF2 = (resultadoLimpiador?.errores.isEmpty ?? true) && (csResultado?.ok ?? true)
                        && (resultadoLimpiador?.parciales.isEmpty ?? true)
                        && !cancelacion.pedido && falloSIGA == nil && resultadoSIGA?.aviso == nil
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Limpieza de usuario y CoreSpotlight",
                        icono: "sparkles",
                        exito: exitoF2,
                        omitido: false,
                        liberado: liberadoFase2,
                        detalle: detallesFase2.isEmpty ? "Sin cambios pendientes." : detallesFase2.joined(separator: " · ")
                    ))
                } else {
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Limpieza de usuario y CoreSpotlight",
                        icono: "sparkles",
                        exito: true,
                        omitido: true,
                        liberado: 0,
                        detalle: "No había elementos de borrado ni CoreSpotlight seleccionados."
                    ))
                }

                // Registro estructurado de Fase 3 (Compresión APFS LZFSE y clones CoW).
                if let parada = control.parada, !inicioCompresion {
                    omitir("Compresión APFS (LZFSE) y clones CoW", "rectangle.compress.vertical", por: parada)
                } else if tieneCompresionOClon, let res = resultadoLimpiador {
                    let ahorroLZFSE = max(0, res.comprimido - res.unido)
                    var partesF3: [String] = []
                    if ahorroLZFSE > 0 { partesF3.append("\(Formato.bytes(ahorroLZFSE)) en LZFSE") }
                    if res.unido > 0 { partesF3.append("\(Formato.bytes(res.unido)) en clones APFS CoW") }
                    if !res.appsComprimidas.isEmpty {
                        let nombres = res.appsComprimidas.map { (Rutas.nombre($0) as NSString).deletingPathExtension }
                        partesF3.append("Apps con firma válida: \(Formato.listaCorta(nombres, maximo: 4))")
                    }
                    if res.sinPermisoApps {
                        partesF3.append("Falta permiso «Gestión de apps» para modificar alguna app")
                    }
                    partesF3 += res.avisosCompresionApps
                    if let parada = control.parada { partesF3.append(parada.detalle) }
                    if partesF3.isEmpty {
                        partesF3.append(res.detenido ? "Detenido antes de completar la compresión." : "Los archivos ya estaban optimizados o en uso.")
                    }
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Compresión APFS (LZFSE) y clones CoW",
                        icono: "rectangle.compress.vertical",
                        exito: !res.sinPermisoApps && !res.detenido && res.errores.isEmpty,
                        omitido: false,
                        liberado: res.comprimido,
                        detalle: partesF3.joined(separator: " · ")
                    ))
                } else {
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Compresión APFS (LZFSE) y clones CoW",
                        icono: "rectangle.compress.vertical",
                        exito: true,
                        omitido: true,
                        liberado: 0,
                        detalle: "No había elementos de compresión APFS ni clones CoW seleccionados."
                    ))
                }
            }

            // =========================================================================
            // FASE 4: Escudos preventivos (con Brave aún cerrada para aplicar DiskCacheSize)
            // =========================================================================
            // Detener dentro del lote no pasa por el control de la meta. Anotarlo antes de explicar qué se omitió.
            if cancelacion.pedido { control.comprobar(cancelado: true, leer: { nil }) }
            revision?.conciliar(lote: loteUsuario, evidencias: resultadoLimpiador?.evidencias ?? [:],
                                parada: control.parada)
            self?.progreso = 0.48
            await confirmarAntesDeContinuar()
            var web = CompresionWebMaximo.Resultado()
            let elegidas = previa?.web.filter(seleccion.admiteWeb) ?? []
            if opciones.mantenimientoDirecto, !elegidas.isEmpty, comprobar() == nil {
                self?.faseActual = 3
                self?.mensaje = "Fase 3/7 · Optimizando el almacenamiento sin conexión de Brave"
                self?.detalle = "Comprobando las entradas de caché sin retirar datos de los sitios…"
                let (resultadoWeb, estado) = await Task.detached(priority: .utility) { [control, weak self] in
                    var verificacion = control
                    let orq = self
                    let resultado = CompresionWebMaximo.optimizar(elegidas, inventario: elementosAlmacen,
                        cancelado: { cancelacion.pedido }, continuar: {
                            verificacion.comprobar(cancelado: cancelacion.pedido) == nil
                        }, progreso: { ruta in
                            Task { @MainActor [weak orq] in
                                guard let orq, orq.enMarcha, orq.faseActual == 3, !orq.deteniendo else { return }
                                orq.detalle = "Comprimiendo caché de Brave · \(Formato.rutaCorta(ruta))"
                            }
                        })
                    return (resultado, verificacion)
                }.value
                control = estado
                web = resultadoWeb
                rutasBrave = web.rutas
                if !web.detalle.isEmpty {
                    registrarFase(.init(titulo: "Almacenamiento sin conexión de Brave", icono: "globe",
                        exito: web.fallos == 0, omitido: web.ahorro == 0 && web.fallos == 0,
                        liberado: web.ahorro, detalle: web.detalle))
                }
            }
            revision?.registrarWeb(web, seleccion: seleccion, parada: control.parada)
            self?.faseActual = 4
            self?.progreso = 0.52
            self?.mensaje = "Fase 4/7 · Escudos preventivos"
            self?.detalle = ""

            if let parada = comprobar() {
                omitir("Escudos preventivos", "shield.lefthalf.filled", por: parada)
            } else {
                let aplicarBrave = opciones.activarEscudoBrave && EscudosPreventivos.braveInstalado
                if !aplicarBrave {
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Escudos preventivos",
                        icono: "shield.lefthalf.filled",
                        exito: true,
                        omitido: true,
                        liberado: 0,
                        detalle: "No se solicitaron cambios en los escudos preventivos."
                    ))
                } else {
                    var partesEscudos: [String] = []
                    var todoOkEscudos = true
                    if aplicarBrave {
                        self?.detalle = "Configurando límite DiskCacheSize = 256 MiB en Brave…"
                        let okBrave = await Task.detached(priority: .userInitiated) {
                            EscudosPreventivos.activarEscudoBrave(true)
                        }.value
                        if okBrave {
                            let braveCerrada = appsParaReabrir.contains { $0.nombre.lowercased().contains("brave") }
                            partesEscudos.append(braveCerrada
                                ? "Escudo Brave (256 MiB) activado con Brave cerrada: se aplicará al reabrirla."
                                : "Escudo Brave (256 MiB) activado.")
                        } else {
                            todoOkEscudos = false
                            partesEscudos.append("No se pudo escribir DiskCacheSize en las preferencias de Brave.")
                        }
                    }
                    if let parada = control.parada { partesEscudos.append(parada.detalle) }
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Escudos preventivos",
                        icono: "shield.lefthalf.filled",
                        exito: todoOkEscudos,
                        omitido: false,
                        liberado: 0,
                        detalle: partesEscudos.joined(separator: " ")
                    ))
                }
            }

            // =========================================================================
            // FASE 5: Purga selectiva CacheDelete (uid 501, 0 contraseñas)
            // =========================================================================
            self?.faseActual = 5
            self?.progreso = 0.56
            self?.mensaje = "Fase 5/7 · Purga selectiva CacheDelete (sin contraseña)"
            self?.detalle = ""

            var accionesRootEfectivas: [DatosDelSistema.AccionSistema] = []
            for acc in opciones.accionesRoot where !accionesRootEfectivas.contains(acc) {
                accionesRootEfectivas.append(acc)
            }

            await confirmarAntesDeContinuar()
            var trabajosCD = PurgaMaximo.seleccionadas(opciones)
            var omisionesCD: [String] = []
            var falloConsulta = false
            if opciones.mantenimientoDirecto {
                trabajosCD.removeAll()
                var oferta: DatosDelSistema.OfertaPurga?
                if (seleccion.sistema || seleccion.contenedores || seleccion.spotlight),
                   comprobar() == nil, !Rutas.casaDePrueba {
                    self?.detalle = "Midiendo otra vez las cachés que macOS puede liberar…"
                    oferta = await Task.detached(priority: .utility) {
                        DatosDelSistema.consultarPurga(urgencia: 3)
                    }.value
                    falloConsulta = oferta == nil
                }
                for servicio in [DatosDelSistema.ServicioPurga.sistema, .contenedores, .spotlight] {
                    switch PurgaMaximo.preparar(servicio, urgencia: 3, seleccion: seleccion, oferta: oferta) {
                    case .disponible(let cantidad):
                        trabajosCD.append(.init(servicio: servicio, urgencia: 3, aprobado: cantidad))
                    case .omitir(let causa):
                        let tarea = PurgaMaximo(servicio: servicio, urgencia: 3, aprobado: 0)
                        omisionesCD.append("\(tarea.etiqueta) · \(causa)")
                    }
                }
            }
            if let parada = comprobar() {
                omitir("Purga selectiva CacheDelete (0 contraseñas)", "internaldrive.fill", por: parada)
            } else if trabajosCD.isEmpty {
                registrarFase(ResultadoFaseMaximo(
                    titulo: "Purga selectiva CacheDelete (0 contraseñas)",
                    icono: "internaldrive.fill",
                    exito: !falloConsulta,
                    omitido: true,
                    liberado: 0,
                    detalle: omisionesCD.isEmpty ? "No se seleccionaron servicios purgables de CacheDelete."
                        : omisionesCD.joined(separator: "\n")
                ))
            } else {
                var inicioPurga: LecturaDiscoMaximo?
                var detallesCD = omisionesCD
                var exitoCD = true
                var huboRespuesta = false

                for (idx, job) in trabajosCD.enumerated() {
                    guard purgasAutorizadas else {
                        detallesCD.append("\(job.etiqueta) · Omitido porque macOS denegó el permiso de purga.")
                        continue
                    }
                    await confirmarAntesDeContinuar()
                    if let parada = comprobar() {
                        detallesCD.append(parada.detalle)
                        break
                    }
                    self?.detalle = "Volviendo a medir \(job.etiqueta)…"
                    self?.progreso = 0.56 + 0.20 * Double(idx) / Double(trabajosCD.count)
                    let revision = await Task.detached(priority: .userInitiated) { job.revalidar() }.value
                    // La consulta puede tardar. Comprobar de nuevo justo antes de solicitar
                    // la purga y limitarla al déficit que todavía queda en ese volumen.
                    let lectura = LecturaDiscoMaximo.actual()
                    if let parada = control.comprobar(cancelado: cancelacion.pedido, leer: { lectura }) {
                        detallesCD.append(parada.detalle)
                        break
                    }
                    if case .omitir(let motivo) = revision {
                        detallesCD.append("\(job.etiqueta) · \(motivo)")
                        continue
                    }
                    guard let lectura else { break }
                    let bytes = revision.solicitud(libre: lectura.libre, meta: control.objetivo)
                    guard bytes > 0 else { continue }
                    if inicioPurga == nil { inicioPurga = lectura }
                    self?.detalle = "Solicitando \(Formato.bytes(bytes)) a \(job.etiqueta)…"

                    let resCD = await Task.detached(priority: .userInitiated) {
                        DatosDelSistema.purgarCacheDelete(
                            servicios: [job.servicio.rawValue],
                            urgencia: job.urgencia,
                            bytesObjetivo: bytes,
                            timeout: 120,
                            lecturaInicial: lectura,
                            cancelado: { cancelacion.pedido }
                        )
                    }.value

                    if resCD.bloqueadoPorEntitlement { purgasAutorizadas = false }
                    if !resCD.medicionValida {
                        control.comprobar(cancelado: false, leer: { nil })
                        exitoCD = false
                        detallesCD.append(resCD.detalle)
                        break
                    }
                    if resCD.ok && resCD.reportadoPorServicio > 0 {
                        huboRespuesta = true
                        switch job.servicio {
                        case .mobileAsset: mobileAssetPurgado = true
                        case .sistema, .contenedores: fspurgeablePurgado = true
                        case .spotlight: spotlightCompletoEjecutado = job.urgencia == 4
                        }
                    }
                    if resCD.ok {
                        detallesCD.append("\(job.etiqueta) · Se solicitaron \(Formato.bytes(bytes)). \(resCD.detalle)")
                    } else {
                        exitoCD = false
                        detallesCD.append("\(job.etiqueta) · \(resCD.detalle)")
                    }
                }

                var liberadoCD: Int64 = 0
                if let inicioPurga {
                    let final = LecturaDiscoMaximo.actual()
                    control.comprobar(cancelado: cancelacion.pedido, leer: { final })
                    if control.parada == .volumen || inicioPurga.comparable(final) == nil {
                        exitoCD = false
                        detallesCD.append("No se pudo medir el resultado de la fase en el volumen inicial.")
                    } else if huboRespuesta {
                        liberadoCD = PurgaMaximo.cambioNeto(desde: inicioPurga, hasta: final) ?? 0
                        detallesCD.append("Aumento neto del espacio libre en APFS de \(Formato.bytes(liberadoCD)).")
                    }
                }
                registrarFase(ResultadoFaseMaximo(
                    titulo: "Purga selectiva CacheDelete (0 contraseñas)",
                    icono: "internaldrive.fill",
                    exito: exitoCD && !cancelacion.pedido && control.parada != .volumen,
                    omitido: inicioPurga == nil,
                    liberado: liberadoCD,
                    detalle: detallesCD.joined(separator: " · ")
                ))
            }

            // =========================================================================
            // FASE 6: Mantenimiento y revisión de alternativas aún disponibles.
            // =========================================================================
            await confirmarAntesDeContinuar()
            self?.faseActual = 6
            self?.progreso = 0.78
            self?.mensaje = "Fase 6/7 · Mantenimiento de administrador"
            self?.detalle = ""

            let desactivarSleepEfectivo = opciones.desactivarSleepimage
            let accionesRootFinal = accionesRootEfectivas.filter { $0 != .desactivarSleepimage }
            let requiereRoot = opciones.requiereAdministrador
            var autorizacionCancelada = false
            // Sin esa fase no se sabe si bastaba con lo recuperable. Lo que no vuelve se conserva.
            var administradorPendiente = false

            if let parada = comprobar() {
                omitir("Mantenimiento de administrador", "key.fill", por: parada)
            } else if !requiereRoot {
                registrarFase(ResultadoFaseMaximo(
                    titulo: "Mantenimiento de administrador",
                    icono: "key.fill",
                    exito: true,
                    omitido: true,
                    liberado: 0,
                    detalle: "No se requirió contraseña de administrador."
                ))
            } else {
                var partesPrompt: [String] = accionesRootFinal.map(\.titulo)
                if opciones.mantenimientoDirecto {
                    partesPrompt.append("revisión de cachés protegidas y copias idénticas de simuladores")
                }
                if opciones.limpiarServiciosHuerfanos { partesPrompt.append("servicios huérfanos en /Library") }
                if opciones.optimizarAppsRoot { partesPrompt.append("optimización APFS sin pérdida de apps de root") }
                if opciones.optimizarCLT { partesPrompt.append("compresión APFS de Command Line Tools") }
                if desactivarSleepEfectivo { partesPrompt.append("desactivar hibernación a disco (sleepimage)") }
                let resumenAcciones = Formato.lista(partesPrompt)
                let resumenPrompt = "LimpiadorMac solicita permiso para el mantenimiento del disco. Incluye \(resumenAcciones)."
                self?.detalle = "Esperando autorización de macOS para \(resumenAcciones)…"

                let rRoot = await Task.detached(priority: .userInitiated) {
                    OptimizadorAppsRoot.lanzarMaximoRootConContrasena(
                        acciones: accionesRootFinal,
                        serviciosHuerfanos: opciones.limpiarServiciosHuerfanos,
                        optimizarAppsRoot: opciones.optimizarAppsRoot,
                        optimizarCLT: opciones.optimizarCLT,
                        desactivarSleepimage: desactivarSleepEfectivo,
                        resumenPrompt: resumenPrompt,
                        appsAprobadas: opciones.appsAprobadas,
                        serviciosAprobados: opciones.serviciosAprobados,
                        mantenimientoDirecto: opciones.mantenimientoDirecto, objetivo: opciones.objetivo,
                        lecturaInicial: inicio.inicial, cancelacion: cancelacion
                    )
                }.value

                if rRoot.cancelado {
                    autorizacionCancelada = true
                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Mantenimiento de administrador",
                        icono: "key.fill",
                        exito: false,
                        omitido: true,
                        liberado: rRoot.liberadoMedido,
                        detalle: (["Se canceló la intervención de administrador."] + rRoot.detalles + rRoot.errores)
                            .joined(separator: " · ")
                    ))
                } else {
                    administradorPendiente = rRoot.sinEmpezar
                    if rRoot.paradoPorMeta { metaPerdida = true }
                    if rRoot.ok || rRoot.liberadoMedido > 0 { administradorMedido = rRoot.liberadoMedido }
                    if rRoot.sleepimageDesactivado {
                        sleepimageDesactivadoEnEjecucion = true
                    }
                    if accionesRootFinal.contains(.reconstruirSpotlight) && (rRoot.ok || rRoot.liberadoMedido > 0) {
                        spotlightCompletoEjecutado = true
                    }
                    var partesRoot = rRoot.detalles
                    if !rRoot.errores.isEmpty {
                        partesRoot.append("Avisos: \(rRoot.errores.joined(separator: "; "))")
                    }
                    let detalleRoot = partesRoot.isEmpty
                        ? (rRoot.ok
                           ? "Mantenimiento de administrador completado (\(Formato.bytes(rRoot.liberadoMedido)) liberados)."
                           : "No se pudieron completar todas las operaciones de administrador.")
                        : partesRoot.joined(separator: " · ")

                    registrarFase(ResultadoFaseMaximo(
                        titulo: "Mantenimiento de administrador",
                        icono: "key.fill",
                        exito: rRoot.ok,
                        omitido: false,
                        liberado: rRoot.liberadoMedido,
                        detalle: detalleRoot
                    ))
                }
            }

            await confirmarAntesDeContinuar()
            if opciones.mantenimientoDirecto, !autorizacionCancelada, comprobar() == nil, let base = inicio.inicial {
                self?.mensaje = "Fase 6/7 · Limpieza adicional"
                self?.detalle = "Comprobando copias de Cargo y recursos que macOS puede liberar…"
                let resultado = await Task.detached(priority: .utility) { [weak self, purgasAutorizadas] in
                    let orq = self
                    return AlternativasMaximo.revisar(inventario: elementosAlmacen, indice: indice,
                        base: base, meta: opciones.objetivo, cancelacion: cancelacion, seleccion: seleccion,
                        purgasAutorizadas: purgasAutorizadas) { texto in
                            Task { @MainActor [weak orq] in
                                guard let orq, orq.enMarcha, !orq.deteniendo, orq.faseActual == 6 else { return }
                                orq.detalle = texto
                            }
                        }
                }.value
                evidenciasCargo = resultado.evidencias
                autorizacionCancelada = autorizacionCancelada || resultado.autorizacionCancelada
                administradorPendiente = administradorPendiente || resultado.administradorPendiente
                for fase in resultado.fases { registrarFase(fase) }
                if resultado.volumenPerdido { control.comprobar(cancelado: false, leer: { nil }) }
                if resultado.metaAlcanzada { metaPerdida = true }

                // Lo que no vuelve solo espera a que todo lo demás haya terminado.
                await confirmarAntesDeContinuar()
                let perdidas = opciones.perdidas.filter { !seleccion.omite($0.id) }
                let anunciadas = Set((previa?.filas ?? []).filter { $0.accion == .version && !seleccion.omite($0.id) }.map(\.id))
                let versiones = elementosAlmacen.filter { anunciadas.contains($0.id) }
                if !perdidas.isEmpty || !versiones.isEmpty, !autorizacionCancelada, !administradorPendiente, !metaPerdida,
                   comprobar() == nil {
                    self?.mensaje = "Fase 6/7 · Último recurso"
                    self?.detalle = "Midiendo si todavía falta espacio…"
                    let ultimo = await Task.detached(priority: .utility) { [weak self] in
                        let orq = self
                        return PerdidasMaximo.ejecutar(perdidas, versiones: versiones,
                            base: base, meta: opciones.objetivo, cancelado: { cancelacion.pedido }, progreso: { texto in
                                Task { @MainActor [weak orq] in
                                    guard let orq, orq.enMarcha, !orq.deteniendo, orq.faseActual == 6 else { return }
                                    orq.detalle = texto
                                }
                            })
                    }.value
                    evidenciasCargo.merge(ultimo.evidencias) { _, nueva in nueva }
                    for fase in ultimo.fases { registrarFase(fase) }
                    if ultimo.volumenPerdido { control.comprobar(cancelado: false, leer: { nil }) }
                    if ultimo.metaAlcanzada, ultimo.evidencias.count < perdidas.count + versiones.count { metaPerdida = true }
                    _ = comprobar()
                }
            } else if opciones.mantenimientoDirecto {
                // La vista previa las anunció. Si no se llega a ellas, el resumen dice por qué.
                let causa = autorizacionCancelada ? "Se canceló la autorización de macOS."
                    : control.parada?.detalle ?? ControlMetaMaximo.Parada.volumen.detalle
                for fase in AlternativasMaximo.omitidas(seleccion, motivo: causa) { registrarFase(fase) }
            }

            // =========================================================================
            // FASE 7: Reapertura de la pasada personalizada y medición final
            // =========================================================================
            self?.faseActual = 7
            self?.progreso = 0.92
            self?.mensaje = opciones.cierreDirecto ? "Fase 7/7 · Midiendo espacio real"
                                                  : "Fase 7/7 · Reabriendo apps y midiendo espacio real"

            let huboActividad = fases.contains { !$0.omitido }
            let compararCaches = !opciones.cierreDirecto && huellaCierre != nil && !cancelacion.pedido && control.parada != .volumen
            let (huellaPrevia, libreAntesDeReabrir) = await Task.detached(priority: .userInitiated) {
                let previa = compararCaches ? HuellaMaximo.medirApps(idsMedibles) : nil
                return (previa, inicio.inicial?.comparable(LecturaDiscoMaximo.actual()))
            }.value
            var lanzadas: [(nombre: String, app: NSRunningApplication)] = []
            let interrumpida = cancelacion.pedido || control.parada == .volumen || libreAntesDeReabrir == nil
                || fases.contains { !$0.exito && !$0.omitido }
            let omitidas = appsParaReabrir.filter {
                opciones.cierreDirecto || ReaperturaMaximo.omitir(idsPorURL[$0.url] ?? "", elegidas: opciones.dejarCerradas, interrumpida: interrumpida)
            }
            let urlsOmitidas = Set(omitidas.map(\.url))
            var reabrir = appsParaReabrir.filter { !urlsOmitidas.contains($0.url) }
            if !reabrir.isEmpty {
                self?.detalle = "Reabriendo \(Formato.lista(reabrir.map(\.nombre)))…"
                lanzadas = await Self.reabrirApps(reabrir)
            }
            appsReabiertasYa = true

            self?.progreso = 0.96
            self?.detalle = "Estabilizando lectura real de APFS…"
            let medirGrupos = huboActividad && !cancelacion.pedido && control.parada != .volumen
                && libreAntesDeReabrir != nil
            let revisarBrave = opciones.mantenimientoDirecto && control.parada == nil && seleccion.brave
                && (previa?.web.isEmpty != false || !elegidas.isEmpty)
            let (huella, gestionadas, pendientesWeb, lecturaInicialFinal) = await Task.detached(priority: .userInitiated) {
                let grupos = medirGrupos ? HuellaMaximo.medir(incluirPrivados: opciones.mantenimientoDirecto) : nil
                let gestionadas = opciones.mantenimientoDirecto && !cancelacion.pedido
                    ? HuellaMaximo.gestionadas(seleccion) : nil
                let pendientes = revisarBrave && !cancelacion.pedido
                    ? CompresionWebMaximo.pendientes(inventario: elementosAlmacen, seleccion: seleccion,
                                                    cancelado: { cancelacion.pedido }) : nil
                return (grupos, gestionadas, pendientes, inicio.inicial?.estabilizar())
            }.value
            // Detener durante la medición final también restaura las apps.
            var final = lecturaInicialFinal
            var sinReabrir = omitidas
            if !opciones.cierreDirecto && !omitidas.isEmpty && (cancelacion.pedido || final == nil) {
                lanzadas += await Self.reabrirApps(omitidas)
                reabrir += omitidas
                sinReabrir = []
                if final != nil {
                    final = await Task.detached(priority: .userInitiated) { inicio.inicial?.estabilizar() }.value
                }
            }
            let appsReabiertas = lanzadas.filter { !$0.app.isTerminated }.map(\.nombre)
            let medicionValida = control.parada != .volumen && libreAntesDeReabrir != nil && final != nil
            let libreDespues = final ?? 0
            let liberadoReal = medicionValida ? libreDespues - libreAntes : 0

            if let plan = opciones.archivoSIGA, resultadoSIGA != nil || falloSIGA != nil {
                almacen.finalizarArchivoSIGA(plan, resultado: resultadoSIGA)
            }
            if huboActividad {
                let limpiado = resultadoLimpiador, enLista = almacen.elementos
                let medido = await Task.detached(priority: .userInitiated) { limpiado?.midiendo(enLista) }.value
                almacen.aplicarResultadoOrquestador(medido, refrescarSistema: true)
            } else {
                almacen.refrescarTrasAccionExterna()
            }

            var notasRebote: [String] = []
            if medicionValida, let gestionadas { notasRebote.append(gestionadas) }
            if medicionValida, !cancelacion.pedido, libreDespues < opciones.objetivo, let pendientesWeb {
                notasRebote.append(pendientesWeb)
            }
            if opciones.mantenimientoDirecto, !raicesConRestos.isEmpty {
                notasRebote.append("Una compresión anterior se cortó en \(Formato.listaCorta(raicesConRestos.map { Formato.rutaCorta($0) }, maximo: 3)). No toqué lo que quedó allí. «Limpiar» lo recoge antes de empezar.")
            }
            if opciones.mantenimientoDirecto, let indice {
                notasRebote += indice.descargasConservadas
                if seleccion.modulos, control.parada == nil,
                   let aviso = RevisionesMaximo.modulosPendientes(elementosAlmacen, revision: revision) {
                    notasRebote.append(aviso)
                }
            }
            if let anterior = BalanceMaximo.leer(actual: inicio.inicial),
               let cambio = anterior.desdeCierre(actual: libreAntes) {
                notasRebote.append(cambio)
            }
            if medicionValida, let tamanosIniciales, let huella {
                notasRebote += huella.cambiosDirectos(desde: tamanosIniciales)
            }
            if spotlightCompletoEjecutado {
                notasRebote.append("Spotlight puede tardar entre 1 y 4 horas en reconstruir su índice. Las búsquedas podrían quedar incompletas mientras tanto y parte del espacio puede volver a ocuparse.")
            }
            if coreSpotlightReconstruido {
                notasRebote.append("CoreSpotlight regenerará su índice limpio en segundo plano sin afectar correos, notas ni mensajes.")
            }
            if fspurgeablePurgado {
                notasRebote.append("Los modelos y cachés purgables del sistema (fspurgeable / contenedores de apps) pueden rebotar parcialmente conforme vuelvas a usar tus apps y funciones de macOS.")
            }
            if mobileAssetPurgado {
                notasRebote.append("macOS puede volver a descargar los recursos de MobileAsset cuando los necesite.")
            }
            if sleepimageDesactivadoEnEjecucion {
                notasRebote.append("Hibernación a disco (sleepimage) desactivada. Es 100 % reversible desde Datos del sistema o en Terminal con: sudo pmset -a hibernatemode 3 standby 1")
            }
            if let resL = resultadoLimpiador, !resL.volveraACrecer.isEmpty {
                notasRebote.append("Volverá a crecer con el uso habitual: \(Formato.lista(resL.volveraACrecer)).")
            }
            if let resL = resultadoLimpiador, resL.enPapelera > 0 {
                notasRebote.append("Se movieron \(Formato.bytes(resL.enPapelera)) a la Papelera (elementos Revisar o apps): puedes deshacerlo o vaciar la Papelera para liberar ese espacio en disco.")
            }

            var partesFase7: [String] = []
            if !sinReabrir.isEmpty {
                let nota = "Se dejaron cerradas \(Formato.lista(sinReabrir.map(\.nombre))). Al volver a usarlas, sus cachés pueden crecer."
                partesFase7.append(nota)
                notasRebote.append(nota)
            }
            if !appsReabiertas.isEmpty {
                partesFase7.append("Apps reabiertas: \(Formato.lista(appsReabiertas)).")
                if medicionValida, let libreAntesDeReabrir {
                    partesFase7.append("Libre antes de reabrir \(Formato.bytes(libreAntesDeReabrir)), después \(Formato.bytes(libreDespues)).")
                    if libreAntesDeReabrir > libreDespues {
                        notasRebote.append("Durante la reapertura se ocuparon \(Formato.bytes(libreAntesDeReabrir - libreDespues)) netos en todo el volumen. También influyen otros procesos.")
                    }
                }
            }
            let reabiertasTodas = appsReabiertas.count == Set(reabrir.map { $0.url.path }).count
            if !reabiertasTodas {
                partesFase7.append("No pude confirmar que todas las apps cerradas siguieran abiertas tras la reapertura.")
            } else if sinReabrir.isEmpty, medicionValida, let huella, let huellaPrevia, let huellaCierre {
                notasRebote += huella.alReabrir(desde: huellaPrevia, cierre: huellaCierre)
            }
            let signo = liberadoReal < 0 ? "−" : "+"
            if medicionValida {
                partesFase7.append("Espacio libre real: \(Formato.bytes(libreAntes)) → \(Formato.bytes(libreDespues)) (\(signo)\(Formato.bytes(abs(liberadoReal)))).")
                if (control.parada == .objetivo || metaPerdida) && libreDespues < opciones.objetivo {
                    notasRebote.append("Al llegar a la meta se omitieron los pasos pendientes. Tras la medición final faltan \(Formato.bytes(opciones.objetivo - libreDespues)). No se repitió la limpieza.")
                }
            } else {
                partesFase7.append("No pude verificar el espacio en el mismo volumen. El ahorro real es desconocido.")
            }

            registrarFase(ResultadoFaseMaximo(
                titulo: opciones.cierreDirecto ? "Medición final" : "Reapertura de apps y medición final",
                icono: "checkmark.circle.fill",
                exito: medicionValida && reabiertasTodas,
                omitido: false,
                liberado: liberadoReal,
                detalle: partesFase7.joined(separator: " ")
            ))

            let fueDetenido = control.parada == .cancelacion || cancelacion.pedido || autorizacionCancelada
            if !fueDetenido, huboActividad, medicionValida, libreDespues > 0 {
                UserDefaults.standard.set(libreDespues, forKey: LoteMaximo.claveUltimoLibre)
                BalanceMaximo(inicial: inicio.inicial, fin: libreDespues, administrador: administradorMedido)?.guardar()
                let seguimiento = codexInicial.flatMap { inicio in
                    huella?.codex.map { SeguimientoCodex(inicio: inicio, antesDeReabrir: huellaPrevia?.codex, final: $0) }
                }
                huella?.guardar(alCerrar: reabiertasTodas && sinReabrir.isEmpty ? huellaCierre : nil,
                                seguimientoCodex: seguimiento)
                if let nota = seguimiento?.nota() { notasRebote.append(nota) }
            }
            if huboActividad {
                if opciones.mantenimientoDirecto {
                    Historial.registrar(fases.filter { $0.icono == "shippingbox" || ($0.icono == "key.fill" && !$0.exito) }.map {
                        let estado = $0.omitido ? "omitida" : ($0.exito ? "completada" : "incompleta")
                        return "detalle máximo\t0\t\($0.titulo) · \(estado) · \($0.detalle.replacingOccurrences(of: "\n", with: " "))"
                    })
                }
                let lectura = medicionValida
                    ? "libre \(Formato.bytes(libreAntes)) → \(Formato.bytes(libreDespues))"
                    : "cambio sin verificar"
                Historial.registrar([
                    "orquestador máximo\t\(liberadoReal)\t\(lectura) (\(fases.count) fases, detenido=\(fueDetenido), parada por meta=\(control.parada == .objetivo))"
                ])
            }

            self?.progreso = 1.0
            if fueDetenido {
                self?.mensaje = "Ejecución detenida de forma segura"
            } else if !medicionValida {
                self?.mensaje = "No se pudo verificar el espacio del volumen"
            } else if libreDespues >= opciones.objetivo {
                self?.mensaje = "Meta de espacio libre alcanzada"
            } else if opciones.mantenimientoDirecto {
                self?.mensaje = "Faltan \(Formato.bytes(opciones.objetivo - libreDespues)) para la meta"
            } else if control.parada == .objetivo {
                self?.mensaje = "La meta se alcanzó temporalmente"
            } else {
                self?.mensaje = "«Liberar al máximo» completado"
            }
            self?.detalle = medicionValida ? "Cambio del espacio libre en disco · \(signo)\(Formato.bytes(abs(liberadoReal)))." : "Cambio de espacio sin verificar."
            revision?.finalizar(cargo: evidenciasCargo, brave: rutasBrave, parada: control.parada,
                                autorizacionCancelada: autorizacionCancelada, administradorPendiente: administradorPendiente,
                                metaPerdida: metaPerdida)
            self?.resumen = ResumenEjecucionMaximo(
                libreAntes: libreAntes,
                libreDespues: libreDespues,
                liberadoReal: liberadoReal,
                fases: fases,
                appsReabiertas: appsReabiertas,
                appsNoCerradas: appsNoCerradas,
                notasRebote: notasRebote,
                detenido: fueDetenido,
                archivoSIGA: resultadoSIGA,
                objetivo: opciones.objetivo,
                paradaPorObjetivo: control.parada == .objetivo,
                medicionValida: medicionValida, revision: revision
            )
            self?.enMarcha = false
            self?.deteniendo = false
        }
    }

    // MARK: - Reapertura segura de apps cerradas en Fase 1

    /// Conservar las instancias para comprobar que siguen abiertas tras estabilizar APFS.
    private static func reabrirApps(_ apps: [(nombre: String, url: URL)]) async
        -> [(nombre: String, app: NSRunningApplication)] {
        var reabiertas: [(nombre: String, app: NSRunningApplication)] = []
        var vistas = Set<String>()
        for app in apps where vistas.insert(app.url.path).inserted {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            let instancia = await withCheckedContinuation { (cont: CheckedContinuation<NSRunningApplication?, Never>) in
                NSWorkspace.shared.openApplication(at: app.url, configuration: config) { abierta, error in
                    cont.resume(returning: error == nil ? abierta : nil)
                }
            }
            if let instancia, instancia.bundleURL?.standardizedFileURL == app.url.standardizedFileURL {
                reabiertas.append((app.nombre, instancia))
            }
        }
        return reabiertas
    }

    /// Respaldo no-async para `defer` si la tarea se cancelara abruptamente antes de alcanzar la Fase 7.
    private static func reabrirAppsSinEsperar(_ apps: [(nombre: String, url: URL)]) {
        var vistas = Set<String>()
        for app in apps where vistas.insert(app.url.path).inserted {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: app.url, configuration: config) { _, _ in }
        }
    }
}
