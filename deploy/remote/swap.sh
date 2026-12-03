#!/usr/bin/env bash
# Adds /swapfile of the given size if the host has no swap. Run as root: swap.sh 2G
set -euo pipefail
SIZE="${1:?size, e.g. 2G}"
[[ "$SIZE" =~ ^[0-9]+[MG]$ ]] || { echo "invalid size" >&2; exit 2; }
if swapon --show --noheadings | grep -q .; then
  echo "swap already active:"; swapon --show; exit 0
fi
[[ -e /swapfile ]] && { echo "/swapfile exists but is not active; inspect it manually" >&2; exit 3; }
fallocate -l "$SIZE" /swapfile
chmod 600 /swapfile
mkswap /swapfile >/dev/null
swapon /swapfile
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
# Prefer RAM; swap only absorbs spikes instead of triggering the OOM killer.
sysctl -q vm.swappiness=10
echo 'vm.swappiness=10' > /etc/sysctl.d/99-mywechat-swap.conf
swapon --show
