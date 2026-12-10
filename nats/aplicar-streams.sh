#!/bin/sh
# Crea o actualiza (idempotente) los streams declarados en /streams/*.json (H-PLT-02, design §4.3).
# Lo ejecuta el job nats-init (nats-box) y `task nats:streams`.
# Requiere NATS_URL, NATS_USER y NATS_PASSWORD en el entorno.
set -eu

for f in /streams/*.json; do
  nombre=$(basename "$f" .json)
  if nats stream info "$nombre" >/dev/null 2>&1; then
    # edit con --force no pide confirmación; si no hay diferencias, no cambia nada
    nats stream edit "$nombre" --config "$f" --force >/dev/null
    echo "stream $nombre: actualizado"
  else
    nats stream add "$nombre" --config "$f" >/dev/null
    echo "stream $nombre: creado"
  fi
done
nats stream ls --names
