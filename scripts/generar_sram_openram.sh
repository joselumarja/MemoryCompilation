#!/usr/bin/env bash
# =============================================================================
# generar_sram_openram.sh
#
# Genera el macro SRAM sky130_sram_4kbyte_1rw_32x1024_8 (4 KB, 1024x32,
# escritura por byte) con OpenRAM para la implementacion ASIC de X-HEEP.
#
# FASE 1 (por defecto, sin sudo):
#   - Modelo de retardo analytico (no necesita ngspice).
#   - Sin DRC/LVS (no necesita magic/netgen).
#   - Genera: .v (modelo Verilog), .lib (Liberty TT 1.8V 25C), .lef, .gds,
#     .sp, .lvs.sp, datasheet HTML.
#
# FASE 2 (requiere magic + ngspice + netgen funcionando, ver informe):
#   ./generar_sram_openram.sh --complete
#   - Characterizacion con ngspice (-c) -> .lib con timings reales.
#   - DRC/LVS con magic/netgen (check_lvsdrc=True en la config).
#
# Portabilidad: las rutas (OpenRAM, PDK, sky130_fd_bd_sram) se resuelven con
# scripts/lib/flow_env.sh: variable de entorno -> autodeteccion -> error con
# instrucciones. Ver also: export OPENRAM_DIR=... BD_SRAM_DIR=... PDK_ROOT=...
#
# Usa el entorno virtual de Python del flujo (mem_compilation/.venv); si no
# existe lo crea con setup_venv.sh.
#
# Uso:
#   ./generar_sram_openram.sh [--complete] [RUTA_SALIDA]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/generar_sram_openram.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"

MODE="analytic"
RESULTS_DIR=""
for arg in "$@"; do
    case "$arg" in
        --complete) MODE="complete" ;;
        *) RESULTS_DIR="$arg" ;;
    esac
done
RESULTS_DIR="${RESULTS_DIR:-$REPO_DIR/results}"
CONFIG="$REPO_DIR/configs/openram/sky130_sram_4kbyte_1rw_32x1024_8_xheep.py"

set_steps 8

# --- 1) Resolucion portable del entorno ----------------------------------------
step "Resolviendo rutas del flujo (flow_env.sh)"
# shellcheck source=lib/flow_env.sh
source "$SCRIPT_DIR/lib/flow_env.sh" --openram-only
log "    OPENRAM_DIR=$OPENRAM_DIR"
log "    BD_SRAM_DIR =$BD_SRAM_DIR"
log "    PDK_ROOT    =${PDK_ROOT:-(sin fijar)}"

# --- 2) Entorno virtual de Python ---------------------------------------------
step "Entorno virtual de Python ($VENV_PY)"
if [[ ! -x "$VENV_PY" ]]; then
    run "creando venv del flujo" "$SCRIPT_DIR/setup_venv.sh"
fi
run "verificando dependencias Python" "$VENV_PY" -c \
    "import numpy, scipy, sklearn; print('OK numpy/scipy/sklearn')"

# --- 3) Variables de entorno de OpenRAM ----------------------------------------
step "Configurando variables de entorno de OpenRAM"
export OPENRAM_DIR
export OPENRAM_HOME="$OPENRAM_DIR/compiler"
export OPENRAM_TECH="$OPENRAM_DIR/technology"
export PDK_ROOT="${PDK_ROOT:-}"
export BD_SRAM_DIR
export OPENRAM_XHEEP_RESULTS="$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
log "    OPENRAM_HOME=$OPENRAM_HOME"
log "    OPENRAM_TECH=$OPENRAM_TECH"
log "    PDK_ROOT=$PDK_ROOT"
log "    OPENRAM_XHEEP_RESULTS=$OPENRAM_XHEEP_RESULTS"

# --- 4) Validar el PDK (open_pdks) que exige el tech sky130 de OpenRAM ---------
# technology/sky130/__init__.py comprueba estos tres ficheros AL IMPORTAR el
# tech, incluso en modo analytica; si falta uno, OpenRAM aborta con un
# SystemError críptico. Mejor fallar aqui con instrucciones claras.
step "Validando PDK open_pdks requerido por OpenRAM"
if [[ -z "$PDK_ROOT" ]]; then
    log "ERROR: PDK_ROOT no esta fijado ni se ha podido autodetectar."
    log "       Exporta PDK_ROOT=<raiz del PDK con sky130A/libs.tech> (open_pdks)."
    exit 1
