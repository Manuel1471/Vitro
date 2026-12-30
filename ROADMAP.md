# Vitro — Roadmap Técnico y de Arquitectura

> **Visión:** Llevar a **Elixir y la BEAM** fuera del entorno web/servidor para construir aplicaciones nativas de escritorio y móviles usando **Elixir puro** — sin Electron, sin WebViews, sin runtimes de navegador y sin depender de ecosistemas nativos inestables.

---

## Principios No Negociables

Antes de escribir una sola línea de código, toda decisión técnica en Vitro se evalúa contra cinco principios:

1. **Elixir puro como cerebro (90%+ del framework):**
   El desarrollador solo escribe Elixir. El árbol de UI, el estado, la concurrencia (OTP), el diffing, el motor de layout, los estilos, la navegación y los widgets de alto nivel viven en Elixir puro.
2. **Driver nativo mínimo y "tonto":**
   La capa nativa es únicamente un *driver de I/O de pantalla y entrada* oculto dentro de Vitro. Habla directo con las APIs oficiales del SO a través de un **C ABI estable** (`erl_nif.h`), implementando solo **~7 primitivas base**. Cero dependencias de terceros volátiles.
3. **Eficiencia, rapidez y ligereza desde la base:**
   - **Frame budget:** `< 8 ms` en el ciclo completo (evento → estado → diff → layout → patch nativo) para soportar pantallas de 120 Hz (`< 16 ms` a 60 Hz).
   - **Trabajo incremental:** Solo se recalcula el layout y se envían parches de los nodos que realmente cambiaron (*dirty tracking* + memoización de subárboles).
   - **Protocolo compacto:** Mutaciones enviadas en batches binarios con opcodes en lugar de estructuras verbosas o JSON.
   - **Huella ligera:** Binarios y consumo de RAM pequeños; sin motores web ni árboles de vistas innecesarios (listas virtualizadas desde el núcleo).
4. **Tolerancia a fallos real (OTP):**
   El driver nativo nunca contiene lógica de negocio (evitando crashes de la BEAM). Los componentes con estado corren en procesos supervisados: si una vista o tarea falla, su supervisor la reinicia y rehidrata sin cerrar la aplicación.
5. **Testabilidad sin pantalla:**
   Todo el núcleo (layout, reconciliación, eventos, estado, recuperación ante fallos) debe poder probarse en milisegundos con `ExUnit` usando un driver en memoria (`Vitro.Driver.Memory`).

---

## Arquitectura Objetivo

```text
┌───────────────────────────────────────────────────────────────────┐
│  App del Usuario (100% Elixir puro + OTP Supervisors)             │
├───────────────────────────────────────────────────────────────────┤
│  Vitro Framework (Elixir puro)                                    │
│  ├── Vitro.UI         (DSL declarativo, componentes, temas)       │
│  ├── Vitro.Runtime    (Árbol de procesos OTP, foco, eventos)      │
│  ├── Vitro.Reconciler (Diffing incremental, opcodes binarios)     │
│  └── Vitro.Layout     (Motor Flexbox/Stack con dirty flags)       │
├═══════════════════ C ABI estable (vitro_driver.h) ════════════════┤
│  Vitro Native Driver (mínimo, por SO, sin lógica de negocio)      │
│  ├── Event loop del SO en Main Thread + puente a mailboxes BEAM   │
│  ├── 7 primitivas: Window, View, Text, TextInput, Image,          │
│  │                 ScrollView, Canvas                             │
│  └── Medición de texto nativa (fuentes/IME/accesibilidad del SO)  │
└───────────────────────────────────────────────────────────────────┘
```

---

## Fase 0 — Fundamentos, Especificación y Scaffolding
**Objetivo:** Sentar las bases del proyecto, definir el contrato exacto entre Elixir y los drivers nativos, y preparar la infraestructura de benchmarks desde el día 1.

