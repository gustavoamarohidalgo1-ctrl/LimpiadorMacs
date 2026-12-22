import SwiftUI

extension Elemento {
    var esUnionRuntimeCodex: Bool {
        guard case .clonar = accion, categoria == .duplicados, dueno == "Codex" else { return false }
        return nombre.hasPrefix("Unir copias del runtime de Codex")
    }
}

/// Solo orienta sobre el próximo análisis. Ni fechas ni importes se convierten
/// en permisos de ejecución, incluso si se cumplen mientras la hoja está abierta.
enum RevisionesMaximo {
    /// Informativo. Una espera cumplida durante el proceso no autoriza una retirada.
    static func modulosPendientes(_ inventario: [Elemento], revision: RevisionDirecta?, ahora: Date = Date()) -> String? {
        let excluidos = inventario.filter(\.desmarcadoAMano).flatMap { $0.rutas.map(\.path) }
        let revisados = revision?.filas.flatMap(\.rutas) ?? []
        let reserva = ReservasMaximo(raices: excluidos + revisados)
        var pendientes: [Fila] = []
        var vistos = Set<String>()
        for el in inventario where ModulosClang.esGrupo(el) && el.requiereReposoMaximo && el.riesgo == .seguro
            && !el.desmarcadoAMano && el.soloAvisosDeUso && el.bytesLiberables > 0 {
            guard let fecha = el.cambioAnalizado, let horas = el.horasQuieto, !el.rutas.isEmpty,
                  el.rutas.allSatisfy({ !reserva.afecta($0.path) && !vistos.contains($0.path) }) else { continue }
            vistos.formUnion(el.rutas.map(\.path))
            pendientes.append(Fila(grupo: .modulos, bytes: el.bytesLiberables,
                                   desde: fecha.addingTimeInterval(horas * 3600)))
        }
        guard let sugerencia = sugerencia(pendientes) else { return nil }
        return "Módulos de Clang y Swift en reposo. " + sugerencia.texto(ahora: ahora)
            + " Si hay actividad se recalcula el plazo."
    }

    enum Grupo: String {
        case modulos = "Clang y Swift"
        case codex = "Copias de Codex"
        case cargo = "Bibliotecas de Rust"
        case indice = "Índice de Cargo"
    }

    struct Fila {
        let grupo: Grupo
        let bytes: Int64
        let desde: Date

