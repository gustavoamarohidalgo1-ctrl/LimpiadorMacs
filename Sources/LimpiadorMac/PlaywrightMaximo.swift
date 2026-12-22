import Foundation
import Darwin
import Security
import CryptoKit

/// Una revisión de Playwright es compartida por todos sus clientes, incluso los
/// que dependen de una versión anterior. La antigüedad sola nunca autoriza retirarla.
enum PlaywrightMaximo {
    private static let ubicaciones = ["Library/Caches/ms-playwright", ".cache/ms-playwright"]
    private static let controles: Set<String> = ["INSTALLATION_COMPLETE", "DEPENDENCIES_VALIDATED"]
    private static let nombresComprimibles: Set<String> = [
        "icudtl.dat", "libEGL.dylib", "libGLESv2.dylib", "libaperitif.dylib", "libvk_swiftshader.dylib",
        "libvulkan.dylib", "libwidevinecdm.dylib", "v8_context_snapshot.arm64.bin", "v8_context_snapshot.x86_64.bin",
        "chrome_100_percent.pak", "chrome_200_percent.pak", "resources.pak", "locale.pak", "webui_code_cache.arm64.pak",
        "webui_code_cache.x86_64.pak", "headless_command_resources.pak", "headless_lib_data.pak", "headless_lib_strings.pak"
    ]
    private static let auxiliares: Set<String> = [
        "ABOUT", "Assets.car", "COPYING.LGPLv2.1", "Info.plist", "InfoPlist.strings", "LICENSE", "LICENSE.headless_shell",
        "Localizable.strings", "PkgInfo", "app.icns", "app_mode-Info.plist", "app_mode_loader", "chrome_crashpad_handler",
        "com.google.chrome.for.testing.manifest", "content.js", "gdocs_script.js", "gpu_shader_cache.bin", "install.sh",
        "iwa-key-distribution.pb", "manifest.json", "preloaded_data.pb", "product_logo_32.png",
        "reading_mode_gdocs_helper_manifest.json", "scripting.sdef", "vk_swiftshader_icd.json", "web_app_shortcut_copier",
        "CodeResources"
    ]
    private static let carpetasDistribucion: Set<String> = [
        "Contents", "Frameworks", "Helpers", "IwaKeyDistribution", "Libraries", "MEIPreload", "MacOS", "Resources",
        "Versions", "WidevineCdm", "_platform_specific", "accessibility", "com.google.chrome.for.testing.manifest",
        "mac_arm64", "mac_x64", "reading_mode_gdocs_helper", "resources", "_CodeSignature"
    ]
    private static let navegadores = ["Google Chrome for Testing", "Chromium"]
    private static let ayudantes = Set(navegadores.flatMap { nombre in
        ["", " (Alerts)", " (GPU)", " (Renderer)"].map { nombre + " Helper" + $0 }
    })
    private static let descanso: TimeInterval = 2 * 3600
    private static let reposoParaRetirar: TimeInterval = 3 * 86_400

