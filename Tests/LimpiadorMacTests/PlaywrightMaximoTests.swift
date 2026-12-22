import Foundation
import XCTest
@testable import LimpiadorMac

final class PlaywrightMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private let manifiesto = Data("""
        {"browsers":[{"name":"chromium","revision":"1258","revisionOverrides":{"mac":"1234"}},
        {"name":"ffmpeg","revision":"1013"}]}
        """.utf8)

    private func entorno(_ comprobar: (String, String, String) throws -> Void) throws {
        let casa = Rutas.tmp + "/lm-test." + UUID().uuidString
        let cache = casa + "/ms-playwright"
        let cliente = casa + "/node_modules/playwright-core"
        try fm.createDirectory(atPath: casa, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(atPath: casa) }
        for ruta in [cliente, cache + "/.links", cache + "/chromium-1259",
                     cache + "/chromium_headless_shell-1259", cache + "/ffmpeg-1013", cache + "/firefox-1"] {
            try fm.createDirectory(atPath: ruta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try manifiesto.write(to: URL(fileURLWithPath: cliente + "/browsers.json"))
        try comprobar(casa, cache, cliente)
    }

    func testReconoceSoloRevisionesNumericasYRecursosDeDistribucion() {
        for nombre in ["chromium-1259", "chromium_headless_shell-1259", "ffmpeg-1013"] {
            XCTAssertNotNil(PlaywrightMaximo.revision(nombre))
        }
        for nombre in ["chromium-0", "chromium-01", "chromium-1.old", "chromium-1/..", "chromium-1\n",
                       "chromium_headless_shell-", "ffmpeg-1234567890", "webkit-1", ".links"] {
            XCTAssertNil(PlaywrightMaximo.revision(nombre))
        }
        XCTAssertTrue(PlaywrightMaximo.recurso("ffmpeg-mac", tipo: "ffmpeg"))
        XCTAssertTrue(PlaywrightMaximo.recurso("chrome-headless-shell", tipo: "chromium_headless_shell"))
        XCTAssertTrue(PlaywrightMaximo.recurso("Contents/MacOS/Google Chrome for Testing", tipo: "chromium"))
        for ruta in ["INSTALLATION_COMPLETE", "DEPENDENCIES_VALIDATED", "Default/cache.pak", ".links",
                     "Contents/_CodeSignature/CodeResources", "Contents/Frameworks/Profile 1/data.pak"] {
            for tipo in ["chromium", "chromium_headless_shell", "ffmpeg"] {
                XCTAssertFalse(PlaywrightMaximo.recurso(ruta, tipo: tipo))
            }
        }
    }

    func testRespetaRevisionesAlternativasYVersionesAntiguas() {
        XCTAssertEqual(PlaywrightMaximo.referencias(manifiesto),
                       ["chromium-1258", "chromium-1234", "chromium_headless_shell-1258",
                        "chromium_headless_shell-1234", "ffmpeg-1013"])
        let shell = Data(#"{"browsers":[{"name":"chromium-headless-shell","revision":"1259"}]}"#.utf8)
        XCTAssertEqual(PlaywrightMaximo.referencias(shell), ["chromium_headless_shell-1259"])
        for texto in ["", "{}", #"{"browsers":[]}"#, #"{"browsers":[{"name":"ffmpeg","revision":1013}]}"#,
                      #"{"browsers":[{"name":"chromium","revision":"1259","revisionOverrides":[]} ]}"#] {
            XCTAssertNil(PlaywrightMaximo.referencias(Data(texto.utf8)))
        }
    }

    func testUnClienteRotoSoloNoBastaYUnoVivoPuedeProtegerUnaRevision() throws {
        try entorno { casa, cache, cliente in
            func candidatas(_ entorno: [String: String] = [:]) -> Set<String> {
                PlaywrightMaximo.huerfanas(cache: cache, casa: casa, clientes: [cliente], entorno: entorno)
            }
            XCTAssertTrue(candidatas().isEmpty)
            let roto = URL(fileURLWithPath: cache + "/.links/" + String(repeating: "a", count: 40))
            try Data((casa + "/antiguo/playwright-core").utf8).write(to: roto)
            XCTAssertTrue(PlaywrightMaximo.huerfanas(cache: cache, casa: casa, clientes: [], entorno: [:]).isEmpty)
            XCTAssertEqual(candidatas(), ["chromium-1259", "chromium_headless_shell-1259"])
            XCTAssertTrue(candidatas(["PLAYWRIGHT_BROWSERS_PATH": "0"]).isEmpty)
            XCTAssertTrue(candidatas(["PLAYWRIGHT_SKIP_BROWSER_GC": "1"]).isEmpty)
            let vivo = casa + "/otro/playwright-core"
            try fm.createDirectory(atPath: vivo, withIntermediateDirectories: true)
            let link = URL(fileURLWithPath: cache + "/.links/" + String(repeating: "b", count: 40))
            try Data(vivo.utf8).write(to: link)
            XCTAssertTrue(candidatas().isEmpty)
            let manifiesto = URL(fileURLWithPath: vivo + "/browsers.json")
            try Data(#"{"browsers":[{"name":"chromium","revision":"1259"}]}"#.utf8).write(to: manifiesto)
            XCTAssertTrue(candidatas().isEmpty)
            try Data("{}".utf8).write(to: manifiesto)
            XCTAssertTrue(candidatas().isEmpty)
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: roto.path)
            XCTAssertTrue(candidatas().isEmpty)
        }
    }

    func testActividadActualizacionYCapturaIncompletaImpidenCambios() throws {
        try entorno { _, cache, _ in
            var procesos = Procesos()
            let raiz = cache + "/chromium-1259"
            XCTAssertTrue(PlaywrightMaximo.libre(raiz, procesos: procesos))
            procesos.fiable = false
            XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: procesos))
            procesos.fiable = true
            procesos.lineas = ["node /tmp/playwright-core/cli.js install"]
            XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: procesos))
            procesos.lineas = [raiz + "/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"]
            XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: procesos))
            XCTAssertTrue(PlaywrightMaximo.libre(cache + "/ffmpeg-1013", procesos: procesos))
            procesos.lineas = []
            try fm.createDirectory(atPath: cache + "/__dirlock", withIntermediateDirectories: false)
            XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: procesos))
        }
    }

    func testSoloElTextoDeAlertasPuedeSeguirAbiertoAlComprimir() throws {
        try entorno { _, cache, _ in
            let raiz = cache + "/chromium-1259"
            let recurso = "Contents/Frameworks/Google Chrome for Testing Framework.framework/Versions/160.0.8195.19/Helpers/Google Chrome for Testing Helper (Alerts).app/Contents/Resources/base.lproj/InfoPlist.strings"
            let texto = raiz + "/chrome-mac-arm64/Google Chrome for Testing.app/" + recurso
            let archivo = URL(fileURLWithPath: texto)
            try fm.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 96).write(to: archivo)
            let binario = "/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter"
            func captura(_ rutas: [String], otro: Bool = false, falso: Bool = false, completa: Bool = true) -> Procesos {
                var p = Procesos()
                var apps: [String: Procesos.InfoApp] = [:]
                p.programas = [.init(pid: 91223, ruta: binario, apps: &apps)]
                p.abiertos = ArchivosAbiertos.indexar(pids: otro ? [91223, 91224] : [91223],
                    nombres: [91223: "NotificationCenter"], terminales: [], todos: completa,
                    ejecutableChromium: { _ in falso ? "/tmp/NotificationCenter" : binario }) { _ in (nil, rutas) }
                return p
            }
            let p = captura([texto])
            let uso = PlaywrightMaximo.usoCompresion(raiz)
            XCTAssertFalse(PlaywrightMaximo.recurso(recurso, tipo: "chromium"))
            XCTAssertNotNil(p.usando(raiz))
            XCTAssertNotNil(p.quienUsa(.rutas(nombre: "Playwright", raiz: raiz)))
            XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: p))
            XCTAssertTrue(PlaywrightMaximo.libre(raiz, procesos: p, comprimir: true))
            XCTAssertNil(p.quienUsa(uso))
            var el = Elemento(nombre: "Compresión de prueba", detalle: "", consecuencia: "",
                rutas: [URL(fileURLWithPath: raiz)], categoria: .comprimir, riesgo: .seguro,
                seleccionado: true, accion: .comprimir(Compresion(raices: [raiz], minDias: 1, apps: true)), enUso: uso)
            Evaluador.evaluar(&el, Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: p, accesoTotal: false))
            XCTAssertFalse(el.abiertoAhora)
            for bloqueo in [captura([texto], otro: true), captura([texto], falso: true),
                            captura([texto], completa: false), captura([texto, raiz]),
                            captura([texto, raiz + "/otro"]), captura([raiz + "/InfoPlist.strings"])] {
                XCTAssertFalse(PlaywrightMaximo.libre(raiz, procesos: bloqueo, comprimir: true))
                Evaluador.actualizarUso(&el, procesos: bloqueo)
                XCTAssertTrue(el.abiertoAhora)
            }
            Evaluador.actualizarUso(&el, procesos: p)
            XCTAssertFalse(el.abiertoAhora)
            try fm.linkItem(at: archivo, to: archivo.deletingLastPathComponent().appendingPathComponent("otra"))
            XCTAssertNotNil(p.quienUsa(uso))
        }
    }
}
