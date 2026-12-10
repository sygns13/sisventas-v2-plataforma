# CLAUDE.md — sisventas-v2/plantillasvc

Guía para Claude Code en este repo. Spec: [`../../.specs/PLANTILLASPEC/`](../../.specs/PLANTILLASPEC/) (requirements, design, tasks). Reglas generales y ADR: `../../.specs/README.md`, `../../.specs/adr/`. Generado desde `plataforma/templates/go-service` (01-plataforma T7).

## Qué es

Servicio Go `plantillasvc` de la v2: REST bajo `/api/plantillasvc` detrás de Traefik, PostgreSQL propio (database `plantillasvc`, RLS por tenant), eventos por outbox → NATS (stream `PLANTILLASVC`). Trae el *walking skeleton* `pings` (POST/GET + evento `PingRegistrado` + consumidor contador) como ejemplo y prueba de humo: se reemplaza por el dominio real.

## Comandos

Requisitos: Go 1.26, Docker, `task`; repos hermanos `../libs-go` (go.mod: `replace`) y `../plataforma` (`.env`, `versions.env`, stack local).

- `task build` — `go build ./...`
- `task test` — unitarias (`go test -short ./...`). **Una sola prueba:** `task test -- -run TestNuevoPing ./internal/dominio` (o `go test -short -run TestRutas ./internal/adaptadores/http`).
- `task test:integracion` — todas, con PostgreSQL y NATS en Testcontainers (`test/integracion`). `task test:race` — con `-race` en contenedor.
- `task lint` — golangci-lint en contenedor (`.golangci.yml`); `gofmt -l .`
- `task sqlc` — regenera `internal/adaptadores/pg/sqlc` desde `queries/*.sql` y `migrations/` (versionar el resultado).
- `task up` — construye la imagen y levanta el servicio (perfil `servicios`). Antes, en `../plataforma`: `task up`. Logs: `task logs`.
- `task e2e` — punta a punta por `https://app.sisventas.localhost/api/plantillasvc`: outbox → NATS → consumidor, traza en Tempo (Grafana) y p95 del outbox.
- `gitleaks detect` — escaneo de secretos.

## Arquitectura (hexagonal, 01-plataforma design §6)

- `cmd/plantillasvc/main.go`: wiring. Config `SV_*` (`config.Load`), `obs.Setup`, `datos.Migrate` (rol `_owner`; primero las de plataforma de libs-go), pools `_app` (RLS) y `_relay` (outbox), **dos** conexiones NATS (relay y consumidores, R86), `httpx` + `idem`, `eventos.RunRelay`, consumidores. `plantillasvc salud` = healthcheck (distroless, sin shell).
- `internal/dominio`: entidades y reglas puras (sin E/S). `internal/aplicacion`: casos de uso y puertos.
- `internal/adaptadores/http` (paquete `httpapi`): rutas chi, errores RFC 9457 (`problem`). `pg`: puertos con `datos.InTenantTx` + sqlc + `eventos.Enqueue` en la misma tx. `nats`: consumidores (`eventos.Consume`, inbox + efecto en una tx; DLQ `sv.dlq.<durable>`). `grpc`, `graphql`: vacíos hasta que la spec los pida.
- `migrations/*.sql` (goose, embebidas): tabla de negocio con `tenant_id uuid NOT NULL`, clave con `tenant_id` y `SELECT plataforma.habilitar_rls('tabla');`.
- `compose.plantillasvc.yaml`: fragmento incluido por `plataforma/compose.servicios.yaml` (labels de Traefik, redes `sv-edge`/`sv-internal`, DSN y NATS desde `plataforma/.env`).
- `Dockerfile`: multi-stage → distroless `nonroot`; libs-go entra como contexto adicional (`--build-context libs-go=../libs-go`).
- **Tenant TEMPORAL:** sin auth hasta `02-identidad` T6, el tenant sale de `X-Tenant-Id` solo con `SV_TENANT_CABECERA=true` y `SV_ENV=local|ci` (main lo impide en otro entorno). Al llegar auth se elimina `TenantDeCabecera`.

## Reglas de oro

- No modificar nada fuera de `sisventas-v2/`. El legado (`Angular-Frontend`, `Java-Backend`, `bd`) es solo lectura.
- Sin secretos en git: `.env`, certificados y llaves en `.gitignore`; `gitleaks detect` limpio. No copiar secretos del legado.
- E/S no bloqueante, deadlines y cancelación (ADR-007): todo recibe `ctx` y lo respeta. Multiempresa: tenant del token + RLS (ADR-005); nunca filtrar por un tenant del cuerpo.
- Efectos entre servicios solo por outbox → NATS; consumidores idempotentes (ADR-015).
- Si una decisión no está en la spec o en una ADR aceptada: detenerse y preguntar.
- Rama principal `master`. Una tarea de `tasks.md` = una rama `tarea/<spec>-<Tn>` = un PR. Commits convencionales. Sin merge sin revisión del usuario.
- Al terminar una tarea: marcar la casilla en `.specs/<spec>/tasks.md`, actualizar `trazabilidad.md`/`preguntas.md` si corresponde y este archivo si cambian comandos o convenciones.
