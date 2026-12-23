#!/usr/bin/env python3
"""Compile the checked-in Stitch file into native palettes and the two WebKit views.

Requires Python 3 and PyYAML only when changing the design. The app has
no build-time package manager step. Run with --check to catch token drift.
"""
import argparse
import json
import re
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / 'Editroom' / 'UI'
WEB = ROOT / 'WebContent'
SOURCE = ROOT / 'DESIGN.md'
THEMES = ('dark', 'grey', 'amber', 'light')
DATA = yaml.safe_load(SOURCE.read_text(encoding='utf-8').split('---\n', 2)[1])


def px(value):
    if not re.fullmatch(r'\d+px', value):
        raise ValueError(value)
    return int(value[:-2])


def swift_color(value):
    if not re.fullmatch(r'#[0-9a-fA-F]{6}', value):
        raise ValueError(value)
    return '0x' + value[1:]


def luminance(color):
    def channel(x):
        v = int(x, 16) / 255
        return v / 12.92 if v <= .04045 else ((v + .055) / 1.055)**2.4
    return sum(channel(color[i:i+2])*w for i, w in [(1,.2126), (3,.7152), (5,.0722)])


def contrast(a, b):
    x, y = sorted([luminance(a), luminance(b)])
    return (y + .05) / (x + .05)


def validate():
    colors = DATA['colors']
    # These pairs are actually used, including text on always-dark media in Light.
    tests = []
    for name in THEMES:
        values = dict(colors[name], clipInk=colors['media']['clipInk'])
        if values.keys() != (set(colors['dark']) | {'clipInk'}):
            raise ValueError('Mismatched themes ' + name)
        for label, surfaces, target in (
                ('text','bg panel field raised well button buttonHover control sheet',4.5),
                ('textDim','bg panel raised field button sheet',4.5),
                ('textFaint','bg panel field raised',4.5),
                ('chip','panel button buttonHover',4.5),
                ('onText','text',4.5),
                ('sheetLabel','sheet sheetField',4.5),
                ('accentLabel','bg panel raised',4.5),
                ('clipInk','video audio textClip offline',4.5),
                ('review','panel lane laneAlt raised',4.5),
                ('focus','panel field sheet raised',3.0),
                ('accent','panel lane laneAlt',3.0)):
            for surface in surfaces.split():
                score = contrast(values[label],values[surface])
                tests.append(score)
                if score < target:
                    raise ValueError(f'{name}.{label} on {surface}: {score:.2f} < {target}')
    print(f'{len(tests)} theme contrast checks passed')


def swift():
    lines = ['// Generated from DESIGN.md by scripts/design-system.py. Do not edit.',
             'import SwiftUI', 'import AppKit', '', 'extension Palette {']
    for theme in THEMES:
        lines.append(f'    static let {theme} = Palette(')
        values = []
        for name, value in DATA['colors'][theme].items():
            if name in ('stroke', 'hover'):
                if value[:7] != DATA['colors'][theme]['ink']:
                    raise ValueError('The overlay must be a tint of the theme ink')
                continue
            values.append(f'{name}: {swift_color(value)}')
            if name == 'ink':
                for tint in ('stroke','hover'):
                    byte = int(DATA['colors'][theme][tint][-2:], 16)
                    values.append(f'{tint}Alpha: {byte}.0 / 255')
        lines.append('        ' + ',\n        '.join(', '.join(values[i:i+4]) for i in range(0,len(values),4)) + ')')
    lines.extend(['}', '', 'enum WorkspaceTokens {'])
    for group,key in [('Space','spacing'),('Radius','rounded')]:
        lines.append('    enum '+group+' {')
        for name,value in DATA[key].items():
            lines.append(f'        static let {name}: CGFloat = {px(value)}')
        lines.append('    }')
    lines.append('    enum Media {')
    for name,value in DATA['colors']['media'].items():
        lines.append(f'        static let {name}: UInt32 = {swift_color(value)}')
    lines.append('    }')
    lines.append('    enum TypeSize {')
    for name,props in DATA['typography'].items():
        lines.append(f"        static let {name}: CGFloat = {px(props['fontSize'])}")
        lines.append(f"        static let {name}Line: CGFloat = {px(props['lineHeight'])}")
    lines.extend(['    }','    enum Duration {'])
    for name,props in DATA['motion'].items():
        key = re.sub(r'-(.)',lambda x:x[1].upper(),name)
        duration = int(props['duration'][:-2])
        if duration > 200:
            raise ValueError('Workspace transitions must remain brief.')
        lines.append(f'        static let {key}: Double = {duration} / 1000.0')
    lines.extend(['    }','}', ''])
    return '\n'.join(lines)


def css():
    lines = ['/* Generated from DESIGN.md by scripts/design-system.py. */', ':root {']
    for name,props in DATA['typography'].items():
        lines.append(f"  --er-{name}:{props['fontSize']}; --er-{name}-line:{props['lineHeight']};")
    for group,key in [('space','spacing'),('radius','rounded')]:
        for name,value in DATA[key].items():
            lines.append(f'  --er-{group}-{name}:{value};')
    for name,props in DATA['motion'].items():
        lines.append(f"  --er-{name}:{props['duration']} {props['timingFunction']};")
    return '\n'.join(lines + ['}', ''])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check',action='store_true')
    args = parser.parse_args()
    validate()
    for path, value in [(UI/'WorkspaceTokens.swift',swift()),(WEB/'workspace.css',css())]:
        if args.check:
            if not path.exists() or path.read_text() != value:
                raise SystemExit(f'{path.name} is out of date. Run python3 scripts/design-system.py.')
        else:
            path.write_text(value)
    print('Editroom design tokens OK')


if __name__ == '__main__':
    main()
