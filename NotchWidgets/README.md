# NotchWidgets

<img src="icono.png" width="128" alt="Ícono de NotchWidgets">

App nativa para macOS que convierte el notch del MacBook en un panel de widgets de **Liquid Glass**, al estilo del Dynamic Island del iPhone, con un reproductor para la pantalla de bloqueo y un paquete de widgets de escritorio a juego. Pasa el ratón por encima del notch y se despliega hacia abajo; al alejarlo, se vuelve a cerrar.

![Vista previa](vista-previa.png)

## Widgets

| Widget | Qué hace |
|---|---|
| **Fecha y batería** | La fecha a la izquierda del notch y el porcentaje de batería a la derecha (verde si está cargando, rojo si baja del 20 %). |
| **Apple Music** | Portada, canción, artista, álbum, barra de progreso y botones de anterior / reproducir-pausa / siguiente. La tarjeta lleva de fondo un toque de la portada muy desenfocada, casi transparente arriba. **Tocar la portada o el nombre de la canción abre Música** en esa canción: si es de Apple Music, abre su álbum con la canción marcada; si es un archivo tuyo, la muestra en tu biblioteca. El notch se cierra al instante. Los botones se encogen un poco al pulsarlos, y la barra vuelve a cero en cuanto pasas de canción, sin esperar a Música. Con el notch cerrado, mientras suena algo, muestra la portada a la izquierda y unas ondas animadas a la derecha, del color de la portada, como en la Dynamic Island. Las ondas las anima macOS por su cuenta (Core Animation), así que la app casi no gasta CPU mientras suena música (~0,2 %). Al abrir y cerrar, el contenido queda recortado dentro de la forma negra y se apaga antes de que el notch se encoja, así nada queda flotando. |
| **Calendario** | El mes actual con el día de hoy marcado en blanco. Las flechas ‹ › cambian de mes y el botón **Hoy** (o tocar el nombre del mes) vuelve al actual. Al cerrar el notch vuelve solo al mes actual. |
| **Nota rápida** | Un bloc de texto que se guarda solo. |
| **Música en la pantalla de bloqueo** | Cuando el Mac está bloqueado y suena algo en Música, aparece el reproductor a pantalla completa (ver abajo). **Tocar la portada cambia entre grande y pequeño.** El pequeño es una tarjeta teñida con el color del álbum: la portada llena el lado izquierdo y se funde con la tarjeta. La app recuerda cuál dejaste. Desaparece al desbloquear o si se detiene la música. |
| **Barra de progreso** | En el notch y en la pantalla de bloqueo, haz clic en la barra para saltar a ese punto de la canción, o arrástrala para adelantar o retroceder. |
| **Pantalla completa y letra** | Es la vista por defecto, como en iOS 26 y iPadOS: la portada (animada, si el álbum tiene animación en Apple Music) cubre toda la pantalla, incluso detrás de la foto de usuario y la contraseña, con la fecha y la hora arriba. En el centro, sobre los controles, va la portada completa en un cuadro (si es animada, se mueve igual que el fondo: los cuadros del mismo video se muestran en una capa normal, sin decodificarlo dos veces, porque macOS no redondea las esquinas de una capa de video). El botón ❝, dentro del panel, muestra la letra sincronizada: la portada se desliza a la izquierda y la letra aparece a su lado, resaltando la línea que suena; tocar una línea salta a ese momento. Con la letra abierta, el fondo se oscurece para que se lea bien. Tocar la portada vuelve al reproductor pequeño. Mientras está a pantalla completa, la pantalla no se apaga. |
| **Más controles** | En el panel grande: favorita (★), aleatorio, repetir, volumen y un menú ••• con agregar a la biblioteca o a una playlist, favoritos, sugerir menos, reproducir en otro altavoz (AirPlay) e ir al álbum al desbloquear. Apple Music no deja que otras apps creen estaciones, abran la información de la canción ni compartan, así que esas opciones no están. |

