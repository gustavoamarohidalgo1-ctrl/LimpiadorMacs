import AppKit
import SwiftUI

/// Se crea exclusivamente al pulsar «Liberar al máximo». No se persiste entre ejecuciones.
struct SolicitudMaximo: Identifiable {
    let id = UUID()
    /// Queda fijada al pulsar, antes de que el escaneo pueda tardar varios segundos.
    let abiertas: [pid_t: PermisoCierreSesion.Identidad]

    @MainActor static func capturar() -> [pid_t: PermisoCierreSesion.Identidad] {
        var resultado: [pid_t: PermisoCierreSesion.Identidad] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated
            && (app.activationPolicy == .regular || app.activationPolicy == .accessory) {
            guard let id = app.bundleIdentifier?.lowercased(), !CierreDeApps.nunca.contains(id),
                  app.processIdentifier != getpid(), let identidad = PermisoCierreSesion.Identidad.leer(app.processIdentifier),
                  identidad.propietario == getuid() else { continue }
            resultado[app.processIdentifier] = identidad
        }
        return resultado
    }

    let objetivo: Int64
    let disco: LecturaDiscoMaximo?
}

extension Almacen {
    var puedeIniciarMaximo: Bool {
        !ocupado && !mostrarMaximo && !mostrarConfirmacion && solicitudMaximo == nil && resultado == nil
    }

    /// La barra reutiliza el análisis, con sus exclusiones. El menú también
    /// permite iniciar la misma pasada desde la pantalla de bienvenida.
    func iniciarMaximoDirecto() {
        guard puedeIniciarMaximo, NSApp?.mainWindow?.attachedSheet == nil else { return }
        OrquestadorMaximo.compartido.limpiarResumen()
        let peticion = SolicitudMaximo(abiertas: SolicitudMaximo.capturar(), objetivo: MaximoDirecto.meta,
                                       disco: LecturaDiscoMaximo.actual())
        if necesitaRenovarMaximo || seCerroAlguna(peticion.abiertas), let disco = peticion.disco, disco.libre < peticion.objetivo {
            analizar(conservando: inventarioDirecto.filter(\.desmarcadoAMano),
                     marcados: elementos.filter { $0.seleccionado && !$0.recomendado })
        }
        solicitudMaximo = peticion
    }

    func configurarMaximo() {
        guard puedeIniciarMaximo, NSApp?.mainWindow?.attachedSheet == nil else { return }
        OrquestadorMaximo.compartido.limpiarResumen()
        if !analizado { analizar() }
        mostrarMaximo = true
    }
}

enum MaximoDirecto {
    /// El selector de la hoja personalizada no cambia el objetivo del botón.
    static let meta: Int64 = 200_000_000_000

    /// La nueva lectura crea identificadores distintos. Trasladar los vetos
    /// por ruta y conservar también los que no reaparecieron en el índice.
    static func conservar(_ anteriores: [Elemento], en nuevos: [Elemento]) -> (actuales: [Elemento], ausentes: [Elemento]) {
        let vetos = anteriores.filter(\.desmarcadoAMano)
        let raices = Set(vetos.flatMap(\.rutasVetadas))
        let reservas = ReservasMaximo(raices: Array(raices))
        func dentro(_ ruta: String) -> Bool {
            var actual = ruta
            while actual.count > 1 {
                if raices.contains(actual) { return true }
                actual = Rutas.padre(actual)
            }
            return false
        }
        var presentes = Set<String>()
        let actuales = nuevos.map { elemento -> Elemento in
            guard elemento.rutas.contains(where: { reservas.afecta($0.path) }) else { return elemento }
            // Lo que se acaba de desmarcar entero ya protege todas sus rutas.
            guard !elemento.desmarcadoAMano || !elemento.vetoDe.isEmpty else {
                presentes.formUnion(elemento.rutas.map(\.path))
                return elemento
            }
            var excluido = elemento
            excluido.seleccionado = false
            excluido.desmarcadoAMano = true
            // Si también tiene rutas ajenas a la decisión, el veto sigue siendo solo de las originales.
            if !elemento.rutas.allSatisfy({ dentro($0.path) }) {
                excluido.vetoDe = raices.filter(ReservasMaximo(raices: elemento.rutas.map(\.path)).afecta).sorted()
            }
            presentes.formUnion(elemento.rutas.map(\.path))
            return excluido
        }
        // Primero lo que se desmarcó de verdad. Lo demás solo si nadie más lleva ese veto.
        var ausentes = [Elemento]()
        for veto in vetos.filter(\.vetoDe.isEmpty) + vetos.filter({ !$0.vetoDe.isEmpty })
        where veto.rutasVetadas.contains(where: { !presentes.contains($0) }) {
            ausentes.append(veto)
            presentes.formUnion(veto.rutasVetadas)
        }
        return (actuales, ausentes)
    }

