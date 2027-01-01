set -euo pipefail
# Only for this disposable, non-distributed emulator build.
test "$GITHUB_REF" = refs/heads/qa/android-history-111
main=android/app/src/main
mkdir -p "$main/res/raw" "$main/res/xml"
ca="$main/res/raw/lab_ca.pem"
openssl req -x509 -nodes -newkey rsa:2048 -keyout "$RUNNER_TEMP/ca.key" -out "$ca" -days 1 -subj /CN=TraceLab -addext basicConstraints=critical,CA:TRUE 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$RUNNER_TEMP/host.key" -out "$RUNNER_TEMP/host.csr" -subj /CN=localhost 2>/dev/null
openssl x509 -req -in "$RUNNER_TEMP/host.csr" -CA "$ca" -CAkey "$RUNNER_TEMP/ca.key" -set_serial 2 -out "$RUNNER_TEMP/host.pem" -days 1 -extfile <(printf "subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n")
openssl verify -verify_hostname localhost -CAfile "$ca" "$RUNNER_TEMP/host.pem"
# rustls-platform-verifier already declares this XML resource in its manifest.
# Keep system trust outside the exact localhost domain in the disposable guest.
test ! -e "$main/res/xml/network_security_config.xml"
cat > "$main/res/xml/network_security_config.xml" <<'XML'
<network-security-config>
 <base-config cleartextTrafficPermitted="false">
  <trust-anchors><certificates src="system"/></trust-anchors>
 </base-config>
 <domain-config cleartextTrafficPermitted="false">
  <domain includeSubdomains="false">localhost</domain>
  <trust-anchors><certificates src="@raw/lab_ca"/></trust-anchors>
 </domain-config>
</network-security-config>
XML
python3 -m venv "$RUNNER_TEMP/lab"
"$RUNNER_TEMP/lab/bin/pip" install -q matrix-synapse==1.167.1 imageio-ffmpeg
ln -s "$("$RUNNER_TEMP/lab/bin/python" -c 'import imageio_ffmpeg as f;print(f.get_ffmpeg_exe())')" "$RUNNER_TEMP/lab/bin/ffmpeg"
