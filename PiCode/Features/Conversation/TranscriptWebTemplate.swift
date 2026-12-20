//
//  TranscriptWebTemplate.swift
//  PiCode
//
//  Self-contained, zero-CDN, GPU-composited HTML/CSS/JS renderer for the
//  conversation transcript WKWebView.
//
//  Key performance & native-feel properties:
//   - WebKit off-main-thread GPU compositor scrolling (locked 120fps ProMotion).
//   - Native WebKit root-document `TiledCoreAnimationDrawingArea` scrolling
//     (locked 120fps ProMotion with zero `content-visibility: auto` height jumps).
//   - Block-level streaming freeze: settled Markdown blocks never re-parse or
//     replace their DOM nodes while the live tail block streams.
//   - Zero-jump prepend anchoring + instant upward-wheel unpinning.
//   - Pixel-matched Pie Light/Dark palette, typography, hover tooltips, inline
//     fork editing, expandable tool/codemode timelines, and floating selection
//     annotation pill.
//

import Foundation

enum TranscriptWebTemplate {
    /// Shared Markdown prose, code card, syntax token, and GFM table CSS used by
    /// both the conversation transcript WebView and the Inspector `.md` preview.
    static let markdownCSS: String = #"""
.md-block + .md-block { margin-top: 10px; }
.md-block > :first-child { margin-top: 0; }
.md-block > :last-child { margin-bottom: 0; }

.md-block p { margin: 0 0 10px 0; }
.md-block p:last-child { margin-bottom: 0; }

.md-block h1, .md-block h2, .md-block h3, .md-block h4, .md-block h5, .md-block h6 {
  font-size: var(--font-size);
  font-weight: 650;
  line-height: 1.45;
  margin: 14px 0 6px 0;
  color: var(--fg);
}
.md-block h1 { font-weight: 700; }

.md-block ul, .md-block ol {
  margin: 6px 0 10px 0;
  padding-left: 22px;
}
.md-block li { margin: 3px 0; }
.md-block li > p { margin: 0 0 4px 0; }
.md-block li.task-item { list-style: none; margin-left: -18px; }
.md-block .task-box {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 14px;
  height: 14px;
  border-radius: 3.5px;
  border: 1.3px solid var(--border);
  margin-right: 6px;
  vertical-align: -2px;
  font-size: 10px;
}
.md-block .task-box.checked {
  background: var(--accent);
  border-color: var(--accent);
  color: #fff;
}

.md-block blockquote {
  margin: 8px 0 10px 0;
  padding: 2px 0 2px 12px;
  border-left: 2.5px solid var(--border);
  color: var(--fg-2);
}

.md-block hr {
  border: none;
  height: 1px;
  background: var(--border);
  margin: 14px 0;
}

.md-block a {
  color: var(--accent);
  text-decoration: underline;
  text-underline-offset: 2px;
  text-decoration-color: color-mix(in srgb, var(--accent) 45%, transparent);
  cursor: pointer;
}
.md-block a:hover {
  text-decoration-color: var(--accent);
}
.md-block a.file-ref {
  font-family: var(--code-font);
  font-size: var(--code-size);
  background: var(--inline-code-bg);
  padding: 1px 5px;
  border-radius: 5px;
  text-decoration: none;
}
.md-block a.file-ref:hover {
  background: var(--accent-soft);
}

.md-block code.inline-code {
  font-family: var(--code-font);
  font-size: var(--code-size);
  background: var(--inline-code-bg);
  color: var(--fg);
  padding: 1px 5px;
  border-radius: 5px;
}

/* Fenced Code Block */
.code-card {
  margin: 10px 0;
  border-radius: 10px;
  border: 1px solid var(--border-subtle);
  background: var(--code-bg);
  overflow: hidden;
}
.code-card-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 5px 10px 5px 12px;
  background: var(--code-header-bg);
  border-bottom: 1px solid var(--border-subtle);
  user-select: none;
  -webkit-user-select: none;
}
.code-lang {
  font-family: var(--code-font);
  font-size: 11px;
  color: var(--fg-3);
  text-transform: lowercase;
}
.code-copy-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  border: none;
  background: transparent;
  color: var(--fg-2);
  font-size: 11.5px;
  padding: 2px 6px;
  border-radius: 5px;
  cursor: pointer;
}
.code-copy-btn:hover { background: var(--hover-bg); color: var(--fg); }
.code-copy-btn.copied { color: var(--added); }
.code-card pre {
  margin: 0;
  padding: 10px 12px;
  overflow-x: auto;
  font-family: var(--code-font);
  font-size: var(--code-size);
  line-height: 1.52;
  tab-size: 4;
}
.code-card pre code {
  font-family: inherit;
  font-size: inherit;
  white-space: pre;
}
.tok-kw { color: var(--syn-kw); font-weight: 500; }
.tok-str { color: var(--syn-str); }
.tok-num { color: var(--syn-num); }
.tok-com { color: var(--syn-com); font-style: italic; }
.tok-type { color: var(--syn-type); }
.tok-fn { color: var(--syn-fn); }
.tok-prop { color: var(--syn-prop); }
.tok-diff-add { display: inline-block; width: 100%; background: rgba(38, 133, 71, 0.14); color: var(--added); }
.tok-diff-del { display: inline-block; width: 100%; background: rgba(184, 51, 56, 0.14); color: var(--removed); }
.tok-diff-hdr { color: var(--accent); }

