#!/usr/bin/env python3
"""Repack an official Encore Lite rootless .deb with a freshly built EncoreApps16.dylib."""
import argparse
import hashlib
import io
import lzma
import re
import tarfile
from pathlib import Path

TIME = 1797984000
TARGET_MEMBER = './var/jb/usr/lib/encore-lite/EncoreApps16.dylib'
TARGET_MD5_PATH = 'var/jb/usr/lib/encore-lite/EncoreApps16.dylib'


def parse_ar(data: bytes) -> dict[str, bytes]:
    if not data.startswith(b'!<arch>\n'):
        raise ValueError('Not a valid ar/.deb archive')
    out = {}
    pos = 8
    while pos < len(data):
        header = data[pos:pos + 60]
        if len(header) < 60 or header[58:60] != b'`\n':
            raise ValueError(f'Malformed ar header at {pos}')
        name = header[0:16].decode('ascii').strip().rstrip('/')
        size = int(header[48:58].decode('ascii').strip())
        pos += 60
        out[name] = data[pos:pos + size]
        pos += size + (size % 2)
    return out


def build_tar_xz(entries: list[tuple[tarfile.TarInfo, bytes | None]]) -> bytes:
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode='w', format=tarfile.GNU_FORMAT) as tar:
        for info, payload in entries:
            tar.addfile(info, io.BytesIO(payload) if payload is not None else None)
    return lzma.compress(raw.getvalue(), preset=9)


def repack(orig_deb: Path, new_dylib: Path, out_deb: Path, version_suffix: str, new_patcher: Path | None = None) -> None:
    members = parse_ar(orig_deb.read_bytes())
    if 'control.tar.xz' not in members or 'data.tar.xz' not in members:
        raise ValueError(f'Unexpected deb members: {sorted(members)}')

    replacements = {
        TARGET_MD5_PATH: new_dylib.read_bytes(),
    }
    if new_patcher is not None:
        replacements['var/jb/usr/bin/encore-patch'] = new_patcher.read_bytes()
    md5_map = {k: hashlib.md5(v).hexdigest() for k, v in replacements.items()}

    # Rebuild data.tar.xz replacing target binaries in place
    data_entries: list[tuple[tarfile.TarInfo, bytes | None]] = []
    replaced: set[str] = set()
    total_bytes = 0
    with tarfile.open(fileobj=io.BytesIO(lzma.decompress(members['data.tar.xz'])), mode='r:') as tar:
        for m in tar.getmembers():
            info = tarfile.TarInfo(m.name)
            info.mode = m.mode
            info.uid = m.uid
            info.gid = m.gid
            info.uname = m.uname
            info.gname = m.gname
            info.mtime = m.mtime
            info.type = m.type
            info.linkname = m.linkname
            if m.isfile():
                rel = m.name.lstrip('./')
                if rel in replacements:
                    payload = replacements[rel]
                    info.size = len(payload)
                    info.mode = 0o755
                    replaced.add(rel)
                else:
                    payload = tar.extractfile(m).read()
                    info.size = len(payload)
                total_bytes += info.size
                data_entries.append((info, payload))
            else:
                info.size = 0
                data_entries.append((info, None))

    missing_targets = set(replacements) - replaced
    if missing_targets:
        raise ValueError(f'Did not find {sorted(missing_targets)} inside {orig_deb}')

    new_data_xz = build_tar_xz(data_entries)

    # Rebuild control.tar.xz updating Version, Installed-Size, and md5sums
    ctrl_entries: list[tuple[tarfile.TarInfo, bytes | None]] = []
    new_version = None
    with tarfile.open(fileobj=io.BytesIO(lzma.decompress(members['control.tar.xz'])), mode='r:') as tar:
        for m in tar.getmembers():
            info = tarfile.TarInfo(m.name)
            info.mode = m.mode
            info.uid = m.uid
            info.gid = m.gid
            info.uname = m.uname
            info.gname = m.gname
            info.mtime = m.mtime
            info.type = m.type
            info.linkname = m.linkname
            if m.isfile():
                payload = tar.extractfile(m).read()
                base = m.name.lstrip('./')
                if base == 'control':
                    text = payload.decode('utf-8')
                    m_ver = re.search(r'^Version:\s*(\S+)', text, re.M)
                    if not m_ver:
                        raise ValueError('No Version field in control')
                    new_version = m_ver.group(1) + version_suffix
                    text = re.sub(r'^Version:\s*\S+', f'Version: {new_version}', text, count=1, flags=re.M)
                    installed_kb = total_bytes // 1024
                    if re.search(r'^Installed-Size:', text, re.M):
                        text = re.sub(r'^Installed-Size:\s*\d+', f'Installed-Size: {installed_kb}', text, count=1, flags=re.M)
                    else:
                        text = text.rstrip('\n') + f'\nInstalled-Size: {installed_kb}\n'
                    payload = text.encode('utf-8')
                elif base == 'md5sums':
                    lines = payload.decode('utf-8').splitlines()
                    updated = []
                    hits: set[str] = set()
                    for line in lines:
                        matched = next((p for p in md5_map if line.endswith('  ' + p)), None)
                        if matched:
                            updated.append(f'{md5_map[matched]}  {matched}')
                            hits.add(matched)
                        else:
                            updated.append(line)
                    for p, h in md5_map.items():
                        if p not in hits:
                            updated.append(f'{h}  {p}')
                    payload = ('\n'.join(updated) + '\n').encode('utf-8')
                info.size = len(payload)
                ctrl_entries.append((info, payload))
            else:
                info.size = 0
                ctrl_entries.append((info, None))

    new_ctrl_xz = build_tar_xz(ctrl_entries)

    deb = bytearray(b'!<arch>\n')
    for name, payload in (('debian-binary', members['debian-binary']),
                          ('control.tar.xz', new_ctrl_xz),
                          ('data.tar.xz', new_data_xz)):
        deb += f'{name:<16}{TIME:<12}0     0     100644  {len(payload):<10}`\n'.encode('ascii')
        deb += payload
        if len(payload) % 2:
            deb += b'\n'

    out_deb.parent.mkdir(parents=True, exist_ok=True)
    out_deb.write_bytes(bytes(deb))
    print(f'Wrote {out_deb} ({len(deb)} bytes, Version: {new_version}, replaced: {sorted(md5_map)})')


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--orig', type=Path, required=True)
    ap.add_argument('--dylib', type=Path, required=True)
    ap.add_argument('--patcher', type=Path, default=None)
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--suffix', default='+ios26')
    args = ap.parse_args()
    repack(args.orig, args.dylib, args.out, args.suffix, args.patcher)


if __name__ == '__main__':
    main()
