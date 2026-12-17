#!/usr/bin/env python3
"""
setup_openram_sky130_libs.py

Prepara el checkout de OpenRAM para generar macros SRAM en SkyWater 130nm.

Problema que resuelve:
  El soporte sky130 de OpenRAM (technology/sky130) referencia celdas duras
  (hard cells) de la libreria `sky130_fd_bd_sram` (bitcell, replica, dummy,
  colend/rowend, corners, wlstraps, DFF, decoders NAND, sense amp y write
  driver). Esas celdas NO estan en el repo de OpenRAM: estan en el PDK
      $BD_SRAM/cells/<celda>/sky130_fd_bd_sram__<celda>.{spice,gds,mag,maglef}
  y OpenRAM las espera en:
      $OPENRAM_TECH/sky130/sp_lib/<celda>.sp    -> netlist para simulacion
      $OPENRAM_TECH/sky130/gds_lib/<celda>.gds  -> layout
      $OPENRAM_TECH/sky130/lvs_lib/<celda>.sp   -> netlist golden para LVS

  Ademas:
    * Los archivos .spice del PDK no siempre declaran los pines del .subckt en
      el mismo orden que espera el tech file de OpenRAM (p.ej. sram_sp_colend).
      OpenRAM exige coincidencia exacta (nombre y orden) entre los pines del
      .subckt y `cell_properties.<celda>.port_names`. Este script reescribe la
      linea .subckt con el orden esperado; los dispositivos internos del
      netlist se refieren a los pines por nombre, por lo que el orden de la
      declaracion no afecta la electrica ni el mapeo a GDS (que se hace por
      nombre de pin).
    * El bootstrap automatico de Nix de OpenRAM puede fallar si el daemon de
      Nix no esta disponible -> se pone use_nix = False.
    * sky130_dummy_bitcell.py referencia celdas "*_noblcon" que no existen en
      el PDK local; sus equivalentes son las celdas "*_dummy" -> se parchea.
    * La verificacion DRC (magic.py) exige en maglef_lib/ los .mag de todas las
      celdas blackbox del tech file -> se preparan (placeholders para las que
      no existen en el PDK).

 Uso:
   python3 setup_openram_sky130_libs.py [RUTA_OPENRAM] [RUTA_PDK_BD_SRAM]

   Las rutas se resuelven asi (prioridad decreciente):
     1. Argumentos de linea:  [RUTA_OPENRAM] [RUTA_PDK_BD_SRAM]
     2. Variables de entorno: OPENRAM_DIR, BD_SRAM_DIR (y PDK_ROOT para el
        candidato $PDK_ROOT/sky130_fd_bd_sram)
     3. Candidatos habituales (~/.openram-pdk, ~/tools/openram-pdk, etc.)

   Si falta sky130_fd_bd_sram, descargala con:
     git clone https://github.com/vlsida/sky130_fd_bd_sram
"""

import os
import re
import shutil
import sys
import time

_T0 = time.time()