    /// Las exclusiones anteriores, sin las de las filas que se volvieron a marcar mientras se renovaba el análisis.
    /// Otra fila sobre la misma carpeta no las retira.
    static func vigentes(_ exclusiones: [Elemento], marcadas: [Elemento]) -> [Elemento] {
        exclusiones.filter { veto in
            // Una carpeta que ya no existe no puede estar en la fila nueva.
            let vetadas = Set(veto.rutasVetadas), siguen = vetadas.filter { Rutas.existe($0) }
            return !marcadas.contains { el in
                let suyas = Set(el.rutas.map(\.path))
                return el.accion == veto.accion && siguen.isSubset(of: suyas) && !vetadas.isDisjoint(with: suyas)
            }
        }
    }

    /// Lo que se marcó a mano para «Limpiar» no se pierde porque el botón renueve el análisis.
    /// Vuelve solo si la fila propone lo mismo, sobre las mismas rutas y sin más riesgo.
    static func recuperarMarcas(_ anteriores: [Elemento], en nuevos: [Elemento], visible: (Elemento) -> Bool) -> [Elemento] {
        let marcas = Dictionary(grouping: anteriores) { Set($0.rutas.map(\.path)) }
        return nuevos.map { elemento in
            guard !elemento.seleccionado, !elemento.desmarcadoAMano, visible(elemento),
                  marcas[Set(elemento.rutas.map(\.path))]?.contains(where: {
                      $0.accion == elemento.accion && elemento.riesgo <= $0.riesgo
                  }) == true else { return elemento }
            var marcado = elemento
            marcado.seleccionado = true
            return marcado
        }
    }

    /// El perfil directo no hereda selecciones manuales. Las decisiones de conservar
    /// se mantienen, incluso cuando corresponden a otra regla sobre el mismo árbol.
    static func admite(_ el: Elemento) -> Bool {
        // Lo que vuelve a instalarse o a compilarse tiene sus propias comprobaciones.
        let regenerable = AmpliacionDirecta.contenidoRegenerable(el)
        guard el.riesgo == .seguro, el.marcable, !el.desmarcadoAMano,
              el.categoria != .apps, el.playwright == nil, el.oportunidad == nil,
              !el.rutas.contains(where: BorradoVerificado.dentroDeAplicacion),
              !el.requiereReposoMaximo, !el.retiraEntornoPrincipal, regenerable || !el.retiraDependenciasNode,
              regenerable || !el.contenido.esPersonal, !el.enPapeleraMaximo, el.imagenMontada == nil,
              el.nivel == .normal || el.nivel == .maximo else { return false }
        switch el.accion {
        case .comprimir(let c):
            // Las herramientas y los binarios instalados también se conservan
            // cuando una optimización no cambiaría su contenido lógico.
            guard let local = c.localMaximo, c == local.compresion,
                  el.prevision != nil, el.rutas.map(\.path) == c.raices else { return false }
            switch local.tipo {
            case .openCode, .cargo, .indiceCargo: return true
            case .gemini, .tecla: return false
            }
        case .borrarSueltos:
            return !el.inventarioSueltos.isEmpty
        case .borrar:
            guard !el.rutas.isEmpty, el.categoria != .papelera else { return false }
            if CacheElectronAPFS.esCache(el) { return AmpliacionDirecta.esElectron(el) }
            if el.huellaPrueba != nil || el.rutas.contains(where: ResiduosPruebas.afecta) {
                return ResiduosPruebas.reconoce(el)
            }
            if el.huellaNode != nil || el.rutas.contains(where: CacheNodeMaximo.afecta) {
                return CacheNodeMaximo.reconoce(el)
            }
            if CachesGraficas.reconoce(el) || DescargasCargo.reconoce(el) || DescargasInterrumpidas.reconoce(el) { return true }
            if el.rutas.contains(where: CachesGraficas.afecta) { return false }
            if CachesMaximo200.reconoce(el) || ModulosClang.esGrupo(el) || CacheBun.reconoce(el)
                || el.nombre == CargoVerificado.nombre { return true }
            if el.nombre == ArchivosMaximo.nombreCache { return true }
            if CachesSelectivas.reconoce(el) || AmpliacionDirecta.admite(el) || CacheTrasCierre.reconoce(el) { return true }
            return CacheAplicacionesMaximo.admite(el)
        default:
            return false
        }
    }

