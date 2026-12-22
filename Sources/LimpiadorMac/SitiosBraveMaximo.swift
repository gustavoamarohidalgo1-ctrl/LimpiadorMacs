import Foundation
import SwiftUI

/// CacheStorage se coordina con las cuotas y los registros de Chromium.
/// La lista vive solo en la hoja. No crea elementos de limpieza ni incluye
/// rutas, nombres de cachés o dominios en el diagnóstico o el historial.
struct InventarioSitiosBrave: Sendable {
    struct Sitio: Hashable, Sendable {
        let perfil: String
        let origen: String?
    }

    struct Fila: Identifiable, Sendable {
        let id: Sitio
        let bytes: Int64
    }

    let filas: [Fila]
    let parcial: Bool
    var bytes: Int64 { filas.reduce(0) { $0 + $1.bytes } }

    /// Campos de primer nivel de CacheStorageIndex, de
    /// https://github.com/chromium/chromium/blob/main/content/browser/cache_storage/cache_storage.proto
    /// Se omiten los mensajes anidados completos. Nunca se buscan URLs
    /// arbitrarias en las respuestas HTTP o en el contenido de una página.
    static func origen(_ datos: Data) -> String? {
        guard datos.count <= 262_144 else { return nil }
        var i = datos.startIndex
        func numero() -> UInt64? {
            var valor: UInt64 = 0
            for salto in stride(from: 0, through: 63, by: 7) {
                guard i < datos.endIndex else { return nil }
                let b = datos[i]
                i += 1
                guard salto != 63 || b <= 1 else { return nil }
                valor |= UInt64(b & 127) << salto
                if b < 128 { return valor }
            }
            return nil
        }
        var campos = [UInt64: String]()
        while i < datos.endIndex {
            guard let clave = numero(), clave > 7, clave <= UInt32.max else { return nil }
            let campo = clave >> 3
            let tipo = clave & 7
            guard (campo != 2 && campo != 3) || tipo == 2 else { return nil }
            switch tipo {
            case 0:
                guard numero() != nil else { return nil }
            case 1, 5:
                let n = tipo == 1 ? 8 : 4
                guard datos.endIndex - i >= n else { return nil }
                i += n
            case 2:
                guard let n = numero(), n <= UInt64(datos.endIndex - i) else { return nil }
                let fin = i + Int(n)
                if campo == 2 || campo == 3 {
                    guard campos[campo] == nil, n <= 300,
                          let sitio = String(data: datos[i..<fin], encoding: .ascii),
                          let origen = origenWeb(sitio) else { return nil }
                    campos[campo] = origen
                }
                i = fin
            default: return nil
            }
        }
        // Una clave de almacenamiento particionada o contradictoria se agrupa
        // con lo desconocido para evitar asociar datos al sitio equivocado.
        let distintos = Set(campos.values)
        return distintos.count == 1 ? distintos.first : nil
    }

