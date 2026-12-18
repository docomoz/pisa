#!/bin/sh
set -eu

# Run from an extracted package on the dedicated VPS as root.
if [ "$(id -u)" -ne 0 ]; then echo 'Run as root' >&2; exit 1; fi
command -v systemctl >/dev/null
command -v /usr/bin/node >/dev/null || { echo 'Install Node.js 22 or newer at /usr/bin/node' >&2; exit 1; }
/usr/bin/node -e 'if (+process.versions.node.split(".")[0] < 22) process.exit(1)' || { echo 'Node.js 22 or newer is required' >&2; exit 1; }
cd "$(dirname "$0")/.."
for file in package.json scripts/serve.mjs scripts/ga.mjs scripts/stats-server.mjs stats/index.html stats/world-110m.json dist/server/index.js dist/assets/demo.mp4 deploy/pisa-site.service; do
  [ -f "$file" ] || { echo "Missing $file" >&2; exit 1; }
done
unit=/etc/systemd/system/pisa-site.service
if [ -e "$unit" ] && ! grep -q '^# Managed by Pisa site deploy$' "$unit"; then
  echo "Refusing to overwrite $unit" >&2; exit 1
fi
base=/opt/pisa-site
if [ -e "$base/current" ] && [ ! -L "$base/current" ]; then
  echo "Refusing to overwrite $base/current" >&2; exit 1
fi
id pisa-site >/dev/null 2>&1 || useradd --system --user-group --home-dir /nonexistent --shell /usr/sbin/nologin pisa-site
install -d -m 755 "$base/releases"
release=$(mktemp -d "$base/releases/release.XXXXXXXX")
chmod 755 "$release"
install -d -m 755 "$release/scripts" "$release/stats" "$release/dist/server" "$release/dist/assets"
install -m 644 package.json "$release/package.json"
install -m 644 scripts/serve.mjs "$release/scripts/serve.mjs"
install -m 644 scripts/ga.mjs "$release/scripts/ga.mjs"
install -m 644 scripts/stats-server.mjs "$release/scripts/stats-server.mjs"
install -m 644 stats/index.html "$release/stats/index.html"
install -m 644 stats/world-110m.json "$release/stats/world-110m.json"
install -m 644 dist/server/index.js "$release/dist/server/index.js"
install -m 644 dist/assets/demo.mp4 "$release/dist/assets/demo.mp4"
install -m 644 deploy/pisa-site.service "$unit"
if [ -f /etc/pisa-site.env ]; then
  chown root:pisa-site /etc/pisa-site.env
  chmod 640 /etc/pisa-site.env
fi
if [ -f /etc/pisa-ga.json ]; then
  chown root:pisa-site /etc/pisa-ga.json
  chmod 640 /etc/pisa-ga.json
fi
ln -s "$release" "$base/current.new"
mv -Tf "$base/current.new" "$base/current"
systemctl daemon-reload
systemctl enable pisa-site.service
systemctl restart pisa-site.service
systemctl is-active --quiet pisa-site.service
echo 'Pisa site is running on 127.0.0.1:4174; configure Caddy separately.'
