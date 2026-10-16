#!/usr/bin/env python3
"""Verify and package local Store materials. Does not sign, publish or upload."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import shutil
import struct
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def package(pack, qa_report):
    metadata_path = ROOT / 'docs/app-store/metadata-en-US.json'
    metadata = json.loads(metadata_path.read_text())
    if json.loads((pack / 'Copy/metadata-en-US.json').read_text()) != metadata:
        raise ValueError('Pack copy differs from canonical metadata')
    for field, filename in [('name', 'name.txt'), ('subtitle', 'subtitle.txt'),
                            ('description', 'description.txt'), ('keywords', 'keywords.txt'),
                            ('promotionalText', 'promotional-text.txt')]:
        if (pack / 'Copy' / filename).read_text().rstrip('\n') != metadata['productPage'][field]:
            raise ValueError('Listing text differs from canonical metadata: ' + filename)
    if (pack / 'Copy/review-notes.txt').read_text().rstrip('\n') != metadata['review']['notes']:
        raise ValueError('Review text differs from canonical metadata')
    if (pack / 'Copy/PrivacyPolicy.md').read_bytes() != (ROOT / 'native/Resources/PrivacyPolicy.md').read_bytes():
        raise ValueError('Pack privacy policy differs from current bundle source')
    proof = json.loads((pack / 'Screenshots/native-render-provenance.json').read_text())
    candidate = metadata['candidate']
    if (proof['version'], proof['build']) != (candidate['version'], candidate['build']):
        raise ValueError('Screenshot candidate differs from listing')
    for path, expected in {**proof['sourceSHA256'], **proof['resourceSHA256']}.items():
        if digest(ROOT / 'native' / path) != expected:
            raise ValueError('Screenshot native input changed: ' + path)
    if digest(ROOT / 'native/Resources/Info.plist') != proof['infoPlistSHA256']:
        raise ValueError('Screenshot Info.plist changed')
    shots = sorted((pack / 'Screenshots').glob('*.png'))
    if len(shots) != 8 or {x.name for x in shots} != {x['file'] for x in proof['screenshots']}:
        raise ValueError('Screenshots must contain exactly the eight proven upload PNGs')
    for shot in shots:
        header = shot.read_bytes()[:33]
        width, height, depth, color = struct.unpack('>IIBB', header[16:26])
        if header[:8] != b'\x89PNG\r\n\x1a\n' or (width, height, depth, color) != (2560, 1600, 8, 2):
            raise ValueError('Expected opaque 8-bit RGB 2560x1600 PNG: ' + shot.name)
        expected = next(x['sha256'] for x in proof['screenshots'] if x['file'] == shot.name)
        if digest(shot) != expected:
            raise ValueError('Screenshot hash mismatch: ' + shot.name)
    if qa_report.is_file():
        shutil.copyfile(qa_report, pack / 'Compliance/QA-status-snapshot.txt')
    files = sorted(x for x in pack.rglob('*') if x.is_file() and x.name != 'manifest.json')
    if any(x.is_symlink() for x in files):
        raise ValueError('Material pack must not include symbolic links')
    manifest = {
        'schemaVersion': 1,
        'preparedAtUTC': datetime.datetime.now(datetime.timezone.utc).isoformat(),
        'status': 'PREPARED_DRAFT_MATERIALS_NOT_FOR_SUBMISSION',
        'candidate': candidate,
        'submissionReady': False,
        'businessModel': metadata['businessModel'],
        'canonicalMetadataSHA256': digest(metadata_path),
        'screenshotCount': len(shots),
        'screenshotOrder': [x.name for x in shots],
        'screenshotsNativeSourceMatched': True,
        'screenshotsDistributionSignedProductMatched': False,
        'reviewOnlyAssets': [str(x.relative_to(pack)) for x in sorted((pack / 'Assets').glob('*NOT-FOR-UPLOAD*'))],
        'distributionBinaryIncluded': False,
        'published': False, 'uploaded': False, 'submitted': False,
        'pendingGates': metadata['pendingGates'],
        'files': [{'path': str(x.relative_to(pack)), 'bytes': x.stat().st_size,
                   'sha256': digest(x)} for x in files],
    }
    (pack / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    destination = pack.parent / (pack.name + '.zip')
    with zipfile.ZipFile(destination, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for file in sorted(x for x in pack.rglob('*') if x.is_file()):
            archive.write(file, str(Path(pack.name) / file.relative_to(pack)))
    with zipfile.ZipFile(destination) as archive:
        if archive.testzip() is not None:
            raise ValueError('ZIP integrity check failed')
        for file in files + [pack / 'manifest.json']:
            name = str(Path(pack.name) / file.relative_to(pack))
            if hashlib.sha256(archive.read(name)).hexdigest() != digest(file):
                raise ValueError('ZIP member differs from material file: ' + name)
    receipt = {'zip': str(destination.relative_to(ROOT)), 'bytes': destination.stat().st_size,
               'sha256': digest(destination), 'filesVerified': len(files) + 1,
               'screenshotsVerified': len(shots), 'submissionReady': False}
    (destination.parent / (destination.name + '.sha256')).write_text(receipt['sha256'] + '  ' + destination.name + '\n')
    print(json.dumps(receipt, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack', type=Path, default=ROOT / 'docs/app-store/submission-pack-0.4.81-137-2026-10-16')
    parser.add_argument('--qa-report', type=Path, default=ROOT / 'docs/qa/app-store-readiness-2026-10-16/REPORT.txt')
    args = parser.parse_args()
    package(args.pack, args.qa_report)
