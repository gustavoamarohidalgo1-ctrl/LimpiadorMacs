import Foundation
import XCTest
@testable import LimpiadorMac

/// Todo ocurre en una carpeta personal de pruebas y con un Colima simulado.
final class PerdidasMaximoTests: XCTestCase {
    private let fm = FileManager.default
    private let meta: Int64 = 200_000_000_000
    private let base = LecturaDiscoMaximo(volumen: "Mac", libre: 197_000_000_000)

    private func simulado(_ cuerpo: () throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        defer {
            for r in [".codex/generated_images", ".codex/sessions", ".colima"] { try? fm.removeItem(at: Rutas.enHome(r)) }
            try? fm.removeItem(at: RetiradaPorPartes.carpeta)
            for n in ["colima", "docker"] { try? fm.removeItem(atPath: Rutas.homebrew[0] + "/bin/" + n) }
        }
        try cuerpo()
    }

    private func escribir(_ relativa: String, _ datos: Data = Data(repeating: 7, count: 700_000)) throws -> String {
        let u = Rutas.enHome(relativa)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try datos.write(to: u)
        return u.path
    }

    // MARK: - Imágenes de Codex

    private var dentroDeTresHoras: Date { Date().addingTimeInterval(3 * 3600) }

    func testSoloOfreceCarpetasDeConversacionConImagenesQuietas() throws {
        try simulado {
            let a = UUID().uuidString, b = UUID().uuidString, conOtros = UUID().uuidString
            for r in ["\(a)/uno.png", "\(a)/uno.txt", "\(b)/dos.webp", "\(conOtros)/tres.png", "\(conOtros)/base.sqlite", "sueltas/cuatro.png"] {
                _ = try escribir(".codex/generated_images/" + r)
            }
            XCTAssertTrue(PerdidasMaximo.previstas(inventario: []).isEmpty, "Las de las últimas dos horas se conservan")
            let p = try XCTUnwrap(PerdidasMaximo.previstas(inventario: [], ahora: dentroDeTresHoras).first)
            XCTAssertEqual(p.clase, .imagenes)
            XCTAssertEqual(Set(p.rutas.map { Rutas.nombre($0) }), [a, b])
            XCTAssertGreaterThanOrEqual(p.tamano, 2_100_000)
            XCTAssertTrue(p.aviso.contains("3 archivos de 2 conversaciones"))

            var veto = Elemento(nombre: "Imágenes", detalle: "", consecuencia: "",
                                rutas: [Rutas.enHome(".codex/generated_images")], categoria: .desarrollo, riesgo: .revisar)
            veto.desmarcadoAMano = true
            XCTAssertTrue(PerdidasMaximo.previstas(inventario: [veto], ahora: dentroDeTresHoras).isEmpty)
        }
    }

    func testBorraLasImagenesAnunciadasYConservaChatsYNovedades() throws {
        try simulado {
            let a = UUID().uuidString, b = UUID().uuidString
            for r in ["\(a)/uno.png", "\(a)/uno.txt", "\(b)/dos.png"] { _ = try escribir(".codex/generated_images/" + r) }
            let chat = try escribir(".codex/sessions/2026/chat.jsonl")
            let previstas = PerdidasMaximo.previstas(inventario: [], ahora: dentroDeTresHoras)
            let nueva = try escribir(".codex/generated_images/\(UUID().uuidString)/reciente.png")
            let r = PerdidasMaximo.ejecutar(previstas, base: base, meta: meta, cancelado: { false },
                                            leer: { self.base }, esperar: { _ in }, capturar: procesos)
            let e = try XCTUnwrap(r.evidencias[previstas[0].id])
            XCTAssertEqual(e.estado, .eliminado)
            XCTAssertEqual(Set(e.rutas), Set(previstas[0].rutas))
            XCTAssertEqual(e.bytes, previstas[0].tamano)
            XCTAssertFalse(previstas[0].rutas.contains(where: fm.fileExists(atPath:)))
            XCTAssertTrue(fm.fileExists(atPath: chat) && fm.fileExists(atPath: nueva))
            XCTAssertEqual(r.fases.map(\.exito), [true])
        }
    }