/* GFM Table */
.md-table-wrap {
  margin: 10px 0;
  overflow-x: auto;
  border: 1px solid var(--border);
  border-radius: 9px;
}
.md-table-wrap table {
  width: 100%;
  border-collapse: collapse;
  font-size: var(--notice-size);
}
.md-table-wrap th, .md-table-wrap td {
  padding: 7px 11px;
  border-bottom: 1px solid var(--border-subtle);
  text-align: left;
  vertical-align: top;
}
.md-table-wrap th {
  font-weight: 600;
  background: var(--code-header-bg);
  color: var(--fg);
}
.md-table-wrap tr:last-child td { border-bottom: none; }
"""#

    /// Shared zero-dependency HTML escaper, syntax highlighter, and GFM Markdown
    /// renderer JS used by both `TranscriptWebView` and `FileHTMLPreviewDocument`.
    /// Expects `iconHtml(name, cls)` and `str(key, fallback)` in enclosing scope.
    static let markdownRendererJS: String = #"""
  function escapeHtml(s) {
    if (!s) return '';
    return String(s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function escapeAttr(s) {
    return escapeHtml(s).replace(/'/g, '&#39;');
  }

  // MARK: - Syntax Highlighter (Fast Single-Pass Tokenizer)

  const KW_SET = new Set([
    'func','struct','class','enum','protocol','extension','actor','let','var','if','else','switch','case','default',
    'for','while','repeat','return','guard','break','continue','import','private','fileprivate','internal','public',
    'static','final','override','mutating','nonmutating','async','await','throws','rethrows','try','catch','throw',
    'init','deinit','self','Self','super','true','false','nil','some','any','where','in','as','is','typealias',
    'function','const','export','from','new','typeof','instanceof','void','null','undefined','interface','type',
    'implements','readonly','abstract','declare','namespace','of','yield','fn','pub','mod','use','impl','trait',
    'match','loop','move','ref','mut','crate','unsafe','extern','def','elif','pass','lambda','with','None','True',
    'False','and','or','not','package','go','chan','defer','select','range','map','SELECT','FROM','WHERE','JOIN',
    'LEFT','RIGHT','INNER','ON','GROUP','BY','ORDER','LIMIT','INSERT','INTO','VALUES','UPDATE','SET','DELETE','CREATE','TABLE'
  ]);

  function highlightCode(code, lang) {
    const l = (lang || '').toLowerCase();
    if (l === 'diff' || l === 'patch') {
      return code.split('\n').map(line => {
        const esc = escapeHtml(line);
        if (line.startsWith('+') && !line.startsWith('+++')) return '<span class="tok-diff-add">' + esc + '</span>';
        if (line.startsWith('-') && !line.startsWith('---')) return '<span class="tok-diff-del">' + esc + '</span>';
        if (line.startsWith('@@') || line.startsWith('diff ')) return '<span class="tok-diff-hdr">' + esc + '</span>';
        return esc;
      }).join('\n');
    }
    if (!l || l === 'plain' || l === 'text' || l === 'txt') {
      return escapeHtml(code);
    }

    const tokenRe = /(\/\/[^\n]*|\/\*[\s\S]*?\*\/|#[^\n]*|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b0x[0-9a-fA-F_]+\b|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g;
    let out = '';
    let last = 0;
    let m;
    while ((m = tokenRe.exec(code)) !== null) {
      if (m.index > last) out += escapeHtml(code.slice(last, m.index));
      const tok = m[0];
      const esc = escapeHtml(tok);
      const ch = tok.charCodeAt(0);
      if (tok.startsWith('//') || tok.startsWith('/*') || (tok.startsWith('#') && (l === 'py' || l === 'python' || l === 'sh' || l === 'bash' || l === 'zsh' || l === 'yaml' || l === 'yml' || l === 'toml' || l === 'rb'))) {
        out += '<span class="tok-com">' + esc + '</span>';
      } else if (ch === 34 || ch === 39 || ch === 96) {
        out += '<span class="tok-str">' + esc + '</span>';
      } else if (ch >= 48 && ch <= 57) {
        out += '<span class="tok-num">' + esc + '</span>';
      } else if (KW_SET.has(tok)) {
        out += '<span class="tok-kw">' + esc + '</span>';
      } else if (ch >= 65 && ch <= 90 && tok.length > 1) {
        out += '<span class="tok-type">' + esc + '</span>';
      } else if (code.charCodeAt(tokenRe.lastIndex) === 40) {
        out += '<span class="tok-fn">' + esc + '</span>';
      } else {
        out += esc;
      }
      last = tokenRe.lastIndex;
    }
    if (last < code.length) out += escapeHtml(code.slice(last));
    return out;
  }

  // MARK: - GFM Markdown Renderer (Block-Level, Zero External Dependencies)

  function isSafeHref(url) {
    const trimmed = (url || '').trim();
    return /^(https?:|mailto:|picode:|#)/i.test(trimmed);
  }

  function renderInline(raw) {
    if (!raw) return '';
    // Protect inline code spans first so markers inside backticks are never parsed.
    const codeSpans = [];
    let text = raw.replace(/(`+)([\s\S]*?)\1/g, (_, ticks, body) => {
      const idx = codeSpans.length;
      codeSpans.push('<code class="inline-code">' + escapeHtml(body) + '</code>');
      return '\uE000C' + idx + '\uE001';
    });

    text = escapeHtml(text);

    // Markdown links: [label](url)
    text = text.replace(/\[([^\]]+)\]\(([^)\s]+(?:\s+"[^"]*")?)\)/g, (_, label, rawUrl) => {
      const url = rawUrl.replace(/\s+"[^"]*"$/, '').replace(/&amp;/g, '&');
      if (!isSafeHref(url)) return label;
      const isFile = url.toLowerCase().startsWith('picode://file');
      const cls = isFile ? ' class="file-ref"' : '';
      return '<a' + cls + ' href="' + escapeAttr(url) + '">' + label + '</a>';
    });

    // Bare autolinks http(s)://...
    text = text.replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, (full, lead, url) => {
      const clean = url.replace(/[.,;:!?]+$/, '');
      const trail = url.slice(clean.length);
      return lead + '<a href="' + escapeAttr(clean.replace(/&amp;/g, '&')) + '">' + clean + '</a>' + trail;
    });

    // Bold + italic, bold, italic, strikethrough
    text = text.replace(/\*\*\*([^*\n]+)\*\*\*/g, '<strong><em>$1</em></strong>');
    text = text.replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>');
    text = text.replace(/__([^_\n]+)__/g, '<strong>$1</strong>');
    text = text.replace(/~~([^~\n]+)~~/g, '<del>$1</del>');
    text = text.replace(/(^|[^\w*])\*([^*\n]+)\*(?!\w)/g, '$1<em>$2</em>');

    // Restore inline code spans
    text = text.replace(/\uE000C(\d+)\uE001/g, (_, idx) => codeSpans[Number(idx)] || '');
    return text;
  }

  function renderCodeCard(lang, code) {
    const cleanLang = (lang || '').trim().split(/\s+/)[0] || '';
    const highlighted = highlightCode(code, cleanLang);
    const copyLabel = escapeHtml(str('copy', 'Copy'));
    return (
      '<div class="code-card">' +
        '<div class="code-card-head">' +
          '<span class="code-lang">' + escapeHtml(cleanLang || 'text') + '</span>' +
          '<button class="code-copy-btn" data-action="copy-code">' +
            iconHtml('copy-01', 'ico-sm') + '<span>' + copyLabel + '</span>' +
          '</button>' +
        '</div>' +
        '<pre><code>' + highlighted + '</code></pre>' +
      '</div>'
    );
  }

  function isTableSeparator(line) {
    const t = line.trim();
    if (!t.includes('-')) return false;
    return /^\|?(\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?$/.test(t);
  }

  function splitTableRow(line) {
    let t = line.trim();
    if (t.startsWith('|')) t = t.slice(1);
    if (t.endsWith('|')) t = t.slice(0, -1);
    return t.split('|').map(c => c.trim());
  }

  function renderMarkdown(md) {
    if (!md) return '';
    const lines = md.replace(/\r\n/g, '\n').split('\n');
    let html = '';
    let i = 0;

    while (i < lines.length) {
      const line = lines[i];
      const trimmed = line.trim();

      if (!trimmed) { i++; continue; }

      // Fenced code block (``` or ~~~)
      const fenceMatch = trimmed.match(/^(`{3,}|~{3,})(.*)$/);
      if (fenceMatch) {
        const fenceChar = fenceMatch[1][0];
        const fenceLen = fenceMatch[1].length;
        const lang = fenceMatch[2].trim();
        const codeLines = [];
        i++;
        while (i < lines.length) {
          const ct = lines[i].trim();
          if (ct.length >= fenceLen && ct.split('').every(c => c === fenceChar)) {
            i++;
            break;
          }
          codeLines.push(lines[i]);
          i++;
        }
        html += renderCodeCard(lang, codeLines.join('\n'));
        continue;
      }

      // ATX Heading
      const headMatch = trimmed.match(/^(#{1,6})\s+(.+?)\s*#*$/);
      if (headMatch) {
        const lvl = headMatch[1].length;
        html += '<h' + lvl + '>' + renderInline(headMatch[2]) + '</h' + lvl + '>';
        i++;
        continue;
      }

      // Thematic break
      if (/^([-*_])(\s*\1){2,}$/.test(trimmed)) {
        html += '<hr>';
        i++;
        continue;
      }

      // GFM Table
      if (i + 1 < lines.length && line.includes('|') && isTableSeparator(lines[i + 1])) {
        const headers = splitTableRow(line);
        i += 2;
        const bodyRows = [];
        while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
          bodyRows.push(splitTableRow(lines[i]));
          i++;
        }
        let tbl = '<div class="md-table-wrap"><table><thead><tr>';
        for (const h of headers) tbl += '<th>' + renderInline(h) + '</th>';
        tbl += '</tr></thead><tbody>';
        for (const row of bodyRows) {
          tbl += '<tr>';
          for (let c = 0; c < headers.length; c++) {
            tbl += '<td>' + renderInline(row[c] || '') + '</td>';
          }
          tbl += '</tr>';
        }
        tbl += '</tbody></table></div>';
        html += tbl;
        continue;
      }

      // Blockquote
      if (trimmed.startsWith('>')) {
        const qLines = [];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          qLines.push(lines[i].trim().replace(/^>\s?/, ''));
          i++;
        }
        html += '<blockquote>' + renderMarkdown(qLines.join('\n')) + '</blockquote>';
        continue;
      }

      // List (unordered / ordered / task)
      const ulMatch = line.match(/^(\s*)[-*+]\s+(.*)$/);
      const olMatch = line.match(/^(\s*)\d+[.)]\s+(.*)$/);
      if (ulMatch || olMatch) {
        const isOrdered = !!olMatch;
        const tag = isOrdered ? 'ol' : 'ul';
        let listHtml = '<' + tag + '>';
        while (i < lines.length) {
          const cur = lines[i];
          if (!cur.trim()) {
            // Loose list bridge check
            let next = i + 1;
            while (next < lines.length && !lines[next].trim()) next++;
            if (next < lines.length && (isOrdered ? /^\s*\d+[.)]\s+/.test(lines[next]) : /^\s*[-*+]\s+/.test(lines[next]))) {
              i = next;
              continue;
            }
            break;
          }
          const m = isOrdered ? cur.match(/^(\s*)\d+[.)]\s+(.*)$/) : cur.match(/^(\s*)[-*+]\s+(.*)$/);
          if (!m) break;
          let itemText = m[2];
          i++;
          // Continuation lines indented under list item
          while (i < lines.length && /^\s{2,}\S/.test(lines[i]) && !/^\s*([-*+]|\d+[.)])\s+/.test(lines[i])) {
            itemText += '\n' + lines[i].trim();
            i++;
          }
          const task = !isOrdered ? itemText.match(/^\[( |x|X)\]\s+([\s\S]*)$/) : null;
          if (task) {
            const checked = task[1].toLowerCase() === 'x';
            listHtml += '<li class="task-item"><span class="task-box' + (checked ? ' checked' : '') + '">' + (checked ? '✓' : '') + '</span>' + renderInline(task[2]) + '</li>';
          } else {
            listHtml += '<li>' + renderInline(itemText).replace(/\n/g, '<br>') + '</li>';
          }
        }
        listHtml += '</' + tag + '>';
        html += listHtml;
        continue;
      }

      // Paragraph (accumulate until blank line or structural opener)
      const paraLines = [];
      while (i < lines.length) {
        const cur = lines[i];
        const ct = cur.trim();
        if (!ct) break;
        if (paraLines.length > 0 && (
          /^(`{3,}|~{3,})/.test(ct) ||
          /^#{1,6}\s+/.test(ct) ||
          /^([-*_])(\s*\1){2,}$/.test(ct) ||
          ct.startsWith('>') ||
          /^\s*([-*+]|\d+[.)])\s+/.test(cur)
        )) break;
        paraLines.push(cur);
        i++;
      }
      html += '<p>' + paraLines.map(renderInline).join('<br>') + '</p>';
    }

    return html;
  }
"""#

    static let html: String = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
:root {
  color-scheme: light;
  --bg: #ffffff;
  --fg: rgba(0, 0, 0, 0.88);
  --fg-2: rgba(0, 0, 0, 0.56);
  --fg-3: rgba(0, 0, 0, 0.36);
  --surface: #f7f7f8;
  --elevated: #fafafa;
  --bubble: #e7f3ff;
  --border: rgba(0, 0, 0, 0.09);
  --border-subtle: rgba(0, 0, 0, 0.06);
  --hover-bg: rgba(0, 0, 0, 0.055);
  --code-bg: #f6f7f9;
  --code-header-bg: rgba(0, 0, 0, 0.032);
  --inline-code-bg: rgba(0, 0, 0, 0.055);
  --accent: #007aff;
  --accent-soft: rgba(0, 122, 255, 0.12);
  --added: #268547;
  --removed: #b83338;
  --error-fg: #c9302c;
  --error-bg: rgba(201, 48, 44, 0.10);
  --warn-fg: #c97310;
  --tooltip-bg: #ffffff;
  --tooltip-fg: rgba(0, 0, 0, 0.86);
  --tooltip-border: rgba(0, 0, 0, 0.10);
  --tooltip-shadow: 0 4px 14px rgba(0, 0, 0, 0.12);
  --shimmer-hi: rgba(0, 0, 0, 0.88);
  --shimmer-lo: rgba(0, 0, 0, 0.42);
  --syn-kw: #9b2393;
  --syn-str: #c41a16;
  --syn-num: #1c00cf;
  --syn-com: #6a737d;
  --syn-type: #0b4f79;
  --syn-fn: #326d74;
  --syn-prop: #5c2699;
  --font-size: 14px;
  --code-size: 13px;
  --compact-code-size: 12px;
  --notice-size: 13px;
  --code-font: "SF Mono", ui-monospace, Menlo, Monaco, Consolas, monospace;
  --col-max: 736px;
  --col-pad: 22px;
  --row-gap: 20px;
  --bottom-inset: 96px;
}

html.dark {
  color-scheme: dark;
  --bg: #171717;
  --fg: rgba(255, 255, 255, 0.90);
  --fg-2: rgba(255, 255, 255, 0.58);
  --fg-3: rgba(255, 255, 255, 0.36);
  --surface: #1e1e1e;
  --elevated: #222222;
  --bubble: rgba(51, 107, 173, 0.40);
  --border: rgba(255, 255, 255, 0.10);
  --border-subtle: rgba(255, 255, 255, 0.06);
  --hover-bg: rgba(255, 255, 255, 0.08);
  --code-bg: #1e1e1e;
  --code-header-bg: rgba(255, 255, 255, 0.04);
  --inline-code-bg: rgba(255, 255, 255, 0.08);
  --accent: #3b9eff;
  --accent-soft: rgba(59, 158, 255, 0.16);
  --added: #63b07a;
  --removed: #cc666b;
  --error-fg: #f16b68;
  --error-bg: rgba(241, 107, 104, 0.14);
  --warn-fg: #f0a444;
  --tooltip-bg: #2a2a2c;
  --tooltip-fg: rgba(255, 255, 255, 0.92);
  --tooltip-border: rgba(255, 255, 255, 0.14);
  --tooltip-shadow: 0 6px 18px rgba(0, 0, 0, 0.45);
  --shimmer-hi: rgba(255, 255, 255, 0.92);
  --shimmer-lo: rgba(255, 255, 255, 0.44);
  --syn-kw: #fc5fa3;
  --syn-str: #fc6a5d;
  --syn-num: #d0bf69;
  --syn-com: #7f8c98;
  --syn-type: #9ef1dd;
  --syn-fn: #67b7a4;
  --syn-prop: #a167e6;
}

*, *::before, *::after { box-sizing: border-box; }

html, body {
  margin: 0;
  padding: 0;
  width: 100%;
  min-height: 100%;
  background: transparent;
  color: var(--fg);
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", system-ui, sans-serif;
  font-size: var(--font-size);
  line-height: 1.6;
  -webkit-font-smoothing: antialiased;
  text-rendering: optimizeLegibility;
}

html {
  overflow-y: auto;
  overflow-x: hidden;
  overscroll-behavior-y: contain;
}

#column {
  width: 100%;
  max-width: calc(var(--col-max) + var(--col-pad) * 2);
  margin: 0 auto;
  padding: 12px var(--col-pad) 0 var(--col-pad);
}

#bottom-spacer {
  height: calc(8px + var(--bottom-inset));
  pointer-events: none;
}

.pie-row {
  position: relative;
}

.pie-row.flash-highlight {
  animation: pie-highlight-pulse 1.3s ease-out;
  border-radius: 10px;
}

@keyframes pie-highlight-pulse {
  0% { background-color: var(--accent-soft); }
  100% { background-color: transparent; }
}

/* Icons */
.ico {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 15px;
  height: 15px;
  flex-shrink: 0;
}
.ico svg {
  width: 100%;
  height: 100%;
  display: block;
}
.ico-sm { width: 13px; height: 13px; }
.ico-xs { width: 11px; height: 11px; }

/* Spinner */
.spinner {
  width: 12px;
  height: 12px;
  border: 1.6px solid var(--border);
  border-top-color: var(--accent);
  border-radius: 50%;
  flex-shrink: 0;
  animation: pie-spin 0.75s linear infinite;
}
@keyframes pie-spin { to { transform: rotate(360deg); } }

/* Shimmer text (100% GPU) */
.shimmer-text {
  background: linear-gradient(90deg, var(--shimmer-lo) 0%, var(--shimmer-lo) 35%, var(--shimmer-hi) 50%, var(--shimmer-lo) 65%, var(--shimmer-lo) 100%);
  background-size: 240% 100%;
  -webkit-background-clip: text;
  background-clip: text;
  -webkit-text-fill-color: transparent;
  animation: pie-shimmer 1.85s linear infinite;
}
@keyframes pie-shimmer {
  0% { background-position: 140% 0; }
  100% { background-position: -100% 0; }
}
html.reduce-motion .shimmer-text {
  animation: none;
  background: none;
  -webkit-text-fill-color: var(--fg-2);
}

/* Streaming tail fade */
@keyframes pie-block-fade {
  from { opacity: 0.72; }
  to { opacity: 1; }
}
.md-block.is-streaming {
  animation: pie-block-fade 0.18s ease-out;
}
html.reduce-motion .md-block.is-streaming { animation: none; }

/* Top-center hover tooltip */
.has-tip {
  position: relative;
}
.has-tip::after {
  content: attr(data-tip);
  position: absolute;
  bottom: calc(100% + 7px);
  left: 50%;
  transform: translateX(-50%) translateY(3px);
  padding: 4px 8px;
  border-radius: 7px;
  background: var(--tooltip-bg);
  color: var(--tooltip-fg);
  border: 1px solid var(--tooltip-border);
  box-shadow: var(--tooltip-shadow);
  font-size: 11.5px;
  font-weight: 500;
  line-height: 1.25;
  white-space: nowrap;
  pointer-events: none;
  opacity: 0;
  transition: opacity 0.12s ease, transform 0.12s ease;
  z-index: 40;
}
.has-tip:hover::after {
  opacity: 1;
  transform: translateX(-50%) translateY(0);
}
.has-tip-end::after {
  left: auto;
  right: 0;
  transform: translateY(3px);
}
.has-tip-end:hover::after {
  transform: translateY(0);
}

/* Loading header */
.loading-header {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  color: var(--fg-2);
  font-size: 12px;
  padding: 4px 0;
}

/* User prompt */
.user-row {
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 4px;
}
.user-bubble {
  max-width: min(520px, 88%);
  background: var(--bubble);
  border-radius: 12px;
  padding: 9px 12px;
  word-break: break-word;
  white-space: pre-wrap;
  user-select: text;
  -webkit-user-select: text;
}
.skill-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 11.5px;
  font-weight: 500;
  color: var(--accent);
  background: var(--accent-soft);
  border-radius: 999px;
  padding: 2px 8px;
  margin-bottom: 5px;
}
.user-toggle-btn {
  background: none;
  border: none;
  color: var(--accent);
  font: inherit;
  font-size: 12px;
  padding: 4px 0 0 0;
  cursor: pointer;
  display: block;
}
.user-toggle-btn:hover { text-decoration: underline; }

.user-actions {
  display: flex;
  align-items: center;
  gap: 6px;
  height: 22px;
  color: var(--fg-3);
  font-size: 12px;
  user-select: none;
  -webkit-user-select: none;
}
.user-edit-box {
  width: 100%;
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 12px;
  padding: 10px 12px;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.user-edit-ta {
  width: 100%;
  min-height: 88px;
  max-height: 240px;
  resize: vertical;
  border: none;
  outline: none;
  background: transparent;
  color: var(--fg);
  font: inherit;
  line-height: 1.55;
}
.user-edit-err {
  color: var(--error-fg);
  font-size: 12px;
}
.user-edit-bar {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
.btn-pill {
  border: 1px solid var(--border);
  background: var(--elevated);
  color: var(--fg);
  border-radius: 999px;
  padding: 4px 12px;
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
}
.btn-pill:hover { background: var(--hover-bg); }
.btn-pill.primary {
  background: var(--fg);
  color: var(--bg);
  border-color: transparent;
}
.btn-pill:disabled { opacity: 0.45; cursor: default; }

/* Images strip */
.img-strip {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 8px;
}
.img-thumb {
  height: 140px;
  max-width: 240px;
  border-radius: 8px;
  border: 1px solid var(--border);
  object-fit: cover;
  background: var(--surface);
  cursor: zoom-in;
}

/* Icon action button */
.icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border: none;
  border-radius: 6px;
  background: transparent;
  color: var(--fg-2);
  cursor: pointer;
  padding: 0;
  transition: background-color 0.1s ease, color 0.1s ease;
}
.icon-btn:hover {
  background: var(--hover-bg);
  color: var(--fg);
}
.icon-btn.copied { color: var(--added); }

/* Activity Group (Tool / Thinking run) */
.group-wrap {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.group-header {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  background: none;
  border: none;
  padding: 2px 0;
  color: var(--fg-2);
  font: inherit;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
}
.group-header:hover:not(:has(.diff-stat-btn:hover)) { color: var(--fg); }
.group-header:hover:not(:has(.diff-stat-btn:hover)) .group-title:not(.shimmer-text) { color: var(--fg); }
.group-icon { color: var(--fg-2); }
.group-icon.active { color: var(--accent); }
.group-icon.error { color: var(--error-fg); }

.group-title {
  color: var(--fg-2);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 1 auto;
}
.group-subtitle {
  color: var(--fg-3);
  font-size: var(--notice-size);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 1 auto;
}
.group-subtitle.code {
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
}
.group-dur {
  color: var(--fg-3);
  font-size: var(--notice-size);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
  flex-shrink: 0;
}
.group-chevron {
  color: var(--fg-3);
  flex-shrink: 0;
  transition: transform 0.14s ease;
}
.group-chevron.open { transform: rotate(90deg); }
.group-spacer { flex: 1 1 auto; min-width: 6px; }

.fail-pill {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  padding: 1px 7px;
  border-radius: 999px;
  background: var(--error-bg);
  color: var(--error-fg);
  font-size: 11.5px;
  font-weight: 500;
  white-space: nowrap;
  flex-shrink: 0;
}

.diff-stat {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-family: var(--code-font);
  font-size: 12px;
  font-variant-numeric: tabular-nums;
  font-weight: 500;
  white-space: nowrap;
  flex-shrink: 0;
}
.diff-stat-btn {
  padding: 2px 6px;
  margin-right: -2px;
  border-radius: 5px;
  line-height: 1.35;
  cursor: pointer;
  transition: background-color 0.12s ease;
}
.diff-stat-btn:hover {
  background: var(--hover-bg);
}
.diff-stat-btn:focus-visible {
  outline: 1.5px solid var(--accent);
  outline-offset: 1px;
}
.diff-add { color: var(--added); }
.diff-del { color: var(--removed); }

.live-thought-preview {
  padding-left: 22px;
  color: var(--fg-2);
  font-size: var(--notice-size);
  border-left: 2px solid var(--border);
  margin-left: 7px;
}

.group-steps {
  display: flex;
  flex-direction: column;
  gap: 5px;
  padding-top: 2px;
}

.step-row {
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.step-btn {
  display: flex;
  align-items: center;
  gap: 7px;
  width: 100%;
  background: none;
  border: none;
  padding: 2px 4px;
  margin: 0 -4px;
  border-radius: 6px;
  color: var(--fg-2);
  font: inherit;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
}
.step-btn:hover:not(:has(.diff-stat-btn:hover)) {
  background: var(--hover-bg);
  color: var(--fg);
}
.step-label {
  white-space: nowrap;
  flex-shrink: 0;
}
.step-summary {
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  color: var(--fg-3);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 1 auto;
}
.step-dur {
  font-size: 11.5px;
  font-variant-numeric: tabular-nums;
  color: var(--fg-3);
  white-space: nowrap;
  flex-shrink: 0;
}

.nested-list {
  display: flex;
  flex-direction: column;
  gap: 3px;
  padding-left: 20px;
}
.nested-btn {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  background: none;
  border: none;
  padding: 2px 5px;
  margin: 0 -5px;
  border-radius: 6px;
  color: var(--fg-2);
  font-size: var(--notice-size);
  line-height: 1.45;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
}
.nested-btn:hover:not(:has(.diff-stat-btn:hover)) {
  background: var(--hover-bg);
  color: var(--fg);
}
.nested-omitted {
  font-size: 11.5px;
  color: var(--fg-3);
  padding: 2px 0 0 2px;
}

.thinking-body {
  padding-left: 22px;
  color: var(--fg-2);
  font-size: var(--notice-size);
  line-height: 1.58;
  user-select: text;
  -webkit-user-select: text;
}

/* File extension micro-badge */
.ext-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-width: 15px;
  height: 14px;
  padding: 0 2.5px;
  border-radius: 3px;
  font-family: var(--code-font);
  font-size: 8.5px;
  font-weight: 700;
  letter-spacing: -0.3px;
  text-transform: uppercase;
  flex-shrink: 0;
  color: #fff;
  background: #6b7280;
}
.ext-ts, .ext-tsx { background: #3178c6; }
.ext-js, .ext-jsx, .ext-mjs { background: #c59b1d; }
.ext-swift { background: #f05138; }
.ext-rs { background: #b7562c; }
.ext-css, .ext-scss { background: #663399; }
.ext-html { background: #e34c26; }
.ext-json { background: #5a6270; }
.ext-md { background: #3b82f6; }
.ext-py { background: #3776ab; }
.ext-go { background: #00add8; }
.ext-sh, .ext-zsh { background: #3f8f4b; }
.ext-yaml, .ext-yml, .ext-toml { background: #7c5cbf; }

/* Assistant Prose / Markdown */
.assistant-prose {
  user-select: text;
  -webkit-user-select: text;
  word-break: break-word;
}
\#(markdownCSS)

/* Notices */
.notice-card {
  display: flex;
  flex-direction: column;
  gap: 6px;
  padding: 10px 12px;
  border-radius: 10px;
  border: 1px solid var(--border);
  background: var(--surface);
  font-size: var(--notice-size);
  user-select: text;
  -webkit-user-select: text;
}
.notice-card.error {
  border-color: color-mix(in srgb, var(--error-fg) 32%, transparent);
  background: var(--error-bg);
}
.notice-head {
  display: flex;
  align-items: center;
  gap: 7px;
  font-weight: 600;
}
.notice-head.error { color: var(--error-fg); }
.notice-meta {
  font-family: var(--code-font);
  font-size: 12px;
  color: var(--fg-2);
}
.retry-row {
  display: flex;
  align-items: center;
  gap: 8px;
  color: var(--fg-2);
}
.turn-divider {
  display: flex;
  align-items: center;
  gap: 10px;
  color: var(--fg-3);
  font-size: 12px;
}
.turn-divider::before, .turn-divider::after {
  content: "";
  flex: 1;
  height: 1px;
  background: var(--border);
}

/* Turn File Changes Strip */
.files-card {
  border: 1px solid var(--border);
  border-radius: 11px;
  background: var(--bg);
  overflow: hidden;
  user-select: none;
  -webkit-user-select: none;
}
.files-head {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 8px 10px 8px 12px;
}
.files-toggle {
  display: flex;
  align-items: center;
  gap: 7px;
  background: none;
  border: none;
  padding: 0;
  color: var(--fg);
  font: inherit;
  font-size: var(--notice-size);
  font-weight: 500;
  cursor: pointer;
}
.files-review-btn {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  border: 1px solid var(--border);
  background: var(--elevated);
  color: var(--fg);
  border-radius: 8px;
  padding: 4px 10px;
  font-size: 12.5px;
  font-weight: 500;
  cursor: pointer;
}
.files-review-btn:hover { background: var(--hover-bg); }
.files-list {
  border-top: 1px solid var(--border-subtle);
  padding: 4px 6px;
  display: flex;
  flex-direction: column;
  gap: 1px;
}
.file-row-btn {
  display: flex;
  align-items: center;
  gap: 7px;
  width: 100%;
  background: none;
  border: none;
  border-radius: 6px;
  padding: 5px 8px;
  color: var(--fg);
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  text-align: left;
  cursor: pointer;
}
.file-row-btn:hover { background: var(--hover-bg); }
.file-path {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  flex: 1 1 auto;
}

/* Turn Footer */
.turn-footer-cluster {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.response-footer {
  display: flex;
  align-items: center;
  gap: 10px;
  padding-top: 6px;
  min-height: 24px;
  user-select: none;
  -webkit-user-select: none;
}
.footer-actions {
  display: flex;
  align-items: center;
  gap: 3px;
}
.footer-time {
  font-size: 12px;
  color: var(--fg-2);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
.footer-dot { color: var(--fg-3); font-size: 12px; }
.footer-whisper {
  font-size: 12px;
  color: var(--fg-3);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

/* Thinking indicator & Status footer */
.thinking-indicator {
  display: flex;
  align-items: center;
  gap: 7px;
  user-select: none;
  -webkit-user-select: none;
}
.status-footer {
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.status-line {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: var(--notice-size);
  color: var(--fg-2);
}

/* Floating Text Selection Annotation Bar */
#selection-bar {
  position: fixed;
  display: none;
  align-items: center;
  gap: 2px;
  padding: 4px;
  border-radius: 10px;
  background: var(--tooltip-bg);
  border: 1px solid var(--tooltip-border);
  box-shadow: var(--tooltip-shadow);
  z-index: 90;
  user-select: none;
  -webkit-user-select: none;
}
#selection-bar.visible { display: inline-flex; }
.sel-btn {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  border: none;
  background: transparent;
  color: var(--fg);
  font-size: 12px;
  font-weight: 500;
  padding: 4px 8px;
  border-radius: 7px;
  cursor: pointer;
  white-space: nowrap;
}
.sel-btn:hover { background: var(--hover-bg); }
.sel-sep { width: 1px; height: 14px; background: var(--border); margin: 0 2px; }

/* Image lightbox */
#lightbox {
  position: fixed;
  inset: 0;
  display: none;
  align-items: center;
  justify-content: center;
  background: rgba(0, 0, 0, 0.72);
  z-index: 120;
  cursor: zoom-out;
  padding: 28px;
}
#lightbox.visible { display: flex; }
#lightbox img {
  max-width: 92vw;
  max-height: 90vh;
  border-radius: 10px;
  box-shadow: 0 18px 50px rgba(0, 0, 0, 0.45);
}
</style>
</head>
<body>
<div id="column">
  <div id="rows"></div>
  <div id="bottom-spacer"></div>
</div>
<div id="selection-bar"></div>
<div id="lightbox"><img alt=""></div>

<script>
(() => {
  'use strict';

  const docEl = document.documentElement;
  const rowsHost = document.getElementById('rows');
  const selBar = document.getElementById('selection-bar');
  const lightbox = document.getElementById('lightbox');
  const lightboxImg = lightbox.querySelector('img');

  const state = {
    theme: {
      isDark: false,
      baseFontSize: 14,
      codeFontFamily: null,
      rowSpacing: 20,
      horizontalPadding: 22,
      bottomInset: 96,
      maxContentWidth: 736,
      thinkingDisplayMode: 'summary',
      showTurnMetadata: true,
      isSidecar: false,
      isReadOnly: false,
      reduceMotion: false,
      strings: {}
    },
    rows: [],
    rowEls: [],
    expandedGroups: new Map(),      // groupId -> boolean
    expandedSteps: new Map(),       // stepId -> boolean
    expandedFiles: new Set(),       // turnId
    expandedUsers: new Set(),       // itemId
    expandedNotices: new Set(),     // itemId
    editingUser: null,              // { itemId, entryId, text, sending, error }
    isPinned: true,
    lastReportedPinned: true,
    scrollRaf: 0,
    followRaf: 0,
    timerInterval: 0,
    activeSelection: null,
    editRequestSeq: 0,
    pendingEditCallbacks: new Map()
  };

  function post(type, payload) {
    try {
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pieBridge;
      if (handler) handler.postMessage(Object.assign({ type }, payload || {}));
    } catch (_) {}
  }

  function str(key, fallback) {
    return (state.theme.strings && state.theme.strings[key]) || fallback;
  }

  // MARK: - Inline SVG Icons

  const ICONS = {
    'terminal': '<polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/>',
    'edit-02': '<path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 1 1 3 3L7 19l-4 1 1-4Z"/>',
    'note-01': '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/><line x1="8" y1="13" x2="16" y2="13"/><line x1="8" y1="17" x2="13" y2="17"/>',
    'file-01': '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/>',
    'search-01': '<circle cx="11" cy="11" r="7"/><line x1="20" y1="20" x2="16.2" y2="16.2"/>',
    'code': '<polyline points="16 18 22 12 16 6"/><polyline points="8 6 2 12 8 18"/>',
    'globe': '<circle cx="12" cy="12" r="9"/><line x1="3" y1="12" x2="21" y2="12"/><path d="M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
    'list-checks': '<polyline points="3 7 5 9 9 5"/><line x1="13" y1="7" x2="21" y2="7"/><polyline points="3 15 5 17 9 13"/><line x1="13" y1="15" x2="21" y2="15"/>',
    'puzzle': '<path d="M14 3a2 2 0 0 1 2 2v2h3a2 2 0 0 1 2 2v3h-2a2 2 0 0 0 0 4h2v3a2 2 0 0 1-2 2h-3v-2a2 2 0 0 0-4 0v2H9a2 2 0 0 1-2-2v-3H5a2 2 0 0 1 0-4h2V9a2 2 0 0 1 2-2h3V5a2 2 0 0 1 2-2Z"/>',
    'user-multiple': '<circle cx="9" cy="8" r="3.5"/><path d="M3 19a6 6 0 0 1 12 0"/><circle cx="17" cy="9" r="2.5"/><path d="M16 14.5a4.5 4.5 0 0 1 5 4.5"/>',
    'bulb': '<path d="M9 18h6"/><path d="M10 21h4"/><path d="M12 3a6 6 0 0 0-4 10.5c.7.6 1 1.4 1 2.2V16h6v-.3c0-.8.3-1.6 1-2.2A6 6 0 0 0 12 3Z"/>',
    'wrench-01': '<path d="M14.7 6.3a4.5 4.5 0 0 0-5.9 5.9l-5.3 5.3a1.8 1.8 0 0 0 2.5 2.5l5.3-5.3a4.5 4.5 0 0 0 5.9-5.9l-2.3 2.3-2.5-2.5 2.3-2.3Z"/>',
    'folder-open': '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"/>',
    'copy-01': '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
    'checkmark-circle-01': '<circle cx="12" cy="12" r="9"/><polyline points="8.5 12.5 11 15 15.8 9.5"/>',
    'message-multiple-01': '<path d="M21 11.5a7.5 7.5 0 0 1-7.5 7.5H7l-4 3v-5.5A7.5 7.5 0 1 1 21 11.5Z"/><line x1="9" y1="10" x2="15" y2="10"/><line x1="9" y1="13.5" x2="13" y2="13.5"/>',
    'git-branch': '<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="8" r="2.5"/><circle cx="6" cy="18" r="2.5"/><line x1="6" y1="8.5" x2="6" y2="15.5"/><path d="M18 10.5c0 4-3 5.5-12 5.5"/>',
    'chevron-right': '<polyline points="9 6 15 12 9 18"/>',
    'cancel-circle': '<circle cx="12" cy="12" r="9"/><line x1="9" y1="9" x2="15" y2="15"/><line x1="15" y1="9" x2="9" y2="15"/>',
    'slash': '<circle cx="12" cy="12" r="9"/><line x1="6.5" y1="6.5" x2="17.5" y2="17.5"/>',
    'alert-01': '<path d="M10.3 3.9 2.3 18a2 2 0 0 0 1.7 3h16a2 2 0 0 0 1.7-3l-8-14.1a2 2 0 0 0-3.4 0Z"/><line x1="12" y1="9.5" x2="12" y2="13.5"/><circle cx="12" cy="17" r="0.8" fill="currentColor"/>',
    'refresh': '<polyline points="20 4 20 10 14 10"/><path d="M19.5 14.5A8 8 0 1 1 18 6.5L20 10"/>',
    'message-01': '<path d="M20 12a8 8 0 0 1-8 8H5l-2 2v-5a8 8 0 1 1 17-5Z"/>',
    'pencil': '<path d="M16.5 3.5a2.1 2.1 0 1 1 3 3L7 19l-4 1 1-4Z"/>',
    'review': '<rect x="4" y="3" width="16" height="18" rx="2"/><line x1="8" y1="8" x2="16" y2="8"/><line x1="8" y1="12" x2="16" y2="12"/><line x1="8" y1="16" x2="12" y2="16"/>',
    'sparkles': '<path d="M12 3l1.7 5.3L19 10l-5.3 1.7L12 17l-1.7-5.3L5 10l5.3-1.7Z"/>',
    'shrink': '<polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/>'
  };

  function iconHtml(name, cls) {
    const body = ICONS[name] || ICONS['wrench-01'];
    return '<span class="ico ' + (cls || '') + '"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">' + body + '</svg></span>';
  }

  function fileBadgeHtml(ext) {
    if (!ext) return '';
    const safe = escapeHtml(ext.slice(0, 4));
    const cls = 'ext-' + safe.toLowerCase().replace(/[^a-z0-9]/g, '');
    return '<span class="ext-badge ' + cls + '">' + safe + '</span>';
  }

  // MARK: - Escaping, Syntax Highlighting & Markdown

\#(markdownRendererJS)

  function formatCompactDuration(sec) {
    if (!isFinite(sec) || sec < 1) return '';
    const total = Math.max(1, Math.floor(sec));
    if (total < 60) return total + 's';
    const m = Math.floor(total / 60);
    const r = total % 60;
    return r === 0 ? (m + 'm') : (m + 'm ' + r + 's');
  }

  // MARK: - Block-Frozen Markdown DOM Updater

  function syncMarkdownBlocks(container, blocks) {
    const existing = Array.from(container.children);
    const needed = blocks ? blocks.length : 0;

    // Trim excess trailing blocks if count shrank
    while (container.children.length > needed) {
      container.removeChild(container.lastElementChild);
    }

    for (let i = 0; i < needed; i++) {
      const b = blocks[i];
      const key = b.id + ':' + (b.isStreaming ? 'live' : 's');
      let el = container.children[i];
      if (!el) {
        el = document.createElement('div');
        el.className = 'md-block' + (b.isStreaming ? ' is-streaming' : '');
        el.dataset.blockKey = key;
        el.dataset.rawMd = b.markdown;
        el.innerHTML = renderMarkdown(b.markdown);
        container.appendChild(el);
        continue;
      }
      // Settled block with identical key & markdown: ZERO DOM mutation!
      if (el.dataset.blockKey === key && el.dataset.rawMd === b.markdown) {
        continue;
      }
      el.className = 'md-block' + (b.isStreaming ? ' is-streaming' : '');
      el.dataset.blockKey = key;
      el.dataset.rawMd = b.markdown;
      el.innerHTML = renderMarkdown(b.markdown);
    }
  }

  function renderImagesHtml(images) {
    if (!images || !images.length) return '';
    let out = '<div class="img-strip">';
    for (const img of images) {
      if (!img || !img.url) continue;
      out += '<img class="img-thumb" src="' + escapeAttr(img.url) + '" loading="lazy" decoding="async" alt="">';
    }
    out += '</div>';
    return out;
  }

  function renderDiffStatHtml(add, del, diffAction) {
    const a = add || 0;
    const d = del || 0;
    if (a <= 0 && d <= 0) return '';
    const inner =
      (a > 0 ? '<span class="diff-add">+' + a + '</span>' : '') +
      (d > 0 ? '<span class="diff-del">-' + d + '</span>' : '');
    if (diffAction && diffAction.itemId) {
      const tip = escapeAttr(str('reviewToolDiffHelp', "Review this tool's diff"));
      return '<span class="diff-stat diff-stat-btn has-tip has-tip-end" role="button" tabindex="0" data-action="open-tool-diff" data-item-id="' +
        escapeAttr(diffAction.itemId) + '"' +
        (diffAction.nestedId ? ' data-nested-id="' + escapeAttr(diffAction.nestedId) + '"' : '') +
        ' data-tip="' + tip + '" aria-label="' + tip + '">' + inner + '</span>';
    }
    return '<span class="diff-stat">' + inner + '</span>';
  }

  // MARK: - Row Renderers

  function renderRowInto(wrapper, row) {
    wrapper.dataset.rowId = row.id;
    wrapper.dataset.rowKind = row.kind;
    wrapper.dataset.scrollTargets = (row.scrollTargets || []).join(' ');
    wrapper.style.marginBottom = (row.bottomGap != null ? row.bottomGap : state.theme.rowSpacing) + 'px';

    // Fast path for streaming assistant prose: update ONLY changed blocks in-place!
    if (row.kind === 'assistantProse' && wrapper._proseContainer && row.assistantProse) {
      const p = row.assistantProse;
      wrapper.dataset.messageId = p.itemId;
      wrapper.dataset.role = 'assistant';
      syncMarkdownBlocks(wrapper._proseContainer, p.blocks);
      const imgKey = p.images ? p.images.length : 0;
      if (wrapper._imgCount !== imgKey) {
        wrapper._imgCount = imgKey;
        if (wrapper._imgWrap) wrapper._imgWrap.remove();
        if (imgKey > 0) {
          const div = document.createElement('div');
          div.innerHTML = renderImagesHtml(p.images);
          wrapper._imgWrap = div.firstElementChild;
          wrapper.appendChild(wrapper._imgWrap);
        }
      }
      return;
    }

    wrapper._proseContainer = null;
    wrapper._imgWrap = null;
    wrapper._imgCount = 0;

    switch (row.kind) {
      case 'loadingHeader':
        wrapper.innerHTML = '<div class="loading-header"><span class="spinner"></span><span>' + escapeHtml(row.loadingLabel || str('loadingEarlier', 'Loading earlier messages…')) + '</span></div>';
        return;

      case 'userPrompt':
        renderUserPrompt(wrapper, row.userPrompt);
        return;

      case 'activityGroup':
        renderActivityGroup(wrapper, row.activityGroup);
        return;

      case 'assistantProse': {
        const p = row.assistantProse;
        wrapper.dataset.messageId = p.itemId;
        wrapper.dataset.role = 'assistant';
        wrapper.innerHTML = '';
        const prose = document.createElement('div');
        prose.className = 'assistant-prose';
        syncMarkdownBlocks(prose, p.blocks);
        wrapper.appendChild(prose);
        wrapper._proseContainer = prose;
        wrapper._imgCount = p.images ? p.images.length : 0;
        if (p.images && p.images.length) {
          const tmp = document.createElement('div');
          tmp.innerHTML = renderImagesHtml(p.images);
          wrapper._imgWrap = tmp.firstElementChild;
          wrapper.appendChild(wrapper._imgWrap);
        }
        return;
      }

      case 'notice':
        renderNotice(wrapper, row.notice);
        return;

      case 'turnFooter':
        renderTurnFooter(wrapper, row.turnFooter);
        return;

      case 'thinkingIndicator': {
        const startMs = row.thinkingStartedMs || Date.now();
        const elapsed = formatCompactDuration((Date.now() - startMs) / 1000);
        wrapper.innerHTML =
          '<div class="thinking-indicator">' +
            '<span class="group-icon active">' + iconHtml('bulb') + '</span>' +
            '<span class="group-title shimmer-text">' + escapeHtml(str('thinking', 'Thinking…')) + '</span>' +
            '<span class="group-dur live-timer" data-start-ms="' + startMs + '">' + escapeHtml(elapsed) + '</span>' +
          '</div>';
        return;
      }

      case 'statusFooter': {
        const s = row.statusFooter;
        let out = '<div class="status-footer">';
        if (s.isCompacting) out += '<div class="status-line"><span class="spinner"></span><span>' + escapeHtml(s.compactingLabel || '') + '</span></div>';
        if (s.retryText) out += '<div class="status-line"><span class="spinner"></span><span>' + escapeHtml(s.retryText) + '</span></div>';
        if (s.summarizationNote) out += '<div class="status-line"><span class="spinner"></span><span>' + escapeHtml(s.summarizationNote) + '</span></div>';
        out += '</div>';
        wrapper.innerHTML = out;
        return;
      }
    }
  }

  function renderUserPrompt(wrapper, p) {
    wrapper.dataset.messageId = p.itemId;
    wrapper.dataset.role = 'user';

    if (state.editingUser && state.editingUser.itemId === p.itemId) {
      const ed = state.editingUser;
      wrapper.innerHTML =
        '<div class="user-edit-box">' +
          '<textarea class="user-edit-ta" data-edit-ta="1">' + escapeHtml(ed.text) + '</textarea>' +
          (ed.error ? '<div class="user-edit-err">' + escapeHtml(ed.error) + '</div>' : '') +
          '<div class="user-edit-bar">' +
            '<button class="btn-pill" data-action="edit-cancel"' + (ed.sending ? ' disabled' : '') + '>' + escapeHtml(str('cancel', 'Cancel')) + '</button>' +
            '<button class="btn-pill primary" data-action="edit-submit"' + (ed.sending ? ' disabled' : '') + '>' + escapeHtml(ed.sending ? str('sending', 'Sending…') : str('send', 'Send')) + '</button>' +
          '</div>' +
        '</div>';
      const ta = wrapper.querySelector('[data-edit-ta]');
      if (ta) {
        ta.focus();
        ta.selectionStart = ta.selectionEnd = ta.value.length;
      }
      return;
    }

    const isExpanded = state.expandedUsers.has(p.itemId);
    const showingPreview = !isExpanded && !!p.previewText;
    const bodyText = showingPreview ? (p.previewText + '…') : p.text;

    let html = '<div class="user-row"><div class="user-bubble">';
    if (p.skillName) {
      html += '<div class="skill-chip">' + iconHtml('sparkles', 'ico-xs') + '<span>/' + escapeHtml(p.skillName) + '</span></div>';
    }
    html += '<div>' + escapeHtml(bodyText) + '</div>';
    if (p.previewText) {
      html += '<button class="user-toggle-btn" data-action="toggle-user-full" data-item-id="' + escapeAttr(p.itemId) + '">' +
        escapeHtml(isExpanded ? str('showLess', 'Show less') : str('showMore', 'Show full message')) + '</button>';
    }
    html += renderImagesHtml(p.images);
    html += '</div>';

    html += '<div class="user-actions">';
    if (p.timestampText) html += '<span>' + escapeHtml(p.timestampText) + '</span>';
    html += '<button class="icon-btn has-tip" data-action="copy-user" data-item-id="' + escapeAttr(p.itemId) + '" data-tip="' + escapeAttr(str('copyMessage', 'Copy this message')) + '">' + iconHtml('copy-01', 'ico-sm') + '</button>';
    if (p.forkEntryId && !state.theme.isReadOnly) {
      html += '<button class="icon-btn has-tip" data-action="edit-user" data-item-id="' + escapeAttr(p.itemId) + '" data-entry-id="' + escapeAttr(p.forkEntryId) + '" data-tip="' + escapeAttr(str('editMessage', 'Edit and branch')) + '">' + iconHtml('pencil', 'ico-sm') + '</button>';
    }
    html += '</div></div>';
    wrapper.innerHTML = html;
  }

  function renderActivityGroup(wrapper, g) {
    wrapper.dataset.messageId = g.groupId;
    wrapper.dataset.role = 'tool';

    const expanded = state.expandedGroups.has(g.groupId) ? state.expandedGroups.get(g.groupId) : g.defaultExpanded;
    const isSingleDirect = !!g.singleAction;

    let html = '<div class="group-wrap">';
    html += '<button class="group-header" data-action="' + (isSingleDirect ? 'open-single-step' : 'toggle-group') + '" data-group-id="' + escapeAttr(g.groupId) + '">';
    html += '<span class="group-icon' + (g.isActive ? ' active' : (g.failedCount > 0 ? ' error' : '')) + '">' + iconHtml(g.icon) + '</span>';
    html += '<span class="group-title' + (g.isActive ? ' shimmer-text' : '') + '">' + escapeHtml(g.title) + '</span>';
    if (g.subtitle) {
      html += '<span class="group-subtitle' + (isSingleDirect ? ' code' : '') + '">' + (isSingleDirect ? '' : '· ') + escapeHtml(g.subtitle) + '</span>';
    }
    if (g.isActive && g.liveStartMs) {
      const elapsed = formatCompactDuration((Date.now() - g.liveStartMs) / 1000);
      html += '<span class="group-dur live-timer" data-start-ms="' + g.liveStartMs + '">' + escapeHtml(elapsed) + '</span>';
    } else if (g.settledDurationText) {
      html += '<span class="group-dur">' + escapeHtml(g.settledDurationText) + '</span>';
    }
    if (!isSingleDirect) {
      html += '<span class="group-chevron' + (expanded ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
    }
    if (g.failedCount > 0) {
      const failText = str('failedCountFormat', '%d failed').replace('%d', String(g.failedCount));
      html += '<span class="fail-pill">' + iconHtml('cancel-circle', 'ico-xs') + '<span>' + escapeHtml(failText) + '</span></span>';
    }
    html += '<span class="group-spacer"></span>';
    const singleDiffAction = (isSingleDirect && g.singleAction.opensToolDiff)
      ? { itemId: g.singleAction.itemId, nestedId: null }
      : null;
    html += renderDiffStatHtml(g.additions, g.deletions, singleDiffAction);
    html += '</button>';

    if (!expanded && g.liveThinkingPreviewBlocks && g.liveThinkingPreviewBlocks.length) {
      html += '<div class="live-thought-preview">';
      for (const b of g.liveThinkingPreviewBlocks) {
        html += '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>';
      }
      html += '</div>';
    }

    if (expanded && !isSingleDirect) {
      html += '<div class="group-steps">';
      for (const step of g.steps) {
        html += renderActivityStepHtml(step);
      }
      html += '</div>';
    }

    html += '</div>';
    wrapper.innerHTML = html;
  }

  function renderActivityStepHtml(step) {
    if (step.kind === 'thinking') {
      const open = state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : (state.theme.thinkingDisplayMode === 'expanded' || step.isStreaming);
      let h = '<div class="step-row">';
      h += '<button class="step-btn" data-action="toggle-step" data-step-id="' + escapeAttr(step.id) + '">';
      h += '<span class="group-icon' + (step.isStreaming ? ' active' : '') + '">' + iconHtml('bulb', 'ico-sm') + '</span>';
      h += '<span class="step-label">' + escapeHtml(step.label) + '</span>';
      if (!open && step.summary) h += '<span class="step-summary">' + escapeHtml(step.summary) + '</span>';
      h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      h += '</button>';
      if (open && step.thinkingBlocks && step.thinkingBlocks.length) {
        h += '<div class="thinking-body">';
        for (const b of step.thinkingBlocks) {
          h += '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>';
        }
        h += '</div>';
      }
      h += '</div>';
      return h;
    }

    if (step.kind === 'codemode') {
      const open = state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : true;
      let h = '<div class="step-row">';
      h += '<button class="step-btn" data-action="open-tool" data-item-id="' + escapeAttr(step.id) + '" title="' + escapeAttr(str('openInspectorHelp', 'Show in inspector')) + '">';
      h += '<span class="group-chevron' + (open ? ' open' : '') + '" data-action="toggle-step" data-step-id="' + escapeAttr(step.id) + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      h += '<span class="step-label">' + escapeHtml(step.label) + '</span>';
      if (step.summary) h += '<span class="step-summary">' + escapeHtml(step.summary) + '</span>';
      h += '<span class="group-spacer"></span>';
      h += renderDiffStatHtml(step.additions, step.deletions);
      if (step.durationText) h += '<span class="step-dur">' + escapeHtml(step.durationText) + '</span>';
      h += renderStepStatusIcon(step.status);
      h += '</button>';

      if (open && step.nestedCalls && step.nestedCalls.length) {
        h += '<div class="nested-list">';
        for (const call of step.nestedCalls) {
          const openFilePath = call.opensToolDiff && call.filePath ? call.filePath : null;
          const action = openFilePath ? 'open-file' : (call.opensToolDiff ? 'open-tool-diff' : 'open-tool');
          h += '<button class="nested-btn" data-action="' + action + '" data-item-id="' + escapeAttr(call.parentItemId) + '" data-nested-id="' + escapeAttr(call.id) + '"' +
            (openFilePath ? ' data-path="' + escapeAttr(openFilePath) + '"' : '') + '>';
          h += call.fileExt ? fileBadgeHtml(call.fileExt) : '<span class="group-icon' + (call.status === 'error' ? ' error' : (call.status === 'running' ? ' active' : '')) + '">' + iconHtml(call.icon, 'ico-sm') + '</span>';
          h += '<span class="step-label">' + escapeHtml(call.label) + '</span>';
          if (call.target) h += '<span class="step-summary">' + escapeHtml(call.target) + '</span>';
          h += '<span class="group-spacer"></span>';
          h += renderDiffStatHtml(call.additions, call.deletions, call.opensToolDiff ? { itemId: call.parentItemId, nestedId: call.id } : null);
          if (call.durationText) h += '<span class="step-dur">' + escapeHtml(call.durationText) + '</span>';
          h += renderStepStatusIcon(call.status === 'error' ? 'failure' : call.status);
          h += '</button>';
        }
        if (step.nestedOmitted > 0) {
          h += '<div class="nested-omitted">' + escapeHtml(str('moreCallsFormat', '… %d more calls').replace('%d', String(step.nestedOmitted))) + '</div>';
        }
        h += '</div>';
      }
      h += '</div>';
      return h;
    }

    // Standalone tool step
    const openFilePath = step.opensToolDiff && step.filePath ? step.filePath : null;
    const action = step.subagentId
      ? 'open-subagent'
      : (openFilePath ? 'open-file' : (step.opensToolDiff ? 'open-tool-diff' : 'open-tool'));
    let h = '<div class="step-row">';
    h += '<button class="step-btn" data-action="' + action + '" data-item-id="' + escapeAttr(step.id) + '"' +
      (openFilePath ? ' data-path="' + escapeAttr(openFilePath) + '"' : '') +
      (step.subagentId ? ' data-subagent-id="' + escapeAttr(step.subagentId) + '"' : '') + '>';
    h += step.fileExt ? fileBadgeHtml(step.fileExt) : '<span class="group-icon' + (step.status === 'failure' ? ' error' : (step.status === 'running' ? ' active' : '')) + '">' + iconHtml(step.icon, 'ico-sm') + '</span>';
    h += '<span class="step-label">' + escapeHtml(step.label) + '</span>';
    if (step.summary) h += '<span class="step-summary">' + escapeHtml(step.summary) + '</span>';
    h += '<span class="group-spacer"></span>';
    h += renderDiffStatHtml(step.additions, step.deletions, step.opensToolDiff ? { itemId: step.id, nestedId: null } : null);
    if (step.durationText) h += '<span class="step-dur">' + escapeHtml(step.durationText) + '</span>';
    h += renderStepStatusIcon(step.status);
    h += '</button>';
    if (step.images && step.images.length) {
      h += '<div style="padding-left:22px">' + renderImagesHtml(step.images) + '</div>';
    }
    h += '</div>';
    return h;
  }

  function renderStepStatusIcon(status) {
    if (status === 'failure') return '<span style="color:var(--error-fg)">' + iconHtml('cancel-circle', 'ico-sm') + '</span>';
    if (status === 'cancelled') return '<span style="color:var(--warn-fg)">' + iconHtml('slash', 'ico-sm') + '</span>';
    if (status === 'running') return '<span class="spinner"></span>';
    return '';
  }

  function renderNotice(wrapper, n) {
    wrapper.dataset.messageId = n.itemId;
    wrapper.dataset.role = 'system';

    if (n.noticeKind === 'retry') {
      wrapper.innerHTML = '<div class="retry-row"><span style="color:var(--warn-fg)">' + iconHtml('refresh') + '</span><span>' + escapeHtml(n.text) + '</span></div>';
      return;
    }
    if (n.noticeKind === 'turnDuration') {
      wrapper.innerHTML = '<div class="turn-divider">' + escapeHtml(n.text) + '</div>';
      return;
    }
    if (n.noticeKind === 'error') {
      wrapper.innerHTML =
        '<div class="notice-card error">' +
          '<div class="notice-head error">' + iconHtml('alert-01') + '<span>' + escapeHtml(n.title || str('piReportedError', 'Pi reported an error')) + '</span></div>' +
          '<div style="white-space:pre-wrap">' + escapeHtml(n.text) + '</div>' +
          (n.stopReason ? '<div class="notice-meta">stop reason: ' + escapeHtml(n.stopReason) + '</div>' : '') +
        '</div>';
      return;
    }
    if (n.noticeKind === 'compaction') {
      const open = state.expandedNotices.has(n.itemId);
      let h = '<div class="notice-card"><button class="group-header" data-action="toggle-notice" data-item-id="' + escapeAttr(n.itemId) + '">' +
        iconHtml('shrink', 'ico-sm') +
        '<span class="group-title">' + escapeHtml(n.title || str('contextCompacted', 'Context compacted')) + '</span>' +
        '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span></button>';
      if (open && n.blocks && n.blocks.length) {
        h += '<div class="assistant-prose">' + n.blocks.map(b => '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>').join('') + '</div>';
      }
      h += '</div>';
      wrapper.innerHTML = h;
      return;
    }
    if (n.noticeKind === 'subagentParent') {
      wrapper.innerHTML =
        '<div class="notice-card">' +
          '<div class="notice-head" style="color:var(--fg-2)">' + iconHtml('message-01', 'ico-sm') + '<span>' + escapeHtml(n.title || str('mainSession', 'Main session')) + '</span></div>' +
          '<div class="assistant-prose">' + (n.blocks || []).map(b => '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>').join('') + '</div>' +
        '</div>';
      return;
    }
    wrapper.innerHTML = '<div class="notice-card"><div class="assistant-prose">' +
      (n.blocks && n.blocks.length ? n.blocks.map(b => '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>').join('') : escapeHtml(n.text)) +
      '</div></div>';
  }

  function renderTurnFooter(wrapper, f) {
    wrapper.dataset.messageId = f.hoverId;
    wrapper.dataset.role = 'assistant';

    let html = '<div class="turn-footer-cluster">';

    if (f.modifiedFiles && f.modifiedFiles.length) {
      const open = state.expandedFiles.has(f.turnId);
      html += '<div class="files-card"><div class="files-head">';
      html += '<button class="files-toggle" data-action="toggle-files" data-turn-id="' + escapeAttr(f.turnId) + '">';
      html += '<span>' + escapeHtml(f.modifiedFilesLabel || '') + '</span>';
      html += renderDiffStatHtml(f.totalAdditions, f.totalDeletions);
      html += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      html += '</button><span class="group-spacer"></span>';
      html += '<button class="files-review-btn" data-action="open-turn-review" data-turn-id="' + escapeAttr(f.turnId) + '">' +
        iconHtml('review', 'ico-sm') + '<span>' + escapeHtml(str('review', 'Review')) + '</span></button>';
      html += '</div>';
      if (open) {
        html += '<div class="files-list">';
        for (const file of f.modifiedFiles) {
          const ext = file.displayName.includes('.') ? file.displayName.split('.').pop() : '';
          html += '<button class="file-row-btn" data-action="open-change" data-path="' + escapeAttr(file.path) + '">';
          html += ext ? fileBadgeHtml(ext) : iconHtml('file-01', 'ico-sm');
          html += '<span class="file-path">' + escapeHtml(file.path) + '</span>';
          html += renderDiffStatHtml(file.additions, file.deletions);
          html += '</button>';
        }
        html += '</div>';
      }
      html += '</div>';
    }

    if (f.responseText) {
      html += '<div class="response-footer"><div class="footer-actions">';
      html += '<button class="icon-btn has-tip" data-action="copy-response" data-turn-id="' + escapeAttr(f.turnId) + '" data-tip="' + escapeAttr(str('copyResponse', 'Copy Response')) + '">' + iconHtml('copy-01', 'ico-sm') + '</button>';
      if (!state.theme.isSidecar) {
        html += '<button class="icon-btn has-tip" data-action="ask-sidecar-response" data-turn-id="' + escapeAttr(f.turnId) + '" data-tip="' + escapeAttr(str('askSidecar', 'Ask Sidecar about this response')) + '">' + iconHtml('message-multiple-01', 'ico-sm') + '</button>';
      }
      if (f.entryId && !state.theme.isReadOnly) {
        html += '<button class="icon-btn has-tip" data-action="branch-response" data-entry-id="' + escapeAttr(f.entryId) + '" data-tip="' + escapeAttr(str('branchFromResponse', 'Branch from this response')) + '">' + iconHtml('git-branch', 'ico-sm') + '</button>';
      }
      html += '</div>';
      if (f.timestampText) {
        html += '<span class="footer-time">' + escapeHtml(f.timestampText) + '</span>';
      }
      if (f.metadataWhisper) {
        if (f.timestampText) html += '<span class="footer-dot">·</span>';
        html += '<span class="footer-whisper">' + escapeHtml(f.metadataWhisper) + '</span>';
      }
      html += '</div>';
    }

    html += '</div>';
    wrapper.innerHTML = html;
  }

  function createRowEl(row) {
    const el = document.createElement('div');
    el.className = 'pie-row';
    renderRowInto(el, row);
    return el;
  }

  // MARK: - Live Elapsed Timers (Single Shared 1s Interval, 0% CPU When Idle)

  function syncTimerLoop() {
    const hasTimers = !!rowsHost.querySelector('.live-timer');
    if (hasTimers && !state.timerInterval) {
      state.timerInterval = setInterval(() => {
        const nodes = rowsHost.querySelectorAll('.live-timer');
        if (!nodes.length) {
          clearInterval(state.timerInterval);
          state.timerInterval = 0;
          return;
        }
        const now = Date.now();
        for (const n of nodes) {
          const ms = Number(n.dataset.startMs || 0);
          if (ms > 0) n.textContent = formatCompactDuration((now - ms) / 1000);
        }
      }, 1000);
    } else if (!hasTimers && state.timerInterval) {
      clearInterval(state.timerInterval);
      state.timerInterval = 0;
    }
  }

  // MARK: - Native Root-Document Scroll & Pin-to-Bottom Engine (Tiled CA Layer)

  function maxScrollY() {
    return Math.max(0, docEl.scrollHeight - window.innerHeight);
  }

  function distanceFromBottom() {
    return Math.max(0, docEl.scrollHeight - window.scrollY - window.innerHeight);
  }

  function reportPinnedIfChanged() {
    if (state.isPinned !== state.lastReportedPinned) {
      state.lastReportedPinned = state.isPinned;
      post('pinnedChanged', { isPinned: state.isPinned });
    }
  }

  function scheduleFollowBottom() {
    if (!state.isPinned || state.followRaf) return;
    state.followRaf = requestAnimationFrame(() => {
      state.followRaf = 0;
      if (!state.isPinned) return;
      const target = maxScrollY();
      if (Math.abs(window.scrollY - target) > 0.5) {
        window.scrollTo(0, target);
      }
    });
  }

  // Instant upward-wheel unpinning so auto-scroll NEVER fights user scrolling!
  window.addEventListener('wheel', (e) => {
    if (e.deltaY < -1 && state.isPinned) {
      state.isPinned = false;
      reportPinnedIfChanged();
    }
  }, { passive: true });

  window.addEventListener('scroll', () => {
    if (state.activeSelection) hideSelectionBar();
    if (state.scrollRaf) return;
    state.scrollRaf = requestAnimationFrame(() => {
      state.scrollRaf = 0;
      const dist = distanceFromBottom();
      if (state.isPinned && dist > 28) {
        state.isPinned = false;
        reportPinnedIfChanged();
      } else if (!state.isPinned && dist <= 10) {
        state.isPinned = true;
        reportPinnedIfChanged();
      }
      if (window.scrollY < 320 && docEl.scrollHeight > window.innerHeight + 20) {
        post('requestEarlierHistory');
      }
    });
  }, { passive: true });

  // MARK: - Event Delegation (Single Click Listener for All Rows)

  function findRowBy(predicate) {
    for (let i = 0; i < state.rows.length; i++) {
      if (predicate(state.rows[i])) return { index: i, row: state.rows[i], el: state.rowEls[i] };
    }
    return null;
  }

  function flashCopyButton(btn) {
    btn.classList.add('copied');
    const prevHtml = btn.innerHTML;
    const prevTip = btn.dataset.tip;
    if (btn.classList.contains('code-copy-btn')) {
      btn.innerHTML = iconHtml('checkmark-circle-01', 'ico-sm') + '<span>' + escapeHtml(str('copied', 'Copied')) + '</span>';
    } else {
      btn.innerHTML = iconHtml('checkmark-circle-01', 'ico-sm');
      if (prevTip) btn.dataset.tip = str('copied', 'Copied');
    }
    setTimeout(() => {
      btn.classList.remove('copied');
      btn.innerHTML = prevHtml;
      if (prevTip) btn.dataset.tip = prevTip;
    }, 1500);
  }

  rowsHost.addEventListener('click', (e) => {
    // Image zoom
    const img = e.target.closest('img.img-thumb');
    if (img) {
      lightboxImg.src = img.src;
      lightbox.classList.add('visible');
      return;
    }

    // Links inside Markdown
    const link = e.target.closest('a[href]');
    if (link) {
      e.preventDefault();
      const href = link.getAttribute('href') || '';
      if (href.toLowerCase().startsWith('picode://file')) {
        try {
          const u = new URL(href);
          const path = u.searchParams.get('path');
          const lineStr = u.searchParams.get('line');
          if (path) post('openFile', { path, line: lineStr ? Number(lineStr) : null });
        } catch (_) {}
      } else if (/^https?:/i.test(href)) {
        post('openWebURL', { url: href });
      }
      return;
    }

    const actionEl = e.target.closest('[data-action]');
    if (!actionEl) return;
    const action = actionEl.dataset.action;

    if (action === 'copy-code') {
      const code = actionEl.closest('.code-card')?.querySelector('pre code')?.textContent || '';
      post('copyText', { text: code });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'toggle-group') {
      const gid = actionEl.dataset.groupId;
      const found = findRowBy(r => r.kind === 'activityGroup' && r.activityGroup?.groupId === gid);
      if (!found) return;
      const cur = state.expandedGroups.has(gid) ? state.expandedGroups.get(gid) : found.row.activityGroup.defaultExpanded;
      state.expandedGroups.set(gid, !cur);
      renderActivityGroup(found.el, found.row.activityGroup);
      syncTimerLoop();
      return;
    }

    if (action === 'open-single-step') {
      const gid = actionEl.dataset.groupId;
      const found = findRowBy(r => r.kind === 'activityGroup' && r.activityGroup?.groupId === gid);
      const act = found?.row.activityGroup?.singleAction;
      if (!act) return;
      if (act.subagentId) post('openSubagent', { agentId: act.subagentId });
      else if (act.opensToolDiff && act.filePath) post('openFile', { path: act.filePath, line: null });
      else if (act.opensToolDiff) post('openToolDiff', { itemId: act.itemId, nestedCallId: null });
      else post('openTool', { itemId: act.itemId });
      return;
    }

    if (action === 'toggle-step') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const rid = rowEl?.dataset.rowId;
      const found = findRowBy(r => r.id === rid);
      if (!found || !found.row.activityGroup) return;
      const step = found.row.activityGroup.steps.find(s => s.id === sid);
      const defaultOpen = step?.kind === 'codemode' ? true : (state.theme.thinkingDisplayMode === 'expanded' || step?.isStreaming);
      const cur = state.expandedSteps.has(sid) ? state.expandedSteps.get(sid) : defaultOpen;
      state.expandedSteps.set(sid, !cur);
      renderActivityGroup(found.el, found.row.activityGroup);
      return;
    }

    if (action === 'open-file') {
      const path = actionEl.dataset.path;
      if (path) post('openFile', { path, line: null });
      return;
    }

    if (action === 'open-tool-diff') {
      e.stopPropagation();
      post('openToolDiff', { itemId: actionEl.dataset.itemId, nestedCallId: actionEl.dataset.nestedId || null });
      return;
    }

    if (action === 'open-tool') {
      post('openTool', { itemId: actionEl.dataset.itemId });
      return;
    }

    if (action === 'open-subagent') {
      post('openSubagent', { agentId: actionEl.dataset.subagentId });
      return;
    }

    if (action === 'toggle-files') {
      const tid = actionEl.dataset.turnId;
      const found = findRowBy(r => r.kind === 'turnFooter' && r.turnFooter?.turnId === tid);
      if (!found) return;
      if (state.expandedFiles.has(tid)) state.expandedFiles.delete(tid);
      else state.expandedFiles.add(tid);
      renderTurnFooter(found.el, found.row.turnFooter);
      return;
    }

    if (action === 'open-turn-review') {
      const tid = actionEl.dataset.turnId;
      const found = findRowBy(r => r.kind === 'turnFooter' && r.turnFooter?.turnId === tid);
      if (!found) return;
      const f = found.row.turnFooter;
      post('openTurnReview', { paths: (f.modifiedFiles || []).map(x => x.path), prompt: f.turnPrompt || null });
      return;
    }

    if (action === 'open-change') {
      post('openChange', { path: actionEl.dataset.path });
      return;
    }

    if (action === 'copy-response') {
      const tid = actionEl.dataset.turnId;
      const found = findRowBy(r => r.kind === 'turnFooter' && r.turnFooter?.turnId === tid);
      if (!found) return;
      post('copyText', { text: found.row.turnFooter.responseText || '' });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'ask-sidecar-response') {
      const tid = actionEl.dataset.turnId;
      const found = findRowBy(r => r.kind === 'turnFooter' && r.turnFooter?.turnId === tid);
      if (!found) return;
      const f = found.row.turnFooter;
      post('annotate', { messageId: f.hoverId, role: 'assistant', text: f.responseText, target: 'sidecar', rect: null });
      return;
    }

    if (action === 'branch-response') {
      post('branchFromResponse', { entryId: actionEl.dataset.entryId });
      return;
    }

    if (action === 'toggle-user-full') {
      const id = actionEl.dataset.itemId;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (!found) return;
      if (state.expandedUsers.has(id)) state.expandedUsers.delete(id);
      else state.expandedUsers.add(id);
      renderUserPrompt(found.el, found.row.userPrompt);
      return;
    }

    if (action === 'copy-user') {
      const id = actionEl.dataset.itemId;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (!found) return;
      post('copyText', { text: found.row.userPrompt.text || '' });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'edit-user') {
      const id = actionEl.dataset.itemId;
      const entryId = actionEl.dataset.entryId;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (!found) return;
      state.editingUser = { itemId: id, entryId, text: found.row.userPrompt.text, sending: false, error: null };
      renderUserPrompt(found.el, found.row.userPrompt);
      return;
    }

    if (action === 'edit-cancel') {
      if (!state.editingUser) return;
      const id = state.editingUser.itemId;
      state.editingUser = null;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (found) renderUserPrompt(found.el, found.row.userPrompt);
      return;
    }

    if (action === 'edit-submit') {
      submitInlineUserEdit();
      return;
    }

    if (action === 'toggle-notice') {
      const id = actionEl.dataset.itemId;
      const found = findRowBy(r => r.kind === 'notice' && r.notice?.itemId === id);
      if (!found) return;
      if (state.expandedNotices.has(id)) state.expandedNotices.delete(id);
      else state.expandedNotices.add(id);
      renderNotice(found.el, found.row.notice);
    }
  });

  rowsHost.addEventListener('input', (e) => {
    const ta = e.target.closest('[data-edit-ta]');
    if (ta && state.editingUser) state.editingUser.text = ta.value;
  });

  rowsHost.addEventListener('keydown', (e) => {
    const diffBtn = e.target.closest('.diff-stat-btn[data-action="open-tool-diff"]');
    if (diffBtn && (e.key === 'Enter' || e.key === ' ')) {
      e.preventDefault();
      e.stopPropagation();
      post('openToolDiff', { itemId: diffBtn.dataset.itemId, nestedCallId: diffBtn.dataset.nestedId || null });
      return;
    }
    const ta = e.target.closest('[data-edit-ta]');
    if (!ta) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      const id = state.editingUser?.itemId;
      state.editingUser = null;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (found) renderUserPrompt(found.el, found.row.userPrompt);
    } else if (e.key === 'Enter' && e.metaKey) {
      e.preventDefault();
      submitInlineUserEdit();
    }
  });

  function submitInlineUserEdit() {
    if (!state.editingUser || state.editingUser.sending) return;
    const ed = state.editingUser;
    if (!ed.text.trim()) return;
    ed.sending = true;
    ed.error = null;
    const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === ed.itemId);
    if (found) renderUserPrompt(found.el, found.row.userPrompt);
    const reqId = ++state.editRequestSeq;
    state.pendingEditCallbacks.set(reqId, (ok, errMsg) => {
      if (!state.editingUser || state.editingUser.itemId !== ed.itemId) return;
      if (ok) {
        state.editingUser = null;
      } else {
        state.editingUser.sending = false;
        state.editingUser.error = errMsg || str('editFailedFallback', 'The edit was not sent.');
      }
      const f2 = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === ed.itemId);
      if (f2) renderUserPrompt(f2.el, f2.row.userPrompt);
    });
    post('forkEditMessage', { entryId: ed.entryId, text: ed.text, requestId: reqId });
  }

  lightbox.addEventListener('click', () => lightbox.classList.remove('visible'));

  // MARK: - Floating Selection Annotation Bar

  function hideSelectionBar() {
    selBar.classList.remove('visible');
    state.activeSelection = null;
  }

  document.addEventListener('mouseup', (e) => {
    if (selBar.contains(e.target)) return;
    if (e.target.closest('textarea, input, button')) { hideSelectionBar(); return; }
    setTimeout(() => {
      const sel = window.getSelection();
      const text = sel ? sel.toString().trim() : '';
      if (!text || !sel || sel.rangeCount === 0) {
        hideSelectionBar();
        return;
      }
      const range = sel.getRangeAt(0);
      const rect = range.getBoundingClientRect();
      if (!rect || (rect.width === 0 && rect.height === 0)) {
        hideSelectionBar();
        return;
      }
      const anchorEl = (range.commonAncestorContainer.nodeType === 1
        ? range.commonAncestorContainer
        : range.commonAncestorContainer.parentElement)?.closest('.pie-row');
      const messageId = anchorEl?.dataset.messageId || '';
      const role = anchorEl?.dataset.role || 'assistant';
      state.activeSelection = {
        text,
        messageId,
        role,
        rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
      };
      renderSelectionBar(rect);
    }, 10);
  });

  document.addEventListener('mousedown', (e) => {
    if (!selBar.contains(e.target)) hideSelectionBar();
  });

  function renderSelectionBar(rect) {
    let html = '';
    if (!state.theme.isSidecar) {
      html += '<button class="sel-btn" data-sel-action="annotate">' + iconHtml('pencil', 'ico-sm') + '<span>' + escapeHtml(str('annotate', 'Annotate')) + '</span></button>';
      html += '<button class="sel-btn" data-sel-action="sidecar">' + iconHtml('message-multiple-01', 'ico-sm') + '<span>' + escapeHtml(str('askSidecar', 'Ask Sidecar')) + '</span></button>';
      html += '<button class="sel-btn" data-sel-action="main">' + iconHtml('message-01', 'ico-sm') + '<span>' + escapeHtml(str('quoteInMain', 'Quote')) + '</span></button>';
    } else {
      html += '<button class="sel-btn" data-sel-action="main">' + iconHtml('message-01', 'ico-sm') + '<span>' + escapeHtml(str('sendToMain', 'Send to Main')) + '</span></button>';
    }
    html += '<span class="sel-sep"></span>';
    html += '<button class="sel-btn" data-sel-action="copy">' + iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>';
    selBar.innerHTML = html;
    selBar.classList.add('visible');

    const barRect = selBar.getBoundingClientRect();
    let left = rect.left + rect.width / 2 - barRect.width / 2;
    left = Math.max(10, Math.min(window.innerWidth - barRect.width - 10, left));
    let top = rect.top - barRect.height - 8;
    if (top < 8) top = rect.bottom + 8;
    selBar.style.left = left + 'px';
    selBar.style.top = top + 'px';
  }

  selBar.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-sel-action]');
    if (!btn || !state.activeSelection) return;
    const act = btn.dataset.selAction;
    const s = state.activeSelection;
    if (act === 'copy') {
      post('copyText', { text: s.text });
    } else {
      post('annotate', {
        messageId: s.messageId,
        role: s.role,
        text: s.text,
        target: act === 'annotate' ? null : act,
        rect: s.rect
      });
    }
    hideSelectionBar();
  });

  // MARK: - Swift → Web Public API

  window.__pie = {
    applyTheme(theme) {
      state.theme = theme;
      const root = document.documentElement;
      root.classList.toggle('dark', !!theme.isDark);
      root.classList.toggle('reduce-motion', !!theme.reduceMotion);
      root.style.setProperty('--font-size', theme.baseFontSize + 'px');
      root.style.setProperty('--code-size', Math.max(10, theme.baseFontSize - 1) + 'px');
      root.style.setProperty('--compact-code-size', Math.max(10, theme.baseFontSize - 2) + 'px');
      root.style.setProperty('--notice-size', Math.max(11, theme.baseFontSize - 1) + 'px');
      if (theme.codeFontFamily) {
        root.style.setProperty('--code-font', '"' + theme.codeFontFamily.replace(/"/g, '') + '", "SF Mono", ui-monospace, Menlo, monospace');
      } else {
        root.style.setProperty('--code-font', '"SF Mono", ui-monospace, Menlo, Monaco, Consolas, monospace');
      }
      root.style.setProperty('--col-max', theme.maxContentWidth + 'px');
      root.style.setProperty('--col-pad', theme.horizontalPadding + 'px');
      root.style.setProperty('--row-gap', theme.rowSpacing + 'px');
      root.style.setProperty('--bottom-inset', theme.bottomInset + 'px');
      if (theme.syntax) {
        root.style.setProperty('--syn-kw', theme.syntax.kw);
        root.style.setProperty('--syn-str', theme.syntax.str);
        root.style.setProperty('--syn-num', theme.syntax.num);
        root.style.setProperty('--syn-com', theme.syntax.com);
        root.style.setProperty('--syn-type', theme.syntax.type);
        root.style.setProperty('--syn-fn', theme.syntax.fn);
        root.style.setProperty('--syn-prop', theme.syntax.prop);
      }
      if (state.isPinned) scheduleFollowBottom();
    },

    setBottomInset(px) {
      state.theme.bottomInset = px;
      document.documentElement.style.setProperty('--bottom-inset', px + 'px');
      if (state.isPinned) scheduleFollowBottom();
    },

    applyPatch(patch) {
      if (!patch) return;

      if (patch.resetExpansion) {
        state.expandedGroups.clear();
        state.expandedSteps.clear();
        state.expandedFiles.clear();
        state.expandedUsers.clear();
        state.expandedNotices.clear();
        state.editingUser = null;
      }

      if (patch.op === 'full') {
        const nextRows = patch.rows || [];
        const frag = document.createDocumentFragment();
        const nextEls = [];
        for (const row of nextRows) {
          const el = createRowEl(row);
          nextEls.push(el);
          frag.appendChild(el);
        }
        rowsHost.textContent = '';
        rowsHost.appendChild(frag);
        state.rows = nextRows;
        state.rowEls = nextEls;
        syncTimerLoop();

        if (patch.pinToBottom !== false) {
          state.isPinned = true;
          window.scrollTo(0, maxScrollY());
          reportPinnedIfChanged();
          requestAnimationFrame(() => {
            if (state.isPinned) {
              window.scrollTo(0, maxScrollY());
            }
            post('settled');
          });
        } else {
          post('settled');
        }
        return;
      }

      if (patch.op === 'prepend') {
        const distFromBottom = docEl.scrollHeight - window.scrollY;
        const removeCount = patch.removeLeadingCount || 0;
        for (let i = 0; i < removeCount && state.rowEls.length > 0; i++) {
          const dead = state.rowEls.shift();
          state.rows.shift();
          dead.remove();
        }
        const inserted = patch.rows || [];
        const frag = document.createDocumentFragment();
        const newEls = [];
        for (const row of inserted) {
          const el = createRowEl(row);
          newEls.push(el);
          frag.appendChild(el);
        }
        rowsHost.insertBefore(frag, rowsHost.firstChild);
        state.rows = inserted.concat(state.rows);
        state.rowEls = newEls.concat(state.rowEls);
        // Zero-jump synchronous scroll anchor restore with exact pre-laid-out heights!
        window.scrollTo(0, Math.max(0, docEl.scrollHeight - distFromBottom));
        syncTimerLoop();
        return;
      }

      if (patch.op === 'delta') {
        const prefix = patch.commonPrefix || 0;
        const removeMid = patch.removeMidCount || 0;
        const insertMid = patch.insertMidRows || [];
        const updates = patch.updatedRows || [];

        // 1. Structural splice in the middle/tail
        if (removeMid > 0 || insertMid.length > 0) {
          const removedEls = state.rowEls.splice(prefix, removeMid);
          for (const el of removedEls) el.remove();
          state.rows.splice(prefix, removeMid);

          if (insertMid.length > 0) {
            const refNode = state.rowEls[prefix] || null;
            const frag = document.createDocumentFragment();
            const createdEls = [];
            for (const row of insertMid) {
              const el = createRowEl(row);
              createdEls.push(el);
              frag.appendChild(el);
            }
            rowsHost.insertBefore(frag, refNode);
            state.rows.splice(prefix, 0, ...insertMid);
            state.rowEls.splice(prefix, 0, ...createdEls);
          }
        }

        // 2. Surgical in-place updates for mutated rows (O(1) during streaming!)
        for (const u of updates) {
          if (u.index >= 0 && u.index < state.rowEls.length) {
            state.rows[u.index] = u.row;
            renderRowInto(state.rowEls[u.index], u.row);
          }
        }

        syncTimerLoop();

        if (patch.pinToBottom === true) {
          state.isPinned = true;
          reportPinnedIfChanged();
        }
        if (state.isPinned) {
          scheduleFollowBottom();
        }
      }
    },

    jumpToLatest(animated) {
      state.isPinned = true;
      reportPinnedIfChanged();
      window.scrollTo({ top: maxScrollY(), behavior: animated && !state.theme.reduceMotion ? 'smooth' : 'auto' });
    },

    scrollToMessage(targetId) {
      if (!targetId) return;
      let matchEl = null;
      for (const el of state.rowEls) {
        if (el.dataset.rowId === targetId || (el.dataset.scrollTargets || '').split(' ').includes(targetId)) {
          matchEl = el;
          break;
        }
      }
      if (!matchEl) return;
      state.isPinned = false;
      reportPinnedIfChanged();
      matchEl.scrollIntoView({ behavior: state.theme.reduceMotion ? 'auto' : 'smooth', block: 'center' });
      matchEl.classList.remove('flash-highlight');
      void matchEl.offsetWidth;
      matchEl.classList.add('flash-highlight');
    },

    resolveEdit(requestId, ok, errorMessage) {
      const cb = state.pendingEditCallbacks.get(requestId);
      if (cb) {
        state.pendingEditCallbacks.delete(requestId);
        cb(!!ok, errorMessage || null);
      }
    }
  };

  post('ready');
})();
</script>
</body>
</html>
"""#
}
