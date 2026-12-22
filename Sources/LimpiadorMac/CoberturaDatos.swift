import Foundation

/// Explica la diferencia entre el volumen Datos y el recorrido ordinario.
/// Describe ocupación. No ofrece acciones ni modifica el lote de Máximo.
struct CoberturaDatos: Sendable {
    struct Parte: Identifiable, Sendable {
        let nombre: String
        let bytes: Int64
        var id: String { nombre }
    }

    let sinRevisar: Int64
    let partes: [Parte]
    let sinAtribuir: Int64
    let medidasIncompatibles: Bool

    /// No se mezclan el espacio purgable, el resto del contenedor APFS ni el tamaño
    /// de los recursos legibles. Este último ya lo contó MedidaFuera en `visto`.
    init?(_ i: DatosDelSistema.Informe, medidas: [DatosDelSistema.MedidaRoot]? = nil) {
        guard i.accesoTotal, i.usadoDatos > 0, let visto = i.visto,
              (0...i.usadoDatos).contains(visto), (0...(i.usadoDatos - visto)).contains(i.papelera),
              let residual = i.soloRoot else { return nil }
        let diferencia = i.usadoDatos - visto - i.papelera
        let cuentas = i.cuentasBorradas ?? 0
        guard (0...diferencia).contains(i.recursosIlegibles), i.recursosIlegibles <= i.recursosTotal,
              (0...(diferencia - i.recursosIlegibles)).contains(cuentas),
              residual == diferencia - i.recursosIlegibles - cuentas else { return nil }
        sinRevisar = diferencia
        var filas: [Parte] = []
        if i.recursosIlegibles > 0 {
            filas.append(Parte(nombre: "Recursos de Apple estimados por descriptores", bytes: i.recursosIlegibles))
        }
        if cuentas > 0 { filas.append(Parte(nombre: "Imágenes de cuentas eliminadas", bytes: cuentas)) }

        // Indice.rutasOmitidas excluye ~/Library/Metadata. PipelineStorage ya está
        // dentro de bytesFisicos. El índice del volumen (.Spotlight-V100) es otro.
        var resto = residual
        var incompatibles = false
        if i.coreSpotlightEnDatos, let cs = i.coreSpotlight, cs.bytesFisicos > 0 {
            if cs.bytesFisicos <= resto {
                filas.append(Parte(nombre: "Índice personal de CoreSpotlight", bytes: cs.bytesFisicos))
                resto -= cs.bytesFisicos
            } else {
                incompatibles = true
            }
        }

        // El du de administrador incluye también rutas ya medidas por du sin contraseña
        // (p. ej. los registros de /private/var/db). Solo descontar carpetas exactas
        // del inventario fijo que el análisis no pudo abrir. Nunca sumar padre e hijo.
        if let medidas, !medidas.isEmpty {
            let ocultas = Set(i.ocultos.filter { !$0.protegida }.map(\.ruta))
            let admitidas = Set(DatosDelSistema.candidatosOcultos.map(\.ruta)).intersection(ocultas)
            var porRuta: [String: Int64] = [:]
            for m in medidas where m.bytes > 0 && admitidas.contains(m.ruta) {
                porRuta[m.ruta] = max(porRuta[m.ruta] ?? 0, m.bytes)
            }
            var medido: Int64 = 0
            for (ruta, bytes) in porRuta where !porRuta.keys.contains(where: { ruta.hasPrefix($0 + "/") }) {
                guard bytes <= resto - medido else {
                    // Las lecturas pueden proceder de instantes distintos. No
                    // presentar un exceso de du como cobertura del 100 %.
                    incompatibles = true
                    medido = 0
                    break
                }
                medido += bytes
            }
            if medido > 0 {
                filas.append(Parte(nombre: "Carpetas medidas con contraseña", bytes: medido))
                resto -= medido
            }
        }
        partes = filas
        sinAtribuir = resto
        medidasIncompatibles = incompatibles
    }
}
