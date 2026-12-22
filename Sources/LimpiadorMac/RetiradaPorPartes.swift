import Darwin
import Foundation

/// Borra una lista de carpetas independientes, de una en una. Cada una sale entera de
/// su sitio antes de empezar a borrarse. Detener la limpieza, un archivo nuevo o un
/// paquete protegido dejan las demás como estaban, nunca una a medias en el proyecto.
enum RetiradaPorPartes {
    /// No se terminó de borrar. No cuenta como retirada ni suma espacio.
    struct Interrumpida {
        let ruta: String
        let motivo: BorradoVerificado.Fallo
        /// Dónde está lo que queda.
        let resto: String
    }

    struct Balance {
        /// Posiciones de la lista que se borraron enteras.
        var retiradas = Set<Int>()
        var ausentes = 0
        /// Siguen completas en su sitio.
        var conservadas: [(ruta: String, motivo: BorradoVerificado.Fallo)] = []
        var interrumpidas: [Interrumpida] = []
        /// Por qué no se siguió con el resto.
        var parada: BorradoVerificado.Fallo?

        /// Qué quedó a medias, por qué y dónde está.
        var pendientes: [String] {
            var frases = interrumpidas.prefix(3).map { i in
                "No se terminó de borrar \(Rutas.nombre(i.ruta)). \(i.motivo == parada ? "" : i.motivo.rawValue + " ")Lo que queda está en \(Formato.rutaCorta(i.resto))."
            }
            if interrumpidas.count > 3 { frases.append("Hay otras \(interrumpidas.count - 3) en el mismo caso.") }
            return frases
        }
    }

    static var carpeta: URL { Rutas.enHome("Library/Application Support/LimpiadorMac/retirando") }

    private static func utilizable() -> Bool {
        var s = stat()
        return lstat(carpeta.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid == getuid()
            && s.st_mode & 0o022 == 0 && Rutas.real(carpeta) == carpeta.path
    }

    private static func preparar() -> Bool {
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return utilizable()
    }

    /// Lo que dejó una retirada que se cortó, con el nombre provisional que le dio esta
    /// app. No se reconoce nada más de lo que pueda haber en esa carpeta.
    static func restos() -> [URL] {
        guard utilizable() else { return [] }
        return Rutas.hijos(carpeta).filter(esResto)
    }

    static func esResto(_ url: URL) -> Bool {
        var s = stat()
        return Rutas.padre(url.path) == carpeta.path && UUID(uuidString: url.lastPathComponent) != nil
            && lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid == getuid()
    }

    /// `cancelado` y `sigueLibre` se consultan entre partes. Una que ya empezó se termina
    /// siempre: dejarla a medias no conservaría nada útil. `abierta` recibe el sitio de antes y
    /// el de ahora, y se consulta con la parte ya fuera de su sitio. Con `apartar: false` cada una se
    /// borra en su sitio, para lo que no debe acabar nunca entre los restos sin valor.
    static func ejecutar(_ partes: [String], analizado: Date, protegerApps: Bool, apartar: Bool = true,
                         copias: [String: [CopiaExigida]] = [:], enlaces: BorradoVerificado.EnlacesPropios = .init(),
                         cancelado: () -> Bool,
                         sigueLibre: () -> Bool, abierta: ([String]) -> Bool = { _ in false },
                         avance: (Int, Int) -> Void = { _, _ in }) -> Balance {
        var r = Balance()
        guard preparar() else {
            r.parada = .incompleto
            return r
        }
        // Solo desaparece si quedó vacía.
        defer { rmdir(carpeta.path) }
        for (i, ruta) in partes.enumerated() {
            if cancelado() {
                r.parada = .cancelado
                break
            }
            var s = stat()
            if lstat(ruta, &s) != 0 && errno == ENOENT {
                r.ausentes += 1
                continue
            }
            avance(i + 1, partes.count)
            do {
                // Rechaza de antemano lo que no se podría borrar entero.
                let parte = try BorradoVerificado(URL(fileURLWithPath: ruta), analizado: analizado, protegerApps: protegerApps,
                                                  entera: true, enlaces: enlaces, cancelado: cancelado)
                func dejar(_ motivo: BorradoVerificado.Fallo) {
                    r.interrumpidas.append(.init(ruta: ruta, motivo: motivo, resto: parte.lugar))
                }
                // Lo que solo se borra porque hay otra copia igual.
                let suyas = copias.filter { $0.key == ruta || $0.key.hasPrefix(ruta + "/") }.values.joined()
                let aparte = apartar && parte.esCarpeta && Rutas.padre(ruta) != carpeta.path
                // Una carpeta se mira otra vez ya fuera de su sitio. Lo demás no se mueve y se mira ahora.
                guard sigueLibre(), aparte || !abierta([ruta]) else { throw BorradoVerificado.Fallo.enUso }
                if aparte {
                    try parte.apartar(en: carpeta.path)
                    // Un programa pudo abrirla entre la comprobación y el cambio de sitio. Desde
                    // entonces macOS da su ruta nueva.
                    guard sigueLibre(), !abierta([ruta, parte.lugar]) else {
                        if !parte.devolver() {
                            // Quien la abrió puede seguir guardando cosas dentro. La próxima pasada no la ofrece.
                            if !suyas.isEmpty || abierta([parte.lugar]) { parte.conservarAparte() }
                            dejar(.enUso)
                        }
                        throw BorradoVerificado.Fallo.enUso
                    }
                }
                do {
                    // Se miran todas antes de empezar.
                    guard suyas.allSatisfy(\.sigueIgual) else { throw BorradoVerificado.Fallo.copia }
                    try parte.ejecutar(copias: copias, cancelado: { false }, sigueLibre: { true })
                    r.retiradas.insert(i)
                } catch let fallo as BorradoVerificado.Fallo {
                    if parte.retirados == 0 && (!aparte || parte.devolver()) { throw fallo }
                    // Lo que queda puede ser lo único que hay de un archivo que cambió o que acaba de
                    // llegar. Vuelve a su sitio o se guarda donde la próxima pasada no lo ofrezca.
                    if aparte && (fallo != .copia || !parte.devolver(incompleta: true)) {
                        parte.conservarAparte()
                    }
                    dejar(fallo)
                }
            } catch let fallo as BorradoVerificado.Fallo {
                if fallo == .cancelado || fallo == .enUso {
                    r.parada = fallo
                    break
                }
                r.conservadas.append((ruta, fallo))
            } catch {
                r.conservadas.append((ruta, .incompleto))
            }
        }
        return r
    }
}
