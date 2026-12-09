# CLAUDE.md — sisventas-v2/plataforma

Guía para Claude Code en este repo. Spec: [`../../.specs/01-plataforma/`](../../.specs/01-plataforma/) (requirements, design, tasks). Estructura de repos: ADR-018 (`../../.specs/adr/`).

## Qué es

Repo de orquestación de la v2 (ADR-018): compose local y de producción, Traefik, PostgreSQL (init), NATS (streams), observabilidad, CI reutilizable y plantilla de servicio Go. No contiene lógica de negocio ni configuración del IdP (la aporta `identidad`).

## Comandos

- `.\scripts\setup-entorno.ps1` — verificar/instalar herramientas (`-NoInstalar` solo verifica).
- `. .\scripts\sv-env.ps1` — JDK 21 en la sesión actual.
- `gitleaks detect` — escaneo de secretos.
- Compose y `task`: se agregan en T2.

## Arquitectura

- `scripts/`: `setup-entorno.ps1` (verifica/instala herramientas, idempotente) y `sv-env.ps1` (JDK 21 solo en la sesión; no toca `JAVA_HOME` global).
- Pendiente: `compose.yaml` (T2), `templates/go-service` + `ping` (T7), `.github/workflows/` reutilizables (T8), perfil de producción (T10).

## Reglas de oro

- No modificar nada fuera de `sisventas-v2/`. El legado (`Angular-Frontend`, `Java-Backend`, `bd`) es solo lectura.
- Sin secretos en git: `.env`, certificados y llaves están en `.gitignore`; `gitleaks detect` debe salir limpio. No copiar secretos del legado.
- E/S no bloqueante, deadlines y cancelación (ADR-007). Multiempresa: tenant del token + RLS (ADR-005).
- Si una decisión no está en la spec o en una ADR aceptada: detenerse y preguntar.
- Rama principal `master`. Una tarea de `tasks.md` = una rama `tarea/<spec>-<Tn>` = un PR. Commits convencionales. Sin merge sin revisión del usuario.
- Al terminar una tarea: marcar la casilla en `.specs/<spec>/tasks.md`, actualizar `trazabilidad.md`/`preguntas.md` si corresponde y este archivo si cambian comandos o convenciones.
