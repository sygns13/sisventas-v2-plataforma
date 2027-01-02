# sisventas-v2 — plataforma

Orquestación local y de despliegue: compose, Traefik, init de PostgreSQL, NATS, observabilidad, `setup-entorno.ps1`, `Taskfile.yml`, plantilla de servicio, flujos de CI reutilizables y `versions.env`. Sin lógica de negocio.

- Spec: `.specs/01-plataforma/` (workspace `SistemaVentas2020`).
- Estructura de repos: ADR-018.
- Licencia: propietaria, todos los derechos reservados (ver `LICENSE`).

## Inicio rápido

```powershell
task setup          # herramientas (setup-entorno.ps1), .env y certificados mkcert
task up             # perfiles infra + observabilidad; espera healthy y aplica streams
task smoke:infra    # humo: salud, roles, streams, puertos, HTTPS
```

Grafana: <https://grafana.sisventas.localhost> (usuario `admin`/`admin` de la imagen `otel-lgtm`, solo local).
JDK 21 en la sesión: `. .\scripts\sv-env.ps1`.

## Tareas (`task --list`)

| Tarea | Qué hace |
|---|---|
| `task setup` | `setup-entorno.ps1` + `task env` + `task certs` |
| `task env` | Genera `.env` desde `.env.example` con contraseñas aleatorias; si ya existe, solo agrega variables nuevas |
| `task certs` | `mkcert -install` y certificado `*.sisventas.localhost` en `certs/` (fuera de git) |
| `task up` / `up:all` | Levanta y espera *healthy* (`--wait`); luego aplica los streams |
| `task down` | Detiene la v2. `task down:volumes` (o `task down -- -v`) borra además sus volúmenes `sv-*`. `-v` a secas es el *verbose* de go-task |
| `task logs -- <svc>` / `task ps` | Logs y estado |
| `task db:psql SVC=ventas [ROL=app\|owner\|relay]` | `psql` dentro del contenedor con el rol del servicio (`-- -c "select 1"` para un comando) |
| `task nats:streams` | Crea o actualiza los streams de `nats/streams/` (idempotente) |
| `task smoke:infra` | Prueba de humo del perfil infra |
| `task servicio:up SVC=ping` | Construye y levanta un servicio (perfil `servicios`, `compose.servicios.yaml`) sobre el stack ya levantado |
| `task up:identidad` | Infra + observabilidad + perfil `identidad` (Keycloak, Mailpit; repo `../identidad`) y aplica el realm (`identidad:import`) |
| `task identidad:import` / `identidad:test` / `identidad:k6 -- <x>.js` / `identidad:reset` | Reaplica el realm (idempotente) / pruebas del IdP / una prueba k6 / borra la database `identidad` (y sus roles, recreados como en el init) para probar desde cero |
| `task nuevo-servicio NOMBRE=x [SPEC=04-catalogo]` | Genera el repo `../x` desde `templates/go-service` (git init + primer commit) y lista lo que falta en plataforma |

## Componentes

| Servicio | Perfil | Red | Puerto al host | Notas |
|---|---|---|---|---|
| traefik | infra | sv-edge | 80, 443 | v3; sin root (escucha 8080/8443); `web` → `websecure`; TLS mkcert; middlewares `sv-secure-headers`, `sv-compress`, `sv-ratelimit` |
| postgres | infra | sv-internal (+ sv-host) | 127.0.0.1:56432 (`SV_PG_PORT`) | 18 Debian; databases y roles por servicio (`postgres/init/10-databases.sh`); `pg_hba` solo `samenet` |
| nats | infra | sv-internal (+ sv-host) | 127.0.0.1:54222 / 58222 | JetStream en archivo; un usuario por servicio (`nats/nats-server.conf`); notificaciones de UI en `ui.<tenant>.<contexto>.>` (core NATS): las lee solo `graphql` |
| nats-init | nats-init | sv-internal | — | Job (nats-box) que aplica `nats/streams/*.json`; lo ejecuta `task up` |
| otel-collector | infra | sv-internal, sv-edge | — | OTLP gRPC 4317 / HTTP 4318 → lgtm; en `sv-edge` para recibir las trazas de Traefik |
| lgtm | observabilidad | sv-internal, sv-edge | — (vía Traefik) | Solo local; corre como root (limitación de la imagen) |
| keycloak, mailpit (+ jobs `kc-config`, `kc-fgap`, `kc-pruebas`) | identidad | sv-internal, sv-edge | — (vía Traefik) | Fragmento `../identidad/compose.identidad.yaml`, incluido por `compose.identidad.yaml`. `https://auth.sisventas.localhost` (`sv-ratelimit-login` en `/token` y `/login-actions/*`), `https://mail.sisventas.localhost` |

