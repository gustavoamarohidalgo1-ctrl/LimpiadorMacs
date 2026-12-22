import Darwin
import Foundation
import XCTest
@testable import LimpiadorMac

/// Una casilla desmarcada solo quita lo suyo, y cada cosa que no se hizo dice por qué.
final class ExclusionesMaximoTests: XCTestCase {
    private let meta: Int64 = 200_000_000_000
    private let fm = FileManager.default
    private let cargo = ".cargo/registry/src/index.crates.io-1949cf8c6b5b557f/"

    private func lectura(_ libre: Int64, volumen: String = "Mac") -> LecturaDiscoMaximo { .init(volumen: volumen, libre: libre) }

    /// Las fuentes de un paquete de Cargo con su copia .crate.
    private func fuente(_ nombre: String) -> Elemento {
        let ruta = Rutas.enHome(cargo + nombre)
        var el = Elemento(nombre: "Revisar fuentes de Cargo · " + nombre, detalle: "", consecuencia: "", rutas: [ruta],
                          tamanosRutas: [2_000_000], tamano: 2_000_000, categoria: .desarrollo, riesgo: .revisar, nivel: .nunca)
        el.oportunidad = .cargo(Data(nombre.utf8))
        el.copiasExigidas = [CopiaExigida(ruta: Rutas.enHome(".cargo/registry/cache/" + nombre + ".crate").path, de: ruta.path, tamano: 1, huella: "")]
        return el
    }

    /// Una fila segura que comparte sus rutas con otras.
    private func conjunta(_ nombres: [String]) -> Elemento {
        Elemento(nombre: CargoVerificado.nombre, detalle: "", consecuencia: "", rutas: nombres.map { Rutas.enHome(cargo + $0) },
                 tamanosRutas: nombres.map { _ in 1_000_000 }, tamano: Int64(nombres.count) * 1_000_000,
                 categoria: .desarrollo, riesgo: .seguro, seleccionado: true, marcable: true, nivel: .maximo)
    }

    private func nombres(_ lista: [Elemento]) -> Set<String> { Set(lista.map(\.nombre)) }

