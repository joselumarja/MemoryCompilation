# Informe: Síntesis de memorias SRAM de X-HEEP en SkyWater 130 nm con OpenRAM y estimación de potencia

**Fecha:** 16/12/2026
**Proyecto:** X-HEEP (RISC-V microcontroller, EPFL/ESL) → implementación ASIC en SkyWater 130 nm
**Objetivo:** Determinar el tamaño de las memorias a sintetizar, generarlas íntegramente con
OpenRAM + PDK SkyWater 130, integrarlas en el flujo ASIC de X-HEEP y estimar potencia/consumo
para una aplicación predeterminada.

---

## 1. Resumen ejecutivo

| Concepto | Valor |
|---|---|
| Memoria principal del chip | **4 bancos × 32 KiB = 128 KiB SRAM (1 Mbit)** |
| Macros requeridos | **32 × `sky130_sram_4kbyte_1rw_32x1024_8`** (4 KiB cada uno: 1024×32 b, escritura por byte) |
| Organización | Cada banco de 32 KiB = 8 macros de 4 KiB (decodificación de 3 bits de chip-select en `sram_wrapper.sv`) |
| Boot ROM | 53 palabras × 32 bits (212 B) — lógica combinacional, **no** requiere macro |
| Debug ROM | 20 palabras × 64 bits — lógica combinacional, **no** requiere macro |
| Resto de memorias | Periféricos: sólo registros/FIFOs (celdas estándar, sin macros) |
| Generador | OpenRAM 1.2.50 (`../OpenRAM`) + PDK `sky130_fd_bd_sram` |
| Flujo de síntesis del chip | FuseSOC + edalize + Yosys 0.68 + OpenROAD 26Q4, plataforma ORFS `sky130hd` |
| Estimación de potencia | OpenROAD/OpenSTA `report_power` con actividad de simulación Verilator (VCD) |
| Estado del entorno | **Macro SRAM de 4 KiB generado y validado** (sección 4.4) e integrado en X-HEEP (sección 4.5); venv de X-HEEP creado; herramientas de síntesis instaladas |

**Conclusión principal:** la única memoria que requiere síntesis dedicada (macro) es la SRAM de
128 KiB, implementada como 32 instancias del macro de 4 KiB ya parametrizado en OpenRAM
(`macros/sram_configs/sky130_sram_4kbyte_1rw_32x1024_8.py`). Con las correcciones documentadas
en la sección 4.1 (preparación de librerías del PDK), el macro se genera con el flujo
open-source completo: Verilog, Liberty, LEF y GDS.

---

## 2. Análisis del chip X-HEEP e inventario de memorias

### 2.1 Configuración analizada (por defecto)

Repositorio: `../x-heep` (commit `28e57df`). Configuración por defecto: `configs/general.py`
(`X_HEEP_CFG ?= configs/general.py` en el Makefile):

- **CPU:** CV32E20 (RISC-V RV32IMC + Zicsr), 2 etapas de pipeline, sin memoria SRAM interna.
- **Bus:** topología NtoM (`system.set_bus_type(BusType.NtoM)`).
- **SRAM:** `memory_ss.add_ram_banks([32] * 4)` → 4 bancos continuos de 32 KiB.
- **Secciones linker:** `code` en 0x00000000 (0xE800 = 58 KiB) y `data` desde 0x0000E800.
- **Periféricos:** SOC_ctrl, Bootrom, SPI flash, controlador W25Q128JW (caché en registros),
  DMA (4 canales), power manager, timers, PLIC, GPIO, I2C, SPI, I2S, UART, PDM2PCM, etc.
  Todos usan registros mapeados (celdas estándar), sin macros de memoria.

### 2.2 Inventario completo de memorias

| Memoria | Tamaño | Implementación ASIC | ¿Macro OpenRAM? |
|---|---|---|---|
| SRAM bancos 0–3 | 4 × 32 KiB = **128 KiB** | 32 × macro `sky130_sram_4kbyte_1rw_32x1024_8` | **Sí** |
| Boot ROM (`hw/ip/boot_rom`) | 53 × 32 b = 212 B | Lógica combinacional (`assign mem = {...}`) → celdas estándar | No |
| Debug ROM (`riscv_dbg`) | 20 × 64 b = 160 B | Lógica combinacional | No |
| Registros de periféricos | — | Flops (celdas estándar) | No |
| FIFOs DMA/periféricos | — | Flops (celdas estándar) | No |
| Flash externa W25Q128 | 16 MiB | **Fuera del chip** | No |

**Total de memoria sintetizable con macros: 128 KiB (1 Mbit), en 32 macros de 4 KiB.**

### 2.3 Estructura de la SRAM (`hw/core-v-mini-mcu/memory_subsystem.sv`)

