# Rutas por hacer, seguirlas con el móvil y sin conexión: estudio

## Contexto
El usuario quiere poder:
- bajar una ruta (Wikiloc, Komoot o cualquier GPX);
- darle a «Iniciar ruta» y seguirla con el iPhone;
- usarla sin cobertura.

Hasta ahora Sarrio solo guarda salidas ya hechas. Esto añade lo de **antes y durante** la salida. Lo que sigue es la viabilidad, los retos, dónde encaja en la app y las mejoras que propongo, ordenado en fases.

## Viabilidad: alta. Casi todas las piezas ya existen
| Pieza | Qué hay ya | Qué falta |
|---|---|---|
| Leer rutas | `GPXParser`, `FITParser`, `TCXParser`, `TrackFile`, Share Extension, «Añadir rutas» | Distinguir «la he hecho» de «quiero hacerla» |
| Mapa 3D | `Terrain3DView` (Mapbox con relieve) | Vista de navegación: tu posición, la ruta y lo que queda |
| Sin conexión | `MapPrefetcher` ya usa `OfflineManager`, `TileStore` y paquetes de estilo; los picos van dentro de la app (`peaks.tsv`) | Descargar un pasillo alrededor de la ruta |
| Cumbres de la ruta | `PeakDetector`, `PeakPackStore` | Listar las cimas por las que pasa una ruta que aún no se ha hecho |
| Pantalla bloqueada | ActivityKit y la extensión `SarrioLive` (ya se usan para el vídeo) | Una Live Activity de navegación |
| GPS | Nada: hoy la app no usa la ubicación | `CLLocationManager`, permiso y modo en segundo plano |
| Sol y horas | `SarrioKit/Replay` calcula la posición del sol | Hora de llegada a la cima y aviso de atardecer |

## Retos
1. **Wikiloc y Komoot no dejan descargar desde otra app.** Wikiloc prohíbe en sus términos acceder con robots o programas, y Komoot no tiene una API pública para esto. Pegar un enlace y que Sarrio baje la ruta incumpliría sus términos. **Lo viable** es que el usuario exporte el GPX y lo comparta con Sarrio (ya funciona y ya hay guías). Ojo: en las apps del móvil de Wikiloc y Komoot exportar es de pago; desde su web en un ordenador es gratis. Por eso Sarrio tiene su propio diseñador de rutas sobre los senderos de OpenStreetMap. Sí se puede aceptar un enlace directo a un `.gpx`.
2. **Ahora un GPX compartido se guarda como salida hecha.** Un GPX de Wikiloc que aún no has hecho entraría como si lo hubieras subido tú, con cumbres que no son tuyas. Es un fallo de hoy mismo. Hay que preguntar «¿La has hecho o la quieres hacer?» y sugerir la respuesta: sin horas o con fechas de otra persona, es una ruta para hacer.
3. **GPS en segundo plano y revisión de Apple.** Hacen falta el modo `location` en segundo plano, el indicador azul de ubicación y que Apple acepte por qué se usa. Es lo normal en apps de montaña, pero hay que justificarlo bien en la revisión.
4. **Batería.** Navegar varias horas con la pantalla encendida y un mapa 3D gasta mucho. Hace falta un modo ahorro: pantalla apagada, avisos solo por vibración y Live Activity, y menos frecuencia de GPS cuando vas por la ruta.
5. **Precisión.** En valles y bosque el GPS salta. Para no dar falsos «te has salido» hay que esperar unos 40-60 m de desvío durante unos 20-30 s antes de avisar.
6. **Tamaño y coste de los mapas sin conexión.** Un pasillo de 2 km a cada lado de una ruta de 20 km, con satélite y relieve hasta zoom 16, ocupa del orden de cien MB (hay que medirlo). Mapbox limita a 750 paquetes de teselas por dispositivo y su documentación se contradice sobre si las descargas sin conexión cuentan en el uso facturable. Solución: descargar solo con wifi, borrar lo antiguo y vigilar el panel de Mapbox.
7. **Satélite sin senderos.** La vista satélite no pinta los caminos, y para navegar se ve mejor un mapa topográfico. Mapbox Outdoors trae senderos y curvas de nivel; propongo poder alternar entre satélite y Outdoors en la navegación.
8. **No se puede probar del todo sin iPhone.** La lógica (dónde estás sobre la ruta, cuánto falta, desvíos, hora de llegada) va en SarrioKit con tests en Linux. Lo demás se prueba en el simulador reproduciendo un GPX y, al final, en el monte.
9. **Seguridad.** Hay que avisar de que es una ayuda y no sustituye al mapa ni al sentido común, y vigilar la batería («al 20 %: apaga la pantalla»).

