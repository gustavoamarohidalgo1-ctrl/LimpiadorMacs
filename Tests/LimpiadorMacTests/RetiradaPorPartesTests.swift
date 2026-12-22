import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

final class RetiradaPorPartesTests: XCTestCase {
    private let fm = FileManager.default

    /// Tres paquetes con dos archivos cada uno dentro de la carpeta personal de pruebas.
    private func entorno(_ cuerpo: (URL, [String]) throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let raiz = Rutas.enHome("lm-partes-" + UUID().uuidString)
        defer {
            try? fm.removeItem(at: raiz)
            try? fm.removeItem(at: RetiradaPorPartes.carpeta)
        }
        let rutas = ["uno", "dos", "@grupo"].map { raiz.path + "/node_modules/" + $0 }
        for r in rutas {
            try fm.createDirectory(atPath: r + "/lib", withIntermediateDirectories: true)
            try Data("a".utf8).write(to: URL(fileURLWithPath: r + "/package.json"))
            try Data("b".utf8).write(to: URL(fileURLWithPath: r + "/lib/b.js"))
        }
        try cuerpo(raiz, rutas)
    }

    private func completo(_ ruta: String) -> Bool {
        fm.fileExists(atPath: ruta + "/package.json") && fm.fileExists(atPath: ruta + "/lib/b.js")
    }

    private func ejecutar(_ rutas: [String], analizado: Date = .distantFuture, apartar: Bool = true,
                          copias: [String: [CopiaExigida]] = [:], cancelado: () -> Bool = { false },
                          sigueLibre: () -> Bool = { true }) -> RetiradaPorPartes.Balance {
        RetiradaPorPartes.ejecutar(rutas, analizado: analizado, protegerApps: false, apartar: apartar, copias: copias,
                                   cancelado: cancelado, sigueLibre: sigueLibre)
    }

    private func copia(_ ruta: String, de: String, _ texto: String) -> CopiaExigida {
        .init(ruta: ruta, de: de, tamano: Int64(texto.utf8.count), huella: huella(texto))
    }

    private func huella(_ texto: String) -> String {
        let u = Rutas.enHome("lm-huella-" + UUID().uuidString)
        defer { try? fm.removeItem(at: u) }
        try? Data(texto.utf8).write(to: u)
        return Huella.sha256(u) ?? ""
    }

    func testUnaParteProtegidaNoImpideRetirarLasDemas() throws {
        try entorno { raiz, rutas in
            let secreto = rutas[1] + "/lib/.env"
            try Data("CLAVE=1".utf8).write(to: URL(fileURLWithPath: secreto))
            let codigo = raiz.appendingPathComponent("index.ts")
            try Data("mi código".utf8).write(to: codigo)
            let r = ejecutar(rutas)
            XCTAssertEqual(r.retiradas, [0, 2])
            XCTAssertNil(r.parada)
            XCTAssertTrue(r.interrumpidas.isEmpty)
            XCTAssertEqual(r.conservadas.map(\.ruta), [rutas[1]])
            XCTAssertEqual(r.conservadas.first?.motivo, .protegida)
            XCTAssertTrue(completo(rutas[1]) && fm.fileExists(atPath: secreto))
            XCTAssertFalse(fm.fileExists(atPath: rutas[0]) || fm.fileExists(atPath: rutas[2]))
            XCTAssertTrue(fm.fileExists(atPath: codigo.path))
            XCTAssertFalse(fm.fileExists(atPath: RetiradaPorPartes.carpeta.path))
        }
    }

    /// Un mismo programa puede tener un nombre en dos paquetes distintos, como «workerd».
    func testDosPaquetesQueCompartenUnArchivoSeRetiranLosDos() throws {
        try entorno { _, rutas in
            XCTAssertEqual(link(rutas[0] + "/lib/b.js", rutas[1] + "/lib/compartido"), 0)
            usleep(20_000)
            let analizado = Date()
            usleep(20_000)
            let r = ejecutar(rutas, analizado: analizado)
            XCTAssertEqual(r.retiradas, [0, 1, 2], "\(r.conservadas)")
            XCTAssertTrue(r.conservadas.isEmpty)
        }
    }

