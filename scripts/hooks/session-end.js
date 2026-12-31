#!/usr/bin/env node
/**
 * Stop Hook (Session End) - Persist learnings during active sessions
 *
 * Cross-platform (Windows, macOS, Linux)
 *
 * Runs on Stop events (after each response). Extracts a meaningful summary
 * from the session transcript (via stdin JSON transcript_path) and updates a
 * session file for cross-session continuity.
 */

const path = require('path');
const fs = require('fs');
const {
  getSessionsDir,
  getClaudeDir,
  getDateString,
  getTimeString,
  getSessionIdShort,
  sanitizeSessionId,
  getProjectName,
  ensureDir,
  readFile,
  writeFile,
  runCommand,
  stripAnsi,
  log
} = require('../lib/utils');
const { scanTranscript } = require('./lib/transcript-scan');

const SUMMARY_START_MARKER = '<!-- ECC:SUMMARY:START -->';
const SUMMARY_END_MARKER = '<!-- ECC:SUMMARY:END -->';
const SESSION_SEPARATOR = '\n---\n';

const MAX_USER_MESSAGES = 10;
const MAX_TOOLS = 20;
const MAX_FILES = 30;

// Distinct values in first-seen order, capped: later values never displace earlier ones.
// Names and paths are kept only as strings: the state is cached as JSON.
const str = v => (typeof v === 'string' ? v : '');

function addFirstSeen(list, value, cap) {
  if (list.length < cap && !list.includes(value)) list.push(value);
}

// Lists a user-type entry unless it is a harness notice. Claude Code marks each prompt with its source,
// and its own notices with 'system'. In a transcript that has sources, the only unmarked entries the user
// typed are slash commands and ! commands; the rest are output, interruption notes and the like. An older
// transcript has no sources, and its unmarked entries are all kept, as before. The first source can come
// late, so both lists are kept: typed, and everything that is not marked as a notice. An unmarked entry
// before the first source counts as typed unless it reads as harness text: an older session may be resumed.
const TYPED_COMMAND = /^<(?:command-name|command-message|bash-input)>/;
const HARNESS_TEXT = /^(?:<[a-z]+(?:-[a-z]+)+>|\[Request interrupted)/;

function isFromUser(entry) {
  if (entry.promptSource) return entry.promptSource !== 'system';
  return ['human', 'channel'].includes(entry.origin?.kind);
}

function isMarked(entry) {
  return [entry.promptSource, entry.origin, entry.isMeta, entry.isCompactSummary].some(Boolean);
}

function looksTyped(s, text) {
  if (TYPED_COMMAND.test(text)) return true;
  return !s.hasSources && !HARNESS_TEXT.test(text);
}

function addUserText(s, entry, text) {
  const fromUser = isFromUser(entry);
  if (!fromUser && isMarked(entry)) return;
  addLast(s.unmarkedToo, text);
  s.unmarkedTooTotal++;
  if (fromUser || looksTyped(s, text)) {
    addLast(s.typed, text);
    s.typedTotal++;
  }
}

function addLast(list, text) {
  list.push(text.slice(0, 200));
  if (list.length > MAX_USER_MESSAGES) list.shift();
}

// Folds one transcript line into the running summary state.
function addSummaryLine(s, line) {
  if (!line) return;
  s.lines++;
  try {
    const entry = JSON.parse(line);

    // Collect user messages (first 200 chars each)
    if (entry.type === 'user' || entry.role === 'user' || entry.message?.role === 'user') {
      // Support both direct content and nested message.content (Claude Code JSONL format)
      const rawContent = entry.message?.content ?? entry.content;
      const text = typeof rawContent === 'string'
        ? rawContent
        : Array.isArray(rawContent)
          ? rawContent.map(c => (c && c.text) || '').join(' ')
          : '';
      const cleaned = stripAnsi(text).trim();
      if (entry.promptSource) s.hasSources = true;
      if (cleaned) addUserText(s, entry, cleaned);
    }

    // Collect tool names and modified files (direct tool_use entries)
    if (entry.type === 'tool_use' || entry.tool_name) {
      const toolName = str(entry.tool_name) || str(entry.name);
      if (toolName) addFirstSeen(s.toolsUsed, toolName, MAX_TOOLS);

      const filePath = str(entry.tool_input?.file_path) || str(entry.input?.file_path);
      if (filePath && (toolName === 'Edit' || toolName === 'Write')) {
        addFirstSeen(s.filesModified, filePath, MAX_FILES);
      }
    }

    // Extract tool uses from assistant message content blocks (Claude Code JSONL format)
    if (entry.type === 'assistant' && Array.isArray(entry.message?.content)) {
      for (const block of entry.message.content) {
        if (block.type === 'tool_use') {
          const toolName = str(block.name);
          if (toolName) addFirstSeen(s.toolsUsed, toolName, MAX_TOOLS);

          const filePath = str(block.input?.file_path);
          if (filePath && (toolName === 'Edit' || toolName === 'Write')) {
            addFirstSeen(s.filesModified, filePath, MAX_FILES);
          }
        }
      }
    }
  } catch {
    s.parseErrors++;
  }
}

/**
 * Extract a meaningful summary from the session transcript: the user messages
 * (tasks requested), tools used and files modified. Reads only the lines appended
 * since the last run (#1336).
 */
function extractSessionSummary(transcriptPath) {
  const s = scanTranscript(transcriptPath, {
    cacheDir: path.join(getClaudeDir(), 'cache', 'transcript-scan'),
    name: 'session-end',
    callerFile: __filename,
    deps: [require.resolve('../lib/utils')],   // stripAnsi
    init: () => ({
      hasSources: false, lines: 0, parseErrors: 0, typedTotal: 0, unmarkedTooTotal: 0,
      typed: [], unmarkedToo: [], toolsUsed: [], filesModified: []
    }),
    reduce: addSummaryLine
  });
  if (!s) return null;

  if (s.parseErrors > 0) {
    log(`[SessionEnd] Skipped ${s.parseErrors}/${s.lines} unparseable transcript lines`);
  }

  const totalMessages = s.hasSources ? s.typedTotal : s.unmarkedTooTotal;
  // With a source seen, an empty list still replaces one written before the source came.
  const isEmpty = totalMessages + s.toolsUsed.length === 0;
  if (!s.hasSources && isEmpty) return null;

  return {
    userMessages: s.hasSources ? s.typed : s.unmarkedToo, // Last 10 user messages
    toolsUsed: s.toolsUsed,
    filesModified: s.filesModified,
    totalMessages
  };
}

// run-with-flags calls run() in-process (#1319). Errors are logged, never thrown: a Stop hook must not fail.
async function run(stdinData) {
  try {
    await main(stdinData);
  } catch (err) {
    console.error('[SessionEnd] Error:', err.message);
  }
}

// Direct CLI: reads hook input from stdin (Claude Code provides transcript_path via stdin JSON).
if (require.main === module) {
  const MAX_STDIN = 1024 * 1024;
  let stdinData = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', chunk => {
    if (stdinData.length < MAX_STDIN) {
      const remaining = MAX_STDIN - stdinData.length;
      stdinData += chunk.substring(0, remaining);
    }
  });
  process.stdin.on('end', () => run(stdinData).then(() => process.exit(0)));
}

