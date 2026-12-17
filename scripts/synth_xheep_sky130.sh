#!/usr/bin/env bash
# =============================================================================
# synth_xheep_sky130.sh
#
# Sintesis completa del SoC X-HEEP para ASIC SkyWater 130nm usando el flujo
# oficial de X-HEEP (FuseSOC + edalize + Yosys/OpenROAD).
#
# Pasos:
#   1. Verifica los parches necesarios sobre el arbol vendor de X-HEEP
#      (ver seccion "Problemas conocidos" del informe).
#   2. Comprueba/crea el entorno virtual de Python de X-HEEP (fusesoc, edalize).
#   3. Crea el enlace simbolico  x-heep/flow/OpenROAD-flow-scripts ->  <ORFS>
#      que espera el archivo core-v-mini-mcu.core (flow_path OpenROAD).
#   4. Ejecuta  make openroad-sky130  (target asic_yosys_synthesis con
#      --flag=use_sky130):
#        - anade hw/asic/sky130/sram_wrapper.sv (rtl-sky130),
#        - copia la .lib del macro SRAM a build/.../lib/ (lib-sky130),
#        - usa hw/asic/sky130/config.mk (PLATFORM=sky130hd) y constraint.sdc,
#        - lanza el target 'synth' de OpenROAD-flow-scripts (Yosys + OpenSTA).
#
# NOTA: el target del Makefile de X-HEEP hace temporalmente
#       git checkout + sed sobre hw/vendor/pulp_platform/common_cells (elimina
#       atributos que Yosys no parsea) y los restaura al final.
#
# Salida (aprox.):
#   build/openhwgroup.org_systems_core-v-mini-mcu_*/results/synthesis/
#       - xheep_synth.v  (netlist a nivel de puertas)
#       - informes de area/timing (reports/)
#
# Uso:
#   ./synth_xheep_sky130.sh [RUTA_XHEEP]
#
# Rutas resueltas por scripts/lib/flow_env.sh (XHEEP_DIR, ORFS_DIR) o por las
# variables de entorno XHEEP_DIR / ORFS_DIR.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/synth_xheep_sky130.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"
# shellcheck source=lib/flow_env.sh
source "$SCRIPT_DIR/lib/flow_env.sh"

XHEEP_DIR="${1:-${XHEEP_DIR:-}}"
ORFS="${ORFS:-${ORFS_DIR:-}}"

set_steps 5

step "Verificando rutas"
if [[ -z "$XHEEP_DIR" || -z "$ORFS" ]]; then
    log "ERROR: faltan rutas del flujo."
    [[ -z "$XHEEP_DIR" ]] && log "       Exporta XHEEP_DIR=<ruta del checkout de x-heep> o pasala como argumento."
    [[ -z "$ORFS" ]]      && log "       Exporta ORFS_DIR=<ruta de OpenROAD-flow-scripts>."
    exit 1
fi
[ -d "$XHEEP_DIR" ]    || { log "ERROR: no existe X-HEEP en: $XHEEP_DIR"; exit 1; }
[ -d "$ORFS/flow" ]    || { log "ERROR: no existe OpenROAD-flow-scripts en: $ORFS"; exit 1; }
log "    X-HEEP: $XHEEP_DIR"
log "    ORFS  : $ORFS"

step "Verificando parches necesarios en el arbol vendor de X-HEEP"
PATCH_OK=1
# (a) Celdas de reloj de simulación usadas por rtl-sky130
for f in hw/vendor/openhwgroup/cv32e20/bhv/cve2_sim_clock_gate.sv \
         hw/vendor/openhwgroup/cv32e40p/bhv/cv32e40p_sim_clock_gate.sv; do
    if [ -f "$XHEEP_DIR/$f" ]; then log "    OK: $f"; else
        log "    FALTA: $f (descargar del upstream; ver informe seccion 8)"; PATCH_OK=0; fi
done
# (b) axi_pkg.sv: declaracion de funciones en una sola linea + typedef SU global
if grep -q "typedef shortint unsigned SU;" "$XHEEP_DIR/hw/vendor/pulp_platform/axi/src/axi_pkg.sv" 2>/dev/null; then
    log "    OK: axi_pkg.sv parcheado (typedef SU global)"
else
    log "    FALTA: parche de axi_pkg.sv (ver informe seccion 8)"; PATCH_OK=0
fi
# (c) axi_cdc.sv: sin atributos (* async *)
if grep -q "(\* async \*)" "$XHEEP_DIR/hw/vendor/pulp_platform/axi/src/axi_cdc.sv" 2>/dev/null; then
    log "    FALTA: atributos (* async *) en axi_cdc.sv (ver informe seccion 8)"; PATCH_OK=0
else
    log "    OK: axi_cdc.sv sin atributos (* async *)"
fi
# (d) sram_wrapper ASIC con puertos de power manager y spare_wen0
if grep -q "pwrgate_ack_no" "$XHEEP_DIR/hw/asic/sky130/sram_wrapper.sv" 2>/dev/null; then
    log "    OK: sram_wrapper.sv con puertos pwrgate"
else
    log "    FALTA: puertos pwrgate en sram_wrapper.sv (ejecuta integrar_sram_xheep.sh)"; PATCH_OK=0
fi
if [ "$PATCH_OK" -eq 0 ]; then
    log "ERROR: faltan parches en el arbol de X-HEEP; la sintesis fallara."
    log "       Aplica los parches de la seccion 8 del informe y reintenta."
    exit 1
fi

cd "$XHEEP_DIR"

step "Entorno virtual de X-HEEP (fusesoc + edalize)"
if [ -x .venv/bin/fusesoc ]; then
    log "    OK: .venv/bin/fusesoc existe ($(.venv/bin/fusesoc --version 2>/dev/null | head -1))"
else
    log "    Creando venv de X-HEEP (requiere red)..."
    run "make venv de X-HEEP" env PY=python3 make venv
fi

step "Enlace simbolico a OpenROAD-flow-scripts"
mkdir -p flow
if [ -e flow/OpenROAD-flow-scripts ]; then
    log "    OK: flow/OpenROAD-flow-scripts existe"
else
    ln -s "$ORFS" flow/OpenROAD-flow-scripts
    log "    Creado: flow/OpenROAD-flow-scripts -> $ORFS"
fi

step "Sintesis completa (make openroad-sky130) — proceso largo"
run "make openroad-sky130 (fusesoc+sv2v+yosys)" make openroad-sky130

step "Buscando netlist y reports"
find build -path "*results/synthesis*" -name "*.v" 2>/dev/null | head -5 | tee -a "$LOG_FILE" || true
find build -path "*reports*" -name "*.log" 2>/dev/null | head -5 | tee -a "$LOG_FILE" || true

log "=== synth_xheep_sky130 completado ==="
