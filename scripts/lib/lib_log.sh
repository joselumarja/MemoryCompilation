#!/usr/bin/env bash
# =============================================================================
# lib_log.sh
#
# Biblioteca de logging verboso para los scripts del flujo ASIC X-HEEP.
# Cada script que la carga debe definir LOG_FILE antes del 'source'.
#
# Funciones:
#   log "msg"            -> mensaje con timestamp (stdout + LOG_FILE)
#   step "desc"          -> "===> [i/N] desc  (t=+HH:MM:SS)"
#   set_steps N          -> fija el numero total de pasos para el contador
#   run "hb desc" cmd…   -> ejecuta cmd con streaming de salida, heartbeat
#                           cada 60 s, medicion de duracion y codigo de salida
#   run_bg "hb desc" cmd… -> idem, pero sin bloquear (el PID queda en $LAST_PID)
#   wait_bg               -> espera al proceso lanzado con run_bg
#
# Fiabilidad del heartbeat (correccion del bug de heartbeats huerfanos):
#   El heartbeat se lanza como subshell en segundo plano. En un shell NO
#   interactivo, bash pone SIGINT/SIGQUIT a SIG_IGN en los jobs asíncronos, y
#   un SIGTERM/SIGKILL al script principal no alcanza al subshell: sin
#   medidas, el heartbeat quedaba huerfano y seguia imprimiendo "... en curso"
#   cada intervalo, "rompiendo" la terminal. Se corrige con tres capas:
#     1. `trap - INT QUIT` dentro del subshell: Ctrl+C lo mata directamente.
#     2. Trampas EXIT/INT/TERM en el script principal: matan al heartbeat.
#     3. Comprobacion de vida del padre en cada ciclo: si el script principal
#        muere (incluso con SIGKILL, que no se puede atrapar), el heartbeat
#        detecta que ha sido reparentado y termina solo en <= 1 intervalo.
# =============================================================================

# Evitar doble carga
[[ -n "${_LIB_LOG_LOADED_-}" ]] && return 0
_LIB_LOG_LOADED_=1

_LIB_LOG_T0=$(date +%s)
_LIB_LOG_STEP=0
_LIB_LOG_STEPS=""
_LIB_LOG_HB_INTERVAL="${LIB_LOG_HB_INTERVAL:-60}"
_LIB_LOG_HB_PID=""
_LIB_LOG_BG_PID=""
_LIB_LOG_BG_HB=""
_LIB_LOG_CMD_PGID=""

mkdir -p "$(dirname "${LOG_FILE:-/dev/null}")" 2>/dev/null || true

_ts() { date +%H:%M:%S; }

_elapsed() {
  local s=$(( $(date +%s) - _LIB_LOG_T0 ))
  printf '%02d:%02d:%02d' $((s/3600)) $((s%3600/60)) $((s%60))
}

log() {
  printf '[%s] %s\n' "$(_ts)" "$*" | tee -a "${LOG_FILE:-/dev/stdout}"
}

set_steps() { _LIB_LOG_STEPS="$1"; }

step() {
  _LIB_LOG_STEP=$((_LIB_LOG_STEP + 1))
  local t; t=$(_elapsed)
  if [[ -n "$_LIB_LOG_STEPS" ]]; then
    log "===> [${_LIB_LOG_STEP}/${_LIB_LOG_STEPS}] $*  (t=+${t})"
  else
    log "===> [paso ${_LIB_LOG_STEP}] $*  (t=+${t})"
  fi
}

# --- Matar procesos auxiliares (heartbeat / bg) --------------------------------
_lib_log_kill() {
  local pid="$1"
  [[ -n "$pid" ]] && kill "$pid" 2>/dev/null
  return 0
}

# Mata un proceso Y sus hijos inmediatos. Importante para el heartbeat: al
# recibir TERM el subshell muere enseguida, pero el 'sleep' del ciclo en curso
# quedaba huerfano hasta completar el intervalo. Matando primero los hijos no
# se acumulan 'sleep' huerfanos (inocuos pero sucios).
_lib_log_kill_tree() {
  local pid="$1"
  [[ -n "$pid" ]] || return 0
  if command -v pkill >/dev/null 2>&1; then
    pkill -TERM -P "$pid" 2>/dev/null || true
  fi
  kill -TERM "$pid" 2>/dev/null || true
  return 0
}

_lib_log_cleanup() {
  _lib_log_kill_tree "$_LIB_LOG_HB_PID"
  _lib_log_kill_tree "$_LIB_LOG_BG_PID"
  _lib_log_kill_tree "$_LIB_LOG_BG_HB"
  # Matar el grupo de procesos del comando en curso (run), si lo hay: con
  # job control el comando va en su propio pgid y las trampas pueden matarlo
  # entero (no solo al script principal).
  if [[ -n "${_LIB_LOG_CMD_PGID:-}" ]]; then
    kill -TERM -- -"$_LIB_LOG_CMD_PGID" 2>/dev/null || true
  fi
  return 0
}

# Trampas del script principal: limpieza en salida normal, Ctrl+C y SIGTERM.
# (SIGKILL no se puede atrapar; para el lo cubre la comprobacion de PPID del
#  heartbeat.)
trap '_lib_log_cleanup' EXIT
trap '_lib_log_cleanup; exit 130' INT
trap '_lib_log_cleanup; exit 143' TERM

