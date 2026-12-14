<p align="center">
  <img src="ios/OmpMovil/Assets.xcassets/AppIcon.appiconset/icon.png" width="96" alt="Icono de omp móvil">
</p>

<h1 align="center">omp móvil</h1>

<p align="center">
  Maneja <strong>omp</strong>, tu agente de código, desde el iPhone: chatea con tus sesiones, aprueba acciones y lee lo que escribe, estés donde estés.
</p>

<p align="center">
  <img alt="iOS 26+" src="https://img.shields.io/badge/iOS-26%2B-black?logo=apple">
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-F05138?logo=swift&logoColor=white">
  <img alt="Pasarela en Python" src="https://img.shields.io/badge/pasarela-Python%203-3776AB?logo=python&logoColor=white">
  <a href="https://github.com/JorgeLopezValle/omp-movil/actions/workflows/ios.yml"><img alt="CI iOS" src="https://github.com/JorgeLopezValle/omp-movil/actions/workflows/ios.yml/badge.svg"></a>
</p>

<table>
  <tr>
    <td align="center"><img src="docs/capturas/01-lista-oscura.webp" width="190"><br><sub>Chats recientes (oscuro)</sub></td>
    <td align="center"><img src="docs/capturas/02-lista-clara.webp" width="190"><br><sub>Lo mismo en claro</sub></td>
    <td align="center"><img src="docs/capturas/03-chat-herramientas.webp" width="190"><br><sub>Chat con herramientas y cola</sub></td>
    <td align="center"><img src="docs/capturas/04-preguntas.webp" width="190"><br><sub>Preguntas del agente</sub></td>
    <td align="center"><img src="docs/capturas/05-code-dispositivos.webp" width="190"><br><sub>Code: máquinas y sesiones vivas</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/capturas/06-code-aprobacion.webp" width="190"><br><sub>Aprobar una acción</sub></td>
    <td align="center"><img src="docs/capturas/07-artefactos.webp" width="190"><br><sub>Artefactos escritos por omp</sub></td>
    <td align="center"><img src="docs/capturas/08-artefacto-codigo.webp" width="190"><br><sub>Código con números de línea</sub></td>
    <td align="center"><img src="docs/capturas/09-proyectos.webp" width="190"><br><sub>Proyectos por carpeta</sub></td>
    <td align="center"><img src="docs/capturas/10-ajustes.webp" width="190"><br><sub>Ajustes del servidor</sub></td>
  </tr>
</table>

<p align="center"><sub>Capturas reales de la app, generadas por la CI en un iPhone 17 Pro Max simulado con datos ficticios.</sub></p>

## Qué es

omp es un agente de código que corre en una máquina tuya (un servidor, un PC). **omp móvil** es su control remoto para el iPhone: una app SwiftUI con diseño Liquid Glass para iOS 26, inspirado en la app de Claude, más una **pasarela** en Python que se ejecuta junto a omp y habla con la app por HTTP.

Con ella puedes seguir una tarea larga desde el sofá, contestar cuando el agente te pregunta algo y retomar una conversación desde el móvil sin abrir el portátil.

## Funciones

La app tiene cuatro pestañas:

- **Chat**: pantalla de inicio con un compositor y un cajón lateral con tus conversaciones de omp (recientes, con búsqueda y la etiqueta de omp delante del título).
- **Proyectos**: las conversaciones agrupadas por carpeta de trabajo. Puedes crear un proyecto nuevo o abrir un chat en cualquier carpeta del servidor.
- **Code**: las máquinas que ves (por ejemplo, el servidor y otro PC) con su estado en línea y las sesiones de omp que están vivas en ellas. Desde aquí puedes:
  - entrar en una sesión viva y escribirle;
  - crear una sesión nueva eligiendo máquina, carpeta, modelo y esfuerzo de razonamiento;
  - fijar o cerrar sesiones.
