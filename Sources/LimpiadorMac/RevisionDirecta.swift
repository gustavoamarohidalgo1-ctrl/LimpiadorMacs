import Foundation

/// El reloj solo avanza mientras se muestra el inventario. Si la interfaz
/// está ocupada no se descuenta de golpe el tiempo que no se pudo revisar.
struct EsperaDeRevision {
    private var plazo = 40
    private var pasos = 40
    private(set) var pausada = false
    private(set) var cancelada = false
    var segundos: Int { (pasos + 3) / 4 }
    var lista: Bool { pasos == 0 && !cancelada }

    mutating func alternarPausa() {
        guard pasos > 0, !cancelada else { return }
        pausada.toggle()
    }

    mutating func reiniciarPlazo() {
        guard !cancelada else { return }
        pasos = plazo
    }

    /// Más tiempo de lectura cuando la lista incluye algo que no se puede recuperar.
    mutating func ampliar(a segundos: Int) {
        guard segundos * 4 > plazo, pasos == plazo else { return }
        plazo = segundos * 4
        reiniciarPlazo()
    }

    mutating func iniciarAhora() {
        guard !cancelada else { return }
        pasos = 0
        pausada = false
    }

    mutating func avanzar(visible: Bool = true) {
        if visible && !pausada && !cancelada && pasos > 0 { pasos -= 1 }
    }

    mutating func cancelar() { cancelada = true }
}

/// Instantánea informativa. Ni la vista previa ni el resumen conceden permisos.
/// Se retienen cadenas y tamaños de esta pasada, nunca el índice del escáner.
struct RevisionDirecta: Sendable {
    enum Accion: Sendable {
        case borrar, comprimir, cargo, version, perdida

        /// Solo se ejecutan al final, si después de todo lo demás sigue faltando espacio.
        var esFinal: Bool { self == .cargo || self == .version || self == .perdida }
    }

    struct Fila: Identifiable, Sendable {
        let id: UUID
        let nombre: String
        let accion: Accion
        let rutas: [String]
        let tamano: Int64
        let previsto: Int64?
        let requiereDescarga: Bool
        let preferenciaDePrueba: Bool
        let alCerrar: Bool
        let adicional: Bool
        /// Bloques que también usan otras rutas. No figuran en el ahorro de la fila.
        let compartido: Int64
        /// Lo que conviene saber antes de dejar la casilla marcada.
        let aviso: String?
        var resultado: EvidenciaMaximo?

        /// `comparte` indica si otra fila de la lista libera los mismos bloques.
        init(_ el: Elemento, previsto: Int64?, alCerrar: Bool = false, deteniendo: Bool = false,
             cargo: Bool = false, version: Bool = false, adicional: Bool = false, comparte: Bool = true) {
            id = el.id
            nombre = el.nombre
            preferenciaDePrueba = el.huellaPrueba != nil
            requiereDescarga = !version && !cargo && !el.accion.comprime && el.huellaPrueba == nil
                && (el.nivel == .maximo || AmpliacionDirecta.esIntermedios(el))
            // Lo comprimido por macOS tampoco se da por recuperable, pero no lo comparte nadie.
            let ajeno = max(0, el.retenido - el.comprimidosSinConfirmar)
            compartido = el.accion == .borrar && !version && !cargo ? ajeno : 0
            let conOtras = "Comparte \(Formato.bytes(ajeno)) con otras filas o con copias que se conservan. De eso solo se recupera lo que retiren todas las que lo usan."
            if version {
                aviso = "Es la copia que dejó una actualización y no se puede recuperar. La versión instalada no cambia."
            } else if AmpliacionDirecta.esDependencias(el) {
                aviso = "Tu código no cambia. Para volver a usar el proyecto hay que instalar los paquetes otra vez, con internet."
                    + (el.soloEnConjuntoAPFS ? " " + conOtras : "")
            } else if !comparte && !el.soloEnConjuntoAPFS && ajeno > 0 && AmpliacionDirecta.esBunCompleta(el) {
                aviso = "Comparte \(Formato.bytes(ajeno)) con copias que se conservan. Ese espacio no se recupera."
            } else if el.soloEnConjuntoAPFS || ajeno > 0 && (AmpliacionDirecta.esBunCompleta(el) || AmpliacionDirecta.esResto(el)) {
                aviso = conOtras
            } else if deteniendo {
                aviso = "Gradle está abierto sin compilar nada. Se detiene antes de borrar y vuelve a arrancar solo al compilar."
            } else {
                aviso = AmpliacionDirecta.esIntermedios(el) ? Escaner.avisoCompilados(el.rutas) : nil
            }
            self.alCerrar = alCerrar
            self.adicional = adicional
            self.previsto = previsto
            if el.accion.comprime {
                accion = .comprimir
                rutas = el.prevision?.archivos.map(\.ruta) ?? el.rutas.map(\.path)
                tamano = el.prevision?.ocupan ?? el.tamano
            } else {
                accion = cargo ? .cargo : version ? .version : .borrar
                rutas = el.inventarioSueltos.isEmpty ? el.rutas.map(\.path) : el.inventarioSueltos.map(\.ruta)
                tamano = el.tamano
            }
        }