    func testUnBorradoParcialDeImagenesDiceCuantasYCuanto() throws {
        try simulado {
            let rutas = try (0..<4).map { n in
                Rutas.padre(try escribir(".codex/generated_images/\(UUID().uuidString)/\(n).png"))
            }
            let previstas = PerdidasMaximo.previstas(inventario: [], ahora: dentroDeTresHoras)
            XCTAssertEqual(previstas.first?.rutas, rutas.sorted())
            // Una cambió, otra ya no está y otra está bloqueada en el Finder.
            let bloqueada = rutas[1] + "/1.png"
            try Data("otra cosa".utf8).write(to: URL(fileURLWithPath: rutas[0] + "/.env"))
            XCTAssertEqual(chflags(bloqueada, UInt32(UF_IMMUTABLE)), 0)
            defer { chflags(bloqueada, 0) }
            try fm.removeItem(atPath: rutas[2])
            let r = PerdidasMaximo.ejecutar(previstas, base: base, meta: meta, cancelado: { false },
                                            leer: { self.base }, esperar: { _ in }, capturar: procesos)
            let e = try XCTUnwrap(r.evidencias[previstas[0].id])
            XCTAssertEqual(e.estado, .parcial)
            XCTAssertEqual(e.rutas, [rutas[3]])
            XCTAssertGreaterThanOrEqual(e.bytes, 700_000)
            XCTAssertLessThan(e.bytes, 800_000)
            for texto in ["Se borraron 1 de 4 carpetas.", "Se conservaron 2 carpetas", "Una ya no estaba."] {
                XCTAssertTrue(e.motivo.contains(texto), e.motivo)
            }
            XCTAssertTrue(fm.fileExists(atPath: rutas[0] + "/0.png") && fm.fileExists(atPath: bloqueada))
            XCTAssertTrue(RetiradaPorPartes.restos().isEmpty)
        }
    }

    func testSiCodexLasTieneAbiertasNoLasToca() throws {
        try simulado {
            _ = try escribir(".codex/generated_images/\(UUID().uuidString)/uno.png", Data(repeating: 1, count: 1_500_000))
            let previstas = PerdidasMaximo.previstas(inventario: [], ahora: dentroDeTresHoras)
            var sinLeer = Procesos()
            sinLeer.fiable = false
            let r = PerdidasMaximo.ejecutar(previstas, base: base, meta: meta, cancelado: { false },
                                            leer: { self.base }, esperar: { _ in }, capturar: { sinLeer })
            let e = try XCTUnwrap(r.evidencias[previstas[0].id])
            XCTAssertEqual(e.estado, .omitido)
            XCTAssertFalse(e.motivo.isEmpty)
            XCTAssertTrue(e.rutas.isEmpty && e.bytes == 0)
            XCTAssertTrue(previstas[0].rutas.allSatisfy(fm.fileExists(atPath:)))
        }
    }

    private func procesos() -> Procesos {
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        return p
    }

    // MARK: - Colima

    private final class Falso {
        var contenedores = "taller-db-1\tpostgres:17-alpine\ttaller\ntaller-app-1\ttaller-app\ttaller\n"
        var volumenes = "taller_datos\ttaller\n" + String(repeating: "a", count: 64) + "\t\n"
        var estado = "Running"
        var motor = "docker"
        /// Lo que «delete» llega a quitar.
        var quita = ["_lima/colima", "_lima/_disks/colima", "default"]
        var borra = true
        var dockerResponde = true
        var colimaResponde = true
        private(set) var ordenes = [[String]]()