- [x] **Scaffolding del proyecto Mix:** Estructura modular clara (`lib/vitro/*`, `c_src/*`, tareas Mix, `.formatter.exs`, cero dependencias externas en `mix.exs`).
- [x] **Especificación de las 7 primitivas nativas:** Propiedades exactas, categorías, eventos y ciclo de vida de `Window`, `View`, `Text`, `TextInput`, `Image`, `ScrollView` y `Canvas` en `docs/spec/primitives.md` y `Vitro.Primitive`.
- [x] **Especificación del Protocolo Binario (`Vitro.Protocol` & `Vitro.Protocol.Event`):**
  - Opcodes compactos de mutación: `CREATE_NODE`, `UPDATE_PROPS`, `SET_FRAME`, `INSERT_CHILD`, `REMOVE_NODE`, `DESTROY_NODE`, `COMMIT_BATCH`.
  - Formato de eventos desde el SO hacia Elixir: puntero, teclado, foco, cambio de texto, scroll, resize, cierre de ventana.
- [x] **Diseño del Contrato de Texto (`TextMetrics`):** Batching + caché lock-free en ETS/`:atomics` (`Vitro.TextMetrics.Cache`) por `{texto, fuente, tamaño, peso, ancho_máximo, line_height}` + `MonospaceMeasurer`.
- [x] **Infraestructura de Benchmarks (`bench/phase0_bench.exs`, `bench/phase1_bench.exs`):** Escenarios sintéticos de referencia (100, 1,000 y 10,000 nodos) para medir tiempo de diff, layout, protocolo y memoria.
- [x] **`Vitro.Driver.Memory`:** Driver en memoria en Elixir puro que aplica el protocolo de mutaciones de forma atómica y permite tests deterministas sin SO gráfico.

**Criterio de salida (DoD):** Protocolo especificado, proyecto compilando con tests locales + benchmarks base y `Vitro.Driver.Memory` validando batches de mutaciones.

---

## Fase 1 — El Núcleo en Elixir Puro (La Base)
**Objetivo:** Construir un motor de UI completo, ultra rápido, ligero y 100% probado en Elixir puro **antes** de escribir código nativo de SO.

### 1.1 Representación de Nodos (`Vitro.Node`)
- [x] Structs ligeros e inmutables con IDs numéricos estables asignados por el reconciliador y soporte de `key` para listas dinámicas.
- [x] Separación limpia entre propiedades de **layout**, propiedades **visuales** y **handlers de eventos** (evita recalcular layout cuando solo cambia un color o handler).

### 1.2 Reconciliador Incremental (`Vitro.Reconciler`)
- [x] Algoritmo de diffing `O(n)` basado en claves y tipos con cálculo mínimo de movimientos `O(n log n)` (LIS).
- [x] **Skip rápido de subárboles:** Memoización `O(1)` vía `:memo` para omitir re-diff completo de subárboles intactos.
- [x] Emisión de un único **batch binario** de opcodes mínimos por frame.

### 1.3 Motor de Layout en Elixir Puro (`Vitro.Layout`, `Vitro.Layout.Style`, `Vitro.Layout.Box`)
- [x] Implementación ligera del modelo de cajas y Flexbox esencial (`row`, `column`, `padding`, `margin`, `gap`, `flex_grow`, `flex_shrink`, `align`, `justify`, `min/max`, porcentajes, `position: :absolute`).
- [x] **Dirty tracking:** `build_dirty_ancestors/2` + skip `O(1)` y `shift_subtree/5` para reutilizar frames `(x, y, w, h)` de ramas intactas.
- [x] Integración con `Vitro.TextMetrics.Cache`.
- [x] Validación en `test/vitro/layout_test.exs` contra casos estándar de Flexbox.

### 1.4 Runtime OTP y Modelo de Componentes (`Vitro.Runtime`, `Vitro.App`, `Vitro.Component`, `Vitro.Runtime.ComponentServer`)
- [x] Ciclo de vida de aplicaciones supervisadas (`Vitro.App`, `Vitro.Runtime`).
- [x] **Componentes stateful supervisados:** Cada componente vive en `Vitro.Runtime.ComponentServer` bajo `DynamicSupervisor`; si crashea, se reinicia y `Vitro.Runtime` rehidrata solo su subárbol.
- [x] **Batching de actualizaciones (Frame Scheduler):** Coalescing configurable (`:frame_interval_ms`) en un solo ciclo `render → diff → layout → commit`.
- [x] Sistema de despacho de eventos con burbujeo por cadena de padres y seguimiento de foco.