## Dónde encaja
- **Cumbres › «Por hacer».** Arriba de Cumbres, un selector «Hechas | Por hacer». Las rutas para hacer salen como tarjetas con su mapa 3D, distancia, desnivel y cumbres. No añade pestaña, porque ya hay cinco.
- **«Añadir rutas».** En el bloque «Una o varias rutas», la pregunta «¿La has hecho o la quieres hacer?».
- **Ficha de la ruta** (nueva):
  - relieve 3D de la ruta, perfil de elevación (reutiliza `ScrubbableProfile`) y cimas por las que pasa;
  - tiempo estimado (método MIDE o Naismith, según el desnivel) y hora de llegada a la cima;
  - botones «Descargar para usar sin conexión» (con el tamaño) e «Iniciar ruta».
- **Navegación** (pantalla completa):
  - mapa en 3D inclinado siguiendo tu rumbo, la ruta en el color de acento y lo hecho atenuado;
  - arriba, las cifras grandes: km y desnivel que quedan, hora de llegada y siguiente cima;
  - vibración al salirte, al acercarte a una cima y al llegar;
  - Live Activity en la pantalla bloqueada con lo que queda.
- **Al terminar:** se guarda como salida (detecta cumbres, emblemas y la celebración de siempre) y, si el usuario quiere, como entreno en Apple Health. El servidor ya no la duplicaría.
- **Ficha de un pico:** «Tus rutas a esta cima», con las que tienes por hacer que pasan por ella.

## Mejoras que propongo (por orden de valor y coste)
1. **Vuelo 3D antes de ir.** Ver la ruta en replay con el motor que ya existe, con la luz del sol a la hora prevista. Es lo que más distinguiría a Sarrio.
2. **Hora de llegada y atardecer.** «Llegarás a la cima a las 13:40; anochece a las 18:12.» Usa el sol de `SarrioKit/Replay`.
3. **Cimas nuevas para ti.** En una ruta, marcar qué picos no has subido nunca y qué retos o emblemas te acercaría.
4. **Tiempo del día de la salida** con WeatherKit, que ya se usa.
5. **Planear con amigos.** Compartir una ruta por hacer («¿Aneto el sábado?»). Encaja con la parte social, pero requiere backend.
6. **Comparar lo planeado con lo hecho** al terminar.
7. **Más adelante:** Apple Watch, rutas circulares o del revés, y un aviso de seguridad compartiendo tu posición con un contacto.

## Complejidad por fases
| Fase | Qué | Tamaño |
|---|---|---|
| A | Rutas «Por hacer»: la pregunta al importar, guardarlas en el servidor (tabla `planned_routes`, misma compresión gzip de las rutas), la lista y la ficha con perfil, cimas y tiempo estimado. Arregla el reto 2. | Medio |
| B | Sin conexión: el pasillo de la ruta en `TileStore` (satélite + relieve, y Outdoors si lo aprobamos), tamaño estimado, solo con wifi y gestión del espacio. | Medio |
| C | Seguir la ruta: `CLLocationManager` en segundo plano, posición sobre la ruta, lo que queda, aviso de desvío, vibración, Live Activity y modo ahorro. | Grande |
| D | Grabar mientras sigues la ruta, guardarla como salida y en Apple Health (`HKWorkoutBuilder` y `HKWorkoutRouteBuilder`). | Grande |
| E | Las mejoras 1-4. | Pequeño-medio cada una |

La lógica pura va en SarrioKit con tests, en un `RouteNavigator` con: proyección de la posición sobre la ruta, distancia y desnivel que quedan, detección de desvío con tolerancia, estimación MIDE/Naismith, pasillo para descargar y cimas de la ruta.

**Estado (diciembre de 2026):** todas las fases están hechas, a falta de probarlas en un iPhone y en el monte.
- A: rutas por hacer (`/v1/routes`, `SarrioKit.RouteEstimate`, `Features/Routes`).
- B: sin conexión (`MapPrefetcher.downloadPlannedRoute`, `PlannedRouteCache`): satélite y Mapbox Outdoors con el relieve.
- C: navegación (`SarrioKit.RouteNavigator`, `Core/Location/LocationTracker`, `Features/Navigation`), con Live Activity (`RouteNavigationAttributes`) y modo ahorro.
- D: grabación (`SarrioKit.RouteRecording`), subida como actividad (`ActivitySync.saveRecorded`) y, si se pide, en Apple Health (`HealthKitService.saveWorkout`).
- E: vuelo 3D antes de ir, hora de llegada y luz del día (`SunPosition.sunset`/`sunrise`), cimas nuevas y el pronóstico del día.

**Fuentes:** [términos de Wikiloc](https://www.wikiloc.com/wikiloc/terms_en.html), [límites sin conexión de Mapbox](https://docs.mapbox.com/ios/maps/guides/offline/concepts/), [facturación sin conexión de Mapbox](https://docs.mapbox.com/help/dive-deeper/mobile-offline/).
