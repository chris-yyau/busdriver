import { describe, it, expect, afterAll } from 'vitest';
import { createRequire, isBuiltin } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// #1385: scripts/gate-integrity.sh locks a fixed LOCKED_FILES list of the
// scripts/lib modules the hooks load (#1343). This test keeps that list from
// drifting: from every JS file in .gate-integrity.lock (the locked set, which
// `gate-integrity.sh --check` proves matches the tree) it follows require()
// through helpers and fails when a loaded file is not locked.
//
// It is a drift guard for ordinary code, not a sandbox. It parses, so any
// spelling of require('<literal>') is followed (a regex could not, see #1385),
// and it fails on the load forms it cannot follow: a non-literal argument, an
// aliased require, import, createRequire, the module builtin, module.require
// and directory loads. Deliberately hidden loads (reflection, eval, the module
// wrapper's arguments, spawning node on a file) are out of scope: writing one is
// itself an edit to a locked file, and review owns it, as it does today.

const require = createRequire(import.meta.url);
const { parse } = require('@babel/parser');

const REPO = path.resolve(__dirname, '..');
const JS = /\.(c|m)?js$/;
const SKIP_KEYS = new Set(['loc', 'start', 'end', 'extra', 'comments', 'leadingComments', 'trailingComments', 'innerComments']);
// run-with-flags.js loads the hook its argv names. Exactly that one call is
// allowed; the hooks.json check below pins every name it is given.
const DYNAMIC_OK = { file: 'scripts/hooks/run-with-flags.js', fn: 'tryRunDirectHook', arg: 'scriptPath' };
const HOOK_TARGET = /^scripts\/hooks\/[A-Za-z0-9._-]+\.js$/;
// Windows without symlink privileges throws EPERM; skip only the symlink fixture there.
const CAN_SYMLINK = (() => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gi-link-'));
  try { fs.symlinkSync('x', path.join(dir, 'l')); return true; } catch (e: any) {
    if (process.platform === 'win32' && e.code === 'EPERM') return false;
    throw e; // any other failure is a broken environment, not a reason to skip
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
})();

function lockedSet(root: string): Set<string> {
  const lines = fs.readFileSync(path.join(root, '.gate-integrity.lock'), 'utf8').split(/\r?\n/).filter(Boolean);
  return new Set(lines.map((l) => {
    const m = l.match(/^[0-9a-f]{64} {2}(.+)$/);
    if (!m) throw new Error('unexpected .gate-integrity.lock line ' + JSON.stringify(l));
    return m[1];
  }));
}

const literal = (n: any): string | null =>
  n?.type === 'StringLiteral' ? n.value : n?.type === 'TemplateLiteral' && n.expressions.length === 0 ? n.quasis[0].value.cooked : null;
const isMember = (n: any) => n?.type === 'MemberExpression' || n?.type === 'OptionalMemberExpression';
const isCall = (n: any) => n?.type === 'CallExpression' || n?.type === 'OptionalCallExpression';
const isRequireMain = (n: any) => isMember(n) && !n.computed && n.object.type === 'Identifier' && n.object.name === 'require' && n.property.name === 'main';
const isModuleRef = (n: any) => (n?.type === 'Identifier' && n.name === 'module') || isRequireMain(n);

// Where a node sits: its parent, the parent's key that holds it, and the grandparent.
type At = { parent: any; key: string; grand: any };

