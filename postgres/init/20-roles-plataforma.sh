#!/usr/bin/env bash
# Rol <svc>_plataforma de los servicios con una CLI de plataforma (03-organizacion T2, design §2).
# Lo ejecuta docker-entrypoint con el volumen vacío (después de 10-databases.sh) y, sobre un
# volumen que ya existe, `task db:roles-plataforma` (es idempotente: crea o actualiza la contraseña).
#
# Por cada servicio <svc> de SV_PG_ROLES_PLATAFORMA:
#   <svc>_plataforma  LOGIN, BYPASSRLS, NOINHERIT, sin DDL ni privilegios por defecto: la migración
#                     del servicio le concede lo que necesita su CLI (p. ej. orgctl). Nunca lo usa
#                     el servicio, solo la CLI desde el host o la CI.
# Contraseña: SV_PG_<SVC>_PLATAFORMA_PASSWORD (desde .env). Falla si falta.
set -euo pipefail

: "${SV_PG_ROLES_PLATAFORMA:?SV_PG_ROLES_PLATAFORMA vacío}"

psql_su() { psql -v ON_ERROR_STOP=1 --no-psqlrc -U "${POSTGRES_USER:-postgres}" "$@"; }

for svc in $SV_PG_ROLES_PLATAFORMA; do
  SVC=$(echo "$svc" | tr '[:lower:]' '[:upper:]')
  var="SV_PG_${SVC}_PLATAFORMA_PASSWORD"
  if [ -z "${!var:-}" ]; then echo "ERROR: falta $var" >&2; exit 1; fi

  echo "== rol ${svc}_plataforma"
  # La contraseña viaja como variable psql (:'pw'): psql la cita y no aparece en el log.
  # \gexec ejecuta la sentencia que arma el SELECT (DO no admite variables psql).
  psql_su -d postgres -v svc="$svc" -v rol="${svc}_plataforma" -v pw="${!var}" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION BYPASSRLS NOINHERIT', :'rol')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'rol')
\gexec
ALTER ROLE :"rol" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION BYPASSRLS NOINHERIT PASSWORD :'pw';
GRANT CONNECT ON DATABASE :"svc" TO :"rol";
SQL

  psql_su -d "$svc" -v rol="${svc}_plataforma" <<'SQL'
GRANT USAGE ON SCHEMA public TO :"rol";
SQL
done

echo "== roles de plataforma: $SV_PG_ROLES_PLATAFORMA"
