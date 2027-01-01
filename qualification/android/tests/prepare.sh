set -euo pipefail
# Only for this disposable, non-distributed emulator build.
test "$GITHUB_REF" = refs/heads/qa/restore-dev114
main=android/app/src/main
mkdir -p "$main/res/raw" "$main/res/xml"
ca="$main/res/raw/lab_ca.pem"
openssl req -x509 -nodes -newkey rsa:2048 -keyout "$RUNNER_TEMP/ca.key" -out "$ca" -days 1 -subj /CN=TraceLab -addext basicConstraints=critical,CA:TRUE,pathlen:0 -addext keyUsage=critical,keyCertSign,cRLSign -addext subjectKeyIdentifier=hash 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$RUNNER_TEMP/host.key" -out "$RUNNER_TEMP/host.csr" -subj /CN=localhost 2>/dev/null
openssl x509 -req -in "$RUNNER_TEMP/host.csr" -CA "$ca" -CAkey "$RUNNER_TEMP/ca.key" -set_serial 2 -out "$RUNNER_TEMP/host.pem" -days 1 -extfile <(printf "subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nauthorityKeyIdentifier=keyid:always\nsubjectKeyIdentifier=hash\n")
cp "$ca" "$RUNNER_TEMP/lab_ca.pem"
openssl verify -x509_strict -purpose sslserver -verify_hostname localhost -CAfile "$ca" "$RUNNER_TEMP/host.pem"
# Restrict the synthetic host to the fixture CA. No change to Android system trust.
cp "$ca" qualification/android/src/lab-ca.pem
python3 - <<'PY'
from pathlib import Path
p=Path("qualification/android/src/lib.rs")
s=p.read_text()
old='let c=Client::builder().handle_refresh_tokens().homeserver_url(&server)'
assert s.count(old)==1
p.write_text(s.replace(old,'''let builder=Client::builder();
 let builder=if server=="https://localhost:18443" {
   let ca=matrix_sdk::reqwest::Certificate::from_pem(include_bytes!("lab-ca.pem"))?;
   builder.add_root_certificates(vec![ca]).disable_built_in_root_certificates()
 }else{builder};
 let c=builder.handle_refresh_tokens().homeserver_url(&server)'''))
PY
python3 -m venv "$RUNNER_TEMP/lab"
"$RUNNER_TEMP/lab/bin/pip" install -q matrix-synapse==1.167.1 imageio-ffmpeg
ln -s "$("$RUNNER_TEMP/lab/bin/python" -c 'import imageio_ffmpeg as f;print(f.get_ffmpeg_exe())')" "$RUNNER_TEMP/lab/bin/ffmpeg"
