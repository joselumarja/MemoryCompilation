#!/usr/bin/env bash
# =============================================================================
# integrar_sram_xheep.sh
#
# Integra los macros SRAM generados con OpenRAM en el flujo ASIC de X-HEEP:
#
#   1. Copia la .lib generada (TT_1p8V_25C) a hw/asic/sky130/, reemplazando
#      la .lib de referencia (la del repo fue generada con una version mas
#      antigua de OpenRAM y no tiene el puerto spare_wen0).
#   2. Copia el modelo Verilog (.v), LEF y GDS del macro a hw/asic/sky130/
#      (utiles para simulacion post-sintesis, P&R y verificacion DRC/LVS).
#   3. Parchea hw/asic/sky130/sram_wrapper.sv para conectar el puerto
#      spare_wen0 (los modelos OpenRAM actuales lo incluyen; el wrapper
#      actual lo deja sin conectar).
#   4. Anade los puertos pwrgate_ni/pwrgate_ack_no al wrapper ASIC (los
#      conecta memory_subsystem.sv y flash_llc_cache.sv; sin ellos sv2v falla).
#
# Uso:
#   ./integrar_sram_xheep.sh [RUTA_RESULTADOS_OPENRAM] [RUTA_XHEEP]
#
# Por defecto:
#   RUTA_RESULTADOS_OPENRAM = <repo>/results/sky130_sram_4kbyte_1rw_32x1024_8
#   RUTA_XHEEP              = resuelta por scripts/lib/flow_env.sh (XHEEP_DIR o
#                             autodeteccion; ver also: export XHEEP_DIR=...)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/integrar_sram_xheep.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"

# Resolucion portable de rutas (XHEEP_DIR, VENV_PY, ...)
# shellcheck source=lib/flow_env.sh
source "$SCRIPT_DIR/lib/flow_env.sh"

VENV_PY="${VENV_PY:-$REPO_DIR/.venv/bin/python}"
command -v "$VENV_PY" >/dev/null 2>&1 || VENV_PY="$(command -v python3)"

MACRO_DIR=""
XHEEP_DIR_ARG=""
for arg in "$@"; do
    if [[ -z "$MACRO_DIR" ]]; then MACRO_DIR="$arg"; else XHEEP_DIR_ARG="$arg"; fi
done
MACRO_DIR="${MACRO_DIR:-$REPO_DIR/results/sky130_sram_4kbyte_1rw_32x1024_8}"
XHEEP_DIR="${XHEEP_DIR_ARG:-${XHEEP_DIR:-}}"
ASIC_DIR="$XHEEP_DIR/hw/asic/sky130"
MACRO_NAME="sky130_sram_4kbyte_1rw_32x1024_8"
WRAPPER="$ASIC_DIR/sram_wrapper.sv"

set_steps 6

step "Verificando entradas"
if [[ -z "$XHEEP_DIR" ]]; then
    log "ERROR: no se ha podido determinar la ruta del checkout de x-heep."
    log "       Exporta XHEEP_DIR=<ruta> o pasala como 2o argumento."
    exit 1
fi
[ -d "$MACRO_DIR" ] || { log "ERROR: no existen los resultados de OpenRAM en: $MACRO_DIR"; log "       Ejecuta antes scripts/generar_sram_openram.sh"; exit 1; }
[ -d "$ASIC_DIR" ]  || { log "ERROR: no existe el directorio ASIC de X-HEEP: $ASIC_DIR"; exit 1; }
log "    Macro  : $MACRO_DIR"
log "    X-HEEP : $XHEEP_DIR"
log "    Python : $VENV_PY"

step "Creando backup de los archivos a sustituir"
STAMP=$(date +%Y%m%d_%H%M%S)
for f in "$ASIC_DIR/${MACRO_NAME}_TT_1p8V_25C.lib" "$WRAPPER"; do
    if [ -f "$f" ] && [ ! -f "$f.bak_$STAMP" ]; then
        cp "$f" "$f.bak_$STAMP"
        log "    Backup: $f -> $f.bak_$STAMP"
    fi
done

step "Copiando liberty del macro SRAM"
LIB_SRC="$MACRO_DIR/${MACRO_NAME}_TT_1p8V_25C.lib"
[ -f "$LIB_SRC" ] || { log "ERROR: no existe la liberty generada: $LIB_SRC"; exit 1; }
cp "$LIB_SRC" "$ASIC_DIR/${MACRO_NAME}_TT_1p8V_25C.lib"
log "    OK: $LIB_SRC -> $ASIC_DIR/"

step "Copiando modelo Verilog / LEF / GDS"
for ext in v lef gds; do
    src="$MACRO_DIR/${MACRO_NAME}.$ext"
    if [ -f "$src" ]; then cp "$src" "$ASIC_DIR/"; log "    OK: ${MACRO_NAME}.$ext"; else log "    (no existe ${MACRO_NAME}.$ext)"; fi
done

step "Parcheando sram_wrapper.sv (spare_wen0 + puertos power manager)"
if grep -Eq "^[[:space:]]*\.spare_wen0" "$WRAPPER"; then
    log "    spare_wen0 ya conectado (sin comentar)."
else
    # La coma de la linea anterior a //.spare_wen0 esta comentada (").dout0 (...)//,");
    # al descomentar spare_wen0 hay que reactivarla o la lista de puertos es invalida.
    sed -i "s|rdata_o})//,|rdata_o}),|" "$WRAPPER"
    sed -i "s|\s*//\.spare_wen0 (1'b0)|      .spare_wen0 (1'b0)|" "$WRAPPER"
    if grep -Eq "^[[:space:]]*\.spare_wen0" "$WRAPPER"; then
        log "    OK: spare_wen0 conectado a 1'b0 en cada instancia."
    else
        log "    AVISO: no se pudo parchear spare_wen0 automaticamente; revisa $WRAPPER"
    fi
fi

if ! grep -q "pwrgate_ack_no" "$WRAPPER"; then
    "$VENV_PY" - "$WRAPPER" << 'PYEOF'
import sys
path = sys.argv[1]
src = open(path).read()
src = src.replace(
    "    input  logic                 set_retentive_ni, // set retentive state (unused here)",
    "    input  logic                 pwrgate_ni,        // power gate enable (active low)\n"
    "    output logic                 pwrgate_ack_no,    // power gate acknowledge (active low)\n"
    "    input  logic                 set_retentive_ni, // set retentive state (unused here)",
)
src = src.replace(
    "  if (NumWords != 8192) begin\n    $error(\"Bank size not implemented.\");\n  end\n",
    "  if (NumWords != 8192) begin\n    $error(\"Bank size not implemented.\");\n  end\n\n"
    "  assign pwrgate_ack_no = pwrgate_ni;\n",
)
open(path, "w").write(src)
PYEOF
    log "    OK: puertos pwrgate_ni/pwrgate_ack_no anadidos al wrapper."
else
    log "    El wrapper ya declara los puertos de power manager."
fi

step "Verificacion final"
log "    Nombre de macro : $MACRO_NAME"
log "    Module en .v    : $(grep -m1 "^module" "$ASIC_DIR/${MACRO_NAME}.v" 2>/dev/null || echo '(falta .v)')"
log "    Instancias en wrapper: $(grep -c "$MACRO_NAME" "$WRAPPER") apariciones"
log "    spare_wen0 conexiones: $(grep -Ec '^[[:space:]]*\.spare_wen0' "$WRAPPER")"
log "    pwrgate_ack_no en wrapper: $(grep -c 'pwrgate_ack_no' "$WRAPPER") apariciones"

log "=== Integracion completada en: $ASIC_DIR ==="
