#!/usr/bin/env python3
"""Render the editable Blender walkthrough as the app's transparent 2× sprite sheet.

Requires Blender 5.2+ and Pillow. Run this script after editing the .blend file.
The seven named gestures each use 16 action frames followed by an 8-frame response, with a fixed orthographic
camera, orientation and baseline so the native guide can transition between them.
"""
import argparse
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageChops

DESIGN = Path(__file__).resolve().parent
RESOURCE = DESIGN.parents[1] / 'Resources' / 'DaBinWalkthroughRobot.png'
SCENE = DESIGN / 'DaBinWalkthrough.blend'
ACTIONS = ('greet', 'point', 'carry', 'remind', 'listen', 'celebrate', 'notebook')
COLUMNS = 24
TILE = 128


def configured_blender():
    executable = shutil.which('blender')
    if executable:
        return executable
    mac = Path('/Applications/Blender.app/Contents/MacOS/Blender')
    return str(mac) if mac.is_file() else 'blender'


def pack(frames, output):
    sheet = Image.new('RGBA', (COLUMNS * TILE, len(ACTIONS) * TILE))
    for row, action in enumerate(ACTIONS):
        previous = None
        poses = set()
        for column in range(COLUMNS):
            number = row * COLUMNS + column + 1
            with Image.open(frames / f'frame-{number:04d}.png') as source:
                if source.mode != 'RGBA' or source.size != (256, 256):
                    raise ValueError(f'{action} frame {number} is not a 256px RGBA render')
                tile = source.resize((TILE, TILE), Image.Resampling.LANCZOS)
            silhouette = tile.getchannel('A').point(lambda alpha: 255 if alpha > 24 else 0)
            bounds = silhouette.getbbox()
            if not bounds or min(bounds[:2]) < 1 or max(bounds[2:]) >= TILE:
                raise ValueError(f'{action} frame {number} is missing or clipped: {bounds}')
            poses.add(silhouette.tobytes())
            if previous is not None and ImageChops.difference(tile, previous).convert('RGB').getbbox() is None:
                raise ValueError(f'{action} has duplicate adjacent rendered frames at {number}')
            previous = tile
            sheet.paste(tile, (column * TILE, row * TILE))
        if len(poses) < COLUMNS // 2:
            raise ValueError(f'{action} has too few distinct silhouettes')
    # Write only the complete verified asset; a failed render keeps the previous build usable.
    with tempfile.NamedTemporaryFile(dir=output.parent, prefix=output.stem, suffix='.png', delete=False) as tmp:
        temp = Path(tmp.name)
    try:
        sheet.save(temp, format='PNG', optimize=True)
        os.chmod(temp, 0o644)
        temp.replace(output)
    finally:
        temp.unlink(missing_ok=True)
    print(f'{len(ACTIONS) * COLUMNS} native poses, {sheet.width}×{sheet.height}, {output.stat().st_size:,} bytes')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--blender', default=configured_blender())
    parser.add_argument('--from-frames', type=Path, help='Repack frames already rendered from this scene')
    parser.add_argument('--output', type=Path, default=RESOURCE)
    args = parser.parse_args()
    if args.from_frames is not None:
        pack(args.from_frames, args.output)
        return
    with tempfile.TemporaryDirectory(prefix='dabin-walkthrough-') as directory:
        frames = Path(directory)
        subprocess.run([args.blender, '--background', '--factory-startup', str(SCENE),
                        '--render-output', str(frames / 'frame-'), '--render-format', 'PNG', '--render-anim'],
                       check=True)
        pack(frames, args.output)


if __name__ == '__main__':
    main()
