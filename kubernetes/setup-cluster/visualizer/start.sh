#!/usr/bin/env bash



DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sudo tmux -S $(pwd)/tmux-octant new-session -d "sudo env 'PATH=$PATH' octant	--disable-open-browser --disable-origin-check  --listener-addr :22222 --accepted-hosts 0.0.0.0 "