function getSessionMetadata() {
  const branchResult = runCommand('git rev-parse --abbrev-ref HEAD');

  return {
    project: getProjectName() || 'unknown',
    branch: branchResult.success ? branchResult.output : 'unknown',
    worktree: process.cwd()
  };
}

function extractHeaderField(header, label) {
  const match = header.match(new RegExp(`\\*\\*${escapeRegExp(label)}:\\*\\*\\s*(.+)$`, 'm'));
  return match ? match[1].trim() : null;
}

function buildSessionHeader(today, currentTime, metadata, existingContent = '') {
  const headingMatch = existingContent.match(/^#\s+.+$/m);
  const heading = headingMatch ? headingMatch[0] : `# Session: ${today}`;
  const date = extractHeaderField(existingContent, 'Date') || today;
  const started = extractHeaderField(existingContent, 'Started') || currentTime;

  return [
    heading,
    `**Date:** ${date}`,
    `**Started:** ${started}`,
    `**Last Updated:** ${currentTime}`,
    `**Project:** ${metadata.project}`,
    `**Branch:** ${metadata.branch}`,
    `**Worktree:** ${metadata.worktree}`,
    ''
  ].join('\n');
}

function mergeSessionHeader(content, today, currentTime, metadata) {
  const separatorIndex = content.indexOf(SESSION_SEPARATOR);
  if (separatorIndex === -1) {
    return null;
  }

  const existingHeader = content.slice(0, separatorIndex);
  const body = content.slice(separatorIndex + SESSION_SEPARATOR.length);
  const nextHeader = buildSessionHeader(today, currentTime, metadata, existingHeader);
  return `${nextHeader}${SESSION_SEPARATOR}${body}`;
}

async function main(stdinData) {
  // Parse stdin JSON to get transcript_path; fall back to env var on missing,
  // empty, or non-string values as well as on malformed JSON.
  let transcriptPath = null;
  try {
    const input = JSON.parse(stdinData);
    if (input && typeof input.transcript_path === 'string' && input.transcript_path.length > 0) {
      transcriptPath = input.transcript_path;
    }
  } catch {
    // Malformed stdin: fall through to the env-var fallback below.
  }
  if (!transcriptPath) {
    const envTranscriptPath = process.env.CLAUDE_TRANSCRIPT_PATH;
    if (typeof envTranscriptPath === 'string' && envTranscriptPath.length > 0) {
      transcriptPath = envTranscriptPath;
    }
  }

  const sessionsDir = getSessionsDir();
  const today = getDateString();
  // Derive shortId from transcript_path UUID when available, using the SAME
  // last-8-chars convention as getSessionIdShort(sessionId.slice(-8)). This keeps
  // backward compatibility for normal sessions (the derived shortId matches what
  // getSessionIdShort() would have produced from the same UUID), while making
  // every session map to a unique filename based on its own transcript UUID.
  //
  // Without this, a parent session and any `claude -p ...` subprocess spawned by
  // another Stop hook share the project-name fallback filename, and the subprocess
  // overwrites the parent's summary. See issue #1494 for full repro details.
  let shortId = null;
  if (transcriptPath) {
    const m = path.basename(transcriptPath).match(/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$/i);
    if (m) {
      // Run through sanitizeSessionId() for byte-for-byte parity with
      // getSessionIdShort(sessionId.slice(-8)).
      shortId = sanitizeSessionId(m[1].slice(-8).toLowerCase());
    }
  }
  if (!shortId) { shortId = getSessionIdShort(); }
  const sessionFile = path.join(sessionsDir, `${today}-${shortId}-session.tmp`);
  const sessionMetadata = getSessionMetadata();

  ensureDir(sessionsDir);

  const currentTime = getTimeString();

  // Try to extract summary from transcript
  let summary = null;

  if (transcriptPath) {
    if (fs.existsSync(transcriptPath)) {
      summary = extractSessionSummary(transcriptPath);
    } else {
      log(`[SessionEnd] Transcript not found: ${transcriptPath}`);
    }
  }

  if (fs.existsSync(sessionFile)) {
    const existing = readFile(sessionFile);
    let updatedContent = existing;

    if (existing) {
      const merged = mergeSessionHeader(existing, today, currentTime, sessionMetadata);
      if (merged) {
        updatedContent = merged;
      } else {
        log(`[SessionEnd] Failed to normalize header in ${sessionFile}`);
      }
    }

    // If we have a new summary, update only the generated summary block.
    // This keeps repeated Stop invocations idempotent and preserves
    // user-authored sections in the same session file.
    if (summary && updatedContent) {
      const summaryBlock = buildSummaryBlock(summary);

      // Use function replacers: summaryBlock embeds raw user-message text, and a
      // string replacement argument interprets $-sequences ($&, $$, $`, $', $n).
      // A $& in a user message would otherwise re-inject the entire matched block
      // and corrupt the persisted summary. A function replacer is treated literally.
      if (updatedContent.includes(SUMMARY_START_MARKER) && updatedContent.includes(SUMMARY_END_MARKER)) {
        updatedContent = updatedContent.replace(
          new RegExp(`${escapeRegExp(SUMMARY_START_MARKER)}[\\s\\S]*?${escapeRegExp(SUMMARY_END_MARKER)}`),
          () => summaryBlock
        );
      } else {
        // Migration path for files created before summary markers existed.
        updatedContent = updatedContent.replace(
          /## (?:Session Summary|Current State)[\s\S]*?$/,
          () => `${summaryBlock}\n\n### Notes for Next Session\n-\n\n### Context to Load\n\`\`\`\n[relevant files]\n\`\`\`\n`
        );
      }
    }

    if (updatedContent) {
      writeFile(sessionFile, updatedContent);
    }

    log(`[SessionEnd] Updated session file: ${sessionFile}`);
  } else {
    // Create new session file
    const summarySection = summary
      ? `${buildSummaryBlock(summary)}\n\n### Notes for Next Session\n-\n\n### Context to Load\n\`\`\`\n[relevant files]\n\`\`\``
      : `## Current State\n\n[Session context goes here]\n\n### Completed\n- [ ]\n\n### In Progress\n- [ ]\n\n### Notes for Next Session\n-\n\n### Context to Load\n\`\`\`\n[relevant files]\n\`\`\``;

    const template = `${buildSessionHeader(today, currentTime, sessionMetadata)}${SESSION_SEPARATOR}${summarySection}
`;

    writeFile(sessionFile, template);
    log(`[SessionEnd] Created session file: ${sessionFile}`);
  }
}

function buildSummarySection(summary) {
  let section = '## Session Summary\n\n';

  // Tasks (from user messages — collapse newlines and escape backticks to prevent markdown breaks)
  section += '### Tasks\n';
  for (const msg of summary.userMessages) {
    section += `- ${msg.replace(/\n/g, ' ').replace(/`/g, '\\`')}\n`;
  }
  section += '\n';

  // Files modified
  if (summary.filesModified.length > 0) {
    section += '### Files Modified\n';
    for (const f of summary.filesModified) {
      section += `- ${f}\n`;
    }
    section += '\n';
  }

  // Tools used
  if (summary.toolsUsed.length > 0) {
    section += `### Tools Used\n${summary.toolsUsed.join(', ')}\n\n`;
  }

  section += `### Stats\n- Total user messages: ${summary.totalMessages}\n`;

  return section;
}

function buildSummaryBlock(summary) {
  return `${SUMMARY_START_MARKER}\n${buildSummarySection(summary).trim()}\n${SUMMARY_END_MARKER}`;
}

function escapeRegExp(value) {
  return String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

module.exports = { run };
