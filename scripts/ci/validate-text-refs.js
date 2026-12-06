#!/usr/bin/env node
'use strict';

/**
 * Dead references in agent-facing Markdown: skills/, agents/, commands/, rules/
 * and .claude/CLAUDE.md. Two forms only, by design (#1241):
 *   - a code span that is exactly a repo-relative file path under a known
 *     top-level directory, with a source, config or doc extension (PATH_REF lists
 *     them) and no .. segment, e.g. `scripts/foo.sh`; it must exist at the repo root,
 *     beside the skill (skills/<name>/...), or beside the Markdown file;
 *   - a busdriver:<name> reference in visible text, a code span or a code block;
 *     <name> must be a skill, agent or command.
 * Markdown is parsed with markdown-it (CommonMark), so code spans, escapes, link
 * destinations and reference definitions follow the spec rather than a regex.
 * Raw HTML is plain text, as an agent reads it, so names in comments and tags are
 * checked too. Out of scope: link destinations, paths in code blocks, plugin-root
 * variables, globs, and runtime state such as .lock or .pid files, which do not
 * exist in a checkout. A path
 * containing path/to/ is a placeholder. An error names the line range of the
 * block holding the reference (in a code block, the exact line).
 * Reads the filesystem, not git, so it also runs on a copy without .git.
 */