        func responder(_ programa: String, _ a: [String], _ limite: TimeInterval) -> (estado: Int32, salida: String, agotado: Bool) {
            ordenes.append([Rutas.nombre(programa)] + a)
            if a == ["list", "--json"] {
                guard colimaResponde else { return (-1, "", true) }
                return (0, #"{"name":"default","status":"\#(estado)","runtime":"\#(motor)"}"# + "\n", false)
            }
            if a.contains("ps") { return dockerResponde ? (0, contenedores, false) : (-1, "", true) }
            if a.contains("volume") { return (0, volumenes, false) }
            if a == ["delete", "--help"] { return (0, "  -d, --data\n  -f, --force\n", false) }
            if a.first == "delete" {
                guard borra else { return (1, "fatal: instance busy\n", false) }
                for r in quita { try? FileManager.default.removeItem(at: Rutas.enHome(".colima/" + r)) }
                return (0, "done\n", false)
            }
            return (1, "", false)
        }
        var borrados: [[String]] { ordenes.filter { $0.contains("delete") && !$0.contains("--help") } }
    }

    private func conColima(_ cuerpo: (Falso) throws -> Void) throws {
        try simulado {
            try fm.createDirectory(atPath: Rutas.homebrew[0] + "/bin", withIntermediateDirectories: true)
            for n in ["colima", "docker"] {
                XCTAssertTrue(fm.createFile(atPath: Rutas.homebrew[0] + "/bin/" + n, contents: Data(), attributes: [.posixPermissions: 0o755]))
            }
            _ = try escribir(".colima/_lima/colima/disk")
            _ = try escribir(".colima/_lima/_disks/colima/datadisk")
            _ = try escribir(".colima/default/colima.yaml", Data("cpu: 4\n".utf8))
            try cuerpo(Falso())
        }
    }

    private func borrar(_ p: [PerdidasMaximo.Perdida], _ falso: Falso,
                        cancelado: @escaping () -> Bool = { false }) -> AlternativasMaximo.Resultado {
        PerdidasMaximo.ejecutar(p, base: base, meta: meta, cancelado: cancelado, leer: { self.base }, esperar: { _ in },
                                capturar: procesos, comando: falso.responder)
    }

    func testLaVistaPreviaNombraLoQueGuardaLaMaquina() throws {
        try conColima { falso in
            let p = try XCTUnwrap(PerdidasMaximo.previstas(inventario: [], comando: falso.responder).first)
            XCTAssertEqual(p.nombre, "Máquina virtual de Docker (Colima)")
            XCTAssertTrue(p.aviso.contains("taller-db-1 (postgres:17-alpine)") && p.aviso.contains("taller_datos"))
            XCTAssertTrue(p.aviso.contains("Además, 1 sin nombre."), p.aviso)
            XCTAssertTrue(p.aviso.contains("carpetas de tus proyectos") && p.resumen.contains("base de datos de taller"))
            XCTAssertGreaterThanOrEqual(p.tamano, 1_400_000)
            XCTAssertTrue(falso.borrados.isEmpty)
        }
    }

    /// Lo que no se puede enseñar no se ofrece. La vista previa dice por qué y cómo incluirlo.
    func testUnaMaquinaQueNoSePuedeMirarNoSeOfrece() throws {
        try conColima { falso in
            falso.estado = "Stopped"
            let parada = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.estado = "Running"
            falso.dockerResponde = false
            let muda = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            XCTAssertEqual(parada.first?.aviso.hasPrefix("Está parada") == true && parada.first?.aviso.contains("«colima start»") == true, true)
            XCTAssertEqual(muda.first?.aviso, "No pude ver qué guarda, así que se conserva.")
            for lista in [parada, muda] {
                let p = PreparacionDirecta(visibles: [], inventario: [], indice: nil, sesion: .init(), deficit: 5_000_000_000, perdidas: lista)
                XCTAssertEqual(p.sinComprobar.map(\.id), lista.map(\.id))
                XCTAssertTrue(p.perdidas.isEmpty && p.original.filas.isEmpty && p.activos.isEmpty)
                XCTAssertNil(p.advertencia)
                XCTAssertTrue(p.opciones(informe: nil, objetivo: meta).perdidas.isEmpty)
            }
        }
    }