- `sv-internal` es `internal: true` (sin salida ni puertos). Los puertos de PostgreSQL y NATS se publican con `compose.puertos.yaml` (red `sv-host`), activado por `SV_PUBLICAR_PUERTOS=1`.
- Databases (ADR-006): `organizacion`, `catalogo`, `clientes`, `precios`, `inventario`, `compras`, `ventas`, `caja`, `facturacion`, `reportes`, `identidad`, `ping`. Roles: `<svc>_owner` (dueño, DDL), `<svc>_app` (DML, NOBYPASSRLS, sin DDL), `<svc>_relay` (BYPASSRLS, sin DDL; recibe permisos sobre `outbox` en la migración 0001).
- Streams: un stream por contexto (`sv.<ctx>.>`, 30 días) + `PING` + `DLQ` (`sv.dlq.>`, 90 días). Ventana de duplicados de 2 min.
- Versiones fijadas en `versions.env` (PLT-NF4), también las de compilación de servicios Go (`SV_IMG_GO`, `SV_IMG_DISTROLESS` por digest, `SV_IMG_SQLC`, `SV_IMG_GOLANGCI`).
- Trazas: Traefik exporta OTLP al collector (`tracing` en `traefik/traefik.yml`) y continúa el `traceparent` entrante; la traza de una petición va de Traefik al consumidor del evento (H-PLT-06). La ruta no se guarda en el log de acceso ni en los tramos de Traefik (el collector borra `url.path` y `url.full`): puede llevar datos personales (P-CLI-09).
- Tableros y alertas versionados: `observabilidad/dashboards/*.json` (carpeta `sisventas-v2` en Grafana) y `observabilidad/alertas/*.yaml` (Grafana Alerting; `eventos-dlq.yaml`: eventos en la DLQ en 5 min, R87; `inventario-descuadres.yaml`: ventas confirmadas sin stock, R605; `compras-reversiones.yaml`: reversiones sin respuesta de Inventario hace más de 5 min, `08-compras` T5).

## Servicios y plantilla Go (T7)

- `templates/go-service`: plantilla hexagonal (design §6) con el *walking skeleton* `pings`; tokens `plantillasvc` / `PLANTILLASVC` / `PLANTILLASPEC`. Generador: `templates/nuevo-servicio/main.go` (`task nuevo-servicio`).
- Cada servicio vive en su repo hermano (`../<svc>`) y aporta `compose.<svc>.yaml`, incluido desde `compose.servicios.yaml`. `task up` no lo usa (funciona sin los repos de servicios); sí `task up:all` y `task servicio:up`.
- `ping` (repo `../ping`): `https://app.sisventas.localhost/api/ping/pings`; `task e2e` en ese repo recorre Traefik → servicio → outbox → NATS → consumidor y verifica la traza en Tempo. Latencia outbox → PubAck medida en la red Docker (100 eventos): p50 ≈ 3,8 ms, p95 ≈ 6 ms.
- Windows/Hyper-V reserva rangos de puertos dinámicos (`netsh int ipv4 show excludedportrange protocol=tcp`); si `SV_PG_PORT` cae en uno, Docker no lo publica. Por defecto `SV_PG_PORT=56432`; `setup-entorno.ps1` avisa si un puerto de `.env` cae en un rango reservado (P-PLT-13).

## Memoria medida (PLT-NF2)

Medido el 2026-12-09 con `docker stats`, 60 s después de `task up`, sin carga (Docker Desktop, 31,2 GiB asignados). Los límites (`mem_limit`) se definen en T10.

| Contenedor | Memoria |
|---|---|
| traefik | 27,5 MiB |
| postgres (12 databases vacías) | 36,4 MiB |
| nats | 9,3 MiB |
| otel-collector | 41,1 MiB |
| lgtm (Grafana, Loki, Tempo, Prometheus, Pyroscope) | 506,2 MiB |
| **Total** | **≈ 620 MiB** |
| ping (T7, 2026-12-10, tras la e2e; `mem_limit` 128 MiB) | 17,0 MiB |

Arranque de `task up` desde volúmenes vacíos (imágenes ya descargadas): 21–27 s en 4 rondas (meta < 2 min, PLT-NF1).
