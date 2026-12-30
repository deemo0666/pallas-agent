#!/usr/bin/env python3
"""维护 App/Localizable.xcstrings 和 App/AppShortcuts.xcstrings（源语言简体中文，键即中文原文）。

  strings.py sync [DerivedData]   把编译产物里新出现的文案键并入目录（Localizable 不删旧键；
                                  AppShortcuts 和代码一一对应，代码里没有了的短语会删掉）
  strings.py merge en.json [语言]  把 {中文键: 译文} 并入目录，语言默认 en；值是列表时写成 Siri 短语组（stringSet），
                                  值是 {one: …, other: …} 时写成复数变体；含 ${applicationName} 的键进 AppShortcuts.xcstrings
  strings.py missing 语言 [文件]   把这种语言还没译的键导出成 {中文键: 英文参考}，交给翻译后再 merge
  strings.py check [语言…]         每个中文键在每种语言（默认 LANGS 全部）都要有译文，且格式占位符一致；有缺失时退出码为 1
  strings.py prune [--check]       删掉代码里已经找不到的键（sync 只加不删）；--check 只检查，有这样的键时退出码为 1；
                                  --staged 检查马上要提交的内容（.githooks/pre-commit 用）

支持的语言见 LANGS（都是从左往右的语言）；加一种语言要同时改 LANGS、工程 knownRegions 和 App/Localization.swift 的 AppLanguageChoice。

AppShortcuts.xcstrings 每个 App Shortcut 一个键（代码里的第一条短语），英文是整组短语，
每条都要含 ${applicationName}，参数占位符（如 ${target}）只能用键里有的。

sync 读取 Xcode 编译时生成的 *.stringsdata（需 SWIFT_EMIT_LOC_STRINGS=YES，工程已开启），
默认 DerivedData 为 /tmp/native-parity-build。中文 rawValue 枚举和 Embedded/engine 里的中文报错在运行时取译文，也会一并收录。
"""
import glob, json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CATALOG = os.path.join(ROOT, 'App', 'Localizable.xcstrings')
SHORTCUTS = os.path.join(ROOT, 'App', 'AppShortcuts.xcstrings')
APP_NAME = '${applicationName}'
# 含汉字或中文标点（「」，。：（）、 等）的键需要翻译。
HAN = re.compile(r'[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]')
# 存成中文、显示时用 `.localized` 翻译的选项名（文件夹颜色）。
RUNTIME_KEYS = {'默认', '蓝色', '绿色', '橙色', '紫色', '红色'}
SPEC = re.compile(r'%(?:\d+\$)?(?:lld|ld|d|lf|f|@|u|llu)|%%|\$\{\w+\}')
PARAM = re.compile(r'\$\{\w+\}')
# prune 认作代码的文件，和不算的地方。
NOT_CODE = ('Tests/', 'Embedded/tests/', 'Design/', 'Strategy/', 'Website/')
CODE = ('.swift', '.m', '.h', '.rs', '.js', '.cjs', '.mjs', '.py', '.sh', '.yml', '.plist', '.json', '.diff', '.html')
LANGS = ['en', 'zh-Hant', 'ja', 'ko', 'es', 'fr', 'de', 'pt-BR', 'it', 'ru']
# 这些语言的译文里本来就有汉字，不查「译文里还有中文」。
HAN_LANGS = {'zh-Hant', 'ja'}


def load(path=CATALOG):
    if not os.path.exists(path):
        return {'sourceLanguage': 'zh-Hans', 'strings': {}, 'version': '1.0'}
    return json.load(open(path, encoding='utf-8'))


def save(doc, path=CATALOG):
    # 保持文件原来的写法：store-review 的目录冒号前没有空格，键也不按编码排序，换个写法整份文件都会变。
    plain = os.path.exists(path) and '": {' in open(path, encoding='utf-8').read(400)
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(doc, f, ensure_ascii=False, indent=2, sort_keys=not plain, separators=(',', ': ' if plain else ' : '))
        f.write('\n')


# Both apps and their WidgetKit extensions share this catalog.
def stringsdata(derived):
    pattern = os.path.join(derived, 'Build/Intermediates.noindex/DSHLocal.build/*/DSHLocal.build/Objects-normal/*/*.stringsdata')
    files = glob.glob(pattern) + [f for t in ('PallasWidgets', 'PallasObserve', 'PallasNotify', 'PallasMac', 'PallasMacWidgets')
                                  for f in glob.glob(pattern.replace('/DSHLocal.build/Objects', '/' + t + '.build/Objects'))]
    if not files:
        sys.exit('没有找到 stringsdata，请先编译：' + pattern)
    return files


