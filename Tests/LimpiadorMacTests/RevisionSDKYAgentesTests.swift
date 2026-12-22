import Foundation
import XCTest
@testable import LimpiadorMac

final class RevisionSDKYAgentesTests: XCTestCase {
    private let contexto = Contexto(indice: Indice(), apps: AppsInstaladas(), procesos: Procesos(), accesoTotal: false)

    private func comprobarProteccion(_ candidatos: [Elemento]) {
        var lista = candidatos
        for j in lista.indices {
            Evaluador.evaluar(&lista[j], contexto)
            XCTAssertFalse(lista[j].seleccionado)
            XCTAssertFalse(lista[j].marcable)
            XCTAssertTrue(lista[j].vaSiempreALaPapelera)
            XCTAssertEqual(lista[j].nivel, .nunca)
        }
        let plan = PlanMaximo.calcular(lista)
        XCTAssertEqual(plan.nunca.count, lista.count)
        XCTAssertTrue(plan.aLimpiar(incluirOptIn: true, incluirAgresivos: true).isEmpty)
        let lote = LoteMaximo(plan: plan, visibles: lista, indice: nil, bloqueos: [], bloqueoGradle: nil,
                              incluirOptIn: true, agresivos: true)
        XCTAssertTrue(lote.usuario.isEmpty)
        XCTAssertEqual(lote.bytesInmediatos, 0)
    }

    func testRutaDeSDKObsoletaConPDFYFuentesReconocidasSiguenVisibles() throws {
        let fm = FileManager.default
        let raiz = URL(fileURLWithPath: Rutas.real(fm.temporaryDirectory)).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: raiz, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: raiz) }
        func escribir(_ rel: String, _ contenido: String) throws {
            let url = raiz.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contenido.utf8).write(to: url)
        }
        try escribir("Documents/Local/.temp/contrato.pdf", "%PDF-prueba")
        try escribir("Documents/Local/.downloadIntermediates/parche.diff", "cambio")
        try escribir("Documents/Local/sources/Cliente/informe.pdf", "%PDF-único")
        try escribir("Downloads/Control/.temp/control.pdf", "%PDF-control")
        let parciales = Escaner.descargasYFuentesAndroid(en: raiz.appendingPathComponent("Documents/Local"))
        XCTAssertEqual(Set(parciales.flatMap(\.rutas).map(\.lastPathComponent)), [".temp", ".downloadIntermediates", "Cliente"])
        comprobarProteccion(parciales)

        try escribir("sdk/sources/android-35/source.properties", "AndroidVersion.ApiLevel=35\nPkg.Revision=1")
        try escribir("sdk/sources/android-35/package.xml", "<localPackage path=\"sources;android-35\"/>")
        try escribir("sdk/sources/android-35/propio.java", "class Propio {}")
        let fuentes = Escaner.descargasYFuentesAndroid(en: raiz.appendingPathComponent("sdk"))
        XCTAssertEqual(fuentes.map(\.nombre), ["Código fuente de Android 35"])
        comprobarProteccion(fuentes)
        try escribir("sdk/sources/android-35/source.properties", "AndroidVersion.ApiLevel=34")
        let incoherente = Escaner.descargasYFuentesAndroid(en: raiz.appendingPathComponent("sdk"))
        XCTAssertTrue(incoherente.first?.nombre.contains("sin identificar") == true)
        comprobarProteccion(incoherente)
    }

    func testOtrasReglasNoPuedenSeleccionarUnSDKFueraDeLasUbicacionesHabituales() {
        let lista = [".temp", ".downloadIntermediates", "sources/Cliente", "build-tools/33", "platforms/android-35",
                     "system-images/android-35/default/x86_64", "extras/intel/propio"].map { ruta in
            Elemento(nombre: "SDK", detalle: "", consecuencia: "",
                     rutas: [Rutas.enHome("Documents/Local/" + ruta)], tamano: 2_400_000,
                     categoria: .emuladores, riesgo: .seguro, seleccionado: true, dueno: "Android Studio")
        }
        comprobarProteccion(lista)
    }

    func testSesionesDeDosYVeinticuatroHorasYSusResultadosQuedanProtegidos() {
        for (id, agente) in [("commandcode", "CommandCode"), ("claude", "Claude Code")] {
            let raiz = Rutas.tmp + "/\(id)-\(getuid())"
            XCTAssertNil(Escaner.agenteTemporal(raiz + "0/-proyecto/sesion"))
            for horas in [2, 3, 23, 24, 25] {
                let lista = ["", "/informe.csv", "/parche.diff", "/base.sqlite", "/desconocido"].map { sufijo in
                    let ruta = raiz + "/-proyecto/sesion" + sufijo
                    XCTAssertEqual(Escaner.agenteTemporal(ruta), agente)
                    return Elemento(nombre: "Temporales de CommandCode (sesion)", detalle: "", consecuencia: "",
                        rutas: [URL(fileURLWithPath: ruta)], tamano: 2_400_000,
                        ultimoUso: Date().addingTimeInterval(-Double(horas) * 3600),
                        categoria: .sistema, riesgo: .seguro, seleccionado: true,
                        dueno: agente, nivel: horas < 24 ? .maximo : .normal)
                }
                comprobarProteccion(lista)
            }
        }
    }

    func testCacheTemporalAjenaASesionesPermaneceMarcable() {
        var el = Elemento(nombre: "Caché", detalle: "", consecuencia: "",
            rutas: [URL(fileURLWithPath: Rutas.tmp + "/npm-cache-123")], tamano: 2_400_000,
            categoria: .sistema, riesgo: .seguro, seleccionado: true)
        Evaluador.evaluar(&el, contexto)
        XCTAssertTrue(el.marcable)
        XCTAssertEqual(PlanMaximo.calcular([el]).aLimpiar().map(\.id), [el.id])
    }
}
