#!/usr/bin/env python3
"""Export Editroom's browser reference bundle to a NEW Open Artifacts project folder.

No implicit edits to an installed design system. Use --check to compare a live
copy against this checkout, or review a fresh export before merging changes.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import tempfile

import yaml

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'DesignSystem'
THEMES = {'dark': '深色', 'grey': '灰色', 'amber': '琥珀', 'light': '浅色'}
DATA = yaml.safe_load((ROOT / 'DESIGN.md').read_text().split('---\n', 2)[1])
COLORS = dict(
    bg='剪辑区底色', panel='工作面板', lane='轨道底色', laneAlt='相邻轨道', raised='浮起的操作面',
    field='可输入区域', ink='最高对比图标', text='主文字与主按钮', textDim='辅助文字和图标',
    textFaint='紧凑次要文字', onText='主按钮文字', accent='播放头与当前工具', video='视频块',
    audio='音频块', textClip='字幕与文字块', clipStroke='片段边界', offline='缺失媒体的底色',
    hint='操作提示', well='选中区域', control='分段控件选中项', button='操作背景', buttonHover='鼠标悬停',
    transport='播放控件区域', outline='面板分隔', meterLow='音量低值', chip='次要实底按钮',
    sheet='独立弹窗', sheetField='弹窗输入', sheetFieldHover='弹窗悬停', sheetFieldStroke='输入描边',
    sheetLabel='弹窗辅助文字', review='素材有更新，搭配轮廓与图标', focus='键盘焦点',
    accentLabel='可阅读的强调文字', stroke='细边界', hover='悬停叠色')
TYPOGRAPHY = {
    'title': ('项目标题', '人物访谈'), 'heading': ('面板标题', '访谈原版'),
    'prose': ('阅读文稿', '以前要把录音从头再听一遍。'), 'reading': ('字幕和对话', '半小时就能交出第一版'),
    'control': ('按钮与菜单', '加入时间线'), 'support': ('来源与说明', '采访原片 · 4.2 秒'),
    'time': ('时间与帧数', '00:06:38:04'), 'micro': ('角标', '原声')
}


def kebab(name):
    return re.sub(r'[A-Z]', lambda s: '-'+s[0].lower(), name)


def command(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT).strip()


def icons():
    source = (ROOT / 'Editroom/UI/Theme.swift').read_text()
    shape = re.search(r'^struct LineIcon: Shape \{.*?^\}', source, re.M | re.S).group()
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / 'main.swift'
        path.write_text('import SwiftUI\n'+shape+'\n'+(SRC / 'export-icons.swift').read_text())
        return json.loads(command('swift', str(path)))


def tokens(meta):
    colors = DATA['colors']
    assert set(COLORS) == set(colors['dark'])
    palette = [dict(name=kebab(key), value={t: colors[t][key] for t in THEMES}, usage=desc)
               for key, desc in COLORS.items()]
    meanings = ['恒定画布', '画面叠字', '警示', '入出点范围', '视频标记', '声音标记', '字幕标记', '纯色标记']
    for (key, value), desc in zip(colors['media'].items(), meanings, strict=True):
        palette.append(dict(name='media-'+kebab(key), value=value, usage=desc))
    fonts = dict(sans='-apple-system, BlinkMacSystemFont, "PingFang SC", system-ui, sans-serif',
                 mono='"SF Mono", ui-monospace, Menlo, monospace')
    groups = []
    for family, desc in [('sans','界面与正文'),('mono','时间与数字')]:
        styles = []
        for key, info in DATA['typography'].items():
            if (key == 'time') != (family == 'mono'):
                continue
            use, sample = TYPOGRAPHY[key]
            styles.append(dict(name=key, sample=sample, usage=use, **{k:v for k,v in info.items() if k != 'fontFamily'}))
        groups.append(dict(name=desc, family=family, styles=styles))

    def values(key, prefix, usages):
        return {'tokens':[dict(name=prefix+'-'+name, value=value, usage=use)
                          for (name,value),use in zip(DATA[key].items(), usages.split(), strict=True)]}

    motion = []
    for key, value in DATA['motion'].items():
        motion.append(dict(name='motion-'+key, value=value['duration'], usage=value['timingFunction']))
        motion.append(dict(name='ease-'+key, value=value['timingFunction'], usage='缓动 · '+key))
    return dict(name='Editroom', version=1, meta=meta,
                color=dict(themes=[dict(id=t,name=n) for t,n in THEMES.items()], tokens=palette),
                type=dict(fonts=[], families=fonts, groups=groups),
                spacing=values('spacing','space','分隔 紧邻 图文 项间 内边距 分区 正文 紧凑点击 常用点击 行高 工具入口'),
                radius=values('rounded','radius','片段 按钮 输入框 工具格 卡片 浮层 主操作'),
                motion=dict(tokens=motion, note='跟随与浮层尊重系统减少动态效果。拖动与逐帧操作即时响应。'))


def dump(data):
    return json.dumps(data, ensure_ascii=False, indent=2)+'\n'


def build(folder, check):
    index_path = folder / 'design-system.json'
    previous = json.loads(index_path.read_text()) if index_path.is_file() else {}
    if check:
        if previous.get('namespace') != 'Editroom':
            raise SystemExit('Missing Editroom design system')
    elif folder.exists() and any(folder.iterdir()):
        raise SystemExit('Destination is not empty. Export to a new folder and compare.')
    now = datetime.now(timezone.utc).isoformat(timespec='seconds').replace('+00:00','Z')
    if check:
        now = json.loads((folder / 'tokens.json').read_text())['meta']['synced']
    changed = []

    def put(name, value):
        path = folder / name
        data = value.encode('utf-8') if isinstance(value, str) else value
        if check:
            before = path.read_bytes() if path.is_file() else b''
            if before != data and not (name == 'README.md' and data.strip() in before):
                changed.append(name)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

    registry = {}
    for line in (SRC / 'components.tsv').read_text().splitlines():
        if not line or line.startswith('#'):
            continue
        key, group, height, title, stem, summary, instructions = line.split('|')
        matches = list((ROOT / 'Editroom').rglob(stem+'.swift'))
        assert len(matches) == 1 and key not in registry, (key,matches)
        native = str(matches[0].relative_to(ROOT))
        registry[key] = native
        prefix = 'components/'+key+'/'
        put(prefix+'README.md', f'{summary}\n\n{instructions}\n\n原生实现见 `{native}`。此处为可交互的 HTML 设计样例，操作只在当前示例生效。\n')
        put(prefix+key+'.d.ts', f"import type {{ SpecimenOptions }} from '../index';\nexport declare function {key}(options?: SpecimenOptions): HTMLElement;\n")
        put(prefix+'preview.html', f'''<!-- @dsCard group="{group}" height={height} subtitle="{title}" -->
<div id="root" lang="zh-Hans"></div>
<style>
#root {{box-sizing:border-box;display:grid;justify-items:center;align-items:center;min-height:{height}px;
background:var(--bg);padding:var(--space-inset)}}
#root > section {{border-radius:var(--radius-card);justify-content:center;min-height:auto;max-height:none}}
</style>
<script>
document.getElementById("root").append(Editroom.{key}({{label:"{title}"}}));
</script>
''')
    shell = (SRC / 'bundle.js').read_text()
    assert not re.search(r'</script|<!--',shell,re.I)
    shapes = icons()
    header = dict(format=4,namespace='Editroom',components=[{'name':k} for k in registry])
    js = '/* @ds-bundle: '+json.dumps(header, separators=(',',':'))+' */\n'+shell.replace('__LINE_ICONS__',json.dumps(shapes))
    put('components/bundle.js',js)
    put('components/bundle.css',(SRC / 'bundle.css').read_text())
    types = '''export as namespace Editroom;
export interface SpecimenOptions {
  /** VoiceOver name of the example. */
  label?: string;
  /** Notification from an example, never an instruction to modify a project. */
  onAction?: (action:string, label:string) => void;
}
'''
    put('components/index.d.ts',types+''.join(f"export {{ {k} }} from './{k}/{k}';\n" for k in registry))
    ref = command('git','branch','--show-current')+'@'+command('git','rev-parse','--short=7','HEAD')
    meta = dict(source='github',repo='billzhuang6569/zsir-editroom',ref=ref+' + local Build 62',package='DesignSystem',
                paths=dict(tokens=['DESIGN.md','Editroom/UI/WorkspaceTokens.swift','WebContent/workspace.css'],
                           fonts=[], assets=['Editroom/Assets.xcassets','Editroom/UI/Theme.swift'],docs=['DesignSystem/README.md']),
                components=registry,synced=now)
    put('tokens.json',dump(tokens(meta)))
    put('README.md',(SRC / 'README.md').read_text())
    put('assets/Logos/Editroom.png',(ROOT / 'Editroom/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png').read_bytes())
    put('assets/Logos/README.md','沿用 Editroom 应用图标。保留透明安全边距，禁止叠加文字或改变比例。\n')
    put('assets/Icons/README.md','从 LineIcon 导出的 16 点路径。独立文件用 #92928E，应用中继承文字色。适配按钮时保持 1.3 点圆角描边。\n')
    for k,d in shapes.items():
        put('assets/Icons/'+k+'.svg', f'<svg viewBox="0 0 16 16" width="32" height="32" xmlns="http://www.w3.org/2000/svg"><path d="{d}" stroke="#92928E" fill="none" stroke-linejoin="round" stroke-linecap="round" stroke-width="1.3"/></svg>\n')
    put('components/Cover/preview.html',(SRC / 'cover.html').read_text())
    if check:
        if changed:
            raise SystemExit('Review divergent files\n'+'\n'.join(changed))
    else:
        groups = ['Logos','Icons']
        put('design-system.json',dump(dict(v=3,layout='files',createdOnFiles=dict(v=1,at=now),
            title='Editroom 剪辑室 · 设计系统',namespace='Editroom',libraries=[],sections={},groups=groups,
            assetGroups={g:dict(name=g,tile='l' if g=='Logos' else 'm',order=[],files={}) for g in groups},
            blobs={},docs=dict(readme='project/README.md',sections=[]),
            lastChange=dict(by='Codex',at=now,via='GitHub · billzhuang6569/zsir-editroom@'+ref,
                            note='Build 62 本地工作区 · 四种主题，素材校对、时间线与 Agent 对话组件。'))))
    print(f'Editroom · {len(THEMES)} themes · {len(shapes)} source icons · {len(registry)} specimens · {"checked" if check else "created"}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('folder', type=Path)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    build(args.folder.resolve(),args.check)