    static func revision(_ nombre: String) -> (tipo: String, numero: String)? {
        guard let i = nombre.lastIndex(of: "-") else { return nil }
        let tipo = String(nombre[..<i]), numero = String(nombre[nombre.index(after: i)...])
        guard ["chromium", "chromium_headless_shell", "ffmpeg"].contains(tipo),
              numero.range(of: #"^[1-9][0-9]{0,8}\z"#, options: .regularExpression) != nil else { return nil }
        return (tipo, numero)
    }

    /// Incluye las revisiones alternativas por plataforma. Ante un formato
    /// desconocido, se conserva toda la instalación para evitar falsos huérfanos.
    static func referencias(_ datos: Data) -> Set<String>? {
        guard let json = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let lista = json["browsers"] as? [[String: Any]], !lista.isEmpty else { return nil }
        var usadas = Set<String>()
        for item in lista {
            guard let nombre = item["name"] as? String else { return nil }
            let tipo = nombre.replacingOccurrences(of: "-", with: "_")
            guard ["chromium", "chromium_headless_shell", "ffmpeg"].contains(tipo) else { continue }
            guard let numero = item["revision"] as? String else { return nil }
            var numeros = [numero]
            if let valor = item["revisionOverrides"] {
                guard let otros = valor as? [String: String] else { return nil }
                numeros += otros.values
            }
            for n in numeros {
                let clave = tipo + "-" + n
                guard revision(clave) != nil else { return nil }
                usadas.insert(clave)
                // Hay clientes que solo declaran chromium en su manifiesto.
                if tipo == "chromium" { usadas.insert("chromium_headless_shell-" + n) }
            }
        }
        return usadas.isEmpty ? nil : usadas
    }

    private static func directorio(_ ruta: String) -> Bool {
        BibliotecaDePrueba.propio(ruta, carpeta: true) && Rutas.real(URL(fileURLWithPath: ruta)) == ruta
    }

    private static func hijos(_ ruta: String) -> [String]? {
        guard directorio(ruta), let hijos = try? FileManager.default.contentsOfDirectory(atPath: ruta),
              hijos.count <= 4096 else { return nil }
        return hijos.sorted()
    }

    // El índice no siempre desciende en aplicaciones ni en paquetes de Node.
    // Repetir esta consulta al ejecutar incluye clientes instalados después del análisis.
    private static func clientesIntegrados() -> Set<String> {
        let ubicaciones = ["/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules/playwright-core",
            Rutas.enHome(".cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules/playwright-core").path]
        return Set(ubicaciones.filter { ruta in
            var estado = stat()
            return lstat(ruta, &estado) == 0 || errno != ENOENT
        })
    }

    /// Solo leer clientes locales e identificados. Los enlaces de Playwright son
    /// ficheros de texto que contienen la ruta del paquete, no enlaces de Unix.
    static func huerfanas(cache: String, casa: String, clientes: Set<String>,
                          entorno: [String: String]) -> Set<String> {
        inventarioClientes(cache: cache, casa: casa, clientes: clientes, entorno: entorno)?.candidatas ?? []
    }

    struct InventarioClientes {
        let candidatas: Set<String>
        let sello: Data
    }

    /// Se comprueban las referencias al ejecutar, incluso cuando dos manifiestos
    /// distintos dejan las mismas revisiones candidatas. Retirar una revisión hermana
    /// en el mismo lote no cambia el sello de los clientes.
    static func inventarioClientes(cache: String, casa: String, clientes: Set<String>,
                          entorno: [String: String]) -> InventarioClientes? {
        guard !entorno.keys.contains(where: { $0.uppercased().hasPrefix("PLAYWRIGHT_") || $0.uppercased().hasPrefix("PW_") }),
              let instaladas = hijos(cache), let links = hijos(cache + "/.links"),
              !links.isEmpty, links.count <= 256, clientes.count <= 512 else { return nil }
        var sello = SHA256()
        func leer(_ ruta: String, maximo: Int) -> Data? {
            var estado = stat()
            guard BibliotecaDePrueba.propio(ruta, carpeta: false), lstat(ruta, &estado) == 0,
                  let datos = ProgramaMaximo.leer(ruta, maximo: maximo, estado: estado) else { return nil }
            sello.update(data: OportunidadesMaximo.identidad(ruta, estado))
            sello.update(data: datos)
            return datos
        }
        var existentes = clientes
        var ausentes = 0
        for nombre in links {
            let enlace = cache + "/.links/" + nombre
            guard nombre.range(of: #"^[a-f0-9]{40}\z"#, options: .regularExpression) != nil,
                  let d = leer(enlace, maximo: Int(MAXPATHLEN)),
                  let texto = String(data: d, encoding: .utf8) else { return nil }
            let ruta = texto.trimmingCharacters(in: .newlines)
            guard ruta.hasPrefix(casa + "/") || ruta.hasPrefix("/Applications/"),
                  ruta.hasSuffix("/playwright-core") || ruta.hasSuffix("/playwright/driver/package"),
                  !ruta.contains("\0"), !ruta.contains("\n"), !ruta.contains("\r"),
                  URL(fileURLWithPath: ruta).standardizedFileURL.path == ruta else { return nil }
            var s = stat()
            if lstat(ruta, &s) != 0 {
                guard errno == ENOENT, ruta.hasPrefix(casa + "/") else { return nil }
                ausentes += 1
            } else {
                guard directorio(ruta) else { return nil }
                existentes.insert(ruta)
            }
        }
        guard ausentes > 0 else { return nil }
        var usadas = Set<String>()
        for cliente in existentes.sorted() {
            guard directorio(cliente),
                  let datos = leer(cliente + "/browsers.json", maximo: 256_000),
                  let refs = referencias(datos) else { return nil }
            usadas.formUnion(refs)
        }
        // Una referencia rota por sí sola no demuestra qué versión utilizaba.
        guard hijos(cache + "/.links") == links else { return nil }
        let candidatas = Set(instaladas.filter { nombre in
            guard let rev = revision(nombre), !usadas.contains(nombre) else { return false }
            return usadas.contains { revision($0)?.tipo == rev.tipo }
        })
        return InventarioClientes(candidatas: candidatas, sello: Data(sello.finalize()))
    }

    /// El evaluador y cada lote consultan este uso. La retirada conserva el
    /// bloqueo estricto de toda la carpeta, incluso para archivos de idioma.
    static func usoCompresion(_ raiz: String) -> EnUso {
        .rutas(nombre: "Compresión de Playwright", raiz: raiz)
    }

    /// La ruta del ejecutable se obtuvo del kernel, no del nombre del proceso.
    /// El sistema conserva mapeado el texto de las alertas aun sin navegador.
    /// El inventario verifica su contenido, pero nunca autoriza comprimirlo.
    private static func soloTextoDeAlertas(_ raiz: String, _ procesos: Procesos) -> Bool {
        let pids = procesos.abiertos.procesos(dentroDe: raiz)
        guard revision(Rutas.nombre(raiz))?.tipo == "chromium",
              Rutas.nombre(Rutas.padre(raiz)) == "ms-playwright",
              pids.count == 1, let pid = pids.first, pid > 1,
              let binario = procesos.abiertos.ejecutablesChromium[pid],
              binario == "/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter",
              procesos.programas.first(where: { $0.pid == pid })?.ruta == binario,
              !procesos.programas.contains(where: { $0.ruta == raiz || $0.ruta.hasPrefix(raiz + "/") }),
              let abiertas = procesos.abiertos.directasChromium[pid] else { return false }
        let dentro = abiertas.filter { $0 == raiz || $0.hasPrefix(raiz + "/") }
        guard dentro.count == 1, let archivo = dentro.first, archivo != raiz,
              Rutas.real(URL(fileURLWithPath: archivo)) == archivo,
              let e = Compresor.EstadoArchivo(ruta: archivo), e.esRegular, e.enlaces == 1, e.dueno == getuid(),
              e.modo & 0o6111 == 0, e.banderas & Clonador.banderasProhibidas == 0 else { return false }
        let relativa = String(archivo.dropFirst(raiz.count + 1))
        return relativa.range(of: #"^chrome-mac-(arm64|x64)/Google Chrome for Testing\.app/Contents/Frameworks/Google Chrome for Testing Framework\.framework/Versions/[0-9]+(\.[0-9]+){3}/Helpers/Google Chrome for Testing Helper \(Alerts\)\.app/Contents/Resources/[a-zA-Z0-9_-]{2,24}\.lproj/InfoPlist\.strings\z"#, options: .regularExpression) != nil
    }

    static func libre(_ raiz: String, procesos: Procesos, comprimir: Bool = false) -> Bool {
        let cache = Rutas.padre(raiz)
        guard procesos.fiable, revision(Rutas.nombre(raiz)) != nil, directorio(raiz),
              procesos.usando(raiz) == nil || (comprimir && soloTextoDeAlertas(raiz, procesos)),
              procesos.usando(cache + "/.links") == nil,
              let nombres = hijos(cache),
              !nombres.contains(where: { $0 == "__dirlock" || $0.hasSuffix(".lock") || $0.hasSuffix(".download") })
        else { return false }
        let prefijo = cache.lowercased() + "/"
        for linea in procesos.lineas where linea.lowercased().contains("playwright") {
            // Si no podemos asociar el proceso exclusivamente a una revisión
            // hermana, podría estar cambiando la instalación compartida.
            let partes = linea.lowercased().components(separatedBy: prefijo)
            guard partes.count > 1, !partes.contains(where: { $0.contains("playwright") }),
                  partes.dropFirst().allSatisfy({ parte in
                      guard let i = parte.firstIndex(of: "/") else { return false }
                      let nombre = String(parte[..<i])
                      return nombre != Rutas.nombre(raiz) && revision(nombre) != nil && nombres.contains(nombre)
                  }) else { return false }
        }
        return true
    }

    /// Conservar firmas completas. Chrome for Testing también se distribuye con
    /// firmas del enlazador sin sello de recursos. Solo en ese caso se verifican
    /// las páginas de cada binario y se coteja por separado el inventario.
    private static func firma(_ ruta: String, sinSello: Bool) -> Data? {
        var codigo: SecStaticCode?
        var datos: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: ruta) as CFURL, [], &codigo) == errSecSuccess,
              let codigo,
              SecCodeCopySigningInformation(codigo, SecCSFlags(rawValue: kSecCSSigningInformation), &datos) == errSecSuccess,
              let info = datos as? [String: Any], let hash = info[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty
        else { return nil }
        var opciones = kSecCSStrictValidate | kSecCSCheckAllArchitectures
        let enlazador = SecCodeSignatureFlags.adhoc.rawValue | SecCodeSignatureFlags.linkerSigned.rawValue
        if sinSello, (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value == enlazador {
            opciones |= kSecCSDoNotValidateResources
        }
        guard SecStaticCodeCheckValidity(codigo, SecCSFlags(rawValue: opciones), nil) == errSecSuccess else { return nil }
        return hash
    }

    fileprivate struct Inventario: Hashable, Sendable {
        let sello: Data
        let contenido: Data
        let archivos: Set<String>
        let ultimo: Date
        let bytes: Int64
        let soloDistribucion: Bool
    }

    private static func carpetaConocida(_ nombre: String) -> Bool {
        carpetasDistribucion.contains(nombre)
            || navegadores.contains(where: { nombre == $0 + ".app" || nombre == $0 + " Framework.framework" })
            || (nombre.hasSuffix(".app") && ayudantes.contains(String(nombre.dropLast(4))))
            || nombre.range(of: #"^([0-9]+(\.[0-9]+){3}|[a-zA-Z0-9_\-]{2,24}\.lproj)\z"#, options: .regularExpression) != nil
    }

    /// Solo los binarios y recursos de la distribución, nunca perfiles, controles,
    /// registros o instaladores. Una pieza extra impide proponer la carpeta entera.
    static func recurso(_ ruta: String, tipo: String) -> Bool {
        let nombre = Rutas.nombre(ruta)
        if tipo == "ffmpeg" { return ruta == "ffmpeg-mac" }
        if tipo == "chromium_headless_shell" {
            return !ruta.contains("/") && (["chrome-headless-shell", "headless_shell"].contains(nombre)
                || nombresComprimibles.contains(nombre))
        }
        guard tipo == "chromium" else { return false }
        if navegadores.contains(nombre) { return ruta == "Contents/MacOS/" + nombre }
        guard ruta.hasPrefix("Contents/Frameworks/"),
              ruta.split(separator: "/").dropLast().allSatisfy({ carpetaConocida(String($0)) }) else { return false }
        return navegadores.contains(where: { nombre == $0 + " Framework" }) || nombresComprimibles.contains(nombre)
    }

    private static func inventario(_ raiz: String) -> Inventario? {
        guard let rev = revision(Rutas.nombre(raiz)), let lista = hijos(raiz),
              lista.contains("INSTALLATION_COMPLETE"), let base = Compresor.EstadoArchivo(ruta: raiz) else { return nil }
        let piezas = Set(lista).subtracting(controles)
        let principal: String
        let paquete: String
        var app: String?
        switch rev.tipo {
        case "chromium":
            guard piezas.count == 1, let dir = piezas.first,
                  ["chrome-mac-arm64", "chrome-mac-x64", "chrome-mac"].contains(dir),
                  let nombres = hijos(raiz + "/" + dir),
                  let nombre = nombres.first(where: { ["Google Chrome for Testing.app", "Chromium.app"].contains($0) }),
                  Set(nombres).isSubset(of: [nombre, "resources", "ABOUT"]) else { return nil }
            paquete = raiz + "/" + dir + "/" + nombre
            app = paquete
            principal = paquete + "/Contents/MacOS/" + String(nombre.dropLast(4))
        case "chromium_headless_shell":
            guard piezas.count == 1, let dir = piezas.first,
                  ["chrome-headless-shell-mac-arm64", "chrome-headless-shell-mac-x64", "chrome-mac", "chrome-mac-arm64"].contains(dir)
            else { return nil }
            paquete = raiz + "/" + dir
            principal = paquete + (dir.hasPrefix("chrome-headless-shell") ? "/chrome-headless-shell" : "/headless_shell")
        default:
            guard piezas.contains("ffmpeg-mac"), piezas.isSubset(of: ["ffmpeg-mac", "COPYING.LGPLv2.1"]) else { return nil }
            paquete = raiz
            principal = raiz + "/ffmpeg-mac"
        }
        guard directorio(paquete), BibliotecaDePrueba.propio(principal, carpeta: false),
              Rutas.real(URL(fileURLWithPath: principal)) == principal else { return nil }
        var metadatos = SHA256(), contenido = SHA256(), permitidos = Set<String>()
        var pila = [raiz], fechas = 0, bytes: Int64 = 0, total = 0, soloDistribucion = true
        var principalVisto = false, sellado = false
        while let ruta = pila.popLast() {
            total += 1
            let nombre = Rutas.nombre(ruta)
            guard total < 12_000, !nombre.hasPrefix("."), !Seguridad.nombreProtegido(nombre),
                  !nombre.contains("\n"), !nombre.contains("\t"), !nombre.contains("\u{fffd}"),
                  let e = Compresor.EstadoArchivo(ruta: ruta), e.dueno == getuid(), e.dispositivo == base.dispositivo,
                  e.banderas & Clonador.banderasProhibidas == 0 else { return nil }
            let tipo = e.modo & S_IFMT
            let sello = "\(ruta)\0\(e.dispositivo) \(e.inodo) \(e.tamano) \(e.modo) \(e.grupo) \(e.banderas) \(e.modificado.s) \(e.modificado.ns) \(e.cambiado.s) \(e.cambiado.ns)\n"
            metadatos.update(data: Data(sello.utf8))
            contenido.update(data: Data("\(ruta)\0\(e.modo) \(e.grupo)\n".utf8))
            fechas = max(fechas, e.modificado.s, e.cambiado.s)
            if tipo == S_IFLNK {
                // Solo los alias internos estándar del framework de Chromium.
                guard let app, ruta.hasPrefix(app + "/Contents/Frameworks/"), ruta.contains(".framework/"),
                      let destino = try? FileManager.default.destinationOfSymbolicLink(atPath: ruta),
                      !destino.hasPrefix("/"), !destino.split(separator: "/").contains(".."),
                      Rutas.real(URL(fileURLWithPath: ruta)).hasPrefix(app + "/Contents/Frameworks/") else { return nil }
                contenido.update(data: Data(destino.utf8))
                continue
            }
            guard e.modo & 0o6022 == 0 else { return nil }
            if tipo == S_IFDIR {
                guard !["Default", "User Data", "Cache", "Local Storage", "Profiles", "Crashpad", "Updates"].contains(nombre),
                      !nombre.hasPrefix("Profile "), let nombres = hijos(ruta),
                      nombres.count + total + pila.count < 12_000 else { return nil }
                if nombre == "_CodeSignature" { sellado = true }
                if ruta != raiz, ruta != paquete, ruta != Rutas.padre(paquete), !carpetaConocida(nombre) {
                    soloDistribucion = false
                }
                pila += nombres.reversed().map { ruta + "/" + $0 }
                continue
            }
            guard e.esRegular, e.enlaces == 1, e.tamano >= 0, e.tamano <= 2_000_000_000 - bytes,
                  Rutas.real(URL(fileURLWithPath: ruta)) == ruta else { return nil }
            bytes += e.tamano
            if controles.contains(nombre) {
                guard Rutas.padre(ruta) == raiz, e.tamano == 0 else { return nil }
                continue
            }
            let relativa = ruta.hasPrefix(paquete + "/") ? String(ruta.dropFirst(paquete.count + 1)) : ""
            if recurso(relativa, tipo: rev.tipo), !Compresor.esArchivoCriticoDeApp(ruta, raizApp: app) {
                permitidos.insert(ruta)
            } else if !auxiliares.contains(nombre) && !ayudantes.contains(nombre) {
                soloDistribucion = false
            }
            if e.modo & 0o111 != 0 && nombre != "install.sh" || nombre.hasSuffix(".dylib") {
                guard let hash = firma(ruta, sinSello: app != nil && !Rutas.existe(paquete + "/Contents/_CodeSignature")) else { return nil }
                contenido.update(data: hash)
                if ruta == principal {
                    principalVisto = true
                    fechas = max(fechas, e.accedido.s)
                }
            } else {
                guard let hash = Huella.sha256(URL(fileURLWithPath: ruta)) else { return nil }
                contenido.update(data: Data(hash.utf8))
            }
        }
        guard principalVisto, let fin = Compresor.EstadoArchivo(ruta: raiz), fin.sinCambios(desde: base) else { return nil }
        if let app, sellado, FirmaDeCodigo.comprobar(app) != .valida { return nil }
        return Inventario(sello: Data(metadatos.finalize()), contenido: Data(contenido.finalize()),
                          archivos: permitidos, ultimo: Date(timeIntervalSince1970: Double(fechas + 1)),
                          bytes: bytes, soloDistribucion: soloDistribucion)
    }

    struct Plan: Hashable, Sendable {
        let raiz: String
        fileprivate let inicial: Inventario
        fileprivate let clientes: Set<String>
        fileprivate let prevision: PrevisionCompresion?
        fileprivate var selloClientes: Data? = nil
        private var cache: String { Rutas.padre(raiz) }
        fileprivate var uso: EnUso {
            prevision == nil ? .rutas(nombre: "Playwright", raiz: raiz) : usoCompresion(raiz)
        }
        fileprivate var compresion: Compresion { Compresion(raices: [raiz], minDias: descanso / 86_400, apps: true) }

        func sinActividad(_ procesos: Procesos) -> Bool {
            libre(raiz, procesos: procesos, comprimir: prevision != nil)
        }

        /// También se puede repetir durante la retirada, cuando el contenido
        /// ya es parcial y volver a verificar la firma no sería posible.
        func clientesVigentes() -> Bool {
            guard prevision == nil, let selloClientes,
                  let actual = inventarioClientes(cache: cache, casa: Rutas.home.path,
                      clientes: clientes.union(clientesIntegrados()), entorno: ProcessInfo.processInfo.environment)
            else { return false }
            return actual.sello == selloClientes && actual.candidatas.contains(Rutas.nombre(raiz))
        }

        func permite(_ el: Elemento, maximo: Bool, procesos: Procesos) -> Bool {
            guard maximo, !el.desmarcadoAMano, el.playwright == self, el.rutas.map(\.path) == [raiz], el.enUso == uso,
                  ubicaciones.contains(where: { Rutas.enHome($0).path == cache }),
                  sinActividad(procesos), inventario(raiz) == inicial else { return false }
            if let prevision {
                return el.accion == .comprimir(compresion) && el.prevision === prevision
                    && el.nivel == .maximo && el.riesgo == .seguro
            }
            return clientesVigentes() && ArchivosMaximo.opcional(el) && el.nivel == .nunca
                && el.vaSiempreALaPapelera && inicial.soloDistribucion
                && Date().timeIntervalSince(inicial.ultimo) >= reposoParaRetirar
        }

        func verificarFinal(_ resultado: Compresor.Resultado, procesos: Procesos,
                            errores: inout [String], registro: inout [String]) -> Bool {
            if let final = inventario(raiz), final.contenido == inicial.contenido { return true }
            errores.append("Playwright · No se pudo confirmar la firma o el inventario final. Se excluye el ahorro.")
            guard sinActividad(procesos), let prevision else { return false }
            let autorizadas = Set(prevision.archivos.map(\.ruta))
            let vuelta = Compresor.descomprimir(resultado.archivos.filter { autorizadas.contains($0) },
                                                raiz: raiz, apps: true, enUso: {
                sinActividad(Procesos.capturar()) ? nil : "Playwright"
            })
            registro.append("descomprimido\t\(vuelta.aumento)\t\(raiz) (verificación de Playwright)")
            if vuelta.comprimidos != resultado.archivos.count || inventario(raiz)?.contenido != inicial.contenido {
                errores.append("Playwright · No se pudo confirmar la reversión completa. Revisa la instalación antes de reutilizarla.")
            }
            return false
        }
    }

    static func elementos(_ c: Contexto, ahora: Date = Date()) -> [Elemento] {
        let caches = ubicaciones.map { Rutas.enHome($0).path }.filter(directorio)
        guard !caches.isEmpty else { return [] }
        var clientes = Set(c.indice.carpetas.keys.filter {
            $0.hasSuffix("/playwright-core") || $0.hasSuffix("/playwright/driver/package")
        })
        clientes.formUnion(clientesIntegrados())
        var resultado = [Elemento]()
        for cache in caches {
            let referencias = inventarioClientes(cache: cache, casa: Rutas.home.path, clientes: clientes,
                                       entorno: ProcessInfo.processInfo.environment)
            for nombre in (hijos(cache) ?? []).filter({ revision($0) != nil }).prefix(64) {
                let raiz = cache + "/" + nombre
                guard libre(raiz, procesos: c.procesos, comprimir: true),
                      let inv = inventario(raiz), ahora.timeIntervalSince(inv.ultimo) >= descanso else { continue }
                let url = URL(fileURLWithPath: raiz)
                let plan = Plan(raiz: raiz, inicial: inv, clientes: clientes, prevision: nil, selloClientes: referencias?.sello)
                if referencias?.candidatas.contains(nombre) == true, inv.soloDistribucion, ahora.timeIntervalSince(inv.ultimo) >= reposoParaRetirar,
                   plan.sinActividad(c.procesos) {
                    var el = Elemento(nombre: "Revisar Playwright · \(nombre)",
                        detalle: "Hay un cliente ausente y los manifiestos locales revisados apuntan a otras revisiones.",
                        consecuencia: "Se moverá a la Papelera. Un cliente externo podría necesitar reinstalar esta revisión con Playwright.",
                        rutas: [url], ultimoUso: inv.ultimo, categoria: .desarrollo, riesgo: .revisar,
                        motivos: [.info("archivebox", "Revisión opcional", "Se conservan los clientes, perfiles y demás versiones.")],
                        enUso: plan.uso, dueno: "Playwright", nivel: .nunca, costes: [.descarga(bytes: inv.bytes)],
                        cambioAnalizado: inv.ultimo)
                    el.playwright = plan
                    resultado.append(el)
                }
                let b = Compresor.buscar(plan.compresion, abiertos: c.procesos.abiertos, ahora: ahora)
                let candidatos = b.candidatos.filter { inv.archivos.contains($0.ruta) }
                let previs = PrevisionCompresion(candidatos.map {
                    .init(ruta: $0.ruta, ahorro: $0.ahorro, estado: $0.estado)
                }, ocupan: candidatos.reduce(0) { $0 + $1.estado.ocupa })
                guard previs.ahorro > 0 else { continue }
                var el = Elemento(nombre: "Comprimir Playwright · \(nombre)",
                    detalle: "Se conservan el navegador o la herramienta y todos sus clientes.",
                    consecuencia: "Se comparan los archivos byte a byte y se verifican las firmas y los recursos antes y después.",
                    rutas: [url], tamanoFijo: previs.ahorro, ultimoUso: inv.ultimo,
                    categoria: .comprimir, riesgo: .seguro, seleccionado: true, accion: .comprimir(plan.compresion),
                    motivos: [.bien("archivebox", "Compresión APFS", "Se mantiene la instalación para trabajar sin conexión.")],
                    enUso: usoCompresion(raiz), dueno: "Playwright", nivel: .maximo, costes: [.tiempoCPU], prevision: previs)
                el.playwright = Plan(raiz: raiz, inicial: inv, clientes: clientes, prevision: previs)
                resultado.append(el)
            }
        }
        return resultado
    }
}
