set -euo pipefail
# Only for this disposable, non-distributed emulator build.
test "$GITHUB_REF" = refs/heads/qa/android-history-111
main=android/app/src/main
mkdir -p "$main/res/raw" "$main/res/xml"
ca="$main/res/raw/lab_ca.pem"
openssl req -x509 -nodes -newkey rsa:2048 -keyout "$RUNNER_TEMP/ca.key" -out "$ca" -days 1 -subj /CN=TraceLab -addext basicConstraints=critical,CA:TRUE,pathlen:0 -addext keyUsage=critical,keyCertSign,cRLSign -addext subjectKeyIdentifier=hash 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$RUNNER_TEMP/host.key" -out "$RUNNER_TEMP/host.csr" -subj /CN=localhost 2>/dev/null
openssl x509 -req -in "$RUNNER_TEMP/host.csr" -CA "$ca" -CAkey "$RUNNER_TEMP/ca.key" -set_serial 2 -out "$RUNNER_TEMP/host.pem" -days 1 -extfile <(printf "subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nauthorityKeyIdentifier=keyid:always\nsubjectKeyIdentifier=hash\n")
cp "$ca" "$RUNNER_TEMP/lab_ca.pem"
openssl verify -x509_strict -purpose sslserver -verify_hostname localhost -CAfile "$ca" "$RUNNER_TEMP/host.pem"
# rustls-platform-verifier already declares this XML resource in its manifest.
# Keep system trust outside the exact localhost domain in the disposable guest.
test ! -e "$main/res/xml/network_security_config.xml"
aar="$RUNNER_TEMP/verifier.aar"
curl -fsSL --max-time 45 https://raw.githubusercontent.com/rustls/rustls-platform-verifier/maven-archive/android-release-support/maven/org/rustls/rustls-platform-verifier/0.2.0/rustls-platform-verifier-0.2.0.aar -o "$aar"
echo "aa021794230fbc2f0be355999e2cf67398dd563de066a2e17001ffbd0b69101b  $aar" | sha256sum -c -
unzip -p "$aar" res/xml/network_security_config.xml | sed '/<\/network-security-config>/d' > "$main/res/xml/network_security_config.xml"
cat >> "$main/res/xml/network_security_config.xml" <<'XML'
 <domain-config cleartextTrafficPermitted="false">
  <domain includeSubdomains="false">localhost</domain>
  <trust-anchors><certificates src="@raw/lab_ca"/></trust-anchors>
 </domain-config>
</network-security-config>
XML
python3 -m venv "$RUNNER_TEMP/lab"
"$RUNNER_TEMP/lab/bin/pip" install -q matrix-synapse==1.167.1 imageio-ffmpeg
ln -s "$("$RUNNER_TEMP/lab/bin/python" -c 'import imageio_ffmpeg as f;print(f.get_ffmpeg_exe())')" "$RUNNER_TEMP/lab/bin/ffmpeg"
