import Foundation

/// Política del botón directo. El escáner identifica al dueño aunque no tenga
/// ventanas abiertas. Esta segunda comprobación limita la forma de cada ruta.
enum CacheAplicacionesMaximo {
    private static let navegadores: Set<String> = [
        "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Dev", "Google/Chrome Canary",
        "BraveSoftware/Brave-Browser", "BraveSoftware/Brave-Browser-Beta", "BraveSoftware/Brave-Browser-Nightly",
        "Chromium", "Microsoft Edge", "Microsoft Edge Beta", "Microsoft Edge Dev", "Microsoft Edge Canary",
        "Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX", "Arc/User Data"
    ]
    private static let electron: Set<String> = [
        "Antigravity", "Codex", "ChatGPT", "Claude", "Code", "Code - Insiders", "Cursor",
        "Windsurf", "Slack", "Discord", "discord", "Notion", "Obsidian", "obsidian", "Figma", "Teams"
    ]
    private static let internas: Set<String> = [
        "Cache", "Cache.noindex", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "Code Cache", "GrShaderCache",
        "GraphiteDawnCache", "ShaderCache", "DawnCache", "CachedData", "GPUPersistentCache",
        "CachedExtensionVSIXs", "CachedProfilesData", "CachedConfigurations", "OptGuidePredictionModels",
        "component_crx_cache", "extensions_crx_cache", "optimization_guide_model_store", "PnaclTranslationCache"
    ]
    private static let reservadas: Set<String> = [
        "bravesoftware", "google", "jetbrains", "firefox", "electron", "documents", "downloads", "desktop",
        "pictures", "music", "movies", "projects", "backup", "backups", "profiles", "default", "sessions",
        "service worker", "indexeddb", "local storage", "session storage", "webstorage", "cookies",
        "userdata", "user data", "cache", "data", "localhistory", "history", "passwords", "wallet"
    ]

    /// Junto a la caché de estas apps hay carpetas de complementos, conectores y programas con su nombre
    /// delante. De ellas solo valen las cachés conocidas y las que llevan el identificador de la app.
    private static let protegidas = ["claude", "chatgpt", "codex", "brave", "antigravity", "opencode"]

    static func admite(_ el: Elemento) -> Bool {
        guard el.categoria == .cachesApps, el.accion == .borrar, el.riesgo == .seguro,
              !el.contenido.esPersonal, !el.rutas.isEmpty else { return false }
        var claves = Set<String>()
        if case .app(_, let nombres) = el.enUso {
            // Una carpeta residual sin un ID asociado no prueba que un
            // directorio de nombre libre pertenezca a una aplicación.
            if nombres.contains(where: esBundle) || (el.dueno != nil && el.nombre == "Caché de \(el.dueno ?? "")") {
                claves = Set(nombres)
            }
        }
        return el.rutas.allSatisfy { reconocer($0, en: Rutas.home, claves: claves) }
    }

    static func cacheConocida(_ url: URL) -> Bool {
        reconocer(url, en: Rutas.home, claves: [])
    }

    static func esBundle(_ nombre: String) -> Bool {
        let n = nombre.lowercased()
        guard !n.hasPrefix("com.apple."), !n.hasSuffix(".shipit"), !n.hasSuffix(".app"),
              !n.hasSuffix(".sparkle"), !n.hasSuffix(".photoslibrary"), !n.hasSuffix(".bundle"),
              !n.hasSuffix(".pkg"), !n.hasSuffix(".backup") else { return false }
        return nombre.range(of: #"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*){2,}\z"#,
                            options: .regularExpression) != nil
    }

