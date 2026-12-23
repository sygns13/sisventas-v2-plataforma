# CLAUDE.md — sisventas-v2/plataforma

Guía para Claude Code en este repo. Spec: [`../../.specs/01-plataforma/`](../../.specs/01-plataforma/) (requirements, design, tasks). Estructura de repos: ADR-018 (`../../.specs/adr/`).

## Qué es

Repo de orquestación de la v2 (ADR-018): compose local y de producción, Traefik, PostgreSQL (init), NATS (streams), observabilidad, CI reutilizable y plantilla de servicio Go. No contiene lógica de negocio ni configuración del IdP (la aporta `identidad`).

## Comandos

- `.\scripts\setup-entorno.ps1` — verificar/instalar herramientas (`-NoInstalar` solo verifica).
- `. .\scripts\sv-env.ps1` — JDK 21 en la sesión actual.
- `gitleaks detect` — escaneo de secretos.
- `task env` / `task certs` — `.env` con contraseñas aleatorias / CA mkcert + certificado `*.sisventas.localhost`.
- `task up` / `task down` / `task down:volumes` — ciclo de vida (perfiles infra + observabilidad). `task down -v` NO borra volúmenes (`-v` = verbose de task).
- `task smoke:infra` — humo del perfil infra (salud, roles, streams, puertos, HTTPS). Correrlo tras cualquier cambio de compose/init.
- `task up:identidad` — infra + observabilidad + perfil `identidad` (repo `../identidad`), realm aplicado y `authz` (perfil `identidad-authz`, después de importar: su `/health/ready` exige el JWKS). `task identidad:import` (idempotente), `task identidad:authz`, `task identidad:test`, `task identidad:borde` (pruebas del borde, T6), `task identidad:k6 -- <x>.js` (`K6_SUMMARY=compact` para ver el resumen), `task identidad:eco:up|down` (eco de cabeceras en `/api/eco`), `task identidad:reset` (solo la database `identidad`).
- `task up:catalogo` — `up:identidad` y el servicio `catalogo` sano (04-catalogo T2). `task up:clientes` — igual con `clientes` y `simulador-ruc`, su proveedor falso de consulta de RUC (05-clientes T3, T6).
- `task up:organizacion` — `up:identidad`, `db:roles-plataforma` y el servicio `organizacion` sano (03-organizacion T2). `task db:roles-plataforma` — crea o actualiza (idempotente) los roles `<svc>_plataforma` de `SV_PG_ROLES_PLATAFORMA` en un volumen ya inicializado (con volumen vacío los crea el init).
- `task up:all` — `up:identidad` y luego los servicios (validan el JWT y pasan por `sv-forwardauth`).
- `task borde:verificar` — `scripts/verificar-borde.ps1`: todo router de `/api/*` o `/graphql` (labels del compose con `--profile '*'` y `traefik/dinamico/*.yml`) lleva `sv-ratelimit` y después `sv-forwardauth` (02-identidad R143, R144). Corre antes de `servicio:up` y `up:all`; en CI (job `borde` de `ci.yml`) solo con `traefik/dinamico` (`-SoloDinamico`: el compose necesita los repos hermanos).
- `task db:psql SVC=<svc> [ROL=app|owner|relay|plataforma] [-- -c "..."]`, `task nats:streams`, `task logs -- <svc>`, `task ps`.
- `task nuevo-servicio NOMBRE=x [SPEC=NN-spec]` — genera `../x` desde `templates/go-service` y lista lo pendiente en plataforma. `task servicio:up SVC=x` — construye y levanta un servicio (perfil `servicios`). E2E de un servicio: `task e2e` en su repo (p. ej. `../ping`).
- Cambios de la plantilla: probar regenerando `ping` (`../ping` debe estar vacío o no existir: `task nuevo-servicio NOMBRE=ping SPEC=01-plataforma -- -sin-git`) y corriendo `go vet`, `task test:integracion`, `task lint` y `task e2e`.
- `docker compose` directo siempre con `--env-file versions.env --env-file .env` (lo hace el Taskfile).

