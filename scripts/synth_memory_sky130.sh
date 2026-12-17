#!/usr/bin/env bash
# =============================================================================
# synth_memory_sky130.sh
#
# Sintetiza (con Yosys) el subsistema de memoria de X-HEEP para sky130:
#   memory_subsystem (4 bancos) + sram_wrapper + 32 macros
#   sky130_sram_4kbyte_1rw_32x1024_8 (blackbox; su modelo electrico viene de
#   la .lib generada con OpenRAM).
#
# Esto permite estimar la potencia de la memoria (macros + logica de banco)
# con OpenROAD/OpenSTA anotando la actividad de una simulacion Verilator
# (ver estimate_power.sh).
#
# Salida:
#   <SALIDA>/memory_synth.sv              Verilog convertido por sv2v
#   <SALIDA>/memory_subsystem_netlist.v   netlist a nivel de puertas
#   <SALIDA>/yosys.log                    log con estadisticas de area
#
# Uso:
#   ./synth_memory_sky130.sh [DIR_SALIDA]
#
# Rutas resueltas por scripts/lib/flow_env.sh (XHEEP_DIR, ORFS_DIR) o por las
# variables de entorno XHEEP_DIR / ORFS_DIR.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/synth_memory_sky130.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"
# shellcheck source=lib/flow_env.sh
source "$SCRIPT_DIR/lib/flow_env.sh"

OUT_DIR="${1:-$REPO_DIR/results/synth_memory}"
XHEEP="${XHEEP:-${XHEEP_DIR:-}}"
ORFS="${ORFS:-${ORFS_DIR:-}}"
SKY130_LIB="$ORFS/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
SRAM_LIB="$XHEEP/hw/asic/sky130/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib"

if [[ -z "$XHEEP" || -z "$ORFS" ]]; then
    log "ERROR: faltan rutas del flujo."
    [[ -z "$XHEEP" ]] && log "       Exporta XHEEP_DIR=<ruta del checkout de x-heep>."
    [[ -z "$ORFS" ]]  && log "       Exporta ORFS_DIR=<ruta de OpenROAD-flow-scripts>."
    exit 1
fi

mkdir -p "$OUT_DIR"
set_steps 4

# --- Lista de archivos (paquetes primero) -------------------------------------
FILES=(
  "$XHEEP/hw/core-v-mini-mcu/include/addr_map_rule_pkg.sv"
  "$XHEEP/hw/core-v-mini-mcu/include/power_manager_pkg.sv"
  "$XHEEP/hw/core-v-mini-mcu/include/xheep_obi_pkg.sv"
  "$XHEEP/hw/core-v-mini-mcu/include/core_v_mini_mcu_pkg.sv"
  "$XHEEP/hw/vendor/pulp_platform/tech_cells_generic/src/rtl/tc_clk.sv"
  "$XHEEP/hw/core-v-mini-mcu/memory_subsystem.sv"
  "$XHEEP/hw/asic/sky130/sram_wrapper.sv"
)

step "Verificando entradas"
for f in "${FILES[@]}"; do
  [ -f "$f" ] || { log "ERROR: falta el archivo $f" >&2; exit 1; }
done
[ -f "$SKY130_LIB" ] || { log "ERROR: falta la lib estandar: $SKY130_LIB"; exit 1; }
[ -f "$SRAM_LIB" ]   || { log "ERROR: falta la lib del macro SRAM (ejecuta integrar_sram_xheep.sh): $SRAM_LIB"; exit 1; }
command -v sv2v  >/dev/null || { log "ERROR: sv2v no esta en el PATH"; exit 1; }
command -v yosys >/dev/null || { log "ERROR: yosys no esta en el PATH"; exit 1; }
log "    ${#FILES[@]} archivos RTL, lib estandar y lib SRAM encontrados."
log "    sv2v : $(command -v sv2v)"
log "    yosys: $(command -v yosys)"

# --- Conversion SystemVerilog -> Verilog con sv2v ------------------------------
step "Convirtiendo SystemVerilog a Verilog con sv2v"
t0=$(date +%s)
log "---- Ejecutando: sv2v --exclude=assert --define=SYNTHESIS=1 (${#FILES[@]} archivos)"
sv2v --exclude=assert --define=SYNTHESIS=1 "${FILES[@]}" > "$OUT_DIR/memory_synth.sv" 2>> "$LOG_FILE"
log "---- Fin sv2v (duración $(( $(date +%s) - t0 ))s)"
log "    -> $OUT_DIR/memory_synth.sv ($(wc -l < "$OUT_DIR/memory_synth.sv") lineas)"

# --- Sintesis con Yosys ---------------------------------------------------------
# Los macros SRAM (sky130_sram_*) no se pasan a Yosys: se tratan como blackbox
# automaticamente; su modelo electrico/timing lo da la .lib en OpenSTA.
step "Sintetizando memory_subsystem con Yosys (abc + dfflibmap sky130hd)"
cat > "$OUT_DIR/run_yosys.sh" << EOF
#!/usr/bin/env bash
set -o pipefail
yosys -p "
read_verilog $OUT_DIR/memory_synth.sv
chparam -set NUM_BANKS 4 memory_subsystem
hierarchy -top memory_subsystem
proc; opt; memory_map; opt; techmap; opt;
dfflibmap -liberty $SKY130_LIB
abc -liberty $SKY130_LIB -D 17400
splitnets; opt; clean;
write_verilog -noattr $OUT_DIR/memory_subsystem_netlist.v
stat -liberty $SKY130_LIB
" 2>&1 | tee "$OUT_DIR/yosys.log"
EOF
chmod +x "$OUT_DIR/run_yosys.sh"
run "yosys synth memory_subsystem" "$OUT_DIR/run_yosys.sh"

step "Resumen de resultados"
log "    Netlist: $OUT_DIR/memory_subsystem_netlist.v ($(wc -l < "$OUT_DIR/memory_subsystem_netlist.v") lineas)"
log "    Instancias de macro SRAM en el netlist: $(grep -c 'sky130_sram_4kbyte_1rw_32x1024_8' "$OUT_DIR/memory_subsystem_netlist.v" || true)"
log "--- Estadisticas (Yosys stat) ---"
sed -n '/Printing statistics/,/^$/p' "$OUT_DIR/yosys.log" 2>/dev/null | head -30 | tee -a "$LOG_FILE" || true

log "=== synth_memory_sky130 completado ==="
