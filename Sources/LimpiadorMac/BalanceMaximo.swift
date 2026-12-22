import Foundation

/// Una sola sesión verificable. No se acumulan operaciones, ni se añaden a la previsión.
struct BalanceMaximo: Codable, Equatable, Sendable {
    private static let clave = "maximo.balanceAPFS.v1"
    let volumen: String
    let inicio: Int64
    let fin: Int64
    let administrador: Int64?
    let fecha: Date

    init?(inicial: LecturaDiscoMaximo?, fin: Int64, administrador: Int64?, fecha: Date = Date()) {
        guard let inicial, !inicial.volumen.isEmpty, inicial.libre >= 0, fin > 0,
              (administrador ?? 0) >= 0 else { return nil }
        volumen = inicial.volumen
        inicio = inicial.libre
        self.fin = fin
        self.administrador = administrador
        self.fecha = fecha
    }

    func guardar(en preferencias: UserDefaults = .standard) {
        if let datos = try? JSONEncoder().encode(self) {
            preferencias.set(datos, forKey: Self.clave)
        }
    }

    static func leer(actual: LecturaDiscoMaximo?, en preferencias: UserDefaults = .standard) -> Self? {
        guard let actual, actual.libre >= 0, !actual.volumen.isEmpty,
              let ultimo = preferencias.object(forKey: LoteMaximo.claveUltimoLibre) as? NSNumber,
              ultimo.int64Value > 0 else { return nil }
        if let datos = preferencias.data(forKey: clave) {
            guard let b = try? JSONDecoder().decode(Self.self, from: datos),
                  b.volumen == actual.volumen, b.inicio >= 0, b.fin == ultimo.int64Value,
                  (b.administrador ?? 0) >= 0 else { return nil }
            return b
        }
        // Antes de 3.22 solo se guardaba la lectura final. No inventar un UUID
        // para esa medición. La fase anterior puede consultarse por separado.
        return nil
    }

    func desdeCierre(actual: Int64) -> String? {
        guard actual > 0, fin > 0, actual != fin else { return nil }
        let variacion = actual > fin ? "más" : "menos"
        return "Desde el final de la pasada anterior hay \(Formato.bytes(abs(actual - fin))) \(variacion) de espacio libre. El cambio incluye la actividad de otras apps."
    }

    func resumen(actual: Int64) -> String? {
        guard actual > 0 else { return nil }
        func variacion(_ n: Int64) -> String {
            (n < 0 ? "−" : (n > 0 ? "+" : "")) + Formato.bytes(abs(n))
        }
        let momento = fecha.formatted(date: .abbreviated, time: .shortened)
        return "Último Máximo · \(momento) · \(variacion(fin - inicio)) al terminar. "
            + "Desde entonces, \(variacion(actual - fin)) libres. Respecto al inicio, \(variacion(actual - inicio)). También influye el uso posterior."
    }

    /// Compatibilidad con el historial anterior. Solo acepta una fase de administrador
    /// inmediatamente seguida por el cierre normal de la sesión cuyo final se conoce.
    static func administradorAnterior(en preferencias: UserDefaults = .standard) -> Int64? {
        guard !Rutas.casaDePrueba, preferencias.object(forKey: clave) == nil,
              let fin = preferencias.object(forKey: LoteMaximo.claveUltimoLibre) as? NSNumber,
              fin.int64Value > 0, Rutas.real(Historial.registroURL) == Historial.registroURL.path else { return nil }
        let fd = open(Historial.registroURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var estado = stat()
        guard fstat(fd, &estado) == 0, estado.st_mode & S_IFMT == S_IFREG,
              estado.st_uid == getuid(), estado.st_size > 0 else { return nil }
        let n = min(16_384, Int(estado.st_size))
        var bytes = [UInt8](repeating: 0, count: n)
        guard pread(fd, &bytes, n, estado.st_size - Int64(n)) == n else { return nil }
        return administradorAnterior(texto: String(decoding: bytes, as: UTF8.self), fin: fin.int64Value)
    }

    static func administradorAnterior(texto: String, fin: Int64) -> Int64? {
        let filas = texto.split(separator: "\n").suffix(2).map { $0.split(separator: "\t", maxSplits: 3) }
        let formato = ISO8601DateFormatter()
        guard filas.count == 2, filas[0].count == 4, filas[1].count == 4,
              filas[0][1] == "modo máximo administrador", filas[1][1] == "orquestador máximo",
              let bytes = Int64(filas[0][2]), bytes >= 0,
              filas[1][3].contains("→ \(Formato.bytes(fin)) ("), filas[1][3].contains("detenido=false,"),
              let a = formato.date(from: String(filas[0][0])), let b = formato.date(from: String(filas[1][0])),
              (0...120).contains(b.timeIntervalSince(a)) else { return nil }
        return bytes
    }
}
