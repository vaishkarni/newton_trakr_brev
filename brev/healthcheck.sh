#!/usr/bin/env bash
# Read-only health check for this Brev launchable. It never installs, changes or stops anything.
#   healthcheck.sh preflight   machine facts + warnings, printed at the start of setup
#   healthcheck.sh selfcheck   what attendees will touch; ends with one READY / NOT READY line
# Run it any time on a node:  ~/healthcheck.sh
set -u
MODE=${1:-selfcheck}
FAILS=(); WARNS=()
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*"; WARNS+=("$*"); }
bad()  { printf '  FAIL  %s\n' "$*"; FAILS+=("$*"); }
have() { command -v "$1" >/dev/null 2>&1; }
http() { curl -s -m 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null; }
dk()   { docker "$@" 2>/dev/null || sudo -n docker "$@" 2>/dev/null; }   # docker group may not apply to this shell yet
gpu_mib() { nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1; }

preflight_common() {  # $1 = min GPU MiB (warn below), $2 = min free GB on / (warn below), $3 = 1 if a desktop is needed
  echo "== preflight: $KIT  $(date -u +%FT%TZ)"
  echo "  machine   $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || echo '?') / $(cat /sys/class/dmi/id/product_name 2>/dev/null || echo '?') / host $(hostname) / user $(id -un)"
  echo "  os        $( (. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}") ) / kernel $(uname -r)"
  echo "  cpu, ram  $(nproc) cores / $(free -g | awk '/Mem:/{print $2}') GiB"
  local free_gb; free_gb=$(df -BG --output=avail / | tail -1 | tr -dc 0-9)
  echo "  disk      ${free_gb} GB free on / ($(df -h --output=size / | tail -1 | tr -d ' ') total)"
  [ "${free_gb:-0}" -lt "$2" ] && warn "only ${free_gb} GB free on /; this kit wants about $2 GB"
  if have nvidia-smi && nvidia-smi >/dev/null 2>&1; then
    local n name mib drv cuda owner
    n=$(nvidia-smi --query-gpu=name --format=csv,noheader | wc -l); name=$(nvidia-smi --query-gpu=name --format=csv,noheader | head -1)
    mib=$(gpu_mib); drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)
    cuda=$(nvidia-smi | grep -oE 'CUDA Version: [0-9.]+' | grep -oE '[0-9.]+$')
    owner=$(dpkg -S "$(readlink -f "$(command -v nvidia-smi)")" 2>/dev/null | head -1 | cut -d: -f1)
    echo "  gpu       ${n} x ${name}, ${mib} MiB"
    echo "  driver    ${drv} (CUDA ${cuda:-?}), installed from: ${owner:-NVIDIA .run installer / not an apt package}"
    [ "${mib:-0}" -lt "$1" ] && warn "GPU has ${mib} MiB; this kit was verified with at least $1 MiB"
  else
    warn "nvidia-smi is missing or not working: no usable GPU driver"
  fi
  if have docker; then
    echo "  docker    $(dk version --format '{{.Server.Version}}' || echo '?'), nvidia runtime: $(dk info 2>/dev/null | grep -q 'Runtimes:.*nvidia' && echo yes || echo NOT REPORTED)"
  else echo "  docker    not installed"; fi
  echo "  toolchain gcc: $(have gcc && gcc -dumpversion || echo missing) | Xorg: $(have Xorg && echo present || echo missing) | NVIDIA X driver: $(ls /usr/lib/x86_64-linux-gnu/nvidia/xorg/nvidia_drv.so /usr/lib/xorg/modules/drivers/nvidia_drv.so 2>/dev/null | head -1 | grep -q . && echo present || echo missing) | python3: $(python3 -V 2>&1 | cut -d' ' -f2) | uv: $(have uv && uv --version | cut -d' ' -f2 || ls "$HOME/.local/bin/uv" >/dev/null 2>&1 && echo present || echo missing)"
  if [ "$3" = 1 ]; then have Xorg || echo "  note      no X server yet; setup installs it for the browser desktop"; fi
  local c; c=$(curl -s -m 8 -o /dev/null -w '%{http_code}' https://huggingface.co 2>/dev/null); echo "  network   huggingface.co http ${c:-none} | github.com http $(curl -s -m 8 -o /dev/null -w '%{http_code}' https://github.com 2>/dev/null)"
  [ ${#WARNS[@]} -eq 0 ] && echo "  preflight: no warnings" || echo "  preflight: ${#WARNS[@]} warning(s) above (setup continues)"
}
check_desktop() {  # noVNC + GPU rendering on :0
  [ "$(http http://localhost:6080/vnc.html)" = 200 ] && ok "browser desktop answers on port 6080" || bad "browser desktop (noVNC, port 6080) is not answering; try ~/start-desktop.sh, see journalctl -u gpu-desktop"
  local r; r=$(DISPLAY=:0 glxinfo -B 2>/dev/null | grep -i 'OpenGL renderer' | cut -d: -f2-)
  case "$r" in *NVIDIA*) ok "desktop renders on the GPU:$r" ;; "") bad "no X display on :0 (Xorg not running)" ;; *) bad "desktop is NOT rendering on the NVIDIA GPU:$r" ;; esac
}
verdict() {
  echo
  if [ ${#FAILS[@]} -eq 0 ]; then
    [ ${#WARNS[@]} -eq 0 ] && echo "READY: $KIT (all checks passed)" || { echo "READY: $KIT, with ${#WARNS[@]} warning(s):"; printf '   - %s\n' "${WARNS[@]}"; }
    return 0
  fi
  echo "NOT READY: $KIT, ${#FAILS[@]} problem(s):"; printf '   - %s\n' "${FAILS[@]}"
  [ ${#WARNS[@]} -gt 0 ] && { echo "  and ${#WARNS[@]} warning(s):"; printf '   - %s\n' "${WARNS[@]}"; }
  return 1
}
KIT="Trakr / Newton locomotion workshop"
if [ "$MODE" = preflight ]; then preflight_common 20000 60 1; exit 0; fi
echo "== self-check: $KIT  $(date -u +%FT%TZ)"
nvidia-smi >/dev/null 2>&1 && ok "GPU driver works ($(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader | head -1))" || bad "nvidia-smi does not work"
if systemctl list-unit-files gpu-desktop.service 2>/dev/null | grep -q gpu-desktop; then check_desktop; else warn "no browser desktop on this node (DESKTOP=0); trakr_play.sh and recording need it, the web viewer does not"; fi
LAB=$HOME/IsaacLab; PY=$LAB/env_isaaclab/bin/python; TRAKR=$HOME/newton_trakr_brev
if [ -x "$PY" ]; then
  out=$("$PY" -c "
import numpy, ml_dtypes, onnx, torch, warp, newton, mujoco, mujoco_warp, viser, rsl_rl, trakr_locomotion
assert torch.cuda.is_available(), 'torch sees no GPU'
import io; f=io.BytesIO(); torch.onnx.export(torch.nn.Linear(4,2),(torch.zeros(1,4),),f)
print('OK numpy', numpy.__version__, '| ml_dtypes', ml_dtypes.__version__, '| torch', torch.__version__, '| newton', getattr(newton,'__version__','?'))" 2>&1 | tail -1)
  case "$out" in OK*) ok "Isaac Lab environment: imports, GPU and ONNX export work (${out#OK })" ;; *) bad "Isaac Lab environment check failed: ${out:0:160}" ;; esac
else bad "Isaac Lab environment is missing ($PY)"; fi
[ -f "$TRAKR/exported/model_299.pt" ] && ok "shipped policy present (exported/model_299.pt)" || bad "shipped policy missing: $TRAKR/exported/model_299.pt"
for f in trakr_common.sh trakr_train.sh trakr_train_live.sh trakr_play_web.sh trakr_play.sh trakr_tensorboard.sh; do [ -f "$HOME/$f" ] || bad "helper ~/$f is missing"; done
have ffmpeg && ok "ffmpeg present (recording)" || warn "ffmpeg missing; RECORD=1 and trakr_record.sh will not work"
for p in 8080 6006; do ss -tln 2>/dev/null | grep -q ":$p " && warn "port $p is already in use (a viewer or TensorBoard is still running)" || ok "port $p is free"; done
fg=$(df -BG --output=avail / | tail -1 | tr -dc 0-9); [ "${fg:-0}" -ge 10 ] && ok "${fg} GB free on /" || warn "only ${fg} GB free on /"
verdict
