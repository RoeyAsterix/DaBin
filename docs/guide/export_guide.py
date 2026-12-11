"""Export the maintained guide without modifying historical release packets."""
import argparse
from pathlib import Path
import shutil

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    source = Path(__file__).resolve().parent
    target = args.output.resolve()
    if target == source or source in target.parents or target in source.parents:
        parser.error('Choose a separate output directory, outside the guide source.')
    target.mkdir(parents=True, exist_ok=True)
    content = (source / 'index.html').read_text()
    for name in ['DaBin-Quick-Guide.pdf', 'DaBin-reMarkable-Quick-Guide.pdf']:
        shutil.copy2(source.parent / name, target / name)
        content = content.replace('../' + name, name)
    (target / 'index.html').write_text(content)
    for name in ['guide.css', 'guide.js', 'robot-greeting.png']:
        shutil.copy2(source / name, target / name)
    shutil.copytree(source / 'assets', target / 'assets', dirs_exist_ok=True)
    print(target)

if __name__ == '__main__':
    main()