El subsistema de memoria instancia 4 × `sram_wrapper` con `NumWords=8192, DataWidth=32`:

```systemverilog
sram_wrapper #(.NumWords(8192), .DataWidth(32)) ram0_i (...);  // x4 (ram0..ram3)
```

Cada `sram_wrapper` (`hw/asic/sky130/sram_wrapper.sv`) divide el banco de 32 KiB en
**8 macros de 4 KiB** usando los 3 bits altos de dirección como chip-select:

```systemverilog
cs[addr_i[AddrWidth-1:AddrWidth-3]] = 1'b1;    // 8 selects
sky130_sram_4kbyte_1rw_32x1024_8 cut0_i (...); // x8 por banco
```

### 2.4 Interfaz del macro requerido

Del `sram_wrapper.sv` y de la `.lib` de referencia se deduce la interfaz exacta:

| Puerto | Dirección | Ancho | Descripción |
|---|---|---|---|
| `clk0` | input | 1 | Reloj |
| `csb0` | input | 1 | Chip select, activo en bajo |
| `web0` | input | 1 | Write enable, activo en bajo |
| `wmask0` | input | 4 | Máscaras de escritura por byte |
| `addr0` | input | 10 | Dirección de palabra (1024 profundidades) |
| `din0` | input | 33 | Datos de escritura (`{1'b0, wdata}` — bit spare) |
| `dout0` | output | 33 | Datos de lectura (`{spare, rdata}`) |
| `spare_wen0` | input | 1 | Write enable del bit spare (modelos OpenRAM actuales) |
| `vccd1`/`vssd1` | inout | — | Alimentación (1.8 V nominal) |

> **Nota importante:** los modelos Verilog/Liberty generados por OpenRAM 1.2.x tienen
> `din0`/`dout0` de **33 bits** y el puerto `spare_wen0`, exactamente como el wrapper espera.
> La `.lib` que trae el repo de X-HEEP (`din0[31:0]`, sin `spare_wen0`, `addr0[10:0]`) fue
> generada con una versión más antigua de OpenRAM y **debe sustituirse** por la generada
> (script `integrar_sram_xheep.sh`, sección 4.5).

### 2.5 Datos de referencia de la `.lib` actual (`hw/asic/sky130/`)

`sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib` (esquina TT, 1.8 V, 25 °C):

- **Area:** 284 373 µm² ≈ **0.284 mm² por macro** → 32 macros ≈ **9.1 mm² sólo de SRAM**
- **Fuga (leakage):** 0.033871 en la unidad de la lib (`leakage_power_unit: 1mW`) ≈
  **33.9 µW por macro** → ≈ **1.08 mW** de fuga estática total (TT/25 °C)
- `delay_model: table_lookup` (characterización SPICE real)

Estos valores sirven como referencia para validar las macros generadas (sección 4.4).

### 2.6 Frecuencia objetivo

`hw/asic/sky130/constraint.sdc`: `clk_period = 17.4 ns` → **≈ 57.5 MHz** (TT/1.8 V/25 °C, sky130hd).

---

## 3. Entorno de herramientas (estado en esta máquina)

### 3.1 Herramientas ya instaladas

| Herramienta | Ruta | Versión/Notas |
|---|---|---|
| OpenRAM | `../OpenRAM` | v1.2.50 (incluye soporte sky130) |
| PDK OpenRAM | `/home/joselu/tools/openram-pdk` | `sky130A`, `sky130B` (open_pdks), `sky130_fd_bd_sram`, `skywater-pdk` |
| PDK repo (referencia usuario) | `../skywater130` | Contiene `sky130/` (pcells, circuits, routing de OpenRAM) |
| Yosys | `.../OpenROAD-flow-scripts/tools/install/yosys/bin` | 0.68+ |
| OpenROAD (incl. OpenSTA) | `.../OpenROAD-flow-scripts/tools/install/OpenROAD/bin` | 26Q4-30 |
| Plataforma ORFS sky130hd | `.../flow/platforms/sky130hd` | lib `sky130_fd_sc_hd__tt_025C_1v80.lib`, LEF, GDS |
| Plataforma ORFS sky130ram | `.../flow/platforms/sky130ram` | Macros OpenRAM de referencia (1rw1r) |
| Verilator | `/home/joselu/tools/verilator/bin` | Simulación |
| sv2v | `/home/joselu/tools/flow/sv2v/bin` | Conversión SV→Verilog (en PATH) |
| Toolchain RISC-V | `/home/joselu/tools/risc-v` (`riscv32-corev-elf`) | `RISCV_XHEEP` ya exportada |
| fst2vcd / gtkwave | `/usr/bin` | Conversión FST→VCD para OpenSTA |
| KLayout | `/home/joselu/tools/flow/klayout` | Visualización GDS |
| venv X-HEEP | `../x-heep/.venv` | **Creado durante este trabajo** (fusesoc 0.2.dev3, edalize fork x-heep) |