        func cuando(ahora: Date = Date()) -> String {
            guard desde > ahora else { return "Volver a analizar" }
            let minuto = Date(timeIntervalSince1970: ceil(desde.timeIntervalSince1970 / 60) * 60)
            return "Desde " + minuto.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// Primer minuto que abarca al menos el 95 % del ahorro aplazado. No
    /// prolongar la espera por unos pocos archivos. Nunca amplía el lote.
    struct Sugerencia: Equatable {
        let desde: Date
        let acumulado: Int64
        let resto: Int64

        func texto(ahora: Date = Date()) -> String {
            let cuando = ahora >= desde ? "ya" : "desde el " + desde.formatted(date: .abbreviated, time: .shortened)
            let pendiente = resto > 0 ? " Para más tarde quedarían \(Formato.bytes(resto))." : ""
            return "Puedes volver a analizar \(cuando) para revisar \(Formato.bytes(acumulado)) en una pasada." + pendiente
        }
    }

    static func sugerencia(_ filas: [Fila]) -> Sugerencia? {
        var minutos: [Date: Int64] = [:]
        var total: Int64 = 0
        for fila in filas where fila.bytes > 0 {
            let segundos = fila.desde.timeIntervalSince1970
            guard segundos.isFinite, fila.bytes <= Int64.max - total else { return nil }
            total += fila.bytes
            let minuto = Date(timeIntervalSince1970: ceil(segundos / 60) * 60)
            minutos[minuto, default: 0] += fila.bytes
        }
        var acumulado: Int64 = 0
        for instante in minutos.keys.sorted() {
            acumulado += minutos[instante] ?? 0
            if total - acumulado <= total / 20 {
                return .init(desde: instante, acumulado: acumulado, resto: total - acumulado)
            }
        }
        return nil
    }

    static func calcular(lote: LoteMaximo, visibles: [Elemento],
                         cargo: [CompresionLocalMaximo.PendienteCargo],
                         comprimir: Bool = true, recompilar: Bool = true,
                         saltadas: Set<String> = []) -> [Fila] {
        let previstos = Set(lote.inmediatos.map(\.id))
        // Para una compresión parcial, solo reservar los archivos realmente incluidos.
        let reservadas = ReservasMaximo(raices: Array(lote.aPapelera) +
            visibles.filter(\.desmarcadoAMano).flatMap { $0.rutas.map(\.path) } +
            lote.inmediatos.flatMap { $0.prevision?.archivos.map(\.ruta) ?? $0.rutas.map(\.path) })
        var filas = [Fila]()
        for el in visibles where !el.desmarcadoAMano && !previstos.contains(el.id)
            && !lote.excluidos.contains(el.id) && el.bytesLiberables > 0 {
            if recompilar, ModulosClang.esGrupo(el), el.requiereReposoMaximo,
               el.riesgo == .seguro, el.soloAvisosDeUso,
               let cambio = el.cambioAnalizado, let horas = el.horasQuieto,
               !el.rutas.contains(where: { reservadas.afecta($0.path) }) {
                filas.append(.init(grupo: .modulos, bytes: el.bytesLiberables,
                                   desde: cambio.addingTimeInterval(horas * 3600)))
            }
            if comprimir, el.esUnionRuntimeCodex, el.riesgo == .revisar,
               let cambio = el.ultimoUso, el.avisos.contains(where: { $0.icono == Evaluador.iconoActividad }),
               el.avisos.allSatisfy({ $0.icono == Evaluador.iconoActividad || Evaluador.iconosDeUso.contains($0.icono) }),
               saltadas.isDisjoint(with: ReaperturaMaximo.codex),
               !reservadas.interfiereConArchivo(el) {
                filas.append(.init(grupo: .codex, bytes: el.bytesLiberables,
                                   desde: cambio.addingTimeInterval(3600)))
            }
        }
        if comprimir && !cargo.isEmpty {
            var vistas = Set<String>()
            for c in cargo where c.ahorro > 0 && vistas.insert(c.ruta).inserted && !reservadas.afecta(c.ruta) {
                let grupo: Grupo
                switch c.tipo {
                case .cargo: grupo = .cargo
                case .indiceCargo: grupo = .indice
                default: continue
                }
                filas.append(.init(grupo: grupo, bytes: c.ahorro, desde: c.disponibleDesde))
            }
        }
        // Una fila por grupo y hora. El último cambio fija la fecha en que
        // se podrá revisar todo ese tramo, sin adelantar los archivos recientes.
        struct Tramo: Hashable {
            let grupo: Grupo
            let hora: Int
        }
        let grupos = Dictionary(grouping: filas) {
            Tramo(grupo: $0.grupo, hora: Int($0.desde.timeIntervalSince1970 / 3600))
        }
        return grupos.compactMap { tramo, entradas -> Fila? in
            guard let fin = entradas.map(\.desde).max() else { return nil }
            let suma = entradas.reduce(Int64(0)) { $0 + $1.bytes }
            return Fila(grupo: tramo.grupo, bytes: suma, desde: fin)
        }.sorted { $0.desde == $1.desde ? $0.grupo.rawValue < $1.grupo.rawValue : $0.desde < $1.desde }
    }
}

struct ProximaRevisionMaximo: View {
    let filas: [RevisionesMaximo.Fila]
    let analizar: () -> Void

    var body: some View {
        if !filas.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("Pendientes de otro análisis", systemImage: "clock.arrow.circlepath")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Button("Analizar de nuevo", action: analizar).controlSize(.small)
                }
                if let sugerencia = RevisionesMaximo.sugerencia(filas) {
                    Text(sugerencia.texto()).fontWeight(.medium)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    ForEach(filas.indices, id: \.self) { i in
                        let fila = filas[i]
                        GridRow {
                            Text(fila.grupo.rawValue)
                            Text(Formato.bytes(fila.bytes)).monospacedDigit().gridColumnAlignment(.trailing)
                            Text(fila.cuando()).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Fuera de esta sesión. Las fechas suponen que los archivos siguen sin cambios. Al analizar de nuevo se revisa el uso y se restablece la selección.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
