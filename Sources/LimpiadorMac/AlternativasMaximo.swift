import Foundation

/// Último tramo automático del botón. Solo admite copias verificadas de Cargo,
/// servicios concretos de macOS y, en último lugar, los registros de diagnóstico.
/// Las versiones anteriores de un programa se verifican aquí y se retiran con lo que no se recupera.
enum AlternativasMaximo {
    struct Resultado: Sendable {
        var fases: [ResultadoFaseMaximo] = []
        var evidencias: [UUID: EvidenciaMaximo] = [:]
        var volumenPerdido = false
        var autorizacionCancelada = false
        var administradorPendiente = false
        /// Algo pudo quedar sin hacer porque ya no faltaba espacio.
        var metaAlcanzada = false

        mutating func omitir(_ titulo: String, motivo: String, fallo: Bool = false) {
            fases.append(.init(titulo: titulo, icono: "shippingbox", exito: !fallo,
                               omitido: true, liberado: 0, detalle: motivo))
        }
    }

    struct Seguimiento {
        let base: LecturaDiscoMaximo
        let meta: Int64
        var resultado = Resultado()
        var parada = false

        mutating func pendiente(_ lectura: LecturaDiscoMaximo?, cancelado: Bool) -> Int64 {
            guard !parada, !cancelado else { parada = true; return 0 }
            guard let libre = base.comparable(lectura) else {
                resultado.volumenPerdido = true
                parada = true
                return 0
            }
            if libre >= meta {
                resultado.metaAlcanzada = true
                parada = true
                return 0
            }
            return meta - libre
        }

        mutating func registrar(_ titulo: String, _ texto: String, exito: Bool,
                                desde: LecturaDiscoMaximo, hasta: LecturaDiscoMaximo?,
                                acreditar: Bool = true) {
            guard let libre = base.comparable(hasta), base.comparable(desde) != nil else {
                resultado.volumenPerdido = true
                parada = true
                resultado.fases.append(.init(titulo: titulo, icono: "shippingbox", exito: false,
                    omitido: false, liberado: 0, detalle: texto + " No se pudo medir el cambio en el volumen inicial."))
                return
            }
            if libre >= meta {
                resultado.metaAlcanzada = true
                parada = true
            }
            let bytes = exito && acreditar ? max(0, libre - desde.libre) : 0
            resultado.fases.append(.init(titulo: titulo, icono: "shippingbox", exito: exito,
                omitido: false, liberado: bytes, detalle: texto))
        }
    }

    /// Solo fuentes de crates.io que tienen una copia completa verificada en este Mac.
    /// La retirada no alcanza archivos .crate ni configuraciones o registros privados.
    static func fuentesCargo(_ inventario: [Elemento], vetos: ReservasMaximo) -> [Elemento] {
        var vistas = Set<String>()
        return inventario.filter { el in
            guard case .cargo? = el.oportunidad, !el.desmarcadoAMano, el.riesgo == .revisar,
                  !el.requiereReposoMaximo, el.accion == .borrar, el.playwright == nil,
                  !el.contenido.esPersonal, el.categoria == .desarrollo, el.nivel == .nunca,
                  el.rutas.count == 1, let ruta = el.rutas.first?.path,
                  ruta.hasPrefix(Rutas.enHome(".cargo/registry/src").path + "/"),
                  el.copiasExigidas.count == 1, el.copiasExigidas.first?.de == ruta,
                  el.tamano > 0, !vetos.afecta(ruta) else { return false }
            return vistas.insert(ruta).inserted
        }
    }

    /// La vista y la ejecución filtran el mismo inventario. Sin índice no se
    /// pueden descartar solapamientos con otras copias o rutas protegidas.
    static func fuentesPrevistas(_ inventario: [Elemento], indice: Indice?) -> [Elemento] {
        guard let indice else { return [] }
        let vetos = ReservasMaximo(raices: inventario.flatMap(\.rutasVetadas)
            + inventario.flatMap { $0.copiasExigidas.map(\.ruta) } + Array(indice.raicesConRestos))
        return versiones(inventario, vetos: vetos) + fuentesCargo(inventario, vetos: vetos)
    }

    static func esVersion(_ el: Elemento) -> Bool {
        if case .ejecutable? = el.oportunidad { return true }
        return false
    }