## Liquid Glass

- **Notch.** Cerrado es negro, para confundirse con el notch físico; al abrirse se convierte en cristal real de macOS (`glassEffect`), que refracta y desenfoca lo que hay detrás, con un degradado: negro arriba, pegado al notch, y cada vez más transparente al bajar. Las tarjetas de dentro son piezas translúcidas con un borde de luz, y la de música deja ver el cristal a través de la portada desenfocada.
- **Pantalla de bloqueo.** Los controles, el botón de la letra y el menú ••• van en un panel de cristal sobre la portada.
- Respeta el ajuste de transparencia de macOS. En macOS 14 y 15 (sin Liquid Glass) se usa un material translúcido parecido.

## Widgets de escritorio

Seis widgets nativos (WidgetKit). Con los iconos y widgets en **Transparente** o **Tintado**, macOS les quita el fondo y les pone su propio Liquid Glass, igual que a los de Apple.

![Widgets de escritorio](vista-widgets.png)

| Widget | Tamaños | Qué hace |
|---|---|---|
| **Música** | pequeño, mediano | La canción que suena, con la portada, el avance y los botones. Tocarlo abre la canción en Música. |
| **Calendario con meses** | pequeño, mediano | Flechas para cambiar de mes sin abrir nada; tocar el nombre del mes vuelve al actual (o vuelve solo a los 5 minutos). |
| **Nota rápida** | pequeño, mediano, grande | La misma nota del notch. Tocarla abre el notch listo para escribir. |
| **Mi Mac** | pequeño, mediano | Batería, memoria, disco y tiempo encendido. Se actualiza más o menos cada 15 minutos (el ritmo lo decide macOS). |
| **Cuenta regresiva** | pequeño | Días para una fecha. Clic derecho › **Editar** para ponerle nombre y fecha. |
| **Progreso** | pequeño, mediano | Cuánto va del día, la semana, el mes y el año. |

Para ponerlos: clic derecho en el escritorio › **Editar widgets** › busca **NotchWidgets** y arrastra los que quieras. Los de Música y Nota necesitan que la app esté abierta.

Los widgets corren aparte de la app, en un entorno aislado. La app les deja la canción, la portada y la nota en una carpeta de grupo y les avisa cuando algo cambia; los botones de música avisan a la app, que es la que habla con Música.

## Tienda de widgets transparentes

Widgets que dibuja la propia app sobre el escritorio, sin fondo ni caja: solo letra y líneas. (Los de WidgetKit siempre llevan la caja que les pone macOS.) Se eligen y se editan en la **Tienda de widgets**: ícono de la barra de menús › **Tienda de widgets…**, o abriendo NotchWidgets desde Aplicaciones.

![Tienda de widgets](vista-tienda.png)

- **Catálogo.** 17 widgets con 37 diseños: reloj, fecha, saludo, clima, música, calendario, agenda, nota, progreso, cuenta regresiva, tu texto, batería, RAM y CPU, apps, discos, internet y bolsa. Arriba se elige un estilo (Limpia, Fina, Editorial, Redonda, Técnica, Cartel, Didot, Neón) y todo el catálogo se ve con él. Se puede poner el mismo widget varias veces.
- **Conjuntos.** Escritorios completos ya armados: Aire, Editorial, Taller y Cartel.
- **Editor.** Diseño, letra (seis del sistema o cualquiera instalada), grosor, espacio entre letras, mayúsculas, tamaño del widget, del texto pequeño y de las líneas, color del texto y de los detalles, opacidad, alineación, sombra y el contenido propio de cada uno (ciudad, acción, texto, fecha…). Los cambios se ven al momento en el escritorio, y **Usar este estilo en todos** los pone a combinar.
- **En el escritorio.** Se arrastran; con clic derecho se editan, se duplican o se quitan.

![Editor](vista-editor.png)

![Conjunto Editorial](vista-escritorio.png)

