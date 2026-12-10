#!/usr/bin/env bash
# Crea una database por servicio con sus roles (ADR-006, H-PLT-02, design §4.1).
# Lo ejecuta docker-entrypoint solo cuando el volumen está vacío.
#
# Por cada servicio <svc> de SV_PG_SERVICIOS:
#   <svc>_owner  LOGIN, dueño de la database y del esquema public (DDL, migraciones)
#   <svc>_app    LOGIN, NOBYPASSRLS, sin DDL: solo SELECT/INSERT/UPDATE/DELETE en lo que cree el owner
#   <svc>_relay  LOGIN, BYPASSRLS, sin DDL ni privilegios por defecto: la migración 0001 de cada
#                servicio le concede SELECT, UPDATE solo sobre outbox (T5/T6)
# Contraseñas: SV_PG_<SVC>_{OWNER,APP,RELAY}_PASSWORD (desde .env). Falla si falta alguna.
set -euo pipefail

: "${SV_PG_SERVICIOS:?SV_PG_SERVICIOS vacío}"

psql_su() { psql -v ON_ERROR_STOP=1 --no-psqlrc -U "$POSTGRES_USER" "$@"; }

for svc in $SV_PG_SERVICIOS; do
  SVC=$(echo "$svc" | tr '[:lower:]' '[:upper:]')
  for tipo in OWNER APP RELAY; do
    var="SV_PG_${SVC}_${tipo}_PASSWORD"
    if [ -z "${!var:-}" ]; then echo "ERROR: falta $var" >&2; exit 1; fi
  done
  owner_pw_var="SV_PG_${SVC}_OWNER_PASSWORD"
  app_pw_var="SV_PG_${SVC}_APP_PASSWORD"
  relay_pw_var="SV_PG_${SVC}_RELAY_PASSWORD"

  echo "== database ${svc}"
  # Contraseñas pasadas como variables psql (:'var') para que psql las cite; no aparecen en el log.
  psql_su -d postgres \
    -v svc="$svc" \
    -v owner="${svc}_owner" -v app="${svc}_app" -v relay="${svc}_relay" \
    -v owner_pw="${!owner_pw_var}" -v app_pw="${!app_pw_var}" -v relay_pw="${!relay_pw_var}" <<'SQL'
CREATE ROLE :"owner" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'owner_pw';
CREATE ROLE :"app"   LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT PASSWORD :'app_pw';
CREATE ROLE :"relay" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION BYPASSRLS NOINHERIT PASSWORD :'relay_pw';
CREATE DATABASE :"svc" OWNER :"owner" ENCODING 'UTF8' TEMPLATE template0;
-- Sin acceso cruzado (PLT-R1): PUBLIC no puede conectarse; solo los roles del servicio.
REVOKE ALL ON DATABASE :"svc" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"svc" TO :"app", :"relay";
SQL

  psql_su -d "$svc" \
    -v owner="${svc}_owner" -v app="${svc}_app" -v relay="${svc}_relay" <<'SQL'
-- public pertenece al owner; nadie más crea objetos (rol _app sin DDL).
ALTER SCHEMA public OWNER TO :"owner";
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO :"app", :"relay";
-- Privilegios DML por defecto para lo que cree el owner (migraciones).
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"app";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO :"app";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" IN SCHEMA public
  GRANT EXECUTE ON FUNCTIONS TO :"app";
SQL
done

echo "== databases creadas: $SV_PG_SERVICIOS"
