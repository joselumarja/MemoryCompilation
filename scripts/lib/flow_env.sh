#!/usr/bin/env bash
# =============================================================================
# flow_env.sh
#
# Resuelve las rutas del flujo ASIC (OpenRAM, PDK, X-HEEP, OpenROAD, venv)
# de forma portable: cualquier variable puede fijarse en el entorno antes de
# cargar este fichero; si no, se autodetecta en una lista de ubicaciones
# habituales. Imprime la tabla de rutas resueltas (verbosidad) y aborta con
# instrucciones claras si algo falta.
#
# Variables de entrada (todas opcionales):
#   OPENRAM_DIR   checkout de OpenRAM
#   PDK_ROOT      directorio con sky130A/ (open_pdks) y sky130_fd_bd_sram/
#   BD_SRAM_DIR   libreria sky130_fd_bd_sram (celdas duras del PDK)
#   XHEEP_DIR     checkout de x-heep
#   ORFS_DIR      OpenROAD-flow-scripts
#   OPENROAD      binario openroad (si no, se busca en PATH/ORFS_DIR)
#
# Variables de salida:
#   REPO_DIR, SCRIPTS_DIR, VENV_PY, OPENRAM_DIR, PDK_ROOT, BD_SRAM_DIR,
#   XHEEP_DIR, ORFS_DIR, OPENROAD
#
# Uso en otros scripts:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/flow_env.sh"
# =============================================================================

# Evitar doble carga
[[ -n "${_FLOW_ENV_LOADED_-}" ]] && return 0
_FLOW_ENV_LOADED_=1

_FLOW_ENV_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$(dirname "$_FLOW_ENV_LIB_DIR")"
REPO_DIR="$(dirname "$SCRIPTS_DIR")"

_fe_log() { printf '[flow_env] %s\n' "$*"; }

# _fe_find <var_entrada> <nombre_presentacion> <instrucciones> candidatas...
# Fija la variable global si encuentra una candidata existente; si no, falla.
_fe_find() {
    local __var="$1" __label="$2" __hint="$3"; shift 3
    local __val="${!__var:-}"
    if [[ -n "$__val" ]]; then
        if [[ -d "$__val" || -f "$__val" ]]; then
            __val="$(realpath "$__val" 2>/dev/null || echo "$__val")"
            printf -v "$__var" '%s' "$__val"
            _fe_log "$__label = $__val  (entorno)"
            return 0
        fi
        _fe_log "AVISO: $__label del entorno no existe: $__val"
    fi
    local c
    for c in "$@"; do
        # expandir ~ y variables
        c="${c/#\~/$HOME}"
        if [[ -d "$c" || -f "$c" ]]; then
            __val="$(realpath "$c" 2>/dev/null || echo "$c")"
            printf -v "$__var" '%s' "$__val"
            _fe_log "$__label = $__val  (autodetectado)"
            return 0
        fi
    done
    _fe_log "ERROR: no se encuentra $__label."
    _fe_log "       $__hint"
    _fe_log "       Fijela con: export $__label=<ruta>"
    return 1
}

set -e

# --- OpenRAM ------------------------------------------------------------------
_fe_find OPENRAM_DIR "OpenRAM" \
    "Clona OpenRAM (p.ej. git clone https://github.com/VLSIDA/OpenRAM) o exporta OPENRAM_DIR." \
    "$REPO_DIR/../OpenRAM" "$REPO_DIR/OpenRAM" \
    "$HOME/OpenRAM" "$HOME/openram" "$HOME/Universidad/Doctorado/OpenRAM"

# --- PDK root (contiene sky130A/libs.tech) -------------------------------------
if [[ -z "${PDK_ROOT:-}" ]]; then
    for c in "$HOME/tools/openram-pdk" "$HOME/openram-pdk" "$REPO_DIR/../openram-pdk" \
             "$HOME/pdk" "$HOME/.volare"; do
        c="${c/#\~/$HOME}"
        if [[ -d "$c/sky130A/libs.tech" ]]; then PDK_ROOT="$c"; break; fi
    done
fi
if [[ -z "${PDK_ROOT:-}" ]]; then
    _fe_log "AVISO: no se autodetecta PDK_ROOT (con sky130A/libs.tech)."
    _fe_log "       Se usara el del entorno si lo fijas: export PDK_ROOT=<ruta>"
    PDK_ROOT="${PDK_ROOT:-}"
