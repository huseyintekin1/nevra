#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p Tools Downloads
for component in ffmpeg ffprobe; do
  if [[ "$component" == ffmpeg ]]; then expected=f3cc9de031a39020b7285a62667b951949a0377483b7cbf708c7126234fda34f; else expected=a663dbfafcd144f441834bc4af50077ccb969b635775612e5eddb6574f2caed0; fi
  if [[ ! -x "Tools/$component" ]]; then
    curl --fail --location "https://github.com/huseyintekin1/nevra/releases/download/tools-ffmpeg-9.1/${component}91arm.zip" --output "Downloads/$component.zip"
    ditto -xk "Downloads/$component.zip" Tools
  fi
  actual=$(shasum -a 256 "Tools/$component" | awk '{print $1}')
  if [[ "$actual" != "$expected" ]]; then print -u2 "Checksum mismatch for $component; refusing to run it."; exit 1; fi
done
if [[ ! -d Tools/LibreOffice.app ]]; then
  task_lo_source=${NEVRA_LIBREOFFICE_SOURCE:-/Applications/LibreOffice.app}
  if [[ ! -d "$task_lo_source" ]]; then print -u2 'Set NEVRA_LIBREOFFICE_SOURCE to a local LibreOffice.app bundle, then rerun.'; exit 1; fi
  ditto "$task_lo_source" Tools/LibreOffice.app
fi
Tools/ffmpeg -version | head -1
Tools/LibreOffice.app/Contents/MacOS/soffice --version