    /// No se anuncia lo que la comprobación final conservaría siempre.
    static func presentables(_ visibles: [Elemento], cancelado: () -> Bool = { false }) -> [Elemento] {
        let verificados = Set(visibles.filter(AmpliacionDirecta.esInstalador).map { $0.rutas[0].path })
        return visibles.filter { !(AmpliacionDirecta.soloDudaDelNombre($0) && verificados.contains($0.rutas[0].path)) }.map { el in
            guard admite(el) else { return el }
            if let vale = AmpliacionDirecta.sinReparos(el, cancelado: cancelado) { return vale }
            var fuera = el
            fuera.marcable = false
            return fuera
        }
    }

    static func cacheConocida(_ url: URL) -> Bool {
        CacheAplicacionesMaximo.cacheConocida(url)
    }

    /// `admitidos` son las filas que ya pasaron `admite` al preparar la hoja. Desde entonces
    /// una casilla solo puede dejar fuera, nunca añadir. `gradle` es el que está abierto sin compilar nada:
    /// se detiene solo si alguna de sus cachés sigue marcada.
    static func lote(visibles: [Elemento], indice: Indice?, sesion: CierresDeSesion, deficit: Int64,
                     appsExcluidas: Set<String> = [], admitidos: Set<UUID>? = nil, gradle: BloqueoDeGradle? = nil) -> LoteMaximo {
        // El veto de usuario también protege la fuente de una clonación. Las copias
        // exigidas por la propia operación no vetan la lectura de su original.
        let reservas = ReservasMaximo(raices: visibles.flatMap(\.rutasVetadas))
        var permitidos = visibles.filter { el in
            let vale = admitidos.map { $0.contains(el.id) && el.marcable && !el.desmarcadoAMano } ?? admite(el)
            return vale && !reservas.interfiereConArchivo(el)
        }
        // La descarga entera de Bun ya incluye sus paquetes. Nunca las dos a la vez.
        if permitidos.contains(where: AmpliacionDirecta.esBunCompleta) { permitidos.removeAll(where: CacheBun.esPaquete) }
        let ids = Set(permitidos.map(\.id))
        // La sesión ya está restringida a las instancias abiertas al pulsar.
        // El cierre de una app nunca implica detener procesos sueltos de proyecto.
        let propuesta = CierresDeSesion(activas: sesion.activas, global: true)
        // Mantener el inventario completo para reservar carpetas de revisión.
        let inventario = visibles.map { original -> Elemento in
            var e = original
            if !ids.contains(e.id) { e.marcable = false }
            return e
        }
        return LoteMaximo(plan: .calcular(permitidos), visibles: inventario, indice: indice,
            bloqueos: [], bloqueoGradle: gradle, saltadas: appsExcluidas, propuesta: propuesta,
            cerrarApps: true, detenerGradle: true, comprimir: true, coste: true, manual: false,
            // Si una estimación de compresión falla, conservar el resto de alternativas.
            // El ejecutor detiene la pasada basándose en los bytes libres medidos.
            conservarInstalaciones: true, deficit: deficit > 0 ? nil : 0, soloAppsConAcciones: false,
            dependencias: true)
    }