**Criterio de salida (DoD):**
- Diff + Layout de un árbol de **1,000 nodos** con actualización parcial verificado en **`0.471 ms` (visual) / `0.571 ms` (layout) / `0.163 ms` (memoizado)** (`< 2 ms` cumplido).
- Simulación completa de apps interactivas y recuperación ante crash de componentes corriendo en `ExUnit` sobre `Vitro.Driver.Memory`.

---

## Fase 2 — Puente Nativo (C ABI) y Primer Driver Real (macOS)
**Objetivo:** Conectar el núcleo Elixir con una ventana nativa real, resolviendo los problemas más difíciles del sistema operativo (Main Thread, fuentes, eventos, NIF seguro) con la mínima cantidad de código nativo posible.

- [x] **C ABI estable (`c_src/vitro_driver.h`, `c_src/vitro_protocol.h`, `c_src/vitro_protocol.c`):** Interfaz C pura y congelada (`VITRO_ABI_VERSION 1`) entre la BEAM y cualquier driver de plataforma.
- [x] **NIF minimalista (`c_src/vitro_nif.c`, `Vitro.Driver.MacOS.NIF`):**
  - Validación de batches binarios sin copias (`enif_inspect_binary`).
  - Medición de texto batch vía CoreText thread-safe (`vitro_measure_text_batch`).
  - Cero lógica de negocio en C y manejo defensivo de errores.
- [x] **Solución limpia al *Main Thread*:**
  - Host nativo delgado `priv/vitro_macos_host` (`c_src/macos/vitro_macos_host.m`) corriendo `[NSApp run]` en el hilo principal y comunicándose con `Vitro.Driver.MacOS` vía Erlang `Port` (`{:packet, 4}`).
- [x] **Driver macOS (`c_src/macos/appkit_driver.{h,m}`, `c_src/macos/coretext_measurer.{h,m}`):**
  - 7 primitivas completas sobre AppKit + CoreText + CoreGraphics, soporte HiDPI/Retina y medición real de texto vía CoreText.
- [x] **Hot Code Reloading en desarrollo (`Vitro.HotReload`, `mix vitro.run --hot-reload`):** Recompilación en vivo de módulos Elixir preservando el estado de la app y componentes.

**Criterio de salida (DoD):** Aplicaciones reales en Elixir puro compilando y corriendo nativamente en macOS (`priv/vitro_macos_nif.so`, `priv/vitro_macos_host`) con input nativo, resize y hot reload funcional.

---

## Fase 3 — Ergonomía, Estilos y Kit de Componentes en Elixir Puro
**Objetivo:** Hacer que construir aplicaciones reales en Vitro sea un placer, manteniendo todo el peso de los widgets del lado de Elixir.

- [x] **DSL idiomático y limpio (`Vitro.UI`):** Composición natural en Elixir puro (`window`, `column`, `row`, `stack`, `box`, `text`, `text_input`, `image`, `scroll_view`, `canvas`, `component`, `spacer`).
- [x] **Sistema de estilos y temas (`Vitro.Theme`):** Tokens de diseño (colores `{:rgba, r, g, b, a}`, tipografía, espaciado, radios) con modos `:light` y `:dark`.
- [x] **Componentes base en Elixir puro (`Vitro.Widgets`):** `button`, `checkbox`, `switch`, `radio`, `slider`, `progress`, `badge`, `card`, `divider`, `tabs`, `modal`, `tooltip`, `select`.
- [x] **Listas virtualizadas (`Vitro.VirtualList`):** Cálculo de rango visible en `O(1)` y montaje exclusivo de filas visibles + overscan para datasets de 100,000+ elementos.
- [x] **Animaciones y transiciones (`Vitro.Animation`):** Easing estándar y `cubic_bezier`, interpolación de números/RGBA, `Tween` y física `Spring` semi-implícita de Euler sub-stepped para 60/120 Hz.
- [x] **Integración de escritorio esencial (`Vitro.Desktop`, `Vitro.Router`):**
  - Especificaciones declarativas de menús (`menu_bar`, `menu`, `context_menu`, `menu_item`), diálogos de archivos y alertas.
  - Portapapeles (`Vitro.Desktop.Clipboard.Memory` y `MacOS`), atajos de teclado con bitmasks del protocolo y `Vitro.Router` declarativo.