    /// La copia que dejó una actualización de Antigravity u OpenCode, cuando la versión
    /// instalada es más nueva y tiene la misma firma.
    private static func versiones(_ inventario: [Elemento], vetos: ReservasMaximo) -> [Elemento] {
        inventario.filter { el in
            esVersion(el) && !el.desmarcadoAMano && el.riesgo == .revisar && el.accion == .borrar && el.nivel == .nunca
                && el.rutas.count == 1 && el.tamano > 0 && !vetos.afecta(el.rutaPrincipal.path)
                && OportunidadesMaximo.esAnterior(el.rutaPrincipal, nombre: el.nombre)
        }
    }

    /// La instalada y la anterior se verifican otra vez justo antes de borrar.
    static func limpiarVersion(_ el: Elemento, cancelado: () -> Bool) -> EvidenciaMaximo {
        let p = Procesos.capturar()
        guard p.fiable, p.abiertos.leidos, OportunidadesMaximo.permite(el, maximo: true, procesos: p) else {
            return .init(estado: .omitido, motivo: "Cambió la copia, la versión instalada o su uso. Se conserva.", rutas: [], bytes: 0)
        }
        do {
            let plan = try BorradoVerificado(el.rutaPrincipal, analizado: el.creadoParaAnalisis, protegerApps: true, cancelado: cancelado)
            try plan.ejecutar(copias: [:], cancelado: cancelado, sigueLibre: {
                let actual = Procesos.capturar()
                return actual.fiable && actual.quienUsa(el) == nil && actual.usando(el.rutaPrincipal.path) == nil
            })
            return .init(estado: .eliminado, motivo: "La versión instalada no cambia.", rutas: [el.rutaPrincipal.path], bytes: el.tamano)
        } catch {
            let fallo = error as? BorradoVerificado.Fallo
            return .init(estado: fallo == nil || fallo == .retirada ? .error : .omitido,
                         motivo: fallo?.rawValue ?? error.localizedDescription, rutas: [], bytes: 0)
        }
    }

    /// Un resultado ausente indica una parada antes de empezar el borrado.
    private static func limpiarFuente(_ el: Elemento, progreso: @Sendable (String) -> Void,
                                      cancelado: () -> Bool, continuar: () -> Bool) -> EvidenciaMaximo? {
        func omitir(_ motivo: String) -> EvidenciaMaximo {
            .init(estado: .omitido, motivo: motivo, rutas: [], bytes: 0)
        }
        let ruta = el.rutaPrincipal.path
        let p = Procesos.capturar()
        guard p.fiable, p.abiertos.leidos else { return omitir("No se pudo comprobar el uso del paquete.") }
        let permite = OportunidadesMaximo.permite(el, maximo: true, procesos: p)
        if !permite, let programa = p.quienUsa(el) ?? p.usando(Rutas.enHome(".cargo/registry").path) {
            return omitir("\(programa) está usando el registro de Cargo.")
        }
        guard el.copiasExigidas.allSatisfy(\.sigueIgual) else { return omitir(BorradoVerificado.Fallo.copia.rawValue) }
        guard permite else { return omitir("No se pudo volver a verificar el paquete con el índice de Cargo.") }
        guard continuar() else { return nil }
        var verificado: BorradoVerificado?
        var copiaCambio = false
        do {
            let plan = try BorradoVerificado(el.rutaPrincipal, analizado: el.creadoParaAnalisis,
                                            protegerApps: true, cancelado: { !continuar() })
            guard continuar() else { return nil }
            verificado = plan
            progreso("Retirando las fuentes duplicadas de Cargo · \(el.rutaPrincipal.lastPathComponent)")
            try plan.ejecutar(copias: [ruta: el.copiasExigidas], cancelado: cancelado, sigueLibre: {
                let actual = Procesos.capturar()
                guard actual.fiable, actual.abiertos.leidos, actual.quienUsa(CargoVerificado.uso) == nil,
                      actual.usando(ruta) == nil else { return false }
                copiaCambio = !el.copiasExigidas.allSatisfy(\.sigueIgual)
                return !copiaCambio && !cancelado()
            })
            return .init(estado: .eliminado, motivo: "Se conservó el archivo .crate verificado.",
                         rutas: [ruta], bytes: el.tamano)
        } catch {
            let fallo = copiaCambio ? BorradoVerificado.Fallo.copia : (error as? BorradoVerificado.Fallo)
            let motivo = fallo?.rawValue ?? error.localizedDescription
            if let n = verificado?.retirados, n > 0 {
                // La raíz sigue presente. No atribuirle el tamaño completo del paquete.
                return .init(estado: .parcial, motivo: "Se retiraron \(n) entradas del paquete. \(motivo)",
                             rutas: [], bytes: 0)
            }
            if fallo == .cancelado { return nil }
            if fallo == .retirada || fallo == nil {
                return .init(estado: .error, motivo: motivo, rutas: [], bytes: 0)
            }
            return omitir(motivo)
        }
    }