    func testUnCambioAjenoEnElArchivoCompartidoConservaElSegundoPaquete() throws {
        try entorno { _, rutas in
            XCTAssertEqual(link(rutas[0] + "/lib/b.js", rutas[1] + "/lib/compartido"), 0)
            usleep(20_000)
            let analizado = Date()
            usleep(20_000)
            var tocado = false
            let r = ejecutar(rutas, analizado: analizado, cancelado: {
                if !tocado && !self.fm.fileExists(atPath: rutas[0]) {
                    tocado = true
                    chmod(rutas[1] + "/lib/compartido", 0o600)
                }
                return false
            })
            XCTAssertTrue(tocado)
            XCTAssertEqual(r.retiradas, [0, 2])
            XCTAssertEqual(r.conservadas.map(\.ruta), [rutas[1]])
            XCTAssertEqual(r.conservadas.first?.motivo, .cambio)
            XCTAssertTrue(completo(rutas[1]))
        }
    }

    /// Dos filas de la misma limpieza comparten lo observado. Otra limpieza no lo hereda.
    func testLoObservadoSoloValeDentroDeLaMismaLimpieza() throws {
        for compartido in [true, false] {
            try entorno { _, rutas in
                XCTAssertEqual(link(rutas[0] + "/lib/b.js", rutas[1] + "/lib/compartido"), 0)
                usleep(20_000)
                let analizado = Date(), enlaces = BorradoVerificado.EnlacesPropios()
                usleep(20_000)
                _ = RetiradaPorPartes.ejecutar([rutas[0]], analizado: analizado, protegerApps: false, enlaces: enlaces,
                                               cancelado: { false }, sigueLibre: { true })
                let r = RetiradaPorPartes.ejecutar([rutas[1]], analizado: analizado, protegerApps: false,
                                                   enlaces: compartido ? enlaces : .init(), cancelado: { false }, sigueLibre: { true })
                XCTAssertEqual(r.retiradas, compartido ? [0] : [])
                XCTAssertEqual(r.conservadas.map(\.motivo), compartido ? [] : [.cambio])
            }
        }
    }