    /// La compresión que abarca todos los paquetes, tal como la propone el análisis.
    private func compresion(_ paquetes: [String], _ cuerpo: (Elemento) throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let registro = Rutas.enHome(".cargo")
        defer { try? fm.removeItem(at: registro) }
        for p in paquetes {
            let raiz = Rutas.enHome(cargo + p)
            try fm.createDirectory(at: raiz.appendingPathComponent("src"), withIntermediateDirectories: true)
            try Data("[package]\nname = \"x\"\n".utf8).write(to: raiz.appendingPathComponent("Cargo.toml"))
            try Data(#"{"v":1}"#.utf8).write(to: raiz.appendingPathComponent(".cargo-ok"))
            let codigo = raiz.appendingPathComponent("src/lib.rs")
            try Data(String(repeating: "pub fn repetida() -> u8 { 1 }\n", count: 100_000).utf8).write(to: codigo)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 86_400)], ofItemAtPath: codigo.path)
        }
        var el = try XCTUnwrap(CompresionLocalMaximo.elementos(procesos: Procesos(), ahora: Date(timeIntervalSinceNow: 90_000)).first)
        if el.tamanoFijo == nil { el.tamano = el.tamanosRutas.reduce(0, +) } else { el.tamano = el.tamanoFijo ?? 0 }
        el.marcable = true
        try cuerpo(el)
    }

    // MARK: - Casillas

    func testDesmarcarUnaFuenteNoCancelaLasQueSiguenMarcadas() throws {
        try compresion(["alfa-1.2.3", "beta-1.2.3"]) { junta in
            let alfa = fuente("alfa-1.2.3"), beta = fuente("beta-1.2.3")
            let inventario = [junta, alfa, beta]
            var p = PreparacionDirecta(visibles: inventario, inventario: inventario, indice: Indice(), sesion: .init(), deficit: 5_000_000_000)
            XCTAssertEqual(p.activos, [junta.id, alfa.id, beta.id])
            XCTAssertTrue(p.opciones(informe: nil, objetivo: meta).seleccionDirecta.descartados.isEmpty)
            var s = p.seleccion
            s.excluidos.insert(alfa.id)
            p.actualizar(s)
            XCTAssertEqual(p.activos, [beta.id])

            let o = p.opciones(informe: nil, objetivo: meta).seleccionDirecta
            XCTAssertEqual(o.excluidos, [alfa.id])
            XCTAssertEqual(o.descartados, [junta.id])
            XCTAssertTrue([alfa, junta].allSatisfy { o.omite($0.id) } && !o.omite(beta.id))
            // Lo mismo que hace la limpieza al llegar a la fase final.
            let ejecutado = o.aplicar(a: inventario)
            XCTAssertEqual(AlternativasMaximo.fuentesPrevistas(ejecutado, indice: Indice()).map(\.id), [beta.id])
            XCTAssertTrue(ejecutado.allSatisfy { !MaximoDirecto.admite($0) }, "Lo que quedó fuera tampoco entra por otra vía")
            // Los motivos distinguen lo que se desmarcó de lo que arrastró.
            let motivos = Dictionary(uniqueKeysWithValues: p.revision.filas.map { ($0.id, $0.resultado?.motivo ?? "") })
            XCTAssertEqual(motivos[alfa.id], "Desmarcado en la vista previa.")
            XCTAssertEqual(motivos[junta.id]?.contains("ruta relacionada"), true)

            s.excluidos = []
            p.actualizar(s)
            XCTAssertEqual(p.activos, [junta.id, alfa.id, beta.id])
            XCTAssertTrue(p.opciones(informe: nil, objetivo: meta).seleccionDirecta.descartados.isEmpty)
        }
    }

    /// Los identificadores cambian en cada análisis. El veto sigue siendo solo de lo que se desmarcó.
    func testUnVetoNoCreceDeUnaPasadaALaSiguiente() {
        func analisis() -> [Elemento] { [conjunta(["alfa-1.2.3", "beta-1.2.3"]), fuente("alfa-1.2.3"), fuente("beta-1.2.3")] }
        var actuales = analisis(), ausentes = [Elemento]()
        actuales[1].desmarcadoAMano = true
        for pasada in 2...5 {
            (actuales, ausentes) = MaximoDirecto.conservar((actuales + ausentes).filter(\.desmarcadoAMano), en: analisis())
            XCTAssertEqual(actuales.map(\.desmarcadoAMano), [true, true, false], "Pasada \(pasada)")
            XCTAssertEqual(Set(actuales.flatMap(\.rutasVetadas)), [Rutas.enHome(cargo + "alfa-1.2.3").path])
            XCTAssertTrue(ausentes.isEmpty)
            XCTAssertEqual(nombres(AlternativasMaximo.fuentesPrevistas(actuales, indice: Indice())), ["Revisar fuentes de Cargo · beta-1.2.3"])
        }
        // Aunque desaparezcan las dos filas que lo llevaban, vuelve a valer cuando reaparecen.
        (actuales, ausentes) = MaximoDirecto.conservar(actuales.filter(\.desmarcadoAMano), en: [fuente("beta-1.2.3")])
        XCTAssertEqual(actuales.map(\.desmarcadoAMano), [false])
        XCTAssertEqual(ausentes.count, 1)
        for _ in 0..<3 { (actuales, ausentes) = MaximoDirecto.conservar(ausentes, en: [fuente("beta-1.2.3")]) }
        XCTAssertEqual(ausentes.count, 1, "No se acumulan")
        (actuales, ausentes) = MaximoDirecto.conservar(ausentes, en: analisis())
        XCTAssertEqual(actuales.map(\.desmarcadoAMano), [true, true, false])
    }

    func testUnVetoSobreUnaCarpetaSigueProtegiendoSuInterior() {
        var carpeta = conjunta(["alfa-1.2.3"])
        carpeta.desmarcadoAMano = true
        let dentro = conjunta(["alfa-1.2.3/src"]), mixta = conjunta(["alfa-1.2.3/doc", "beta-1.2.3"])
        let r = MaximoDirecto.conservar([carpeta], en: [dentro, mixta])
        XCTAssertEqual(r.actuales.map(\.desmarcadoAMano), [true, true])
        XCTAssertEqual(r.actuales[0].rutasVetadas, dentro.rutas.map(\.path), "Toda la fila está dentro de lo desmarcado")
        XCTAssertEqual(r.actuales[1].rutasVetadas, carpeta.rutas.map(\.path))
        XCTAssertEqual(r.ausentes.map(\.id), [carpeta.id])
        XCTAssertTrue(ReservasMaximo(r.actuales).afecta(Rutas.enHome(cargo + "alfa-1.2.3/doc").path))
        XCTAssertFalse(ReservasMaximo(r.actuales).afecta(Rutas.enHome(cargo + "beta-1.2.3").path))
    }

    /// Otra regla puede mirar la misma ruta. Un veto antiguo no recorta el de una fila recién desmarcada entera.
    func testDesmarcarEnteraProtegeTodasSusRutasAlRenovar() {
        var antes = conjunta(["alfa-1.2.3/src"]), ahora = conjunta(["alfa-1.2.3", "beta-1.2.3"])
        antes.desmarcadoAMano = true
        ahora.desmarcadoAMano = true
        let r = MaximoDirecto.conservar([antes], en: [ahora, conjunta(["beta-1.2.3"])])
        XCTAssertEqual(r.actuales[0].rutasVetadas, ahora.rutas.map(\.path))
        XCTAssertTrue(ReservasMaximo(r.actuales).afecta(Rutas.enHome(cargo + "beta-1.2.3").path))
        XCTAssertTrue(MaximoDirecto.lote(visibles: r.actuales, indice: nil, sesion: .init(), deficit: 1_000_000_000).usuario.isEmpty)
    }

    // MARK: - Meta y motivos

    func testUnaLecturaPuntualNoDejaFilasSinHacer() {
        let el = conjunta(["alfa-1.2.3"])
        let inicio = ControlMetaMaximo(inicial: lectura(meta - 5), objetivo: meta)
        func probar(_ valores: [Int64], confirmar: Bool = true, volumen: String = "Mac") -> (sigue: Bool, parada: ControlMetaMaximo.Parada?) {
            var control = ControlLoteMaximo(meta: inicio, elementos: [el], confirmar: confirmar)
            var restantes = valores
            let sigue = control.continuar(el, leer: {
                let v = restantes.count > 1 ? restantes.removeFirst() : restantes[0]
                return self.lectura(v, volumen: restantes.count == valores.count - 1 ? "Mac" : volumen)
            }, esperar: { _ in })
            return (sigue, control.meta.parada)
        }
        XCTAssertTrue(probar([meta, meta - 1, meta - 1]).sigue)
        XCTAssertNil(probar([meta, meta - 1, meta - 1]).parada)
        XCTAssertFalse(probar([meta, meta + 1, meta + 1]).sigue)
        XCTAssertEqual(probar([meta, meta + 1, meta + 1]).parada, .objetivo)
        XCTAssertEqual(probar([meta, meta, meta], volumen: "otro").parada, .volumen)
        // La hoja de opciones conserva su comportamiento.
        XCTAssertEqual(probar([meta, meta - 1, meta - 1], confirmar: false).parada, .objetivo)
    }

    /// Con una pareja APFS en el lote, todas las filas se medían juntas y se borraban aunque ya no hiciera falta.
    func testConLaMetaAlcanzadaNoSigueConLoQueObligaADescargar() {
        var pareja = conjunta(["alfa-1.2.3"])
        pareja.soloEnConjuntoAPFS = true
        let otra = conjunta(["beta-1.2.3"])
        let inicio = ControlMetaMaximo(inicial: lectura(meta - 5), objetivo: meta)
        for directo in [true, false] {
            var control = ControlLoteMaximo(meta: inicio, elementos: [pareja, otra], confirmar: directo)
            XCTAssertTrue(control.continuar(pareja, leer: { self.lectura(self.meta - 1) }, esperar: { _ in }))
            XCTAssertEqual(control.continuar(otra, leer: { self.lectura(self.meta + 1) }, esperar: { _ in }), !directo)
            XCTAssertEqual(control.meta.parada, directo ? .objetivo : nil)
        }
    }

    // MARK: - Lo que dice cada fila

    func testLosProgramasYaCompiladosSeAnuncian() {
        func fila(_ rutas: [String]) -> RevisionDirecta.Fila {
            let raiz = Rutas.enHome("Downloads/Herramienta").path
            for r in rutas { try? fm.createDirectory(atPath: raiz + "/" + r, withIntermediateDirectories: true) }
            defer { try? fm.removeItem(atPath: raiz) }
            try? Data("{}".utf8).write(to: URL(fileURLWithPath: raiz + "/Package.swift"))
            let el = Elemento(nombre: "Intermedios de compilación de Herramienta", detalle: "", consecuencia: "",
                              rutas: rutas.map { URL(fileURLWithPath: raiz + "/" + $0) }, tamanosRutas: rutas.map { _ in 5_000_000 },
                              categoria: .proyectos, riesgo: .seguro, marcable: true, enUso: .proyecto(nombre: "Herramienta", raiz: raiz),
                              cambioAnalizado: Date())
            XCTAssertTrue(AmpliacionDirecta.esIntermedios(el), "\(rutas)")
            return .init(el, previsto: 1)
        }
        XCTAssertEqual(fila([".build"]).aviso?.contains("programas ya compilados que haya en .build."), true)
        XCTAssertNil(fila([".gradle/8.7"]).aviso)
        XCTAssertNil(Escaner.avisoCompilados([URL(fileURLWithPath: "/x/build/intermediates")]))
        XCTAssertEqual(Escaner.avisoCompilados([".build", "DerivedData"].map { URL(fileURLWithPath: "/x/" + $0) })?.contains("en .build y DerivedData."), true)
    }

    func testLaCacheDeBunDiceSiLoCompartidoSeRecupera() throws {
        let cache = Rutas.enHome(".bun/install/cache")
        defer { try? fm.removeItem(at: Rutas.enHome(".bun")) }
        let p = cache.appendingPathComponent("dos@1.2.3@@@1")
        try fm.createDirectory(at: p, withIntermediateDirectories: true)
        try Data(#"{"name":"dos","version":"1.2.3"}"#.utf8).write(to: p.appendingPathComponent("package.json"))
        let hace = Int(Date().addingTimeInterval(-3 * 3600).timeIntervalSince1970)
        var el = try XCTUnwrap(CacheBun.completa(modulos: [], bytes: 9_000_000, ultimo: hace))
        el.tamano = 9_000_000
        el.retenido = 7_000_000
        XCTAssertTrue(AmpliacionDirecta.esBunCompleta(el))
        let fila = RevisionDirecta.Fila(el, previsto: 1)
        XCTAssertEqual(fila.compartido, 7_000_000, "El resultado también lo dice")
        XCTAssertEqual(fila.aviso, "Comparte \(Formato.bytes(7_000_000)) con otras filas o con copias que se conservan. De eso solo se recupera lo que retiren todas las que lo usan.")
        XCTAssertEqual(RevisionDirecta.Fila(el, previsto: 1, comparte: false).aviso,
                       "Comparte \(Formato.bytes(7_000_000)) con copias que se conservan. Ese espacio no se recupera.")
        // Lo que comprimió macOS tampoco cuenta como ahorro, pero nadie lo comparte.
        el.comprimidosSinConfirmar = 2_000_000
        XCTAssertEqual(RevisionDirecta.Fila(el, previsto: 1).compartido, 5_000_000)
        el.retenido = 2_000_000
        XCTAssertEqual(RevisionDirecta.Fila(el, previsto: 1).compartido, 0)
        XCTAssertNil(RevisionDirecta.Fila(el, previsto: 1, comparte: false).aviso)
        XCTAssertNil(RevisionDirecta.Fila(el, previsto: 1).aviso)
    }

    func testLasTareasFinalesSiempreDejanSuMotivo() {
        var s = SeleccionDirecta()
        s.recursos = false
        let fases = AlternativasMaximo.omitidas(s, motivo: "Se canceló la autorización de macOS.")
        XCTAssertEqual(fases.count, 3)
        XCTAssertTrue(fases.allSatisfy { $0.omitido && $0.liberado == 0 })
        XCTAssertEqual(fases.map(\.detalle), ["Se canceló la autorización de macOS.", "Desmarcado en la vista previa.",
                                              "Se canceló la autorización de macOS."])
    }

    func testDetenerExplicaLoQueNoSeEmpezo() {
        let el = conjunta(["alfa-1.2.3"])
        var plan = RevisionDirecta(lote: MaximoDirecto.lote(visibles: [el], indice: nil, sesion: .init(), deficit: 1), fuentes: [])
        var control = ControlMetaMaximo(inicial: lectura(1), objetivo: meta)
        control.comprobar(cancelado: true, leer: { nil })
        plan.conciliar(lote: [el], evidencias: [:], parada: control.parada)
        XCTAssertEqual(plan.filas.first?.resultado?.motivo, ControlMetaMaximo.Parada.cancelacion.detalle)
    }

    @MainActor func testUnAnalisisDeHaceRatoSeRepite() {
        let ahora = Date()
        XCTAssertFalse(Almacen.caducado(nil, ahora: ahora))
        XCTAssertFalse(Almacen.caducado(ahora.addingTimeInterval(-60), ahora: ahora))
        XCTAssertTrue(Almacen.caducado(ahora.addingTimeInterval(-31 * 60), ahora: ahora))
        XCTAssertTrue(Almacen.caducado(ahora.addingTimeInterval(31 * 60), ahora: ahora), "El reloj cambió")
    }

    // MARK: - Detener a mitad

    private func temporal(_ cuerpo: (URL) throws -> Void) throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let base = Rutas.enHome("lm-detener-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        try cuerpo(base)
    }

    func testDetenerUnosTemporalesNoSeConfundeConCambios() throws {
        try temporal { base in
            let prefijo = ".com.prueba.temporales."
            for n in ["AAAAAA", "BBBBBB", "CCCCCC"] {
                try Data(repeating: 1, count: 4096).write(to: base.appendingPathComponent(prefijo + n))
            }
            let lista = TemporalesSueltos.listar(en: base.path, prefijo: prefijo, minHoras: 0, abiertos: ArchivosAbiertos())
            XCTAssertEqual(lista.viejos.count, 3)
            var hechos = 0
            let r = Limpiador.borrarSueltos(en: base.path, prefijo: prefijo, minHoras: 0, inventario: lista.viejos,
                                            cancelado: { hechos == 1 }, alEliminar: { _ in hechos += 1 }, abiertos: { ArchivosAbiertos() })
            XCTAssertTrue(r.detenido)
            XCTAssertEqual(r.borrados, 1)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).count, 2)
            let entero = Limpiador.borrarSueltos(en: base.path, prefijo: prefijo, minHoras: 0, inventario: lista.viejos,
                                                 abiertos: { ArchivosAbiertos() })
            XCTAssertFalse(entero.detenido)
        }
    }

    func testDetenerUnaCompresionNoCambiaNingunArchivoMas() throws {
        try temporal { base in
            let archivos = (0..<4).map { base.appendingPathComponent("datos\($0).txt") }
            for a in archivos { try Data(String(repeating: "línea repetida que se comprime bien\n", count: 8_000).utf8).write(to: a) }
            let copias = Set(try archivos.map { try XCTUnwrap(Compresor.EstadoArchivo(ruta: $0.path)).inodo })
            let plan = PrevisionCompresion(try archivos.map {
                .init(ruta: $0.path, ahorro: 4096, estado: try XCTUnwrap(Compresor.EstadoArchivo(ruta: $0.path)))
            }, ocupan: 1_000_000)
            nonisolated(unsafe) var listo = false
            let r = Compresor.comprimir(Compresion(raices: [base.path], minDias: 0), cancelado: { listo }, prevision: plan,
                                        soloLoteRevisado: true, simular: { fase, _ in
                if case .verificado = fase { listo = true }
                return .seguir
            })
            XCTAssertTrue(listo && r.detenido)
            XCTAssertEqual(r.comprimidos, 0)
            XCTAssertEqual(Set(try archivos.map { try XCTUnwrap(Compresor.EstadoArchivo(ruta: $0.path)).inodo }), copias)
            XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: base.path)), Set(archivos.map(\.lastPathComponent)), "Sin restos")
        }
    }

    // MARK: - Versiones anteriores

    private func version(_ ruta: URL) -> Elemento {
        var el = Elemento(nombre: "Versión anterior de agy", detalle: "", consecuencia: "", rutas: [ruta], tamanosRutas: [4096],
                          tamano: 4096, categoria: .desarrollo, riesgo: .revisar, nivel: .nunca)
        el.oportunidad = .ejecutable(Data("ficticia".utf8), rutasPATH: [])
        return el
    }

    func testLaVersionAnteriorSeOfreceMarcadaSinPrometerAhorro() throws {
        let el = version(Rutas.enHome(".local/bin/agy.1700000000000000000.old"))
        let inventario = [el, version(Rutas.enHome(".local/bin/agy")), version(Rutas.enHome(".gemini/bin/agy.old"))]
        var p = PreparacionDirecta(visibles: inventario, inventario: inventario, indice: Indice(), sesion: .init(), deficit: 5_000_000_000)
        XCTAssertEqual(p.activos, [el.id], "La instalada y las de otras carpetas no se ofrecen")
        let fila = try XCTUnwrap(p.original.filas.first)
        XCTAssertEqual(fila.accion, .version)
        XCTAssertNil(fila.previsto)
        XCTAssertFalse(fila.requiereDescarga)
        XCTAssertEqual(p.original.estimado, 0)
        XCTAssertEqual(p.advertencia?.contains("se borra para siempre: la versión anterior de agy."), true)
        var s = p.seleccion
        s.excluidos.insert(el.id)
        p.actualizar(s)
        XCTAssertTrue(p.activos.isEmpty)
        XCTAssertNil(p.advertencia)
        let o = p.opciones(informe: nil, objetivo: meta).seleccionDirecta
        XCTAssertTrue(o.omite(el.id))
        XCTAssertTrue(AlternativasMaximo.fuentesPrevistas(o.aplicar(a: inventario), indice: Indice()).isEmpty)
    }

    func testSinLaMismaFirmaLaVersionAnteriorSeConserva() throws {
        guard Rutas.casaDePrueba, Rutas.home.path.hasPrefix("/private/tmp/") else { throw XCTSkip("Solo en simulación") }
        let ruta = Rutas.enHome(".local/bin/agy.1700000000000000000.old")
        try fm.createDirectory(at: ruta.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 4096).write(to: ruta)
        defer { try? fm.removeItem(at: ruta) }
        let r = AlternativasMaximo.limpiarVersion(version(ruta), cancelado: { false })
        XCTAssertEqual(r.estado, .omitido)
        XCTAssertTrue(r.rutas.isEmpty && r.bytes == 0)
        XCTAssertTrue(fm.fileExists(atPath: ruta.path))
    }

    // MARK: - Cachés

    func testNoSeAnunciaLoQueSeConservariaSiempre() throws {
        try temporal { base in
            func fila(_ rutas: [URL]) -> Elemento {
                Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: rutas, tamanosRutas: rutas.map { _ in 5_000_000 },
                         tamano: 5_000_000 * Int64(rutas.count), categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
            }
            let limpia = base.appendingPathComponent("limpia"), protegida = base.appendingPathComponent("protegida")
            for u in [limpia.appendingPathComponent("datos"), protegida.appendingPathComponent("Engagement/downloads")] {
                try fm.createDirectory(at: u, withIntermediateDirectories: true)
                try Data([1]).write(to: u.appendingPathComponent("archivo"))
            }
            XCTAssertNotNil(AmpliacionDirecta.sinReparos(fila([limpia])))
            XCTAssertNil(AmpliacionDirecta.sinReparos(fila([protegida])))
            XCTAssertNotNil(AmpliacionDirecta.sinReparos(fila([protegida, limpia])), "Todavía hay algo que hacer")
            XCTAssertNotNil(AmpliacionDirecta.sinReparos(fila([base.appendingPathComponent("no-existe")])))

            // En una caché conocida, la fila deja de ofrecerse y las demás siguen igual.
            let conocida = Rutas.enHome("Library/Caches/com.apple.AppleMediaServices"), otra = Rutas.enHome("Library/Caches/com.apple.helpd")
            defer { for u in [conocida, otra] { try? fm.removeItem(at: u) } }
            for u in [conocida.appendingPathComponent("Engagement/downloads"), otra.appendingPathComponent("Generated")] {
                try fm.createDirectory(at: u, withIntermediateDirectories: true)
            }
            let lista = [fila([conocida]), fila([otra])]
            XCTAssertTrue(lista.allSatisfy(MaximoDirecto.admite))
            let p = PreparacionDirecta(visibles: MaximoDirecto.presentables(lista), inventario: lista, indice: nil, sesion: .init(), deficit: 1_000_000_000)
            XCTAssertEqual(p.activos, [lista[1].id])
        }
    }

    func testLosPaquetesDeNpxSeComprueban() throws {
        let npx = try XCTUnwrap(Escaner.cachesDeDesarrollo.first { $0.rel == ".npm/_npx" })
        let uso = try XCTUnwrap(npx.uso)
        XCTAssertEqual(uso, .rutas(nombre: "Una herramienta de npx", raiz: Rutas.enHome(".npm/_npx").path))
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        p.pidsDeLineas = [700_201]
        for linea in ["npm install", "npm xyz", "npm run create", "node servidor.js", "node /proyectos/npx/servidor.js web", "vim npx.md", "/opt/npx/bin/otro x"] {
            p.lineas = [linea]
            XCTAssertNil(p.quienUsa(uso), linea)
        }
        for linea in ["npm x cowsay", "npm create vite@latest", "npm init playwright", "npm innit vite", "npx cowsay hola", "node /opt/homebrew/bin/npx cowsay", "/usr/local/bin/node /usr/local/lib/node_modules/npm/bin/npx-cli.js cowsay"] {
            p.lineas = [linea]
            XCTAssertEqual(p.quienUsa(uso), "npx", linea)
        }
        // El conector de una app cambia de nombre y no deja nada abierto. Se conserva o espera a que se cierre la app.
        let id = "com.google.antigravity", pid: pid_t = 700_200, app = URL(fileURLWithPath: "/Applications/Antigravity.app")
        p.apps = [.init(nombre: "Antigravity", bundleID: id, pid: pid, url: app)]
        p.lineas = ["npm exec chrome-devtools-mcp@latest --autoconnect", "chrome-devtools-mcp"]
        p.pidsDeLineas = [700_201, 700_202]
        p.padres = [700_201: pid, 700_202: 700_201]
        var el = Elemento(nombre: npx.nombre, detalle: "", consecuencia: "", rutas: [Rutas.enHome(npx.rel)], tamanosRutas: [9_000_000],
                          tamano: 9_000_000, categoria: .desarrollo, riesgo: .seguro, seleccionado: true, marcable: true, enUso: uso)
        Evaluador.actualizarUso(&el, procesos: p)
        XCTAssertTrue(el.abiertoAhora && el.marcable)
        let cierres = CierresDeSesion(activas: PermisoCierreSesion.aplicaciones([el], p, raicesAndroid: []) {
            .init(propietario: getuid(), segundos: 1, microsegundos: UInt64($0), ejecutable: app.path + "/Contents/MacOS/Antigravity")
        }, global: true)
        XCTAssertEqual(cierres.activas.map(\.bloqueo.elementos), [[el.id]])
        var plan = PreparacionDirecta(visibles: [el], inventario: [el], indice: nil, sesion: cierres, deficit: 1_000_000_000)
        XCTAssertEqual(plan.activos, [el.id])
        var s = plan.seleccion
        s.appsExcluidas = [id]
        plan.actualizar(s)
        XCTAssertTrue(plan.activos.isEmpty && plan.lote.usuario.isEmpty)
        // Lanzado desde otro sitio, cerrar la app no lo libera.
        p.padres = [:]
        XCTAssertNil(CierreDeApps.appsQueLoBloquean(el, p))
    }

    // MARK: - Análisis renovado

    func testRenovarElAnalisisConservaLoMarcadoAMano() {
        func fila(_ rutas: [String], _ riesgo: Riesgo = .revisar, marcada: Bool = false) -> Elemento {
            Elemento(nombre: "Fila", detalle: "", consecuencia: "", rutas: rutas.map { Rutas.enHome($0) },
                     categoria: .desarrollo, riesgo: riesgo, seleccionado: marcada)
        }
        let antes = [fila(["a", "b"], marcada: true), fila(["c"], marcada: true), fila(["d"], marcada: true), fila(["e"], marcada: true)]
        var vetada = fila(["d"])
        vetada.desmarcadoAMano = true
        let nuevas = [fila(["b", "a"]), fila(["c"], .cuidado), vetada, fila(["e"], .seguro), fila(["a"]), fila(["z"])]
        let r = MaximoDirecto.recuperarMarcas(antes, en: nuevas) { _ in true }
        XCTAssertEqual(r.map(\.id), nuevas.map(\.id))
        XCTAssertEqual(r.map(\.seleccionado), [true, false, false, true, false, false])
        XCTAssertFalse(r.contains { $0.desmarcadoAMano && $0.seleccionado })
        XCTAssertFalse(MaximoDirecto.recuperarMarcas(antes, en: nuevas) { _ in false }.contains(where: \.seleccionado))
    }

    /// Marcar otra vez la misma fila durante el análisis retira su exclusión. Marcar otra sobre la misma carpeta, no.
    func testVolverAMarcarDuranteElAnalisisRetiraSoloEsaExclusion() throws {
        try temporal { base in
            for n in ["a", "b", "c"] { try fm.createDirectory(at: base.appendingPathComponent(n), withIntermediateDirectories: false) }
            func fila(_ rutas: [String], _ accion: AccionLimpieza = .borrar) -> Elemento {
                Elemento(nombre: "Fila", detalle: "", consecuencia: "", rutas: rutas.map(base.appendingPathComponent),
                         categoria: .desarrollo, riesgo: .seguro, seleccionado: true, accion: accion)
            }
            // Una carpeta que ya no existe no puede venir en la fila nueva, y eso no impide volver a marcarla.
            var vetos = [fila(["a", "b", "falta"]), fila(["c"]), fila(["nada"])]
            for i in vetos.indices { vetos[i].seleccionado = false; vetos[i].desmarcadoAMano = true }
            func quedan(_ marcadas: [Elemento]) -> [UUID] { MaximoDirecto.vigentes(vetos, marcadas: marcadas).map(\.id) }
            let comprime = fila(["c"], .comprimir(Compresion(raices: [base.path + "/c"], minDias: 0)))
            XCTAssertEqual(quedan([]), vetos.map(\.id))
            XCTAssertEqual(quedan([fila(["b", "a"])]), [vetos[1].id, vetos[2].id])
            XCTAssertEqual(quedan([fila(["a"]), comprime]), vetos.map(\.id))
            XCTAssertEqual(quedan([fila(["a", "b", "c"])]), [vetos[2].id])
        }
    }

    /// Si lo desmarcado falta entero al terminar otra limpieza, su app puede volver a crearlo. El botón sigue sin tocarlo.
    @MainActor
    func testLoDesmarcadoQueFaltaEnteroSigueExcluido() throws {
        try temporal { base in
            func fila(_ nombre: String) -> Elemento {
                Elemento(nombre: nombre, detalle: "", consecuencia: "", rutas: [base.appendingPathComponent(nombre)], tamanosRutas: [1], tamano: 1,
                         categoria: .cachesApps, riesgo: .seguro, seleccionado: true)
            }
            var vetada = fila("falta")
            vetada.seleccionado = false
            vetada.desmarcadoAMano = true
            try fm.createDirectory(at: base.appendingPathComponent("sigue"), withIntermediateDirectories: false)
            let sigue = fila("sigue"), a = Almacen()
            a.elementos = [vetada, fila("limpiada"), sigue]
            let r = ResultadoLimpieza(elementosLimpiados: 1, bytesLimpiados: 1, libreAntes: 0, libreDespues: 1, errores: [], modo: .definitivo)
            for _ in 0..<2 {
                a.aplicarResultadoOrquestador(r, refrescarSistema: false)
                XCTAssertEqual(a.elementos.map(\.id), [sigue.id])
                XCTAssertEqual(a.exclusionesAusentes.map(\.id), [vetada.id])
            }
            XCTAssertEqual(a.inventarioDirecto.filter(\.desmarcadoAMano).map(\.id), [vetada.id])
        }
    }

    /// Al salir, una app puede reescribir su caché. Con el análisis de antes, lo que cambió se quedaría sin limpiar.
    @MainActor
    func testSiUnaAppSeCerroTrasElAnalisisElBotonLoRenueva() throws {
        let url = URL(fileURLWithPath: "/Applications/Lector.app"), pid: pid_t = 700_410
        var p = Procesos()
        p.abiertos = ArchivosAbiertos.capturar(pids: [], nombres: [:])
        p.apps = [.init(nombre: "Lector", bundleID: "com.ejemplo.lector", pid: pid, url: url)]
        func identidad(_ segundos: UInt64) -> PermisoCierreSesion.Identidad {
            .init(propietario: getuid(), segundos: segundos, microsegundos: 0, ejecutable: url.path + "/Contents/MacOS/Lector")
        }
        let a = Almacen()
        XCTAssertFalse(a.seCerroAlguna([:]))
        a.abiertasAlAnalizar = PermisoCierreSesion.aplicaciones([], p, raicesAndroid: []) { _ in identidad(1) }
        XCTAssertEqual(a.abiertasAlAnalizar.count, 1)
        XCTAssertFalse(a.seCerroAlguna([pid: identidad(1), 9: identidad(1)]))
        XCTAssertTrue(a.seCerroAlguna([:]))
        XCTAssertTrue(a.seCerroAlguna([pid: identidad(2)]), "Se cerró y se volvió a abrir")
    }

    /// Que falte una carpeta al terminar otra limpieza no la saca de la exclusión.
    func testUnaExclusionNoPierdeLaCarpetaQueFaltaAhora() throws {
        try temporal { base in
            for n in ["a", "b"] { try fm.createDirectory(at: base.appendingPathComponent(n), withIntermediateDirectories: false) }
            var el = Elemento(nombre: "Caché", detalle: "", consecuencia: "", rutas: ["a", "b", "falta"].map(base.appendingPathComponent),
                              tamanosRutas: [1, 2, 3], tamano: 6, categoria: .cachesApps, riesgo: .seguro, seleccionado: true)
            let r = ResultadoLimpieza(elementosLimpiados: 1, bytesLimpiados: 1, libreAntes: 0, libreDespues: 1, errores: [], modo: .definitivo)
            XCTAssertEqual(r.sinLimpiados([el]).first?.rutas, Array(el.rutas.prefix(2)))
            el.seleccionado = false
            el.desmarcadoAMano = true
            XCTAssertEqual(r.sinLimpiados([el]).first?.rutasVetadas, el.rutas.map(\.path))
        }
    }

    func testUnaCasillaNuncaAdmiteLoQueNoPasoLaPrimeraComprobacion() {
        func cache(_ nombre: String) -> Elemento {
            Elemento(nombre: "Caché de \(nombre)", detalle: "", consecuencia: "", rutas: [Rutas.enHome("Library/Caches/" + nombre)],
                     tamanosRutas: [9_000_000], tamano: 9_000_000, categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true)
        }
        var a = cache("com.ejemplo.uno"), b = cache("com.ejemplo.dos")
        XCTAssertTrue([a, b].allSatisfy(MaximoDirecto.admite))
        func lote(_ admitidos: Set<UUID>?) -> [UUID] {
            MaximoDirecto.lote(visibles: [a, b], indice: nil, sesion: .init(), deficit: 1_000_000_000, admitidos: admitidos).usuario.map(\.id)
        }
        XCTAssertEqual(Set(lote(nil)), [a.id, b.id])
        XCTAssertEqual(lote([a.id]), [a.id])
        XCTAssertTrue(lote([]).isEmpty)
        a.desmarcadoAMano = true
        b.marcable = false
        XCTAssertTrue(lote([a.id, b.id]).isEmpty)
    }

    func testLasVersionesDeUnaAppAbiertaSoloLasOfreceElBoton() {
        var el = version(Rutas.enHome(".local/bin/agy.1.old"))
        let indice = Indice()
        indice.versionesEnUso = [el]
        let p = PreparacionDirecta(visibles: [], inventario: indice.versionesEnUso, indice: indice, sesion: .init(), deficit: 5_000_000_000)
        XCTAssertEqual(p.activos, [el.id])
        XCTAssertTrue(p.lote.usuario.isEmpty, "Espera al final, con la app ya cerrada")
        // Desmarcada en el análisis anterior, sigue fuera.
        el.desmarcadoAMano = true
        XCTAssertTrue(AlternativasMaximo.fuentesPrevistas([el] + indice.versionesEnUso, indice: indice).isEmpty)
    }

    func testLosDiccionariosDeRedSoloEnAppsConocidas() {
        func reconoce(_ r: String) -> Bool { CacheAplicacionesMaximo.cacheConocida(Rutas.enHome("Library/" + r)) }
        XCTAssertTrue(reconoce("Application Support/Antigravity/Shared Dictionary"))
        XCTAssertTrue(reconoce("Application Support/Claude/Shared Dictionary"))
        XCTAssertTrue(reconoce("Application Support/Claude/Cache.noindex"))
        XCTAssertFalse(reconoce("Application Support/OtraApp/Cache.noindex"))
        XCTAssertFalse(reconoce("Application Support/OtraApp/Shared Dictionary"))
        XCTAssertFalse(reconoce("Application Support/Claude/IndexedDB"))
        XCTAssertFalse(reconoce("Application Support/Claude/Local Storage"))
        XCTAssertFalse(reconoce("Application Support/Claude/Session Storage"))
    }

    /// Los registros de los conectores y los complementos de Claude no son la caché de la app.
    func testLasCarpetasQueSoloLlevanElNombreDeUnaAppProtegidaNoSeAdmiten() throws {
        func admite(_ nombre: String, _ clave: String? = nil) -> Bool {
            MaximoDirecto.admite(Elemento(nombre: "Caché de \(nombre)", detalle: "", consecuencia: "", rutas: [Rutas.enHome("Library/Caches/" + nombre)],
                tamanosRutas: [9_000_000], tamano: 9_000_000, categoria: .cachesApps, riesgo: .seguro, seleccionado: true, marcable: true,
                enUso: .app(nombre: nombre, claves: [clave ?? nombre, nombre]), dueno: nombre))
        }
        for n in ["claude-cli-nodejs", "claude-hostloop-plugins", "Codex Framework", "opencode-otro", "antigravity-cli", "BraveUpdate"] {
            XCTAssertFalse(admite(n), n)
        }
        for n in ["Codex", "Claude", "com.openai.codex", "com.anthropic.claudefordesktop", "ai.opencode.desktop", "Firefox-otro", "deno"] {
            XCTAssertTrue(admite(n), n)
        }
        // Dentro puede haber una actualización descargada o las bases de un programa de Deno.
        for r in ["ai.opencode.desktop/Updates", "deno/location_data"] {
            let u = Rutas.enHome("Library/Caches/" + r)
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: u.deletingLastPathComponent()) }
            XCTAssertFalse(admite(Rutas.nombre(Rutas.padre(u.path))), r)
        }
    }
}
