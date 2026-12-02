// Run from a built export: node Tests/search.mjs. The macOS adapter exposes the same N-API
// function as DshSystem; the search, argument parsing, path mapping and plugin are production code.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

const root = process.cwd(), native = path.join(root, 'Embedded/native');
const pkg = path.join(root, 'Embedded/Build/DSHEngine/node_modules/@deepseek-ai/dsh-tool-fs-search/lib/index.js');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'pallas-core-search-'));
const shell = process.env.DSH_IOS_SHELL_MODULE;
const platform = Object.getOwnPropertyDescriptor(process, 'platform');
try {
  const target = process.env.CARGO_TARGET_DIR || path.join(temp, 'target');
  execFileSync('cargo', ['build', '--locked', '--release', '--lib'], {
    cwd:path.join(native, 'search'), env:{...process.env, CARGO_TARGET_DIR:target}, stdio:'inherit'
  });
  const adapter = path.join(temp, 'register.c');
  fs.writeFileSync(adapter, [
    '#include <node_api.h>',
    'extern napi_value search_files(napi_env, napi_callback_info);',
    'NAPI_MODULE_INIT() { napi_value fn; napi_create_function(env,"search",6,search_files,NULL,&fn);',
    'napi_set_named_property(env,exports,"search",fn); return exports; }',
  ].join('\n'));
  const binding = path.join(temp, 'DshSystem.node');
  const headers = process.env.NODE_INCLUDE_DIR || path.resolve(path.dirname(process.execPath), '../include/node');
  execFileSync('cc', ['-bundle','-undefined','dynamic_lookup','-I',headers,adapter,path.join(native,'search.c'),
    path.join(target,'release/libdsh_search.a'),'-o',binding]);
  const engine = path.join(root,'Embedded/engine');
  const workspace = path.join(temp,'container/Documents/workspace');
  fs.mkdirSync(workspace, {recursive:true});
  fs.writeFileSync(path.join(workspace, 'fixture.txt'), 'exported search marker\n');
  fs.writeFileSync(path.join(workspace, 'excluded.md'), 'other\n');
  const {apply} = await import(pathToFileURL(pkg));
  const registered = new Map();
  await apply({tools:{register:tool=>registered.set(tool.name, tool)}, on() {},
    systemPrompt:{section() {}, getSectionOrder() {return 0;}}}, {
    sampleOverCapGlobResults:false, globMaxResults:100, grepMaxMatches:100, grepMaxLineBytes:1024,
    searchMetaMaxBytes:8192, rawOutputMaxBytes:65536, graceMs:100, stderrMaxBytes:4096, timeoutMs:30000});
  process.chdir(workspace);
  delete process.env.DSH_IOS_SHELL_MODULE;
  delete process.env.DSH_IOS_SEARCH_MODULE;
  createRequire(import.meta.url)(path.join(engine,'workspace.cjs')).install(workspace);
  Object.defineProperty(process, 'platform', {value:'ios'});
  process.env.DSH_SYSTEM_FRAMEWORK = binding;
  const run = (name, args) => registered.get(name).execute(args, {signal:new AbortController().signal});
  assert.deepEqual((await run('glob', {pattern:'**/*.txt'})).paths, ['fixture.txt']);
  const {matches} = await run('grep', {pattern:'exported search marker',path:'/root/workspace',include:'*.txt'});
  assert.equal(matches.length, 1);
  assert.match(JSON.stringify(matches[0]), /fixture\.txt/);
  assert.deepEqual((await run('grep', {pattern:'absent'})).matches, []);
  console.log('Exported glob, grep, stable workspace paths, filtering and empty results passed.');
} finally {
  Object.defineProperty(process,'platform',platform);
  if (shell === undefined) delete process.env.DSH_IOS_SHELL_MODULE; else process.env.DSH_IOS_SHELL_MODULE = shell;
  process.chdir(root);
  fs.rmSync(temp, {recursive:true, force:true});
}
