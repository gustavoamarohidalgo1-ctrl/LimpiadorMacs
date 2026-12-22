import SwiftUI

/// Conserva la cabecera, los colores de los bloques y el ancho de la hoja original.
struct VistaPreviaDirecta: View {
    let preparacion: PreparacionDirecta
    private var plan: RevisionDirecta { preparacion.original }
    let libre: Int64
    let meta: Int64
    @Binding var seleccion: SeleccionDirecta
    @Binding var espera: EsperaDeRevision
    let cancelar: () -> Void

    var body: some View {
        let estimado = preparacion.revision.estimado
        VStack(alignment: .leading, spacing: 14) {
            EncabezadoLocalMaximo(titulo: "Esta sesión · \(Formato.bytes(estimado)) estimados",
                previsto: libre + estimado, libreActual: libre, apps: [], proyectos: [],
                gradle: preparacion.lote.gradle != nil, requiereContrasena: seleccion.protegidos || seleccion.registros, midiendo: false, metaDirecta: meta)
            if let advertencia = preparacion.advertencia {
                Label(advertencia, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !plan.apps.isEmpty { cierres }
                    bloque(plan.filas.filter { $0.accion == .borrar && !$0.requiereDescarga && !$0.preferenciaDePrueba },
                           "Cachés y temporales que se regeneran", "arrow.triangle.2.circlepath", .green)
                    bloque(plan.filas.filter { $0.accion == .comprimir },
                           "Comprimir sin borrar", "rectangle.compress.vertical", .blue)
                    bloque(plan.filas.filter(\.requiereDescarga),
                           "Se vuelve a descargar o a recompilar", "arrow.down.circle", .orange)
                    bloque(plan.filas.filter { $0.accion == .cargo },
                           "Si falta espacio · Fuentes duplicadas de Cargo", "shippingbox", .orange)
                    bloque(plan.filas.filter { $0.accion == .version },
                           "Si falta espacio · Versiones anteriores ya sustituidas", "clock.arrow.circlepath", .orange)
                    bloque(plan.filas.filter { $0.accion == .perdida },
                           "Si falta espacio · Se borra para siempre", "trash", .red)
                    ForEach(preparacion.sinComprobar) { maquina in
                        Label("\(maquina.nombre) · \(Formato.bytes(maquina.tamano)). \(maquina.aviso)", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if plan.filas.isEmpty {
                        Text("No hay archivos de usuario aptos en el análisis inicial.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    if preparacion.revision.compartido > 0 {
                        Label("El total incluye \(Formato.bytes(preparacion.revision.compartido)) compartidos en APFS una sola vez.", systemImage: "link")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    revisiones
                    bloque(plan.filas.filter(\.preferenciaDePrueba),
                           "Preferencias vacías de pruebas de LimpiadorMac", "checklist", .green)
                }
            }
            .frame(height: min(405, max(180, (NSScreen.main?.visibleFrame.height ?? 900) - 350)))
            Divider()
            HStack {
                if preparacion.hayTareas {
                    Label(espera.pausada ? "Revisión en pausa" : "Inicio automático en \(espera.segundos) s",
                          systemImage: espera.pausada ? "pause.circle" : "clock")
                        .font(.callout.weight(.medium)).monospacedDigit()
                } else {
                    Text("No hay tareas marcadas.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(espera.pausada ? "Reanudar" : "Pausar") { espera.alternarPausa() }
                    .disabled(!preparacion.hayTareas)
                Button("Cancelar", action: cancelar).keyboardShortcut(.cancelAction)
                Button { espera.iniciarAhora() } label: {
                    Label("Liberar al máximo", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!preparacion.hayTareas)
            }
        }
        .padding(24).frame(width: 700)
        .interactiveDismissDisabled()
    }

    private func marcado<ID: Hashable>(_ ids: Set<ID>, excluidos: Binding<Set<ID>>) -> Binding<Bool> {
        Binding(get: { ids.isDisjoint(with: excluidos.wrappedValue) }, set: { incluir in
            var copia = excluidos.wrappedValue
            if incluir { copia.subtract(ids) } else { copia.formUnion(ids) }
            if copia != excluidos.wrappedValue { excluidos.wrappedValue = copia }
        })
    }

    // SwiftUI muestra el estado mixto cuando «todas» y «alguna» difieren.
    // Cambiar el grupo recalcula el plan una sola vez, incluso con cientos de filas.
    private func grupo<ID: Hashable>(_ ids: Set<ID>, excluidos: Binding<Set<ID>>) -> [Binding<Bool>] {
        let todas = marcado(ids, excluidos: excluidos)
        let alguna = Binding(get: { !ids.isSubset(of: excluidos.wrappedValue) },
                             set: { todas.wrappedValue = $0 })
        return [todas, alguna]
    }

    private var cierres: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(sources: grupo(Set(plan.apps.map(\.id)), excluidos: $seleccion.appsExcluidas), isOn: \.self) {
                Label("Forzar el cierre de apps · \(preparacion.lote.apps.count) de \(plan.apps.count)",
                      systemImage: "macwindow.badge.minus")
                    .font(.callout.weight(.semibold))
            }
            if !preparacion.lote.apps.isEmpty {
                Text("Guarda los cambios pendientes. Las apps marcadas se cerrarán sin preguntar.")
                    .font(.caption).foregroundStyle(.orange)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), alignment: .leading)], alignment: .leading, spacing: 5) {
                ForEach(plan.apps) { app in
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(app.nombre, isOn: marcado([app.id], excluidos: $seleccion.appsExcluidas))
                        if let aviso = app.aviso {
                            Text(aviso).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let ruta = app.url?.path {
                            Text(verbatim: ruta).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.font(.caption)
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func bloque(_ filas: [RevisionDirecta.Fila], _ titulo: String, _ icono: String, _ color: Color) -> some View {
        if !filas.isEmpty {
            let incluidas = filas.filter { preparacion.activos.contains($0.id) }.count
            Toggle(sources: grupo(Set(filas.map(\.id)), excluidos: $seleccion.excluidos), isOn: \.self) {
                Label("\(titulo) · \(incluidas) de \(filas.count)", systemImage: icono)
                    .font(.callout.weight(.semibold))
            }
            .toggleStyle(.checkbox).padding(.top, 2)
            ForEach(filas) { fila in
                let activa = preparacion.activos.contains(fila.id)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Toggle(fila.nombre, isOn: marcado([fila.id], excluidos: $seleccion.excluidos))
                            .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(fila.nombre)
                        FilaRevisionDirecta(fila: fila, color: color).opacity(activa ? 1 : 0.55)
                    }
                    if !activa && !seleccion.excluidos.contains(fila.id) {
                        Text("Fuera de la limpieza por el cierre o las opciones elegidas.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var web: some View {
        if !plan.web.isEmpty {
            let permitidos = plan.web.filter(seleccion.admiteWeb)
            let ocupan = permitidos.reduce(Int64(0)) { $0 + $1.ocupan }
            let ids = Set(plan.web.map(\.id))
            Toggle(sources: grupo(ids, excluidos: $seleccion.webExcluidas), isOn: \.self) {
                Text("Comprimir caché web de Brave · \(Formato.bytes(ocupan)) a revisar")
            }
            .disabled(seleccion.appsExcluidas.contains("com.brave.browser"))
            Text(seleccion.appsExcluidas.contains("com.brave.browser")
                 ? "Se conserva la caché porque desmarcaste el cierre de Brave."
                 : "Solo se comprimen los archivos marcados que ocupen menos al comprobarlos. Se conservan los datos de sitios.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(plan.web) { lote in
                VStack(alignment: .leading, spacing: 3) {
                    let entradas = lote.archivos.count == 1 ? "1 entrada" : "\(lote.archivos.count) entradas"
                    Toggle("Brave · \(lote.esScriptCache ? "ScriptCache" : "CacheStorage") · \(entradas) · \(Formato.bytes(lote.ocupan))",
                           isOn: marcado([lote.id], excluidos: $seleccion.webExcluidas))
                        .disabled(seleccion.appsExcluidas.contains("com.brave.browser"))
                    RutasDeRevision(rutas: lote.rutas).padding(.leading, 20)
                }.font(.caption).padding(.leading, 16)
            }
        }
    }

    private var revisiones: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Revisiones adicionales si falta espacio", systemImage: "gearshape").font(.callout.weight(.semibold))
            Text("El ahorro de estas tareas se mide al ejecutarlas.").foregroundStyle(.secondary)
            Toggle("Revisar módulos inactivos de Clang y Swift tras el cierre", isOn: $seleccion.modulos)
            web
            Text("En las cuatro tareas siguientes, macOS decide qué libera cada servicio. No admite exclusiones por archivo.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Pedir a macOS que libere cachés del sistema", isOn: $seleccion.sistema)
            Toggle("Liberar cachés de contenedores de aplicaciones", isOn: $seleccion.contenedores)
            Toggle("Purgar el índice de Spotlight · Las búsquedas pueden tardar en recuperarse", isOn: $seleccion.spotlight)
            Toggle("Purgar recursos descargables de macOS si no hay Xcode", isOn: $seleccion.recursos)
            Divider()
            Toggle("Limpiar cachés protegidas y consolidar fotos idénticas de simuladores inactivos", isOn: $seleccion.protegidos)
            RutasDeRevision(rutas: [MedicionAdicional.simbolos, MedicionAdicional.cola, "/private/var/root/Library/Developer/CoreSimulator/Devices"])
                .padding(.leading, 20)
            Toggle("Borrar definitivamente el historial de diagnóstico de macOS si ocupa al menos 500 MB", isOn: $seleccion.registros)
            RutasDeRevision(rutas: ["/private/var/db/diagnostics", "/private/var/db/uuidtext"]).padding(.leading, 20)
            Text("Estas dos últimas tareas requieren autorización de macOS.").foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox).font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct RutasDeRevision: View {
    let rutas: [String]
    @EstadoVista private var expandida = false

    var body: some View {
        if let primera = rutas.first {
            ruta(primera)
            if rutas.count > 1 {
                DisclosureGroup(isExpanded: $expandida) {
                    if expandida {
                        // Un proyecto puede tener cientos de paquetes. Solo se dibujan los que se ven.
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(rutas.indices.dropFirst(), id: \.self) { indice in
                                ruta(rutas[indice])
                            }
                        }
                    }
                } label: {
                    Text(rutas.count == 2 ? "Ver otra ruta" : "Ver \(rutas.count - 1) rutas más")
                        .font(.caption)
                }
            }
        }
    }

    private func ruta(_ texto: String) -> some View {
        Text(verbatim: texto).font(.caption.monospaced()).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FilaRevisionDirecta: View {
    let fila: RevisionDirecta.Fila
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(fila.nombre).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let dato = fila.resultado {
                    Text(estado(dato.estado)).fontWeight(.semibold).foregroundStyle(color).fixedSize()
                } else {
                    Text(Formato.bytes(fila.tamano)).fontWeight(.semibold).fixedSize()
                }
            }.font(.callout)
            HStack(spacing: 8) {
                if fila.alCerrar { Text("Tras el cierre") }
                if fila.adicional { Text("Detectado tras el cierre") }
                if fila.accion == .cargo { Text("Se conserva el .crate verificado") }
                if let previsto = fila.previsto {
                    Text("Ahorro estimado \(Formato.bytes(previsto))")
                }
                if let dato = fila.resultado, !dato.rutas.isEmpty {
                    Text("\(fila.accion == .comprimir ? "Compresión" : "Eliminación") · \(Formato.bytes(dato.bytes))")
                    if fila.compartido > 0 { Text("Compartía \(Formato.bytes(fila.compartido))") }
                }
            }.foregroundStyle(.secondary)
            if fila.resultado == nil, let aviso = fila.aviso {
                Text(aviso).fixedSize(horizontal: false, vertical: true)
            }
            if let dato = fila.resultado, !dato.motivo.isEmpty {
                Text(dato.motivo).fixedSize(horizontal: false, vertical: true)
            }
            if let dato = fila.resultado, !dato.rutas.isEmpty, dato.rutas != fila.rutas {
                Text("Rutas afectadas").fontWeight(.medium)
                RutasDeRevision(rutas: dato.rutas)
                DisclosureGroup("Rutas previstas") { RutasDeRevision(rutas: fila.rutas) }
            } else {
                RutasDeRevision(rutas: fila.rutas)
            }
        }
        .font(.caption).monospacedDigit()
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func estado(_ valor: EvidenciaMaximo.Estado) -> String {
        switch valor {
        case .eliminado: return "Eliminado"
        case .optimizado: return "Optimizado"
        case .parcial: return "Parcial"
        case .omitido: return "Omitido"
        case .error: return "Error"
        }
    }
}

struct ComparacionDirecta: View {
    let plan: RevisionDirecta

    var body: some View {
        Label("Previsto y realizado · \(Formato.bytes(plan.estimado)) estimados al inicio", systemImage: "list.bullet")
            .font(.callout.weight(.semibold))
        Text("El tamaño de las rutas retiradas puede diferir del espacio recuperado. El saldo del disco se muestra arriba.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if plan.compartido > 0 {
            Text("Lo que comparten varias filas no se cuenta en ninguna. Eran \(Formato.bytes(plan.compartido)) y están en el total estimado.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(plan.cierresRevisados) { app in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(app.nombre) · \(plan.estadoCierre[app.id] ?? "Cierre sin confirmar")")
                if let ruta = app.url?.path { RutasDeRevision(rutas: [ruta]) }
            }.font(.caption)
        }
        ForEach(plan.filas) { fila in
            FilaRevisionDirecta(fila: fila, color: color(fila.resultado?.estado))
        }
        if !plan.rutasBrave.isEmpty {
            let archivos = plan.rutasBrave.count == 1 ? "1 archivo web comprimido" : "\(plan.rutasBrave.count) archivos web comprimidos"
            DisclosureGroup("Brave · \(archivos)") {
                RutasDeRevision(rutas: plan.rutasBrave)
            }.font(.callout)
        }
        if !plan.motivosWeb.isEmpty {
            let entradas = plan.motivosWeb.count == 1 ? "1 entrada" : "\(plan.motivosWeb.count) entradas"
            DisclosureGroup("Brave · \(entradas) sin comprimir") {
                ForEach(plan.motivosWeb.keys.sorted(), id: \.self) { ruta in
                    Text(plan.motivosWeb[ruta] ?? "").font(.caption)
                    RutasDeRevision(rutas: [ruta])
                }
            }.font(.callout)
        }
        Label("Resultado por fase", systemImage: "list.number").font(.callout.weight(.semibold))
    }

    private func color(_ estado: EvidenciaMaximo.Estado?) -> Color {
        switch estado {
        case .eliminado: return .green
        case .optimizado: return .blue
        case .parcial: return .orange
        case .error: return .red
        case .omitido, nil: return .secondary
        }
    }
}
