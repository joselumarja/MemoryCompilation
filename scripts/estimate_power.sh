#!/usr/bin/env bash
# =============================================================================
# estimate_power.sh
#
# Estima la potencia del disenio X-HEEP sintetizado (netlist a nivel de
# puertas + macros SRAM) usando OpenROAD/OpenSTA:
#
#   - Lee las librerias Liberty (celdas estandar sky130_fd_sc_hd + macro SRAM
#     generado con OpenRAM).
#   - Carga el netlist sintetizado y lo enlaza.
#   - Anota la actividad de conmutacion:
#       * Si se pasa un VCD (proveniente de la simulacion Verilator de la
#         aplicacion), usa read_vcd -scope <SCOPE> y anota las senales que
#         coincidan con el netlist.
#       * Si no, usa la actividad por defecto de OpenSTA (toggle 0.1 en las
#         entradas) propagada por el diseno -> estimacion gruesa.
#   - report_power: potencia interna, de conmutacion, fugas y total, con
#     desglose por grupos (combinacional, secuencial, macros).
#
# El script Tcl generado incluye marcadores de paso con marca de tiempo para
# seguir el progreso de OpenROAD en logs largos.
#
# Uso:
#   ./estimate_power.sh -n <netlist.v> [-l <lib1.lib> [-l <lib2.lib> ...]]
#                       [-s <constraints.sdc>] [-v <waveform.vcd> [-S <scope>]]
#                       [-t <top_module>] [-o <salida>]
#
# Ejemplo 1 (subsistema de memoria, flujo synth_memory_sky130.sh;
#            rutas relativas a la raiz del repo):
#   ./scripts/estimate_power.sh \
#       -n results/synth_memory/memory_subsystem_netlist.v \
#       -l $ORFS/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib \
#       -l $XHEEP/hw/asic/sky130/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib \
#       -t memory_subsystem \
#       -v $XHEEP/build/.../sim-verilator/waveform.vcd \
#       -S TOP/testharness/x_heep_system_i/core_v_mini_mcu_i/memory_subsystem_i \
#       -o power_memory
#
# Ejemplo 2 (chip completo, flujo synth_xheep_sky130.sh):
#   ./scripts/estimate_power.sh -n <xheep_synth.v> -l <std.lib> -l <sram.lib> \
#       -s <constraint.sdc> -t core_v_mini_mcu -v waveform.vcd \
#       -S TOP/testharness/x_heep_system_i/core_v_mini_mcu_i -o power_chip
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/estimate_power.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"
# shellcheck source=lib/flow_env.sh
source "$SCRIPT_DIR/lib/flow_env.sh" --openram-only

NETLIST=""
LIBS=()
SDC=""
VCD=""
SCOPE=""
TOP=""
OUT="power_report"

while getopts "n:l:s:v:S:t:o:h" opt; do
    case "$opt" in
        n) NETLIST="$OPTARG" ;;
        l) LIBS+=("$OPTARG" ) ;;
        s) SDC="$OPTARG" ;;
        v) VCD="$OPTARG" ;;
        S) SCOPE="$OPTARG" ;;
        t) TOP="$OPTARG" ;;
        o) OUT="$OPTARG" ;;
        h) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) log "Opcion no valida"; exit 1 ;;
    esac
done

set_steps 3

step "Verificando entradas"
if [ -z "$NETLIST" ] || [ ${#LIBS[@]} -eq 0 ]; then
    log "ERROR: se requieren -n (netlist) y al menos -l (liberty). Usa -h para ayuda."
    exit 1
fi
[ -f "$NETLIST" ] || { log "ERROR: no existe el netlist: $NETLIST"; exit 1; }
for l in "${LIBS[@]}"; do [ -f "$l" ] || { log "ERROR: no existe la liberty: $l"; exit 1; }; done
[ -z "$VCD" ] || [ -f "$VCD" ] || { log "ERROR: no existe el VCD: $VCD"; exit 1; }
[ -z "$SDC" ] || [ -f "$SDC" ] || { log "ERROR: no existe el SDC: $SDC"; exit 1; }

OPENROAD="${OPENROAD:-openroad}"
if ! command -v "$OPENROAD" >/dev/null 2>&1; then
    log "ERROR: openroad no esta en el PATH."
    log "  Ejemplo: export OPENROAD=<ORFS_DIR>/tools/install/OpenROAD/bin/openroad"
    log "  (ORFS_DIR = OpenROAD-flow-scripts; ver scripts/lib/flow_env.sh)"
    exit 1
fi
log "    Netlist : $NETLIST"
log "    Libs    : ${LIBS[*]}"
log "    SDC     : ${SDC:-<ninguno>}"
log "    VCD     : ${VCD:-<actividad por defecto>}"
log "    Scope   : ${SCOPE:-<auto>}"
log "    Top     : ${TOP:-<auto>}"
log "    Salida  : ${OUT}.log"

# --- Generar script Tcl para OpenROAD -----------------------------------------
# Cada paso lleva un puts con marca de tiempo para seguir el progreso.
TCL="$REPO_DIR/logs/power_est.tcl"
mkdir -p "$(dirname "$TCL")"
{
    echo 'proc step {msg} { puts "\[STA\] [clock format [clock seconds] -format %H:%M:%S] $msg"; flush stdout }'
    for i in "${!LIBS[@]}"; do
        echo "step \"read_liberty ${LIBS[$i]}\""
        echo "read_liberty ${LIBS[$i]}"
    done
    echo "step \"read_verilog $NETLIST\""
    echo "read_verilog $NETLIST"
    if [ -n "$TOP" ]; then
        echo "step \"link_design $TOP\""
        echo "link_design $TOP"
    else
        echo "step \"link_design (auto-top)\""
        echo "link_design"
    fi
    if [ -n "$SDC" ]; then
        echo "step \"read_sdc $SDC\""
        echo "read_sdc $SDC"
    fi
    if [ -n "$VCD" ]; then
        if [ -n "$SCOPE" ]; then
            echo "step \"read_vcd -scope $SCOPE (puede tardar si el VCD es grande)\""
            echo "read_vcd -scope $SCOPE $VCD"
        else
            echo "step \"read_vcd (puede tardar si el VCD es grande)\""
            echo "read_vcd $VCD"
        fi
        echo "step \"report_activity_annotation\""
        echo "report_activity_annotation"
    else
        echo 'step "sin VCD: se usara actividad por defecto (toggle 0.1 en entradas)"'
    fi
    echo 'step "report_power"'
    echo "report_power"
} > "$TCL"
log "    Tcl     : $TCL"

step "Ejecutando OpenROAD/OpenSTA (lectura de VCD grande: puede tardar varios minutos)"
run "openroad power estimation" "$OPENROAD" -no_init -exit "$TCL"

step "Resumen"
log "    Reporte completo: ${OUT}.log (y $LOG_FILE)"
grep -E "Group Internal|Chip area|No. of|Total Power|Power Group" "${OUT}.log" 2>/dev/null | head -10 | tee -a "$LOG_FILE" || true

log "=== estimate_power completado ==="