### 3.2 Herramientas faltantes (requieren `sudo`; sólo para la fase 2 completa)

| Herramienta | Uso | Instalación |
|---|---|---|
| `magic` 8.3.x | DRC/LVS y extracción en OpenRAM | `sudo apt-get install -y magic` |
| `ngspice` 36 | Characterización de timings/potencia del macro | `sudo apt-get install -y ngspice` |
| `netgen` | Comparación LVS | `sudo apt-get install -y netgen` (o compilar) |

Alternativa sin sudo: imagen Docker de OpenRAM (`../OpenRAM/docker/Dockerfile`), que incluye
magic, ngspice, netgen y klayout.

### 3.3 Variables de entorno clave

```bash
export OPENRAM_HOME=/home/joselu/Universidad/Doctorado/OpenRAM/compiler
export OPENRAM_TECH=/home/joselu/Universidad/Doctorado/OpenRAM/technology
export PDK_ROOT=/home/joselu/tools/openram-pdk          # contiene sky130A/libs.tech
# OpenROAD/yosys/sv2v/verilator ya están en el PATH del usuario
export OPENROAD=/home/joselu/tools/flow/OpenROAD-flow-scripts/tools/install/OpenROAD/bin/openroad
```

---

## 4. Generación de la SRAM con OpenRAM

### 4.1 Problemas encontrados y correcciones aplicadas (estado de la máquina)

El soporte sky130 de OpenRAM **no funciona "out-of-the-box"** con los repos disponibles aquí.
Se detectaron y corrigieron los siguientes puntos (todo quedan reflejados en el script
`scripts/setup_openram_sky130_libs.py`, idempotente):

1. **Celdas duras del PDK ausentes.** El tech file sky130 de OpenRAM (`tech_cypress_cell.py`)
   referencia las celdas `sky130_fd_bd_sram__*` (bitcell, replica, dummy, colend/rowend,
   corners, wlstraps, DFF, decoders NAND, sense amp, write driver). Esas celdas están en el PDK
   `/home/joselu/tools/openram-pdk/sky130_fd_bd_sram/cells/`, pero OpenRAM las busca en
   `technology/sky130/{sp_lib,gds_lib,lvs_lib}/`. El script copia las 29 celdas necesarias.

2. **Orden de pines Spice.** Varias celdas del PDK declaran los pines del `.subckt` en un orden
   distinto al que espera OpenRAM (p. ej. `sram_sp_colend`: PDK `bl vdd gnd br gate vpb vnb` vs
   esperado `bl br vdd gnd vpb vnb gate`). OpenRAM exige coincidencia exacta. El script
   **reescribe la línea `.subckt`** con el orden esperado; los dispositivos internos se refieren
   a los pines por nombre, así que el cambio es eléctricamente neutro y no afecta al mapeo GDS
   (que se hace por nombre de pin).

3. **Bootstrap de Nix.** OpenRAM intenta inicializar su toolchain con Nix y aborta (el socket del
   daemon no es accesible). Patch: `compiler/options.py` → `use_nix = False`.

4. **Dummy bitcells con nombre inexistente.** `sky130_dummy_bitcell.py` referencia
   `..._opt1_noblcon` / `..._opt1a_noblcon`, que no existen en el PDK local; sus equivalentes son
   `..._opt1_dummy` / `..._opt1a_dummy` (mismos pines). Patch aplicado al módulo.

5. **Dependencias Python.** Faltaban `scikit-learn`/`scipy` actualizados (numpy 2.x). Instalados
   con `pip3 install --user numpy scipy scikit-learn`.

> **Validación realizada:** con estas correcciones, OpenRAM generó correctamente un SRAM de
> prueba (16×32 b) en ~57 s y después el **macro real de 4 KiB (1024×32) en 449.7 s** con
> modelo analítico y sin DRC/LVS, produciendo `.v`, `.lib`, `.lef`, `.gds`, `.sp` y datasheet
> HTML (ver sección 4.4). La interfaz del modelo generado (din0/dout0 de 33 bits, `spare_wen0`)
> coincide con la que espera `sram_wrapper.sv` de X-HEEP.
> El macro ya está **integrado** en `../x-heep/hw/asic/sky130/` (sección 4.5).

### 4.2 Configuración del macro

Archivo: `configs/openram/sky130_sram_4kbyte_1rw_32x1024_8_xheep.py`

