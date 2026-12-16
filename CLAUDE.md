# Sarrio: notas para Claude

App iOS nativa (SwiftUI) que funciona como biblioteca de las cumbres que ha subido el usuario, con red social de amigos.
El plan completo por fases está en el README.

## Decisiones tomadas
- **Sin Strava.** Su API Agreement prohíbe mostrar los datos de un usuario a otros. Fuentes: Apple Health, importar GPX/FIT, el ZIP de exportación de la cuenta de Strava (`SarrioKit.StravaExport`, sin API), Polar AccessLink, y Garmin/Suunto/COROS cuando aprueben el acceso.
- **Todo en planes gratuitos:**
  - Turso (libSQL) como base de datos;
  - Cloudflare Workers (Hono + Drizzle) como API (raíz `backend`). Workers Builds no está desplegando: tras cambiar el backend, despliega con `npx wrangler deploy` y aplica las migraciones en Turso;
  - sin R2: las rutas se guardarán comprimidas en Turso;
  - Mapbox para mapas.
- **La app nunca accede a Turso directamente:** todo pasa por la API, que aplica la visibilidad (`backend/src/services/visibility.ts`) y las zonas de privacidad (`applyPrivacyZones`).
- **Rutas:** se guardan en `activity_tracks` como gzip de JSON (`gz-json-v1`). La app las simplifica antes de subirlas (`ActivityUpload`) y el servidor comprueba cada cumbre contra la ruta. La misma salida llegada por otra fuente (inicio ±2 min y duración parecida) no se duplica: el servidor devuelve la existente con `created: false`.
- **Rutas por hacer** (`/v1/routes`, `planned_routes`): un GPX que el usuario quiere hacer, privado de su dueño, sin horas, con sus cimas y el tiempo MIDE (`SarrioKit.RouteEstimate`). Al importar un solo archivo la app pregunta «¿La has hecho o la quieres hacer?». Se pueden descargar sin conexión (`MapPrefetcher.downloadPlannedRoute`) y seguir con el GPS (`Features/Navigation`: `RouteNavigationSession` en `AppServices`, lógica en `SarrioKit.RouteNavigator`), grabando la salida (`RouteRecording`, se sube con `source: manual`). El estudio está en `docs/rutas-por-hacer.md`. Wikiloc y Komoot no permiten descargar desde otra app (ni leer sus enlaces: sus términos lo prohíben y Apple lo revisa, norma 5.2.2): el usuario exporta el GPX y lo comparte.
- **Diseñador de rutas** (`Features/Designer`): rutas a pie por los senderos de OpenStreetMap, editables, que se guardan con nombre como ruta por hacer (`origin: designed`, con sus `waypoints` y `stats` para volver a editarlas; `PUT /v1/routes/:id`). Solo las ve su dueño: Perfil › Mis rutas y Cumbres › Por hacer.
  - El motor es lógica pura en `SarrioKit/Trails`:
    - `TrailData`: lo que trae Overpass (caminos con tipo, superficie, acceso, dificultad SAC y si están poco marcados; rutas señalizadas GR/PR/SL; aparcamientos, salidas, fuentes, refugios y miradores);
    - `TrailRouter`: A* con la fórmula de Tobler, etapa a etapa, con `RouteProfile` (dificultad hasta T4 salvo que se permita T5-T6, evitar carreteras, preferir rutas señaladas, evitar privados). Una etapa sin camino se dibuja recta y avisa;
    - `RouteDesigner`: reutiliza las etapas que no cambian (mover un punto solo rehace sus dos etapas);
    - `RouteAnalysis`: cifras, tiempo MIDE, reparto del terreno, avisos por importancia, puntos útiles con su km y el resumen `RouteStats`;
    - `RouteSuggestions`: aparcamientos ordenados por el tiempo andando hasta la primera cima, cimas cerca, volver por otro camino, ir sin privados y seguir una ruta señalizada.
  - Caminos privados: solo se avisa. Se traza por ellos si es lo más corto, en rojo, con sus metros y la alternativa si la hay.
  - En la app: `DesignerEngine` (un actor: descarga la zona y calcula fuera del hilo principal), `RouteDesignerModel` (ediciones, deshacer, recálculo a los 120 ms), `DesignerMapView` (Mapbox: capa de senderos, puntos que se arrastran, ruta por pendiente, terreno o tipo de camino) y `DesignerPanel` (hoja con las cifras siempre a la vista).
  - Los senderos salen de Overpass (`Core/Routes/TrailDataService`, con servidores de reserva y copia 14 días) y el desnivel del relieve de AWS (`TerrainTileStore.model(around:lon:radius:)`).