    private static func origenWeb(_ valor: String) -> String? {
        // Solo un origen HTTP(S) sin credenciales, rutas, consultas ni fragmentos.
        guard valor.range(of: #"^https?://[a-zA-Z0-9.-]+(:[0-9]{1,5})?/?\z"#,
                          options: .regularExpression) != nil,
              let partes = URLComponents(string: valor),
              let esquema = partes.scheme, let host = partes.host?.lowercased(),
              host.utf8.count <= 253, host.split(separator: ".", omittingEmptySubsequences: false)
              .allSatisfy({ !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") })
        else { return nil }
        var origen = esquema + "://" + host
        if let puerto = partes.port {
            guard (1...65535).contains(puerto) else { return nil }
            if puerto != (esquema == "https" ? 443 : 80) { origen += ":\(puerto)" }
        }
        return origen
    }

    static func medir(en fabricante: URL) -> Self {
        var porSitio = [Sitio: Int64]()
        var parcial = false
        var restantes = 4096
        func registrar(_ carpeta: URL, perfil: String) {
            guard restantes > 0, !Task.isCancelled else { parcial = true; return }
            guard CachesMaximo200.directorio(carpeta) else { return }
            restantes -= 1
            let ruta = carpeta.appendingPathComponent("index.txt").path
            let indice = Compresor.EstadoArchivo(ruta: ruta)
            let datos = ProgramaMaximo.leer(ruta, maximo: 262_144)
            let bytes = Tamanos.recorriendo(carpeta.path)
            guard bytes > 0 else { return }
            var sitio: String?
            if let indice, let datos, datos.count == indice.tamano,
               Compresor.EstadoArchivo(ruta: ruta)?.sinCambios(desde: indice) == true {
                sitio = origen(datos)
            }
            porSitio[Sitio(perfil: perfil, origen: sitio), default: 0] += bytes
        }
        func carpetas(_ padre: URL) -> [URL] {
            guard CachesMaximo200.directorio(padre) else { return [] }
            guard let lista = try? FileManager.default.contentsOfDirectory(at: padre, includingPropertiesForKeys: nil)
            else { parcial = true; return [] }
            return lista
        }
        for canal in ["Brave-Browser", "Brave-Browser-Beta", "Brave-Browser-Nightly"] {
            let base = fabricante.appendingPathComponent(canal)
            for perfil in carpetas(base) {
                let nombre = perfil.lastPathComponent
                guard nombre == "Default" || nombre.range(of: #"^Profile [0-9]+\z"#, options: .regularExpression) != nil,
                      CachesMaximo200.directorio(perfil) else { continue }
                let prefijo = canal == "Brave-Browser" ? "" : String(canal.dropFirst("Brave-Browser-".count)) + " · "
                let etiqueta = prefijo + (nombre == "Default" ? "Principal" : "Perfil " + nombre.dropFirst(8))
                for carpeta in carpetas(perfil.appendingPathComponent("Service Worker/CacheStorage")) {
                    if Task.isCancelled || restantes == 0 { parcial = true; break }
                    guard carpeta.lastPathComponent.range(of: #"^[a-fA-F0-9]{40}\z"#, options: .regularExpression) != nil
                    else { continue }
                    registrar(carpeta, perfil: etiqueta)
                }
                for cubo in carpetas(perfil.appendingPathComponent("WebStorage")) {
                    if Task.isCancelled || restantes == 0 { parcial = true; break }
                    guard cubo.lastPathComponent.range(of: #"^[0-9]+\z"#, options: .regularExpression) != nil else { continue }
                    registrar(cubo.appendingPathComponent("CacheStorage"), perfil: etiqueta)
                }
            }
        }
        let filas = porSitio.map { Fila(id: $0.key, bytes: $0.value) }.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.id.perfil != $1.id.perfil { return $0.id.perfil < $1.id.perfil }
            return ($0.id.origen ?? "") < ($1.id.origen ?? "")
        }
        return Self(filas: filas, parcial: parcial)
    }

    static func cargar() async -> Self {
        medir(en: Rutas.enHome("Library/Application Support/BraveSoftware"))
    }
}

struct SitiosBraveMaximo: View {
    @EstadoVista private var inventario: InventarioSitiosBrave?
    @EstadoVista private var expandido = false

    var body: some View {
        Group {
            if let inventario, inventario.bytes > 0 {
                DisclosureGroup(isExpanded: $expandido) {
                    if expandido {
                        detalle(inventario)
                    }
                } label: {
                    HStack {
                        Label("Brave · Sitios con datos sin conexión", systemImage: "globe")
                            .fontWeight(.medium)
                        Spacer()
                        Text("\(Formato.bytes(inventario.bytes)) protegidos").monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(12)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task {
            guard inventario == nil else { return }
            let resultado = await InventarioSitiosBrave.cargar()
            if !Task.isCancelled { inventario = resultado }
        }
    }

    private func detalle(_ inventario: InventarioSitiosBrave) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Text("Brave puede guardar aquí trabajo sin sincronizar. Máximo conserva estos datos y los excluye del ahorro. La caché de navegación se calcula aparte.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if inventario.parcial {
                Text("Medición parcial de los sitios accesibles.").foregroundStyle(.secondary)
            }
            ForEach(inventario.filas) { fila in
                HStack {
                    Text(verbatim: fila.id.origen ?? "Origen sin identificar").privacySensitive()
                        .lineLimit(1).truncationMode(.middle)
                    Text(fila.id.perfil).foregroundStyle(.secondary)
                    Spacer()
                    Text(Formato.bytes(fila.bytes)).monospacedDigit()
                }
            }
        }
        .padding(.top, 6)
        .font(.caption)
    }
}