    static func purgasFinales(_ oferta: DatosDelSistema.OfertaPurga?) -> [PurgaMaximo] {
        guard let oferta, oferta.urgencia == 4 else { return [] }
        return [DatosDelSistema.ServicioPurga.spotlight, .mobileAsset].compactMap { tipo in
            guard let bytes = oferta.servicios[tipo], bytes > 0 else { return nil }
            return PurgaMaximo(servicio: tipo, urgencia: 4, aprobado: bytes)
        }
    }

    static func admiteRegistros(_ informe: DatosDelSistema.Informe) -> Bool {
        informe.registrosMedibles && (informe.registros?.bytes ?? 0) >= MedicionAdicional.umbralRegistros
    }

    private static let servicios: [DatosDelSistema.ServicioPurga] = [.spotlight, .mobileAsset]
    private static let tituloRegistros = "Registros de diagnóstico de macOS"

    private static func tareas(_ seleccion: SeleccionDirecta) -> [(titulo: String, marcada: Bool)] {
        servicios.map {
            let tarea = PurgaMaximo(servicio: $0, urgencia: 4, aprobado: 0)
            return (tarea.etiqueta, tarea.permitida(seleccion))
        } + [(tituloRegistros, seleccion.registros)]
    }

    /// El resultado de las tareas finales cuando la limpieza termina antes de llegar a ellas.
    static func omitidas(_ seleccion: SeleccionDirecta, motivo: String) -> [ResultadoFaseMaximo] {
        var r = Resultado()
        for tarea in tareas(seleccion) {
            r.omitir(tarea.titulo, motivo: tarea.marcada ? motivo : "Desmarcado en la vista previa.")
        }
        return r.fases
    }