- **Artefactos**: los ficheros que omp ha escrito con su herramienta `write`, con vista previa. Se abren como código con números de línea (con desplazamiento en ambos ejes) o como Markdown, y se pueden copiar o compartir.

Dentro de un chat:

- Respuesta en streaming con Markdown, código copiable y razonamiento plegado.
- Las herramientas que usa el agente se agrupan en una línea («Ejecutó un comando, leyó 2 archivos»). Las que están en marcha o han fallado se quedan a la vista, y al tocar una se abre su comando y su salida, que sigue en vivo.
- Diálogos de omp: preguntas con una o varias respuestas, con recomendación y texto libre; confirmaciones; selección de opciones; y editor de texto. No deja enviar formularios incompletos.
- Cola de mensajes mientras el agente trabaja y botón para detenerlo.
- Menú del chat: cambiar de modelo y nivel de razonamiento, compactar el contexto y cerrar el proceso de omp.
- Adjuntos: fotos de la biblioteca o de la cámara, y dictado por voz en castellano.
- Apariencia Sistema, Oscuro o Claro.
- Pantalla de «Estás sin conexión» con reintento cuando no llega al servidor.

Y desde fuera de la app:

- **Avisos al iPhone**: si configuras Home Assistant, la pasarela te avisa cuando una conversación necesita tu aprobación o tu decisión, o cuando termina. No avisa si ya tienes ese chat abierto, y tocar el aviso abre la conversación (`ompmovil://session/<id>` o `ompmovil://live/<máquina>/<id>`).
- **Continuar en un terminal**: si la máquina tiene Herdr (`hc`), una conversación se puede reabrir en un terminal en vez de por RPC.

## Cómo funciona

```mermaid
flowchart LR
    iPhone["iPhone<br/>app omp móvil"]
    GW["Pasarela<br/>gateway/omp_movil.py"]
    OMP["omp<br/>--mode rpc-ui"]
    M2["Otras máquinas<br/>(por ssh)"]
    RELAY["Relé Collab<br/>my.omp.sh"]
    HA["Home Assistant<br/>(avisos, opcional)"]

    iPhone -- "HTTP + SSE<br/>token Bearer" --> GW
    GW -- "RPC por stdin/stdout" --> OMP
    GW -- "omp collab list" --> M2
    iPhone -- "WebSocket cifrado<br/>(AES-GCM)" --> RELAY
    RELAY --- M2
    GW -. "notify" .-> HA
    HA -. "push" .-> iPhone
```

Hay dos caminos:

1. **Chats guardados** (pestañas Chat, Proyectos y Artefactos). La pasarela lanza un `omp --mode rpc-ui` por conversación, reenvía sus eventos a la app como SSE y traduce los comandos y respuestas a RPC. También lee las sesiones guardadas en `~/.omp/agent/sessions` para listarlas y mostrar su historial.
2. **Sesiones vivas** (pestaña Code). La pasarela pregunta a cada máquina qué sesiones de omp están abiertas (`omp collab list`; las remotas, por `ssh`) y pide un enlace de sala Collab. La app se conecta con ese enlace a la sala por WebSocket. Los mensajes viajan cifrados con AES-GCM y la clave va en el propio enlace de la sala. Si la conexión se cae, la app reconecta sola.

La app guarda solo la URL de la pasarela y el token. Todas las llamadas de la API llevan `Authorization: Bearer <token>`, salvo la descarga de la IPA.

## Instalar la app

La app no está en la App Store: la IPA se distribuye **sin firmar**.

