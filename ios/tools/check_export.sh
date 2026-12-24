#!/bin/bash
# Fails if the committed layer-1 bundle / parity fixtures are stale vs the Python detector.
# Run after editing layer1.py, context_signals.py or the keyword databases.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${PYTHON:-/Library/Frameworks/Python.framework/Versions/3.14/bin/python3}"
exec "$PY" "$HERE/export_layer1.py" --check
