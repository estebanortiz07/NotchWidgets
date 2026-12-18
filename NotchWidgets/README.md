# NotchWidgets

App nativa para macOS que convierte el notch del MacBook en un panel de widgets, al estilo del Dynamic Island del iPhone. Pasa el ratón por encima del notch y se despliega hacia abajo; al alejarlo, se vuelve a cerrar.

![Vista previa](vista-previa.png)

## Widgets

| Widget | Qué hace |
|---|---|
| **Fecha y batería** | La fecha a la izquierda del notch y el porcentaje de batería a la derecha (verde si está cargando, rojo si baja del 20 %). |
| **Apple Music** | Portada, canción, artista, álbum, barra de progreso y botones de anterior / reproducir-pausa / siguiente. Con el notch cerrado, mientras suena algo, muestra la portada a la izquierda y unas ondas animadas a la derecha. |
| **Calendario** | El mes actual con el día de hoy en rojo. Las flechas ‹ › cambian de mes y el botón **Hoy** (o tocar el nombre del mes) vuelve al actual. Al cerrar el notch vuelve solo al mes actual. |
| **Nota rápida** | Un bloc de texto que se guarda solo. |
| **Música en la pantalla de bloqueo** | Cuando el Mac está bloqueado y suena algo en Música, aparece un reproductor grande con la portada, el progreso y los botones de anterior / reproducir-pausa / siguiente. Desaparece al desbloquear o si se detiene la música. |

![Calendario en enero](vista-enero.png)

![Reproductor en la pantalla de bloqueo](vista-bloqueo.png)

Otros detalles:

- No aparece en el Dock. Tiene un ícono en la barra de menús con **Abrir al iniciar sesión**, **Música en la pantalla de bloqueo** (para activarla o desactivarla) y **Salir**.
- En un Mac sin notch se muestra como una cápsula negra arriba al centro.
- Funciona en todos los escritorios y sobre apps en pantalla completa.

## Requisitos

- macOS 14 (Sonoma) o posterior.
- Para compilar: las Command Line Tools de Xcode (`xcode-select --install`). No hace falta Xcode completo.

## Compilar

```bash
./build.sh
```

Crea `build/NotchWidgets.app`, firmada localmente (ad-hoc).

## Instalar y abrir al iniciar sesión

```bash
ditto build/NotchWidgets.app /Applications/NotchWidgets.app
/Applications/NotchWidgets.app/Contents/MacOS/NotchWidgets --enable-login
open /Applications/NotchWidgets.app
```

El segundo comando registra la app para que se abra sola al iniciar sesión. También se puede activar o desactivar desde el ícono de la barra de menús, o en Configuración del Sistema › General › Ítems de inicio.

## Permiso de Música

La información de la canción llega por una notificación pública de la app Música. La portada, la posición y los controles usan AppleScript, así que la primera vez macOS pregunta si NotchWidgets puede controlar Música: responde **Aceptar**. Si lo rechazaste, actívalo en Configuración del Sistema › Privacidad y seguridad › Automatización.

NotchWidgets nunca abre Música por su cuenta: si está cerrada, la tarjeta muestra un botón **Abrir Música**.

> Como la app está firmada ad-hoc, cada vez que la recompilas macOS puede volver a pedir este permiso.

## Pantalla de bloqueo

macOS no ofrece una forma pública de dibujar sobre la pantalla de bloqueo. NotchWidgets usa el framework privado SkyLight (la misma técnica que [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow)): crea un espacio de nivel 400, el que usa el Centro de notificaciones sobre la pantalla bloqueada, y coloca ahí la ventana del reproductor. Detecta el bloqueo con las notificaciones `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`.

Como es una API privada, una actualización de macOS puede romperla; en ese caso el reproductor simplemente no aparece y el resto de la app sigue funcionando.

## Estructura

```
NotchWidgets/
├── build.sh            # compila y empaqueta la .app
├── Sources/
│   ├── App.swift       # arranque, ventana del notch, detección del ratón, menú
│   ├── Models.swift    # estado del notch y lectura de la batería
│   ├── LockScreen.swift # reproductor en la pantalla de bloqueo (SkyLight)
│   ├── Music.swift     # integración con Apple Music
│   └── Views.swift     # forma del notch y widgets (SwiftUI)
├── vista-previa.png
├── vista-enero.png
└── vista-bloqueo.png
```

## Modo de prueba

```bash
build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot salida.png
NOTCH_MONTH=1 build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot enero.png
NOTCH_LOCK=1 build/NotchWidgets.app/Contents/MacOS/NotchWidgets --snapshot bloqueo.png
```

Dibuja el notch abierto en un PNG (con una canción de prueba) y sale, sin abrir la app. `NOTCH_MONTH` mueve el calendario esa cantidad de meses y `NOTCH_LOCK` dibuja el reproductor de la pantalla de bloqueo.
