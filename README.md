# Sarrio

<img src="brand/sarrio-logo.png" alt="Sarrio" width="260">

Tu biblioteca de cumbres. Sarrio sincroniza tus salidas a la montaña y detecta los picos que has subido. Cada ascensión queda en tu biblioteca con:
- la ruta en 3D sobre satélite;
- un globo con todas tus cumbres;
- emblemas y retos;
- una red de amigos con likes y comentarios.

App nativa para iPhone (SwiftUI) y web para el ordenador, con un backend gratuito en Cloudflare Workers y Turso.

## Estructura

```
ios/
  project.yml              Proyecto Xcode (XcodeGen)
  SarrioShare/             Share Extension (Compartir → Sarrio)
  Shared/                  Código común de la app y la extensión (bandeja del App Group)
  Config.example.xcconfig  Claves locales: cópialo a Config.xcconfig
  Sarrio/                  App SwiftUI (App, Core, Features)
  SarrioTests/
  Packages/SarrioKit/      Lógica pura y testeable: geometría, GPX, detección de cumbres
backend/                   API: Cloudflare Worker (Hono + Drizzle + Turso/libSQL)
  src/db/schema.ts         Esquema de la base de datos
  migrations/              SQL generado por drizzle-kit
web/                       Web de Sarrio para el ordenador (Vite + React), servida por el mismo Worker
  src/kit/                 Port a TypeScript de SarrioKit para importar en el navegador
tools/peaks/               Importador de picos de OpenStreetMap (Overpass → SQL)
brand/                     Logotipo, icono de la app y guía de marca
site/                      Web pública (soporte, privacidad, términos) → GitHub Pages
```

## Fuentes de datos

| Fuente | Estado |
|---|---|
| Apple Health (entrenos y rutas) | ✅ Histórico y entrenos nuevos en segundo plano |
| Importar GPX, FIT y TCX | ✅ Uno o varios a la vez desde «Añadir rutas» (botón +), «Abrir con» y Compartir → Sarrio, con guías para Garmin, Suunto, COROS, Wikiloc, Komoot y Polar Flow |
| Exportación de la cuenta de Strava (ZIP) | ✅ Botón + o Compartir → Sarrio; lee `activities.csv` y cada GPX/FIT/TCX (también `.gz`). También desde el ordenador, en la web («Añadir rutas»): el ZIP se procesa en el navegador |
| Polar AccessLink | ✅ OAuth desde Ajustes o la biblioteca; entrenos con GPS de los últimos 30 días |
| Garmin Connect, Suunto, COROS | Hay que solicitar acceso de partner ya, porque la aprobación tarda |

Una salida que llega por dos fuentes (Apple Health y el ZIP de Strava, por ejemplo) se guarda una vez: el servidor la reconoce por la hora de inicio (±2 min) y una duración parecida. Las preguntas frecuentes de la app están en `ios/Sarrio/Features/Help/FAQ.swift`.

Strava queda descartado: su API Agreement (noviembre de 2024) no permite mostrar los datos de un usuario a otros usuarios, y eso es incompatible con la parte social. Lo que sí se puede es importar la exportación que cada usuario descarga de su cuenta (`SarrioKit.StravaExport`): son sus propios datos, no pasan por la API y no les afecta ese acuerdo.

## Web

La web (`web/`) es Sarrio en el ordenador: la biblioteca con los mapas 3D, el globo con el buscador de picos, logros, estadísticas, amigos y ajustes; el vuelo 3D de cada salida y su vídeo para compartir (MP4 hecho en el navegador); las rutas por hacer y el diseñador de rutas por los senderos de OpenStreetMap; y «Añadir rutas» para soltar el ZIP de Strava (que Strava solo deja pedir desde el ordenador) o archivos GPX, FIT y TCX. Se entra escaneando un QR con el iPhone (Ajustes › Conectar un ordenador en la app).