    static func opciones(lote: LoteMaximo, informe: DatosDelSistema.Informe?, objetivo: Int64) -> OpcionesMaximo {
        let pd = informe?.purgableDetalle
        let fs = max(0, pd?.fspurgeable ?? 0)
        let contenedores = max(0, pd?.appContainers ?? 0)
        let spotlight = max(0, pd?.spotlightUrgencia3 ?? 0)
        return OpcionesMaximo(elementosUsuario: lote.usuario, appsACerrar: lote.apps, nivelesApps: [.normal, .maximo],
            bloqueoGradle: lote.gradle, activarEscudoBrave: false,
            purgarMobileAssetU4: false, bytesMobileAssetU4: 0, purgarFSPurgeableU3: fs > 0 || contenedores > 0,
            bytesFSPurgeableU3: fs, bytesContenedoresU3: contenedores,
            modoSpotlight: spotlight > 0 ? .conservadorU3 : .noTocar, bytesSpotlightU3: spotlight, bytesSpotlightU4: 0,
            reconstruirCoreSpotlight: false, accionesRoot: [], limpiarServiciosHuerfanos: false,
            optimizarAppsRoot: false, optimizarCLT: false, desactivarSleepimage: false,
            appsAprobadas: [], conservarInstalaciones: true,
            objetivo: objetivo, cierresDeSesion: lote.sesion, cierreDirecto: true, mantenimientoDirecto: true)
    }
}

/// Solo el reloj de la propia hoja visible puede autorizar el inicio automático.
private struct VentanaDeRevision: NSViewRepresentable {
    final class Referencia {
        weak var vista: NSView?
        @MainActor var visible: Bool {
            guard let vista, !vista.isHiddenOrHasHiddenAncestor, let ventana = vista.window else { return false }
            return NSApp.isActive && ventana.isKeyWindow && ventana.occlusionState.contains(.visible)
        }
    }
    let referencia: Referencia
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        referencia.vista = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { referencia.vista = nsView }
}

struct HojaDirectaMaximo: View {
    let solicitud: SolicitudMaximo
    @EnvironmentObject private var almacen: Almacen
    @ObservedObject private var sistema = EstadoSistema.compartido
    @Environment(\.dismiss) private var cerrar
    @EstadoVista private var iniciado = false
    @EstadoVista private var espera = EsperaDeRevision()
    @EstadoVista private var previa: PreparacionDirecta?
    @EstadoVista private var libreInicial: Int64 = 0
    private var cancelado: Bool { espera.cancelada }
    @EstadoVista private var mostrarFlujo = false
    @EstadoVista private var motivo: String?
    @EstadoVista private var ventana = VentanaDeRevision.Referencia()