    func testDetenerNuncaDejaUnPaqueteAMedias() throws {
        try entorno { _, rutas in
            let r = ejecutar(rutas, cancelado: { !self.fm.fileExists(atPath: rutas[0]) })
            XCTAssertEqual(r.parada, .cancelado)
            XCTAssertEqual(r.retiradas, [0])
            XCTAssertFalse(fm.fileExists(atPath: rutas[0]))
            XCTAssertTrue(completo(rutas[1]) && completo(rutas[2]))
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    /// Desde que sale de su sitio, macOS da la ruta nueva de lo que un programa tiene abierto.
    func testLaPreguntaTrasSalirMiraLosDosSitios() throws {
        try entorno { _, rutas in
            var sitios = [[String]]()
            let r = RetiradaPorPartes.ejecutar(rutas, analizado: .distantFuture, protegerApps: false, cancelado: { false },
                                               sigueLibre: { true }, abierta: { vistos in
                sitios.append(vistos)
                return sitios.count == 2
            })
            XCTAssertEqual(sitios.map { $0[0] }, Array(rutas.prefix(2)))
            XCTAssertTrue(sitios.allSatisfy { $0.count == 2 && Rutas.padre($0[1]) == RetiradaPorPartes.carpeta.path })
            XCTAssertEqual(r.retiradas, [0])
            XCTAssertEqual(r.parada, .enUso)
            XCTAssertTrue(completo(rutas[1]) && completo(rutas[2]))
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    /// Lo que se atascó a mitad puede ser lo único que hay de un archivo. La pasada siguiente no lo ofrece como un resto sin valor.
    func testLoQueSeAtascaAMitadSeGuardaAparte() throws {
        try entorno { _, rutas in
            XCTAssertEqual(Shell.ejecutar("/bin/chmod", ["+a", "everyone deny delete", rutas[0] + "/lib/b.js"], limite: 10).estado, 0)
            let r = ejecutar(rutas)
            defer { for i in r.interrumpidas { _ = Shell.ejecutar("/bin/chmod", ["-R", "-N", i.resto], limite: 10) } }
            XCTAssertEqual(r.retiradas, [1, 2])
            let i = try XCTUnwrap(r.interrumpidas.first)
            XCTAssertEqual(i.motivo, .retirada)
            XCTAssertTrue(Rutas.nombre(i.resto).hasPrefix("conservado-"), i.resto)
            XCTAssertTrue(fm.fileExists(atPath: i.resto + "/lib/b.js"))
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    func testSiAlguienLaAbreAlSalirVuelveASuSitio() throws {
        try entorno { _, rutas in
            var consultas = 0
            let r = ejecutar(rutas, sigueLibre: {
                consultas += 1
                return consultas == 1
            })
            XCTAssertEqual(consultas, 2)
            XCTAssertEqual(r.parada, .enUso)
            XCTAssertTrue(r.retiradas.isEmpty && r.conservadas.isEmpty && r.interrumpidas.isEmpty)
            XCTAssertTrue(rutas.allSatisfy(completo))
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    func testNoPisaLoQueOcupoSuSitioYLaSiguientePasadaOfreceElResto() throws {
        try entorno { _, rutas in
            var consultas = 0
            let r = ejecutar(rutas, sigueLibre: {
                consultas += 1
                guard consultas == 2 else { return true }
                // El gestor de paquetes vuelve a crear la carpeta justo entonces.
                try? self.fm.createDirectory(atPath: rutas[0], withIntermediateDirectories: false)
                try? Data("nuevo".utf8).write(to: URL(fileURLWithPath: rutas[0] + "/nuevo.txt"))
                return false
            })
            XCTAssertEqual(r.parada, .enUso)
            XCTAssertTrue(r.retiradas.isEmpty, "Sigue entera en otra carpeta: no se borró")
            let i = try XCTUnwrap(r.interrumpidas.first)
            XCTAssertEqual(i.ruta, rutas[0])
            XCTAssertEqual(i.motivo, .enUso)
            XCTAssertTrue(completo(i.resto))
            XCTAssertEqual(RetiradaPorPartes.restos().map(\.path), [i.resto])
            XCTAssertEqual(r.pendientes, ["No se terminó de borrar uno. Lo que queda está en \(Formato.rutaCorta(i.resto))."])
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: rutas[0]), ["nuevo.txt"])

            var p = Procesos()
            p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
            let fila = try XCTUnwrap(Escaner.adicionalesDirectos(inventario: [], indice: nil, procesos: p).first(where: AmpliacionDirecta.esResto))
            XCTAssertTrue(fila.marcable && fila.seleccionado && MaximoDirecto.admite(fila))
            XCTAssertNil(AmpliacionDirecta.retirar(fila, capturar: { Procesos() }, cancelado: { false }, progreso: { _ in })?.aviso)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: rutas[0] + "/nuevo.txt"))
        }
    }

    /// Un programa la abrió y volvió a crear su carpeta. Lo que guarde dentro no puede acabar entre los restos sin valor.
    func testLoQueSigueAbiertoSinPoderVolverNoSeOfreceDespues() throws {
        try entorno { _, rutas in
            var sitios = [[String]]()
            let r = RetiradaPorPartes.ejecutar(rutas, analizado: .distantFuture, protegerApps: false, cancelado: { false },
                                               sigueLibre: { true }, abierta: { vistos in
                sitios.append(vistos)
                try? self.fm.createDirectory(atPath: rutas[0], withIntermediateDirectories: false)
                return true
            })
            let i = try XCTUnwrap(r.interrumpidas.first)
            XCTAssertEqual(sitios.map(\.count), [2, 1])
            XCTAssertEqual(r.parada, .enUso)
            XCTAssertTrue(Rutas.nombre(i.resto).hasPrefix("conservado-") && completo(i.resto), i.resto)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    /// Un archivo suelto no sale de su sitio antes de borrarse. Se pregunta por él justo antes.
    func testUnArchivoSueltoAbiertoSeQuedaEnSuSitio() throws {
        try entorno { raiz, _ in
            let sueltos = ["a.tar.gz", "b.tar.gz", "c.tar.gz"].map { raiz.path + "/" + $0 }
            for s in sueltos { try Data("x".utf8).write(to: URL(fileURLWithPath: s)) }
            var sitios = [[String]]()
            let r = RetiradaPorPartes.ejecutar(sueltos, analizado: .distantFuture, protegerApps: false, cancelado: { false },
                                               sigueLibre: { true }, abierta: { vistos in
                sitios.append(vistos)
                return vistos == [sueltos[1]]
            })
            XCTAssertEqual(sitios, [[sueltos[0]], [sueltos[1]]])
            XCTAssertEqual(r.retiradas, [0])
            XCTAssertEqual(r.parada, .enUso)
            XCTAssertEqual(sueltos.map(fm.fileExists(atPath:)), [false, true, true])
        }
    }

    /// «Bloqueado» en el Finder o una carpeta de solo lectura: antes quedaba el paquete a medias.
    func testLoQueNoSePodriaBorrarEnteroSeQuedaEnSuSitio() throws {
        for apartar in [true, false] {
            try entorno { _, rutas in
                let bloqueado = rutas[0] + "/lib/b.js", soloLectura = rutas[1] + "/lib"
                XCTAssertEqual(chflags(bloqueado, UInt32(UF_IMMUTABLE)), 0)
                XCTAssertEqual(chmod(soloLectura, 0o555), 0)
                defer {
                    chflags(bloqueado, 0)
                    chmod(soloLectura, 0o755)
                }
                let r = ejecutar(rutas, apartar: apartar)
                XCTAssertEqual(r.retiradas, [2])
                XCTAssertEqual(r.conservadas.map(\.motivo), [.retirada, .retirada])
                XCTAssertTrue(completo(rutas[0]) && completo(rutas[1]))
                XCTAssertTrue(r.interrumpidas.isEmpty && RetiradaPorPartes.restos().isEmpty)
            }
        }
    }

    func testUnaCopiaQueYaNoCoincideDejaLaParteEnteraEnSuSitio() throws {
        try entorno { raiz, rutas in
            let original = raiz.path + "/original.js", unico = rutas[0] + "/lib/b.js", otro = rutas[1] + "/lib/b.js"
            try Data("b".utf8).write(to: URL(fileURLWithPath: original))
            let copias = [unico: [copia(raiz.path + "/no-existe.js", de: unico, "b")], otro: [copia(original, de: otro, "b")]]
            let r = ejecutar(rutas, copias: copias)
            XCTAssertEqual(r.retiradas, [1, 2])
            XCTAssertEqual(r.conservadas.map(\.motivo), [.copia])
            XCTAssertTrue(completo(rutas[0]) && r.interrumpidas.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: original))
        }
    }

    /// Dos archivos que son copia uno del otro: al borrar el primero, el segundo es el único que queda.
    func testLaUltimaCopiaNoSeBorraNiSeOfreceComoResto() throws {
        for ocupado in [false, true] {
            try entorno { raiz, rutas in
                for n in ["a.js", "b.js"] { try Data("igual".utf8).write(to: URL(fileURLWithPath: rutas[0] + "/lib/" + n)) }
                let enlace = raiz.path + "/enlace", a = rutas[0] + "/lib/a.js", b = rutas[0] + "/lib/b.js"
                let copias = [a: [copia(enlace + "/lib/b.js", de: a, "igual")], b: [copia(enlace + "/lib/a.js", de: b, "igual")]]
                var consultas = 0
                let r = ejecutar([rutas[0]], copias: copias, sigueLibre: {
                    consultas += 1
                    guard consultas == 2, let aparte = RetiradaPorPartes.restos().first else { return true }
                    try? self.fm.createSymbolicLink(atPath: enlace, withDestinationPath: aparte.path)
                    if ocupado { try? self.fm.createDirectory(atPath: rutas[0], withIntermediateDirectories: false) }
                    return true
                })
                XCTAssertTrue(r.retiradas.isEmpty)
                let i = try XCTUnwrap(r.interrumpidas.first)
                XCTAssertEqual(i.motivo, .copia)
                XCTAssertEqual(ocupado, i.resto != rutas[0], "Vuelve a su sitio si sigue libre")
                let quedan = ["a.js", "b.js"].filter { fm.fileExists(atPath: i.resto + "/lib/" + $0) }
                XCTAssertEqual(quedan.count, 1)
                XCTAssertTrue(RetiradaPorPartes.restos().isEmpty, "La próxima pasada no debe borrarlo")
                XCTAssertTrue(r.pendientes.first?.contains(Formato.rutaCorta(i.resto)) == true)
            }
        }
    }

    func testSinApartarNadaPasaPorLaCarpetaDeRestos() throws {
        try entorno { _, rutas in
            var vistos = 0
            let r = ejecutar(rutas, apartar: false, sigueLibre: {
                vistos += RetiradaPorPartes.restos().count
                return true
            })
            XCTAssertEqual(r.retiradas, [0, 1, 2])
            XCTAssertEqual(vistos, 0)
        }
    }

    func testSoloReconoceComoRestoLoQueLlevaSuNombreProvisional() throws {
        try entorno { raiz, _ in
            let base = RetiradaPorPartes.carpeta
            try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: base.appendingPathComponent("mi carpeta"), withIntermediateDirectories: false)
            try Data("x".utf8).write(to: base.appendingPathComponent(UUID().uuidString))
            try fm.createSymbolicLink(at: base.appendingPathComponent(UUID().uuidString), withDestinationURL: raiz)
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
            XCTAssertTrue(AmpliacionDirecta.restos().isEmpty)
            let valido = base.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: valido, withIntermediateDirectories: false)
            XCTAssertEqual(RetiradaPorPartes.restos().map(\.path), [valido.path])
            XCTAssertFalse(RetiradaPorPartes.esResto(raiz.appendingPathComponent(UUID().uuidString)))
        }
    }

    func testSinUnaCarpetaPropiaYSeguraNoEmpieza() throws {
        try entorno { raiz, rutas in
            let base = RetiradaPorPartes.carpeta
            try fm.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: base, withDestinationURL: raiz)
            var r = ejecutar(rutas)
            XCTAssertEqual(r.parada, .incompleto)
            XCTAssertTrue(r.retiradas.isEmpty && rutas.allSatisfy(completo))
            try fm.removeItem(at: base)
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            XCTAssertEqual(chmod(base.path, 0o777), 0)
            r = ejecutar(rutas)
            XCTAssertEqual(r.parada, .incompleto)
            XCTAssertTrue(rutas.allSatisfy(completo))
        }
    }

    func testUnCambioPosteriorAlAnalisisConservaSoloEsaParte() throws {
        try entorno { _, rutas in
            Thread.sleep(forTimeInterval: 0.02)
            let analizado = Date()
            Thread.sleep(forTimeInterval: 0.02)
            try Data("editado".utf8).write(to: URL(fileURLWithPath: rutas[2] + "/lib/b.js"))
            try fm.removeItem(atPath: rutas[1])
            let r = ejecutar(rutas, analizado: analizado)
            XCTAssertEqual(r.retiradas, [0])
            XCTAssertEqual(r.ausentes, 1)
            XCTAssertEqual(r.conservadas.map(\.ruta), [rutas[2]])
            XCTAssertEqual(r.conservadas.first?.motivo, .cambio)
            XCTAssertTrue(completo(rutas[2]))
        }
    }
}
