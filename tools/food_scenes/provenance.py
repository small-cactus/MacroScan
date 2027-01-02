"""Reproducible generation settings and content checks for local training bundles."""
from functools import lru_cache
import hashlib
from importlib.metadata import version
import json
from pathlib import Path
import platform
import subprocess
import sys

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
VERSION='synthetic-v0.3.0'
ESSENTIAL=('depth.npz','ground_truth.npz','mass.npz','native.exr','photo.jpg','rgb.exr',
           'scene.json','sensor.npz','solids.npz','truth.exr')


def outside_repo(destination):
    path=Path(destination).resolve()
    if path==ROOT or ROOT in path.parents:
        raise ValueError('Keep generated samples outside the app repository')
    return path


def sha256(file):
    with file.open('rb') as stream:
        return hashlib.file_digest(stream,'sha256').hexdigest()


def fingerprint():
    sources=[*sorted(HERE.glob('*.py')),*sorted(HERE.glob('*.cpp')),
             HERE/'requirements.txt',ROOT/'service/sr.json']
    checksums=[(str(f.relative_to(ROOT)),sha256(f)) for f in sources
               if f.name not in ('review.py','compare.py','motion_review.py','portion_review.py','transfer_review.py') and not f.name.startswith(('study_', 'test_'))]
    return hashlib.sha256(json.dumps(checksums).encode('utf8')).hexdigest()


@lru_cache(maxsize=1)
def versions():
    # The revision is helpful for humans. The digest also tracks
    # uncommitted local edits and works in a plain source distribution.
    try:
        def git(*args):
            return subprocess.check_output(['git','-C',str(ROOT),*args],stderr=subprocess.DEVNULL,
                                           text=True).strip()
        commit=git('rev-parse','HEAD')
        dirty=bool(git('status','--porcelain','--','tools/food_scenes','service/sr.json'))
    except (OSError,subprocess.CalledProcessError):
        commit=dirty=None
    return dict(dataset_version=VERSION,commit_sha=commit,source_dirty=dirty,source=fingerprint(),
        nutrient_table_sha256=sha256(ROOT/'service/sr.json'),architecture=platform.machine(),
        platform=sys.platform,python=platform.python_version(),
        packages={k:version(k) for k in ('bpy','numpy','OpenEXR','opencv-python-headless','pillow')})


def inventory(root):
    root=Path(root)
    data={}
    for p in sorted(root.rglob('*')):
        if p.is_symlink(): raise ValueError('Symlinks in capture directory')
        if p.is_file() and p.name!='VALIDATED':
            data[str(p.relative_to(root))]=dict(bytes=p.stat().st_size,sha256=sha256(p))
    for name in ESSENTIAL:
        if not data.get(name,{}).get('bytes'): raise ValueError('Missing capture component '+name)
    return data


def seal(root):
    hashes=inventory(root)
    path=Path(root)/'VALIDATED'
    temp=path.with_name('.validated.tmp')
    temp.write_text(json.dumps(dict(version=VERSION,files=hashes),indent=1,allow_nan=False))
    temp.replace(path)


def verify(root, expected=None):
    root=Path(root)
    marker=root/'VALIDATED'
    if not marker.is_file() or marker.is_symlink(): raise ValueError('Incomplete capture')
    if expected is not None and sha256(marker)!=expected: raise ValueError('Changed validation marker')
    saved=json.loads(marker.read_text())
    if saved['version']!=VERSION or inventory(root)!=saved['files']:
        raise ValueError('Missing or changed data in '+str(root))


def check_completed(directory,meal,layouts,views,source):
    directory=Path(directory)
    if directory.is_symlink() or (directory/'complete.json').is_symlink():
        raise ValueError('Untrusted scene path')
    saved=json.loads((directory/'complete.json').read_text())
    if meal!=saved.get('meal'): raise ValueError('Scene mismatch')
    required={(layout,k) for layout in layouts for k in range(views)}
    covered=set()
    for row in saved['frames']:
        layout,k=row['layout'],row['view']
        if (layout,k) not in required: raise ValueError('Unexpected frame or duplicate')
        required.remove((layout,k))
        rel=Path(row['path'])
        if not rel.parts or rel.is_absolute() or '..' in rel.parts or rel.parts[0]!=layout:
            raise ValueError('Invalid frame path')
        root=directory/rel
        if not root.resolve().is_relative_to(directory.resolve()) or root.resolve() in covered:
            raise ValueError('Invalid frame location')
        covered.add(root.resolve())
        verify(root,row['seal_sha256'])
        data=json.loads((root/'scene.json').read_text())
        if (any(data[name]!=meal[name] for name in ('recipe','seed','vessel')) or
                data['view']!=k or data['layout']!=layout or data['generator']['source']!=source):
            raise ValueError('Wrong manifest in completed scene')
    if required: raise ValueError('Incomplete scene')
