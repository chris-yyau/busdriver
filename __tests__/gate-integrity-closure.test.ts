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

function lockedSet(root: string): Set<string> {
  const lines = fs.readFileSync(path.join(root, '.gate-integrity.lock'), 'utf8').split('\n').filter(Boolean);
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

// Every run-with-flags.js call in hooks.json must name a scripts/hooks/*.js
// target. validate-hooks.js pins the contained registrations; this covers the
// inline bash and perl ones too.
function hookTargetViolations(root: string): string[] {
  const raw = fs.readFileSync(path.join(root, 'hooks/hooks.json'), 'utf8');
  const out: string[] = [];
  for (const m of raw.matchAll(/run-with-flags\.js/g)) {
    const after = raw.slice(m.index! + m[0].length);
    if (/^\\" \]/.test(after)) continue; // [ -f ".../run-with-flags.js" ]
    const call = after.match(/^\\",? \\"[^"\\]+\\",? \\"([^"\\]+)\\"/);
    if (!call || !HOOK_TARGET.test(call[1])) {
      out.push('hooks/hooks.json runs run-with-flags.js on ' + (call ? call[1] : 'a target this check cannot read') + ', not a scripts/hooks/*.js file');
    }
  }
  return out;
}

export function checkClosure(repoRoot: string) {
  const root = fs.realpathSync(repoRoot);
  const locked = lockedSet(root);
  const violations: string[] = hookTargetViolations(root);
  const missing = new Set<string>();
  const queue = [...locked].filter((f) => JS.test(f));
  const seen = new Set<string>();
  let fn = '';
  let dynamicSites = 0;

  const load = (file: string, spec: string, line: number) => {
    const where = file + ':' + line;
    if (spec === 'module' || spec === 'node:module') {
      violations.push(where + ' loads the module builtin, whose loaders this check cannot follow');
      return;
    }
    if (isBuiltin(spec)) return;
    if (!spec.startsWith('./') && !spec.startsWith('../')) {
      violations.push(where + ' loads ' + JSON.stringify(spec) + ', which is neither a builtin nor a relative path');
      return;
    }
    let resolved: string;
    try {
      resolved = createRequire(path.join(root, file)).resolve(spec);
    } catch {
      violations.push(where + ' loads ' + JSON.stringify(spec) + ', which does not resolve');
      return;
    }
    // A directory load picks its file through package.json or index.js; name the file.
    // An extensionless spec is fine: this runs on the candidate tree, so a new file
    // that would shadow helper.js resolves here and is reported as unlocked.
    // Node tries the file before the directory, so a sibling a/ beside a.js changes nothing.
    const named = path.resolve(root, path.dirname(file), spec);
    if (spec.endsWith('/') || !['', '.js', '.cjs', '.mjs', '.json'].some((ext) => resolved === named + ext)) {
      violations.push(where + ' loads ' + JSON.stringify(spec) + ' through a directory; require the file itself');
      return;
    }
    const rel = path.relative(root, resolved).split(path.sep).join('/');
    if (rel.startsWith('../')) {
      violations.push(where + ' loads ' + rel + ', outside the repository');
      return;
    }
    if (!locked.has(rel)) missing.add(rel);
    // Node runs any non-JSON file, extensionless included, as CommonJS; parse it too.
    if (!rel.endsWith('.json')) queue.push(rel);
  };

  const walk = (node: any, parent: any, key: string, file: string, grand: any = null) => {
    if (!node || typeof node.type !== 'string') return;
    const line = node.loc?.start.line ?? 0;
    const where = file + ':' + line;
    const propertyName = isMember(parent) && key === 'property' && !parent.computed;
    // A key in an object literal names data; a key in a destructuring pattern reads the member.
    const objectKey = (parent?.type === 'ObjectProperty' || parent?.type === 'ObjectMethod') && key === 'key' && !parent.computed && grand?.type === 'ObjectExpression';

    if (node.type === 'ObjectPattern' && node.properties.some((p: any) => p.type === 'ObjectProperty' && (p.computed || p.key.type !== 'Identifier') && ['require', 'createRequire', null].includes(literal(p.key)))) {
      // const { 'require': r } = module, or a computed key: reads a loader under another name.
      violations.push(where + ' destructures require through a quoted or computed key');
    } else if (isMember(node) && (node.computed ? literal(node.property) : node.property.name) === 'require'
        && ((node.object.type === 'Identifier' && node.object.name === 'module') || isRequireMain(node.object))) {
      violations.push(where + ' uses module.require, which this check cannot follow');
    } else if (node.type === 'Identifier' && node.name === 'require' && !propertyName && !objectKey) {
      const viaMember = isMember(parent) && key === 'object' && !parent.computed;
      if (viaMember && parent.property.name === 'main') {
        // require.main reads the entry module; require.main.require is judged above.
      } else {
        // require(x) loads x; require.resolve(x) names a file a hook then uses.
        const resolveCall = viaMember && parent.property.name === 'resolve';
        const callee = resolveCall ? parent : node;
        const outer = resolveCall ? grand : parent;
        const call = isCall(outer) && outer.callee === callee ? outer : null;
        const arg = call?.arguments.length === 1 ? call.arguments[0] : null;
        const spec = literal(arg);
        const dynamicOk = spec === null && file === DYNAMIC_OK.file && fn === DYNAMIC_OK.fn && !resolveCall
          && arg?.type === 'Identifier' && arg.name === DYNAMIC_OK.arg && ++dynamicSites === 1;
        if (spec !== null) load(file, spec, line);
        else if (!dynamicOk) violations.push(where + ' uses require other than as require(<string literal>) or require.resolve(<string literal>)');
      }
    } else if (node.type === 'Identifier' && node.name === 'createRequire' && !propertyName && !objectKey) {
      violations.push(where + ' uses createRequire, which this check cannot follow');
    } else if (node.type === 'Import' || node.type === 'ImportExpression' || node.type === 'ImportDeclaration' || ((node.type === 'ExportAllDeclaration' || node.type === 'ExportNamedDeclaration') && node.source)) {
      violations.push(where + ' uses an import, which this check does not follow');
    }
    const outerFn = fn;
    // fn names only the innermost function, so a nested function inherits nothing.
    if (/Function|Method/.test(node.type)) fn = node.type === 'FunctionDeclaration' ? node.id?.name ?? '' : '';
    for (const k of Object.keys(node)) {
      if (SKIP_KEYS.has(k)) continue;
      const v = node[k];
      if (Array.isArray(v)) v.forEach((c) => walk(c, node, k, file, parent));
      else if (v && typeof v === 'object') walk(v, node, k, file, parent);
    }
    fn = outerFn;
  };

  while (queue.length) {
    const file = queue.shift()!;
    if (seen.has(file)) continue;
    seen.add(file);
    const ast = parse(fs.readFileSync(path.join(root, file), 'utf8'), {
      sourceType: 'unambiguous',
      allowReturnOutsideFunction: true,
    });
    walk(ast.program, null, 'program', file);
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
    const fixture = (files: Record<string, string>, locked = ['scripts/hooks/h.js', 'scripts/lib/a.js']) => {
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
      return checkClosure(root);
    };

    it('passes ordinary hook code that loads only locked helpers', () => {
      const hook = "require('fs'); require('../lib/a'); module.exports = { run() {}, require: 1 };\n"
        + "const pkg = { require: {} }; pkg.require; if (require.main === module) {} typeof module; module.filename;\n";
      expect(fixture({ 'scripts/hooks/h.js': hook })).toMatchObject({ missing: [], violations: [] });
    });

    it('reports an extensionless file that shadows a locked helper', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a');\n", 'scripts/lib/a': lib })).toMatchObject({ missing: ['scripts/lib/a'], violations: [] });
    });

    it('reads a locked path that contains a space', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a b');\n", 'scripts/lib/a b.js': lib }, ['scripts/hooks/h.js', 'scripts/lib/a b.js'])).toMatchObject({ missing: [], violations: [] });
    });

    it('follows the file when a directory of the same name sits beside it', () => {
      expect(fixture({ 'scripts/hooks/h.js': "require('../lib/a');\n", 'scripts/lib/a/package.json': '{"main": "../b.js"}' })).toMatchObject({ missing: [], violations: [] });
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
      ['a computed argument', "require('../lib/' + 'a');"],
      ['a template with an expression', 'const n = "a"; require(`../lib/${n}`);'],
      ['a computed require.resolve', 'require.resolve(process.argv[2]);'],
      ['a computed require member', "require['resolve']('../lib/a');"],
      ['module.require', "module.require('../lib/a');"],
      ["module['require']", "module['require']('../lib/a');"],
      ['require.main.require', "require.main.require('../lib/a');"],
      ['createRequire', "const { createRequire } = require('module'); createRequire(__filename)('../lib/a');"],
      ['the module builtin', "require('node:module');"],
      ['a dynamic import', "import('../lib/a.js');"],
      ['a package', "require('left-pad');"],
      ['an unresolvable path', "require('../lib/nope');"],
      ['a directory load', "require('../lib/d/');", { 'scripts/lib/d/index.js': lib }],
    ])('fails closed on %s', (_n, hook, extra = {}) => {
      expect(fixture({ 'scripts/hooks/h.js': hook + '\n', ...extra }).violations).not.toEqual([]);
    });
  });
});
