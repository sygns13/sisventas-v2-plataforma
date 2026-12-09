# sisventas-v2 — plataforma

Orquestación local y de despliegue: compose, Traefik, init de PostgreSQL, NATS, observabilidad, `setup-entorno.ps1`, `Taskfile.yml`, plantilla de servicio, flujos de CI reutilizables y `versions.env`. Sin lógica de negocio.

Preparar la PC (T0): `.\scripts\setup-entorno.ps1` (o `-NoInstalar` para solo verificar). JDK 21 en la sesión: `. .\scripts\sv-env.ps1`.

- Spec: `.specs/01-plataforma/` (workspace `SistemaVentas2020`).
- Estructura de repos: ADR-018.
- Licencia: propietaria, todos los derechos reservados (ver `LICENSE`).