| Parámetro | Valor | Motivo |
|---|---|---|
| `word_size` | 32 | Bus de datos de X-HEEP |
| `num_words` | 1024 | 4 KiB por macro (8 macros/banco × 4 bancos) |
| `write_size` | 8 | Escritura por byte (`wmask0[3:0]`) |
| `num_rw_ports` | 1 | Puerto único R/W (igual que el macro de referencia) |
| `num_spare_rows/cols` | 1 | Redundancia (igual que config original) |
| `nominal_corner_only` | True | Sólo esquina TT/1.8 V/25 °C (igual que la .lib de referencia) |
| `route_supplies` | "ring" | Anillo de alimentación |
| `output_name` | `sky130_sram_4kbyte_1rw_32x1024_8` | **Debe coincidir con el nombre instanciado en `sram_wrapper.sv`** |

> **Ojo con el nombre:** el config original de OpenRAM/ORFS calcula `human_byte_size="4kbytes"`
> (con 's'), lo que produciría `sky130_sram_4kbytes_...`, mientras que el wrapper de X-HEEP
> instancia `sky130_sram_4kbyte_...` (sin 's'). Por eso el `output_name` se fija explícitamente.

### 4.3 Comandos de generación

**Fase 1 — analítica (sin magic/ngspice, sin sudo):**

```bash
cd /home/joselu/Universidad/Doctorado/mem_compilation
./scripts/generar_sram_openram.sh
```

El script:
1. exporta `OPENRAM_HOME`, `OPENRAM_TECH`, `PDK_ROOT`;
2. ejecuta `setup_openram_sky130_libs.py` (prepara librerías + patches);
3. lanza `python3 sram_compiler.py configs/openram/sky130_sram_4kbyte_1rw_32x1024_8_xheep.py`;
4. deja la salida en `results/sky130_sram_4kbyte_1rw_32x1024_8/`.

**Fase 2 — characterización completa (requiere magic + ngspice + netgen):**

```bash
sudo apt-get install -y magic ngspice netgen     # si no están instalados
./scripts/generar_sram_openram.sh --complete
```

Con `--complete` se añade `-c` (characterización SPICE en lugar de modelo analítico) y
`OPENRAM_XHEEP_LVSDRC=1` (verificaciones DRC/LVS con magic/netgen). La `.lib` resultante
tiene timings/potencia medidos en SPICE, comparables con la de referencia del repo.

### 4.4 Salidas esperadas

En `results/sky130_sram_4kbyte_1rw_32x1024_8/`:

| Archivo | Uso |
|---|---|
| `sky130_sram_4kbyte_1rw_32x1024_8.v` | Modelo Verilog (simulación; y blackbox para Yosys) |
| `sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib` | Liberty para síntesis/STA/potencia |
| `sky130_sram_4kbyte_1rw_32x1024_8.lef` | LEF para P&R (OpenROAD) |
| `sky130_sram_4kbyte_1rw_32x1024_8.gds` | GDS del layout (tapeout/DRC) |
| `sky130_sram_4kbyte_1rw_32x1024_8.sp` / `.lvs.sp` | Netlists Spice (simulación/LVS) |
| `sky130_sram_4kbyte_1rw_32x1024_8.html` | Datasheet del macro (área, timings, potencia) |

**Resultado real de la generación (ejecutada el 16/12/2026, 449.7 s):**

| Característica | Macro generado | Referencia del repo X-HEEP | Desviación |
|---|---|---|---|
| Área | 284 234 µm² | 284 373 µm² | −0.05 % |
| Fuga (TT/1.8 V/25 °C) | 0.033871 (mW) | 0.033871 (mW) | idéntica |
| Puerto `din0`/`dout0` | [32:0] (33 b) | [31:0] (32 b) | el generado casa mejor con el wrapper (`{1'b0,wdata}`) |
| Puerto `addr0` | [10:0] | [10:0] | idéntico |
| `spare_wen0` | presente | ausente | el wrapper requiere parche (ya aplicado) |
| Nombre del módulo | `sky130_sram_4kbyte_1rw_32x1024_8` | ídem | coincide con `sram_wrapper.sv` |
| Timing lectura (dout0, TT) | ~0.41–0.55 ns (según slew/carga) | table_lookup | coherente |
| `words_per_row` | 8 | — | — |

La coincidencia del área y la fuga con la `.lib` de referencia confirma que se está generando
el mismo macro (mismas celdas del PDK, misma configuración).

Comandos para revisión manual:

```bash
grep -m1 "area"  results/sky130_sram_4kbyte_1rw_32x1024_8/*_TT_1p8V_25C.lib
grep -A1 "leakage_power ()" results/sky130_sram_4kbyte_1rw_32x1024_8/*_TT_1p8V_25C.lib
grep -c "pin(" results/sky130_sram_4kbyte_1rw_32x1024_8/*_TT_1p8V_25C.lib
grep "module" results/sky130_sram_4kbyte_1rw_32x1024_8/*.v
```