// A command string quotes each argument, in one of the two exact shapes hooks.json uses:
// bash "launcher" "id" "target" "profiles", or perl "launcher", "id", "target", "profiles".
// Anything else is unreadable: shell quoting can join fragments into one argument.
const TARGET_CALL = /^"( |, )"[\w:.-]+"\1"([^"\\\s]+)"(?=\1"|[;)]|'?\s*$)/;

// The target of each run-with-flags.js call in a command string; undefined where it cannot be read.
// The launcher name is matched without its extension, so a quote-split spelling such as
// "run-with-flags".js is unreadable rather than unseen.
function commandTargets(cmd: string): (string | undefined)[] {
  const out: (string | undefined)[] = [];
  for (const m of cmd.matchAll(/run-with-flags(?![\w-])(\.js)?/g)) {
    const after = cmd.slice(m.index! + m[0].length);
    if (m[1] && /^" \]/.test(after)) continue; // [ -f ".../run-with-flags.js" ]
    out.push(m[1] ? after.match(TARGET_CALL)?.[2] : undefined);
  }
  return out;
}

// Every string in a decoded JSON value, except a prompt hook's prompt text: it runs nothing.
const isPromptText = (owner: any, k: string, c: unknown) => k === 'prompt' && owner.type === 'prompt' && typeof c === 'string';
const jsonStrings = (v: unknown): string[] =>
  typeof v === 'string' ? [v] : v && typeof v === 'object'
    ? Object.entries(v).flatMap(([k, c]) => (isPromptText(v, k, c) ? [] : jsonStrings(c))) : [];

// Every run-with-flags.js call in hooks.json must name a scripts/hooks/*.js
// target. validate-hooks.js pins the contained registrations; this covers the
// inline bash and perl ones too. It reads decoded JSON, so escapes never change the
// verdict. A bare launcher path, as in an exec-form args array, has nothing after it
// and so fails closed: hooks.json has none.
function hookTargetViolations(root: string): string[] {
  const json = JSON.parse(fs.readFileSync(path.join(root, 'hooks/hooks.json'), 'utf8'));
  return jsonStrings(json).flatMap(commandTargets)
    .filter((t) => t === undefined || !HOOK_TARGET.test(t))
    .map((t) => 'hooks/hooks.json runs run-with-flags.js on ' + (t ?? 'a target this check cannot read') + ', not a scripts/hooks/*.js file');
}

// Why a non-relative spec cannot be followed, or null for a builtin.
function nonRelativeProblem(spec: string): string | null {
  if (spec === 'module' || spec === 'node:module') return 'loads the module builtin, whose loaders this check cannot follow';
  if (isBuiltin(spec)) return null;
  return 'loads ' + JSON.stringify(spec) + ', which is neither a builtin nor a relative path';
}

// The repository-relative file a relative spec loads, or why it cannot be followed.
function resolveLocal(root: string, file: string, spec: string): { rel: string } | { problem: string } {
  let resolved: string;
  try {
    resolved = createRequire(path.join(root, file)).resolve(spec);
  } catch {
    return { problem: 'loads ' + JSON.stringify(spec) + ', which does not resolve' };
  }
  const throughDir = { problem: 'loads ' + JSON.stringify(spec) + ' through a directory; require the file itself' };
  // Node loads a spec ending in /, /. or /.. as a directory, through package.json or index.js.
  if (/(^|\/)\.{0,2}$/.test(spec)) return throughDir;
  // A native addon is machine code this check cannot read.
  if (path.extname(resolved) === '.node') return { problem: 'loads ' + JSON.stringify(spec) + ', a native addon this check cannot read' };
  // Replay Node's file step: the spec itself, then .js, .json, first one that is a file.
  // An extensionless spec is fine: this runs on the candidate tree, so a new file
  // that would shadow helper.js resolves here and is reported as unlocked.
  const named = path.resolve(root, path.dirname(file), spec);
  const isFile = (p: string) => { try { return fs.statSync(p).isFile(); } catch { return false; } };
  const picked = ['', '.js', '.json'].map((ext) => named + ext).find(isFile);
  if (!picked) return throughDir;
  // shortcut: a symlink anywhere on the path fails rather than being followed; no locked file uses one.
  if (fs.realpathSync(picked) !== picked) return { problem: 'loads ' + JSON.stringify(spec) + ' through a symlink, which this check does not follow' };
  if (picked !== resolved) return throughDir;
  const rel = path.relative(root, picked).split(path.sep).join('/');
  return rel.startsWith('../') ? { problem: 'loads ' + rel + ', outside the repository' } : { rel };
}

// const { 'require': r } = module, or a computed key this check cannot read: a loader under another name.
// Any source counts, since a local can hold module. A numeric key reads an index, never a loader.
// shortcut: an ordinary computed-key destructure also fails (fail closed); no locked file has one.
const isIndexKey = (k: any) => k.type === 'NumericLiteral';
function readsLoader(p: any): boolean {
  if (p.type !== 'ObjectProperty' || isIndexKey(p.key)) return false;
  if (!p.computed && p.key.type === 'Identifier') return false;
  const name = literal(p.key);
  return name === null ? p.computed : name === 'require' || name === 'createRequire';
}
const destructuresLoader = (node: any) => node.type === 'ObjectPattern' && node.properties.some(readsLoader);
const isModuleRequire = (n: any) => isMember(n) && (n.computed ? literal(n.property) : n.property.name) === 'require' && isModuleRef(n.object);
const isImport = (n: any) => ['Import', 'ImportExpression', 'ImportDeclaration'].includes(n.type)
  || ((n.type === 'ExportAllDeclaration' || n.type === 'ExportNamedDeclaration') && !!n.source);
const isPropertyName = (at: At) => isMember(at.parent) && at.key === 'property' && !at.parent.computed;
// A key in an object literal or a class body names data; a key in a destructuring pattern reads the member.
const isObjectKey = (at: At) => ((at.parent?.type === 'ObjectProperty' || at.parent?.type === 'ObjectMethod') && at.key === 'key'
  && !at.parent.computed && at.grand?.type === 'ObjectExpression')
  || (/^Class(Private)?(Method|Property|AccessorProperty)$/.test(at.parent?.type) && at.key === 'key' && !at.parent.computed)
  || at.parent?.type === 'PrivateName';
const usesName = (node: any, name: string, at: At) => node.type === 'Identifier' && node.name === name && !isPropertyName(at) && !isObjectKey(at);
// require.<name> when require is the object of a plain member access, else null.
const memberOfRequire = (at: At) => (isMember(at.parent) && at.key === 'object' && !at.parent.computed ? at.parent.property.name : null);
// Each child of an AST node, with the key that holds it.
const children = (node: any): [any, string][] => Object.keys(node).filter((k) => !SKIP_KEYS.has(k))
  .flatMap((k) => (Array.isArray(node[k]) ? node[k] : [node[k]]).map((c: any): [any, string] => [c, k]));
const fnName = (node: any) => (node.type === 'FunctionDeclaration' ? node.id?.name ?? '' : '');
const loneArg = (call: any, callee: any) => (isCall(call) && call.callee === callee && call.arguments.length === 1 ? call.arguments[0] : null);

export function checkClosure(repoRoot: string) {
  const root = fs.realpathSync(repoRoot);
  const locked = lockedSet(root);
  const violations: string[] = hookTargetViolations(root);
  const missing = new Set<string>();
  const queue = [...locked].filter((f) => JS.test(f));
  const seen = new Set<string>();
  let file = '';
  let fn = '';
  let dynamicSites = 0;

  const load = (spec: string, where: string) => {
    if (!spec.startsWith('./') && !spec.startsWith('../')) {
      const problem = nonRelativeProblem(spec);
      if (problem) violations.push(where + ' ' + problem);
      return;
    }
    const r = resolveLocal(root, file, spec);
    if ('problem' in r) {
      violations.push(where + ' ' + r.problem);
      return;
    }
    if (!locked.has(r.rel)) missing.add(r.rel);
    // Node runs any non-JSON file, extensionless included, as CommonJS; parse it too.
    if (!r.rel.endsWith('.json')) queue.push(r.rel);
  };

  const isDynamicOk = (resolveCall: boolean, arg: any) => file === DYNAMIC_OK.file && fn === DYNAMIC_OK.fn && !resolveCall
    && arg?.type === 'Identifier' && arg.name === DYNAMIC_OK.arg && ++dynamicSites === 1;

  const requireUse = (node: any, at: At, where: string) => {
    const member = memberOfRequire(at);
    // require.main reads the entry module; require.main.require is judged in visit.
    // shortcut: every other require member is a violation, ordinary ones like require.cache and
    // require.resolve.paths included (each can reach a loader); no locked file uses one.
    if (member === 'main') return;
    // require(x) loads x; require.resolve(x) names a file a hook then uses.
    const resolveCall = member === 'resolve';
    const arg = resolveCall ? loneArg(at.grand, at.parent) : loneArg(at.parent, node);
    const spec = literal(arg);
    if (spec !== null) load(spec, where);
    else if (!isDynamicOk(resolveCall, arg)) violations.push(where + ' uses require other than as require(<string literal>) or require.resolve(<string literal>)');
  };

  const visit = (node: any, at: At) => {
    const where = file + ':' + (node.loc?.start.line ?? 0);
    if (destructuresLoader(node)) violations.push(where + ' destructures require through a quoted or computed key');
    else if (isModuleRequire(node)) violations.push(where + ' uses module.require, which this check cannot follow');
    else if (usesName(node, 'require', at)) requireUse(node, at, where);
    else if (usesName(node, 'createRequire', at)) violations.push(where + ' uses createRequire, which this check cannot follow');
    else if (isImport(node)) violations.push(where + ' uses an import, which this check does not follow');
  };

  const walk = (node: any, at: At) => {
    if (!node || typeof node.type !== 'string') return;
    visit(node, at);
    const outerFn = fn;
    // fn names only the innermost function, so a nested function inherits nothing.
    if (/Function|Method/.test(node.type)) fn = fnName(node);
    for (const [c, k] of children(node)) walk(c, { parent: node, key: k, grand: at.parent });
    fn = outerFn;
  };

  while (queue.length) {
    file = queue.shift()!;
    if (seen.has(file)) continue;
    seen.add(file);
    const ast = parse(fs.readFileSync(path.join(root, file), 'utf8'), {
      sourceType: 'unambiguous',
      allowReturnOutsideFunction: true,
    });
    walk(ast.program, { parent: null, key: 'program', grand: null });
  }

  return { missing: [...missing].sort(), violations, seen: seen.size };
}

describe('gate-integrity LOCKED_FILES covers every module the hooks load (#1385)', () => {
  it('holds on this repository', () => {
    const r = checkClosure(REPO);
    expect(r.violations).toEqual([]);
    expect(r.missing).toEqual([]);
    expect(r.seen).toBeGreaterThan(15);
  });

  describe('fires on a fixture', () => {
    const lib = 'module.exports = {};\n';
    const HOOKS_JSON = '{"command": "bash -lc \'node \\"$root/scripts/hooks/run-with-flags.js\\" \\"pre:x\\" \\"scripts/hooks/h.js\\" \\"standard\\"\'"}\n';
    const roots: string[] = [];
    afterAll(() => roots.forEach((r) => fs.rmSync(r, { recursive: true, force: true })));
    const fixture = (files: Record<string, string>, locked = ['scripts/hooks/h.js', 'scripts/lib/a.js'], links: Record<string, string> = {}) => {
      const root = fs.mkdtempSync(path.join(os.tmpdir(), 'gi-closure-'));
      roots.push(root);
      const all: Record<string, string> = {
        'hooks/hooks.json': HOOKS_JSON,
        'scripts/lib/a.js': lib,
        'scripts/lib/b.js': lib,
        '.gate-integrity.lock': locked.map((f) => '0'.repeat(64) + '  ' + f + '\n').join(''),
        ...files,
      };
      for (const [f, body] of Object.entries(all)) {
        fs.mkdirSync(path.dirname(path.join(root, f)), { recursive: true });
        fs.writeFileSync(path.join(root, f), body);
      }
      for (const [f, target] of Object.entries(links)) {
        fs.rmSync(path.join(root, f), { force: true });
        fs.symlinkSync(target, path.join(root, f));
      }
      return checkClosure(root);
    };

    it('passes ordinary hook code that loads only locked helpers', () => {
      const hook = "require('fs'); require('../lib/a'); module.exports = { run() {}, require: 1 };\n"
        + "const pkg = { require: {} }; pkg.require; if (require.main === module) {} typeof module; module.filename;\n"
        + "const { 0: first } = ['x']; const { [0]: second } = module;\n";
      expect(fixture({ 'scripts/hooks/h.js': hook })).toMatchObject({ missing: [], violations: [] });
    });

    it('reads a registration through JSON escapes and a bash -lc quote', () => {
      // JSON escapes decode before the check, in either direction.
      const escaped = '{"command": "node \\"run\\u002dwith-flags.js\\" \\"pre:x\\" \\"scripts\\/hooks\\/h.js\\""}\n';
      expect(fixture({ 'scripts/hooks/h.js': '\n', 'hooks/hooks.json': escaped })).toMatchObject({ missing: [], violations: [] });
      const escapedBad = '{"command": "node \\"run\\u002dwith-flags.js\\" \\"pre:x\\" \\"scripts\\/lib\\/b.js\\""}\n';
      expect(fixture({ 'scripts/hooks/h.js': '\n', 'hooks/hooks.json': escapedBad }).violations).toEqual([expect.stringContaining('scripts/lib/b.js')]);
      // The target may be the last argument inside a single-quoted bash -lc body.
      const lc = '{"command": "bash -lc \'node \\"run-with-flags.js\\" \\"pre:x\\" \\"scripts/hooks/h.js\\"\'"}\n';
      expect(fixture({ 'scripts/hooks/h.js': '\n', 'hooks/hooks.json': lc })).toMatchObject({ missing: [], violations: [] });
    });

    it('reports an extensionless file that shadows a locked helper', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a');\n", 'scripts/lib/a': lib })).toMatchObject({ missing: ['scripts/lib/a'], violations: [] });
    });

    it('reads a locked path that contains a space', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a b');\n", 'scripts/lib/a b.js': lib }, ['scripts/hooks/h.js', 'scripts/lib/a b.js'])).toMatchObject({ missing: [], violations: [] });
    });

    it('passes require-named class members', () => {
      const hook = "class C { require() {} static require = 1; #require() {} get require() { return 1; } }\n";
      expect(fixture({ 'scripts/hooks/h.js': hook })).toMatchObject({ missing: [], violations: [] });
    });

    it('ignores the launcher name in a prompt hook', () => {
      const hooksJson = HOOKS_JSON.slice(0, -2) + ', "hooks": [{"type": "prompt", "prompt": "Inspect run-with-flags.js"}]}\n';
      expect(fixture({ 'scripts/hooks/h.js': '\n', 'hooks/hooks.json': hooksJson }).violations).toEqual([]);
    });

    it('follows the file when a directory of the same name sits beside it', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a');\n", 'scripts/lib/a/package.json': '{"main": "../b.js"}' })).toMatchObject({ missing: [], violations: [] });
    });

    it.skipIf(!CAN_SYMLINK)('refuses a symlinked helper rather than following it', () => {
      const hook = { 'scripts/hooks/h.js': "require('../lib/a');\n" };
      const locked = ['scripts/hooks/h.js', 'scripts/lib/a.js', 'scripts/lib/b.js'];
      expect(fixture(hook, locked, { 'scripts/lib/a.js': 'b.js' }).violations).toEqual([expect.stringContaining('through a symlink')]);
    });

    it('reads a lock written with CRLF line endings', () => {
      const crlf = ['scripts/hooks/h.js', 'scripts/lib/a.js'].map((f) => '0'.repeat(64) + '  ' + f + '\r\n').join('');
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a');\n", '.gate-integrity.lock': crlf })).toMatchObject({ missing: [], violations: [] });
    });

    it('refuses a malformed lock line', () => {
      expect(() => fixture({ 'scripts/hooks/h.js': '\n', '.gate-integrity.lock': 'scripts/hooks/h.js\n' })).toThrow(/unexpected .gate-integrity.lock line/);
    });

    it('allows the one dynamic hook load in run-with-flags.js, and only that one', () => {
      const runner = (body: string) => fixture({ 'scripts/hooks/run-with-flags.js': body }, ['scripts/hooks/run-with-flags.js']);
      const site = 'function tryRunDirectHook({ scriptPath }) { return require(scriptPath); }\n';
      expect(runner(site).violations).toEqual([]);
      expect(runner(site + 'function other(scriptPath) { return require(scriptPath); }\n').violations).not.toEqual([]);
      expect(runner(site + site).violations).not.toEqual([]);
      expect(runner('function tryRunDirectHook() { return (scriptPath) => require(scriptPath); }\n').violations).not.toEqual([]);
    });

    it.each([
      ['an inline call', HOOKS_JSON.replace('scripts/hooks/h.js', 'scripts/lib/b.js')],
      ['a perl call', '{"command": "perl -e \'open(my $p, \\"|-\\", \\"node\\", \\"$ENV{R}/scripts/hooks/run-with-flags.js\\", \\"x\\", \\"scripts/hooks/../lib/b.js\\")\'"}\n'],
      ['an unreadable call', '{"args": ["run-with-flags.js"]}\n'],
      ['an exec-form call, which hooks.json does not use', '{"command": "node", "args": ["run-with-flags.js", "pre:x", "scripts/lib/b.js"]}\n'],
      ['a hook id split into adjacent quoted parts', '{"command": "node \\"run-with-flags.js\\" \\"pre\\"\\"scripts/hooks/h.js\\" \\"scripts/lib/b.js\\""}\n'],
      ['a single-quoted suffix on the target', '{"command": "node \\"run-with-flags.js\\" \\"pre:x\\" \\"scripts/hooks/h.js\\"\'x\' \\"standard\\""}\n'],
      ['a comma-joined hook id', '{"command": "node \\"run-with-flags.js\\",\\"pre\\",\\"scripts/hooks/h.js\\" \\"scripts/lib/b.js\\""}\n'],
      ['a command nested under a prompt key', '{"prompt": {"command": "node \\"run-with-flags.js\\" \\"pre:x\\" \\"scripts/lib/b.js\\""}}\n'],
      ['a prompt field on a command hook', '{"type": "command", "prompt": "node \\"run-with-flags.js\\" \\"pre:x\\" \\"scripts/lib/b.js\\""}\n'],
      ['a launcher name split by quotes', '{"command": "node \\"$root/scripts/hooks/run-with-flags\\".js \\"pre:x\\" \\"scripts/lib/b.js\\""}\n'],
      ['a bash -c command ending in the launcher name', '{"args": ["bash", "-c", "node \\"run-with-flags.js\\" \\"pre:x\\" \\"scripts/hooks/h.js\\" # run-with-flags.js", "pre:x", "scripts/hooks/h.js"]}\n'],
    ])('fails closed on a hooks.json run-with-flags target outside scripts/hooks via %s', (_n, hooksJson) => {
      expect(fixture({ 'scripts/hooks/h.js': '\n', 'hooks/hooks.json': hooksJson }).violations).not.toEqual([]);
    });

    it.each([
      ['a direct call', "require('../lib/b');"],
      ['a helper of a locked helper', "require('../lib/a');", { 'scripts/lib/a.js': "require('./b.js');" }],
      ['a parenthesized callee', "(require)('../lib/b');"],
      ['comments between tokens', "require /* x */ ( // y\n '../lib/b' , );"],
      ['a plain template literal', 'require(`../lib/b`);'],
      ['require.resolve', "spawn(process.execPath, [require.resolve('../lib/b')]);"],
      ['an extensionless helper', "require('../lib/c');", { 'scripts/lib/c': "require('./b.js');" }, ['scripts/hooks/h.js', 'scripts/lib/c']],
      ['a gate-scripts JS file', '', { 'hooks/gate-scripts/g.js': "require('../../scripts/lib/b');" }, ['scripts/hooks/h.js', 'hooks/gate-scripts/g.js']],
    ])('reports an unlocked helper loaded through %s', (_n, hook, extra = {}, locked = undefined) => {
      expect(fixture({ 'scripts/hooks/h.js': hook + '\n', ...extra }, locked)).toMatchObject({ missing: ['scripts/lib/b.js'], violations: [] });
    });

    it.each([
      ['an aliased require', "const r = require; r('../lib/a');"],
      ['a destructured require', "const { require: r } = module; r('../lib/a');"],
      ['a quoted destructured require', "const { 'require': r } = module; r('../lib/a');"],
      ['a computed destructured require', "const k = 'require'; const { [k]: r } = module; r('../lib/a');"],
      ['a computed key read off a module alias', "const m = module; const k = 'require'; const { [k]: r } = m; r('../lib/a');"],
      ['a computed key in a parameter defaulting to module', "function f({ [process.argv[2]]: r } = module) { r('../lib/a'); } f();"],
      ['a computed argument', "require('../lib/' + 'a');"],
      ['a template with an expression', 'const n = "a"; require(`../lib/${n}`);'],
      ['a computed require.resolve', 'require.resolve(process.argv[2]);'],
      ['a computed require member', "require['resolve']('../lib/a');"],
      ['require.cache', "require.cache[require.resolve('../lib/a')].require('./b');"],
      ['require.extensions', "require.extensions['.js'](module, __dirname + '/../lib/a.js');"],
      ['another require member', "require.call(null, '../lib/a');"],
      ['a computed class key', "class C { [require]() {} }"],
      ['module.require', "module.require('../lib/a');"],
      ["module['require']", "module['require']('../lib/a');"],
      ['require.main.require', "require.main.require('../lib/a');"],
      ['createRequire', "const { createRequire } = require('module'); createRequire(__filename)('../lib/a');"],
      ['the module builtin', "require('node:module');"],
      ['a dynamic import', "import('../lib/a.js');"],
      ['a package', "require('left-pad');"],
      ['an unresolvable path', "require('../lib/nope');"],
      ['a directory load', "require('../lib/d/');", { 'scripts/lib/d/index.js': lib }],
      ['a native addon', "require('../lib/n.node');", { 'scripts/lib/n.node': 'not js' }],
      ['a directory load spelled /.', "require('../lib/d/.');", { 'scripts/lib/d/index.js': lib, 'scripts/lib/d.js': lib }],
    ])('fails closed on %s', (_n, hook, extra = {}) => {
      expect(fixture({ 'scripts/hooks/h.js': hook + '\n', ...extra }).violations).not.toEqual([]);
    });
  });
});