# --- Bucle de heartbeat ---------------------------------------------------------
# $4 = PID del script principal al lanzar el heartbeat. En cada ciclo comprueba
# que sigue siendo su padre (si el principal muere, el heartbeat es reparentado
# a init/subreaper y el PPID cambia) -> termina solo en vez de quedar huerfano.
_heartbeat_loop() {
  local interval="$1" msg="$2" t0="$3" parent="$4"
  local me=$BASHPID cur
  while :; do
    sleep "$interval"
    # PPID del heartbeat segun /proc (campo tras el ultimo ')': estado y ppid).
    # Si el script principal murio, el heartbeat es reparentado a init o a un
    # subreaper: el PPID cambia -> termina en vez de quedar huerfano.
    cur=$(cut -d')' -f2 "/proc/$me/stat" 2>/dev/null | awk '{print $2}')
    if [[ -n "$cur" && "$cur" != "$parent" ]]; then
      exit 0
    fi
    log "    ... en curso: $msg  (lleva $(( $(date +%s) - t0 ))s)"
  done
}

# Lanza el heartbeat con las tres capas de correccion contra huerfanos.
# Devuelve el PID en la variable global _LIB_LOG_HB_NEW_PID. NO usar
# sustitucion de comandos $(...) para llamarla: el subshell de la sustitucion
# seria el padre inmediato del heartbeat y al terminar reparentaria al
# heartbeat, invalidando la comprobacion de PPID (y matandolo en el 1er ciclo).
_lib_log_start_hb() {
  local hb="$1" t0="$2"
  # 1) trap - INT QUIT: los jobs & de un shell no interactivo llevan SIGINT
  #    ignorado; asi Ctrl+C lo mata directamente.
  # 2) $$ dentro del subshell sigue valiendo el PID del script principal.
  # 3) _heartbeat_loop comprueba en cada ciclo que su PPID sigue siendo $$
  #    (cubre SIGKILL del principal, que no se puede atrapar).
  ( trap - INT QUIT; _heartbeat_loop "$_LIB_LOG_HB_INTERVAL" "$hb" "$t0" "$$" ) &
  _LIB_LOG_HB_NEW_PID=$!
}

run() {
  local hb="$1"; shift
  local t0 rc hbpid rcfile
  t0=$(date +%s)
  rcfile=$(mktemp "${TMPDIR:-/tmp}/lib_log_rc.XXXXXX")
  log "---- Ejecutando: $*"
  _lib_log_start_hb "$hb" "$t0"
  hbpid=$_LIB_LOG_HB_NEW_PID
  _LIB_LOG_HB_PID="$hbpid"

  # El comando se lanza en 2o plano con job control (set -m -> grupo de
  # procesos propio). Motivo: si el comando fuera hijo directo en primer
  # plano, bash APLAZA las trampas senaladas hasta que termine (p.ej. un
  # 'kill <pid>' con SIGTERM dejaria el script colgado hasta que acabara la
  # tarea, con los heartbeats siguieiendo emitiendo). Con job control,
  # 'wait' se interrumpe al llegar la senal, la trampa mata el grupo del
  # comando y el script sale enseguida. El rc del comando se captura en un
  # fichero porque wait solo devuelve el estado del ultimo elemento de la
  # tuberia (tee).
  set -m
  ( "$@" 2>&1; echo $? > "$rcfile" ) | tee -a "${LOG_FILE:-/dev/stdout}" &
  set +m
  local jobpid=$!
  # Guardamos el pgid del job para poder matarlo entero desde las trampas
  _LIB_LOG_CMD_PGID=$(ps -o pgid= -p "$jobpid" 2>/dev/null | tr -d ' ')

  rc=0
  while :; do
    if wait "$jobpid"; then rc=0; else rc=$?; fi
    # wait devuelve >128 si la interrumpio una senal atrapada: repetir la
    # espera solo si el job sigue vivo; si no, salir con el rc de la senal.
    if [ "$rc" -gt 128 ] && kill -0 "$jobpid" 2>/dev/null; then
      continue
    fi
    break
  done

  [ -s "$rcfile" ] && rc=$(<"$rcfile")
  rm -f "$rcfile"
  _lib_log_kill_tree "$hbpid"
  wait "$hbpid" 2>/dev/null || true
  _LIB_LOG_HB_PID=""
  _LIB_LOG_CMD_PGID=""
  log "---- Fin (duración $(( $(date +%s) - t0 ))s, rc=$rc): $*"
  if [ "$rc" -ne 0 ]; then
    log "ERROR: fallo el comando: $*"
    exit "$rc"
  fi
}

run_bg() {
  local hb="$1"; shift
  local t0
  t0=$(date +%s)
  log "---- Lanzando en segundo plano: $*"
  _lib_log_start_hb "$hb" "$t0"
  _LIB_LOG_BG_HB=$_LIB_LOG_HB_NEW_PID
  "$@" >> "${LOG_FILE:-/dev/stdout}" 2>&1 &
  _LIB_LOG_BG_PID=$!
  LAST_PID=$_LIB_LOG_BG_PID
  LAST_HB=$_LIB_LOG_BG_HB
  log "---- PID=$LAST_PID (log: ${LOG_FILE:-stdout})"
}

wait_bg() {
  local rc=0
  wait "$_LIB_LOG_BG_PID" || rc=$?
  _lib_log_kill_tree "$_LIB_LOG_BG_HB"
  wait "$_LIB_LOG_BG_HB" 2>/dev/null || true
  _LIB_LOG_BG_PID=""; _LIB_LOG_BG_HB=""
  log "---- Proceso en segundo plano terminado (rc=$rc)"
  return $rc
}

log "=== Inicio de $(basename "${0}") (log: ${LOG_FILE:-stdout}) ==="