- La sirve el mismo Worker que la API: `npx wrangler deploy` (en `backend/`) la compila, la empaqueta dentro del Worker y la publica junto a la API.
- En producción: https://sarrio.runna-io-api.workers.dev
- Mapas: crea en Mapbox un token público restringido a la URL de la web y guárdalo con `npx wrangler secret put MAPBOX_WEB_TOKEN`.
- En local: `wrangler dev` en `backend/` y `npm run dev` en `web/` (http://localhost:5173).

## Puesta en marcha (todo gratuito)

### 1. Cuentas
- **Turso**: https://turso.tech. Ejecuta `turso db create sarrio` y luego `turso db tokens create sarrio`.
- **Cloudflare**: https://dash.cloudflare.com. Workers & Pages → Import a repository → este repo. Root directory `backend`, build `npm ci && npx drizzle-kit migrate`, deploy `npx wrangler deploy`. Variables de build: `TURSO_DATABASE_URL`, `TURSO_AUTH_TOKEN`. Secretos del Worker: esos dos más `JWT_SECRET` y `TOKEN_ENCRYPTION_KEY`.
- **Mapbox**: https://account.mapbox.com. Copia el token público (`pk.…`).
- **Apple Developer**: crea un App ID con HealthKit (con entrega en segundo plano), Sign in with Apple, Push Notifications y el App Group `group.com.poves.sarrio`. La Share Extension (`com.poves.sarrio.share`) usa el mismo App Group.
- **Polar AccessLink**: https://admin.polaraccesslink.com
- **Solicitudes de partner** (hazlo cuanto antes):
  - Garmin: https://developer.garmin.com/gc-developer-program/
  - Suunto: https://apizone.suunto.com
  - COROS: escribe a api@coros.com

### 2. Backend
```bash
cd backend
cp .dev.vars.example .dev.vars   # rellena los valores
npm ci
turso dev --db-file local.db     # en otra terminal: libSQL local en :8080
TURSO_DATABASE_URL=http://127.0.0.1:8080 npm run db:migrate
npm run dev                      # API en http://localhost:8787
npm test
```

Para producción:
```bash
npx wrangler secret put TURSO_DATABASE_URL
npx wrangler secret put TURSO_AUTH_TOKEN
npx wrangler secret put JWT_SECRET
npx wrangler secret put TOKEN_ENCRYPTION_KEY
npx wrangler secret put MAPBOX_WEB_TOKEN   # mapas de la web
npm run deploy                              # API y web
```

Estado actual de producción:
- API: `https://sarrio.runna-io-api.workers.dev` (Worker `sarrio`, desplegado por Workers Builds).
- Base de datos: Turso `sarrio` (`libsql://sarrio-sarrio.aws-eu-west-1.turso.io`), con las migraciones aplicadas.
- Los cuatro secretos del Worker ya están puestos.

### 3. Picos (OpenStreetMap)
```bash
node tools/peaks/fetch-peaks.mjs pirineos > peaks-pirineos.sql
turso db shell sarrio < peaks-pirineos.sql
```
Las regiones están en `tools/peaks/regions.json`: Pirineos, Sierra Nevada, Picos de Europa, Sistema Central y Alpes (en 6 teselas). Se importan con el workflow «Importar picos» y viajan dentro de la app: el workflow de TestFlight genera `peaks.tsv` desde Turso en cada build.

### 4. App iOS
```bash
brew install xcodegen
cd ios
cp Config.example.xcconfig Config.xcconfig   # team, bundle id, token de Mapbox, URL de la API
xcodegen
open Sarrio.xcodeproj
```
Los tests de lógica se ejecutan sin Xcode: `cd ios/Packages/SarrioKit && swift test`.

El CI compila y testea la app en los runners macOS de GitHub en cada push (job `ios`).

## Hoja de ruta

- [x] **Fase 1**: esqueleto del repo. Incluye:
  - esquema y migración de Turso;
  - API con `/health` y `/v1/peaks/pack/:cell`;
  - importador de picos;
  - SarrioKit (geohash, Douglas-Peucker, GPX, detector de cumbres);
  - app con pestañas, importación de GPX y detección de cumbres;
  - CI.
- [x] **Fase 2**: Sign in with Apple → JWT propio (con nonce), perfil editable, borrado de cuenta, perfil público y sistema de diseño (`ios/Sarrio/Core/Design`).
- [x] **Fase 3**: HealthKit (histórico y observer), FIT/TCX, Share Extension, y subida de actividades y ascensiones. Incluye biblioteca con relieve 3D (MapKit).
- [x] **Fase 4**: detalle 3D con terreno y vuelo de cámara (replay), perfil de elevación, y globo 3D con agrupación y vuelo a cada cumbre.
- [x] **Fase 5**: emblemas y retos (oficiales y de usuarios), con Leyendas.
- [ ] **Fase 6**: social. Incluye:
  - [x] amigos y feed;
  - [x] likes y comentarios;
  - notificaciones push;
  - [x] visibilidad y zonas de privacidad;
  - [x] bloquear y reportar.
- [ ] **Fase 7**: Polar; después Garmin, Suunto y COROS.
- [x] **Rutas por hacer** (`docs/rutas-por-hacer.md`): guardarlas con sus cimas y el tiempo MIDE, mapas sin conexión, seguirlas con GPS (avisos, Live Activity, modo ahorro), grabar la salida (también en Apple Health), vuelo 3D antes de ir, luz del día y pronóstico. Incluye un diseñador de rutas por los senderos y rutas señalizadas de OpenStreetMap: editable, con terreno, desnivel, avisos de caminos privados, aparcamientos sugeridos y guardado con nombre en Perfil › Mis rutas. Falta probarlo en el monte.
- [ ] **Fase 8**: App Store. Incluye:
  - privacy manifest;
  - política de privacidad;
  - TestFlight.

## Licencias de datos
- Picos: © OpenStreetMap contributors, bajo licencia [ODbL](https://opendatacommons.org/licenses/odbl/).
- Mapas: © Mapbox, © OpenStreetMap.