**Criterio de salida (DoD):** Tres aplicaciones showcase completas implementadas en `examples/` (`counter_app.exs`, `notes_app.exs`, `beam_monitor_app.exs`).

---

## Fase 4 — Expansión Desktop Multiplataforma (Linux y Windows)
**Objetivo:** Validar que la abstracción del C ABI y las 7 primitivas permiten soportar múltiples sistemas operativos sin duplicar lógica del framework.

### 4.1 Driver Linux (C + GTK4)
- [x] Implementación de `vitro_driver.h` / `vitro_protocol.h` sobre **GTK4** y **Pango** (`c_src/linux/gtk4_driver.{h,c}`, `c_src/linux/pango_measurer.c`, `c_src/linux/vitro_linux_host.c`, `c_src/linux/Makefile`) + `Vitro.Driver.Linux`.
- [x] Modelo de Main Thread con `GMainLoop` / `g_idle_add_full` listo para compilación nativa en Linux CI con `gtk4` y `pangocairo`.

### 4.2 Driver Windows (C + Win32 / DirectWrite)
- [x] Implementación de `vitro_driver.h` / `vitro_protocol.h` sobre **Win32** y **DirectWrite** (`c_src/windows/win32_driver.{h,c}`, `c_src/windows/dwrite_measurer.c`, `c_src/windows/vitro_windows_host.c`, `c_src/windows/Makefile`) + `Vitro.Driver.Windows`.
- [x] Soporte *Per-Monitor DPI Aware v2* (`vitro_win32_enable_dpi_awareness`), Unicode y compilación MinGW/Win32 lista para CI en Windows.

### 4.3 Suite de Paridad Multiplataforma
- [x] Detección automática de plataforma (`Vitro.Driver.Platform`) y batería compartida `test/vitro/multiplatform_parity_test.exs` validando contratos headless y conformidad con C ABI v1.
- [ ] Ejecución de benchmarks y pruebas gráficas de ventana real en runners CI nativos de Linux (GTK4) y Windows (Win32) *(drivers implementados y listos para compilación/CI en el SO objetivo)*.

---

## Fase 5 — Empaquetado y Distribución Desktop (`mix vitro.build`)
**Objetivo:** Que un usuario final pueda descargar e instalar una app hecha con Vitro sin saber siquiera que Elixir existe.

- [x] **Motor de empaquetado (`Vitro.Packager`, `Mix.Tasks.Vitro.Build`):** Generación determinista de bundles autocontenidos con copia de artefactos nativos de `priv/` y modo `dry_run: true`.
- [x] **Optimización de tamaño (`default_strip_otp_apps/0`):** Preset de stripping de aplicaciones OTP innecesarias (`:wx`, `:observer`, `:debugger`, `:et`, `:megaco`, `:mnesia`, `:snmp`, `:ssh`, `:tftp`, `:ftp`, `:eldap`).
- [x] **Formatos nativos por plataforma:**
  - macOS: `.app` bundle con `Info.plist` (`NSHighResolutionCapable`) y launcher `0o755`.
  - Linux: `.AppDir` con `AppRun`, `.desktop` y estructura `usr/bin` + `usr/lib`.
  - Windows: bundle portable `-windows/` con `.bat` y `manifest.xml` (`PerMonitorV2`).
- [x] **Configuración declarativa en `mix.exs`:** Lectura de `:vitro` (`name`, `app_module`, `bundle_id`, `target`, `output_dir`, `icon`, `version`) con override por flags CLI.

---

## Fase 6 — Móvil: iOS y Android
**Objetivo:** Llevar exactamente el mismo modelo de Elixir puro y las 7 primitivas a dispositivos móviles, respetando las restricciones reales de cada plataforma.

