import Foundation

extension LecturaDiscoMaximo {
    /// Una lectura aislada por encima de la meta no descarta el trabajo pendiente.
    /// Al caer de nuevo, se sigue con la operación que todavía no empezó.
    func libreConfirmado(meta: Int64, leer: () -> Self? = Self.actual,
                         esperar: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Int64? {
        guard meta > 0, let libre = comparable(leer()) else { return nil }
        return libre < meta ? libre : estabilizar(leer: leer, esperar: esperar)
    }
}

/// Un permiso por servicio y urgencia. Una oferta que crece o aparece durante
/// la limpieza necesita un análisis nuevo para ampliar la solicitud.
struct PurgaMaximo: Equatable, Sendable {
    let servicio: DatosDelSistema.ServicioPurga
    let urgencia: Int
    let aprobado: Int64

    var etiqueta: String {
        switch servicio {
        case .mobileAsset: return "MobileAsset U4"
        case .sistema: return "Cachés del sistema U3"
        case .contenedores: return "Contenedores U3"
        case .spotlight: return "Spotlight U\(urgencia)"
        }
    }

    /// Tanto la primera pasada como la final respetan la elección del mismo servicio.
    func permitida(_ seleccion: SeleccionDirecta) -> Bool {
        switch servicio {
        case .sistema: return seleccion.sistema
        case .contenedores: return seleccion.contenedores
        case .spotlight: return seleccion.spotlight
        case .mobileAsset: return seleccion.recursos
        }
    }

    /// Conservar una fila por servicio aunque no llegue a emitirse la solicitud.
    static func preparar(_ servicio: DatosDelSistema.ServicioPurga, urgencia: Int,
                         seleccion: SeleccionDirecta, oferta: DatosDelSistema.OfertaPurga?) -> Revision {
        let trabajo = Self(servicio: servicio, urgencia: urgencia, aprobado: 0)
        guard trabajo.permitida(seleccion) else { return .omitir("Desmarcado en la vista previa.") }
        guard let oferta, oferta.urgencia == urgencia else {
            return .omitir("macOS no devolvió una consulta válida de espacio purgable.")
        }
        guard let bytes = oferta.servicios[servicio] else {
            return .omitir("macOS no informó de este servicio.")
        }
        guard bytes > 0 else { return .omitir("macOS informó de 0 bytes purgables.") }
        return .disponible(bytes)
    }

    static func seleccionadas(_ opciones: OpcionesMaximo) -> [Self] {
        var tareas = [Self]()
        if opciones.purgarMobileAssetU4 {
            tareas.append(Self(servicio: .mobileAsset, urgencia: 4, aprobado: opciones.bytesMobileAssetU4))
        }
        if opciones.purgarFSPurgeableU3 {
            tareas.append(Self(servicio: .sistema, urgencia: 3, aprobado: opciones.bytesFSPurgeableU3))
            tareas.append(Self(servicio: .contenedores, urgencia: 3, aprobado: opciones.bytesContenedoresU3))
        }
        switch opciones.modoSpotlight {
        case .noTocar: break
        case .conservadorU3:
            tareas.append(Self(servicio: .spotlight, urgencia: 3, aprobado: opciones.bytesSpotlightU3))
        case .completoU4:
            tareas.append(Self(servicio: .spotlight, urgencia: 4, aprobado: opciones.bytesSpotlightU4))
        }
        return tareas.filter { $0.aprobado > 0 }
    }

    /// Primera pasada conservadora. La oferta se obtiene
    /// después de los cierres y se comprueba otra vez justo antes de cada petición.
    static func directas(_ oferta: DatosDelSistema.OfertaPurga?) -> [Self] {
        guard let oferta, oferta.urgencia == 3 else { return [] }
        let tipos: [DatosDelSistema.ServicioPurga] = [.sistema, .contenedores, .spotlight]
        return tipos.compactMap { tipo in
            guard let bytes = oferta.servicios[tipo], bytes > 0 else { return nil }
            return Self(servicio: tipo, urgencia: 3, aprobado: bytes)
        }
    }

    enum Revision: Equatable, Sendable {
        case omitir(String)
        case disponible(Int64)

        func solicitud(libre: Int64, meta: Int64) -> Int64 {
            guard case .disponible(let bytes) = self, libre >= 0, meta > libre else { return 0 }
            return min(bytes, meta - libre)
        }
    }

    func revalidar(consultar: (Int) -> DatosDelSistema.OfertaPurga? = DatosDelSistema.consultarPurga,
                   tieneXcode: () -> Bool = { !DatosDelSistema.xcodes().isEmpty }) -> Revision {
        if servicio == .mobileAsset && tieneXcode() {
            return .omitir("Se detectó Xcode y se conserva su documentación.")
        }
        guard let oferta = consultar(urgencia), oferta.urgencia == urgencia,
              let bytes = oferta.servicios[servicio] else {
            return .omitir("macOS no confirmó una medida para este servicio.")
        }
        guard bytes > 0, aprobado > 0 else {
            return .omitir("Ya no hay espacio purgable confirmado.")
        }
        return .disponible(min(aprobado, bytes))
    }

    /// Las solicitudes pueden solaparse y los primeros bloques pueden volver
    /// a ocuparse. La fase se mide una sola vez, incluso con varias respuestas.
    static func cambioNeto(desde inicio: LecturaDiscoMaximo, hasta fin: LecturaDiscoMaximo?) -> Int64? {
        guard let libre = inicio.comparable(fin) else { return nil }
        return max(0, libre - inicio.libre)
    }
}