    private static func perfil(_ nombre: String) -> Bool {
        ["Default", "Guest Profile", "System Profile"].contains(nombre)
            || nombre.range(of: #"^Profile [0-9]+\z"#, options: .regularExpression) != nil
    }

    static func reconocer(_ url: URL, en casa: URL, claves: Set<String>) -> Bool {
        let biblioteca = casa.appendingPathComponent("Library")
        guard url.isFileURL, (url.host ?? "").isEmpty, url.path.hasPrefix(biblioteca.path + "/"),
              !url.path.contains("\0"), !url.pathComponents.contains(".."), !url.pathComponents.contains(".")
        else { return false }
        let piezas = url.pathComponents.dropFirst(biblioteca.pathComponents.count)
        guard let raiz = piezas.first, piezas.count >= 2, piezas.count <= 5,
              !piezas.contains(where: { $0.hasPrefix(".") || Seguridad.nombreProtegido($0) }) else { return false }
        var resto = Array(piezas.dropFirst())
        let nombre = resto[0]
        guard !Escaner.propios.contains(nombre) else { return false }
        let conocida = !nombre.contains(".") && claves.contains(nombre)
            && !reservadas.contains(nombre.lowercased()) && !perfil(nombre)
            && !protegidas.contains(where: nombre.lowercased().hasPrefix)
            && nombre.range(of: #"^[\p{L}\p{N}][\p{L}\p{N} _+-]{0,99}\z"#, options: .regularExpression) != nil
        let completa: Bool
        switch raiz {
        case "Caches" where resto.count == 1:
            guard Escaner.cachesDeApple[nombre] != nil || esBundle(nombre) || electron.contains(nombre)
                || ["Codex", "com.apple.python", "com.apple.Safari.SafeBrowsing", "familycircled"].contains(nombre)
                || conocida else { return false }
            completa = true
        case "Containers", "Group Containers":
            let final = raiz == "Containers" ? ["Data", "Library", "Caches"] : ["Library", "Caches"]
            guard esBundle(nombre), !nombre.lowercased().contains("com.apple."),
                  Array(resto.dropFirst()) == final else { return false }
            completa = true
        case "Application Support", "Caches":
            guard resto.count >= 2 else { return false }
            let hoja = resto.removeLast()
            let conPerfil = resto.count >= 2 && perfil(resto.last ?? "")
            if conPerfil { resto.removeLast() }
            let base = resto.joined(separator: "/")
            let navegador = navegadores.contains(base)
            guard navegador || (resto.count == 1 && (electron.contains(base) || esBundle(base) || conocida))
            else { return false }
            if base.hasPrefix("BraveSoftware/"), raiz == "Application Support" {
                guard (conPerfil && hoja == "adblock_cache") || CachesMaximo200.admiteInterna(url.path)
                    && internas.contains(hoja) else { return false }
            } else {
                // Los diccionarios de compresión de la red se descargan otra vez, también en las apps hechas con Electron.
                guard internas.contains(hoja) || (navegador && conPerfil && ["Shared Dictionary", "Webstore Downloads"].contains(hoja))
                    || (raiz == "Application Support" && !conPerfil && electron.contains(base) && hoja == "Shared Dictionary")
                else { return false }
            }
            completa = false
        default: return false
        }
        // Examinar también los padres si la hoja desapareció tras el análisis.
        // Un enlace colgante no cuenta como una carpeta ausente.
        var actual = biblioteca
        for pieza in [""] + Array(piezas) {
            if !pieza.isEmpty { actual.appendPathComponent(pieza) }
            var st = stat()
            guard lstat(actual.path, &st) == 0 else { return errno == ENOENT }
            guard st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(),
                  st.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        }
        guard Rutas.real(url) == url.path else { return false }
        if completa {
            // Una caché general puede contener un instalador o historial local. Deno guarda
            // en location_data las bases de datos de los programas que ejecuta.
            for hijo in ["LocalHistory", "org.sparkle-project.Sparkle", "pending", "update.zip", "Updates", "location_data",
                         "Service Worker", "IndexedDB", "Local Storage", "WebStorage", "Sessions", "Cookies",
                         "Login Data", "Bookmarks", "User Data", "Documents", "Backups", "Downloads"] {
                var st = stat()
                if lstat(url.appendingPathComponent(hijo).path, &st) == 0 || errno != ENOENT { return false }
            }
        }
        return true
    }
}
