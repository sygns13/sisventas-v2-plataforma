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

## Componentes

| Servicio | Perfil | Red | Puerto al host | Notas |
|---|---|---|---|---|
| traefik | infra | sv-edge | 80, 443 | v3; sin root (escucha 8080/8443); `web` → `websecure`; TLS mkcert; middlewares `sv-secure-headers`, `sv-compress`, `sv-ratelimit` |
| postgres | infra | sv-internal (+ sv-host) | 127.0.0.1:55432 (`SV_PG_PORT`) | 18 Debian; databases y roles por servicio (`postgres/init/10-databases.sh`); `pg_hba` solo `samenet` |
| nats | infra | sv-internal (+ sv-host) | 127.0.0.1:54222 / 58222 | JetStream en archivo; un usuario por servicio (`nats/nats-server.conf`) |
| nats-init | nats-init | sv-internal | — | Job (nats-box) que aplica `nats/streams/*.json`; lo ejecuta `task up` |
| otel-collector | infra | sv-internal | — | OTLP gRPC 4317 / HTTP 4318 → lgtm |
| lgtm | observabilidad | sv-internal, sv-edge | — (vía Traefik) | Solo local; corre como root (limitación de la imagen) |

- `sv-internal` es `internal: true` (sin salida ni puertos). Los puertos de PostgreSQL y NATS se publican con `compose.puertos.yaml` (red `sv-host`), activado por `SV_PUBLICAR_PUERTOS=1`.
- Databases (ADR-006): `organizacion`, `catalogo`, `clientes`, `precios`, `inventario`, `compras`, `ventas`, `caja`, `facturacion`, `reportes`, `identidad`, `ping`. Roles: `<svc>_owner` (dueño, DDL), `<svc>_app` (DML, NOBYPASSRLS, sin DDL), `<svc>_relay` (BYPASSRLS, sin DDL; recibe permisos sobre `outbox` en la migración 0001).
- Streams: un stream por contexto (`sv.<ctx>.>`, 30 días) + `PING` + `DLQ` (`sv.dlq.>`, 90 días). Ventana de duplicados de 2 min.
- Versiones fijadas en `versions.env` (PLT-NF4).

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

Arranque de `task up` desde volúmenes vacíos (imágenes ya descargadas): 21–27 s en 4 rondas (meta < 2 min, PLT-NF1).