    /// Una máquina que ocupa espacio no desaparece de la lista porque Colima falle.
    func testSiColimaNoRespondeLaMaquinaSeExplica() throws {
        try conColima { falso in
            for r in ["_lima/colima-pruebas/disk", "_lima/_config/user", "_lima/colima-../disk", "_lima/otra/disk"] { _ = try escribir(".colima/" + r) }
            falso.colimaResponde = false
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            XCTAssertEqual(p.map(\.nombre), ["Máquina virtual de Docker (Colima)", "Máquina virtual de Docker (Colima · pruebas)"])
            XCTAssertTrue(p.allSatisfy { $0.aviso == "Colima no respondió y no se puede ver qué guarda, así que se conserva." && !$0.seSabeQueGuarda })
            let hoja = PreparacionDirecta(visibles: [], inventario: [], indice: nil, sesion: .init(), deficit: 5_000_000_000, perdidas: p)
            XCTAssertEqual(hoja.sinComprobar.count, 2)
            XCTAssertTrue(hoja.perdidas.isEmpty && hoja.activos.isEmpty)
            // Si vuelve a responder, solo la que no menciona sigue sin ofrecerse.
            falso.colimaResponde = true
            XCTAssertEqual(PerdidasMaximo.previstas(inventario: [], comando: falso.responder).map(\.seSabeQueGuarda), [true, false])
            // Una que se pudo enseñar y deja de responder tampoco se borra.
            let enseñada = PerdidasMaximo.previstas(inventario: [], comando: falso.responder).filter(\.seSabeQueGuarda)
            falso.colimaResponde = false
            XCTAssertEqual(borrar(enseñada, falso).evidencias[enseñada[0].id]?.estado, .omitido)
            XCTAssertTrue(falso.borrados.isEmpty)
        }
    }

    /// «tienda_vieja_datos» empieza como los volúmenes de «tienda», pero es de otro proyecto.
    func testLosVolumenesDeOtroProyectoSeNombranAunqueSeParezcan() throws {
        try conColima { falso in
            falso.contenedores = "tienda-db-1\tpostgres:17\ttienda\n"
            falso.volumenes = "tienda_datos\ttienda\ntienda_vieja_datos\ttienda_vieja\ntienda_suelto\n"
            let p = try XCTUnwrap(PerdidasMaximo.previstas(inventario: [], comando: falso.responder).first)
            XCTAssertEqual(p.resumen, "la máquina virtual de Docker, con la base de datos de tienda y los volúmenes tienda_vieja_datos y tienda_suelto")
        }
    }

    func testLaAdvertenciaNombraTodasLasBasesYLosVolumenes() throws {
        try conColima { falso in
            let proyectos = ["mapas\tpostgis/postgis:16", "vectores\tpgvector/pgvector:pg17", "tienda\tpercona:8", "cola\tvalkey/valkey:8",
                             "fotos\tminio/minio", "notas\tneo4j:5", "taller\tpostgres:17"]
            falso.contenedores = proyectos.map { p in
                let (nombre, imagen) = (p.split(separator: "\t")[0], p.split(separator: "\t")[1])
                return "\(nombre)-db-1\t\(imagen)\t\(nombre)\n"
            }.joined() + "web-1\tnginx:1\tweb\n"
            falso.volumenes = "WARNING: Plugin \"/x/docker-scan\" is not valid\ntaller_datos\ttaller\nclientes\t\nfacturas\tweb\n"
                + ["a", "b"].map { String(repeating: $0, count: 64) + "\t\n" }.joined()
            let p = try XCTUnwrap(PerdidasMaximo.previstas(inventario: [], comando: falso.responder).first)
            XCTAssertEqual(p.resumen, "la máquina virtual de Docker, con la base de datos de cola, fotos, mapas, notas, taller, tienda y vectores, "
                + "los volúmenes clientes y facturas y 2 volúmenes sin nombre")
            for texto in proyectos.map({ $0.replacingOccurrences(of: "\t", with: "-db-1 (") + ")" }) + ["web-1 (nginx:1)", "taller_datos, clientes y facturas"] {
                XCTAssertTrue(p.aviso.contains(texto), texto + " · " + p.aviso)
            }
            XCTAssertFalse(p.aviso.contains("WARNING"))
        }
    }