else
    _fe_log "PDK_ROOT = $PDK_ROOT  (autodetectado)"
fi

# --- sky130_fd_bd_sram (celdas duras) ------------------------------------------
if [[ -z "${BD_SRAM_DIR:-}" && -n "$PDK_ROOT" && -d "$PDK_ROOT/sky130_fd_bd_sram" ]]; then
    BD_SRAM_DIR="$PDK_ROOT/sky130_fd_bd_sram"
fi
_fe_find BD_SRAM_DIR "sky130_fd_bd_sram" \
    "Descargala con: git clone https://github.com/google/skywater-pdk-libs-sky130_fd_bd_sram  y exporta BD_SRAM_DIR=<ruta>." \
    "$PDK_ROOT/sky130_fd_bd_sram" \
    "$HOME/tools/openram-pdk/sky130_fd_bd_sram" \
    "$HOME/openram-pdk/sky130_fd_bd_sram" \
    "$HOME/skywater-pdk-libs-sky130_fd_bd_sram" \
    "$REPO_DIR/../sky130_fd_bd_sram" \
    "$REPO_DIR/sky130_fd_bd_sram"

# --- Entorno virtual de Python del flujo ---------------------------------------
VENV_PY="$REPO_DIR/.venv/bin/python"
if [[ ! -x "$VENV_PY" ]]; then
    _fe_log "AVISO: no existe el venv del flujo en $REPO_DIR/.venv"
    _fe_log "       Ejecuta: $REPO_DIR/scripts/setup_venv.sh"
fi

# --- X-HEEP (solo para scripts de integracion/sintesis del chip) ---------------
if [[ "${1:-}" != "--openram-only" ]]; then
    _fe_find XHEEP_DIR "x-heep" \
        "Clona x-heep o exporta XHEEP_DIR." \
        "$REPO_DIR/../x-heep" "$REPO_DIR/x-heep" \
        "$HOME/x-heep" "$HOME/Universidad/Doctorado/x-heep" || true
fi

# --- OpenROAD-flow-scripts (para OpenROAD) --------------------------------------
_fe_find ORFS_DIR "OpenROAD-flow-scripts" \
    "Clona OpenROAD-flow-scripts o exporta ORFS_DIR." \
    "$HOME/tools/flow/OpenROAD-flow-scripts" "$HOME/OpenROAD-flow-scripts" \
    "$REPO_DIR/../OpenROAD-flow-scripts" || true

# --- OpenROAD ------------------------------------------------------------------
if [[ -z "${OPENROAD:-}" ]]; then
    if command -v openroad >/dev/null 2>&1; then
        OPENROAD="$(command -v openroad)"
    elif [[ -n "${ORFS_DIR:-}" && -x "$ORFS_DIR/tools/install/OpenROAD/bin/openroad" ]]; then
        OPENROAD="$ORFS_DIR/tools/install/OpenROAD/bin/openroad"
    fi
fi
[[ -n "${OPENROAD:-}" ]] && _fe_log "OPENROAD = $OPENROAD"

# --- Tabla final ---------------------------------------------------------------
_fe_log "---- Entorno del flujo resuelto ----"
_fe_log "  REPO_DIR     = $REPO_DIR"
_fe_log "  SCRIPTS_DIR  = $SCRIPTS_DIR"
_fe_log "  VENV_PY      = $VENV_PY $([[ -x $VENV_PY ]] && echo '(ok)' || echo '(FALTA - ejecuta setup_venv.sh)')"
_fe_log "  OPENRAM_DIR  = $OPENRAM_DIR"
_fe_log "  PDK_ROOT     = ${PDK_ROOT:-(sin fijar)}"
_fe_log "  BD_SRAM_DIR  = $BD_SRAM_DIR"
[[ -n "${XHEEP_DIR:-}" ]] && _fe_log "  XHEEP_DIR    = $XHEEP_DIR"
[[ -n "${ORFS_DIR:-}" ]]  && _fe_log "  ORFS_DIR     = $ORFS_DIR"
[[ -n "${OPENROAD:-}" ]]  && _fe_log "  OPENROAD     = $OPENROAD"

# Fin: 'return' solo es valido si este fichero se cargo con 'source'; si se
# ejecuto directamente, salir limpiamente.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then exit 0; else return 0; fi
