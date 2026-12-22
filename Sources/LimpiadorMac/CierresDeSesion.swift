import Foundation

/// Propuesta efímera. Solo la hoja Máximo puede convertirla en una autorización
/// y solo para los procesos y elementos concretos que aparecen al confirmar.
struct CierresDeSesion: Equatable, Sendable {
    var activas: [PermisoCierreSesion] = []
    var proyectos: [BloqueoProyecto] = []
    /// Una captura global incluye también las aplicaciones sin ahorro propio.
    /// Una lista vacía tras una captura fallida nunca autoriza un cierre por nombre.
    var global = false

    static func detectar(_ elementos: [Elemento], _ procesos: Procesos) -> Self {
        guard procesos.fiable else { return Self(global: true) }
        return Self(activas: PermisoCierreSesion.aplicaciones(elementos, procesos),
                    proyectos: CierreProyectoMaximo.bloqueos(elementos, procesos), global: true)
    }

    var vacios: Bool { activas.isEmpty && proyectos.isEmpty }

    var descripcion: String {
        let apps = activas.map { $0.bloqueo.nombre }
        let tareas = proyectos.map { "\($0.descripcion) en \($0.nombre)" }
        return Formato.lista(apps + tareas)
    }

    /// El orden de detección de ventanas puede cambiar entre dos consultas.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.global == rhs.global && Set(lhs.activas) == Set(rhs.activas) && Set(lhs.proyectos) == Set(rhs.proyectos)
    }

    /// No incorporar elementos a partir de una nueva captura tras el cierre.
    /// Si algo volvió a abrirse, excluirlo antes de reevaluar las parejas APFS.
    static func revalidar(_ confirmados: [Elemento], procesos: Procesos, indice: Indice?, proyectos: [[UUID]] = []) -> [Elemento] {
        guard procesos.fiable else { return [] }
        let libres = confirmados.filter {
            !$0.desmarcadoAMano && procesos.quienUsa($0) == nil
        }
        let fuera = LoteMaximo.sinBeneficio(libres, indice, proyectos: proyectos)
        return libres.filter { !fuera.contains($0.id) }
    }
}