La agenda solo pide permiso de Calendario y Recordatorios al pulsar **Permitir acceso**. El clima viene de [Open-Meteo](https://open-meteo.com) y la bolsa de Yahoo Finance (no es una API oficial): la app envía solo la ciudad y el símbolo; no usa tu ubicación, por defecto toma la ciudad de la zona horaria. Cuando quedan tapados por otras ventanas dejan de actualizarse.

## Vistas

![Calendario en enero](vista-enero.png)

![Reproductor en la pantalla de bloqueo](vista-bloqueo.png)

![Pantalla completa](vista-bloqueo-completa.png)

![Menú de la canción](vista-menu.png)

![Letra sincronizada](vista-letra.png)

Otros detalles:

- No aparece en el Dock. Tiene un ícono en la barra de menús con **Abrir al iniciar sesión**, **Música en la pantalla de bloqueo**, **Portada también detrás de la contraseña** (para activarlas o desactivarlas) y **Salir**.
- En un Mac sin notch (o con una resolución que lo deja fuera) se muestra como una cápsula negra arriba al centro. Con un monitor externo se queda en la pantalla del MacBook.
- Funciona en todos los escritorios y sobre apps en pantalla completa.

## Ícono

El notch negro, y debajo los widgets de cristal, con las ondas de la música. Está hecho por capas con el formato de Icon Composer (`Sources/AppIcon.icon`), así que macOS le pone su propio Liquid Glass y tiene versión para los modos claro, oscuro, transparente y tintado. En macOS 14 y 15 se usa la versión normal.

## Requisitos

- macOS 14 (Sonoma) o posterior. El Liquid Glass y los widgets de escritorio, macOS 26 o posterior.
- Para compilar: Xcode 26 o posterior, y una identidad de firma *Apple Development* (gratis: Xcode › Ajustes › Cuentas). Sin ella compila igual, pero los widgets de Música y Nota no reciben datos.

## Compilar

```bash
bash build.sh
```

Crea `build/NotchWidgets.app`, firmada con tu identidad de desarrollo (o ad-hoc si no hay ninguna).

## Instalar y abrir al iniciar sesión

```bash
ditto build/NotchWidgets.app /Applications/NotchWidgets.app
/Applications/NotchWidgets.app/Contents/MacOS/NotchWidgets --enable-login
open /Applications/NotchWidgets.app
```

El segundo comando registra la app para que se abra sola al iniciar sesión. También se puede activar o desactivar desde el ícono de la barra de menús, o en Configuración del Sistema › General › Ítems de inicio.

## Permiso de Música

La información de la canción llega por una notificación pública de la app Música. La posición, la portada y los controles van con Apple Events directos (más rápidos, por su propia cola: los botones responden al instante aunque Música tarde en entregar una portada). Por eso la primera vez macOS pregunta si NotchWidgets puede controlar Música: responde **Aceptar**. Si lo rechazaste, actívalo en Configuración del Sistema › Privacidad y seguridad › Automatización.

NotchWidgets nunca abre Música por su cuenta: si está cerrada, la tarjeta muestra un botón **Abrir Música**. Para que al tocar la portada se abra la canción exacta, la app busca el enlace de la canción en la API pública de iTunes al abrir el notch (una sola consulta por álbum).

**Si macOS lo niega por error.** Al iniciar sesión (sobre todo tras actualizar macOS), el servicio de permisos puede fallar al comprobar la firma de la app y rechazarla aunque el permiso esté dado; ese rechazo dura hasta que la app se cierra, y cambiar el interruptor en Configuración no lo arregla. NotchWidgets lo detecta, abre una copia nueva que comprueba el permiso y, si lo tiene, ocupa el lugar de la anterior (`AutomationRelay.swift`).

> Si cambia la firma de la app (por ejemplo, de ad-hoc a tu identidad), macOS vuelve a pedir este permiso una vez.

## Pantalla de bloqueo

macOS no ofrece una forma pública de dibujar sobre la pantalla de bloqueo. NotchWidgets usa el framework privado SkyLight (la misma técnica que [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow)): crea un espacio de nivel 400, el que usa el Centro de notificaciones sobre la pantalla bloqueada, y coloca ahí la ventana del reproductor. Detecta el bloqueo con las notificaciones `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`, con entrega inmediata (por defecto macOS se las retrasa a las apps en segundo plano). Como el aviso de desbloqueo aún puede llegar un instante tarde, mientras está bloqueado también consulta el estado de la sesión (`CGSessionCopyCurrentDictionary`) 12 veces por segundo y quita el reproductor, sin animación, en cuanto macOS deja de estar bloqueado.

Como es una API privada, una actualización de macOS puede romperla; en ese caso el reproductor simplemente no aparece y el resto de la app sigue funcionando.

En pantalla completa, las ventanas dejan libre una zona pequeña abajo al centro (300 × 215 pt), justo donde macOS muestra la foto de usuario, el nombre y la contraseña, para que siempre se pueda desbloquear. Mientras está abierta, la app pide a macOS que no apague la pantalla (`IOPMAssertion` de tipo *PreventUserIdleDisplaySleep*) y lo suelta al volver al reproductor pequeño o al desbloquear.

## Portada a toda pantalla y portadas animadas

- **Toda la pantalla se mueve.** El fondo lo dibujan tres ventanas con Core Animation: una arriba (con los controles) y dos abajo, a los lados de la foto de usuario y la contraseña. Las tres muestran el mismo video, del mismo reproductor, así que van perfectamente sincronizadas. Solo queda libre un recuadro detrás de la foto y la contraseña (las ventanas no pueden taparlas sin ocultarlas), y el video se difumina al llegar a él.
- **Detrás de la contraseña.** macOS dibuja la foto y la contraseña sobre el fondo de pantalla, así que, mientras el reproductor está a pantalla completa, la app pone de fondo la misma portada fija con las mismas sombras (dibujada píxel a píxel igual que las ventanas, sin costuras). Al volver al reproductor pequeño, al desbloquear o al cerrar la app, devuelve el fondo original. Lo guarda antes de cambiarlo, así que si la app se cerrara de golpe, lo restaura la próxima vez que se abra. Se puede desactivar en el menú.
- **¿Por qué no hay video detrás de la contraseña?** Se probó en la pantalla bloqueada con franjas de colores puestas con distintas técnicas (espacios de SkyLight de nivel 1, 100, 200, 300 y 400, y ventanas normales a varios niveles). macOS dibuja el fondo y la contraseña en una misma ventana: todo lo que va debajo queda oculto y todo lo que va encima tapa la contraseña. Por eso esa zona es una imagen fija, lo más pequeña posible (medida sobre una captura real) y con un borde de solo 45 pt.
- **Franja desenfocada.** La parte de abajo de la pantalla (360 pt) se desenfoca, como en el reproductor de iOS. El desenfoque del video se calcula en vivo (unas 30 veces por segundo, a 1/4 de resolución, con Core Image en la GPU, directamente en superficies de la GPU que se reutilizan) a partir de los cuadros del propio video, y el fondo de pantalla lleva el mismo desenfoque de la imagen fija. Así la zona quieta de la contraseña no se distingue del video que la rodea.
- **Cambio de canción sin cortes.** Mientras llega la portada de la canción nueva se queda la anterior (nunca se ve negro). La imagen nueva, su franja desenfocada y el fondo de pantalla se preparan juntos en segundo plano, y las ventanas cambian en el mismo momento en que se pone el fondo, con un fundido. El video anterior se desvanece antes de cambiar al nuevo. Las canciones del mismo álbum no vuelven a buscar nada: el video sigue en bucle sin cortes.
- **Transiciones fluidas.** El fondo de pantalla se prepara en segundo plano en cuanto se conoce la portada, y abrir o cerrar la letra no lo cambia: solo oscurece el video con un degradado. Las consultas a Música también van en segundo plano, para no frenar las animaciones.
- **Datos siempre de la canción actual.** Una lectura de Música pedida justo antes de un cambio de canción puede llegar después y traer la canción anterior; ahora se descarta, así que ni el título ni la portada vuelven atrás un instante.
- **Portada correcta al cambiar de canción (notch y reproductor pequeño).** Con canciones de Apple Music (las que no son archivos tuyos), la app Música muchas veces no entrega portada o entrega la de otra canción que ya sonó. Por eso:
  - En cuanto cambia la canción, se pregunta a la vez al catálogo de Apple y a Música (que en pleno cambio puede tardar ~1 s en responder). La del catálogo (el mismo álbum, comprobado por nombre y artista; nunca una versión instrumental u otra variante si no es la que suena) se muestra en cuanto llega, normalmente en 0,2–0,5 s. La búsqueda empieza por una sola consulta y solo si no responde en 0,35 s se suman las de respaldo (todos los álbumes del artista y la canción), en paralelo.
  - Si la canción es un archivo propio, manda la portada del archivo. Si el álbum no está en el catálogo, se usa la de Música.
  - Cada imagen que entrega Música queda asociada al primer álbum con el que llegó: si después aparece con otro álbum, es vieja y no se muestra.
  - Las portadas se guardan por álbum y la búsqueda en el catálogo se comparte con la pantalla de bloqueo, así que volver a una canción o seguir en el mismo álbum es instantáneo.
  - Mientras llega la nueva, la anterior solo se queda 0,3 s y luego se ve una tarjeta gris neutra con una nota musical, como en Música; nunca una portada equivocada.
  - Cada carga queda en el registro del sistema, con su origen y lo que tardó: `log stream --predicate 'subsystem == "local.notchwidgets"'`.
- **Portada en alta resolución.** La de la app Música suele ser pequeña; la app busca el álbum en la API pública de búsqueda de iTunes y descarga la portada a 2000×2000. Solo acepta un álbum con el mismo nombre y del mismo artista (busca por nombre, luego entre todos los álbumes del artista y por último por la canción); si no lo encuentra con certeza, usa la portada de Música en vez de arriesgarse a mostrar la de otro álbum.
- **Portadas animadas.** La página pública del álbum en music.apple.com incluye los videos de la portada animada (`motionDetailSquare` / `motionDetailTall`, en HLS) y un cuadro fijo de cada uno. Si el álbum tiene, el video se reproduce sin sonido y en bucle a toda pantalla, y el cuadro fijo (con el mismo encuadre) es el que va detrás de la contraseña. No es una API oficial: si Apple cambia su página, se muestra la portada fija.

## Rendimiento

Medido en un MacBook con notch, con música sonando:

| Situación | CPU | Memoria |
|---|---|---|
| Notch cerrado | ~0 % (antes ~20 %) | 27 MB en la prueba aislada (antes 39) |
| Cinco widgets transparentes, en reposo y con música | ~0,4 % | ~45 MB en el Mac real |
| Tienda abierta | — | 60–90 MB; al cerrarla se suelta casi la mitad de lo que ocupó |
| Notch abierto, barra de progreso | 0,3 % (antes 4,8 %) | — |
| Pantalla de bloqueo con portada animada | ~13 % en la prueba aislada (antes ~23 %); ~20 % en el Mac real, casi todo es reproducir el video | 150–165 MB, estable |

Lo que se hizo, sin cambiar nada de lo que se ve:

- **Animaciones que dibuja macOS.** Las ondas del notch cerrado y la barra de progreso son capas de Core Animation: el sistema las mueve por su cuenta y la app no hace nada en cada fotograma. Con SwiftUI se redibujaba todo el notch 60–120 veces por segundo. Los tiempos de la barra se actualizan una vez por segundo, justo cuando cambia el segundo de la canción.
- **Video a la medida.** Los cuadros que se sacan del video animado se piden ya a 720 px (lo que mide como mucho la portada pequeña), no a 2000–3000 px. La franja desenfocada se dibuja directamente en tres superficies de la GPU que se turnan, en vez de copiar cada cuadro a la memoria y de vuelta (la diferencia con el método anterior es de 0,5/255 de media, invisible).
- **Memoria del bloqueo.** La portada grande y el cuadro de la animación (imágenes de 2000–3000 px, 6–13 MB cada una ya abiertas) se guardaban para todos los álbumes que sonaban con el Mac bloqueado, sin límite. Ahora solo se guardan los 2 últimos y se sueltan al desbloquear; las descargas quedan en una caché en disco (`~/Library/Caches/local.notchwidgets`), así que al volver a bloquear se abren en milisegundos.
- **Portadas del notch.** Las 4 últimas quedan abiertas (volver atrás es instantáneo); las 40 anteriores se guardan comprimidas (~100 KB en vez de ~2 MB) y se abren en ~10–20 ms si vuelven a sonar.
- **Nada se carga antes de usarse.** El reproductor de video se crea al bloquear, el calendario solo si hay un widget de agenda, y los nombres de todas las letras instaladas al acercar el puntero a su menú. El estado de Música se lee con Apple Events, sin cargar AppleScript, y el desenfoque de 48 px de la portada se hace en la CPU, sin arrancar la gráfica.
- **Memoria devuelta.** Al cerrar la tienda o desbloquear, la app le devuelve a macOS la memoria que quedó libre.
- **Pantalla apagada.** Con el Mac bloqueado y la pantalla apagada se paran el video, los temporizadores y la consulta del desbloqueo. Con la pantalla encendida, Música se consulta cada 4 s solo si se ve la letra; si no, cada 12 s.
- **Programa más pequeño.** El ejecutable pasó de 4,6 a 1,7 MB al quitarle los nombres internos.
- **Menos consultas al catálogo.** El enlace de la canción para abrirla en Música se busca al abrir el notch, no con cada canción que pasa: el catálogo limita las consultas por minuto y así quedan para las portadas.

## Letra

La letra viene de [LRCLIB](https://lrclib.net), un servicio gratuito y abierto de letras sincronizadas: la app le envía el título, el artista, el álbum y la duración de la canción. Si LRCLIB no la tiene, usa la letra guardada dentro de la canción en Música (sin sincronizar). Apple Music no comparte con otras apps las letras de su catálogo.

## Estructura

```
NotchWidgets/
├── build.sh            # compila, empaqueta y firma la .app
├── NotchWidgets.xcodeproj
├── Config/             # Info.plist de la app y de los widgets
├── Shared/             # lo que comparten la app y los widgets
├── Widgets/            # los seis widgets de escritorio (WidgetKit)
├── icono.png
├── Sources/
│   ├── AppIcon.icon    # ícono de la app, por capas (se abre con Icon Composer)
│   ├── App.swift       # arranque, ventana del notch, detección del ratón, menú
│   ├── Glass.swift     # Liquid Glass: paneles, piezas, borde de luz y fondo del notch
│   ├── DesktopWidgets.swift # enlace con los widgets de escritorio
│   ├── DeskModel.swift # widgets transparentes: catálogo, estilos, conjuntos y lo que se guarda
│   ├── DeskViews.swift # sus diseños
│   ├── DeskWidgets.swift # sus ventanas: lugar, arrastrar y menú
│   ├── DeskStoreView.swift # la tienda y el editor
│   ├── DeskData.swift  # sus datos: sistema, apps, clima, bolsa, agenda, discos
│   ├── Models.swift    # estado del notch y lectura de la batería
│   ├── LockScreen.swift # puente con SkyLight para dibujar sobre la pantalla de bloqueo
│   ├── LockPlayer.swift # reproductor de la pantalla de bloqueo: tarjeta, pantalla completa y letra
│   ├── Lyrics.swift    # descarga y sincronización de letras (LRCLIB)
│   ├── AlbumArt.swift  # portada en alta resolución y portada animada (iTunes / Apple Music)
│   ├── Backdrop.swift  # fondo a pantalla completa con Core Animation (tres ventanas, el hueco y la franja desenfocada)
│   ├── Wallpaper.swift # pone y restaura el fondo de pantalla
│   ├── Music.swift     # integración con Apple Music
│   ├── MusicEvents.swift # órdenes directas a Música con Apple Events
│   ├── MusicExtras.swift # favorita, aleatorio, repetir, volumen, playlists y AirPlay
│   ├── AutomationRelay.swift # se recupera si macOS niega Música por error
│   └── Views.swift     # forma del notch y widgets (SwiftUI)
├── vista-previa.png
├── vista-widgets.png
├── vista-tienda.png
├── vista-editor.png
├── vista-escritorio.png
├── vista-menu.png
├── vista-enero.png
├── vista-bloqueo.png
├── vista-bloqueo-completa.png
└── vista-letra.png
```

## Modo de prueba

```bash
build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot salida.png
NOTCH_MONTH=1 build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot enero.png
NOTCH_LOCK=compact build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot bloqueo.png
NOTCH_LOCK=full    build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot completa.png
NOTCH_LOCK=lyrics  build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot letra.png
NOTCH_ART=portada.jpg build/NotchWidgets.app/Contents/MacOS/NotchWidgets --preview full 4   # notch | full | menu | playlists | lyrics | compact | desk | tienda | editor | hoja | clics | tienda-prueba | memoria
build/NotchWidgets.app/Contents/MacOS/NotchWidgets --art-test "Feid" "FERXXOCALIPSIS" "Luna"
build/NotchWidgets.app/Contents/MacOS/NotchWidgets --backdrop-test portada.jpg fondo.png   # TINT=1 / DIM=1
build/NotchWidgets.app/Contents/MacOS/NotchWidgets --motion-test "https://…/video.m3u8" cuadro.png
```

`--preview` enseña una vista en pantalla unos segundos, con el cristal real sobre un fondo de prueba (`--snapshot` no puede dibujar el cristal). `--simular-rechazo` finge que macOS negó el permiso de Música, para ver cómo la app se releva sola. `clics` pulsa una vez la portada, grande y pequeña, y dice si cambió; `tienda-prueba` agrega, edita, duplica y quita widgets y comprueba el resultado; `memoria` mide cuánto ocupa la app sola y con la tienda abierta, minimizada y cerrada; `hoja` dibuja todos los diseños juntos (`NOTCH_THEME` elige el estilo). `--music-probe` (con `open -n`) lee de Música lo que usa la app y lo escribe en el registro, sin cambiar nada.

`--snapshot` dibuja el notch abierto en un PNG (con una canción de prueba) y sale, sin abrir la app. `NOTCH_MONTH` mueve el calendario esa cantidad de meses y `NOTCH_LOCK` dibuja el reproductor de la pantalla de bloqueo (`compact`, `full` o `lyrics`) con una canción y una letra de prueba (`NOTCH_ART=imagen.jpg` usa esa portada). `--art-test` busca la portada grande y la animada de un álbum e imprime lo que encontró. `--backdrop-test` dibuja las tres ventanas del fondo sobre el fondo de pantalla (con `TINT=1` en rojo, para ver el hueco; con `DIM=1`, oscurecido como con la letra). `--motion-test` reproduce una portada animada, guarda un cuadro y cuenta las franjas desenfocadas que produce. `--notch-anim-test carpeta` abre y cierra el notch solo y guarda capturas de la animación cada ~45 ms (necesita permiso de Grabación de pantalla).