fi
_pdk_missing=0
for rel in sky130A/libs.tech/ngspice/sky130.lib.spice \
           sky130A/libs.tech/magic/sky130A.magicrc \
           sky130A/libs.tech/netgen/setup.tcl; do
    if [[ -f "$PDK_ROOT/$rel" ]]; then
        log "    OK: $rel"
    else
        log "    FALTA: $PDK_ROOT/$rel"
        _pdk_missing=1
    fi
done
if [[ $_pdk_missing -ne 0 ]]; then
    log "ERROR: el PDK en $PDK_ROOT esta incompleto."
    log "       El tech sky130 de OpenRAM necesita esos ficheros incluso en modo analytica."
    log "       Soluciones:"
    log "       - copiar los directorios ngspice/, magic/ y netgen/ de una"
    log "         instalacion open_pdks completa (p.ej. desde otra maquina que funcione):"
    log "         rsync -av origen:/ruta/openram-pdk/sky130A/libs.tech/ \\"
    log "               $PDK_ROOT/sky130A/libs.tech/"
    log "       - o reinstalar open_pdks con soporte ngspice/magic/netgen."
    exit 1
fi

# --- 5) Preparar librerias sky130_fd_bd_sram en el checkout de OpenRAM --------
step "Preparando librerias del PDK sky130_fd_bd_sram en OpenRAM"
run "setup librerias OpenRAM" "$VENV_PY" "$SCRIPT_DIR/setup_openram_sky130_libs.py"

# --- 6) Comprobaciones especificas de la fase ----------------------------------
step "Comprobando modo de generacion: $MODE"
EXTRA_OPTS=""
if [ "$MODE" = "complete" ]; then
    EXTRA_OPTS="-c"
    export OPENRAM_XHEEP_LVSDRC=1
    for tool in ngspice magic netgen; do
        command -v "$tool" >/dev/null || {
            log "ERROR: la fase completa requiere '$tool' en el PATH."
            log "       sudo apt-get install -y ngspice magic netgen"
            exit 1
        }
        log "    $tool: $(command -v $tool)"
    done
    # Comprobacion funcional de magic (el binario de Ubuntu puede fallar al
    # inicializar Tcl: 'Can't find a usable init.tcl')
    if echo "quit -noprompt" | timeout 60 magic -dnull -noconsole 2>&1 | grep -q "initialization failed"; then
        log "ERROR: magic existe pero NO funciona (fallo de inicializacion de Tcl)."
        log "       Compila magic desde fuente (>= 8.3.685), usa el Docker de OpenRAM"
        log "       o install_conda.sh de OpenRAM. Ver seccion 8, punto 7 del informe."
        exit 1
    fi
    log "    magic: comprobacion funcional OK"
else
    log "    Fase analytica: no requiere ngspice ni magic."
fi
[ -f "$CONFIG" ] || { log "ERROR: no existe la config: $CONFIG"; exit 1; }

# --- 7) Ejecutar el compilador OpenRAM (largo: ~8 min analytica; horas completo) ---
step "Compilando el macro SRAM con OpenRAM (modo $MODE)"
run "sram_compiler ($MODE)" bash -c \
    "cd '$OPENRAM_DIR' && exec '$VENV_PY' sram_compiler.py $EXTRA_OPTS '$CONFIG'"

# --- 8) Resumen de salidas ------------------------------------------------------
step "Resumen de archivos generados"
MACRO_DIR="$RESULTS_DIR/sky130_sram_4kbyte_1rw_32x1024_8"
log "    Directorio: $MACRO_DIR"
if [[ -d "$MACRO_DIR" ]]; then
    ls -la "$MACRO_DIR" | tee -a "$LOG_FILE"
    for ext in v lib lef gds sp lvs.sp html; do
        f="$MACRO_DIR/sky130_sram_4kbyte_1rw_32x1024_8.$ext"
        [[ -f "$f" ]] && log "    OK  sky130_sram_4kbyte_1rw_32x1024_8.$ext" \
                      || log "    FALTA  sky130_sram_4kbyte_1rw_32x1024_8.$ext"
    done
    libfile=$(ls "$MACRO_DIR"/*_TT_*.lib 2>/dev/null | head -1)
    [[ -n "$libfile" ]] && {
        log "    Area   : $(grep -m1 'area' "$libfile" | tr -s ' ')"
        log "    Fuga   : $(grep -A1 'leakage_power ()' "$libfile" | grep value | tr -d ' ')"
    }
else
    log "    AVISO: no existe el directorio de resultados $MACRO_DIR"
fi

log "=== generar_sram_openram completado ==="
