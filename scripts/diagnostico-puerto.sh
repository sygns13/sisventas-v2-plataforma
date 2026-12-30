#!/usr/bin/env bash
# Corre un comando y registra quién ocupa un puerto TCP del host; si el comando falla, lo detalla en el log.
# Uso (e2e.yml, runner Linux con sudo): diagnostico-puerto.sh <puerto> <archivo de registro> <comando…>
# Muestrea mientras corre: el dueño puede haber soltado el puerto cuando el comando ya falló.
set -uo pipefail

puerto=$1 registro=$2
shift 2
mkdir -p "$(dirname "$registro")"

# Todos los estados (LISTEN, conexiones, TIME-WAIT) y, aparte, los enlazados sin escuchar, que `ss -a` no muestra
sockets() {
  sudo ss -Htanp "sport = :$puerto"
  sudo ss -Htnp --bound-inactive "sport = :$puerto" 2>/dev/null | sed 's/^/(enlazado sin escuchar) /'
}

muestrear() {
  local previo='(sin muestra)' actual pid
  while true; do
    actual=$(sockets 2>&1)
    if [ "$actual" != "$previo" ]; then
      echo "--- $(date -u +%H:%M:%S.%3N)"
      echo "${actual:-puerto $puerto libre}"
      while read -r pid; do
        ps -o pid=,ppid=,user=,lstart=,args= -p "$pid" || true
        sed 's/^/  cgroup /' "/proc/$pid/cgroup" 2>/dev/null || true
      done < <(grep -oE 'pid=[0-9]+' <<<"$actual" | cut -d= -f2 | sort -u)
      previo=$actual
    fi
    sleep 0.2
  done
}

muestrear >"$registro" 2>&1 &
muestreo=$!
sleep 0.5 # al menos una muestra antes del comando

codigo=0
"$@" || codigo=$?

if [ "$codigo" -ne 0 ]; then
  {
    echo "=== Tras el fallo"
    sockets
    echo "=== Puertos en escucha"
    sudo ss -Htlnp
    echo "=== Contenedores"
    docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'
    echo "=== Puertos efímeros y reservados"
    sysctl net.ipv4.ip_local_port_range net.ipv4.ip_local_reserved_ports net.ipv4.ip_unprivileged_port_start
    echo "=== dockerd"
    sudo journalctl -u docker --since '-5min' --no-pager 2>/dev/null | grep -E "[:/ ]$puerto\b|port|proxy" | tail -40
  } >>"$registro" 2>&1
fi
kill "$muestreo" 2>/dev/null
wait "$muestreo" 2>/dev/null

if [ "$codigo" -ne 0 ]; then
  echo "::group::Quién ocupa el puerto $puerto"
  cat "$registro"
  echo "::endgroup::"
fi
exit "$codigo"
