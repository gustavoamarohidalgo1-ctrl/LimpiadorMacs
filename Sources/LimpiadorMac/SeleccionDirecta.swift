import Foundation

/// Solo vive en la hoja inicial. Todo lo permitido parte marcado, sin heredar
/// preferencias de otra pasada. Los vetos previos del análisis tienen prioridad.
struct SeleccionDirecta: Sendable, Equatable {
    var excluidos = Set<UUID>()
    /// Lo que quedó fuera sin que nadie lo desmarcara, porque comparte una ruta con algo desmarcado
    /// o ya no ahorra. Tampoco se toca, pero no impide las demás filas que siguen marcadas.
    var descartados = Set<UUID>()
    var appsExcluidas = Set<String>()
    var modulos = true
    var brave = true
    var sistema = true
    var contenedores = true
    var spotlight = true
    var recursos = true
    var protegidos = true
    var registros = true
    var webExcluidas = Set<String>()

    func admiteWeb(_ lote: CompresionWebMaximo.Lote) -> Bool {
        brave && !appsExcluidas.contains("com.brave.browser") && !webExcluidas.contains(lote.id)
    }

    var hayRevisiones: Bool {
        modulos || brave || sistema || contenedores || spotlight || recursos || protegidos || registros
    }

    func omite(_ id: UUID) -> Bool { excluidos.contains(id) || descartados.contains(id) }

    func aplicar(a inventario: [Elemento]) -> [Elemento] {
        guard !excluidos.isEmpty || !descartados.isEmpty else { return inventario }
        return inventario.map { elemento in
            guard omite(elemento.id) else { return elemento }
            var fuera = elemento
            fuera.seleccionado = false
            if excluidos.contains(elemento.id) {
                fuera.desmarcadoAMano = true
                fuera.vetoDe = []
            } else {
                fuera.marcable = false
            }
            return fuera
        }
    }
}

/// Misma selección para el encabezado, el cierre de apps y el ejecutor.
/// Una casilla nunca amplía el inventario ni permite una acción prohibida.
struct PreparacionDirecta {
    let original: RevisionDirecta
    private let visibles: [Elemento]
    private let inventario: [Elemento]
    private let indice: Indice?
    private let sesion: CierresDeSesion
    private let deficit: Int64
    private let gradle: BloqueoDeGradle?
    private let admitidos: Set<UUID>
    let perdidas: [PerdidasMaximo.Perdida]
    /// No se ofrecen porque no se pudo ver qué guardan. La vista previa lo explica.
    let sinComprobar: [PerdidasMaximo.Perdida]
    private(set) var seleccion = SeleccionDirecta()
    private(set) var lote: LoteMaximo
    private(set) var revision: RevisionDirecta
    private(set) var activos: Set<UUID>
    var hayTareas: Bool {
        var s = seleccion
        s.brave = original.web.contains(where: seleccion.admiteWeb)
        return !activos.isEmpty || !lote.apps.isEmpty || s.hayRevisiones
    }

    init(visibles: [Elemento], inventario: [Elemento], indice: Indice?, sesion: CierresDeSesion, deficit: Int64,
         web: [CompresionWebMaximo.Lote] = [], perdidas: [PerdidasMaximo.Perdida] = [], gradle: BloqueoDeGradle? = nil) {
        self.visibles = visibles
        self.perdidas = perdidas.filter(\.seSabeQueGuarda)
        sinComprobar = perdidas.filter { !$0.seSabeQueGuarda }
        self.inventario = inventario
        self.indice = indice
        self.sesion = sesion
        self.deficit = deficit
        self.gradle = gradle
        admitidos = Set(visibles.filter(MaximoDirecto.admite).map(\.id))
        lote = MaximoDirecto.lote(visibles: visibles, indice: indice, sesion: sesion, deficit: deficit, admitidos: admitidos,
                                  gradle: gradle)
        original = RevisionDirecta(lote: lote, fuentes: AlternativasMaximo.fuentesPrevistas(inventario, indice: indice),
                                   web: web, perdidas: self.perdidas)
        revision = original
        activos = Set(original.filas.map(\.id))
    }

    mutating func actualizar(_ nueva: SeleccionDirecta) {
        seleccion = nueva
        let permitidos = Set(original.filas.map(\.id))
        let elementos = nueva.aplicar(a: visibles).map { el -> Elemento in
            guard !permitidos.contains(el.id) else { return el }
            var fuera = el
            fuera.marcable = false
            return fuera
        }
        lote = MaximoDirecto.lote(visibles: elementos, indice: indice, sesion: sesion,
                                   deficit: deficit, appsExcluidas: nueva.appsExcluidas, admitidos: admitidos, gradle: gradle)
        let fuentes = AlternativasMaximo.fuentesPrevistas(nueva.aplicar(a: inventario), indice: indice)
        revision = RevisionDirecta(lote: lote, fuentes: fuentes.filter { permitidos.contains($0.id) }, web: original.web,
                                   perdidas: perdidas.filter { !nueva.excluidos.contains($0.id) })
        activos = Set(revision.filas.map(\.id))
        revision.anotarExclusiones(de: original, seleccion: seleccion)
    }

    /// Encabeza la lista mientras quede marcado algo que no se puede recuperar.
    var advertencia: String? {
        let versiones = original.filas.filter { $0.accion == .version && activos.contains($0.id) }
            .map { "la " + $0.nombre.prefix(1).lowercased() + $0.nombre.dropFirst() }
        let marcadas = versiones + perdidas.filter { activos.contains($0.id) }.map(\.resumen)
        guard !marcadas.isEmpty else { return nil }
        return "Si al final falta espacio, esto se borra para siempre: \(Formato.lista(marcadas)). Desmarca abajo lo que quieras conservar."
    }

    func opciones(informe: DatosDelSistema.Informe?, objetivo: Int64) -> OpcionesMaximo {
        var opciones = MaximoDirecto.opciones(lote: lote, informe: informe, objetivo: objetivo)
        opciones.seleccionDirecta = seleccion
        opciones.perdidas = perdidas.filter { activos.contains($0.id) }
        // Lo que quedó fuera también debe llegar a la nueva búsqueda tras el cierre. Al excluir el
        // cierre de una app, su caché cuenta como desmarcada.
        let fuera = Set(original.filas.map(\.id)).subtracting(activos)
        let deApps = Set(original.apps.filter { seleccion.appsExcluidas.contains($0.id) }.flatMap(\.elementos))
        opciones.seleccionDirecta.excluidos.formUnion(fuera.intersection(deApps))
        opciones.seleccionDirecta.descartados = fuera.subtracting(opciones.seleccionDirecta.excluidos)
        if !seleccion.sistema { opciones.bytesFSPurgeableU3 = 0 }
        if !seleccion.contenedores { opciones.bytesContenedoresU3 = 0 }
        if !seleccion.spotlight { opciones.modoSpotlight = .noTocar }
        return opciones
    }
}