### 4.5 Integración en X-HEEP

```bash
./scripts/integrar_sram_xheep.sh
```

El script:
1. hace backup de los archivos sustituidos (`*.bak_<fecha>`);
2. copia la `.lib` generada a `x-heep/hw/asic/sky130/` (reemplaza la de referencia);
3. copia el modelo `.v`, `.lef` y `.gds` a `x-heep/hw/asic/sky130/`;
4. parchea `sram_wrapper.sv` para conectar `spare_wen0` a `1'b0` (los modelos OpenRAM
   actuales incluyen ese puerto; el wrapper lo tenía comentado).

---

## 5. Síntesis del chip completo (Yosys + OpenROAD)

### 5.1 Flujo oficial de X-HEEP

El Makefile de X-HEEP define el target `openroad-sky130`:

```make
openroad-sky130:
	git checkout hw/vendor/pulp_platform/common_cells/*
	sed -i 's/(\*[^\n]*\*)//g' hw/vendor/pulp_platform/common_cells/src/*.sv
	$(FUSESOC) ... --target=asic_yosys_synthesis --flag=use_sky130 openhwgroup.org:systems:core-v-mini-mcu ...
	git checkout hw/vendor/pulp_platform/common_cells/*
```

El target FuseSOC `asic_yosys_synthesis` (en `core-v-mini-mcu.core`):
- añade el fileset `rtl-sky130` (`hw/asic/sky130/sram_wrapper.sv` + celdas de reloj de simulación);
- añade `lib-sky130`: copia `hw/asic/sky130/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib`
  a `build/.../lib/` (lo recoge `ADDITIONAL_LIBS` de `hw/asic/sky130/config.mk`);
- usa `hw/asic/sky130/config.mk` (`PLATFORM = sky130hd`) y `constraint.sdc`;
- ejecuta el target `synth` de OpenROAD-flow-scripts (Yosys + OpenSTA) mediante edalize.

> El macro SRAM **no necesita modelo Verilog para la síntesis**: Yosys lo trata como *blackbox*
> (los puertos se infieren de las conexiones) y OpenSTA usa la `.lib` para timing/potencia.
> Para P&R completo haría falta además el LEF del macro (`ADDITIONAL_LEFS` en config.mk).

### 5.2 Pasos (script `scripts/synth_xheep_sky130.sh`)

```bash
cd /home/joselu/Universidad/Doctorado/mem_compilation
./scripts/synth_xheep_sky130.sh
```

Que equivale a, dentro de `../x-heep`:

```bash
PY=python3 make venv                       # 1) entorno FuseSOC (ya creado en esta máquina)
mkdir -p flow
ln -s /home/joselu/tools/flow/OpenROAD-flow-scripts flow/OpenROAD-flow-scripts   # 2) ORFS
make openroad-sky130                       # 3) síntesis
```

Notas:
- El venv **ya está creado** (`../x-heep/.venv` con fusesoc/edalize de x-heep).
- El enlace `flow/OpenROAD-flow-scripts` lo crea el script si no existe.
- El target modifica temporalmente `hw/vendor/pulp_platform/common_cells` (elimina atributos
  que Yosys no parsea) y los restaura con `git checkout` al terminar.
- La configuración del chip es `configs/general.py` por defecto (`X_HEEP_CFG`).

### 5.3 Salidas esperadas

```
build/openhwgroup.org_systems_core-v-mini-mcu_*/results/synthesis/
├── xheep_synth.v              # netlist a nivel de puertas (blackboxes SRAM incluidas)
└── reports/                   # informes de área, timing (WNS/TNS), potencia estimada
```

El netlist + las dos librerías (celdas estándar sky130hd + macro SRAM) son la entrada
directa del script de potencia de la sección 6.

---

## 6. Estimación de potencia y consumo

### 6.1 Aplicación predeterminada

La aplicación por defecto de X-HEEP es **`hello_world`** (`PROJECT ?= hello_world` en el
Makefile). Para una estimación más representativa del consumo dinámico se recomienda además
ejecutar **`coremark`** (`sw/applications/coremark`), que estresa CPU y SRAM de forma continua.

Ambas se ejecutan sobre la simulación Verilator del SoC RTL completo, que genera la activity
que usa OpenSTA para calcular la potencia dinámica.

### 6.2 Cadena de obtención de actividad

```
RTL X-HEEP ──Verilator──> waveform.fst ──fst2vcd──> waveform.vcd ──OpenSTA──> report_power
```

1. **Construir el modelo de simulación** (requiere venv + toolchain RISC-V, ya presentes):

