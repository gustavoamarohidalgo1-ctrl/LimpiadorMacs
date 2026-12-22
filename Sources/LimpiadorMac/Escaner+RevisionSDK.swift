import Foundation

extension Escaner {
    /// Ni la ubicación que declara Gradle ni los metadatos de un paquete prueban
    /// que todos sus archivos estén en una descarga recuperable. Conservar la
    /// información de diagnóstico y dejar la carpeta entera para revisión manual.
    static func descargasYFuentesAndroid(en sdk: URL) -> [Elemento] {
        let uso = EnUso.app(nombre: "Android Studio", claves: ["com.google.android.studio"])
        let consecuencia = "Si lo seleccionas, todo el contenido irá a la Papelera. Revisa antes que no haya documentos o cambios locales."
        var resultado: [Elemento] = []
        let parciales = [".temp", ".downloadIntermediates"].map { sdk.appendingPathComponent($0) }.filter(Rutas.existe)
        if !parciales.isEmpty {
            resultado.append(Elemento(
                nombre: "Posibles descargas a medias del SDK de Android",
                detalle: "Carpetas temporales en la ruta indicada para el SDK.",
                consecuencia: consecuencia, rutas: parciales, categoria: .emuladores, riesgo: .revisar,
                motivos: [.aviso("questionmark.folder", "Origen sin comprobar",
                    "La ruta del SDK puede estar obsoleta. El nombre de la carpeta no confirma que Android Studio haya descargado sus archivos.")],
                enUso: uso, dueno: "Android Studio", nivel: .nunca))
        }
        for fuente in Rutas.hijos(sdk.appendingPathComponent("sources")) where Rutas.esCarpeta(fuente) {
            let version = fuente.lastPathComponent
            let identificada = fuentesIdentificadas(fuente, sdk: sdk)
            resultado.append(Elemento(
                nombre: identificada ? "Código fuente de Android \(version.dropFirst(8))" : "Carpeta sin identificar en sources (\(version))",
                detalle: identificada ? "Fuentes del SDK para consultar en el editor." : "Los metadatos no confirman que sea un paquete de Android.",
                consecuencia: consecuencia, rutas: [fuente], categoria: .emuladores, riesgo: .revisar,
                motivos: [.aviso("doc.text", "Contenido por revisar",
                    "Aunque el SDK Manager pueda recuperar un paquete, se perderían archivos propios y cambios locales al vaciar la Papelera.")],
                enUso: uso, dueno: "Android Studio", nivel: .nunca))
        }
        return resultado
    }

    /// Sirve únicamente para rotular una fuente en el inventario. Ni siquiera una
    /// coincidencia válida autoriza retirar el árbol ni sus cambios posteriores.
    private static func fuentesIdentificadas(_ url: URL, sdk: URL) -> Bool {
        let nombre = url.lastPathComponent
        guard nombre.range(of: #"^android-[0-9]{1,3}\z"#, options: .regularExpression) != nil,
              Rutas.real(url) == sdk.path + "/sources/" + nombre,
              BibliotecaDePrueba.propio(sdk.path, carpeta: true), BibliotecaDePrueba.propio(url.path, carpeta: true),
              let datos = ProgramaMaximo.leer(url.path + "/source.properties", maximo: 16_384),
              let texto = String(data: datos, encoding: .utf8),
              texto.components(separatedBy: .newlines).contains("AndroidVersion.ApiLevel=" + nombre.dropFirst(8)),
              let xml = ProgramaMaximo.leer(url.path + "/package.xml", maximo: 262_144),
              let paquete = String(data: xml, encoding: .utf8) else { return false }
        return paquete.contains("path=\"sources;\(nombre)\"")
    }
}