1. Descarga `OmpMovil.ipa` de la [última release](https://github.com/JorgeLopezValle/omp-movil/releases/latest).
2. Fírmala e instálala en tu iPhone con ESign o [Feather](https://github.com/khcrysalis/Feather).
3. Abre la app, entra en **Ajustes** (el engranaje del cajón lateral), escribe la URL de tu pasarela y el token, y pulsa «Guardar y conectar».

Requiere **iOS 26 o posterior** y solo es para iPhone. La pasarela también puede servir la IPA en `GET /app.ipa` (sin token) si dejas el fichero en la ruta de `OMP_MOVIL_IPA`.

## Arrancar la pasarela

Necesita Python 3 (solo usa la biblioteca estándar) y omp instalado en la máquina donde corre.

```bash
export OMP_MOVIL_TOKEN="un-token-largo-y-secreto"   # obligatorio
python3 gateway/omp_movil.py
```

Escucha en `0.0.0.0:8787`. En la app pon `http://<IP-o-nombre-de-tu-servidor>:8787`. Sin HTTPS delante, úsala dentro de tu red local o por VPN; no la expongas a internet tal cual.

Variables de entorno:

| Variable | Para qué | Por defecto |
|---|---|---|
| `OMP_MOVIL_TOKEN` | Token que debe enviar la app | (obligatoria) |
| `OMP_MOVIL_PORT` | Puerto de escucha | `8787` |
| `OMP_BIN` | Ruta del ejecutable de omp | `~/.local/bin/omp` |
| `OMP_SESSIONS` | Carpeta de sesiones guardadas | `~/.omp/agent/sessions` |
| `OMP_MOVIL_MACHINES` | Máquinas de la pestaña Code, como `nombre=local` o `nombre=alias-ssh`, separadas por comas | `servidor=local` |
| `OMP_MOVIL_IPA` | IPA que sirve `/app.ipa` | `~/omp-movil/dist/OmpMovil.ipa` |
| `OMP_MOVIL_IDLE` | Segundos sin uso antes de cerrar el omp de una conversación | `900` |
| `HA_URL`, `HA_TOKEN`, `HA_NOTIFY` | Avisos por Home Assistant (URL, token y servicio `notify`) | sin avisos |
| `HC_BIN` | Cliente de Herdr | `~/.local/bin/hc` |

Para otras máquinas, la pasarela debe poder entrar por `ssh` sin contraseña (`BatchMode`) con el alias que pongas en `OMP_MOVIL_MACHINES`, y esa máquina debe tener `omp` en el `PATH`.

## Compilar desde el código

No hace falta un Mac: el workflow [`ios.yml`](.github/workflows/ios.yml) compila en un runner `macos-26` de GitHub Actions.

1. Genera el proyecto con [XcodeGen](https://github.com/yonaskolb/XcodeGen) a partir de `ios/project.yml`.
2. Pasa los tests de interfaz (XCTest) en un iPhone simulado, contra un servidor de datos ficticios (`ios/Smoke/fixture_server.py`); nunca usa sesiones ni credenciales reales. Las capturas de esos tests salen como artefacto `Pantallas-iOS`, y son las de este README.
3. Compila en Release sin firmar y empaqueta `OmpMovil.ipa` como artefacto `OmpMovil`.

Se lanza con cada cambio en `ios/` o a mano (`workflow_dispatch`). Con un Mac, también puedes abrir el proyecto generado en Xcode 26.

## Estructura

```text
gateway/omp_movil.py       pasarela HTTP + SSE (un solo fichero)
ios/
├── project.yml            definición del proyecto (XcodeGen)
├── OmpMovil/              código SwiftUI de la app
│   ├── API.swift          cliente de la pasarela
│   ├── ChatModel.swift    estado de una conversación
│   ├── Collab.swift       cliente de salas Collab (WebSocket + AES-GCM)
│   ├── Chats.swift        inicio, cajón de chats y proyectos
│   ├── Code.swift         pestaña Code
│   ├── ArtifactsView.swift pestaña Artefactos
│   └── Sheets.swift       diálogos de omp (preguntas, confirmaciones…)
├── UITests/               pruebas de interfaz que sacan las capturas
└── Smoke/                 servidor de datos ficticios para esas pruebas
docs/capturas/             capturas de este README
```

## Cambios

El historial de versiones está en [CHANGELOG.md](CHANGELOG.md) y en las [releases](https://github.com/JorgeLopezValle/omp-movil/releases).
