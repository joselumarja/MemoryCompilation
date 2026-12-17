#!/usr/bin/env bash
# =============================================================================
# setup_venv.sh
#
# Crea/verifica el entorno virtual de Python del flujo (mem_compilation/.venv)
# con las dependencias necesarias para OpenRAM y los scripts del informe:
#   numpy, scipy, scikit-learn, matplotlib
#
# Uso:
#   ./setup_venv.sh [DIR_VENV]
# =============================================================================
set -euo pipefail

# Evita el aviso periodico "A new release of pip is available: ..." que pip
# imprime en cada invocacion (ensucia la terminal en ejecuciones largas).
export PIP_DISABLE_PIP_VERSION_CHECK=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LOG_FILE="${LOG_FILE:-$REPO_DIR/logs/setup_venv.log}"
# shellcheck source=lib/lib_log.sh
source "$SCRIPT_DIR/lib/lib_log.sh"

VENV_DIR="${1:-$REPO_DIR/.venv}"
PY_BIN="$VENV_DIR/bin/python"

set_steps 5

step "Verificando interprete Python del sistema"
command -v python3 >/dev/null || { log "ERROR: python3 no esta disponible"; exit 1; }
log "    python3: $(python3 --version 2>&1) en $(command -v python3)"

step "Creando entorno virtual en $VENV_DIR (si no existe)"
if [[ ! -x "$PY_BIN" ]]; then
  run "creando venv" python3 -m venv "$VENV_DIR"
else
  log "    venv ya existe: $PY_BIN ($($PY_BIN --version 2>&1))"
fi

step "Actualizando pip"
run "actualizando pip" "$PY_BIN" -m pip install --quiet --upgrade pip

step "Instalando dependencias (numpy scipy scikit-learn matplotlib)"
run "instalando dependencias de OpenRAM" "$PY_BIN" -m pip install --quiet numpy scipy scikit-learn matplotlib

step "Verificacion final de imports"
run "verificando dependencias" "$PY_BIN" -c \
  "import numpy, scipy, sklearn, matplotlib; print('OK: numpy', numpy.__version__, '| scipy', scipy.__version__, '| sklearn', sklearn.__version__, '| matplotlib', matplotlib.__version__)"

log "=== setup_venv completado: $VENV_DIR ==="