- **Wikiloc y Komoot:** exportar el GPX es gratis solo desde el ordenador; en sus apps del móvil es de pago. Las guías (`AppGuidesView`) lo dicen y ofrecen el diseñador.
- **Polar al momento:** el webhook de Polar (`POST /v1/providers/polar/webhook`, evento EXERCISE) apunta el entreno en `polar_pending` y despierta la app con una push silenciosa; la app lo sube (cumbres detectadas en el iPhone) y avisa con una notificación local (`OutingNotifier`, texto en `SarrioKit.OutingNotice`). El cron del Worker (`wrangler.toml`, cada 2 min) crea y reactiva el webhook solo (`services/polarWebhook.ts`, clave cifrada en `app_settings`) y, si la app no lo ha subido en 5 min (cerrada del todo), manda una push normal.
- **Mapas 3D de montaña** (vuelo, vídeo y mapas de cumbre):
  - el mapa base sale de `MapLook` (Ajustes del mapa: Satélite por defecto, Topográfico o Relieve; curvas de nivel y senderos, apagadas por defecto) y se decora con `MapDecor` (`Core/Map/MapLook.swift`);
  - siempre llevan los picos del entorno (`SarrioKit.SurroundingPeaks`) y la ruta coloreada por pendiente (`SarrioKit.SlopeGradient`, mismos colores que el perfil);
  - la celebración de cumbre va limpia (banderas sin rótulo, sin picos del entorno);
  - el globo y el feed siguen en satélite.
- **Globo** (`Features/Globe/Globe3DMap.swift`):
  - con las cumbres en una misma zona (`SarrioKit.GlobeFraming.isSingleZone`, 150 km), la cámara se inclina y orbita sobre el relieve;
  - repartidas, la Tierra entera con el norte arriba gira sin parar sobre su eje de polo a polo (`GlobeFraming.spinLongitude`, una vuelta cada 2 min);
  - los grupos son un ramillete de banderas en un hito (`SummitFlag.image(.group)`) con el número en una placa que se dibuja al pedirla el mapa (`SummitFlag.countBadge`, `onStyleImageMissing`).
- **Picos a la vista** (`Features/PeakFinder`, entrada desde el Globo): la cámara con las crestas y los nombres de los picos que tienes delante.
  - El panorama y la calibración son lógica pura en `SarrioKit/Panorama`:
    - `PanoramaBuilder`: horizonte, crestas y picos que no tapa nada; afila las cimas del relieve de 30 m con un cono hasta su altitud oficial (`SharpTerrain`) y, si estás en una cima, pone tus ojos a su altitud (`ground`);
    - calibración automática, con el paisaje en color (no solo el brillo: con sol, roca y nieve brillan como el cielo):
      - `SkyClassifier`: aprende en cada imagen qué es cielo (color con su degradado y textura) con las celdas seguras según el margen de la brújula;
      - `SkylineAligner`: encaje directo del horizonte calculado con el mapa de cielo y monte (columnas acotadas y pesadas por la precisión del relieve) y ajuste fino robusto (Tukey) en franjas a resolución completa, con su incertidumbre honesta;
      - `CalibrationFilter`: junta las medidas en el tiempo (descarta las sueltas raras, acepta un cambio repetido; con horizonte plano solo el desfase);
    - `PeakImportance` y `LabelLayout`: un nombre por zona, el que más destaca (cumbre principal antes que antecima por aislamiento, altitud, lo que sobresale y la cercanía, los tuyos); con zoom salen los pequeños;
    - `AltitudeReading`: tu altitud (oficial en una cima, GPS si es preciso, si no el relieve).
  - El relieve son los Terrain Tiles abiertos de AWS, guardados en el iPhone (`TerrainTileStore`).
  - La orientación sale de ARKit con `gravityAndHeading`.
  - Líneas técnicas: el horizonte es una sola línea continua (`Panorama.skylineContour`) y va aparte de las crestas; las crestas de delante se unen sin cortes (huecos de 1-2 rayos, el norte) y se ordenan en `PanoramaBuilder.organize` (≥ 3°, separadas del horizonte y entre sí, como mucho 3 una encima de otra). Sin medias móviles: tramos rectos con sus esquinas (Douglas-Peucker, 0,04°), pintados con uniones en ángulo.
  - Calibración automática (cada 0,25 s en segundo plano, con la imagen entera de la cámara en color y su dirección exacta) o manual (arrastrando), nunca más allá de la desviación de la brújula en ese momento (`SkylineMatcher.headingTolerance`, de `headingAccuracy`, 5-20°).
  - Capturas de calibración: manteniendo pulsado el texto de estado se guarda la imagen de la cámara con sus datos en el EXIF (`PeakFinderCapture`) para afinar con casos reales.
  - Zoom digital con los dedos o con el botón (hasta 5×).
  - Cada fotograma lo calcula el modelo (`PeakFinderModel.frame`): direcciones precalculadas y una sola matriz de cámara × calibración.
  - Los nombres priorizan el pico al que miras y el de primer plano, y conservan su sitio entre fotogramas (no se los quita uno de detrás).
  - Al tocar un pico, su vuelo 3D y sus cifras (`PeakSightSheet`).
  - Su icono es una lupa con montes (`PeakLensIcon`).
