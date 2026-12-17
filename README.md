# SRAM 4 KiB para X-HEEP en SkyWater 130 nm (OpenRAM)

Repositorio con el flujo completo para **generar, integrar y estimar la potencia de la
memoria SRAM del SoC RISC-V [X-HEEP](https://github.com/pulp-platform/x-heep)** en el PDK
público **SkyWater 130 nm**, usando **OpenRAM** para la síntesis del macro y
**Yosys/OpenROAD (OpenSTA)** para la estimación de potencia.

El documento de referencia con el análisis completo (inventario de memorias del chip,
decisiones de flujo, problemas_known y limitaciones) está en [`docs/INFORME.md`](docs/INFORME.md).

## Estructura

```
├── docs/INFORME.md        # informe técnico completo
├── configs/openram/       # configuraciones de OpenRAM (macro SRAM 4 KiB, 1024x32, 1rw, write-8)
├── scripts/               # flujo (generar -> integrar -> sintetizar -> estimar potencia)
│   └── lib/               # flow_env.sh (rutas portables) y lib_log.sh (logging/heartbeat)
├── results/               # artefactos generados (no versionados)
└── logs/                  # logs de ejecución (no versionados)
```

## Requisitos

- Linux; Python >= 3.10 con `python3-venv`.
- Herramientas externas (rutas resueltas automáticamente por `scripts/lib/flow_env.sh`,
  o fíjalas con variables de entorno):
  - **OpenRAM** (`OPENRAM_DIR`) — https://github.com/VLSIDA/OpenRAM
  - **PDK sky130** (`PDK_ROOT`, con `sky130A/libs.tech`)
  - **sky130_fd_bd_sram** (`BD_SRAM_DIR`) — celdas duras del PDK (fork que espera el
    tech sky130 de OpenRAM): `git clone https://github.com/vlsida/sky130_fd_bd_sram`
  - **x-heep** (`XHEEP_DIR`) para integración/síntesis del chip
  - **OpenROAD-flow-scripts** (`ORFS_DIR`) para síntesis/STA/potencia
  - Fase analítica de OpenRAM: solo Python (numpy/scipy/scikit-learn — los instala
    `scripts/setup_venv.sh`).
  - Fase completa (`--complete`): `ngspice`, `magic` (>= 8.3.685 compilado desde fuente
    o conda; el binario de Ubuntu puede estar roto por Tcl) y `netgen`. Ver INFORME §8.7.

## Uso rápido

```bash
# 0) Entorno virtual de Python del flujo (numpy/scipy/scikit-learn/matplotlib)
./scripts/setup_venv.sh

# 1) Generar el macro SRAM de 4 KiB (fase analítica, ~8 min, sin sudo)
./scripts/generar_sram_openram.sh
#    fase completa (characterización SPICE + DRC/LVS):  ./scripts/generar_sram_openram.sh --complete

# 2) Integrar el macro en X-HEEP (lib + modelo Verilog + parche del wrapper)
./scripts/integrar_sram_xheep.sh

# 3) Sintetizar (chip completo o solo el subsistema de memoria)
./scripts/synth_xheep_sky130.sh        # FuseSOC + Yosys/OpenROAD
./scripts/synth_memory_sky130.sh       # alternativa rápida (solo memoria)

# 4) Simular la app y estimar potencia con actividad real (VCD de Verilator)
./scripts/estimate_power.sh -n results/synth_memory/memory_subsystem_netlist.v \
    -l "$ORFS/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib" \
    -l results/sky130_sram_4kbyte_1rw_32x1024_8/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib \
    -t memory_subsystem -v waveform.vcd \
    -S TOP/testharness/x_heep_system_i/core_v_mini_mcu_i/memory_subsystem_i \
    -o power_memory
```

Todos los scripts son **portables** (resuelven rutas por entorno/autodetección), **verbosos**
(pasos numerados, heartbeat cada 60 s, logs en `logs/`) y **seguros de interrumpir**
(Ctrl+C / `kill` / `kill -9` no dejan procesos ni mensajes residuales; ver INFORME §8.10).

## Notas

- El macro generado (`results/sky130_sram_4kbyte_1rw_32x1024_8/`) es la entrada de los
  pasos de integración y síntesis; es regenerable, por eso `results/` y `logs/` no se
  versionan.
- X-HEEP usa 4 bancos de 32 KiB = 32 macros de 4 KiB (ver INFORME §2).
