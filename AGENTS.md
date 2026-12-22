# Instrucciones permanentes para LimpiadorMac

Lee este archivo antes de investigar o modificar el proyecto, incluso al empezar una conversación nueva. Conserva estas instrucciones al actualizar la aplicación o preparar una copia del proyecto. Solo cambia estas preferencias si Gustavo lo pide expresamente.

## Diseño original

- La vista previa de «Liberar al máximo» es fundamental para que Gustavo pueda comprobar lo que hace la app. Presérvala en cada versión. Automatizar una tarea o quitar confirmaciones nunca autoriza ocultar la vista previa, sustituirla por una barra de progreso ni reducirla a un total de bytes. Solo Gustavo puede pedir expresamente que se retire.
- Antes de cerrar apps o modificar archivos, muestra la hoja original de revisión con la lista legible del lote real y sus opciones para marcar y desmarcar. Identifica cada operación, nombre, ruta y tamaño disponible. Distingue los cierres, la eliminación, la compresión y lo que solo puede determinar macOS más adelante. Da tiempo para revisar y permite pausar o cancelar. La limpieza debe continuar sola sin un clic de confirmación.
- Durante la ejecución, muestra la operación en curso. Al terminar, permite comparar el plan con los resultados por elemento, incluidas las rutas afectadas, las incorporaciones tras el cierre, los cambios parciales, los errores y el motivo de cada omisión. No presentes una estimación, un intento o una orden enviada al sistema como un borrado confirmado.
- Conserva el diseño original de LimpiadorMac. Respeta la distribución del Resumen, la barra inferior, los botones, tamaños, colores, iconos y espaciados. Una petición para mejorar la limpieza no autoriza un rediseño.
- La vista previa es interactiva. TODAS las casillas disponibles deben venir MARCADAS por defecto cada vez que se inicia «Liberar al máximo». Incluye las casillas de grupos y elementos. No recuerdes casillas desmarcadas de una pasada anterior. Conserva las exclusiones expresas del análisis actual y todas las protecciones. No ofrezcas acciones prohibidas ni actives acciones que requieran un consentimiento distinto.
- Cada casilla debe controlar realmente la ejecución. Al desmarcar, recalcula el espacio y conserva esa exclusión hasta el final, incluso tras cerrar apps, volver a analizar, usar permisos de administrador o quedar espacio pendiente. Permite volver a marcar antes del inicio. Nunca sustituyas estas opciones por una lista meramente informativa.
- Al pulsar «Liberar al máximo», usa un indicador de progreso lineal y discreto. Nunca muestres una rueda de carga grande.
- Si aún falta espacio, el mismo clic en «Liberar al máximo» debe ejecutar automáticamente las tareas permitidas que ofrecía la antigua ventana final. No añadas otra ventana ni una segunda lista de selección al final. Las casillas pertenecen a la vista previa inicial. Si no se cambian, la limpieza continúa sola sin pedir un segundo clic. Muestra el resultado y lo que falte en el resumen habitual.

## Alcance de «Liberar al máximo»

- La meta es alcanzar 200 GB libres reales en el disco interno, comprobados al terminar. Distingue el espacio libre del purgable y del ahorro estimado. Si no se alcanza la meta, informa la cifra medida sin presentar el objetivo como cumplido.
- Todo el flujo debe arrancar con un solo clic. Conserva el cierre forzoso automático de las apps de usuario verificadas que estaban abiertas al pulsar el botón. Protege los procesos esenciales, las apps abiertas después del clic y los archivos en uso.
- Gustavo se ocupa personalmente de las aplicaciones instaladas. No desinstales, borres, comprimas, sustituyas ni modifiques aplicaciones, sus componentes instalados ni las herramientas de desarrollo. No las ofrezcas como forma de alcanzar la meta. Esta regla también se aplica si la limpieza se ejecuta con privilegios de administrador.
- Respeta los datos personales, proyectos, sesiones e historiales de usuario. No traslades datos a otros discos, a la nube ni fuera del equipo.
- La fase final incluye las copias verificadas de Cargo y las purgas selectivas de Spotlight y recursos descargables. Si todavía falta espacio y los registros de diagnóstico de macOS ocupan al menos 500 MB, indica claramente en la autorización nativa que se borrará ese historial de forma definitiva.
- Utiliza la autorización nativa de macOS cuando sea necesaria, aunque tenga que pedirse varias veces. No omitas la revisión de zonas protegidas porque la limpieza normal haya terminado. No pidas contraseñas por el chat.

## Ampliación que pidió Gustavo el 21 de diciembre de 2026

Gustavo pidió que el botón «Liberar al máximo» gestione también lo siguiente, sin importar cuántas veces macOS pida la contraseña. Las reglas anteriores siguen vigentes.

- Lo que se vuelve a descargar o a compilar: dependencias de proyectos con archivo de bloqueo de Bun o npm, intermedios de compilación, la caché completa de Bun, la descarga de Electron, las cachés de gestores de paquetes y de Gradle (no el programa Gradle) y los instaladores `.dmg` de apps que ya están instaladas. Conserva los paquetes que alguien cambió después de instalarlos y los que no vienen de un registro público.
- Solo si al final falta espacio y su casilla sigue marcada: las versiones anteriores ya sustituidas de agy y OpenCode CLI, las imágenes generadas por Codex y la máquina virtual de Colima con lo que guarde. No se recuperan. Mantén su grupo aparte, la advertencia en rojo con los nombres de las bases de datos que se perderían y los 25 segundos de revisión.
- Si Gradle sigue abierto sin compilar nada, el botón le pide que termine antes de retirar sus cachés y lo avisa en la vista previa. Nunca lo fuerza ni interrumpe una compilación.
- Detener la limpieza o cancelar una autorización de macOS impide llegar a lo que no se recupera. Si la máquina virtual está parada, no se puede mirar o guarda algo que la vista previa no enseñó, consérvala y explícalo.
- Protege siempre Claude y Claude Code, ChatGPT y Codex, Brave, Antigravity y OpenCode: sus apps, sesiones, historiales, ajustes y componentes.
- El código, la configuración, los archivos de bloqueo y las entregas de los proyectos no se tocan. Tampoco un `.zip` de proyecto que no coincida del todo con su carpeta.
- Esta autorización no se extiende a otros datos. Para ampliarla hace falta que Gustavo lo pida.

## Forma de trabajar

- Antes de entregar una actualización, compara la vista previa con el diseño original y verifica con datos de prueba las tres etapas (antes, durante y después). Comprueba que todas las casillas estén marcadas de inicio, que desmarcarlas cambie el plan y lo ejecutado, que la lista siga visible antes de cualquier cierre o borrado, que la pausa y la cancelación funcionen y que cada resultado corresponda al elemento anunciado. Si un cambio solicitado entra en conflicto con esta visibilidad, explícaselo a Gustavo antes de retirarla.
- Si se solicita investigar, trabaja en modo de solo lectura hasta que se autorice aplicar los cambios.
- Verifica que el flujo automático no toque instalaciones ni abra un diálogo al faltar espacio. Prueba con archivos temporales y mantén separada la ejecución real de la limpieza en el Mac del usuario.
- Conserva este archivo en la raíz del proyecto para que estas preferencias sigan disponibles aunque se borre el historial del chat.