def shortcut_keys(derived):
    """App Shortcuts 的键：编译时 appintentsmetadataprocessor 写出的 AppShortcuts 表。"""
    keys = set()
    for path in stringsdata(derived):
        keys.update(item['key'] for item in json.load(open(path, encoding='utf-8')).get('tables', {}).get('AppShortcuts', []))
    return keys


def source_keys(derived, root=ROOT, files=None):
    """Keys the code asks for: Xcode's *.stringsdata (`files`, else those under `derived`) plus the runtime keys below."""
    keys = set()
    for path in files if files is not None else stringsdata(derived):
        for table, items in json.load(open(path, encoding='utf-8')).get('tables', {}).items():
            if table != 'AppShortcuts':
                keys.update(item['key'] for item in items)
    for path in glob.glob(os.path.join(root, 'App', '*.swift')):
        for line in open(path, encoding='utf-8'):
            if re.search(r'\benum \w+\s*:\s*String\b', line) or re.match(r'\s*case \w+ = "', line):
                keys.update(k for k in re.findall(r'= "([^"]*)"', line) if HAN.search(k))
    # 本机引擎抛给界面的中文报错（Error('…') / message:'…'），App 显示时按目录取译文。
    for path in glob.glob(os.path.join(root, 'Embedded', 'engine', '*.[cm]js')):
        text = open(path, encoding='utf-8').read()
        keys.update(k for k in re.findall(r"(?:Error\(|message:\s*)'([^'\n]*)'", text) if HAN.search(k))
    return keys | RUNTIME_KEYS


def code_files(root, staged):
    """(路径, 内容)：工作区里的代码；staged 时是马上要提交的那一份，别的会话还没提交的改动不算。"""
    def git(*args, **more):
        return subprocess.run(['git', '-C', root, *args], capture_output=True, check=True, **more).stdout
    def wanted(name):
        return name.endswith(CODE) and not name.startswith(NOT_CODE)
    if not staged:
        for name in git('ls-files', '-z', '--cached', '--others', '--exclude-standard').decode().split('\0'):
            path = os.path.join(root, name)
            if wanted(name) and os.path.isfile(path):
                yield open(path, encoding='utf-8', errors='replace').read()
        return
    entries = [row.split('\t', 1) for row in git('ls-files', '-s', '-z').decode().split('\0') if row]
    ids = [meta.split()[1] for meta, name in entries if wanted(name)]
    data, at = git('cat-file', '--batch', input='\n'.join(ids).encode()), 0
    for _ in ids:
        end = data.index(b'\n', at)
        size = int(data[at:end].split()[2])
        yield data[end + 1:end + 1 + size].decode('utf-8', 'replace')
        at = end + size + 2


def unused(strings, root=ROOT, staged=False):
    """目录里有、代码里却找不到的键：按占位符切开，有一段在源码、引擎、插件和工具里都没出现过，就没有地方会显示它。
    测试、文档不算出处。写法不同的条件编译也都在源码里，所以各个版本的 App 一起算。"""
    lines = [line for text in code_files(root, staged) for line in text.split('\n') if HAN.search(line) or '\\u{' in line]
    text = re.sub(r'\\u\{([0-9A-Fa-f]+)\}', lambda m: chr(int(m.group(1), 16)), '\n'.join(lines))
    text = text.replace('\\"', '"').replace("\\'", "'").replace('\\n', '\n')
    return sorted(key for key in strings if HAN.search(key) and
                  not all(part.strip() in text for part in SPEC.split(key) if HAN.search(part)))


def translated(entry, lang='en'):
    en = entry.get('localizations', {}).get(lang, {})
    if 'stringUnit' in en:
        return [en['stringUnit']['value']]
    if 'stringSet' in en:
        return list(en['stringSet'].get('values', []))
    plural = en.get('variations', {}).get('plural', {})
    return [v['stringUnit']['value'] for v in plural.values()]


def specs(text):
    return sorted(re.sub(r'\d+\$', '', s) for s in SPEC.findall(text))


def unit(value):
    if isinstance(value, list):
        return {'stringSet': {'state': 'translated', 'values': value}}
    if isinstance(value, dict):
        return {'variations': {'plural': {k: {'stringUnit': {'state': 'translated', 'value': v}} for k, v in value.items()}}}
    return {'stringUnit': {'state': 'translated', 'value': value}}