        init(_ p: PerdidasMaximo.Perdida) {
            id = p.id
            nombre = p.nombre
            accion = .perdida
            rutas = p.rutas
            tamano = p.tamano
            previsto = nil
            requiereDescarga = false
            preferenciaDePrueba = false
            alCerrar = false
            adicional = false
            compartido = 0
            aviso = p.aviso
        }
    }

    let estimado: Int64
    let compartido: Int64
    let apps: [BloqueoDeApp]
    var cierres: [String] { apps.map(\.nombre) }
    private(set) var filas: [Fila]
    private(set) var rutasBrave: [String] = []
    let web: [CompresionWebMaximo.Lote]
    private(set) var motivosWeb = [String: String]()
    private(set) var cierresRevisados = [BloqueoDeApp]()
    private(set) var estadoCierre = [String: String]()

    init(lote: LoteMaximo, fuentes: [Elemento], web: [CompresionWebMaximo.Lote] = [],
         perdidas: [PerdidasMaximo.Perdida] = []) {
        self.web = web
        estimado = lote.bytesInmediatos
        compartido = lote.bytesAPFS
        apps = lote.apps
        cierresRevisados = apps
        let deGradle = Set(lote.gradle?.elementos ?? [])
        let bloqueados = deGradle.union(lote.apps.flatMap(\.elementos))
        var porID = [UUID: Int64]()
        _ = Totales.sumaSinRepetir(lote.inmediatos, aPapelera: lote.aPapelera) { id, bytes in
            porID[id, default: 0] += bytes
        }
        filas = lote.inmediatos.map {
            Fila($0, previsto: porID[$0.id] ?? 0, alCerrar: bloqueados.contains($0.id),
                 deteniendo: deGradle.contains($0.id), comparte: lote.bytesAPFS > 0)
        }.sorted { ($0.previsto ?? 0) > ($1.previsto ?? 0) }
        filas += fuentes.map { el in
            let version = AlternativasMaximo.esVersion(el)
            return Fila(el, previsto: nil, cargo: !version, version: version)
        }
        filas += perdidas.map(Fila.init)
    }

    mutating func anotarExclusiones(de original: RevisionDirecta, seleccion: SeleccionDirecta) {
        cierresRevisados = original.apps
        for app in original.apps where !apps.contains(where: { $0.id == app.id }) {
            estadoCierre[app.id] = "Desmarcada en la vista previa."
        }
        let activas = Set(filas.map(\.id))
        for var fila in original.filas where !activas.contains(fila.id) {
            let motivo: String
            if seleccion.excluidos.contains(fila.id) {
                motivo = "Desmarcado en la vista previa."
            } else if fila.alCerrar && original.apps.contains(where: {
                seleccion.appsExcluidas.contains($0.id) && $0.elementos.contains(fila.id)
            }) {
                motivo = "Se excluyó el cierre de la aplicación que usa esta ruta."
            } else {
                motivo = "La selección protege una ruta relacionada o ya no permite ahorrar espacio."
            }
            fila.resultado = .init(estado: .omitido, motivo: motivo, rutas: [], bytes: 0)
            filas.append(fila)
        }
    }

    /// La vista previa deja fuera rutas que la fila del análisis todavía tiene. Tras cerrar la app tampoco se tocan.
    func soloAnunciadas(_ lista: [Elemento]) -> [Elemento] {
        let rutas = Dictionary(filas.map { ($0.id, Set($0.rutas)) }, uniquingKeysWith: { a, _ in a })
        return lista.map { original in
            guard let suyas = rutas[original.id] else { return original }
            var el = original
            el.quedarse { suyas.contains($0.path) }
            return el
        }
    }

