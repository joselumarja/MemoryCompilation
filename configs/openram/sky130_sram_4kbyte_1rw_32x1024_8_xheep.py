# =============================================================================
# sky130_sram_4kbyte_1rw_32x1024_8_xheep.py
#
# Configuracion OpenRAM para generar el macro SRAM que instancia el
# sram_wrapper.sv de X-HEEP (hw/asic/sky130/sram_wrapper.sv):
#   8 macroces de 4 KBytes (1024 palabras x 32 bits + bit spare), puerto
#   unico R/W con escritura por byte (wmask), 4 veces por banco de 32 KB.
#
# Equivalente a macros/sram_configs/sky130_sram_4kbyte_1rw_32x1024_8.py del
# repo OpenRAM, con dos diferencias:
#   1) check_lvsdrc/analytical_delay controlados por la variable de entorno
#      OPENRAM_XHEEP_LVSDRC (fase 1 sin magic/netgen/ngspice; fase 2 completos).
#   2) output_name fija -> coincide exactamente con el nombre del macro
#      instanciado en sram_wrapper.sv (ojo: el config original produce
#      "4kbytes" con 's', el wrapper usa "4kbyte").
#
# Fase 2 (characterizacion completa con ngspice + DRC/LVS con magic):
#   usar  generar_sram_openram.sh --complete
#   (requiere instalar magic, ngspice y netgen; ver informe).
# =============================================================================

import os

word_size = 32          # bits
num_words = 1024        # palabras -> 4 KBytes
write_size = 8          # escritura por byte (wmask0[3:0])
human_byte_size = "4kbyte"

# Puerto unico lectura/escritura
num_rw_ports = 1
num_r_ports = 0
num_w_ports = 0
ports_human = '1rw'

num_spare_rows = 1
num_spare_cols = 1

tech_name = "sky130"
nominal_corner_only = True      # solo esquina TT (como la .lib de referencia)

route_supplies = "ring"         # anillo de alimentacion alrededor del macro
uniquify = True

# Fase 1: modelo analytico de retardo (sin ngspice) y sin DRC/LVS (sin magic).
# Fase 2 (generar_sram_openram.sh --complete): OPENRAM_XHEEP_LVSDRC=1 activa
# las verificaciones DRC/LVS (requiere magic/netgen) y -c activa ngspice.
check_lvsdrc = os.environ.get("OPENRAM_XHEEP_LVSDRC", "0") == "1"
analytical_delay = os.environ.get("OPENRAM_XHEEP_LVSDRC", "0") != "1"

output_name = "sky130_sram_4kbyte_1rw_32x1024_8"
# Directorio de resultados portable: variable de entorno OPENRAM_XHEEP_RESULTS
# (la fija generar_sram_openram.sh); si no, <repo>/results/ (la carpeta results/
# hermana del directorio raiz del repo, dos niveles por encima de esta config).
_here = os.path.dirname(os.path.abspath(__file__))
_repo_root = os.path.dirname(os.path.dirname(_here))
_default_results = os.environ.get("OPENRAM_XHEEP_RESULTS",
                                  os.path.join(_repo_root, "results"))
output_path = _default_results + "/" + output_name
if not output_path.endswith("/"):
    output_path += "/"
