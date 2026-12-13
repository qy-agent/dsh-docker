"""Check the Web page using the temporary container's own login credential."""
import http.cookiejar
import json
from pathlib import Path
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request


def authenticate(engine, container, origin, output_directory):
    target = urllib.parse.urlsplit(origin)
    if target.scheme != 'http' or target.hostname not in {'127.0.0.1', 'localhost', '::1'}:
        raise ValueError('The smoke test only authenticates its local test server.')
    logs = subprocess.check_output([engine, 'logs', container], text=True, stderr=subprocess.STDOUT)
    logs = re.sub(r'\x1b\[[0-9;]*m', '', logs)
    links = re.findall(r'dsh web:\s+(https?://\S+)', logs)
    queries = [urllib.parse.urlsplit(link).query for link in links]
    queries = [query for query in queries if 'token' in urllib.parse.parse_qs(query)]
    if not queries:
        raise RuntimeError('The test server did not publish its login URL.')
    login_url = urllib.parse.urlunsplit((target.scheme, target.netloc, '/', queries[-1], ''))
    directory = Path(output_directory)
    directory.mkdir(parents=True, exist_ok=True)
    cookies_file = directory / 'cookies.txt'
    cookies = http.cookiejar.MozillaCookieJar(str(cookies_file))
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPCookieProcessor(cookies))
    try:
        with opener.open(login_url, timeout=15) as response:
            if response.status != 200:
                raise RuntimeError(f'Authenticated Web returned HTTP {response.status}.')
            body = response.read()
    except urllib.error.HTTPError as error:
        # Do not include the login URL or cookie values in failure output.
        raise RuntimeError(f'Authenticated Web returned HTTP {error.code}.') from None
    if not body:
        raise RuntimeError('Authenticated Web returned an empty page.')
    (directory / 'index.html').write_bytes(body)
    cookies.save(ignore_discard=True, ignore_expires=True)
    cookies_file.chmod(0o600)
    if not cookies:
        raise RuntimeError('The test server did not issue a browser session cookie.')
    print(f'Authenticated Web returned HTTP 200; saved {len(cookies)} temporary cookie(s).')
    # Use the installed plugin's protocol so the same test covers the upgrade baseline.
    version = subprocess.check_output([
        engine, 'exec', '--user', 'node', container, 'node', '-e',
        'const fs=require("node:fs"); console.log(JSON.parse(fs.readFileSync(process.env.DSH_HOME+'
        '"/profiles/web/node_modules/@tencent-connect/dsh-qqbot/package.json")).version);',
    ], text=True).strip()
    modern = tuple(map(int, version.split('-', 1)[0].split('.'))) >= (0, 5, 6)
    if modern:
        binding_url = urllib.parse.urljoin(origin, '/api/dsh-qqbot/bind')
        payload = {
            'type': 'client-request', 'rpcId': 'docker-smoke-bind-state', 'method': 'dsh-qqbot/bind',
            'payload': {'method': 'bind.state', 'payload': {}},
        }
        request = urllib.request.Request(binding_url, method='POST', data=json.dumps(payload).encode(), headers={
            'Content-Type': 'application/json', 'Origin': origin.rstrip('/'),
        })
        anonymous = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with anonymous.open(request, timeout=15):
                raise RuntimeError('QQ Bot binding endpoint allowed an unauthenticated request.')
        except urllib.error.HTTPError as error:
            if error.code != 401:
                raise RuntimeError(f'Anonymous QQ Bot binding endpoint returned HTTP {error.code}, expected 401.') from None
        print('QQ Bot binding endpoint rejected an unauthenticated request with HTTP 401.')
    else:
        request = urllib.parse.urljoin(origin, '/qqbot/im-qqbot/bind')
    with opener.open(request, timeout=15) as response:
        if response.status != 200:
            raise RuntimeError(f'QQ Bot binding endpoint returned HTTP {response.status}.')
        state = json.load(response)
    if modern:
        if state.get('type') != 'server-response' or state.get('rpcId') != payload['rpcId'] or state.get('result', {}).get('ok') is not True:
            raise RuntimeError('QQ Bot binding endpoint did not return a successful RPC response.')
        state = state['result'].get('value')
    if not isinstance(state, dict) or not isinstance(state.get('phase'), str):
        raise RuntimeError('QQ Bot binding endpoint did not return its binding state.')
    print('QQ Bot binding endpoint returned HTTP 200 with a binding state.')


if __name__ == '__main__':
    authenticate(*sys.argv[1:])
