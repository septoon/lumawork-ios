#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lumawork-speed-upload.XXXXXX")"
server_pid=""
cleanup() {
    if [[ -n "$server_pid" ]]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$test_dir"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=LumaWork Loopback Fixture CA' \
    -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -keyout "$test_dir/ca.key" -out "$test_dir/ca.pem" >/dev/null 2>&1
openssl req -new -newkey rsa:2048 -nodes -subj '/CN=localhost' \
    -keyout "$test_dir/server.key" -out "$test_dir/server.csr" >/dev/null 2>&1
printf '%s\n' 'subjectAltName=DNS:localhost' 'basicConstraints=critical,CA:FALSE' \
    'keyUsage=critical,digitalSignature,keyEncipherment' 'extendedKeyUsage=serverAuth' > "$test_dir/extensions"
openssl x509 -req -in "$test_dir/server.csr" -CA "$test_dir/ca.pem" -CAkey "$test_dir/ca.key" \
    -CAcreateserial -days 1 -extfile "$test_dir/extensions" -out "$test_dir/server.pem" >/dev/null 2>&1
openssl x509 -in "$test_dir/ca.pem" -outform DER -out "$test_dir/ca.der"

# Compile the application code with a trust anchor scoped to the HTTPS fixture.
python3 - "$test_dir/Measurement.swift" <<'PY'
from pathlib import Path
import sys

source = Path('LumaWork/LumaWork/EngineerNetworkSpeedTest.swift').read_text()
session = 'URLSession(configuration: configuration)'
task_metrics = '        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics)'
assert source.count(session) == source.count(task_metrics) == 1
source = source.replace(session, 'URLSession(configuration: configuration, delegate: SpeedFixtureTrust(), delegateQueue: nil)')
source = source.replace(task_metrics, '''        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            SpeedFixtureTrust().urlSession(session, didReceive: challenge, completionHandler: completionHandler)
        }

''' + task_metrics)
Path(sys.argv[1]).write_text(source)
PY

cat > "$test_dir/server.mjs" <<'JS'
import { createSecureServer } from 'node:http2';
import { readFileSync, writeFileSync } from 'node:fs';

const dir = process.argv[2];
const payload = Buffer.alloc(4_000_000);
const server = createSecureServer({
    key: readFileSync(dir + '/server.key'),
    cert: readFileSync(dir + '/server.pem'),
}, (request, response) => {
    if (request.headers.authorization !== 'Bearer fixture-speed-session') {
        response.writeHead(401).end();
    } else if (request.url === '/latency') {
        response.writeHead(204).end();
    } else if (request.url === '/download?bytes=4000000') {
        response.writeHead(200, { 'Content-Length': payload.length }).end(payload);
    } else if (request.method === 'POST' && request.url === '/upload?bytes=2000000') {
        let received = 0;
        request.on('data', data => { received += data.length; });
        request.on('end', () => {
            const complete = request.httpVersion === '2.0' && received === 2_000_000;
            if (complete) console.log('accepted-upload');
            response.writeHead(complete ? 204 : 400).end();
        });
    } else {
        response.writeHead(404).end();
    }
});
server.listen(0, '127.0.0.1', () => writeFileSync(dir + '/port', String(server.address().port)));
JS

xcrun swiftc -swift-version 6 "$test_dir/Measurement.swift" LumaWork/Tests/test-network-speed-upload.swift -o "$test_dir/test"
node "$test_dir/server.mjs" "$test_dir" > "$test_dir/server.log" &
server_pid=$!
for _ in {1..10}; do
    [[ -s "$test_dir/port" ]] && break
    sleep 1
done
port="$(cat "$test_dir/port")"
"$test_dir/test" "https://localhost:$port" "$test_dir/ca.der"
[[ "$(awk '$0 == "accepted-upload" { count++ } END { print count+0 }' "$test_dir/server.log")" == 4 ]]
printf '%s\n' 'PASS: two measurements and four accepted HTTP/2 upload bodies'