def log(msg):
    print("[{:02d}:{:02d}:{:02d}] {}".format(
        int((time.time() - _T0) // 3600),
        int((time.time() - _T0) % 3600 // 60),
        int((time.time() - _T0) % 60),
        msg), flush=True)

def _resolve_dir(argv_idx, env_name, extra_candidates=(), required=True, hint=""):
    """Resuelve un directorio: argv > variable de entorno > candidatos > error."""
    if len(sys.argv) > argv_idx and sys.argv[argv_idx]:
        d = sys.argv[argv_idx]
    else:
        d = os.environ.get(env_name, "")
    if not d:
        for c in extra_candidates:
            c = os.path.expanduser(c)
            if os.path.isdir(c):
                d = c
                break
    if not d:
        if required:
            sys.exit("ERROR: no se puede determinar {}.\n       {}\n       Uso: {} [OPENRAM_DIR] [BD_SRAM_DIR] "
                     "o exporta {}.".format(env_name, hint, os.path.basename(sys.argv[0]), env_name))
        return ""
    d = os.path.expanduser(d)
    if not os.path.isdir(d):
        sys.exit("ERROR: el directorio no existe: {} ({})".format(d, env_name))
    return d


OPENRAM_DIR = _resolve_dir(1, "OPENRAM_DIR",
                           extra_candidates=(),
                           hint="Clona OpenRAM (https://github.com/VLSIDA/OpenRAM) o exporta OPENRAM_DIR.")
BD_SRAM_DIR = _resolve_dir(2, "BD_SRAM_DIR",
                           extra_candidates=[
                               os.path.join(os.environ.get("PDK_ROOT", ""), "sky130_fd_bd_sram"),
                               "~/tools/openram-pdk/sky130_fd_bd_sram",
                               "~/openram-pdk/sky130_fd_bd_sram",
                               "~/sky130_fd_bd_sram",
                               "~/skywater-pdk-libs-sky130_fd_bd_sram",
                           ],
                           hint="Descarga la libreria con: git clone "
                                "https://github.com/vlsida/sky130_fd_bd_sram  "
                                "(el fork que espera el tech sky130 de OpenRAM)  "
                                "y exporta BD_SRAM_DIR=<ruta>.")

TECH_DIR = os.path.join(OPENRAM_DIR, "technology", "sky130")
SP_LIB = os.path.join(TECH_DIR, "sp_lib")
GDS_LIB = os.path.join(TECH_DIR, "gds_lib")
LVS_LIB = os.path.join(TECH_DIR, "lvs_lib")
MAGLEF_LIB = os.path.join(TECH_DIR, "maglef_lib")

# Celdas blackbox que magic.py (write_drc_script) exige en maglef_lib/ para la
# fase de DRC/LVS, incluso las que no se instantian en un diseno 1rw.
# 28 existen en el PDK; las 4 faltantes se satisfacen con un placeholder
# (Magic deriva el nombre de celda del nombre de archivo, por lo que basta
# con copiar una celda similar bajo el nombre requerido):
#   *_noblcon           <- *_dummy        (bitcell sin contactos de bitline)
#   sp_colend(a)_replica<- sp_colend(a)   (fin de columna)
BLACKBOX_CELLS = [
    "openram_dp_cell", "openram_dp_cell_dummy", "openram_dp_cell_replica",
    "openram_sp_cell_opt1_noblcon", "openram_sp_cell_opt1a_noblcon",
    "openram_sp_colend_replica", "openram_sp_colenda_replica",
    "sram_sp_cell_opt1a", "openram_sp_cell_opt1a_dummy", "openram_sp_cell_opt1_dummy",
    "sram_sp_cell_opt1_ce", "sram_sp_cell_opt1",
    "openram_sp_cell_opt1_replica", "openram_sp_cell_opt1a_replica",
    "sram_sp_colend", "sram_sp_colend_cent", "sram_sp_colend_p_cent",
    "sram_sp_colenda", "sram_sp_colenda_cent", "sram_sp_colenda_p_cent",
    "sram_sp_rowend", "sram_sp_rowenda",
    "openram_sp_rowend_replica", "openram_sp_rowenda_replica",
    "sram_sp_corner", "sram_sp_cornera", "sram_sp_cornerb",
    "sram_sp_wlstrapa", "sram_sp_wlstrap_ce", "sram_sp_wlstrap",
    "sram_sp_wlstrap_p_ce", "sram_sp_wlstrap_p", "sram_sp_wlstrapa_p",
]
MAG_PLACEHOLDER_SOURCES = {
    "openram_sp_cell_opt1_noblcon": "openram_sp_cell_opt1_dummy",
    "openram_sp_cell_opt1a_noblcon": "openram_sp_cell_opt1a_dummy",
    "openram_sp_colend_replica": "sram_sp_colend",
    "openram_sp_colenda_replica": "sram_sp_colenda",
}

BITCELL_PINS = ["BL", "BR", "VGND", "VPWR", "VPB", "VNB", "WL"]

# Orden de pines esperado por el tech file de OpenRAM (cell_properties.*.port_names)
EXPECTED_PINS = {
    "sram_sp_cell_opt1": BITCELL_PINS,
    "sram_sp_cell_opt1a": BITCELL_PINS,
    "openram_sp_cell_opt1_replica": BITCELL_PINS,
    "openram_sp_cell_opt1a_replica": BITCELL_PINS,
    "openram_sp_cell_opt1_dummy": BITCELL_PINS,
    "openram_sp_cell_opt1a_dummy": BITCELL_PINS,
    "sram_sp_colend": ["bl", "br", "vdd", "gnd", "vpb", "vnb", "gate"],
    "sram_sp_colenda": ["bl", "br", "vdd", "gnd", "vpb", "vnb", "gate"],
    "sram_sp_colend_cent": ["VPWR", "VPB", "VNB"],
    "sram_sp_colenda_cent": ["VPWR", "VPB", "VNB"],
    "sram_sp_colend_p_cent": ["VGND", "VPB", "VNB"],
    "sram_sp_colenda_p_cent": ["VGND", "VPB", "VNB"],
    "sram_sp_rowend": ["VPWR", "WL"],
    "sram_sp_rowenda": ["VPWR", "WL"],
    "openram_sp_rowend_replica": ["VPWR", "WL"],
    "openram_sp_rowenda_replica": ["VPWR", "WL"],
    "sram_sp_corner": ["VPWR", "VPB", "VNB"],
    "sram_sp_cornera": ["VPWR", "VPB", "VNB"],
    "sram_sp_cornerb": ["VPWR", "VPB", "VNB"],
    "sram_sp_wlstrap": ["VPWR"],
    "sram_sp_wlstrapa": ["VPWR"],
    "sram_sp_wlstrap_p": ["VGND"],
    "sram_sp_wlstrapa_p": ["VGND"],
    "openram_dff": ["D", "Q", "CLK", "VDD", "GND"],
    "openram_sp_nand2_dec": ["A", "B", "Z", "VDD", "GND"],
    "openram_sp_nand3_dec": ["A", "B", "C", "Z", "VDD", "GND"],
    "openram_sp_nand4_dec": ["A", "B", "C", "D", "Z", "VDD", "GND"],
    "openram_sense_amp": ["BL", "BR", "DOUT", "EN", "VDD", "GND"],
    "openram_write_driver": ["DIN", "BL", "BR", "EN", "VDD", "GND"],
}

# Prioridad de archivos fuente: los que usan modelos reales
# (sky130_fd_pr__nfet/pfet_01v8) son simulables en ngspice.
SPICE_CANDIDATES = ["{full}.base.spice", "{full}.lvs.klayout.spice", "{full}.spice", "{full}.lvs.spice"]

SUBCKT_RE = re.compile(r"^(\s*[.\s]subckt\s+)(\S+)(.*)$", re.IGNORECASE)


def find_subckt_pins(path):
    """Devuelve la lista de pines de la linea .subckt de un archivo spice."""
    try:
        with open(path) as f:
            for line in f:
                m = SUBCKT_RE.match(line.rstrip("\n"))
                if m:
                    return m.group(2), m.group(3).split()
    except OSError:
        pass
    return None, None


def pins_match(actual, expected):
    if actual is None:
        return False
    if [a.upper() for a in actual] == [e.upper() for e in expected]:
        return True
    return sorted(a.lower() for a in actual) == sorted(e.lower() for e in expected)


def normalize_subckt(path_in, path_out, cell_name, expected_pins):
    """Reescribe el archivo spice con la linea .subckt en el orden esperado."""
    with open(path_in) as f:
        lines = f.readlines()
    out = []
    replaced = False
    for line in lines:
        m = SUBCKT_RE.match(line.rstrip("\n"))
        if m and not replaced:
            out.append("{} {} {}\n".format(m.group(1).rstrip(), cell_name, " ".join(expected_pins)))
            replaced = True
        else:
            out.append(line)
    if not replaced:
        raise RuntimeError("No se encontro linea .subckt en {}".format(path_in))
    with open(path_out, "w") as f:
        f.writelines(out)


def main():
    if not os.path.isdir(OPENRAM_DIR):
        sys.exit("ERROR: no existe el directorio OpenRAM: " + OPENRAM_DIR)
    if not os.path.isdir(os.path.join(BD_SRAM_DIR, "cells")):
        sys.exit("ERROR: no existe la libreria sky130_fd_bd_sram: " + BD_SRAM_DIR)

    for d in (SP_LIB, GDS_LIB, LVS_LIB, MAGLEF_LIB):
        os.makedirs(d, exist_ok=True)

    n_ok, n_warn = 0, 0
    total = len(EXPECTED_PINS)
    log("Preparando {} celdas del PDK sky130_fd_bd_sram...".format(total))
    for i, (cell, expected) in enumerate(EXPECTED_PINS.items(), 1):
        full = "sky130_fd_bd_sram__" + cell
        src_dir = os.path.join(BD_SRAM_DIR, "cells", cell)
        if not os.path.isdir(src_dir):
            log("  [{:2d}/{}] AVISO: celda no encontrada en el PDK: {}".format(i, total, cell))
            n_warn += 1
            continue

        # 1) Elegir fuente spice con los pines esperados
        sp_src = None
        for cand in SPICE_CANDIDATES:
            p = os.path.join(src_dir, cand.format(full=full))
            if not os.path.isfile(p):
                continue
            _, pins = find_subckt_pins(p)
            if pins_match(pins, expected):
                sp_src = p
                break
        if sp_src is None:
            log("  [{:2d}/{}] AVISO: ningun .spice de {} tiene los pines esperados {}".format(
                i, total, cell, expected))
            n_warn += 1
            continue

        # 2) Normalizar orden de pines y escribir sp_lib + lvs_lib
        normalize_subckt(sp_src, os.path.join(SP_LIB, full + ".sp"), full, expected)
        shutil.copyfile(os.path.join(SP_LIB, full + ".sp"), os.path.join(LVS_LIB, full + ".sp"))

        # 3) GDS
        gds_src = os.path.join(src_dir, full + ".gds")
        if os.path.isfile(gds_src):
            shutil.copyfile(gds_src, os.path.join(GDS_LIB, full + ".gds"))
        else:
            log("  [{:2d}/{}] AVISO: sin GDS para {}".format(i, total, cell))

        n_ok += 1
        log("  [{:2d}/{}] OK {}: spice<-{} gds={}".format(
            i, total, cell, os.path.basename(sp_src),
            "si" if os.path.isfile(gds_src) else "no"))

    log("Celdas preparadas: {}/{} (avisos: {})".format(n_ok, total, n_warn))

    # 3b) maglef_lib/: celdas .mag exigidas por la verificacion DRC (magic.py)
    log("Preparando maglef_lib/ ({} celdas blackbox para DRC/LVS)...".format(len(BLACKBOX_CELLS)))
    n_mag, n_mag_warn = 0, 0
    for cell in BLACKBOX_CELLS:
        full = "sky130_fd_bd_sram__" + cell
        dst = os.path.join(MAGLEF_LIB, full + ".mag")
        if os.path.isfile(dst):
            n_mag += 1
            continue
        src_dir = os.path.join(BD_SRAM_DIR, "cells", cell)
        src = os.path.join(src_dir, full + ".mag")
        if os.path.isfile(src):
            shutil.copyfile(src, dst)
            n_mag += 1
        elif cell in MAG_PLACEHOLDER_SOURCES:
            # Placeholder: celda similar del PDK bajo el nombre requerido.
            alt = MAG_PLACEHOLDER_SOURCES[cell]
            alt_src = os.path.join(BD_SRAM_DIR, "cells", alt,
                                   "sky130_fd_bd_sram__" + alt + ".mag")
            if os.path.isfile(alt_src):
                shutil.copyfile(alt_src, dst)
                log("  placeholder {}: <- {}".format(cell, alt))
                n_mag += 1
            else:
                log("  AVISO: sin fuente para placeholder de {}".format(cell))
                n_mag_warn += 1
        else:
            log("  AVISO: sin .mag para blackbox {}".format(cell))
            n_mag_warn += 1
    log("maglef_lib: {}/{} celdas (avisos: {})".format(n_mag, len(BLACKBOX_CELLS), n_mag_warn))

    # 4) Desactivar bootstrap de Nix
    opts_py = os.path.join(OPENRAM_DIR, "compiler", "options.py")
    with open(opts_py) as f:
        content = f.read()
    if "    use_nix = True" in content:
        content = content.replace("    use_nix = True", "    use_nix = False")
        with open(opts_py, "w") as f:
            f.write(content)
        log("Patch aplicado: use_nix = False en " + opts_py)
    else:
        log("use_nix ya estaba desactivado en " + opts_py)

    # 5) Parchar dummy bitcells (noblcon -> dummy del PDK)
    dummy_py = os.path.join(TECH_DIR, "custom", "sky130_dummy_bitcell.py")
    with open(dummy_py) as f:
        content = f.read()
    if "noblcon" in content:
        content = content.replace("sky130_fd_bd_sram__openram_sp_cell_opt1a_noblcon",
                                  "sky130_fd_bd_sram__openram_sp_cell_opt1a_dummy")
        content = content.replace("sky130_fd_bd_sram__openram_sp_cell_opt1_noblcon",
                                  "sky130_fd_bd_sram__openram_sp_cell_opt1_dummy")
        with open(dummy_py, "w") as f:
            f.write(content)
        log("Patch aplicado: dummy bitcells -> celdas *_dummy del PDK")
    else:
        log("sky130_dummy_bitcell.py ya usa nombres de celda existentes.")

    log("Setup de librerias sky130 para OpenRAM completado.")


if __name__ == "__main__":
    main()