- **Detalle de cerca:** el mapa de cada cumbre (`Terrain3DView`) y el globo:
  - añaden de cerca (zoom ≥ 12) el satélite al doble de detalle (`MapDecor.addDetailImagery`, teselas de 256);
  - guardan 512 teselas en caché;
  - van con antialiasing ×4.
- **Replay 3D:** el motor (`SarrioKit/Replay`: plan, cámara, tiempos, sol) sigue los tiempos y la cámara del replay de KM2 (repo `runna-io`), sin la bandera. Se reproduce en Mapbox (`Features/Replay`) con un CADisplayLink, precargando antes todas las vistas; el tiempo atmosférico sale de WeatherKit y se pinta sobre el cristal (`WetGlassView`).
- **Vídeo para compartir:** dura lo mismo que el vuelo de la app (`ReplayTimeline.video`: marcha hasta 32 s, ~43 s como mucho con la cola) y sale en Full HD (1080 px de ancho, `VideoEncoding`).
  - Se graba en directo, en lo que dura el vuelo (`ReplayLiveRecorder`): se descarga el mapa, se cargan todas las vistas y se graba el vuelo a pantalla completa con ReplayKit (iOS pide permiso cada vez). `FramePacer` elige un fotograma cada 1/30 s.
  - ReplayKit graba solo la ventana principal: el mapa y la capa del vídeo (`LiveRecordingHost`) van dentro de ella, debajo del contenido mientras se prepara y delante al grabar. La ventana del progreso (`VideoExportWindow`) no sale en el vídeo: mientras se graba queda transparente y un toque la para.
  - Sin permiso, sin ReplayKit o si no llegan fotogramas, se crea fotograma a fotograma como antes, mucho más lento (`ReplayVideoRenderer`): espera a que Mapbox dibuje cada uno entero, a 1080 px con `pixelRatio`; las cifras se rehacen como mucho cada 3 fotogramas, la capa fija se pinta por franjas y, tras 2 fotogramas que agotan la espera de teselas, las esperas son cortas.
  - Nunca se añade un fotograma sin que el codificador esté listo (`VideoSegment.append` espera; en directo, se descarta): si no, AVFoundation lanza una excepción y la app se cierra.
  - Los vídeos hechos se guardan (`VideoCache`, los 5 últimos) y el mapa de la ruta se descarga por adelantado con wifi al mirar la salida 4 s. Manteniendo pulsado el vídeo terminado se ven los tiempos de cada parte.
- **La detección de cumbres se hace en el iPhone** (`SarrioKit.PeakDetector`). Los picos viajan dentro de la app (`peaks.tsv`, `SarrioKit.PeakBundle`), generados en cada build de TestFlight desde Turso (`backend/scripts/export-peaks-bundle.mjs`). Solo se piden al servidor (`GET /v1/peaks/pack/:cell`) las celdas que la copia no cubre, o todas si `GET /v1/peaks/version` es más nuevo que la copia. Si importas regiones nuevas, añádelas a `BUNDLED_REGIONS` en ese script.
- **Emblemas y retos:**
  - Las reglas se evalúan en el servidor (`backend/src/services/achievements.ts`), en hora de Madrid. Las subidas devuelven `newBadges` y la app los celebra.
  - El catálogo está en `services/catalog.ts` y su siembra en la migración 0003.
  - Los dibujos salen de `tools/badges/badges.mjs`. Tras cambiarlos: `node tools/badges/build-assets.mjs` (genera `Badges.xcassets`).
  - Las listas de cimas oficiales salen de `backend/scripts/seed-challenges.mjs`: ejecútalo tras importar picos.