```bash
cd ../x-heep
make verilator-build                      # modelo Verilator del SoC
make app PROJECT=hello_world              # compila la app (riscv32-corev-elf-gcc)
make verilator-run                        # simulation -> build/.../sim-verilator/waveform.fst
```

2. **Convertir FST → VCD** (OpenSTA sólo lee VCD):

```bash
cd build/openhwgroup.org_systems_core-v-mini-mcu_*/sim-verilator
fst2vcd waveform.fst waveform.vcd
```

3. **Anotar actividad y reportar potencia** con `scripts/estimate_power.sh`:

```bash
ORFS=/home/joselu/tools/flow/OpenROAD-flow-scripts
./scripts/estimate_power.sh \
    -n  ../x-heep/build/.../results/synthesis/xheep_synth.v \
    -l  $ORFS/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib \
    -l  ../x-heep/hw/asic/sky130/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib \
    -s  ../x-heep/hw/asic/sky130/constraint.sdc \
    -v  ../x-heep/build/.../sim-verilator/waveform.vcd \
    -S  TOP/testharness \
    -t  core_v_mini_mcu \
    -o  power_hello_world
```

El script genera un Tcl para OpenROAD que ejecuta:
`read_liberty` (std cells + SRAM) → `read_verilog` (netlist) → `link_design core_v_mini_mcu`
→ `read_sdc` → `read_vcd -scope <scope>` → `report_activity_annotation` → `report_power`.

Salida de `report_power`: potencia **interna**, de **conmutación (switching)**, de **fuga
(leakage)** y **total**, en watts, con desglose por grupos (combinacional, secuencial, macros).

### 6.3 Modo sin simulación (estimación gruesa)

Sin `-v`, OpenSTA usa actividad por defecto (toggle 0.1 en entradas, duty 0.5) propagada por
la red: sirve para una primera orden de magnitud y para el desglose de fugas (que no depende
de la actividad):

```bash
./scripts/estimate_power.sh -n <netlist.v> -l <std.lib> -l <sram.lib> -s <sdc.sdc> -t core_v_mini_mcu
```

### 6.4 Limitaciones y buenas prácticas

- **Correspondencia de nombres VCD↔netlist:** Yosys renombra/achata algunas jerarquías, por lo
  que sólo una parte de las señales del VCD se anota. Use `report_activity_annotation`
  (lo imprime el script) para comprobar la cobertura de anotación. Para mejorarla, sintetice
  sin aplanar (`synth_hier`/`MAX_UNGROUP_SIZE` ya está en config.mk de X-HEEP).
- **El VCD cubre la ventana simulada:** ejecute la app el tiempo suficiente (p. ej.
  `MAX_SIM_TIME=200000` ciclos) para capturar el régimen estable.
- **Esquina TT/1.8 V/25 °C:** ambas librerías son TT; para estimaciones en esquinas frías/seca
  habría que generar también las `.lib` de otros corners (OpenRAM soporta múltiples corners
  quitando `nominal_corner_only`).
- **Potencia de los macros SRAM:** la `.lib` del macro incluye `internal_power` (lectura/
  escritura) y fuga; OpenSTA las combina con la actividad anotada en `din0/dout0/addr0/csb0/web0`.

### 6.5 Valores de referencia para contrastar

| Magnitud | Valor de referencia |
|---|---|
| Fuga SRAM total (32 macros, TT/25 °C) | ≈ 1.08 mW |
| Área SRAM total | ≈ 9.1 mm² (0.284 mm²/macro) |
| Frecuencia objetivo | ≈ 57.5 MHz (17.4 ns) |
| CPU | CV32E20 @ 57.5 MHz, RV32IMC |

Los valores dinámicos concretos dependerán de la aplicación y de la actividad anotada;
el flujo completo (secciones 4→6) los produce en `power_*.log`.

---

## 7. Resumen de comandos (flujo completo)

**Portabilidad:** todos los scripts resuelven las rutas (`OPENRAM_DIR`, `PDK_ROOT`,
`BD_SRAM_DIR`, `XHEEP_DIR`, `ORFS_DIR`, `OPENROAD`, venv de Python) con
`scripts/lib/flow_env.sh`: primero variables de entorno, después una lista de ubicaciones
habituales y, si algo falta, un mensaje con la instrucción exacta para obtenerlo (p. ej.
`git clone https://github.com/google/skywater-pdk-libs-sky130_fd_bd_sram`). En otra
máquina basta con clonar el repo, ejecutar `scripts/setup_venv.sh` y, si las rutas no se
autodetectan, exportar las variables correspondientes.