### 6.1 Toolchain BEAM para Móvil
- [x] Scripts de compilación y chequeo de toolchain (`mix vitro.mobile --ios|--android --check|--build`):
  - **iOS (`c_src/ios/build_ios.sh`):** Compila `priv/ios/libvitro_ios.a` (`arm64`) enlazable estáticamente (cumpliendo W^X sin JIT de Apple; verificado contra `iphoneos` SDK).
  - **Android (`c_src/android/build_android.sh`):** Compila `libvitro_android.so` vía Android NDK para `arm64-v8a` y `x86_64`.

### 6.2 Drivers Móviles
- [x] **Driver iOS (`c_src/ios/uikit_driver.{h,m}`, `Vitro.Driver.IOS`):** Arquitectura UIKit/CoreText alineada con C ABI v1 + modo headless/simulator en BEAM.
- [x] **Driver Android (`c_src/android/android_driver.{h,c}`, `Vitro.Driver.Android`):** `JNI_OnLoad` + puente `ALooper` para despacho en el Main Thread de Android + modo headless/simulator en BEAM.

### 6.3 Primitivas y Ciclo de Vida Móvil
- [x] **`Vitro.Mobile.Lifecycle`:** Estados (`:active`, `:inactive`, `:background`, `:suspended`, `:memory_warning`), orientación, *safe areas*, altura de teclado virtual y `usable_viewport/2`.
- [x] **`Vitro.Mobile.Gesture`:** Reconocedor determinista multi-touch para `:tap`, `:double_tap`, `:long_press`, `:pan`, `:swipe` (4 direcciones) y `:pinch` de 2 dedos.
- [ ] Ejecución end-to-end en dispositivos físicos iOS/Android con runtime ERTS embebido *(drivers C/Obj-C/JNI y módulos Elixir completos, listos para integración en proyecto Xcode/Gradle y pruebas en dispositivo)*.

---

## Fase 7 — Superpoderes del Ecosistema BEAM y DevTools
**Objetivo:** Diferenciar a Vitro de cualquier otro framework de UI explotando lo que solo Elixir/OTP puede ofrecer de forma natural.

- [x] **Vitro DevTools (`Vitro.DevTools.Inspector`, `Vitro.DevTools.Profiler`):**
  - Inspección en vivo del árbol combinado con frames de layout (`inspect_tree/2`, `format_tree/2`) e introspección de procesos (`inspect_runtime/1`).
  - Profiler ring-buffer de etapas del pipeline (`avg_ms`, `p50_ms`, `p95_ms`, `max_ms`, presupuestos de `8 ms` y `16 ms`).
- [x] **Almacenamiento local & Offline-first (`Vitro.Store`):** Lecturas concurrentes en ETS, persistencia opcional en DETS y broadcasts reactivos vía `Vitro.PubSub`.
- [x] **Concurrencia de primera clase (`Vitro.Async`, `Vitro.PubSub`):** Tareas supervisadas con tokens monotónicos anti-race-condition y PubSub sobre `Registry` `:duplicate`.
- [x] **Accesibilidad (`Vitro.Accessibility`):** Extracción de árbol semántico (roles, labels, `focusable`, `disabled`), matemática exacta de contraste WCAG 2.1 (`contrast_ratio/2`, `wcag_aa?/3`) y auditoría automática (`:missing_label`, `:low_contrast`).

---

## Fase 8 — Estabilización y Lanzamiento v1.0
**Objetivo:** Consolidar estabilidad a largo plazo para uso en producción.

- [x] Congelamiento del C ABI `v1` (`VITRO_ABI_VERSION 1` en `c_src/vitro_driver.h` y `docs/spec/c_abi_v1.md`) y de las APIs públicas del núcleo Elixir.
- [x] Auditoría de fugas y estrés (`test/vitro/stress_and_v1_test.exs`): 500 ciclos rápidos de mount/mutate/layout/apply/destroy, 25 ciclos repetidos de crash-and-recover de `ComponentServer` sin fuga de procesos y 5,000 queries únicas en `TextMetrics.Cache` con cota estricta `max_entries: 256` y limpieza total de ETS.
- [x] Documentación completa (`README.md`, `ROADMAP.md`, `docs/architecture.md`, `docs/spec/*`, `docs/guides/*`).
- [x] Showcase de aplicaciones reales incluidas en `examples/` (`counter_app.exs`, `notes_app.exs`, `beam_monitor_app.exs`).
