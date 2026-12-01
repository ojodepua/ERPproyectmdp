#!/bin/bash
# Crea el rol de la aplicación (sin superusuario y sujeto a Row Level Security).
# Se ejecuta solo la primera vez que se crea el volumen de datos.
set -e

psql -v ON_ERROR_STOP=1 -v app_pw="$ERP_APP_PASSWORD" \
     --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'EOSQL'
CREATE ROLE erp_app LOGIN PASSWORD :'app_pw'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
EOSQL