    static func revisar(inventario: [Elemento], indice: Indice?, base: LecturaDiscoMaximo,
                        meta: Int64, cancelacion: Cancelacion, seleccion: SeleccionDirecta = .init(),
                        purgasAutorizadas: Bool = true,
                        progreso: @Sendable (String) -> Void = { _ in }) -> Resultado {
        guard OptimizadorAppsRoot.permiteAdministrador,
              geteuid() != 0, !cancelacion.pedido else { return Resultado() }
        var s = Seguimiento(base: base, meta: meta)
        func comenzar() -> LecturaDiscoMaximo? {
            guard !s.parada, !cancelacion.pedido else { s.parada = true; return nil }
            let lectura = base.libreConfirmado(meta: meta).map { LecturaDiscoMaximo(volumen: base.volumen, libre: $0) }
            return s.pendiente(lectura, cancelado: cancelacion.pedido) > 0 ? lectura : nil
        }
        func estabilizar() -> LecturaDiscoMaximo? {
            base.estabilizar().map { .init(volumen: base.volumen, libre: $0) }
        }
        let fuentes = fuentesPrevistas(inventario, indice: indice).filter { !seleccion.omite($0.id) && !esVersion($0) }
        let consultarPurgas = seleccion.spotlight || seleccion.recursos
        func finalizar() -> Resultado {
            for (titulo, marcado) in tareas(seleccion) where !s.resultado.fases.contains(where: { $0.titulo == titulo }) {
                let motivo: String
                if !marcado { motivo = "Desmarcado en la vista previa." }
                else if s.resultado.volumenPerdido { motivo = ControlMetaMaximo.Parada.volumen.detalle }
                else if cancelacion.pedido { motivo = ControlMetaMaximo.Parada.cancelacion.detalle }
                else if s.parada { motivo = ControlMetaMaximo.Parada.objetivo.detalle }
                else { motivo = "No se confirmó que se pudiera realizar la operación." }
                s.resultado.omitir(titulo, motivo: motivo)
            }
            return s.resultado
        }
        guard !fuentes.isEmpty || consultarPurgas || seleccion.registros,
              s.pendiente(estabilizar(), cancelado: cancelacion.pedido) > 0 else { return finalizar() }
        if !fuentes.isEmpty, let antes = comenzar() {
            var completas = 0, fallos = 0
            for el in fuentes {
                guard comenzar() != nil else { break }
                progreso("Verificando la copia local de Cargo · \(el.rutaPrincipal.lastPathComponent)")
                guard let evidencia = limpiarFuente(el, progreso: progreso, cancelado: { cancelacion.pedido },
                                                    continuar: { comenzar() != nil }) else { break }
                s.resultado.evidencias[el.id] = evidencia
                if evidencia.estado == .eliminado { completas += 1 } else { fallos += 1 }
            }
            let pendientes = fuentes.count - completas - fallos
            s.registrar("Fuentes duplicadas de Cargo",
                        "\(completas) copias retiradas, \(fallos) sin completar, \(pendientes) pendientes. Se conservan los .crate.",
                        exito: fallos == 0 && !cancelacion.pedido, desde: antes, hasta: estabilizar(),
                        acreditar: completas > 0)
        }

        guard comenzar() != nil else { return finalizar() }
        var permiso = purgasAutorizadas
        var oferta: DatosDelSistema.OfertaPurga?
        if consultarPurgas && permiso {
            progreso("Consultando el espacio que macOS puede liberar…")
            oferta = DatosDelSistema.consultarPurga(urgencia: 4)
        }
        for tipo in servicios {
            guard comenzar() != nil else { break }
            let job = PurgaMaximo(servicio: tipo, urgencia: 4, aprobado: oferta?.servicios[tipo] ?? 0)
            if !permiso && job.permitida(seleccion) {
                s.resultado.omitir(job.etiqueta, motivo: "macOS no autorizó la purga del servicio.", fallo: true)
                continue
            }
            if case .omitir(let razon) = PurgaMaximo.preparar(tipo, urgencia: 4, seleccion: seleccion, oferta: oferta) {
                s.resultado.omitir(job.etiqueta, motivo: razon, fallo: job.permitida(seleccion) && oferta == nil)
                continue
            }
            progreso("Comprobando la disponibilidad de \(job.etiqueta)…")
            let revision = job.revalidar()
            guard let actual = comenzar() else { break }
            let bytes = revision.solicitud(libre: actual.libre, meta: meta)
            guard bytes > 0 else {
                if case .omitir(let razon) = revision {
                    s.resultado.omitir(job.etiqueta, motivo: razon)
                }
                continue
            }
            progreso("\(job.etiqueta) · Solicitando a macOS que libere hasta \(Formato.bytes(bytes))…")
            let r = DatosDelSistema.purgarCacheDelete(servicios: [job.servicio.rawValue], urgencia: job.urgencia,
                bytesObjetivo: bytes, timeout: 120, lecturaInicial: actual, cancelado: { cancelacion.pedido })
            if r.bloqueadoPorEntitlement { permiso = false }
            let confirmado = r.ok && !r.bloqueadoPorEntitlement && !cancelacion.pedido
            let informe = "Se solicitaron hasta \(Formato.bytes(bytes)). macOS informó de \(Formato.bytes(r.reportadoPorServicio))."
            s.registrar(job.etiqueta, confirmado ? informe : r.detalle, exito: confirmado, desde: actual,
                        hasta: r.medicionValida ? estabilizar() : nil, acreditar: r.reportadoPorServicio > 0)
        }

        // Usar la misma regla de 500 MB de Datos del sistema, con medición nueva.
        // Nunca reenviar la lista completa del informe (puede contener herramientas).
        guard seleccion.registros, !s.parada, comenzar() != nil else { return finalizar() }
        progreso("Midiendo los registros de diagnóstico de macOS…")
        if let bytes = MedicionAdicional.bytesRegistros(), bytes < MedicionAdicional.umbralRegistros {
            s.resultado.omitir(tituloRegistros, motivo: "Los registros ocupan menos de 500 MB. Se conservaron.")
            return finalizar()
        }
        guard comenzar() != nil else { return finalizar() }
        progreso("Esperando autorización para comprobar el umbral y borrar definitivamente el historial de diagnóstico si corresponde…")
        let r = OptimizadorAppsRoot.lanzarMaximoRootConContrasena(acciones: [],
            serviciosHuerfanos: false, optimizarAppsRoot: false, optimizarCLT: false, desactivarSleepimage: false,
            resumenPrompt: "", appsAprobadas: [], serviciosAprobados: [], objetivo: meta,
            lecturaInicial: base, cancelacion: cancelacion, registrosDirectos: true)
        s.resultado.autorizacionCancelada = r.cancelado
        s.resultado.administradorPendiente = r.sinEmpezar
        if r.paradoPorMeta { s.resultado.metaAlcanzada = true }
        let ok = r.ok && !r.cancelado && r.accionesOk == 1
        s.resultado.fases.append(.init(titulo: tituloRegistros, icono: "shippingbox", exito: r.ok && !r.cancelado,
            omitido: r.accionesOk == 0 && r.accionesFallidas == 0, liberado: ok ? r.liberadoMedido : 0,
            detalle: (r.detalles + r.errores).joined(separator: " · ")))
        return finalizar()
    }
}
