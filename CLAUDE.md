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
- **Rutas por hacer** (`/v1/routes`, `planned_routes`): un GPX que el usuario quiere hacer, privado de su dueño, sin horas, con sus cimas y el tiempo MIDE (`SarrioKit.RouteEstimate`). Al importar un solo archivo la app pregunta «¿La has hecho o la quieres hacer?». Se pueden descargar sin conexión (`MapPrefetcher.downloadPlannedRoute`) y seguir con el GPS (`Features/Navigation`: `RouteNavigationSession` en `AppServices`, lógica en `SarrioKit.RouteNavigator`), grabando la salida (`RouteRecording`, se sube con `source: manual`). El estudio está en `docs/rutas-por-hacer.md`. Wikiloc y Komoot no permiten descargar desde otra app: el usuario exporta el GPX y lo comparte.
- **Replay 3D:** el motor (`SarrioKit/Replay`: plan, cámara, tiempos, sol) sigue los tiempos y la cámara del replay de KM2 (repo `runna-io`), sin la bandera. Se reproduce en Mapbox (`Features/Replay`) con un CADisplayLink, precargando antes todas las vistas; el tiempo atmosférico sale de WeatherKit y se pinta sobre el cristal (`WetGlassView`).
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
  - estilo editorial y afilado: esquinas pequeñas (`Theme.Radius`, 4-10 pt), sin cápsulas ni degradados en iconos y botones, encabezados en versalitas con filo fino (`SectionHeader`), iconos en línea fina y color de acento;
  - profundidad con `elevation(_:)` (sombras suaves en capas) en tarjetas, y la profundidad fuerte en los mapas 3D;
  - mapas en relieve 3D (`Terrain3DView`) como protagonistas;
  - interacción física: `.pressableCard`, `interactiveTilt()`, `scrollDepth()`, `staggeredAppear(_:)`, muelles de `Theme.Motion` y háptica.
- Rutas del backend: dependencias inyectables con `createApp(deps)`. Los tests usan libSQL en memoria (`backend/test/helpers.ts`).
- Los textos de la interfaz van en español.
- La lógica pura (sin UIKit, HealthKit ni Mapbox) va en `SarrioKit` y lleva tests.