## Arquitectura

- `scripts/`: `setup-entorno.ps1` (verifica/instala herramientas, idempotente) y `sv-env.ps1` (JDK 21 solo en la sesión; no toca `JAVA_HOME` global).
- `compose.yaml` (+ `compose.puertos.yaml`, puertos opcionales en 127.0.0.1): traefik, postgres, nats, nats-init (perfil propio; `up --wait` falla con jobs que terminan), otel-collector, lgtm. Redes `sv-edge`, `sv-internal` (internal), `sv-host`.
- `traefik/` (estático + `dinamico/`), `postgres/init/10-databases.sh` (roles `_owner`/`_app`/`_relay` por servicio) + `20-roles-plataforma.sh` (rol `<svc>_plataforma` LOGIN BYPASSRLS NOINHERIT para los servicios de `SV_PG_ROLES_PLATAFORMA`, hoy `organizacion`; solo lo usa su CLI, p. ej. `orgctl`; los privilegios los da la migración del servicio; contraseña `SV_PG_<SVC>_PLATAFORMA_PASSWORD`) + `pg_hba.conf`, `nats/` (conf, Dockerfile sin root, `streams/*.json`, `aplicar-streams.sh`), `observabilidad/` (collector con busybox para healthcheck, `dashboards/`).
- Servicios nuevos: agregar a `SV_PG_SERVICIOS` (compose), bloque de contraseñas en `.env.example` + `environment` de postgres, usuario en `nats-server.conf`, stream en `nats/streams/` e `include` en `compose.servicios.yaml` (`task nuevo-servicio` lo verifica).
- `compose.identidad.yaml`: `include:` de `../identidad/compose.identidad.yaml` (perfiles `identidad`, `identidad-import`, `identidad-pruebas`); separado de `compose.servicios.yaml` para no depender de los repos de servicios. `down`/`ps`/`logs`/`up:all` lo suman si existe el repo (`IDN_F`). Middlewares `sv-ratelimit-login` (5/s por IP, ráfaga 10) y `sv-forwardauth` (ForwardAuth → `http://authz:8080/verify`; `authRequestHeaders` limitadas, `authResponseHeaders` `X-User-Id`/`X-Tenant-Id`/`X-Roles`/`X-Request-Id`: Traefik borra las del cliente; `websecure` con `aliasHeadersStrategy: delete` borra también los alias tipo `X_Tenant_Id`, R141) en `traefik/dinamico/middlewares.yml`; cada servicio lo agrega a su router (`sv-forwardauth@file,sv-ratelimit@file`). `traefik/dinamico/graphql.yml`: `/graphql` (con ForwardAuth) y `/graphql/ws` (sin él) hacia `graphql-router:8080` (502 hasta `13` T3). Secretos de las cuentas de servicio del IdP: `SV_IDP_CLIENT_<SVC>_SECRET` en `.env` (`task env` agrega las que falten; los usa `kc-config`). `SV_IDP_MIGRACION_HABILITADO=true` habilita `svc-migracion` (carga de `../migracion-datos`, 02 T7): **solo local** (R18, R147); en producción (`01` T10) `false` o sin la variable.
- `compose.servicios.yaml`: `include:` de `../<svc>/compose.<svc>.yaml` (perfil `servicios`); solo con `up:all`/`servicio:up`.
- `templates/go-service` (design §6): plantilla hexagonal con tokens `plantillasvc`/`PLANTILLASVC`/`PLANTILLASPEC`; trae el ejemplo `pings` (HTTP con JWT `libs-go/auth` + `RequiereEmpresa` → outbox → NATS → consumidor, e2e con tokens reales de `libs-go/auth/testkit/kc`). Debe quedar igual a `../ping` salvo los tokens: tras cambiar uno, comparar con `sed 's/plantillasvc/ping/g'`. `templates/nuevo-servicio/main.go`: generador (solo stdlib, `go run`).
- Trazas de Traefik → otel-collector (también en `sv-edge`). `observabilidad/dashboards/*.json` + `observabilidad/grafana/dashboards.yaml` (provisioning) y `observabilidad/alertas/*.yaml` (Grafana Alerting, reemplaza la carpeta de la imagen). Tras cambiarlos: recrear `lgtm`; Traefik estático o `traefik/dinamico/` (en Windows el *watch* del bind mount no detecta cambios): `docker restart sisventas-v2-traefik-1`.
- `versions.env`: imágenes de terceros fijadas. Scripts `.ps1` compatibles con PowerShell 5.1 y pwsh (UTF-8 con BOM).
- `.github/workflows/` (T8, design §7): reutilizables `go.yml` (lint, `-race` + Testcontainers, govulncheck, imagen + Trivy, GHCR en master), `rust.yml` (06 T2: rustfmt, clippy, pruebas con cobertura mínima y cargo-audit; la versión de Rust sale del `rust-toolchain.toml` del repo; la imagen llega con 06 T4), `secrets.yml` (gitleaks), `contratos.yml`, `e2e.yml` (04 T9: compose completo y la e2e de un servicio; clona en `master` los repos hermanos, los de servicios según `compose.servicios.yaml`; `rama` = usar esa rama donde exista; lleva los rodeos R256/R257 hasta `01` T11); `ci.yml` es la CI propia (actionlint + gitleaks). Los repos los llaman con `@v1`: tras cambiar un flujo y mergear, mover la etiqueta (`git tag -f v1 && git push -f origin v1`). Para probar un cambio antes, el caller apunta a la rama (`@<rama>` y `plataforma-ref: <rama>`). Versiones de herramientas en `versions.env`. Validar local: `docker run --rm -v "${PWD}:/repo" -w /repo rhysd/actionlint:<SV_IMG_ACTIONLINT> .github/workflows/*.yml`.
- `master` protegida en los repos v2 (`gh api -X PUT repos/sygns13/sisventas-v2-<x>/branches/master/protection`): PR obligatorio sin aprobaciones mínimas, checks de CI requeridos, sin *force-push* ni borrado, admins exentos. `caracterizacion` y `facturacion` aún sin CI: solo PR; al darles CI, sumar sus checks. `identidad` protegida como `ping` (CI desde `02-identidad` T6, R137); `organizacion` igual (desde `03-organizacion` T2), `catalogo` igual (desde `04-catalogo` T2) y `clientes` igual (desde `05-clientes` T3; en un repo nuevo hay que habilitar Actions en su pestaña antes de la primera CI). En plataforma se exigen `actionlint`, `secretos / gitleaks` y `borde (rutas /api y /graphql con sv-ratelimit + sv-forwardauth)`: el check requerido es el nombre del job, así que renombrar un job de `ci.yml` exige actualizar la protección en el mismo cambio (si no, los PRs quedan esperando un check que ya no existe). Repos privados: P-PLT-16.
- Pendiente: perfil de producción (T10).

## Reglas de oro

- No modificar nada fuera de `sisventas-v2/`. El legado (`Angular-Frontend`, `Java-Backend`, `bd`) es solo lectura.
- Sin secretos en git: `.env`, certificados y llaves están en `.gitignore`; `gitleaks detect` debe salir limpio. No copiar secretos del legado.
- E/S no bloqueante, deadlines y cancelación (ADR-007). Multiempresa: tenant del token + RLS (ADR-005).
- Si una decisión no está en la spec o en una ADR aceptada: detenerse y preguntar.
- Rama principal `master`. Una tarea de `tasks.md` = una rama `tarea/<spec>-<Tn>` = un PR. Commits convencionales. Sin merge sin revisión del usuario.
- Al terminar una tarea: marcar la casilla en `.specs/<spec>/tasks.md`, actualizar `trazabilidad.md`/`preguntas.md` si corresponde y este archivo si cambian comandos o convenciones.