- **Geohash:** la implementación de Swift (`Geo.geohash`), la del backend (`lib/geo.ts`) y la del script de picos tienen que dar el mismo resultado. Los tests fijan el valor de referencia `sp86w` para el Aneto.

## Comandos
- Backend: `cd backend && npm ci && npm run typecheck && npm test`
- Migraciones: edita `backend/src/db/schema.ts` y luego `npm run db:generate`. Revisa el SQL generado en `backend/migrations/`.
- SarrioKit: `cd ios/Packages/SarrioKit && swift test` (funciona también en Linux).
- Proyecto Xcode: `cd ios && xcodegen`. El `.xcodeproj` no se versiona.
- Picos: `node tools/peaks/fetch-peaks.mjs <región> > peaks-<región>.sql`

## Convenciones
- Estética limpia, profesional, minimalista e intuitiva, pero **interactiva, atractiva, 3D y con profundidad**:
  - usa siempre `Theme` y los componentes de `ios/Sarrio/Core/Design` (Card, StatRow, PrimaryButtonStyle, EmptyStateView…);
  - tipografía Geist (`Shared/Typography.swift`): usa `.font(.sarrio(tamaño, peso))`, nunca `.system` para texto (solo para iconos SF Symbols); pesos hasta Bold;
  - ningún texto se corta con «…»: nada de `lineLimit(1)` en títulos o nombres; las cifras se encogen (`minimumScaleFactor`);
  - minimalista: pantallas en blanco (`Theme.Colors.page`); `Card` sin caja por defecto (aire y un filo fino debajo); solo lo que flota sobre un mapa lleva tarjeta con sombra (`Card(elevation: .high)`); un único color de acento y cifras grandes;
  - las secciones largas van en estantes (`Shelf`, `Core/Design/Shelf.swift`): bloques bien delimitados (fondo gris suave, esquinas pequeñas y filo fino) que se pliegan y recuerdan cómo los dejas (`ShelfMemory`), con un resumen gráfico visible también plegado. Los usan Cumbres («Tus picos» por cordillera, altitud o año: `SarrioKit.PeakShelves`), Emblemas (una vitrina: medallas de pie sobre una balda) y Retos;
  - la silueta de cada estante de Cumbres: por cordillera, el perfil real del relieve visto desde el sur, con nieve sobre 3.000 m y tus cimas marcadas (`SarrioKit.RangeProfile`; las teselas de AWS de `TerrainTileStore`, ≤ 20 por estante; solo con todo el relieve, y se guarda en `RangeProfileStore`); por altitud, por año, «Otras zonas» y mientras carga, una cordillera estándar con el carácter de su altitud, siempre la misma para cada estante (`ShelfSilhouette.standard`);
  - el distintivo de un pico (`PeakBadge`) es un monte con forma de montaña de verdad (antecima, collado y roca: `MountainGlyph`) que crece con su altitud, nevado desde 3.000 m, con un punto por cada subida;
  - estilo editorial y afilado: esquinas pequeñas (`Theme.Radius`, 4-10 pt), sin cápsulas ni degradados en iconos y botones, encabezados en versalitas con filo fino (`SectionHeader`), iconos en línea fina y color de acento;
  - profundidad con `elevation(_:)` (sombras suaves en capas) en tarjetas, y la profundidad fuerte en los mapas 3D;
  - mapas en relieve 3D (`Terrain3DView`) como protagonistas;
  - interacción física: `.pressableCard`, `interactiveTilt()`, `scrollDepth()`, `staggeredAppear(_:)`, muelles de `Theme.Motion` y háptica.
- Rutas del backend: dependencias inyectables con `createApp(deps)`. Los tests usan libSQL en memoria (`backend/test/helpers.ts`).
- Los textos de la interfaz van en español.
- La lógica pura (sin UIKit, HealthKit ni Mapbox) va en `SarrioKit` y lleva tests.
