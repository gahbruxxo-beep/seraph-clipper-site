from base64 import b64decode
from hashlib import sha256
from html.parser import HTMLParser
import json
from pathlib import Path
from urllib.parse import urlsplit, unquote
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]


def carregar(n):
    return json.loads((ROOT / n).read_text(encoding='utf-8-sig'))


def digest(n, esperado):
    assert sha256((ROOT / n).read_bytes()).hexdigest() == esperado, str(n)


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = []

    def handle_starttag(self, tag, attrs):
        d = dict(attrs)
        if d.get('id'):
            assert d['id'] not in self.ids, d['id']
            self.ids.add(d['id'])
        self.links.extend(d[k] for k in ('href', 'src') if d.get(k))


visus = carregar('visustv/versao.json')
android = visus['android']
digest(android['arquivo'], android['sha256'])
with ZipFile(ROOT / android['arquivo']) as z:
    assert z.testzip() is None and 'AndroidManifest.xml' in z.namelist()
assert android['versionCode'] > 0
pc = visus['pc']
assert urlsplit(pc['url']).hostname == 'github.com' and len(bytes.fromhex(pc['sha256'])) == 32

with ZipFile(ROOT / 'download/RokuVisusTV.zip') as z:
    assert z.testzip() is None and any(n.split('/')[-1] == 'manifest' for n in z.namelist())
wattcha = carregar('wattcha/versao.json')
digest('wattcha/Wattcha.ps1', wattcha['sha256'])
assert len(b64decode(wattcha['assinatura'], validate=True)) >= 128
assert (ROOT / 'wattcha/Wattcha-Instalador.exe').open('rb').read(2) == b'MZ'

contagem = 0
for p in sorted(ROOT.glob('*.html')):
    parser = Links()
    parser.feed(p.read_text(encoding='utf-8'))
    for link in parser.links:
        u = urlsplit(link)
        if not (u.scheme or u.netloc):
            alvo = (ROOT / unquote(u.path.lstrip('/'))) if u.path else p
            assert alvo.exists(), (p.name, link)
            if alvo == p and u.fragment:
                assert unquote(u.fragment) in parser.ids, (p.name, link)
            contagem += 1
print(f'Distribuição Android, Roku, Wattcha, manifesto Windows e {contagem} referências locais: OK')