```bash
BASE=/home/joselu/Universidad/Doctorado/mem_compilation
XHEEP=/home/joselu/Universidad/Doctorado/x-heep
ORFS=/home/joselu/tools/flow/OpenROAD-flow-scripts

# (opcional) fijar rutas a mano si la autodeteccion no alcanza:
# export OPENRAM_DIR=... PDK_ROOT=... BD_SRAM_DIR=... XHEEP_DIR=... ORFS_DIR=...

# 0) (Fase 2 sólo) herramientas de characterización/LVS
sudo apt-get install -y magic ngspice netgen

# 1) Generar el macro SRAM de 4 KiB con OpenRAM (fase analítica)
$BASE/scripts/generar_sram_openram.sh
#    --- o fase completa (characterización SPICE + DRC/LVS) ---
# $BASE/scripts/generar_sram_openram.sh --complete

# 2) Integrar el macro en X-HEEP (lib + modelo + parche del wrapper)
$BASE/scripts/integrar_sram_xheep.sh

# 3) Sintetizar el chip completo (Yosys/OpenROAD, plataforma sky130hd)
$BASE/scripts/synth_xheep_sky130.sh
#    (alternativa rápida: solo el subsistema de memoria, sin cv32e40x:
#     $BASE/scripts/synth_memory_sky130.sh)

# 4) Simular la aplicación predeterminada y obtener actividad
cd $XHEEP
make verilator-build
make app PROJECT=hello_world          # o PROJECT=coremark
make verilator-run MAX_SIM_TIME=200000
cd build/openhwgroup.org_systems_core-v-mini-mcu_*/sim-verilator
fst2vcd waveform.fst waveform.vcd

# 5) Estimar potencia
$BASE/scripts/estimate_power.sh \
    -n  $XHEEP/build/.../results/synthesis/xheep_synth.v \
    -l  $ORFS/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib \
    -l  $XHEEP/hw/asic/sky130/sky130_sram_4kbyte_1rw_32x1024_8_TT_1p8V_25C.lib \
    -s  $XHEEP/hw/asic/sky130/constraint.sdc \
    -v  waveform.vcd -S TOP/testharness -t core_v_mini_mcu -o power_hello_world
```

**Interrupciones seguras:** los scripts se pueden interrumpir en cualquier momento
(Ctrl+C, `kill`, `kill -9`) sin dejar procesos zombi que sigan emitiendo actualizaciones
a la terminal (ver sección 8, punto 10). Para comprobar que no queda nada en segundo
plano: `ps -ef | grep -E "sram_compiler|openroad|yosys|_heartbeat" | grep -v grep`.

---

## 8. Problemas conocidos y limitaciones

1. **OpenRAM sky130 no funciona sin preparación.** Las celdas `sky130_fd_bd_sram__*` no están
   en el repo de OpenRAM y sus `.spice` traen órdenes de pines distintos a los esperados.
   Solución: `scripts/setup_openram_sky130_libs.py` (sección 4.1). El propio ORFS marca la
   configuración `sky130_sram_4kbyte_1rw_32x1024_8` como `BROKEN` en
   `flow/platforms/sky130ram/Makefile` — es un problema upstream conocido.

2. **Nombre del macro:** el config original genera `..._4kbytes_...` (con 's'); el wrapper de
   X-HEEP instancia `..._4kbyte_...`. La configuración de este informe fija el nombre correcto.

3. **Puerto `spare_wen0`:** los modelos OpenRAM 1.2.x lo incluyen; `sram_wrapper.sv` del repo
   lo tenía comentado. El script de integración lo conecta a `1'b0`.

4. **La `.lib` del repo de X-HEEP es de una generación antigua** (`din0[31:0]`, sin `spare_wen0`,
   `addr0[10:0]`): debe sustituirse por la generada (sección 4.5).

5. **Nix:** OpenRAM 1.2.50 intenta usar Nix para su toolchain; en esta máquina el daemon no
   está disponible → `use_nix = False` (parche en el script de setup).

6. **Anotación de actividad VCD↔netlist:** parcial por los renombrados de Yosys; revisar con
   `report_activity_annotation`. La potencia de fuga es exacta (no depende de actividad); la
   dinámica es una estimación basada en la actividad anotada + actividad por defecto.

7. **Fase 2 requiere sudo** (magic/ngspice/netgen). Alternativa: Docker de OpenRAM.
   Además, el `magic` de los repos de Ubuntu (8.3.105+ds.1) está **roto**: falla al
   inicializar Tcl (`Can't find a usable init.tcl`, busca tcl8.6.13 y el sistema trae
   8.6.12). `generar_sram_openram.sh --complete` hace una comprobación funcional de
   magic y aborta con instrucciones si no arranca (compilar desde fuente ≥ 8.3.685,
   `install_conda.sh` de OpenRAM o Docker).

8. **El build FuseSOC previo en `build/`** se generó dentro de Docker (rutas `/workspace/x-heep`);
   conviene regenerar los file lists con `make verilator-build`/`make openroad-sky130` en local
   (el venv ya resuelve las dependencias).

