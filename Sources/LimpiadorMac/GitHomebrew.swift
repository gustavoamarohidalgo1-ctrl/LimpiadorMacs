import CryptoKit
import Foundation

/// El tamaño de los paquetes de Brew no predice el ahorro de otro «git gc».
/// Solo se propone una compactación si hay objetos sueltos y espacio medible.
struct GitHomebrew {
    private let firma: [Int64]
    private let cantidad: Int64
    let sueltos: Int64
    let packs: Int64
    let necesario: Int64

    init?(_ cuenta: [String: Int64]) {
        guard let cantidad = cuenta["count"], let kb = cuenta["size"],
              let empaquetados = cuenta["in-pack"], let paquetes = cuenta["packs"],
              let kbPack = cuenta["size-pack"], let repetidos = cuenta["prune-packable"],
              cantidad >= 0, kb >= 0, empaquetados >= 0, paquetes >= 0, kbPack >= 0,
              repetidos >= 0, repetidos <= cantidad,
              kb <= (Int64.max - 1_000_000_000) / 1024 - kbPack else { return nil }
        firma = [cantidad, kb, empaquetados, paquetes, kbPack, repetidos]
        self.cantidad = cantidad
        sueltos = kb * 1024
        packs = paquetes
        necesario = (kb + kbPack) * 1024 + 1_000_000_000
    }

    /// Una entrada por repositorio sin guardar rutas ni nombres de taps.
    private static func clave(_ repo: String) -> String {
        "maximo.gitHomebrew.cero.v1." + Data(SHA256.hash(data: Data(repo.utf8))).base64EncodedString()
    }

    /// du puede devolver un subtotal positivo aun habiendo fallado la lectura.
    static func medir(_ git: URL) -> Int64? {
        let r = Shell.ejecutar("/usr/bin/du", ["-skx", git.path])
        guard r.estado == 0, let campo = r.salida.split(separator: "\t").first,
              let kb = Int64(campo.trimmingCharacters(in: .whitespaces)),
              kb > 0, kb <= Int64.max / 1024 else { return nil }
        return kb * 1024
    }

    /// Las cifras posteriores pueden diferir de las previas incluso sin ganar espacio.
    /// Un fallo de git o de medición no demuestra que el rendimiento haya sido nulo.
    static func registrar(repo: String, antes: Int64, despues: Int64,
                          cuentaFinal: @autoclosure () -> [String: Int64],
                          en preferencias: UserDefaults = .standard) {
        guard antes > 0, despues > 0 else { return }
        let clave = clave(repo)
        if despues < antes {
            preferencias.removeObject(forKey: clave)
        } else if let final = Self(cuentaFinal()) {
            preferencias.set(final.firma, forKey: clave)
        }
    }

    func estimacion(repo: String, minimo: Int64, en preferencias: UserDefaults = .standard,
                    analizar: (String) -> HistorialGit.Objetos? = HistorialGit.analizar(repo:)) -> Int64? {
        guard cantidad > 0, minimo > 0, sueltos >= minimo,
              cantidad <= sueltos / 64,
              (preferencias.array(forKey: Self.clave(repo)) as? [NSNumber])?.map(\.int64Value) != firma,
              let objetos = analizar(repo), objetos.asignado >= sueltos,
              objetos.privado == objetos.asignado, objetos.desperdicio >= minimo else { return nil }
        // Solo la holgura de bloques de objetos sueltos que se midió en disco.
        // Reservar margen por objeto para cabeceras y entradas de índice. No
        // anticipar ganancias por deltas, por basura o por recomprimir paquetes.
        let estimado = min(sueltos, objetos.desperdicio) - cantidad * 64
        return estimado >= minimo ? estimado : nil
    }
}
