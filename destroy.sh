#!/bin/bash
[ -f "$HOME/.config/yc.env" ] && source "$HOME/.config/yc.env"
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/live/dev"
terragrunt destroy --all --non-interactive
rm -f "$HOME/.ssh/known_hosts.logger-ot"