    mutating func registrarCierres(_ balance: CierreConjuntoMaximo.Balance, enviados: CierreConjuntoMaximo.Cierres) {
        for app in apps {
            if enviados.ausentes.contains(app.id) { estadoCierre[app.id] = "Ya estaba cerrada." }
            else if balance.cerradas.contains(where: { $0.id == app.id }) { estadoCierre[app.id] = "Cierre confirmado." }
            else if enviados.enviados[app.id] != nil { estadoCierre[app.id] = "Cierre solicitado, salida sin confirmar." }
            else { estadoCierre[app.id] = "Instancia no verificable, cierre interrumpido o fallido." }
        }
    }

    mutating func registrarWeb(_ resultado: CompresionWebMaximo.Resultado, seleccion: SeleccionDirecta,
                              parada: ControlMetaMaximo.Parada?) {
        let cambiadas = Set(resultado.rutas)
        for lote in web {
            for ruta in lote.rutas where !cambiadas.contains(ruta) {
                if !seleccion.admiteWeb(lote) {
                    motivosWeb[ruta] = "Se excluyó la compresión o el cierre de Brave."
                } else {
                    motivosWeb[ruta] = parada?.detalle ?? resultado.motivos[ruta]
                        ?? (resultado.detalle.isEmpty ? "No se pudo verificar la caché." : resultado.detalle)
                }
            }
        }
    }

    mutating func incorporar(_ nuevos: [Elemento]) {
        var ids = Set(filas.map(\.id))
        for el in nuevos where ids.insert(el.id).inserted {
            filas.append(Fila(el, previsto: nil, adicional: true))
        }
    }

    /// No usar un éxito del grupo ni el nombre (puede repetirse) para inferir
    /// el resultado individual. Tras un cierre puede quedar solo parte de una raíz.
    mutating func conciliar(lote: [Elemento], evidencias: [UUID: EvidenciaMaximo],
                            parada: ControlMetaMaximo.Parada?) {
        let ejecutables = Set(lote.map(\.id)), reducidas = Set(lote.filter(CacheTrasCierre.reconoce).map(\.id))
        for i in filas.indices where !filas[i].accion.esFinal && filas[i].resultado == nil {
            let fila = filas[i]
            if let dato = evidencias[fila.id] {
                if fila.alCerrar || reducidas.contains(fila.id), dato.estado == .eliminado, Set(dato.rutas) != Set(fila.rutas) {
                    filas[i].resultado = .init(estado: .parcial,
                        motivo: "La caché cambió al cerrar la app. Solo se retiraron las entradas verificadas.",
                        rutas: dato.rutas, bytes: dato.bytes)
                } else {
                    filas[i].resultado = dato
                }
                continue
            }
            let causa: String
            if let parada { causa = parada.detalle }
            else if !ejecutables.contains(fila.id) {
                causa = fila.alCerrar
                    ? "No se pudo confirmar el cierre o que la caché siguiera disponible y sin uso."
                    : "No se pudo verificar el uso o el ahorro al volver a comprobar la ruta."
            } else {
                causa = "No se recibió confirmación de cambios para este elemento."
            }
            filas[i].resultado = .init(estado: .omitido, motivo: causa, rutas: [], bytes: 0)
        }
    }

    mutating func finalizar(cargo: [UUID: EvidenciaMaximo], brave: [String], parada: ControlMetaMaximo.Parada?,
                            autorizacionCancelada: Bool, administradorPendiente: Bool = false, metaPerdida: Bool = false) {
        rutasBrave = brave
        for app in apps where estadoCierre[app.id] == nil {
            estadoCierre[app.id] = parada?.detalle ?? "No se pudo confirmar la identidad de la aplicación."
        }
        for i in filas.indices where filas[i].accion.esFinal && filas[i].resultado == nil {
            let sinLlegar = filas[i].accion == .cargo ? "No se pudo completar la verificación de esta copia."
                : administradorPendiente ? "No se completó el mantenimiento de administrador. Se conserva."
                : metaPerdida ? "La meta se alcanzó y después se volvió a perder. Se conserva. Vuelve a pulsar «Liberar al máximo» para seguir."
                : "No se llegó a esta tarea."
            let causa = autorizacionCancelada ? "Se canceló la autorización de macOS." : (parada?.detalle ?? sinLlegar)
            filas[i].resultado = cargo[filas[i].id] ?? .init(estado: .omitido, motivo: causa, rutas: [], bytes: 0)
        }
    }
}