9. **P&R completo (place & route):** para ir más allá de síntesis+STA habría que añadir el LEF
   del macro (`ADDITIONAL_LEFS` en `hw/asic/sky130/config.mk`) y ejecutar los targets
   `place`/`cts`/`route` de ORFS con `DESIGN_CONFIG` adaptado.

10. **Heartbeats huérfanos (bug corregido).** Los scripts imprimen cada 60 s una línea
    `... en curso: <tarea> (lleva Xs)` mientras dura un comando largo. Ese heartbeat se
    lanza como subshell en segundo plano y, sin medidas, **sobrevivía a la interrupción
    del script** y seguía escribiendo en la terminal indefinidamente, por dos causas:
    (a) en shells no interactivos bash marca los jobs `&` con SIGINT *ignorado*, así que
    ni siquiera Ctrl+C lo mataba; (b) `kill`/`kill -9` al script principal no alcanza al
    subshell. Corregido en `scripts/lib/lib_log.sh` con tres capas: `trap - INT QUIT` en el
    subshell, trampas EXIT/INT/TERM en el script principal (que matan al heartbeat y al
    grupo de procesos del comando en curso) y una comprobación de PPID en cada ciclo del
    heartbeat (cubre `kill -9`: al ser reparentado, termina solo en ≤ 1 intervalo).
    Verificado experimentalmente con SIGINT/SIGTERM/SIGKILL y con `sram_compiler` en
    ejecución real: cero procesos huérfanos y cero líneas residuales. Adicionalmente,
    `run()` usa ahora job control (`set -m`) para que un `SIGTERM` interrumpa la espera
    de inmediato en vez de aplazarse hasta que acabe el comando foreground, y
    `setup_venv.sh` exporta `PIP_DISABLE_PIP_VERSION_CHECK=1` para suprimir el aviso
    periódico de pip («A new release of pip is available»), otra fuente de mensajes
    repetidos en pantalla.

---

## 9. Estructura del repositorio

```
mem_compilation/                     # raiz del repositorio git
├── README.md                        # guia rapida de uso
├── .gitignore                       # excluye artefactos generados y entornos
├── docs/
│   └── INFORME.md                   # este informe
├── configs/
│   └── openram/
│       └── sky130_sram_4kbyte_1rw_32x1024_8_xheep.py   # config OpenRAM del macro
├── scripts/
│   ├── lib/
│   │   ├── flow_env.sh              # resolucion portable de rutas (OPENRAM/PDK/XHEEP/ORFS)
│   │   └── lib_log.sh               # logging verboso + heartbeat fiable (anti-huerfanos)
│   ├── setup_venv.sh                # crea/verifica el venv de Python del flujo
│   ├── setup_openram_sky130_libs.py # prepara librerías PDK + parches de OpenRAM
│   ├── generar_sram_openram.sh      # genera el macro (fase analítica o --complete)
│   ├── integrar_sram_xheep.sh       # integra macro+lib en X-HEEP y parchea wrapper
│   ├── synth_memory_sky130.sh       # síntesis (yosys) solo del subsistema de memoria
│   ├── synth_xheep_sky130.sh        # síntesis completa del chip (FuseSOC+ORFS)
│   └── estimate_power.sh            # estimación de potencia con OpenROAD/OpenSTA
├── results/                         # artefactos generados (NO versionados; regenerables)
│   ├── sky130_sram_4kbyte_1rw_32x1024_8/   # salidas de OpenRAM (.v, .lib, .lef, .gds, .sp, .html)
│   └── synth_memory/                # sintesis yosys del subsistema de memoria
└── logs/                            # logs de ejecucion (NO versionados)
```

El entorno virtual de Python del flujo (`.venv/`, ~360 MB) también reside en la raíz y
está excluido del control de versiones; se crea con `scripts/setup_venv.sh`.

### Referencias

- X-HEEP: `../x-heep` (docs: `docs/source/ASIC/asic.md`, `docs/source/How_to/ImplementASIC.md`)
- OpenRAM: `../OpenRAM` (v1.2.50), configs de ejemplo: `macros/sram_configs/sky130_*.py`
- PDK SRAM cells: `/home/joselu/tools/openram-pdk/sky130_fd_bd_sram`
- PDK sky130A/B: `/home/joselu/tools/openram-pdk/sky130A`, `sky130B`
- ORFS: `/home/joselu/tools/flow/OpenROAD-flow-scripts` (plataformas `sky130hd`, `sky130ram`)
- Paper OpenRAM: `../OpenRAM/OpenRAM_ICCAD_2016_paper.pdf`
- X-HEEP paper: arXiv:2401.05548