    var body: some View {
        VStack(spacing: 0) {
            if mostrarFlujo {
                HojaMaximo()
            } else if let previa, motivo == nil {
                VistaPreviaDirecta(preparacion: previa, libre: libreInicial, meta: solicitud.objetivo,
                                   seleccion: Binding(get: { self.previa?.seleccion ?? previa.seleccion }, set: {
                                       self.previa?.actualizar($0)
                                       espera.reiniciarPlazo()
                                   }), espera: $espera, cancelar: cancelar)
                    .background(VentanaDeRevision(referencia: ventana))
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Liberar al máximo", systemImage: "bolt.fill").font(.title2.weight(.semibold))
                    if let motivo {
                        Text(motivo).fixedSize(horizontal: false, vertical: true)
                    } else {
                        let avance = almacen.analizando ? min(1, max(0, almacen.estado.fraccion)) : nil
                        ProgressView(value: avance)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .frame(height: 6)
                        Text(almacen.analizando ? almacen.estado.mensaje : "Comprobando el disco y los archivos en uso…")
                        Text("Cierre forzoso de apps sin confirmación. Meta de \(Formato.bytes(solicitud.objetivo)).")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button(motivo == nil ? "Cancelar limpieza" : "Cerrar", action: cancelar)
                            .keyboardShortcut(.cancelAction)
                    }
                }.padding(24).frame(width: 540).interactiveDismissDisabled(motivo == nil)
            }
        }
        .task { await iniciarUnaVez() }
    }

    private func cancelar() {
        espera.cancelar()
        cerrar()
    }

    @MainActor private func iniciarUnaVez() async {
        guard !iniciado, !cancelado else { return }
        iniciado = true
        guard let disco = solicitud.disco else {
            motivo = "No se pudo verificar el disco interno. Se conservaron todos los archivos."
            return
        }
        if disco.libre < solicitud.objetivo {
            while almacen.analizando || sistema.midiendo || sistema.midiendoRoot || almacen.comprobando {
                guard !cancelado, !Task.isCancelled else { return }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !cancelado, !Task.isCancelled, almacen.analizado, !almacen.ocupado else {
                motivo = "No se completó el análisis. No se inició la limpieza."
                return
            }
            almacen.comprobarAppsAbiertas()
            while almacen.comprobando {
                guard !cancelado, !Task.isCancelled else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard almacen.capturaFiable else {
                motivo = "No se pudo comprobar qué aplicaciones están usando los archivos. Se canceló la limpieza."
                return
            }
        }
        guard !Task.isCancelled, !cancelado else { return }
        guard let libre = disco.comparable(LecturaDiscoMaximo.actual()), !almacen.ocupado else {
            motivo = "El disco cambió o hay otra tarea en curso. Se canceló la limpieza."
            return
        }
        if libre >= solicitud.objetivo {
            motivo = "El disco ya alcanzó la meta de \(Formato.bytes(solicitud.objetivo)). Hay \(Formato.bytes(libre)) libres. No se hizo ninguna limpieza."
            return
        }
        guard disco.libre < solicitud.objetivo else {
            motivo = "El espacio cambió desde el inicio. Se conservaron todos los archivos."
            return
        }
        var sesion = almacen.cierresDeSesion
        sesion.activas.removeAll { !$0.estabaAbierta(en: solicitud.abiertas) }
        let inventario = almacen.inventarioDirecto
        let indice = almacen.indice
        let analizados = almacen.visibles + almacen.exclusionesAusentes
        let cierres = sesion, gradle = almacen.bloqueoGradle, deficit = solicitud.objetivo - libre
        let tarea = Task.detached(priority: .userInitiated) { () -> PreparacionDirecta? in
            let web = CompresionWebMaximo.preparar(inventario: inventario, cancelado: { Task.isCancelled })
            let extras = Task.isCancelled ? [] : Escaner.adicionalesDirectos(
                inventario: inventario, indice: indice, procesos: Procesos.capturar())
            let perdidas = Task.isCancelled ? [] : PerdidasMaximo.previstas(inventario: inventario)
            let visibles = MaximoDirecto.presentables(analizados + extras, cancelado: { Task.isCancelled })
            guard !Task.isCancelled else { return nil }
            return PreparacionDirecta(visibles: visibles, inventario: inventario + extras, indice: indice,
                                      sesion: cierres, deficit: deficit, web: web, perdidas: perdidas, gradle: gradle)
        }
        let preparada = await withTaskCancellationHandler { await tarea.value } onCancel: { tarea.cancel() }
        guard !Task.isCancelled, !cancelado, let preparada else { return }
        libreInicial = libre
        previa = preparada
        if preparada.advertencia != nil { espera.ampliar(a: 25) }
        while !espera.lista {
            guard !cancelado, !Task.isCancelled else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if previa?.hayTareas == true { espera.avanzar(visible: ventana.visible) }
        }
        guard !cancelado, !Task.isCancelled, let elegida = previa, elegida.hayTareas else { return }
        // Nunca recalcular una selección más amplia después de enseñarla.
        guard !almacen.ocupado, almacen.analizado,
              inventario.elementsEqual(almacen.inventarioDirecto, by: {
                  $0.id == $1.id && $0.desmarcadoAMano == $1.desmarcadoAMano && $0.rutas == $1.rutas
              }), let ahora = disco.comparable(.actual()) else {
            motivo = "Cambió el inventario o el volumen. Vuelve a analizar. No se inició la limpieza."
            return
        }
        guard ahora < solicitud.objetivo else {
            motivo = "Ya hay \(Formato.bytes(ahora)) libres. Se alcanzó la meta sin iniciar la limpieza."
            return
        }
        let opciones = elegida.opciones(informe: sistema.informe, objetivo: solicitud.objetivo)
        OrquestadorMaximo.compartido.ejecutar(opciones, almacen: almacen, previa: elegida.revision)
        previa = nil
        mostrarFlujo = true
    }
}