const fs = require('fs');
// A file or root name may hold control characters, # or ::, which a CI runner
// reads as a new log line or a workflow command (::cmd, ##[cmd]), so they are
// printed escaped. Every failure, a thrown one included, is printed this way, and the exit
// code is set rather than forced, so stderr is flushed in full.
const safe = s => String(s)
  .replace(/[\x00-\x1f\x7f#]/g, c => `\\x${c.charCodeAt(0).toString(16).padStart(2, '0')}`)
  .replace(/::/g, ':\\x3a');
process.on('uncaughtException', e => {
  console.error(`ERROR: ${safe(e && e.message ? e.message : e)}`);
  process.exitCode = 1;
});
const path = require('path');
const MarkdownIt = require('markdown-it');

// The optional argument is the repo to check; the test points it at a fixture repo.
// nosemgrep: javascript.lang.security.audit.path-traversal.path-join-resolve-traversal.path-join-resolve-traversal
const ROOT = path.resolve(process.argv[2] || path.join(__dirname, '../..'));
// nosemgrep: javascript.lang.security.audit.path-traversal.path-join-resolve-traversal.path-join-resolve-traversal
const abs = rel => path.join(ROOT, rel);
const DIRS = ['skills', 'agents', 'commands', 'rules'];
// Path characters are letters, digits, _ . / @ + and -, so a glob, a variable or a
// shell operator never forms a path reference.
const PATH_REF = /^(?:skills|agents|commands|scripts|hooks|rules|tests|__tests__|docs)\/[\p{L}\p{M}\p{N}_.\/@+-]+\.(?:md|sh|bash|js|cjs|mjs|ts|py|json|jsonc|yml|yaml|toml|txt|tsv)$/u;
// A name is the whole run of letters, digits, _, - and inner dots after the
// prefix, so a typo is not read as a valid prefix and busdriver:build.docs is one
// name; trailing dots end a sentence. Only a file name in this alphabet registers.
const CH = '\\p{L}\\p{M}\\p{N}_-';
// nosemgrep: javascript.lang.security.audit.detect-non-literal-regexp.detect-non-literal-regexp
const NAME_REF = new RegExp(`(?<![${CH}])busdriver:([.${CH}]*[${CH}])`, 'gu');
// nosemgrep: javascript.lang.security.audit.detect-non-literal-regexp.detect-non-literal-regexp
const NAME_ONLY = new RegExp(`^[.${CH}]*[${CH}]$`, 'u');

// Directory listings, read once each; a segment must appear in its parent's
// listing, so a case-insensitive checkout agrees with a case-sensitive one.
const dirEntries = new Map();
const entries = dir => {
  // nosemgrep: javascript.lang.security.audit.path-traversal.path-join-resolve-traversal.path-join-resolve-traversal
  if (!dirEntries.has(dir)) dirEntries.set(dir, new Set(fs.readdirSync(abs(dir))));
  return dirEntries.get(dir);
};
// A file counts only when it is a regular file reached without any symlink, so a
// directory or a link (to a file or through a parent dir) never satisfies a
// reference or registers a name. Each segment is checked with lstat in turn, and
// only below a segment already known to be a real directory, so nothing outside
// the checkout is read or even looked up.
// lookup: a path this spot cannot reach (missing, unreadable, too long) is only a
// miss, since another spot may hold the file and a reference no spot holds is
// reported; for an input it is an error, so an input is never skipped unread.
// Segment i of segs is listed in its parent and is a real directory (or, last, a file).
const realSeg = (segs, i) => {
  if (!entries(segs.slice(0, i).join('/') || '.').has(segs[i])) return false;
  // nosemgrep: javascript.lang.security.audit.path-traversal.path-join-resolve-traversal.path-join-resolve-traversal
  const st = fs.lstatSync(abs(segs.slice(0, i + 1).join('/')));
  return i < segs.length - 1 ? st.isDirectory() : st.isFile();
};
const MISS = ['ENOENT', 'ENOTDIR', 'ELOOP'];
const LOOKUP_MISS = [...MISS, 'EACCES', 'ENAMETOOLONG'];
const isFile = (rel, lookup = false) => {
  rel = path.posix.normalize(rel);
  if (/^(\/|\.\.(\/|$))/.test(rel)) return false; // outside the checkout
  const segs = rel.split('/');
  try {
    return segs.every((_, i) => realSeg(segs, i));
  } catch (e) {
    if ((lookup ? LOOKUP_MISS : MISS).includes(e.code)) return false;
    throw e;
  }
};
// The walk never follows a symlinked directory (a Dirent of a link is neither a
// directory nor a file), so no tree outside the checkout is enumerated. A tests/ or
// fixtures/ directory holds no agent-facing text and is not entered, except as a
// skill: a directory directly under skills/ is a skill whatever its name.
const walk = dir => fs.readdirSync(abs(dir), { withFileTypes: true }).flatMap(e => {
  const rel = `${dir}/${e.name}`;
  if (e.isDirectory()) {
    return ['tests', 'fixtures'].includes(e.name) && dir !== 'skills' ? [] : walk(rel);
  }
  return e.isFile() ? [rel] : [];
});
// lstat only: a symlink is never a directory here, and its target is not probed.
const isDir = rel => {
  try {
    return fs.lstatSync(abs(rel)).isDirectory();
  } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return false;
    throw e;
  }
};
// Only Markdown is ever read or registered.
const list = dir => (isDir(dir) ? walk(dir) : []).filter(f => f.endsWith('.md') && isFile(f));

// A missing or mistyped root must not read as a repository with nothing to
// check, and is caught before any other tree is walked. Each tree is walked once.
const files = { skills: list('skills') };
if (!files.skills.some(f => /^skills\/[^/]+\/SKILL\.md$/.test(f))) {
  throw new Error(`${ROOT} has no skills/<name>/SKILL.md; is it the repository root?`);
}
for (const d of DIRS) files[d] ||= list(d);
const names = new Set([
  ...files.skills.map(f => /^skills\/([^/]+)\/SKILL\.md$/.exec(f)?.[1]),
  ...files.agents.concat(files.commands).map(f => /^(?:agents|commands)\/([^/]+)\.md$/.exec(f)?.[1]),
].filter(n => n && NAME_ONLY.test(n)));

const text = DIRS.flatMap(d => files[d]);
// A symlinked .claude is never entered, so its target is not even looked at.
if (isDir('.claude') && isFile('.claude/CLAUDE.md')) text.push('.claude/CLAUDE.md');

// Strict CommonMark with raw HTML as plain text: agents read these files as
// source, so a comment or a tag is read like any other text.
// No nesting limit: the preset's limit drops deeper text silently. A file nested
// past the stack is reported as unparsed instead (see below).
const md = new MarkdownIt('commonmark', { html: false, maxNesting: Infinity });
const errors = [];
for (const f of text) {
  const skillDir = /^skills\/[^/]+/.exec(f)?.[0];
  const dir = path.posix.dirname(f);
  // A reference is reported with the line range of the block that holds it.
  let where = '';
  const dead = ref => errors.push(`dead reference ${f}:${where} ${ref}`);
  const checkPath = p => {
    if (!PATH_REF.test(p)) return;
    // A .. segment is never accepted: it would only resolve after normalizing
    // away a directory that may not exist.
    if (p.split('/').includes('..')) { dead(p); return; }
    if (/(^|\/)path\/to\//.test(p)) return;
    const spots = [p, skillDir && `${skillDir}/${p}`, path.posix.join(dir, p)].filter(Boolean);
    if (!spots.some(x => isFile(x, true))) dead(p);
  };
  const checkNames = s => {
    for (const [ref, name] of s.matchAll(NAME_REF)) {
      if (!names.has(name)) dead(ref);
    }
  };
  // Names are matched in each run of text between line breaks, code spans and
  // link edges, so emphasis inside a name (busdriver:**x**) does not split it; a
  // code span and a link label are each checked on their own. Link destinations
  // live in attributes and reference definitions leave no token, so neither
  // reaches the checks.
  let seen = '';
  const flush = () => { checkNames(seen); seen = ''; };
  const SPLIT = ['softbreak', 'hardbreak', 'link_open', 'link_close'];
  const inline = tokens => {
    for (const t of tokens) {
      if (SPLIT.includes(t.type)) flush();
      else if (t.type === 'code_inline') {
        flush();
        checkPath(t.content);
        checkNames(t.content);
      } else if (t.type === 'text') seen += t.content;
      // An image's description is its own run of text.
      if (t.children) { flush(); inline(t.children); flush(); }
    }
    flush();
  };
  let tokens;
  try {
    tokens = md.parse(fs.readFileSync(abs(f), 'utf8'), {});
  } catch (e) {
    if (!(e instanceof RangeError)) throw e;
    errors.push(`${f} is nested too deeply to check`);
    continue;
  }
  for (const t of tokens) {
    if (t.map) where = t.map[1] - t.map[0] > 1 ? `${t.map[0] + 1}-${t.map[1]}` : `${t.map[0] + 1}`;
    if (t.type === 'inline') inline(t.children);
    else if (t.type === 'fence' || t.type === 'code_block') {
      // A fence's content starts on the line after its opening fence.
      const first = t.map[0] + 1 + (t.type === 'fence' ? 1 : 0);
      t.content.split('\n').forEach((s, i) => { where = `${first + i}`; checkNames(s); });
    }
  }
}

if (errors.length) {
  errors.forEach(e => console.error(`ERROR: ${safe(e)}`));
  process.exitCode = 1;
} else {
  console.log(`Validated references in ${text.length} agent-facing files`);
}