    func testBorraLaMaquinaAnunciadaYConservaSuConfiguracion() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            let r = borrar(p, falso)
            XCTAssertEqual(falso.borrados, [["colima", "delete", "--force", "--data", "default"]])
            let e = try XCTUnwrap(r.evidencias[p[0].id])
            XCTAssertEqual(e.estado, .eliminado)
            XCTAssertEqual(e.rutas, p[0].rutas)
            XCTAssertEqual(try String(contentsOf: Rutas.enHome(".colima/default/colima.yaml"), encoding: .utf8), "cpu: 4\n")
        }
    }

    func testLoQueNoFigurabaEnLaVistaPreviaImpideBorrar() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.volumenes += "clientes_nuevos\n"
            let r = borrar(p, falso)
            XCTAssertTrue(falso.borrados.isEmpty)
            XCTAssertEqual(r.evidencias[p[0].id]?.estado, .omitido)
            XCTAssertTrue(p[0].rutas.allSatisfy(fm.fileExists(atPath:)))
        }
    }

    func testSiDockerDejaDeResponderSeConservaLoQueNoSePudoComprobar() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.dockerResponde = false
            let r = borrar(p, falso)
            XCTAssertTrue(falso.borrados.isEmpty)
            XCTAssertEqual(r.evidencias[p[0].id]?.estado, .omitido)
            // Detenida tampoco se puede ver si guardó algo después de la vista previa.
            falso.estado = "Stopped"
            XCTAssertEqual(borrar(p, falso).evidencias[p[0].id]?.estado, .omitido)
            XCTAssertTrue(falso.borrados.isEmpty)
            // Lo que la vista previa no enseñó no sale nunca, tampoco si después se puede mirar.
            let aCiegas = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            XCTAssertEqual(borrar(aCiegas, falso).evidencias[aCiegas[0].id]?.estado, .omitido)
            falso.estado = "Running"
            falso.dockerResponde = true
            XCTAssertEqual(borrar(aCiegas, falso).evidencias[aCiegas[0].id]?.estado, .omitido)
            XCTAssertTrue(falso.borrados.isEmpty)
        }
    }

    func testConUnaInstantaneaDeTimeMachineNoSeBorraNada() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder), vieja = version(".local/bin/agy.1.old")
            func probar(_ instantaneas: Int?) -> AlternativasMaximo.Resultado {
                PerdidasMaximo.ejecutar(p, versiones: [vieja], base: base, meta: meta, cancelado: { false }, leer: { self.base },
                                        esperar: { _ in }, capturar: procesos, comando: falso.responder, instantaneas: { instantaneas })
            }
            let r = probar(2)
            XCTAssertTrue(falso.borrados.isEmpty)
            XCTAssertEqual(Set(r.evidencias.keys), [p[0].id, vieja.id])
            XCTAssertTrue(r.evidencias.values.allSatisfy { $0.estado == .omitido && $0.motivo.contains("Time Machine guarda 2 instantáneas") })
            XCTAssertEqual(r.fases.map(\.omitido), [true])
            XCTAssertEqual(probar(0).evidencias[p[0].id]?.estado, .eliminado)
        }
    }

    func testDetenerDuranteCualquierConsultaImpideElBorrado() throws {
        for corte in ["list", "ps", "volume", "--help"] {
            try conColima { falso in
                let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder), previas = falso.ordenes.count
                let r = borrar(p, falso, cancelado: { falso.ordenes.dropFirst(previas).contains { $0.contains(corte) } })
                XCTAssertTrue(falso.ordenes.dropFirst(previas).contains { $0.contains(corte) }, corte)
                XCTAssertTrue(falso.borrados.isEmpty, corte)
                XCTAssertEqual(r.evidencias[p[0].id]?.estado, .omitido, corte)
                XCTAssertTrue(p[0].rutas.allSatisfy(fm.fileExists(atPath:)), corte)
            }
        }
    }

    func testConKubernetesTambienSeVeQueGuarda() throws {
        try conColima { falso in
            falso.motor = "docker+k3s"
            falso.contenedores += "k8s_POD_web-1_default_0\tpause:3.6\t\n"
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            XCTAssertTrue(p[0].aviso.contains("taller-db-1 (postgres:17-alpine)") && p[0].aviso.contains("clúster de Kubernetes"), p[0].aviso)
            XCTAssertFalse(p[0].aviso.contains("k8s_"))
            // Kubernetes renombra los suyos al reiniciarlos. Un contenedor propio nuevo sí impide borrar.
            falso.contenedores = falso.contenedores.replacingOccurrences(of: "default_0", with: "default_1") + "nuevo\tnginx\t\n"
            XCTAssertEqual(borrar(p, falso).evidencias[p[0].id]?.estado, .omitido)
            falso.contenedores = falso.contenedores.replacingOccurrences(of: "nuevo\tnginx\t\n", with: "")
            XCTAssertEqual(borrar(p, falso).evidencias[p[0].id]?.estado, .eliminado)
        }
        // Activarlo después de la vista previa añade un clúster que nadie enseñó.
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.motor = "docker+k3s"
            XCTAssertEqual(borrar(p, falso).evidencias[p[0].id]?.estado, .omitido)
            XCTAssertTrue(falso.borrados.isEmpty)
        }
    }

    func testUnBorradoIncompletoCuentaSoloLoQueYaNoEsta() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.quita = ["_lima/colima"]
            let e = try XCTUnwrap(borrar(p, falso).evidencias[p[0].id])
            XCTAssertEqual(e.estado, .parcial)
            XCTAssertEqual(e.rutas, [p[0].rutas[0]])
            XCTAssertGreaterThan(e.bytes, 0)
            XCTAssertLessThan(e.bytes, p[0].tamano)
        }
    }

    func testUnFalloDeColimaNoSeAnunciaComoBorrado() throws {
        try conColima { falso in
            let p = PerdidasMaximo.previstas(inventario: [], comando: falso.responder)
            falso.borra = false
            let r = borrar(p, falso)
            let e = try XCTUnwrap(r.evidencias[p[0].id])
            XCTAssertEqual(e.estado, .error)
            XCTAssertTrue(e.motivo.contains("instance busy"))
            XCTAssertTrue(e.rutas.isEmpty && e.bytes == 0)
            XCTAssertEqual(r.fases.map(\.liberado), [0])
        }
    }

    // MARK: - Orden, meta y casillas

    private func version(_ relativa: String) -> Elemento {
        var el = Elemento(nombre: "Versión anterior de agy", detalle: "", consecuencia: "", rutas: [Rutas.enHome(relativa)],
                          tamanosRutas: [4096], tamano: 4096, categoria: .desarrollo, riesgo: .revisar, nivel: .nunca)
        el.oportunidad = .ejecutable(Data("ficticia".utf8), rutasPATH: [])
        return el
    }

    private func perdida(_ nombre: String, _ gb: Int64) -> PerdidasMaximo.Perdida {
        .init(id: UUID(), clase: .imagenes, nombre: nombre, aviso: "Aviso de \(nombre)", resumen: nombre,
              rutas: [Rutas.enHome(".codex/generated_images/\(UUID().uuidString)").path], tamano: gb * 1_000_000_000, creada: Date())
    }

    func testEmpiezaPorLaMenorQueBasta() {
        let lista = [perdida("grande", 9), perdida("justa", 3), perdida("poca", 1)]
        XCTAssertEqual(PerdidasMaximo.siguiente(lista, falta: 2_000_000_000), 1)
        XCTAssertEqual(PerdidasMaximo.siguiente(lista, falta: 500_000_000), 2)
        XCTAssertEqual(PerdidasMaximo.siguiente(lista, falta: 20_000_000_000), 0)
        XCTAssertNil(PerdidasMaximo.siguiente([], falta: 1))
    }

    func testNoEmpiezaConLaMetaAlcanzadaNiTrasCancelar() {
        let lista = [perdida("a", 1), perdida("b", 1)]
        func probar(libre: Int64?, cancelado: Bool = false) -> AlternativasMaximo.Resultado {
            PerdidasMaximo.ejecutar(lista, base: base, meta: meta, cancelado: { cancelado },
                leer: { libre.map { .init(volumen: "Mac", libre: $0) } }, esperar: { _ in }, capturar: procesos,
                comando: { _, _, _ in XCTFail("No debe ejecutar nada"); return (1, "", false) })
        }
        for r in [probar(libre: meta), probar(libre: base.libre, cancelado: true)] {
            XCTAssertTrue(r.evidencias.isEmpty && r.fases.isEmpty)
        }
        XCTAssertTrue(probar(libre: nil).volumenPerdido)
    }

    /// Primero lo que ya tiene sustituto. Alcanzar la meta deja lo demás como estaba.
    func testLasVersionesAnterioresVanAntesQueElResto() throws {
        try simulado {
            let a = UUID().uuidString
            _ = try escribir(".codex/generated_images/\(a)/uno.png", Data(repeating: 1, count: 1_500_000))
            let previstas = PerdidasMaximo.previstas(inventario: [], ahora: dentroDeTresHoras), vieja = version(".local/bin/agy.1.old")
            func probar(_ lecturas: [Int64]) -> AlternativasMaximo.Resultado {
                var restantes = lecturas
                return PerdidasMaximo.ejecutar(previstas, versiones: [vieja], base: base, meta: meta, cancelado: { false },
                    leer: { .init(volumen: "Mac", libre: restantes.count > 1 ? restantes.removeFirst() : restantes[0]) },
                    esperar: { _ in }, capturar: procesos)
            }
            let completa = probar([base.libre])
            XCTAssertEqual(completa.fases.map(\.titulo), [vieja.nombre, previstas[0].nombre])
            XCTAssertFalse(completa.metaAlcanzada)
            _ = try escribir(".codex/generated_images/\(a)/uno.png", Data(repeating: 1, count: 1_500_000))
            let r = probar([base.libre, base.libre, base.libre, base.libre, meta])
            XCTAssertTrue(r.metaAlcanzada)
            XCTAssertNil(r.evidencias[previstas[0].id])
            XCTAssertTrue(previstas[0].rutas.allSatisfy(fm.fileExists(atPath:)))
        }
    }

    /// Alcanzar la meta y perderla después no abre la puerta a lo irrecuperable, y el resumen lo explica.
    func testSiLaMetaSePierdeLoIrrecuperableSeConserva() {
        let a = perdida("a", 1)
        var plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [], indice: nil, sesion: .init(), deficit: 1), fuentes: [version(".local/bin/agy.1.old")], perdidas: [a])
        plan.finalizar(cargo: [:], brave: [], parada: nil, autorizacionCancelada: false, metaPerdida: true)
        XCTAssertEqual(plan.filas.map(\.accion), [.version, .perdida])
        XCTAssertTrue(plan.filas.allSatisfy { $0.resultado?.estado == .omitido && $0.resultado?.motivo.contains("se volvió a perder") == true })
    }

    func testVieneMarcadaYDesmarcarlaLaSacaDelPlan() throws {
        let a = perdida("las imágenes", 1), b = perdida("la máquina virtual", 3)
        var p = PreparacionDirecta(visibles: [], inventario: [], indice: nil, sesion: .init(), deficit: 5_000_000_000, perdidas: [a, b])
        XCTAssertEqual(p.activos, [a.id, b.id])
        XCTAssertEqual(p.original.filas.map(\.accion), [.perdida, .perdida])
        XCTAssertEqual(p.original.estimado, 0, "Lo que quizá no se llegue a borrar no se suma")
        XCTAssertEqual(p.advertencia?.contains("las imágenes y la máquina virtual"), true)
        var s = p.seleccion
        s.excluidos.insert(b.id)
        p.actualizar(s)
        XCTAssertEqual(p.opciones(informe: nil, objetivo: meta).perdidas.map(\.id), [a.id])
        XCTAssertEqual(p.advertencia?.contains("la máquina virtual"), false)
        XCTAssertEqual(p.revision.filas.first { $0.id == b.id }?.resultado?.estado, .omitido)
        s.excluidos.insert(a.id)
        p.actualizar(s)
        XCTAssertNil(p.advertencia)
        XCTAssertTrue(p.opciones(informe: nil, objetivo: meta).perdidas.isEmpty)
        s.excluidos = []
        p.actualizar(s)
        XCTAssertEqual(p.opciones(informe: nil, objetivo: meta).perdidas.count, 2)
    }

    func testElResumenNoDaPorBorradoLoQueNoHizoFalta() throws {
        let a = perdida("a", 1), b = perdida("b", 3)
        var plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [], indice: nil, sesion: .init(), deficit: 1), fuentes: [], perdidas: [a, b])
        plan.conciliar(lote: [], evidencias: [:], parada: nil)
        XCTAssertTrue(plan.filas.allSatisfy { $0.resultado == nil })
        plan.finalizar(cargo: [a.id: .init(estado: .eliminado, motivo: "", rutas: a.rutas, bytes: a.tamano)], brave: [],
                       parada: .objetivo, autorizacionCancelada: false)
        XCTAssertEqual(plan.filas.first?.resultado?.estado, .eliminado)
        let otra = try XCTUnwrap(plan.filas.last?.resultado)
        XCTAssertEqual(otra.estado, .omitido)
        XCTAssertTrue(otra.motivo.contains("meta") && otra.rutas.isEmpty)
    }

    /// Sin la fase de administrador no se sabe si bastaba con lo que se recupera.
    func testSiElMantenimientoDeAdministradorNoSeHizoSeConservaYSeExplica() throws {
        let vacio = ResultadoMaximoRoot(ok: false, cancelado: false, liberadoMedido: 0, accionesOk: 0, accionesFallidas: 0,
                                        serviciosQuitados: 0, archivosComprimidos: 0, archivosClonados: 0, cltComprimidos: 0,
                                        sleepimageDesactivado: false, detalles: [], errores: ["Se agotó el tiempo."])
        XCTAssertTrue(vacio.sinEmpezar)
        var otro = vacio
        otro.ok = true
        XCTAssertFalse(otro.sinEmpezar, "Sin nada pendiente termina bien")
        otro = vacio
        otro.accionesOk = 1
        XCTAssertFalse(otro.sinEmpezar)
        otro = vacio
        otro.cancelado = true
        XCTAssertFalse(otro.sinEmpezar, "Cancelar tiene su propio motivo")

        let a = perdida("a", 1)
        var plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [], indice: nil, sesion: .init(), deficit: 1), fuentes: [], perdidas: [a])
        plan.finalizar(cargo: [:], brave: [], parada: nil, autorizacionCancelada: false, administradorPendiente: true)
        XCTAssertEqual(plan.filas.first?.resultado?.estado, .omitido)
        XCTAssertEqual(plan.filas.first?.resultado?.motivo, "No se completó el mantenimiento de administrador. Se conserva.")
    }

    func testMasTiempoParaRevisarSiHayAlgoIrrecuperable() {
        var espera = EsperaDeRevision()
        espera.ampliar(a: 25)
        XCTAssertEqual(espera.segundos, 25)
        for _ in 0..<40 { espera.avanzar() }
        XCTAssertEqual(espera.segundos, 15)
        XCTAssertFalse(espera.lista)
        espera.reiniciarPlazo()
        XCTAssertEqual(espera.segundos, 25)
        espera.iniciarAhora()
        XCTAssertTrue(espera.lista)
    }
}