def needs_translation(key, entry):
    return HAN.search(key) and entry.get('shouldTranslate') is not False


def problems_in(strings, lang='en', shortcuts=False):
    problems = []
    for key, entry in strings.items():
        if not needs_translation(key, entry):
            continue
        values = translated(entry, lang)
        if not values:
            problems.append('缺' + lang + '：' + key)
        for v in values:
            if lang not in HAN_LANGS and re.search(r'[\u4e00-\u9fff]', v):
                problems.append(lang + ' 里还有中文：' + key)
            if shortcuts:
                if APP_NAME not in v:
                    problems.append(lang + ' Siri 短语缺 ' + APP_NAME + '：' + key + ' → ' + v)
                if not set(PARAM.findall(v)) <= set(PARAM.findall(key)):
                    problems.append(lang + ' Siri 短语的参数不在原文里：' + key + ' → ' + v)
            elif specs(v) != specs(key) and not (len(values) > 1 and specs(v) == []):
                problems.append(lang + ' 占位符不一致：' + key + ' → ' + v)
    return problems


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else 'check'
    doc = load()
    strings = doc.setdefault('strings', {})
    shortcut_doc = load(SHORTCUTS)
    shortcuts = shortcut_doc.setdefault('strings', {})
    if cmd == 'sync':
        derived = sys.argv[2] if len(sys.argv) > 2 else '/tmp/native-parity-build'
        added = 0
        for key in sorted(source_keys(derived)):
            if key not in strings:
                strings[key] = {} if HAN.search(key) else {'shouldTranslate': False}
                added += 1
        save(doc)
        print('新增', added, '个键')
        current = shortcut_keys(derived)
        new = sorted(current - shortcuts.keys())
        stale = sorted(shortcuts.keys() - current)
        for key in new:
            shortcuts[key] = {}
        for key in stale:
            del shortcuts[key]
        if current or os.path.exists(SHORTCUTS):
            save(shortcut_doc, SHORTCUTS)
        print('Siri 短语：新增', len(new), '个，删除', len(stale), '个', ('（' + '、'.join(stale) + '）') if stale else '')
    elif cmd == 'merge':
        lang = sys.argv[3] if len(sys.argv) > 3 else 'en'
        if lang not in LANGS:
            sys.exit('不支持的语言：' + lang)
        touched = False
        for key, value in json.load(open(sys.argv[2], encoding='utf-8')).items():
            if key in shortcuts or APP_NAME in key:
                shortcuts.setdefault(key, {}).setdefault('localizations', {})[lang] = unit(value if isinstance(value, list) else [value])
                touched = True
            else:
                strings.setdefault(key, {}).setdefault('localizations', {})[lang] = unit(value)
        save(doc)
        if touched:
            save(shortcut_doc, SHORTCUTS)
    elif cmd == 'missing':
        lang = sys.argv[2]
        def reference(entry):
            en = entry.get('localizations', {}).get('en', {})
            if 'variations' in en:
                return {k: v['stringUnit']['value'] for k, v in en['variations']['plural'].items()}
            values = translated(entry)
            return values if 'stringSet' in en else (values[0] if values else '')
        todo = {key: reference(entry) for table in (strings, shortcuts) for key, entry in sorted(table.items())
                if needs_translation(key, entry) and not translated(entry, lang)}
        text = json.dumps(todo, ensure_ascii=False, indent=1)
        if len(sys.argv) > 3:
            open(sys.argv[3], 'w', encoding='utf-8').write(text + '\n')
            print(lang, '待翻译', len(todo), '个键')
        else:
            print(text)
    elif cmd == 'prune':
        staged = '--staged' in sys.argv
        if staged:
            raw = subprocess.run(['git', '-C', ROOT, 'show', ':App/Localizable.xcstrings'], capture_output=True, check=True).stdout
            strings = json.loads(raw)['strings']
        dead = unused(strings, staged=staged)
        if staged or '--check' in sys.argv:
            print('\n'.join('没有地方用：' + key for key in dead) or '没有多余的键')
            sys.exit(1 if dead else 0)
        for key in dead:
            del strings[key]
        if dead:
            save(doc)
        print('删除', len(dead), '个没有地方用的键，还剩', len(strings), '个')
    elif cmd == 'check':
        problems = [p for lang in (sys.argv[2:] or LANGS)
                    for p in problems_in(strings, lang) + problems_in(shortcuts, lang, shortcuts=True)]
        print('\n'.join(problems) or '文案目录完整')
        sys.exit(1 if problems else 0)
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
