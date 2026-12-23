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
::selection {
  background: var(--selection-bg);
}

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
  color: var(--md-heading);
}
.md-block h1 { font-weight: 700; }

.md-block ul, .md-block ol {
  margin: 6px 0 10px 0;
  padding-left: 22px;
}
.md-block li { margin: 3px 0; }
.md-block li::marker { color: var(--md-list-bullet); }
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
  color: var(--accent-fg);
}

.md-block blockquote {
  margin: 8px 0 10px 0;
  padding: 2px 0 2px 12px;
  border-left: 2.5px solid var(--md-quote-border);
  color: var(--md-quote);
}

.md-block hr {
  border: none;
  height: 1px;
  background: var(--md-hr);
  margin: 14px 0;
}

.md-block a {
  color: var(--md-link);
  text-decoration: underline;
  text-underline-offset: 2px;
  text-decoration-color: color-mix(in srgb, var(--md-link) 45%, transparent);
  cursor: pointer;
}
.md-block a:hover {
  text-decoration-color: var(--md-link);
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
  background: var(--md-link-soft);
}

.md-block code.inline-code {
  font-family: var(--code-font);
  font-size: var(--code-size);
  background: var(--inline-code-bg);
  color: var(--md-code-fg);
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
.tok-diff-add { display: inline-block; width: 100%; background: var(--added-bg); color: var(--added); }
.tok-diff-del { display: inline-block; width: 100%; background: var(--removed-bg); color: var(--removed); }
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

  const HIGHLIGHT_CACHE = new Map();
  const HIGHLIGHT_CACHE_MAX = 160;
  const MARKDOWN_CACHE = new Map();
  const MARKDOWN_CACHE_MAX = 256;

  function cacheGet(map, key) {
    if (!map.has(key)) return undefined;
    const val = map.get(key);
    map.delete(key);
    map.set(key, val);
    return val;
  }

  function cacheSet(map, key, val, limit) {
    if (map.has(key)) map.delete(key);
    else if (map.size >= limit) map.delete(map.keys().next().value);
    map.set(key, val);
  }

  function highlightCode(code, lang) {
    if (!code) return '';
    const l = (lang || '').toLowerCase();
    const canCache = code.length <= 48000;
    const cacheKey = canCache ? (l + '\u0000' + code) : '';
    if (canCache) {
      const hit = cacheGet(HIGHLIGHT_CACHE, cacheKey);
      if (hit !== undefined) return hit;
    }
    let out = '';
    if (l === 'diff' || l === 'patch') {
      out = code.split('\n').map(line => {
        const esc = escapeHtml(line);
        if (line.startsWith('+') && !line.startsWith('+++')) return '<span class="tok-diff-add">' + esc + '</span>';
        if (line.startsWith('-') && !line.startsWith('---')) return '<span class="tok-diff-del">' + esc + '</span>';
        if (line.startsWith('@@') || line.startsWith('diff ')) return '<span class="tok-diff-hdr">' + esc + '</span>';
        return esc;
      }).join('\n');
    } else if (!l || l === 'plain' || l === 'text' || l === 'txt') {
      out = escapeHtml(code);
    } else {
      const tokenRe = /(\/\/[^\n]*|\/\*[\s\S]*?\*\/|#[^\n]*|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b0x[0-9a-fA-F_]+\b|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g;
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
    }
    if (canCache) cacheSet(HIGHLIGHT_CACHE, cacheKey, out, HIGHLIGHT_CACHE_MAX);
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
    const canCache = md.length <= 32000;
    const cacheKey = canCache ? (str('copy', 'Copy') + '\u0000' + md) : '';
    if (canCache) {
      const hit = cacheGet(MARKDOWN_CACHE, cacheKey);
      if (hit !== undefined) return hit;
    }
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
        const fenceCharCode = fenceMatch[1].charCodeAt(0);
        const fenceLen = fenceMatch[1].length;
        const lang = fenceMatch[2].trim();
        const codeLines = [];
        i++;
        while (i < lines.length) {
          const ct = lines[i].trim();
          if (ct.length >= fenceLen && ct.charCodeAt(0) === fenceCharCode) {
            let allFence = true;
            for (let k = 1; k < ct.length; k++) {
              if (ct.charCodeAt(k) !== fenceCharCode) { allFence = false; break; }
            }
            if (allFence) {
              i++;
              break;
            }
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

    if (canCache) cacheSet(MARKDOWN_CACHE, cacheKey, html, MARKDOWN_CACHE_MAX);
    return html;
  }
"""#

    static let html: String = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src pie-asset: data: blob:; frame-src blob:;">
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
  --inline-code-bg: #f1f1f1;
  --accent: #007aff;
  --accent-fg: #ffffff;
  --accent-soft: rgba(0, 122, 255, 0.12);
  --selection-bg: rgba(179, 214, 255, 0.78);
  --md-heading: #1c1c1e;
  --md-link: #007aff;
  --md-link-soft: rgba(0, 122, 255, 0.12);
  --md-code-fg: #1c1c1e;
  --md-quote: #707070;
  --md-quote-border: #e8e8e8;
  --md-hr: #e8e8e8;
  --md-list-bullet: #1c1c1e;
  --ctx-pill-bg: rgba(0, 0, 0, 0.052);
  --ctx-pill-hover: rgba(0, 0, 0, 0.088);
  --ctx-quote-fg: #1c599e;
  --ctx-detail-bg: rgba(255, 255, 255, 0.72);
  --added: #22863a;
  --added-bg: rgba(34, 134, 58, 0.11);
  --removed: #cb2431;
  --removed-bg: rgba(203, 36, 49, 0.11);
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
  --ti-terminal: #059669;
  --ti-edit: #d97706;
  --ti-write: #0284c7;
  --ti-read: #4f46e5;
  --ti-search: #7c3aed;
  --ti-folder: #ca8a04;
  --ti-code: #db2777;
  --ti-web: #0891b2;
  --ti-todo: #0d9488;
  --ti-mcp: #ea580c;
  --ti-subagent: #9333ea;
  --ti-bulb: #ca8a04;
  --ti-wrench: #64748b;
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
  --inline-code-bg: #2a2a2a;
  --accent: #3b9eff;
  --accent-fg: #ffffff;
  --accent-soft: rgba(59, 158, 255, 0.16);
  --selection-bg: rgba(38, 67, 99, 0.72);
  --md-heading: #e8e8ec;
  --md-link: #3b9eff;
  --md-link-soft: rgba(59, 158, 255, 0.18);
  --md-code-fg: #e8e8ec;
  --md-quote: #9e9e9e;
  --md-quote-border: #2e2e2e;
  --md-hr: #2e2e2e;
  --md-list-bullet: #e8e8ec;
  --ctx-pill-bg: rgba(255, 255, 255, 0.095);
  --ctx-pill-hover: rgba(255, 255, 255, 0.145);
  --ctx-quote-fg: #7abdff;
  --ctx-detail-bg: rgba(0, 0, 0, 0.24);
  --added: #63b07a;
  --added-bg: rgba(99, 176, 122, 0.15);
  --removed: #cc666b;
  --removed-bg: rgba(204, 102, 107, 0.15);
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
  --ti-terminal: #34d399;
  --ti-edit: #fbbf24;
  --ti-write: #38bdf8;
  --ti-read: #818cf8;
  --ti-search: #a78bfa;
  --ti-folder: #facc15;
  --ti-code: #f472b6;
  --ti-web: #22d3ee;
  --ti-todo: #2dd4bf;
  --ti-mcp: #fb923c;
  --ti-subagent: #c084fc;
  --ti-bulb: #fde047;
  --ti-wrench: #94a3b8;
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
  -webkit-font-smoothing: auto;
}
:root.dark, :root.dark body {
  -webkit-font-smoothing: antialiased;
}

html {
  overflow-y: auto;
  overflow-x: hidden;
  overscroll-behavior-y: contain;
  overflow-anchor: none;
}

#column {
  /* Flex columns prevent WebKit's RenderBlockFlow selection gap painting from
     bleeding full-viewport-width highlight rectangles across #column's auto
     margins and inter-row gaps when dragging across rows or into the footer. */
  display: flex;
  flex-direction: column;
  width: 100%;
  max-width: calc(var(--col-max) + var(--col-pad) * 2);
  margin: 0 auto;
  padding: 12px var(--col-pad) 0 var(--col-pad);
}

#rows {
  display: flex;
  flex-direction: column;
  width: 100%;
  min-width: 0;
}

#bottom-spacer {
  flex-shrink: 0;
  height: calc(8px + var(--bottom-inset));
  pointer-events: none;
  user-select: none;
  -webkit-user-select: none;
}

.pie-row {
  position: relative;
  width: 100%;
  min-width: 0;
  contain: layout style;
}

.md-block {
  contain: layout style;
}

/* Visual Reply Sandboxed Card (Stage 8B) */
.visual-card {
  margin: 10px 0;
  border-radius: 10px;
  border: 1px solid var(--border);
  background: var(--bg);
}
.visual-card-head {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 10px 6px 12px;
  background: var(--code-header-bg);
  border-bottom: 1px solid var(--border-subtle);
  border-radius: 9px 9px 0 0;
  user-select: none;
  -webkit-user-select: none;
}
.visual-card-badge {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-family: var(--code-font);
  font-size: 11px;
  font-weight: 600;
  color: var(--fg);
  letter-spacing: 0.01em;
}
.visual-card-sandbox {
  font-size: 10.5px;
  color: var(--fg-3);
  padding: 1px 6px;
  border-radius: 999px;
  border: 1px solid var(--border-subtle);
  background: var(--surface);
}
.visual-card-spacer { flex: 1; min-width: 4px; }
.visual-seg-control {
  display: inline-flex;
  align-items: center;
  padding: 2px;
  border-radius: 7px;
  background: var(--hover-bg);
  gap: 2px;
}
.visual-seg-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  border: none;
  background: transparent;
  color: var(--fg-2);
  font-size: 11px;
  font-weight: 500;
  padding: 2px 8px;
  border-radius: 5px;
  cursor: pointer;
}
.visual-seg-btn:hover { color: var(--fg); }
.visual-seg-btn.active {
  background: var(--bg);
  color: var(--fg);
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.08);
}
.visual-card-actions {
  display: inline-flex;
  align-items: center;
  gap: 2px;
}
.visual-act-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 4px;
  border: none;
  background: transparent;
  color: var(--fg-2);
  font-size: 11.5px;
  padding: 3px 6px;
  border-radius: 5px;
  cursor: pointer;
}
.visual-act-btn:hover { background: var(--hover-bg); color: var(--fg); }
.visual-act-btn.copied { color: var(--added); }
.visual-preview-pane {
  position: relative;
  background: var(--bg);
  min-height: 96px;
  border-radius: 0 0 9px 9px;
  overflow: hidden;
}
.visual-card.is-code-mode .visual-preview-pane { display: none; }
.visual-code-pane {
  display: none;
  background: var(--code-bg);
  border-radius: 0 0 9px 9px;
  overflow: hidden;
}
.visual-card.is-code-mode .visual-code-pane { display: block; }
.visual-code-pane pre {
  margin: 0;
  padding: 10px 12px;
  overflow-x: auto;
  font-family: var(--code-font);
  font-size: var(--code-size);
  line-height: 1.52;
  tab-size: 4;
}
.visual-code-pane pre code {
  font-family: inherit;
  font-size: inherit;
  white-space: pre;
}
.visual-iframe-host {
  width: 100%;
  display: block;
}
.visual-iframe {
  display: block;
  width: 100%;
  height: 220px;
  border: 0;
  background: var(--bg);
}
.visual-streaming-banner {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 8px 12px;
  font-size: 12px;
  color: var(--fg-2);
  background: var(--surface);
  border-bottom: 1px solid var(--border-subtle);
}
.md-seg + .md-seg { margin-top: 8px; }
.md-seg > :first-child { margin-top: 0; }
.md-seg > :last-child { margin-bottom: 0; }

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

/* Shimmer text (GPU-composited opacity pulse — zero CPU repaint per frame) */
.shimmer-text {
  color: var(--fg-2);
  will-change: opacity;
  animation: pie-shimmer-opacity 1.6s ease-in-out infinite;
}
@keyframes pie-shimmer-opacity {
  0%, 100% { opacity: 0.58; }
  50% { opacity: 1; }
}
html.reduce-motion .shimmer-text {
  animation: none;
  opacity: 1;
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

/* Smooth Accordion Expand / Collapse & Fade-In Reveal */
.pie-collapse {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  grid-template-rows: 0fr;
  min-width: 0;
  opacity: 0;
  transition:
    grid-template-rows 0.18s cubic-bezier(0.22, 1, 0.36, 1),
    opacity 0.11s ease-out;
}
.pie-collapse.open {
  grid-template-rows: 1fr;
  opacity: 1;
  transition:
    grid-template-rows 0.18s cubic-bezier(0.22, 1, 0.36, 1),
    opacity 0.16s ease;
}
.pie-collapse > .pie-collapse-inner {
  overflow: hidden;
  min-width: 0;
  min-height: 0;
  transform: translateY(-4px);
  transition: transform 0.18s cubic-bezier(0.22, 1, 0.36, 1);
}
.pie-collapse.open > .pie-collapse-inner {
  transform: translateY(0);
}
.pie-collapse.open:not(.is-animating) > .pie-collapse-inner {
  overflow: visible;
  transform: none;
}
/* Single-frame layout + GPU-composited reveal for large groups/code panels */
.pie-collapse.pie-fast-reveal {
  transition: none;
}
.pie-collapse.pie-fast-reveal > .pie-collapse-inner {
  overflow: visible;
  transform: none;
  transition: none;
  animation: pie-fade-in 0.14s cubic-bezier(0.22, 1, 0.36, 1) both;
}
html.reduce-motion .pie-collapse.pie-fast-reveal > .pie-collapse-inner {
  animation: none;
}
@keyframes pie-fade-in {
  from { opacity: 0; transform: translateY(-3px); }
  to { opacity: 1; transform: none; }
}
@keyframes pie-row-enter {
  from { opacity: 0; transform: translateY(3px); }
  to { opacity: 1; transform: none; }
}
.pie-row.pie-row-enter {
  animation: pie-row-enter 0.2s cubic-bezier(0.22, 1, 0.36, 1) both;
}
.group-steps.pie-stagger > .step-row,
.files-list.pie-stagger > .file-row-btn,
.nested-list.pie-stagger > .nested-item {
  animation: pie-fade-in 0.22s cubic-bezier(0.22, 1, 0.36, 1) both;
  animation-delay: var(--stagger-delay, 0ms);
}
.pie-fade-in {
  animation: pie-fade-in 0.18s ease-out both;
}
html.reduce-motion .pie-collapse,
html.reduce-motion .pie-collapse > .pie-collapse-inner {
  transition: none;
}
html.reduce-motion .pie-row.pie-row-enter,
html.reduce-motion .group-steps.pie-stagger > .step-row,
html.reduce-motion .files-list.pie-stagger > .file-row-btn,
html.reduce-motion .nested-list.pie-stagger > .nested-item,
html.reduce-motion .pie-fade-in {
  animation: none;
}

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
  user-select: text;
  -webkit-user-select: text;
}
.user-text-body {
  white-space: pre-wrap;
}
.user-ctx-list {
  display: flex;
  flex-direction: column;
  gap: 5px;
  white-space: normal;
}
.user-ctx-list + .user-text-body,
.user-ctx-list + .skill-chip,
.skill-chip + .user-ctx-list {
  margin-top: 7px;
}
.user-ctx-item {
  display: flex;
  flex-direction: column;
  min-width: 0;
}
.user-ctx-pill {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  max-width: 100%;
  border: none;
  border-radius: 999px;
  background: var(--ctx-pill-bg);
  padding: 4px 10px 4px 9px;
  font: inherit;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 0.12s ease;
}
.user-ctx-pill:hover {
  background: var(--ctx-pill-hover);
}
.user-ctx-ico {
  color: var(--fg-2);
  flex-shrink: 0;
  display: inline-flex;
  align-items: center;
  justify-content: center;
}
.user-ctx-pill.is-quote .user-ctx-ico {
  color: var(--ctx-quote-fg);
}
.user-ctx-summary {
  flex: 1 1 auto;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: 12.5px;
  line-height: 1.35;
  color: var(--fg);
}
.user-ctx-prefix {
  color: var(--fg-2);
  font-weight: 450;
}
.user-ctx-pill.is-quote .user-ctx-prefix {
  color: var(--ctx-quote-fg);
  font-weight: 550;
  opacity: 0.86;
}
.user-ctx-sep {
  color: var(--fg-3);
  margin: 0 3px;
}
.user-ctx-quote {
  color: var(--fg);
  font-weight: 480;
}
.user-ctx-pill.is-quote .user-ctx-quote {
  color: var(--ctx-quote-fg);
  font-weight: 500;
}
.user-ctx-toggle {
  flex-shrink: 0;
  margin-left: 6px;
  font-size: 12px;
  font-weight: 550;
  color: var(--fg);
  opacity: 0.78;
  transition: opacity 0.12s ease;
}
.user-ctx-pill:hover .user-ctx-toggle {
  opacity: 1;
}
.user-ctx-detail {
  margin-top: 6px;
  padding: 8px 10px;
  border-radius: 9px;
  background: var(--ctx-detail-bg);
  border: 1px solid var(--border-subtle);
  font-size: 12.5px;
  line-height: 1.5;
  max-height: 280px;
  overflow-y: auto;
  color: var(--fg);
  user-select: text;
  -webkit-user-select: text;
}
.user-ctx-detail .md-block {
  font-size: 12.5px;
  line-height: 1.5;
}
.user-ctx-detail .md-block p {
  margin: 0 0 6px 0;
}
.user-ctx-detail .md-block p:last-child {
  margin-bottom: 0;
}
.user-ctx-detail .md-block h3 {
  font-size: 12.5px;
  margin: 8px 0 4px 0;
}
.user-ctx-detail .md-block h3:first-child {
  margin-top: 0;
}
.user-ctx-detail .code-card {
  margin: 6px 0;
}
.user-ctx-detail .md-block blockquote {
  margin: 4px 0 6px 0;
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
.user-branch-nav {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  margin-right: 2px;
  font-variant-numeric: tabular-nums;
  color: var(--fg-2);
}
.branch-nav-count {
  font-size: 11.5px;
  font-weight: 500;
  padding: 0 2px;
  color: var(--fg-2);
}
.branch-nav-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border: none;
  border-radius: 5px;
  background: transparent;
  color: var(--fg-2);
  cursor: pointer;
  padding: 0;
  transition: background-color 0.1s ease, color 0.1s ease;
}
.branch-nav-btn:hover:not(:disabled) {
  background: var(--hover-bg);
  color: var(--fg);
}
.branch-nav-btn:disabled {
  opacity: 0.32;
  cursor: default;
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
}
.group-header {
  display: flex;
  align-items: center;
  gap: 8px;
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
  transition: color 0.14s ease;
}
.group-header:hover:not(:has(.diff-stat-btn:hover)),
.group-header:hover:not(:has(.diff-stat-btn:hover)) .group-title:not(.shimmer-text),
.group-header:hover:not(:has(.diff-stat-btn:hover)) .group-subtitle,
.group-header:hover:not(:has(.diff-stat-btn:hover)) .group-dur,
.group-header:hover:not(:has(.diff-stat-btn:hover)) .group-chevron {
  color: var(--fg);
}
.group-header:hover:not(:has(.diff-stat-btn:hover)) .tool-badge {
  background: color-mix(in srgb, var(--ti, var(--fg-2)) 19%, transparent);
  border-color: color-mix(in srgb, var(--ti, var(--fg-2)) 34%, transparent);
}

/* Hybrid Hierarchy Tool Icons: Soft-Tinted Group Badges + Duotone Step Glyphs */
.tool-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 22px;
  height: 22px;
  border-radius: 6.5px;
  flex-shrink: 0;
  color: var(--ti, var(--fg-2));
  background: color-mix(in srgb, var(--ti, var(--fg-2)) 13%, transparent);
  border: 1px solid color-mix(in srgb, var(--ti, var(--fg-2)) 24%, transparent);
  transition: background-color 0.14s ease, border-color 0.14s ease, box-shadow 0.14s ease;
}
html.dark .tool-badge {
  background: color-mix(in srgb, var(--ti, var(--fg-2)) 18%, transparent);
  border-color: color-mix(in srgb, var(--ti, var(--fg-2)) 30%, transparent);
}
.tool-badge svg {
  width: 13px;
  height: 13px;
  display: block;
}
.tool-badge.active {
  position: relative;
}
.tool-badge.active::after {
  content: '';
  position: absolute;
  inset: -2.5px;
  border-radius: 8.5px;
  border: 1.5px solid color-mix(in srgb, var(--ti, var(--accent)) 36%, transparent);
  pointer-events: none;
  will-change: transform, opacity;
  animation: pie-badge-pulse 1.8s ease-in-out infinite;
}
.tool-badge.error {
  --ti: var(--error-fg);
}
@keyframes pie-badge-pulse {
  0%, 100% { opacity: 0.45; transform: scale(0.96); }
  50% { opacity: 1; transform: scale(1.04); }
}
html.reduce-motion .tool-badge.active::after {
  animation: none;
  opacity: 0.7;
  transform: none;
}

.tool-glyph {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 16px;
  height: 16px;
  flex-shrink: 0;
  color: var(--ti, var(--fg-2));
}
.tool-glyph svg {
  width: 14.5px;
  height: 14.5px;
  display: block;
}
.tool-glyph.error {
  --ti: var(--error-fg);
}
.tool-glyph.active {
  filter: drop-shadow(0 0 3px color-mix(in srgb, var(--ti, var(--accent)) 45%, transparent));
}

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
  transition: color 0.14s ease;
}
.group-subtitle {
  color: var(--fg-3);
  font-size: var(--notice-size);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 1 auto;
  transition: color 0.14s ease;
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
  transition: color 0.14s ease;
}
.group-chevron {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  color: var(--fg-3);
  flex-shrink: 0;
  transition: transform 0.2s cubic-bezier(0.22, 1, 0.36, 1), color 0.14s ease;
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
  padding-left: 18px;
  color: var(--fg-2);
  font-size: var(--notice-size);
  border-left: 2px solid var(--border);
  margin: 6px 0 0 10px;
}

.group-header.is-turn-summary {
  gap: 5px;
  padding: 2px 0;
  color: var(--fg-3);
}
.group-header.is-turn-summary .group-title {
  color: var(--fg-3);
  font-size: var(--notice-size);
  font-variant-numeric: tabular-nums;
  transition: color 0.14s ease;
}
.group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)),
.group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)) .group-title:not(.shimmer-text),
.group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)) .group-subtitle,
.group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)) .group-dur,
.group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)) .group-chevron {
  color: var(--fg);
}
.group-wrap.is-turn-summary > .pie-collapse > .pie-collapse-inner > .group-steps {
  margin: 0;
  padding: 8px 0 2px 0;
  border-left: none;
}
.group-wrap.is-turn-summary > .pie-collapse > .pie-collapse-inner > .group-steps.is-turn-narrative {
  padding: 12px 0 4px 0;
  gap: 14px;
}
.group-wrap.is-turn-summary > .pie-collapse > .pie-collapse-inner > .step-rail.is-direct {
  margin: 6px 0 2px 3px;
  padding-left: 13px;
}
.step-commentary {
  padding: 0;
  color: var(--fg);
  font-size: var(--base-size);
  line-height: 1.62;
}
.step-commentary .md-block > p:first-child { margin-top: 0; }
.step-commentary .md-block > p:last-child { margin-bottom: 0; }
.sub-group-btn {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  max-width: 100%;
  background: none;
  border: none;
  padding: 2px 0;
  color: var(--fg-3);
  font: inherit;
  font-size: var(--notice-size);
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
  transition: color 0.14s ease;
}
.sub-group-btn:hover {
  color: var(--fg);
}
.sub-group-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 15px;
  height: 15px;
  flex-shrink: 0;
  color: currentColor;
  opacity: 0.85;
}
.sub-group-icon svg {
  width: 14px;
  height: 14px;
  display: block;
}
.sub-group-label {
  min-width: 0;
  overflow-wrap: anywhere;
  line-height: 1.45;
}
.sub-group-btn .group-chevron {
  opacity: 0;
  transition: opacity 0.14s ease, transform 0.2s cubic-bezier(0.22, 1, 0.36, 1), color 0.14s ease;
}
.sub-group-btn:hover .group-chevron {
  color: var(--fg);
  opacity: 1;
}
.sub-group-btn .group-chevron.open {
  opacity: 0.85;
}
.sub-group-steps {
  display: flex;
  flex-direction: column;
  gap: 4px;
  padding: 2px 0;
}

.group-steps {
  display: flex;
  flex-direction: column;
  gap: 4px;
  padding: 6px 0 0 6px;
}

.step-row {
  display: flex;
  flex-direction: column;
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
  transition: background-color 0.12s ease, color 0.12s ease;
}
.step-btn:hover:not(:has(.diff-stat-btn:hover)) {
  background: var(--hover-bg);
  color: var(--fg);
}
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-label:not(.shimmer-text),
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-summary,
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-dir,
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-dur,
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-meta,
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-cost,
.step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .group-chevron {
  color: var(--fg);
}
.step-label {
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.12s ease;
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
  transition: color 0.12s ease;
}
.step-dur {
  font-size: 11.5px;
  font-variant-numeric: tabular-nums;
  color: var(--fg-3);
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.12s ease;
}
.step-btn.is-static,
.nested-btn.is-static {
  cursor: default;
}
.step-btn.is-static:hover,
.nested-btn.is-static:hover {
  background: none;
  color: var(--fg);
}
.step-btn.is-error:hover,
.nested-btn.is-error:hover {
  color: var(--error-fg);
}
.step-btn.is-error,
.nested-btn.is-error {
  color: var(--error-fg);
}
.step-btn.is-error .step-label,
.nested-btn.is-error .step-label {
  color: var(--error-fg);
}
.step-target {
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  font-weight: 500;
  color: var(--fg);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 1 auto;
}
.step-cmd-dollar {
  color: var(--added);
  margin-right: 4px;
  font-weight: 600;
}
.step-dir {
  font-family: var(--code-font);
  font-size: 11px;
  color: var(--fg-3);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 0 2 auto;
  transition: color 0.12s ease;
}
.step-meta {
  font-family: var(--code-font);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  color: var(--fg-3);
  background: var(--inline-code-bg);
  border-radius: 4px;
  padding: 0 5px;
  line-height: 1.5;
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.12s ease;
}
.step-cost {
  font-family: var(--code-font);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  color: var(--fg-3);
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.12s ease;
}

/* Unified Minimalist Vertical Thread Rail (Thinking / Tool Detail / Codemode) */
.step-rail {
  margin: 2px 0 4px 7.5px;
  padding-left: 14px;
  border-left: 1.5px solid var(--border);
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.step-rail.is-direct {
  margin: 5px 0 2px 10.5px;
  padding-left: 14px;
}

/* Unified Quiet Inline Detail Well (Code / Diff / Terminal / Output) */
.tool-well {
  margin: 3px 0 2px 0;
  border: 1px solid var(--border-subtle);
  border-radius: 8px;
  background: var(--code-bg);
  overflow: hidden;
}
.tool-well.is-error {
  border-color: color-mix(in srgb, var(--error-fg) 26%, transparent);
  background: color-mix(in srgb, var(--error-bg) 45%, var(--code-bg));
}
.tool-well-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 4px 8px 4px 10px;
  background: var(--code-header-bg);
  border-bottom: 1px solid var(--border-subtle);
  user-select: none;
  -webkit-user-select: none;
}
.tool-well-title {
  font-family: var(--code-font);
  font-size: 11px;
  color: var(--fg-3);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
}
.tool-well-actions {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  flex-shrink: 0;
}
.tool-well-link {
  border: none;
  background: transparent;
  color: var(--fg-2);
  font-family: inherit;
  font-size: 11.5px;
  padding: 2px 6px;
  border-radius: 5px;
  cursor: pointer;
  white-space: nowrap;
}
.tool-well-link:hover {
  background: var(--hover-bg);
  color: var(--fg);
}
.tool-well-scroll {
  max-height: 240px;
  overflow: auto;
}
.tool-well-grid {
  display: grid;
  grid-template-columns: auto 1fr;
  min-width: max-content;
}
.tool-well-gutter {
  padding: 8px 9px 8px 10px;
  text-align: right;
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  line-height: 1.5;
  color: var(--fg-3);
  border-right: 1px solid var(--border-subtle);
  background: color-mix(in srgb, var(--code-header-bg) 55%, transparent);
  white-space: pre;
  user-select: none;
  -webkit-user-select: none;
  font-variant-numeric: tabular-nums;
}
.tool-well-pre {
  margin: 0;
  padding: 8px 10px;
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  line-height: 1.5;
  tab-size: 2;
  white-space: pre;
  color: var(--fg);
  user-select: text;
  -webkit-user-select: text;
}
.tool-well-pre.wrap {
  white-space: pre-wrap;
  word-break: break-word;
}
.tool-well-pre code {
  font-family: inherit;
  font-size: inherit;
}
.tool-well-cmd {
  display: flex;
  align-items: baseline;
  gap: 6px;
  padding: 7px 10px;
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  line-height: 1.48;
  color: var(--fg);
  border-bottom: 1px solid var(--border-subtle);
  user-select: text;
  -webkit-user-select: text;
  white-space: pre-wrap;
  word-break: break-word;
}
.tool-well-cmd:last-child {
  border-bottom: none;
}
.tool-well-section {
  padding: 7px 10px;
  border-top: 1px solid var(--border-subtle);
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.tool-well-section:first-child {
  border-top: none;
}
.tool-well-section-label {
  font-size: 11px;
  font-weight: 500;
  color: var(--fg-3);
  user-select: none;
  -webkit-user-select: none;
}
.tool-well-section .tool-well-pre {
  padding: 0;
}
.tool-well-error {
  color: var(--error-fg);
}
.tool-well-foot {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 5px 10px;
  border-top: 1px solid var(--border-subtle);
  background: var(--code-header-bg);
  font-size: 11.5px;
  color: var(--fg-3);
}
.tool-well-path {
  border: none;
  background: none;
  padding: 0;
  color: var(--accent);
  font-family: var(--code-font);
  font-size: 11px;
  cursor: pointer;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.tool-well-path:hover { text-decoration: underline; }

/* Minimalist Codemode Nested List & Sub-sections */
.nested-list {
  display: flex;
  flex-direction: column;
  gap: 1px;
}
.nested-item {
  display: flex;
  flex-direction: column;
}
.nested-btn {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  background: none;
  border: none;
  padding: 2.5px 6px;
  margin: 0 -6px;
  border-radius: 6px;
  color: var(--fg-2);
  font-family: inherit;
  font-size: var(--notice-size);
  line-height: 1.45;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 0.1s ease, color 0.1s ease;
}
.nested-btn:hover:not(.is-static):not(:has(.diff-stat-btn:hover)) {
  background: var(--hover-bg);
  color: var(--fg);
}
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-label:not(.shimmer-text),
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-summary,
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-dir,
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-dur,
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-meta,
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-cost,
.nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .group-chevron {
  color: var(--fg);
}
.nested-error {
  margin: 2px 0 4px 22px;
  padding: 5px 8px;
  border-radius: 6px;
  background: var(--error-bg);
  color: var(--error-fg);
  font-family: var(--code-font);
  font-size: 11.5px;
  line-height: 1.45;
  white-space: pre-wrap;
  word-break: break-word;
  max-height: 100px;
  overflow: auto;
  user-select: text;
  -webkit-user-select: text;
}
.nested-omitted {
  font-size: 11.5px;
  color: var(--fg-3);
  padding: 2px 0 0 2px;
}
.cm-sub {
  display: flex;
  flex-direction: column;
}
.cm-sub-btn {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  background: none;
  border: none;
  padding: 2.5px 6px;
  margin: 0 -6px;
  border-radius: 6px;
  color: var(--fg-3);
  font-family: inherit;
  font-size: 12px;
  line-height: 1.45;
  text-align: left;
  cursor: pointer;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 0.1s ease, color 0.1s ease;
}
.cm-sub-btn:hover {
  background: var(--hover-bg);
  color: var(--fg);
}
.cm-sub-btn:not(.is-error):hover .cm-sub-label,
.cm-sub-btn:not(.is-error):hover .cm-sub-meta,
.cm-sub-btn:not(.is-error):hover .cm-sub-preview,
.cm-sub-btn:not(.is-error):hover .group-chevron {
  color: var(--fg);
}
.cm-sub-btn.is-error,
.cm-sub-btn.is-error:hover {
  color: var(--error-fg);
}
.cm-sub-label {
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.1s ease;
}
.cm-sub-meta {
  font-family: var(--code-font);
  font-size: 11px;
  color: var(--fg-3);
  white-space: nowrap;
  flex-shrink: 0;
  transition: color 0.1s ease;
}
.cm-sub-preview {
  font-family: var(--code-font);
  font-size: 11.5px;
  color: var(--fg-3);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  min-width: 0;
  flex: 1 1 auto;
  transition: color 0.1s ease;
}
.cm-more-btn {
  display: inline-flex;
  align-items: center;
  align-self: flex-start;
  gap: 4px;
  border: none;
  background: none;
  padding: 2px 6px;
  margin: 1px 0 1px -6px;
  border-radius: 6px;
  color: var(--fg-3);
  font-family: inherit;
  font-size: 12px;
  cursor: pointer;
}
.cm-more-btn:hover {
  background: var(--hover-bg);
  color: var(--fg);
}

.thinking-body {
  padding: 2px 0;
  color: var(--fg-2);
  font-size: var(--notice-size);
  line-height: 1.58;
  user-select: text;
  -webkit-user-select: text;
}

/* Material Icon Theme vector file icon (loaded via pie-asset://file-icon/) */
.file-ico {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 16px;
  height: 16px;
  flex-shrink: 0;
}
.file-ico img {
  width: 15px;
  height: 15px;
  display: block;
  object-fit: contain;
  -webkit-user-drag: none;
}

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
.notice-card.is-compaction {
  gap: 0;
}
.notice-compaction-body {
  padding-top: 6px;
}
.bg-task-notice {
  display: flex;
  flex-direction: column;
}
.bg-task-status {
  color: var(--fg-3);
  font-size: var(--notice-size);
  flex-shrink: 0;
}
.bg-task-status.ok { color: var(--added); }
.bg-task-status.error { color: var(--error-fg); }
.bg-task-status.warn { color: var(--warn-fg); }
.bg-task-body {
  margin: 6px 0 2px 30px;
  padding: 9px 11px;
  border-radius: 9px;
  border: 1px solid var(--border);
  background: var(--surface);
  display: flex;
  flex-direction: column;
  gap: 6px;
  font-size: var(--notice-size);
  user-select: text;
  -webkit-user-select: text;
}
.bg-task-meta-row {
  display: flex;
  align-items: baseline;
  gap: 8px;
  min-width: 0;
}
.bg-task-meta-label {
  color: var(--fg-3);
  font-size: 11.5px;
  flex-shrink: 0;
}
.bg-task-meta-val {
  color: var(--fg-2);
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  word-break: break-all;
  min-width: 0;
}
.bg-task-tail {
  margin: 2px 0 0;
  padding: 8px 10px;
  border-radius: 7px;
  background: var(--code-bg);
  border: 1px solid var(--border-subtle);
  font-family: var(--code-font);
  font-size: var(--compact-code-size);
  line-height: 1.45;
  color: var(--fg);
  white-space: pre-wrap;
  word-break: break-word;
  max-height: 220px;
  overflow-y: auto;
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
  cursor: pointer;
  transition: background-color 0.14s ease;
}
.files-head:hover:not(:has(.files-review-btn:hover)) {
  background: var(--hover-bg);
}
.files-head:hover:not(:has(.files-review-btn:hover)) .group-chevron {
  color: var(--fg);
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
.files-toggle:focus-visible {
  outline: 1.5px solid var(--accent);
  outline-offset: 2px;
  border-radius: 5px;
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

/* In-transcript find highlights (Cmd+F) */
mark.pie-find-hit {
  background: rgba(250, 204, 21, 0.34);
  color: inherit;
  border-radius: 3px;
  padding: 0 1px;
  box-shadow: 0 0 0 1px rgba(250, 204, 21, 0.30);
}
mark.pie-find-hit.pie-find-current {
  background: rgba(249, 115, 22, 0.65);
  color: #fff;
  box-shadow: 0 0 0 1.5px rgba(249, 115, 22, 0.85);
}
:root.dark mark.pie-find-hit {
  background: rgba(250, 204, 21, 0.28);
  box-shadow: 0 0 0 1px rgba(250, 204, 21, 0.36);
}
:root.dark mark.pie-find-hit.pie-find-current {
  background: rgba(249, 115, 22, 0.78);
  color: #fff;
  box-shadow: 0 0 0 1.5px rgba(251, 146, 60, 0.92);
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
    expandedCodemodeScript: new Map(), // stepId -> boolean
    expandedCodemodeOutput: new Map(), // stepId -> boolean
    expandedCodemodeCalls: new Set(),  // stepId
    expandedNestedDetails: new Set(),  // stepId + '::' + nestedId
    expandedFiles: new Set(),       // turnId
    expandedUsers: new Set(),       // itemId
    expandedUserContexts: new Set(), // itemId + '::' + ctxId
    expandedNotices: new Set(),     // itemId
    editingUser: null,              // { itemId, entryId, text, sending, error }
    isPinned: true,
    lastReportedPinned: true,
    isProgrammaticScroll: false,
    programmaticScrollTimer: 0,
    hasEarlierTranscript: false,
    scrollRaf: 0,
    followRaf: 0,
    resizeRaf: 0,
    timerInterval: 0,
    timerRows: new Set(),
    activeSelection: null,
    editRequestSeq: 0,
    pendingEditCallbacks: new Map(),
    pendingHydrateGroups: new Set(),
    pendingExpandGroups: new Set(),
    pendingHydrateSteps: new Set(),
    pendingExpandSteps: new Set(),
    hoverPrefetchTimer: 0,
    hasEstimatedRows: false,
    hydrateTimer: 0,
    hydrateCursor: -1,
    visualSlots: new Map(),         // slotId -> { slotId, hash, lang, code, hostEl, iframeEl, blobUrl, height }
    visualModeOverrides: new Map(), // slotId -> 'preview' | 'code'
    visualExpanded: new Set(),      // slotId
    visualCodeStore: new Map()      // slotId -> raw source code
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
    'terminal': '<rect x="3" y="4" width="18" height="16" rx="3.5"/><path d="m7.5 9.5 3 2.5-3 2.5"/><path d="M12.5 14.5h4"/>',
    'edit-02': '<path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 1 1 3 3L7 19l-4 1 1-4Z"/>',
    'note-01': '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/><line x1="8" y1="13" x2="16" y2="13"/><line x1="8" y1="17" x2="13" y2="17"/>',
    'file-01': '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/><path d="M12 18v-6"/><path d="M9 15h6"/>',
    'search-01': '<circle cx="11" cy="11" r="7"/><line x1="20" y1="20" x2="16.2" y2="16.2"/>',
    'code': '<polyline points="16 17 21 12 16 7"/><polyline points="8 7 3 12 8 17"/><line x1="13.5" y1="6" x2="10.5" y2="18"/>',
    'globe': '<circle cx="12" cy="12" r="9"/><line x1="3" y1="12" x2="21" y2="12"/><path d="M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
    'list-checks': '<polyline points="4 8 6 10 9.5 6"/><line x1="13" y1="8" x2="20" y2="8"/><polyline points="4 16 6 18 9.5 14"/><line x1="13" y1="16" x2="20" y2="16"/>',
    'puzzle': '<path d="M14 3a2 2 0 0 1 2 2v2h3a2 2 0 0 1 2 2v3h-2a2 2 0 0 0 0 4h2v3a2 2 0 0 1-2 2h-3v-2a2 2 0 0 0-4 0v2H9a2 2 0 0 1-2-2v-3H5a2 2 0 0 1 0-4h2V9a2 2 0 0 1 2-2h3V5a2 2 0 0 1 2-2Z"/>',
    'user-multiple': '<circle cx="9" cy="8" r="3.5"/><path d="M3 19a6 6 0 0 1 12 0"/><circle cx="17" cy="9" r="2.5"/><path d="M16 14.5a4.5 4.5 0 0 1 5 4.5"/>',
    'bulb': '<path d="M9 18h6"/><path d="M10 21h4"/><path d="M12 3a6 6 0 0 0-4 10.5c.7.6 1 1.4 1 2.2V16h6v-.3c0-.8.3-1.6 1-2.2A6 6 0 0 0 12 3Z"/>',
    'wrench-01': '<path d="M14.7 6.3a4.5 4.5 0 0 0-5.9 5.9l-5.3 5.3a1.8 1.8 0 0 0 2.5 2.5l5.3-5.3a4.5 4.5 0 0 0 5.9-5.9l-2.3 2.3-2.5-2.5 2.3-2.3Z"/>',
    'folder-open': '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"/>',
    'copy-01': '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
    'checkmark-circle-01': '<circle cx="12" cy="12" r="9"/><polyline points="8.5 12.5 11 15 15.8 9.5"/>',
    'message-multiple-01': '<path d="M21 11.5a7.5 7.5 0 0 1-7.5 7.5H7l-4 3v-5.5A7.5 7.5 0 1 1 21 11.5Z"/><line x1="9" y1="10" x2="15" y2="10"/><line x1="9" y1="13.5" x2="13" y2="13.5"/>',
    'git-branch': '<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="8" r="2.5"/><circle cx="6" cy="18" r="2.5"/><line x1="6" y1="8.5" x2="6" y2="15.5"/><path d="M18 10.5c0 4-3 5.5-12 5.5"/>',
    'chevron-left': '<polyline points="15 18 9 12 15 6"/>',
    'chevron-right': '<polyline points="9 6 15 12 9 18"/>',
    'cancel-circle': '<circle cx="12" cy="12" r="9"/><line x1="9" y1="9" x2="15" y2="15"/><line x1="15" y1="9" x2="9" y2="15"/>',
    'slash': '<circle cx="12" cy="12" r="9"/><line x1="6.5" y1="6.5" x2="17.5" y2="17.5"/>',
    'alert-01': '<path d="M10.3 3.9 2.3 18a2 2 0 0 0 1.7 3h16a2 2 0 0 0 1.7-3l-8-14.1a2 2 0 0 0-3.4 0Z"/><line x1="12" y1="9.5" x2="12" y2="13.5"/><circle cx="12" cy="17" r="0.8" fill="currentColor"/>',
    'refresh': '<polyline points="20 4 20 10 14 10"/><path d="M19.5 14.5A8 8 0 1 1 18 6.5L20 10"/>',
    'rewind': '<polyline points="4 4 4 10 10 10"/><path d="M4.5 14.5A8 8 0 1 0 6 6.5L4 10"/>',
    'message-01': '<path d="M20 12a8 8 0 0 1-8 8H5l-2 2v-5a8 8 0 1 1 17-5Z"/>',
    'pencil': '<path d="M16.5 3.5a2.1 2.1 0 1 1 3 3L7 19l-4 1 1-4Z"/>',
    'review': '<rect x="4" y="3" width="16" height="18" rx="2"/><line x1="8" y1="8" x2="16" y2="8"/><line x1="8" y1="12" x2="16" y2="12"/><line x1="8" y1="16" x2="12" y2="16"/>',
    'sparkles': '<path d="M12 3l1.7 5.3L19 10l-5.3 1.7L12 17l-1.7-5.3L5 10l5.3-1.7Z"/>',
    'shrink': '<polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/>',
    'arrow-up-right-01': '<line x1="7" y1="17" x2="17" y2="7"/><polyline points="8 7 17 7 17 16"/>',
    'branch-up': '<path d="M15 20V5"/><polyline points="11 9 15 5 19 9"/><path d="M15 15c0-3-2.4-4.5-6-4.5H6"/><polyline points="8.5 8 6 10.5 8.5 13"/>',
    'eye': '<path d="M2 12s3.5-6.5 10-6.5S22 12 22 12s-3.5 6.5-10 6.5S2 12 2 12Z"/><circle cx="12" cy="12" r="3"/>',
    'maximize': '<polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" y1="3" x2="14" y2="10"/><line x1="3" y1="21" x2="10" y2="14"/>',
    'panel-right': '<rect x="3" y="4" width="18" height="16" rx="2"/><line x1="15" y1="4" x2="15" y2="20"/>',
    'download': '<path d="M12 3v12"/><polyline points="7 10 12 15 17 10"/><path d="M5 19h14"/>',
    'quote-open': '<path d="M10.5 11.5H7.2a2.6 2.6 0 0 1 2.6-2.6V6.4a5.2 5.2 0 0 0-5.3 5.1V17h6v-5.5Zm9 0h-3.3a2.6 2.6 0 0 1 2.6-2.6V6.4a5.2 5.2 0 0 0-5.3 5.1V17h6v-5.5Z" fill="currentColor" stroke="none"/>'
  };

  // Semantic color token + duotone backdrop layer for each conversation tool icon
  const TOOL_TONES = {
    'terminal': {
      tone: '--ti-terminal',
      fill: '<rect x="3" y="4" width="18" height="16" rx="3.5" fill="currentColor" stroke="none" opacity="0.18"/>'
    },
    'edit-02': {
      tone: '--ti-edit',
      fill: '<path d="M16.5 3.5a2.12 2.12 0 1 1 3 3L7 19l-4 1 1-4Z" fill="currentColor" stroke="none" opacity="0.22"/>'
    },
    'file-01': {
      tone: '--ti-write',
      fill: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z" fill="currentColor" stroke="none" opacity="0.18"/>'
    },
    'note-01': {
      tone: '--ti-read',
      fill: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z" fill="currentColor" stroke="none" opacity="0.18"/>'
    },
    'search-01': {
      tone: '--ti-search',
      fill: '<circle cx="11" cy="11" r="7" fill="currentColor" stroke="none" opacity="0.20"/>'
    },
    'folder-open': {
      tone: '--ti-folder',
      fill: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z" fill="currentColor" stroke="none" opacity="0.22"/>'
    },
    'code': {
      tone: '--ti-code',
      fill: '<rect x="2.5" y="4" width="19" height="16" rx="4" fill="currentColor" stroke="none" opacity="0.15"/>'
    },
    'globe': {
      tone: '--ti-web',
      fill: '<circle cx="12" cy="12" r="9" fill="currentColor" stroke="none" opacity="0.18"/>'
    },
    'list-checks': {
      tone: '--ti-todo',
      fill: '<rect x="3" y="4" width="18" height="16" rx="3.5" fill="currentColor" stroke="none" opacity="0.15"/>'
    },
    'puzzle': {
      tone: '--ti-mcp',
      fill: '<path d="M14 3a2 2 0 0 1 2 2v2h3a2 2 0 0 1 2 2v3h-2a2 2 0 0 0 0 4h2v3a2 2 0 0 1-2 2h-3v-2a2 2 0 0 0-4 0v2H9a2 2 0 0 1-2-2v-3H5a2 2 0 0 1 0-4h2V9a2 2 0 0 1 2-2h3V5a2 2 0 0 1 2-2Z" fill="currentColor" stroke="none" opacity="0.20"/>'
    },
    'user-multiple': {
      tone: '--ti-subagent',
      fill: '<circle cx="9" cy="8" r="3.5" fill="currentColor" stroke="none" opacity="0.24"/><circle cx="17" cy="9" r="2.5" fill="currentColor" stroke="none" opacity="0.20"/>'
    },
    'bulb': {
      tone: '--ti-bulb',
      fill: '<path d="M12 3a6 6 0 0 0-4 10.5c.7.6 1 1.4 1 2.2V16h6v-.3c0-.8.3-1.6 1-2.2A6 6 0 0 0 12 3Z" fill="currentColor" stroke="none" opacity="0.24"/>'
    },
    'wrench-01': {
      tone: '--ti-wrench',
      fill: '<circle cx="12" cy="12" r="9" fill="currentColor" stroke="none" opacity="0.14"/>'
    }
  };

  function iconHtml(name, cls) {
    const body = ICONS[name] || ICONS['wrench-01'];
    return '<span class="ico ' + (cls || '') + '"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">' + body + '</svg></span>';
  }

  function toolSvgHtml(name) {
    const stroke = ICONS[name] || ICONS['wrench-01'];
    const meta = TOOL_TONES[name] || TOOL_TONES['wrench-01'];
    return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">' + meta.fill + stroke + '</svg>';
  }

  function toolBadgeHtml(name, stateCls) {
    const iconKey = name || 'wrench-01';
    const meta = TOOL_TONES[iconKey] || TOOL_TONES['wrench-01'];
    const cls = stateCls ? (' ' + stateCls) : '';
    const style = stateCls === 'error' ? '' : (' style="--ti:var(' + meta.tone + ')"');
    return '<span class="tool-badge' + cls + '" data-icon-name="' + escapeAttr(iconKey) + '"' + style + '>' + toolSvgHtml(iconKey) + '</span>';
  }

  function toolGlyphHtml(name, stateCls) {
    const meta = TOOL_TONES[name] || TOOL_TONES['wrench-01'];
    const cls = stateCls ? (' ' + stateCls) : '';
    const style = stateCls === 'error' ? '' : (' style="--ti:var(' + meta.tone + ')"');
    return '<span class="tool-glyph' + cls + '"' + style + '>' + toolSvgHtml(name) + '</span>';
  }

  function fileIconHtml(iconStem) {
    if (!iconStem) return toolGlyphHtml('file-01', '');
    const mode = (state.theme && state.theme.isDark) ? 'dark' : 'light';
    return '<span class="file-ico"><img data-file-icon-stem="' + escapeAttr(iconStem) + '" src="pie-asset://file-icon/' + mode + '/' + encodeURIComponent(iconStem) + '" width="15" height="15" decoding="async" alt=""></span>';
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

  // MARK: - Sandboxed Visual Replies (Stage 8B, Persistent ID-Anchored Slots)

  const VISUAL_EXPLICIT_LANGS = new Set(['visual', 'preview', 'html-preview', 'pie-visual', 'widget']);
  const VISUAL_SUPPORTED_LANGS = new Set(['visual', 'preview', 'html-preview', 'pie-visual', 'widget', 'html', 'htm', 'svg']);
  const VISUAL_INNER_CSP = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; connect-src 'none';";

  function normalizeVisualLang(rawLang) {
    return String(rawLang || '').trim().split(/\s+/)[0].toLowerCase();
  }

  function isSupportedVisualLang(rawLang) {
    return VISUAL_SUPPORTED_LANGS.has(normalizeVisualLang(rawLang));
  }

  function visualBadgeLabel(rawLang) {
    const l = normalizeVisualLang(rawLang);
    if (l === 'svg') return 'SVG';
    if (l === 'html' || l === 'htm' || l === 'html-preview') return 'HTML';
    if (l === 'widget') return 'Widget';
    return 'Visual';
  }

  function defaultVisualMode(rawLang, code) {
    const l = normalizeVisualLang(rawLang);
    if (!VISUAL_SUPPORTED_LANGS.has(l)) return 'code';
    const trimmed = String(code || '').trim();
    if (!trimmed) return 'code';
    if (VISUAL_EXPLICIT_LANGS.has(l)) return 'preview';
    const lower = trimmed.toLowerCase();
    if (l === 'svg') return lower.includes('<svg') ? 'preview' : 'code';
    if (/<!doctype|<html|<style|<script|<svg|<canvas/.test(lower)) return 'preview';
    const tagMatches = lower.match(/<(?:div|section|main|article|header|footer|table|form|button|input|select|figure|h1|h2|h3|p|ul|ol|dl|nav|aside)(?=[\s>/]|$)/g);
    return (tagMatches && tagMatches.length >= 2) ? 'preview' : 'code';
  }

  function fnv1aHash(text) {
    const bytes = new TextEncoder().encode(String(text || ''));
    let h = 0x811c9dc5;
    for (let i = 0; i < bytes.length; i++) {
      h ^= bytes[i];
      h = Math.imul(h, 0x01000193) >>> 0;
    }
    return h.toString(16);
  }

  function currentVisualThemePayload() {
    const cs = getComputedStyle(document.documentElement);
    return {
      isDark: !!(state.theme && state.theme.isDark),
      vars: {
        '--pie-bg': cs.getPropertyValue('--bg').trim() || (state.theme.isDark ? '#171717' : '#ffffff'),
        '--pie-surface': cs.getPropertyValue('--surface').trim() || (state.theme.isDark ? '#1e1e1e' : '#f7f7f8'),
        '--pie-fg': cs.getPropertyValue('--fg').trim() || (state.theme.isDark ? 'rgba(255,255,255,0.90)' : 'rgba(0,0,0,0.88)'),
        '--pie-fg-2': cs.getPropertyValue('--fg-2').trim() || (state.theme.isDark ? 'rgba(255,255,255,0.58)' : 'rgba(0,0,0,0.56)'),
        '--pie-border': cs.getPropertyValue('--border').trim() || (state.theme.isDark ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.09)'),
        '--pie-accent': cs.getPropertyValue('--accent').trim() || (state.theme.isDark ? '#3b9eff' : '#007aff')
      }
    };
  }

  function buildSandboxedVisualDocument(code, rawLang, slotId) {
    const lang = normalizeVisualLang(rawLang);
    const trimmed = String(code || '').trim();
    const lower = trimmed.toLowerCase();
    const isFullDoc = lower.includes('<!doctype') || lower.includes('<html');
    const bodyHtml = (lang === 'svg' && !isFullDoc)
      ? '<div class="pie-svg-stage">' + trimmed + '</div>'
      : trimmed;
    const theme = currentVisualThemePayload();
    const escapedSlot = String(slotId || '').replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/[\r\n]/g, '');

    const headInjection =
      '<meta charset="utf-8">\n' +
      '<meta name="viewport" content="width=device-width, initial-scale=1">\n' +
      '<meta http-equiv="Content-Security-Policy" content="' + VISUAL_INNER_CSP + '">\n' +
      '<style id="pie-visual-host-style">\n' +
      ':root {\n' +
      '  color-scheme: ' + (theme.isDark ? 'dark' : 'light') + ';\n' +
      '  --pie-bg: ' + theme.vars['--pie-bg'] + ';\n' +
      '  --pie-surface: ' + theme.vars['--pie-surface'] + ';\n' +
      '  --pie-fg: ' + theme.vars['--pie-fg'] + ';\n' +
      '  --pie-fg-2: ' + theme.vars['--pie-fg-2'] + ';\n' +
      '  --pie-border: ' + theme.vars['--pie-border'] + ';\n' +
      '  --pie-accent: ' + theme.vars['--pie-accent'] + ';\n' +
      '}\n' +
      'html, body { margin: 0; padding: 0; background: var(--pie-bg); color: var(--pie-fg); font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", system-ui, sans-serif; -webkit-font-smoothing: ' + (theme.isDark ? 'antialiased' : 'auto') + '; }\n' +
      'body { padding: 14px 16px; overflow-x: auto; }\n' +
      '.pie-svg-stage { display: flex; align-items: center; justify-content: center; width: 100%; }\n' +
      '.pie-svg-stage svg { max-width: 100%; height: auto; }\n' +
      '</style>';

    const bridgeScript =
      '<script>\n(function(){\n' +
      "  var SLOT_ID = '" + escapedSlot + "';\n" +
      '  function postHeight() {\n' +
      '    var b = document.body, d = document.documentElement;\n' +
      '    if (!b || !d) return;\n' +
      '    var h = Math.ceil(Math.max(b.scrollHeight, b.offsetHeight, d.scrollHeight));\n' +
      '    if (isFinite(h) && h > 0) {\n' +
      "      try { window.parent.postMessage({ type: 'pie-visual-resize', slotId: SLOT_ID, height: h }, '*'); } catch (_) {}\n" +
      '    }\n' +
      '  }\n' +
      "  window.addEventListener('message', function(ev) {\n" +
      "    var data = ev && ev.data;\n" +
      "    if (!data || data.type !== 'pie-visual-theme') return;\n" +
      "    var root = document.documentElement;\n" +
      "    root.style.colorScheme = data.isDark ? 'dark' : 'light';\n" +
      '    if (data.vars) {\n' +
      '      Object.keys(data.vars).forEach(function(k) { root.style.setProperty(k, data.vars[k]); });\n' +
      '    }\n' +
      '  });\n' +
      "  if (typeof ResizeObserver !== 'undefined') {\n" +
      '    var ro = new ResizeObserver(function(){ postHeight(); });\n' +
      '    if (document.body) ro.observe(document.body);\n' +
      '    ro.observe(document.documentElement);\n' +
      '  }\n' +
      "  window.addEventListener('load', postHeight);\n" +
      '  setTimeout(postHeight, 30);\n' +
      '  setTimeout(postHeight, 180);\n' +
      '})();\n</' + 'script>';

    if (isFullDoc) {
      let doc = trimmed;
      const headRe = /<head\b[^>]*>/i;
      const htmlRe = /<html\b[^>]*>/i;
      if (headRe.test(doc)) {
        doc = doc.replace(headRe, (m) => m + '\n' + headInjection + '\n');
      } else if (htmlRe.test(doc)) {
        doc = doc.replace(htmlRe, (m) => m + '\n<head>\n' + headInjection + '\n</head>\n');
      } else {
        doc = headInjection + '\n' + doc;
      }
      if (/<\/body>/i.test(doc)) {
        doc = doc.replace(/<\/body>/i, '\n' + bridgeScript + '\n</body>');
      } else {
        doc += '\n' + bridgeScript;
      }
      return doc;
    }

    return '<!DOCTYPE html><html><head>\n' + headInjection + '\n</head><body>\n' + bodyHtml + '\n' + bridgeScript + '\n</body></html>';
  }

  function splitMarkdownVisualSegments(md, slotPrefix) {
    const lines = String(md || '').replace(/\r\n/g, '\n').split('\n');
    const segments = [];
    let mdBuf = [];
    let visualIdx = 0;
    let i = 0;

    function flushMd() {
      if (mdBuf.length) {
        const text = mdBuf.join('\n');
        if (text.trim()) segments.push({ kind: 'md', text });
        mdBuf = [];
      }
    }

    while (i < lines.length) {
      const line = lines[i];
      const trimmed = line.trim();
      const fenceMatch = trimmed.match(/^(`{3,}|~{3,})(.*)$/);
      if (fenceMatch) {
        const fenceCharCode = fenceMatch[1].charCodeAt(0);
        const fenceLen = fenceMatch[1].length;
        const lang = fenceMatch[2].trim();
        const isVisual = isSupportedVisualLang(lang);
        const startLine = i;
        const codeLines = [];
        let isClosed = false;
        i++;
        while (i < lines.length) {
          const ct = lines[i].trim();
          if (ct.length >= fenceLen && ct.charCodeAt(0) === fenceCharCode) {
            let allFence = true;
            for (let k = 1; k < ct.length; k++) {
              if (ct.charCodeAt(k) !== fenceCharCode) { allFence = false; break; }
            }
            if (allFence) {
              isClosed = true;
              i++;
              break;
            }
          }
          codeLines.push(lines[i]);
          i++;
        }
        if (isVisual) {
          flushMd();
          const code = codeLines.join('\n');
          const slotId = slotPrefix + '::v' + (visualIdx++);
          segments.push({
            kind: 'visual',
            slotId,
            lang,
            code,
            hash: fnv1aHash(lang + '\n' + code),
            defaultMode: defaultVisualMode(lang, code),
            isClosed
          });
        } else {
          for (let j = startLine; j < i; j++) mdBuf.push(lines[j]);
        }
        continue;
      }
      mdBuf.push(line);
      i++;
    }
    flushMd();
    return segments;
  }

  function visualMaxHeightFor(slotId) {
    if (state.visualExpanded.has(slotId)) {
      return Math.max(680, Math.floor((window.innerHeight || 800) * 0.78));
    }
    return 560;
  }

  function applyVisualIframeHeight(slot) {
    if (!slot || !slot.iframeEl) return;
    const raw = slot.height || 220;
    const maxH = visualMaxHeightFor(slot.slotId);
    const clamped = Math.max(96, Math.min(maxH, raw));
    slot.iframeEl.style.height = clamped + 'px';
  }

  function disposeVisualSlot(slotId) {
    const slot = state.visualSlots.get(slotId);
    if (!slot) return;
    if (slot.blobUrl) {
      try { URL.revokeObjectURL(slot.blobUrl); } catch (_) {}
    }
    state.visualSlots.delete(slotId);
    state.visualCodeStore.delete(slotId);
  }

  function disposeVisualSlotsIn(containerEl) {
    if (!containerEl || state.visualSlots.size === 0) return;
    const cards = containerEl.querySelectorAll('.visual-card[data-visual-slot-id]');
    for (const card of cards) {
      disposeVisualSlot(card.dataset.visualSlotId);
    }
  }

  function disposeAllVisualSlots() {
    for (const slot of state.visualSlots.values()) {
      if (slot.blobUrl) {
        try { URL.revokeObjectURL(slot.blobUrl); } catch (_) {}
      }
    }
    state.visualSlots.clear();
    state.visualCodeStore.clear();
  }

  function mountVisualIframeIntoCard(cardEl, seg, forceReload) {
    const slotId = seg.slotId;
    const previewPane = cardEl.querySelector(':scope > .visual-preview-pane');
    if (!previewPane) return;

    const existing = state.visualSlots.get(slotId);
    if (!forceReload && existing && existing.hash === seg.hash && existing.hostEl && existing.hostEl.parentElement === previewPane) {
      applyVisualIframeHeight(existing);
      return;
    }

    if (existing && existing.blobUrl) {
      try { URL.revokeObjectURL(existing.blobUrl); } catch (_) {}
    }

    const docHtml = buildSandboxedVisualDocument(seg.code, seg.lang, slotId);
    const blob = new Blob([docHtml], { type: 'text/html;charset=utf-8' });
    const blobUrl = URL.createObjectURL(blob);

    const hostEl = document.createElement('div');
    hostEl.className = 'visual-iframe-host';
    const iframeEl = document.createElement('iframe');
    iframeEl.className = 'visual-iframe';
    iframeEl.setAttribute('sandbox', 'allow-scripts');
    iframeEl.setAttribute('referrerpolicy', 'no-referrer');
    iframeEl.setAttribute('loading', 'lazy');
    iframeEl.setAttribute('title', visualBadgeLabel(seg.lang));
    iframeEl.src = blobUrl;
    hostEl.appendChild(iframeEl);

    previewPane.textContent = '';
    previewPane.appendChild(hostEl);

    const nextSlot = {
      slotId,
      hash: seg.hash,
      lang: seg.lang,
      code: seg.code,
      hostEl,
      iframeEl,
      blobUrl,
      height: (existing && !forceReload && existing.height) ? existing.height : 220
    };
    state.visualSlots.set(slotId, nextSlot);
    applyVisualIframeHeight(nextSlot);
  }

  function syncVisualCardLabels(cardEl, slotId, lang) {
    const isExpanded = state.visualExpanded.has(slotId);
    const badgeEl = cardEl.querySelector('.visual-card-badge-label');
    if (badgeEl) badgeEl.textContent = visualBadgeLabel(lang);
    const sandboxEl = cardEl.querySelector('.visual-card-sandbox');
    if (sandboxEl) sandboxEl.textContent = str('visualSandboxBadge', 'Sandboxed');
    const prevBtn = cardEl.querySelector('[data-action="visual-mode"][data-mode="preview"] span:last-child');
    if (prevBtn) prevBtn.textContent = str('visualPreview', 'Preview');
    const codeBtn = cardEl.querySelector('[data-action="visual-mode"][data-mode="code"] span:last-child');
    if (codeBtn) codeBtn.textContent = str('visualCode', 'Code');
    const reloadBtn = cardEl.querySelector('[data-action="visual-reload"]');
    if (reloadBtn) {
      const tip = str('visualReload', 'Reload preview');
      reloadBtn.dataset.tip = tip;
      reloadBtn.setAttribute('aria-label', tip);
    }
    const expandBtn = cardEl.querySelector('[data-action="visual-expand"]');
    if (expandBtn) {
      const tip = isExpanded ? str('visualCollapse', 'Reset height') : str('visualExpand', 'Expand preview');
      expandBtn.dataset.tip = tip;
      expandBtn.setAttribute('aria-label', tip);
    }
    const inspectorBtn = cardEl.querySelector('[data-action="visual-open-inspector"]');
    if (inspectorBtn) {
      const tip = str('visualOpenInInspector', 'Open in right panel');
      inspectorBtn.dataset.tip = tip;
      inspectorBtn.setAttribute('aria-label', tip);
    }
    const saveBtn = cardEl.querySelector('[data-action="visual-save"]');
    if (saveBtn) {
      const tip = str('visualSaveFile', 'Save as file…');
      saveBtn.dataset.tip = tip;
      saveBtn.setAttribute('aria-label', tip);
    }
    const copyBtn = cardEl.querySelector('[data-action="copy-visual-code"] span:last-child');
    if (copyBtn) copyBtn.textContent = str('copy', 'Copy');
    const streamLabel = cardEl.querySelector('.visual-streaming-text');
    if (streamLabel) streamLabel.textContent = str('visualStreaming', 'Generating visual preview…');
  }

  function updateVisualCardElement(cardEl, seg, isStreaming) {
    const slotId = seg.slotId;
    const canMountPreview = !isStreaming && seg.isClosed;
    const requestedMode = state.visualModeOverrides.get(slotId) || seg.defaultMode;
    const effectiveMode = canMountPreview ? requestedMode : 'code';

    state.visualCodeStore.set(slotId, seg.code);
    cardEl.dataset.visualSlotId = slotId;
    cardEl.dataset.visualHash = seg.hash;
    cardEl.dataset.visualLang = seg.lang;
    cardEl.classList.toggle('is-code-mode', effectiveMode !== 'preview');

    const prevSegBtn = cardEl.querySelector('[data-action="visual-mode"][data-mode="preview"]');
    const codeSegBtn = cardEl.querySelector('[data-action="visual-mode"][data-mode="code"]');
    if (prevSegBtn) {
      prevSegBtn.classList.toggle('active', effectiveMode === 'preview');
      prevSegBtn.disabled = !canMountPreview;
    }
    if (codeSegBtn) {
      codeSegBtn.classList.toggle('active', effectiveMode !== 'preview');
    }

    const bannerEl = cardEl.querySelector(':scope > .visual-streaming-banner');
    if (bannerEl) {
      bannerEl.style.display = (!canMountPreview && requestedMode === 'preview') ? 'flex' : 'none';
    }

    const codeEl = cardEl.querySelector(':scope > .visual-code-pane pre code');
    if (codeEl && cardEl._renderedCodeHash !== seg.hash) {
      cardEl._renderedCodeHash = seg.hash;
      const highlightLang = normalizeVisualLang(seg.lang) === 'svg' ? 'xml' : 'html';
      codeEl.innerHTML = highlightCode(seg.code, highlightLang);
    }

    syncVisualCardLabels(cardEl, slotId, seg.lang);

    if (canMountPreview && effectiveMode === 'preview') {
      mountVisualIframeIntoCard(cardEl, seg, false);
    }
  }

  function createVisualCardElement(seg, isStreaming) {
    const cardEl = document.createElement('div');
    cardEl.className = 'visual-card';
    cardEl.dataset.visualSlotId = seg.slotId;
    cardEl.innerHTML =
      '<div class="visual-card-head">' +
        '<span class="visual-card-badge">' + iconHtml('sparkles', 'ico-xs') + '<span class="visual-card-badge-label">' + escapeHtml(visualBadgeLabel(seg.lang)) + '</span></span>' +
        '<span class="visual-card-sandbox">' + escapeHtml(str('visualSandboxBadge', 'Sandboxed')) + '</span>' +
        '<span class="visual-card-spacer"></span>' +
        '<div class="visual-seg-control">' +
          '<button type="button" class="visual-seg-btn" data-action="visual-mode" data-mode="preview" data-slot-id="' + escapeAttr(seg.slotId) + '">' + iconHtml('eye', 'ico-xs') + '<span>' + escapeHtml(str('visualPreview', 'Preview')) + '</span></button>' +
          '<button type="button" class="visual-seg-btn" data-action="visual-mode" data-mode="code" data-slot-id="' + escapeAttr(seg.slotId) + '">' + iconHtml('code', 'ico-xs') + '<span>' + escapeHtml(str('visualCode', 'Code')) + '</span></button>' +
        '</div>' +
        '<div class="visual-card-actions">' +
          '<button type="button" class="visual-act-btn has-tip has-tip-end" data-action="visual-reload" data-slot-id="' + escapeAttr(seg.slotId) + '" data-tip="' + escapeAttr(str('visualReload', 'Reload preview')) + '">' + iconHtml('refresh', 'ico-xs') + '</button>' +
          '<button type="button" class="visual-act-btn has-tip has-tip-end" data-action="visual-expand" data-slot-id="' + escapeAttr(seg.slotId) + '" data-tip="' + escapeAttr(str('visualExpand', 'Expand preview')) + '">' + iconHtml('maximize', 'ico-xs') + '</button>' +
          '<button type="button" class="visual-act-btn has-tip has-tip-end" data-action="visual-open-inspector" data-slot-id="' + escapeAttr(seg.slotId) + '" data-tip="' + escapeAttr(str('visualOpenInInspector', 'Open in right panel')) + '">' + iconHtml('panel-right', 'ico-xs') + '</button>' +
          '<button type="button" class="visual-act-btn has-tip has-tip-end" data-action="visual-save" data-slot-id="' + escapeAttr(seg.slotId) + '" data-tip="' + escapeAttr(str('visualSaveFile', 'Save as file…')) + '">' + iconHtml('download', 'ico-xs') + '</button>' +
          '<button type="button" class="visual-act-btn code-copy-btn" data-action="copy-visual-code" data-slot-id="' + escapeAttr(seg.slotId) + '">' + iconHtml('copy-01', 'ico-xs') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>' +
        '</div>' +
      '</div>' +
      '<div class="visual-streaming-banner" style="display:none"><span class="spinner"></span><span class="visual-streaming-text">' + escapeHtml(str('visualStreaming', 'Generating visual preview…')) + '</span></div>' +
      '<div class="visual-preview-pane"></div>' +
      '<div class="visual-code-pane"><pre><code></code></pre></div>';
    updateVisualCardElement(cardEl, seg, isStreaming);
    return cardEl;
  }

  function syncBlockContent(blockEl, markdown, slotPrefix, isStreaming, allowVisualReplies) {
    const hasFence = allowVisualReplies && (markdown.indexOf('```') !== -1 || markdown.indexOf('~~~') !== -1);
    if (!hasFence) {
      disposeVisualSlotsIn(blockEl);
      blockEl._usesVisualSegs = false;
      blockEl.innerHTML = renderMarkdown(markdown);
      return;
    }

    const segments = splitMarkdownVisualSegments(markdown, slotPrefix);
    const hasVisual = segments.some(s => s.kind === 'visual');
    if (!hasVisual) {
      disposeVisualSlotsIn(blockEl);
      blockEl._usesVisualSegs = false;
      blockEl.innerHTML = renderMarkdown(markdown);
      return;
    }

    // Reconcile segment children WITHOUT detaching live `.visual-card` nodes so
    // mounted sandboxed iframes never reload or lose interactive widget state.
    if (!blockEl._usesVisualSegs) {
      disposeVisualSlotsIn(blockEl);
      blockEl.textContent = '';
      blockEl._usesVisualSegs = true;
    }

    const existingCards = new Map();
    for (const child of Array.from(blockEl.children)) {
      if (child.classList.contains('visual-card') && child.dataset.visualSlotId) {
        existingCards.set(child.dataset.visualSlotId, child);
      }
    }

    const activeSlotIds = new Set(segments.filter(s => s.kind === 'visual').map(s => s.slotId));
    for (const [sid, card] of existingCards.entries()) {
      if (!activeSlotIds.has(sid)) {
        disposeVisualSlot(sid);
        card.remove();
        existingCards.delete(sid);
      }
    }

    for (let idx = 0; idx < segments.length; idx++) {
      const seg = segments[idx];
      let cur = blockEl.children[idx];

      if (seg.kind === 'md') {
        if (cur && cur.classList.contains('md-seg')) {
          if (cur._rawMd !== seg.text) {
            cur._rawMd = seg.text;
            cur.innerHTML = renderMarkdown(seg.text);
          }
        } else {
          const segEl = document.createElement('div');
          segEl.className = 'md-seg';
          segEl._rawMd = seg.text;
          segEl.innerHTML = renderMarkdown(seg.text);
          blockEl.insertBefore(segEl, cur || null);
        }
      } else {
        const existingCard = existingCards.get(seg.slotId);
        if (existingCard) {
          if (cur !== existingCard) {
            // Remove intervening stale non-visual nodes so the live iframe card
            // stays rooted in the document without being moved/reloaded!
            while (cur && cur !== existingCard) {
              const next = cur.nextElementSibling;
              if (!cur.classList.contains('visual-card')) {
                cur.remove();
              } else {
                break;
              }
              cur = next;
            }
          }
          updateVisualCardElement(existingCard, seg, isStreaming);
        } else {
          const cardEl = createVisualCardElement(seg, isStreaming);
          blockEl.insertBefore(cardEl, cur || null);
        }
      }
    }

    while (blockEl.children.length > segments.length) {
      const last = blockEl.lastElementChild;
      if (last.classList.contains('visual-card') && last.dataset.visualSlotId) {
        disposeVisualSlot(last.dataset.visualSlotId);
      }
      last.remove();
    }
  }

  function syncVisualThemes() {
    if (state.visualSlots.size === 0) return;
    const theme = currentVisualThemePayload();
    for (const slot of state.visualSlots.values()) {
      try {
        slot.iframeEl?.contentWindow?.postMessage({
          type: 'pie-visual-theme',
          isDark: theme.isDark,
          vars: theme.vars
        }, '*');
      } catch (_) {}
    }
  }

  window.addEventListener('message', (ev) => {
    const data = ev && ev.data;
    if (!data || data.type !== 'pie-visual-resize' || typeof data.slotId !== 'string') return;
    const slot = state.visualSlots.get(data.slotId);
    if (!slot || !slot.iframeEl || ev.source !== slot.iframeEl.contentWindow) return;
    const nextH = Number(data.height);
    if (!isFinite(nextH) || nextH <= 0) return;
    if (Math.abs((slot.height || 0) - nextH) < 2) return;
    slot.height = nextH;
    applyVisualIframeHeight(slot);
    if (state.isPinned) scheduleFollowBottom();
  });

  // MARK: - Block-Frozen Markdown DOM Updater

  function syncMarkdownBlocks(container, blocks, slotScopeId) {
    const needed = blocks ? blocks.length : 0;
    const allowVisualReplies = !!slotScopeId;

    // Trim excess trailing blocks if count shrank
    while (container.children.length > needed) {
      disposeVisualSlotsIn(container.lastElementChild);
      container.removeChild(container.lastElementChild);
    }

    for (let i = 0; i < needed; i++) {
      const b = blocks[i];
      const key = b.id + ':' + (b.isStreaming ? 'live' : 's');
      const slotPrefix = allowVisualReplies ? (slotScopeId + '::b' + b.id) : '';
      let el = container.children[i];
      if (!el) {
        el = document.createElement('div');
        el.className = 'md-block' + (b.isStreaming ? ' is-streaming' : '');
        el._blockKey = key;
        el._rawMd = b.markdown;
        syncBlockContent(el, b.markdown, slotPrefix, !!b.isStreaming, allowVisualReplies);
        container.appendChild(el);
        continue;
      }
      // Settled block with identical key & markdown: ZERO DOM mutation!
      if (el._blockKey === key && el._rawMd === b.markdown) {
        continue;
      }
      const nextCls = 'md-block' + (b.isStreaming ? ' is-streaming' : '');
      if (el.className !== nextCls) el.className = nextCls;
      el._blockKey = key;
      el._rawMd = b.markdown;
      syncBlockContent(el, b.markdown, slotPrefix, !!b.isStreaming, allowVisualReplies);
    }
  }

  function seedMarkdownBlockCache(container, blocks) {
    if (!container || !blocks || !blocks.length) return;
    const count = Math.min(container.children.length, blocks.length);
    for (let i = 0; i < count; i++) {
      const el = container.children[i];
      const b = blocks[i];
      if (!el || !b) continue;
      el._blockKey = b.id + ':' + (b.isStreaming ? 'live' : 's');
      el._rawMd = b.markdown;
    }
  }

  function renderImagesHtml(images) {
    if (!images || !images.length) return '';
    let out = '<div class="img-strip">';
    for (const img of images) {
      if (!img || !img.url) continue;
      out += '<img class="img-thumb" src="' + escapeAttr(img.url) + '" decoding="async" alt="">';
    }
    out += '</div>';
    return out;
  }

  function resolveStepDiffAction(step) {
    if (!step) return null;
    if (step.deferredDiffAction) {
      const da = step.deferredDiffAction;
      if (da.kind === 'toolDiff' && da.itemId) {
        return { kind: 'toolDiff', itemId: da.itemId, nestedId: da.nestedId || null };
      }
      if (da.kind === 'stepReview') {
        return { kind: 'stepReview', stepId: step.id };
      }
    }
    if (step.opensToolDiff) {
      return { kind: 'toolDiff', itemId: step.id, nestedId: null };
    }
    if (step.kind === 'codemode') {
      const writeCalls = (step.nestedCalls || []).filter(c => c.opensToolDiff);
      const paths = (step.diffPaths && step.diffPaths.length)
        ? step.diffPaths
        : Array.from(new Set(writeCalls.map(c => c.filePath).filter(Boolean)));
      if (writeCalls.length === 1 && paths.length <= 1 && !(step.nestedOmitted > 0)) {
        return { kind: 'toolDiff', itemId: step.id, nestedId: writeCalls[0].id };
      }
      if (paths.length > 0) {
        return { kind: 'stepReview', stepId: step.id };
      }
      if (writeCalls.length > 0) {
        return { kind: 'toolDiff', itemId: step.id, nestedId: writeCalls[0].id };
      }
    }
    return null;
  }

  function resolveGroupDiffAction(g) {
    if (!g) return null;
    if (g.stepsDeferred) {
      const da = g.deferredDiffAction;
      if (!da) return null;
      if (da.kind === 'toolDiff' && da.itemId) {
        return { kind: 'toolDiff', itemId: da.itemId, nestedId: da.nestedId || null };
      }
      if (da.kind === 'groupReview') {
        return { kind: 'groupReview', groupId: g.groupId };
      }
      return null;
    }
    if (!g.steps || !g.steps.length) return null;
    if (g.steps.length === 1) {
      return resolveStepDiffAction(g.steps[0]);
    }
    const actions = g.steps.map(resolveStepDiffAction).filter(Boolean);
    if (actions.length === 1 && actions[0].kind === 'toolDiff') {
      return actions[0];
    }
    const allPaths = collectGroupDiffPaths(g);
    if (allPaths.length > 0) {
      return { kind: 'groupReview', groupId: g.groupId };
    }
    return actions.length ? actions[0] : null;
  }

  function collectStepDiffPaths(step) {
    if (!step) return [];
    if (step.diffPaths && step.diffPaths.length) return step.diffPaths.slice();
    const out = [];
    const seen = new Set();
    if (step.opensToolDiff && step.filePath) {
      seen.add(step.filePath);
      out.push(step.filePath);
    }
    for (const c of (step.nestedCalls || [])) {
      if (c.opensToolDiff && c.filePath && !seen.has(c.filePath)) {
        seen.add(c.filePath);
        out.push(c.filePath);
      }
    }
    return out;
  }

  function collectGroupDiffPaths(g) {
    if (g && g.stepsDeferred && g.deferredDiffPaths && g.deferredDiffPaths.length) {
      return g.deferredDiffPaths.slice();
    }
    const out = [];
    const seen = new Set();
    for (const s of (g?.steps || [])) {
      for (const p of collectStepDiffPaths(s)) {
        if (!seen.has(p)) {
          seen.add(p);
          out.push(p);
        }
      }
    }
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
    if (diffAction && (diffAction.kind === 'stepReview' || diffAction.kind === 'groupReview')) {
      const tip = escapeAttr(str('reviewToolDiffHelp', "Review this tool's diff"));
      return '<span class="diff-stat diff-stat-btn has-tip has-tip-end" role="button" tabindex="0" data-action="open-step-review"' +
        (diffAction.stepId ? ' data-step-id="' + escapeAttr(diffAction.stepId) + '"' : '') +
        (diffAction.groupId ? ' data-group-id="' + escapeAttr(diffAction.groupId) + '"' : '') +
        ' data-tip="' + tip + '" aria-label="' + tip + '">' + inner + '</span>';
    }
    return '<span class="diff-stat">' + inner + '</span>';
  }

  // MARK: - Row Renderers

  function rowHasLiveTimer(row) {
    if (!row) return false;
    if (row.kind === 'thinkingIndicator') {
      return !!(row.thinkingStartedMs && row.thinkingStartedMs > 0);
    }
    if (row.kind === 'activityGroup') {
      return !!(row.activityGroup && row.activityGroup.isActive && row.activityGroup.liveStartMs > 0);
    }
    return false;
  }

  function updateRowTimerMembership(wrapper, row) {
    if (rowHasLiveTimer(row)) {
      state.timerRows.add(wrapper);
    } else {
      state.timerRows.delete(wrapper);
    }
  }

  function renderRowInto(wrapper, row) {
    wrapper.dataset.rowId = row.id;
    wrapper.dataset.rowKind = row.kind;
    wrapper.dataset.scrollTargets = (row.scrollTargets || []).join(' ');
    wrapper.style.marginBottom = (row.bottomGap != null ? row.bottomGap : state.theme.rowSpacing) + 'px';
    updateRowTimerMembership(wrapper, row);

    // Fast path for streaming assistant prose: update ONLY changed blocks in-place!
    if (row.kind === 'assistantProse' && wrapper._proseContainer && row.assistantProse) {
      const p = row.assistantProse;
      wrapper.dataset.messageId = p.itemId;
      wrapper.dataset.role = 'assistant';
      syncMarkdownBlocks(wrapper._proseContainer, p.blocks, row.id || p.itemId);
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
        disposeVisualSlotsIn(wrapper);
        wrapper.innerHTML = '';
        const prose = document.createElement('div');
        prose.className = 'assistant-prose';
        syncMarkdownBlocks(prose, p.blocks, row.id || p.itemId);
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
            toolBadgeHtml('bulb', 'active') +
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

  function renderUserContextDetailHtml(ctx) {
    const md = (ctx && ctx.detailMarkdown) || '';
    if (!md) return '';
    return '<div class="user-ctx-detail"><div class="md-block">' + renderMarkdown(md) + '</div></div>';
  }

  function renderUserContextPillsHtml(itemId, contexts) {
    if (!contexts || !contexts.length) return '';
    let out = '<div class="user-ctx-list">';
    for (const ctx of contexts) {
      const ctxKey = itemId + '::' + ctx.id;
      const isOpen = state.expandedUserContexts.has(ctxKey);
      const isQuoteStyle = ctx.kind === 'quote' || ctx.kind === 'annotations' || ctx.kind === 'browserContext';
      const pillCls = 'user-ctx-pill' + (isQuoteStyle ? ' is-quote' : '');
      const toggleLabel = isOpen ? str('hideContext', 'Show less') : str('showContext', 'Show');

      let summaryHtml = '';
      if (ctx.prefixText) {
        summaryHtml += '<span class="user-ctx-prefix">' + escapeHtml(ctx.prefixText) + '</span>';
      }
      if (ctx.quotedText && ctx.quotedText !== ctx.prefixText) {
        if (ctx.prefixText) {
          summaryHtml += ctx.wrapInQuotes ? ' ' : '<span class="user-ctx-sep">·</span>';
        }
        const renderedQuote = ctx.wrapInQuotes ? ('“' + ctx.quotedText + '”') : ctx.quotedText;
        summaryHtml += '<span class="user-ctx-quote">' + escapeHtml(renderedQuote) + '</span>';
      }

      out +=
        '<div class="user-ctx-item" data-ctx-id="' + escapeAttr(ctx.id) + '">' +
          '<button class="' + pillCls + '" data-action="toggle-user-context" data-item-id="' + escapeAttr(itemId) + '" data-ctx-id="' + escapeAttr(ctx.id) + '" aria-expanded="' + (isOpen ? 'true' : 'false') + '">' +
            '<span class="user-ctx-ico">' + iconHtml(ctx.icon || 'quote-open', 'ico-sm') + '</span>' +
            '<span class="user-ctx-summary">' + summaryHtml + '</span>' +
            '<span class="user-ctx-toggle">' + escapeHtml(toggleLabel) + '</span>' +
          '</button>' +
          '<div class="pie-collapse' + (isOpen ? ' open' : '') + '" data-collapse-kind="user-context">' +
            '<div class="pie-collapse-inner">' + (isOpen ? renderUserContextDetailHtml(ctx) : '') + '</div>' +
          '</div>' +
        '</div>';
    }
    out += '</div>';
    return out;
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
    if (p.contexts && p.contexts.length) {
      html += renderUserContextPillsHtml(p.itemId, p.contexts);
    }
    if (bodyText) {
      html += '<div class="user-text-body">' + escapeHtml(bodyText) + '</div>';
    }
    if (p.previewText) {
      html += '<button class="user-toggle-btn" data-action="toggle-user-full" data-item-id="' + escapeAttr(p.itemId) + '">' +
        escapeHtml(isExpanded ? str('showLess', 'Show less') : str('showMore', 'Show full message')) + '</button>';
    }
    html += renderImagesHtml(p.images);
    html += '</div>';

    html += '<div class="user-actions">';
    if (p.branchNav && p.branchNav.totalCount > 1) {
      const bn = p.branchNav;
      const prevId = bn.previousLeafId || '';
      const nextId = bn.nextLeafId || '';
      html += '<span class="user-branch-nav">' +
        '<button type="button" class="branch-nav-btn' + (prevId ? ' has-tip' : '') + '"' +
          (prevId ? ' data-action="switch-user-branch" data-leaf-id="' + escapeAttr(prevId) + '" data-tip="' + escapeAttr(str('previousBranch', 'Previous branch')) + '"' : ' disabled') + '>' +
          iconHtml('chevron-left', 'ico-xs') + '</button>' +
        '<span class="branch-nav-count">' + escapeHtml(String(bn.currentIndex) + '/' + String(bn.totalCount)) + '</span>' +
        '<button type="button" class="branch-nav-btn' + (nextId ? ' has-tip' : '') + '"' +
          (nextId ? ' data-action="switch-user-branch" data-leaf-id="' + escapeAttr(nextId) + '" data-tip="' + escapeAttr(str('nextBranch', 'Next branch')) + '"' : ' disabled') + '>' +
          iconHtml('chevron-right', 'ico-xs') + '</button>' +
      '</span>';
    }
    if (p.timestampText) html += '<span>' + escapeHtml(p.timestampText) + '</span>';
    html += '<button class="icon-btn has-tip" data-action="copy-user" data-item-id="' + escapeAttr(p.itemId) + '" data-tip="' + escapeAttr(str('copyMessage', 'Copy this message')) + '">' + iconHtml('copy-01', 'ico-sm') + '</button>';
    if (p.checkpointId && !state.theme.isReadOnly) {
      html += '<button class="icon-btn has-tip" data-action="restore-checkpoint" data-checkpoint-id="' + escapeAttr(p.checkpointId) + '" data-tip="' + escapeAttr(str('restoreFiles', 'Restore files to before this turn')) + '">' + iconHtml('rewind', 'ico-sm') + '</button>';
    }
    if (p.forkEntryId && !state.theme.isReadOnly) {
      html += '<button class="icon-btn has-tip" data-action="resend-user" data-item-id="' + escapeAttr(p.itemId) + '" data-entry-id="' + escapeAttr(p.forkEntryId) + '" data-tip="' + escapeAttr(str('resendMessage', 'Resend this message')) + '">' + iconHtml('refresh', 'ico-sm') + '</button>';
      html += '<button class="icon-btn has-tip" data-action="edit-user" data-item-id="' + escapeAttr(p.itemId) + '" data-entry-id="' + escapeAttr(p.forkEntryId) + '" data-tip="' + escapeAttr(str('editMessage', 'Edit and resend')) + '">' + iconHtml('pencil', 'ico-sm') + '</button>';
    }
    html += '</div></div>';
    wrapper.innerHTML = html;
  }

  function staggerAttr(stagger, index) {
    if (!stagger) return '';
    return ' style="--stagger-delay:' + (Math.min(index, 7) * 16) + 'ms"';
  }

  function syncPinnedAfterLayoutChange() {
    const maxY = maxScrollY();
    const dist = distanceFromBottom();
    if (maxY <= UNPIN_DISTANCE || dist <= REPIN_DISTANCE) {
      state.isPinned = true;
    } else if (state.isPinned && dist > UNPIN_DISTANCE) {
      state.isPinned = false;
    }
    reportPinnedIfChanged();
    scheduleDomWindowing();
  }

  function animateCollapseToggle(collapseEl, chevronEl, nextOpen, buildInnerHtml, opts) {
    if (!collapseEl) return false;
    const inner = collapseEl.querySelector(':scope > .pie-collapse-inner');
    if (!inner) return false;

    // Fast no-op when collapsing a panel that is already closed and empty:
    // avoids a wasted forced synchronous layout (`offsetHeight`) + 260ms timer.
    if (!nextOpen && !collapseEl.classList.contains('open') && inner.childElementCount === 0 && !inner.textContent) {
      collapseEl.classList.remove('is-animating', 'pie-fast-reveal');
      if (chevronEl) chevronEl.classList.remove('open');
      if (opts && opts.ariaToggleEl) opts.ariaToggleEl.setAttribute('aria-expanded', 'false');
      if (opts && opts.onCollapsed) opts.onCollapsed();
      return false;
    }

    const token = (collapseEl._animToken || 0) + 1;
    collapseEl._animToken = token;
    const instant = !!(state.theme.reduceMotion || (opts && opts.instant));

    if (chevronEl) chevronEl.classList.toggle('open', !!nextOpen);
    if (opts && opts.ariaToggleEl) {
      opts.ariaToggleEl.setAttribute('aria-expanded', nextOpen ? 'true' : 'false');
    }

    if (nextOpen) {
      const preferFast = !instant && !!( (opts && opts.fastReveal) || state.rows.length > 80 );
      const html = buildInnerHtml ? buildInnerHtml(!instant && !preferFast) : '';
      const useFastReveal = !instant && (preferFast || html.length > 5500);
      inner.innerHTML = html;
      if (opts && opts.onRendered) opts.onRendered(inner);

      const clearStagger = () => {
        for (const el of inner.querySelectorAll('.pie-stagger')) {
          el.classList.remove('pie-stagger');
        }
      };

      if (instant) {
        clearStagger();
        collapseEl.classList.remove('is-animating', 'pie-fast-reveal');
        collapseEl.classList.add('open');
        syncPinnedAfterLayoutChange();
      } else if (useFastReveal) {
        clearStagger();
        collapseEl.classList.remove('is-animating');
        collapseEl.classList.add('pie-fast-reveal', 'open');
        setTimeout(() => {
          if (collapseEl._animToken !== token) return;
          collapseEl.classList.remove('pie-fast-reveal');
          syncPinnedAfterLayoutChange();
        }, 150);
      } else {
        collapseEl.classList.remove('pie-fast-reveal');
        collapseEl.classList.add('is-animating');
        collapseEl.classList.remove('open');
        void collapseEl.offsetHeight;
        collapseEl.classList.add('open');
        let settled = false;
        const finishOpen = () => {
          if (settled || collapseEl._animToken !== token) return;
          settled = true;
          collapseEl.classList.remove('is-animating');
          syncPinnedAfterLayoutChange();
        };
        const onOpenEnd = (ev) => {
          if (ev.target !== collapseEl || ev.propertyName !== 'grid-template-rows') return;
          collapseEl.removeEventListener('transitionend', onOpenEnd);
          finishOpen();
        };
        collapseEl.addEventListener('transitionend', onOpenEnd);
        setTimeout(finishOpen, 220);
        // Remove `.pie-stagger` once initial stagger fade-ins complete so future
        // streaming DOM updates inside `.group-steps` never replay `pie-fade-in`.
        setTimeout(() => {
          if (collapseEl._animToken !== token) return;
          clearStagger();
        }, 360);
      }
    } else {
      const fastCollapse = instant
        || state.rows.length > 80
        || (opts && opts.fastReveal)
        || collapseEl.offsetHeight > 420;
      if (fastCollapse) {
        collapseEl.classList.remove('is-animating', 'pie-fast-reveal');
        collapseEl.classList.remove('open');
        inner.textContent = '';
        if (opts && opts.onCollapsed) opts.onCollapsed();
        syncPinnedAfterLayoutChange();
      } else {
        collapseEl.classList.remove('pie-fast-reveal');
        collapseEl.classList.add('is-animating');
        void collapseEl.offsetHeight;
        collapseEl.classList.remove('open');
        let cleaned = false;
        const finish = () => {
          if (cleaned || collapseEl._animToken !== token) return;
          cleaned = true;
          collapseEl.classList.remove('is-animating');
          if (!collapseEl.classList.contains('open')) {
            inner.textContent = '';
          }
          if (opts && opts.onCollapsed) opts.onCollapsed();
          syncPinnedAfterLayoutChange();
        };
        const onEnd = (ev) => {
          if (ev.target !== collapseEl || ev.propertyName !== 'grid-template-rows') return;
          collapseEl.removeEventListener('transitionend', onEnd);
          finish();
        };
        collapseEl.addEventListener('transitionend', onEnd);
        setTimeout(finish, 220);
      }
    }
    return true;
  }

  function groupHasDirectToolDetail(g) {
    if (g.headerStyle === 'turnSummary') return false;
    return !g.singleAction && g.steps && g.steps.length === 1 && g.steps[0].kind === 'tool' && !g.steps[0].subagentId;
  }

  function groupHasDirectCodemodeDetail(g) {
    if (g.headerStyle === 'turnSummary') return false;
    return !g.singleAction && g.steps && g.steps.length === 1 && g.steps[0].kind === 'codemode';
  }

  function groupHasDirectCodemodeSubtitle(g) {
    if (!groupHasDirectCodemodeDetail(g)) return false;
    const s = g.steps[0];
    return !(s.nestedCalls && s.nestedCalls.length) && !(s.nestedOmitted > 0);
  }

  function groupHasDirectThinkingDetail(g) {
    return !g.singleAction && g.steps && g.steps.length === 1 && g.steps[0].kind === 'thinking';
  }

  function isStepOpenByDefault(step) {
    if (!step) return false;
    if (step.kind === 'thinking') {
      return state.theme.thinkingDisplayMode === 'expanded' || !!step.isStreaming;
    }
    return false;
  }

  function findStepInGroup(group, sid) {
    if (!group || !group.steps) return null;
    for (const s of group.steps) {
      if (s.id === sid) return s;
      if (s.subSteps && s.subSteps.length) {
        for (const child of s.subSteps) {
          if (child.id === sid) return child;
        }
      }
    }
    return null;
  }

  function replaceStepInGroup(group, nextStep) {
    if (!group || !group.steps || !nextStep) return false;
    for (let i = 0; i < group.steps.length; i++) {
      if (group.steps[i].id === nextStep.id) {
        group.steps[i] = nextStep;
        return true;
      }
      const subs = group.steps[i].subSteps;
      if (subs && subs.length) {
        for (let j = 0; j < subs.length; j++) {
          if (subs[j].id === nextStep.id) {
            subs[j] = nextStep;
            return true;
          }
        }
      }
    }
    return false;
  }

  function stepHasInlineBody(step) {
    if (!step) return false;
    if (step.detailDeferred) return step.hasExpandableBody !== false;
    if (step.kind === 'subGroup') return !!(step.subSteps && step.subSteps.length);
    if (step.kind === 'thinking' || step.kind === 'commentary') return !!(step.thinkingBlocks && step.thinkingBlocks.length);
    if (step.kind === 'codemode') {
      const cm = step.codemode;
      return !!((cm && cm.code) || (step.nestedCalls && step.nestedCalls.length) || step.nestedOmitted > 0 || codemodeHasOutput(cm) || (step.images && step.images.length));
    }
    return !!(step.toolDetail || (step.images && step.images.length));
  }

  function renderStepBodyHtml(step, stagger) {
    if (!step) return '';
    if (step.kind === 'subGroup') return renderSubGroupBodyInnerHtml(step, stagger);
    if (step.kind === 'codemode') return renderCodemodeBodyInnerHtml(step, stagger);
    if (step.kind === 'thinking') return renderThinkingBodyInnerHtml(step);
    return renderToolBodyInnerHtml(step, false);
  }

  function groupHasExpandableBody(g, isSingleDirect) {
    if (isSingleDirect) return false;
    if (g.stepsDeferred) return !!g.hasExpandableBody;
    if (groupHasDirectToolDetail(g) || groupHasDirectCodemodeDetail(g) || groupHasDirectThinkingDetail(g)) return stepHasInlineBody(g.steps[0]);
    return !!(g.steps && g.steps.length > 0);
  }

  function renderGroupHeaderInnerHtml(g, expanded, isSingleDirect) {
    const canExpand = groupHasExpandableBody(g, isSingleDirect);
    const isTurnSummary = g.headerStyle === 'turnSummary';
    const isDirect = !isTurnSummary && (isSingleDirect || (g.stepsDeferred ? !!g.isDirectStyle : (groupHasDirectToolDetail(g) || groupHasDirectCodemodeSubtitle(g))));
    let html = '';
    if (!isTurnSummary) {
      html += toolBadgeHtml(g.icon, g.isActive ? 'active' : (g.failedCount > 0 ? 'error' : ''));
    }
    html += '<span class="group-title' + (g.isActive ? ' shimmer-text' : '') + '">' + escapeHtml(g.title) + '</span>';
    if (g.subtitle) {
      html += '<span class="group-subtitle' + (isDirect ? ' code' : '') + '">' + (isDirect ? '' : '· ') + escapeHtml(g.subtitle) + '</span>';
    }
    if (!isTurnSummary) {
      if (g.isActive && g.liveStartMs) {
        const elapsed = formatCompactDuration((Date.now() - g.liveStartMs) / 1000);
        html += '<span class="group-dur live-timer" data-start-ms="' + g.liveStartMs + '">' + escapeHtml(elapsed) + '</span>';
      } else if (g.settledDurationText) {
        html += '<span class="group-dur">' + escapeHtml(g.settledDurationText) + '</span>';
      }
    }
    if (canExpand) {
      html += '<span class="group-chevron' + (expanded ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
    }
    if (!isTurnSummary && g.failedCount > 0) {
      const failText = str('failedCountFormat', '%d failed').replace('%d', String(g.failedCount));
      html += '<span class="fail-pill">' + iconHtml('cancel-circle', 'ico-xs') + '<span>' + escapeHtml(failText) + '</span></span>';
    }
    html += '<span class="group-spacer"></span>';
    if (!isTurnSummary) {
      html += renderDiffStatHtml(g.additions, g.deletions, resolveGroupDiffAction(g));
    }
    return html;
  }

  function patchGroupHeader(headerEl, g, expanded, isSingleDirect) {
    const canExpand = groupHasExpandableBody(g, isSingleDirect);
    const isTurnSummary = g.headerStyle === 'turnSummary';
    const isDirect = !isTurnSummary && (isSingleDirect || (g.stepsDeferred ? !!g.isDirectStyle : (groupHasDirectToolDetail(g) || groupHasDirectCodemodeSubtitle(g))));
    const titleEl = headerEl.querySelector(':scope > .group-title');
    if (!titleEl) {
      headerEl.innerHTML = renderGroupHeaderInnerHtml(g, expanded, isSingleDirect);
      headerEl._lastDiffHtml = isTurnSummary ? '' : renderDiffStatHtml(g.additions, g.deletions, resolveGroupDiffAction(g));
      return;
    }

    let badgeEl = headerEl.querySelector(':scope > .tool-badge');
    if (!isTurnSummary) {
      const iconKey = g.icon || 'wrench-01';
      const badgeState = g.isActive ? 'active' : (g.failedCount > 0 ? 'error' : '');
      const meta = TOOL_TONES[iconKey] || TOOL_TONES['wrench-01'];
      if (!badgeEl) {
        badgeEl = document.createElement('span');
        headerEl.insertBefore(badgeEl, titleEl);
      }
      const nextBadgeCls = 'tool-badge' + (badgeState ? ' ' + badgeState : '');
      if (badgeEl.className !== nextBadgeCls) badgeEl.className = nextBadgeCls;
      if (badgeState === 'error') {
        badgeEl.style.removeProperty('--ti');
      } else {
        const nextTi = 'var(' + meta.tone + ')';
        if (badgeEl.style.getPropertyValue('--ti') !== nextTi) {
          badgeEl.style.setProperty('--ti', nextTi);
        }
      }
      if (badgeEl.dataset.iconName !== iconKey) {
        badgeEl.dataset.iconName = iconKey;
        badgeEl.innerHTML = toolSvgHtml(iconKey);
      }
    } else if (badgeEl) {
      badgeEl.remove();
    }

    titleEl.classList.toggle('shimmer-text', !!g.isActive);
    const nextTitle = g.title || '';
    if (titleEl.textContent !== nextTitle) titleEl.textContent = nextTitle;

    let cursor = titleEl;

    let subEl = headerEl.querySelector(':scope > .group-subtitle');
    if (g.subtitle) {
      const subText = (isDirect ? '' : '· ') + g.subtitle;
      if (!subEl) {
        subEl = document.createElement('span');
        subEl.className = 'group-subtitle';
        cursor.insertAdjacentElement('afterend', subEl);
      }
      subEl.classList.toggle('code', !!isDirect);
      if (subEl.textContent !== subText) subEl.textContent = subText;
      cursor = subEl;
    } else if (subEl) {
      subEl.remove();
    }

    let durEl = headerEl.querySelector(':scope > .group-dur');
    if (!isTurnSummary && g.isActive && g.liveStartMs) {
      const startMsStr = String(g.liveStartMs);
      const elapsed = formatCompactDuration((Date.now() - g.liveStartMs) / 1000);
      if (!durEl) {
        durEl = document.createElement('span');
        durEl.className = 'group-dur live-timer';
        cursor.insertAdjacentElement('afterend', durEl);
      }
      durEl.classList.add('live-timer');
      if (durEl.dataset.startMs !== startMsStr) durEl.dataset.startMs = startMsStr;
      if (durEl.textContent !== elapsed) durEl.textContent = elapsed;
      cursor = durEl;
    } else if (!isTurnSummary && g.settledDurationText) {
      if (!durEl) {
        durEl = document.createElement('span');
        durEl.className = 'group-dur';
        cursor.insertAdjacentElement('afterend', durEl);
      }
      durEl.classList.remove('live-timer');
      delete durEl.dataset.startMs;
      if (durEl.textContent !== g.settledDurationText) durEl.textContent = g.settledDurationText;
      cursor = durEl;
    } else if (durEl) {
      durEl.remove();
    }

    let chevEl = headerEl.querySelector(':scope > .group-chevron');
    if (canExpand) {
      if (!chevEl) {
        chevEl = document.createElement('span');
        chevEl.className = 'group-chevron';
        chevEl.innerHTML = iconHtml('chevron-right', 'ico-xs');
        cursor.insertAdjacentElement('afterend', chevEl);
      }
      chevEl.classList.toggle('open', !!expanded);
      cursor = chevEl;
    } else if (chevEl) {
      chevEl.remove();
    }

    let failEl = headerEl.querySelector(':scope > .fail-pill');
    if (!isTurnSummary && g.failedCount > 0) {
      const failText = str('failedCountFormat', '%d failed').replace('%d', String(g.failedCount));
      if (!failEl) {
        failEl = document.createElement('span');
        failEl.className = 'fail-pill';
        failEl.innerHTML = iconHtml('cancel-circle', 'ico-xs') + '<span></span>';
        cursor.insertAdjacentElement('afterend', failEl);
      }
      const failTextEl = failEl.querySelector(':scope > span:last-child');
      if (failTextEl && failTextEl.textContent !== failText) failTextEl.textContent = failText;
      cursor = failEl;
    } else if (failEl) {
      failEl.remove();
    }

    let spacerEl = headerEl.querySelector(':scope > .group-spacer');
    if (!spacerEl) {
      spacerEl = document.createElement('span');
      spacerEl.className = 'group-spacer';
      cursor.insertAdjacentElement('afterend', spacerEl);
    }

    const nextDiffHtml = isTurnSummary ? '' : renderDiffStatHtml(g.additions, g.deletions, resolveGroupDiffAction(g));
    const existingDiff = headerEl.querySelector(':scope > .diff-stat');
    if (!nextDiffHtml) {
      if (existingDiff) existingDiff.remove();
      headerEl._lastDiffHtml = '';
    } else if (!existingDiff || headerEl._lastDiffHtml !== nextDiffHtml) {
      const tmp = document.createElement('div');
      tmp.innerHTML = nextDiffHtml;
      if (tmp.firstElementChild) {
        if (existingDiff) {
          headerEl.replaceChild(tmp.firstElementChild, existingDiff);
        } else {
          headerEl.appendChild(tmp.firstElementChild);
        }
      }
      headerEl._lastDiffHtml = nextDiffHtml;
    }
  }

  function renderLivePreviewInnerHtml(g) {
    if (!g.liveThinkingPreviewBlocks || !g.liveThinkingPreviewBlocks.length) return '';
    let html = '<div class="live-thought-preview">';
    for (const b of g.liveThinkingPreviewBlocks) {
      html += '<div class="md-block' + (b.isStreaming ? ' is-streaming' : '') + '">' + renderMarkdown(b.markdown) + '</div>';
    }
    html += '</div>';
    return html;
  }

  function stableStringify(val) {
    if (val === null || val === undefined) return 'null';
    const t = typeof val;
    if (t !== 'object') return JSON.stringify(val);
    if (Array.isArray(val)) {
      let out = '[';
      for (let i = 0; i < val.length; i++) {
        if (i > 0) out += ',';
        out += stableStringify(val[i]);
      }
      return out + ']';
    }
    const keys = Object.keys(val).sort();
    let out = '{';
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (val[k] === undefined) continue;
      if (out.length > 1) out += ',';
      out += JSON.stringify(k) + ':' + stableStringify(val[k]);
    }
    return out + '}';
  }

  function stepPayloadSig(step) {
    try {
      return stableStringify(step);
    } catch (_) {
      return '';
    }
  }

  function seedStepElementDom(stepEl, step) {
    if (!stepEl || !step) return;
    if (step.kind === 'thinking') {
      const bodyEl = stepEl.querySelector(':scope > .pie-collapse[data-collapse-kind="step-body"] > .pie-collapse-inner > .step-rail > .thinking-body');
      if (bodyEl) seedMarkdownBlockCache(bodyEl, step.thinkingBlocks || []);
      return;
    }
    if (step.kind === 'commentary') {
      seedMarkdownBlockCache(stepEl, step.thinkingBlocks || []);
      return;
    }
    stepEl._payloadSig = stepPayloadSig(step);
  }

  function seedStepBodyContainer(innerEl, step) {
    if (!innerEl || !step || step.kind !== 'thinking') return;
    const bodyEl = innerEl.querySelector(':scope > .step-rail > .thinking-body');
    if (bodyEl) seedMarkdownBlockCache(bodyEl, step.thinkingBlocks || []);
  }

  function seedLivePreviewContainer(innerEl, g) {
    if (!innerEl || !g || !g.liveThinkingPreviewBlocks || !g.liveThinkingPreviewBlocks.length) return;
    const box = innerEl.querySelector(':scope > .live-thought-preview');
    if (box) seedMarkdownBlockCache(box, g.liveThinkingPreviewBlocks);
  }

  function seedGroupStepsContainer(stepsInner, g) {
    if (!stepsInner || !g) return;
    if (groupHasDirectThinkingDetail(g)) {
      const bodyEl = stepsInner.querySelector(':scope > .step-rail > .thinking-body');
      if (bodyEl) seedMarkdownBlockCache(bodyEl, g.steps[0].thinkingBlocks || []);
      return;
    }
    const listEl = stepsInner.querySelector(':scope > .group-steps');
    if (!listEl || !g.steps) return;
    const byId = new Map();
    for (const s of g.steps) {
      if (s && s.id) byId.set(s.id, s);
    }
    for (const child of Array.from(listEl.children)) {
      const sid = child.dataset ? child.dataset.stepRow : null;
      const step = sid ? byId.get(sid) : null;
      if (step) seedStepElementDom(child, step);
    }
  }

  function seedActivityGroupDom(wrapper, g) {
    if (!wrapper || !g) return;
    const headerEl = wrapper.querySelector(':scope > .group-wrap > .group-header');
    if (headerEl) {
      const isTurnSummary = g.headerStyle === 'turnSummary';
      headerEl._lastDiffHtml = isTurnSummary ? '' : renderDiffStatHtml(g.additions, g.deletions, resolveGroupDiffAction(g));
    }
    const previewInner = wrapper.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="live-preview"] > .pie-collapse-inner');
    if (previewInner) seedLivePreviewContainer(previewInner, g);
    const stepsInner = wrapper.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="group-steps"] > .pie-collapse-inner');
    if (stepsInner) seedGroupStepsContainer(stepsInner, g);
  }

  function patchThinkingStepElement(stepEl, step) {
    const open = state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : isStepOpenByDefault(step);
    const hasBlocks = !!(step.thinkingBlocks && step.thinkingBlocks.length);
    const shouldShowBody = open && hasBlocks;

    const stepBtn = stepEl.querySelector(':scope > .step-btn');
    if (stepBtn) {
      stepBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
      const glyphEl = stepBtn.querySelector(':scope > .tool-glyph');
      if (glyphEl) {
        glyphEl.classList.toggle('active', !!step.isStreaming);
      }
      const labelEl = stepBtn.querySelector(':scope > .step-label');
      const nextLabel = step.label || '';
      if (labelEl && labelEl.textContent !== nextLabel) {
        labelEl.textContent = nextLabel;
      }
      let summaryEl = stepBtn.querySelector(':scope > .step-summary');
      if (step.summary) {
        if (!summaryEl) {
          summaryEl = document.createElement('span');
          summaryEl.className = 'step-summary';
          const spacerEl = stepBtn.querySelector(':scope > .group-spacer');
          stepBtn.insertBefore(summaryEl, spacerEl || null);
        }
        if (summaryEl.textContent !== step.summary) {
          summaryEl.textContent = step.summary;
        }
        summaryEl.style.display = open ? 'none' : '';
      } else if (summaryEl) {
        summaryEl.remove();
      }
      const chevronEl = stepBtn.querySelector(':scope > .group-chevron');
      if (chevronEl) {
        chevronEl.classList.toggle('open', open);
      }
    }

    const bodyCollapse = stepEl.querySelector(':scope > .pie-collapse[data-collapse-kind="step-body"]');
    if (!bodyCollapse) return;
    const bodyInner = bodyCollapse.querySelector(':scope > .pie-collapse-inner');
    const wasOpen = bodyCollapse.classList.contains('open');
    const isAnimating = bodyCollapse.classList.contains('is-animating');

    if (shouldShowBody) {
      if (!wasOpen && !isAnimating) {
        bodyCollapse.classList.add('open');
      }
      if (bodyInner) {
        let railEl = bodyInner.querySelector(':scope > .step-rail');
        let bodyEl = railEl ? railEl.querySelector(':scope > .thinking-body') : null;
        if (!bodyEl) {
          railEl = document.createElement('div');
          railEl.className = 'step-rail';
          bodyEl = document.createElement('div');
          bodyEl.className = 'thinking-body';
          railEl.appendChild(bodyEl);
          bodyInner.textContent = '';
          bodyInner.appendChild(railEl);
        }
        syncMarkdownBlocks(bodyEl, step.thinkingBlocks || []);
      }
    } else if (wasOpen && !isAnimating) {
      const chevronEl = stepBtn ? stepBtn.querySelector(':scope > .group-chevron') : null;
      animateCollapseToggle(bodyCollapse, chevronEl, false, () => '', { ariaToggleEl: stepBtn });
    } else if (!wasOpen && !isAnimating && bodyInner && bodyInner.childElementCount > 0) {
      bodyInner.textContent = '';
    }
  }

  function renderGroupStepsInnerHtml(g, stagger) {
    // Single standalone tool, codemode, or thinking group: unfold its inline detail directly without duplicating the step header.
    if (groupHasDirectToolDetail(g)) {
      return renderToolBodyInnerHtml(g.steps[0], true);
    }
    if (groupHasDirectCodemodeDetail(g)) {
      return renderCodemodeBodyInnerHtml(g.steps[0], stagger, true);
    }
    if (groupHasDirectThinkingDetail(g)) {
      return renderThinkingBodyInnerHtml(g.steps[0], true);
    }
    const isTurnNarrative = g.headerStyle === 'turnSummary'
      && g.steps.some(s => s.kind === 'commentary' || s.kind === 'subGroup');
    let html = '<div class="group-steps' + (isTurnNarrative ? ' is-turn-narrative' : '') + (stagger ? ' pie-stagger' : '') + '">';
    for (let i = 0; i < g.steps.length; i++) {
      html += renderActivityStepHtml(g.steps[i], stagger, i);
    }
    html += '</div>';
    return html;
  }

  function renderSubGroupBodyInnerHtml(step, stagger) {
    if (!step.subSteps || !step.subSteps.length) return '';
    if (step.subSteps.length === 1 && step.subSteps[0].kind === 'thinking') {
      return renderThinkingBodyInnerHtml(step.subSteps[0], false);
    }
    let h = '<div class="step-rail"><div class="sub-group-steps' + (stagger ? ' pie-stagger' : '') + '">';
    for (let i = 0; i < step.subSteps.length; i++) {
      h += renderActivityStepHtml(step.subSteps[i], stagger, i);
    }
    h += '</div></div>';
    return h;
  }

  function renderActivityGroup(wrapper, g) {
    const prevGroupId = wrapper.dataset.messageId;
    const prevExpanded = wrapper.dataset.expanded;
    const prevSingleDirect = wrapper.dataset.singleDirect;
    const prevHeaderStyle = wrapper.dataset.headerStyle;

    const expanded = state.expandedGroups.has(g.groupId) ? state.expandedGroups.get(g.groupId) : g.defaultExpanded;
    const isSingleDirect = !!g.singleAction;
    const isTurnSummary = g.headerStyle === 'turnSummary';
    const headerStyleKey = isTurnSummary ? 'turnSummary' : 'default';
    const canExpand = groupHasExpandableBody(g, isSingleDirect);

    // Preserve live collapse/expand transitions when streaming patches update the same group!
    if (
      prevGroupId === g.groupId &&
      prevSingleDirect === (isSingleDirect ? '1' : '0') &&
      prevHeaderStyle === headerStyleKey &&
      canExpand
    ) {
      const headerEl = wrapper.querySelector(':scope > .group-wrap > .group-header');
      const stepsCollapse = wrapper.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="group-steps"]');
      const previewCollapse = wrapper.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="live-preview"]');
      const wasExpanded = prevExpanded === '1';

      if (headerEl && stepsCollapse) {
        const stepsInner = stepsCollapse.querySelector(':scope > .pie-collapse-inner');
        const isAnimatingCollapse = !expanded && !wasExpanded && stepsInner && stepsInner.childElementCount > 0;
        if (wasExpanded !== expanded || isAnimatingCollapse) {
          wrapper.dataset.expanded = expanded ? '1' : '0';
          headerEl.setAttribute('aria-expanded', expanded ? 'true' : 'false');
          patchGroupHeader(headerEl, g, wasExpanded !== expanded ? wasExpanded : expanded, false);
          const chevronEl = headerEl.querySelector('.group-chevron');
          if (wasExpanded !== expanded) {
            animateCollapseToggle(
              stepsCollapse,
              chevronEl,
              expanded,
              (stagger) => renderGroupStepsInnerHtml(g, stagger),
              {
                fastReveal: !!(g.steps && g.steps.length > 10),
                onRendered: (inner) => seedGroupStepsContainer(inner, g)
              }
            );
            if (previewCollapse) {
              const showPreview = !expanded && g.liveThinkingPreviewBlocks && g.liveThinkingPreviewBlocks.length > 0;
              if (showPreview || previewCollapse.classList.contains('open')) {
                animateCollapseToggle(
                  previewCollapse,
                  null,
                  showPreview,
                  () => renderLivePreviewInnerHtml(g),
                  { onRendered: (inner) => seedLivePreviewContainer(inner, g) }
                );
              }
            }
          }
          return;
        }

        // Surgical in-place update during steady-state streaming (preserves header animations & thinking DOM!).
        patchGroupHeader(headerEl, g, expanded, false);

        if (!expanded) {
          if (previewCollapse) {
            const previewInner = previewCollapse.querySelector(':scope > .pie-collapse-inner');
            const showPreview = !!(g.liveThinkingPreviewBlocks && g.liveThinkingPreviewBlocks.length > 0);
            if (showPreview && previewInner) {
              previewCollapse.classList.add('open');
              let box = previewInner.querySelector(':scope > .live-thought-preview');
              if (!box) {
                box = document.createElement('div');
                box.className = 'live-thought-preview';
                previewInner.textContent = '';
                previewInner.appendChild(box);
              }
              syncMarkdownBlocks(box, g.liveThinkingPreviewBlocks);
            } else if (previewInner && previewCollapse.classList.contains('open')) {
              previewCollapse.classList.remove('open');
              previewInner.textContent = '';
            }
          }
          return;
        }

        // Expanded single thinking group: patch markdown blocks in-place during streaming.
        if (groupHasDirectThinkingDetail(g) && stepsInner) {
          const bodyEl = stepsInner.querySelector(':scope > .step-rail > .thinking-body');
          if (bodyEl) {
            syncMarkdownBlocks(bodyEl, g.steps[0].thinkingBlocks || []);
            return;
          }
        }

        // Expanded multi-step group: patch thinking steps in-place and only replace genuinely mutated non-thinking steps.
        if (!groupHasDirectToolDetail(g) && !groupHasDirectCodemodeDetail(g) && !groupHasDirectThinkingDetail(g) && stepsInner) {
          const listEl = stepsInner.querySelector(':scope > .group-steps');
          if (listEl) {
            const renderableSteps = g.steps.filter(s => !(s.kind === 'commentary' && (!s.thinkingBlocks || !s.thinkingBlocks.length)));
            const needed = renderableSteps.length;
            while (listEl.children.length > needed) {
              listEl.removeChild(listEl.lastElementChild);
            }
            for (let i = 0; i < needed; i++) {
              const step = renderableSteps[i];
              let stepEl = listEl.children[i];
              if (stepEl && step.kind === 'thinking' && stepEl.dataset.stepRow === step.id && stepEl.dataset.stepKind === 'thinking') {
                patchThinkingStepElement(stepEl, step);
                continue;
              }
              if (stepEl && step.kind === 'commentary' && stepEl.dataset.stepRow === step.id && stepEl.dataset.stepKind === 'commentary') {
                syncMarkdownBlocks(stepEl, step.thinkingBlocks || []);
                continue;
              }
              const nextSig = step.kind === 'thinking' || step.kind === 'commentary' ? null : stepPayloadSig(step);
              if (stepEl && nextSig !== null && stepEl.dataset.stepRow === step.id && stepEl._payloadSig === nextSig) {
                continue;
              }
              const stepHtml = renderActivityStepHtml(step, false, i);
              const tmp = document.createElement('div');
              tmp.innerHTML = stepHtml;
              const nextEl = tmp.firstElementChild;
              if (!nextEl) continue;
              seedStepElementDom(nextEl, step);
              if (listEl.classList.contains('pie-stagger')) {
                listEl.classList.remove('pie-stagger');
              }
              if (!stepEl) {
                listEl.appendChild(nextEl);
              } else {
                listEl.replaceChild(nextEl, stepEl);
              }
            }
            return;
          }
        }
      }
    }

    wrapper.dataset.messageId = g.groupId;
    wrapper.dataset.role = 'tool';
    wrapper.dataset.expanded = expanded ? '1' : '0';
    wrapper.dataset.singleDirect = isSingleDirect ? '1' : '0';
    wrapper.dataset.headerStyle = headerStyleKey;

    const showLivePreview = !expanded && g.liveThinkingPreviewBlocks && g.liveThinkingPreviewBlocks.length > 0;
    const showSteps = expanded && canExpand;

    let html = '<div class="group-wrap' + (isTurnSummary ? ' is-turn-summary' : '') + '">';
    const headAction = isSingleDirect ? 'open-single-step' : (canExpand ? 'toggle-group' : '');
    html += '<button type="button" class="group-header' + (isTurnSummary ? ' is-turn-summary' : '') + '"' +
      (headAction ? ' data-action="' + headAction + '"' : ' style="cursor:default"') +
      ' data-group-id="' + escapeAttr(g.groupId) + '"' +
      (canExpand ? ' aria-expanded="' + (expanded ? 'true' : 'false') + '"' : '') + '>';
    html += renderGroupHeaderInnerHtml(g, expanded, isSingleDirect);
    html += '</button>';

    if (canExpand) {
      html += '<div class="pie-collapse' + (showLivePreview ? ' open' : '') + '" data-collapse-kind="live-preview"><div class="pie-collapse-inner">';
      if (showLivePreview) {
        html += renderLivePreviewInnerHtml(g);
      }
      html += '</div></div>';

      html += '<div class="pie-collapse' + (showSteps ? ' open' : '') + '" data-collapse-kind="group-steps"><div class="pie-collapse-inner">';
      if (showSteps) {
        html += renderGroupStepsInnerHtml(g, false);
      }
      html += '</div></div>';
    }

    html += '</div>';
    wrapper.innerHTML = html;
    seedActivityGroupDom(wrapper, g);
  }

  function renderThinkingBodyInnerHtml(step, isDirect) {
    if (!step.thinkingBlocks || !step.thinkingBlocks.length) return '';
    let h = '<div class="step-rail' + (isDirect ? ' is-direct' : '') + '"><div class="thinking-body">';
    for (const b of step.thinkingBlocks) {
      h += '<div class="md-block' + (b.isStreaming ? ' is-streaming' : '') + '">' + renderMarkdown(b.markdown) + '</div>';
    }
    h += '</div></div>';
    return h;
  }

  function renderNumberedCodeGrid(code, lang, startLine) {
    const base = (startLine && startLine > 0) ? startLine : 1;
    const lines = code.split('\n');
    const nums = [];
    for (let i = 0; i < lines.length; i++) nums.push(String(base + i));
    const highlighted = highlightCode(code, lang || 'plain');
    return '<div class="tool-well-scroll"><div class="tool-well-grid">' +
      '<div class="tool-well-gutter" aria-hidden="true">' + nums.join('\n') + '</div>' +
      '<pre class="tool-well-pre"><code>' + highlighted + '</code></pre>' +
      '</div></div>';
  }

  function renderToolWellHtml(step) {
    const d = step.toolDetail;
    if (!d) return '';
    const errCls = d.isError ? ' is-error' : '';
    let titleParts = [];
    if (d.filePath) titleParts.push(d.filePath);
    else if (d.kind === 'terminal') titleParts.push('sh');
    else if (d.kind === 'diff') titleParts.push(str('diffLabel', 'Diff'));
    else if (d.language && d.language !== 'plain') titleParts.push(d.language);
    if (d.lineCountLabel) titleParts.push(d.lineCountLabel);
    const barTitle = titleParts.join(' · ') || str('details', 'Details');

    let h = '<div class="tool-well' + errCls + '">';
    h += '<div class="tool-well-bar">';
    h += '<span class="tool-well-title">' + escapeHtml(barTitle) + '</span>';
    h += '<div class="tool-well-actions">';
    if (d.filePath) {
      h += '<button type="button" class="tool-well-link" data-action="open-file" data-path="' + escapeAttr(d.filePath) + '"' +
        (d.startLine ? ' data-line="' + escapeAttr(String(d.startLine)) + '"' : '') + '>' +
        escapeHtml(str('openFileHelp', 'Open file')) + '</button>';
    }
    h += '<button type="button" class="code-copy-btn" data-action="copy-tool-detail" data-step-id="' + escapeAttr(step.id) + '">' +
      iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>';
    h += '</div></div>';

    if (d.kind === 'terminal') {
      if (d.command) {
        h += '<div class="tool-well-cmd"><span class="step-cmd-dollar">$</span><span>' + escapeHtml(d.command) + '</span></div>';
      }
      if (d.output) {
        h += '<div class="tool-well-scroll"><pre class="tool-well-pre wrap' + (d.isError ? ' tool-well-error' : '') + '">' + escapeHtml(d.output) + '</pre></div>';
      }
    } else if (d.kind === 'diff' && d.code) {
      h += '<div class="tool-well-scroll"><pre class="tool-well-pre"><code>' + highlightCode(d.code, 'diff') + '</code></pre></div>';
    } else if (d.kind === 'code' && d.code) {
      h += renderNumberedCodeGrid(d.code, d.language, d.startLine);
    } else {
      h += '<div class="tool-well-scroll">';
      if (d.arguments) {
        h += '<div class="tool-well-section"><span class="tool-well-section-label">' + escapeHtml(str('argumentsLabel', 'Arguments')) + '</span>' +
          '<pre class="tool-well-pre wrap"><code>' + highlightCode(d.arguments, 'json') + '</code></pre></div>';
      }
      if (d.output) {
        const outHtml = d.language === 'json' ? highlightCode(d.output, 'json') : escapeHtml(d.output);
        h += '<div class="tool-well-section">';
        if (d.arguments) h += '<span class="tool-well-section-label">' + escapeHtml(str('output', 'Output')) + '</span>';
        h += '<pre class="tool-well-pre wrap' + (d.isError ? ' tool-well-error' : '') + '"><code>' + outHtml + '</code></pre></div>';
      }
      if (d.details) {
        h += '<div class="tool-well-section"><pre class="tool-well-pre wrap"><code>' + highlightCode(d.details, 'json') + '</code></pre></div>';
      }
      h += '</div>';
    }

    if (d.isTruncated) {
      h += '<div class="tool-well-foot"><span>' + escapeHtml(str('truncatedOutput', 'Output truncated')) + '</span></div>';
    }
    h += '</div>';
    return h;
  }

  function renderToolBodyInnerHtml(step, isDirect) {
    const well = renderToolWellHtml(step);
    const hasImages = !!(step.images && step.images.length);
    if (!well && !hasImages) return '';
    let h = '<div class="step-rail' + (isDirect ? ' is-direct' : '') + '">';
    if (well) h += well;
    if (hasImages) h += renderImagesHtml(step.images);
    h += '</div>';
    return h;
  }

  const CM_VISIBLE_CALL_LIMIT = 8;

  function codemodeHasOutput(cm) {
    return !!(cm && (cm.output || cm.consoleOutput || cm.scriptError || cm.isTruncated));
  }

  function isCodemodeScriptOpen(step) {
    if (state.expandedCodemodeScript.has(step.id)) return state.expandedCodemodeScript.get(step.id);
    const cm = step.codemode;
    return !!(cm && cm.code && (!step.nestedCalls || step.nestedCalls.length === 0));
  }

  function isCodemodeOutputOpen(step) {
    if (state.expandedCodemodeOutput.has(step.id)) return state.expandedCodemodeOutput.get(step.id);
    const cm = step.codemode;
    if (!codemodeHasOutput(cm)) return false;
    if (cm.scriptError) return true;
    if ((!step.nestedCalls || step.nestedCalls.length === 0) && cm.outputLineCount > 0 && cm.outputLineCount <= 8) return true;
    return false;
  }

  function renderCodemodeScriptInnerHtml(step) {
    const cm = step.codemode;
    if (!cm || !cm.code) return '';
    const title = cm.codeLinesLabel ? ('javascript · ' + cm.codeLinesLabel) : 'javascript';
    let h = '<div class="tool-well">';
    h += '<div class="tool-well-bar">';
    h += '<span class="tool-well-title">' + escapeHtml(title) + '</span>';
    h += '<div class="tool-well-actions">';
    h += '<button type="button" class="code-copy-btn" data-action="copy-cm-script" data-step-id="' + escapeAttr(step.id) + '">' +
      iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>';
    h += '</div></div>';
    h += renderNumberedCodeGrid(cm.code, 'javascript', 1);
    if (cm.codeTruncated) {
      h += '<div class="tool-well-foot"><span>' + escapeHtml(str('truncatedOutput', 'Output truncated')) + '</span></div>';
    }
    h += '</div>';
    return h;
  }

  function renderCodemodeOutputInnerHtml(step) {
    const cm = step.codemode;
    if (!codemodeHasOutput(cm)) return '';
    const title = cm.scriptError
      ? str('scriptError', 'Script error')
      : (cm.outputLinesLabel ? (str('output', 'Output') + ' · ' + cm.outputLinesLabel) : str('output', 'Output'));
    let h = '<div class="tool-well' + (cm.scriptError ? ' is-error' : '') + '">';
    h += '<div class="tool-well-bar">';
    h += '<span class="tool-well-title">' + escapeHtml(title) + '</span>';
    h += '<div class="tool-well-actions">';
    h += '<button type="button" class="code-copy-btn" data-action="copy-cm-output" data-step-id="' + escapeAttr(step.id) + '">' +
      iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>';
    h += '</div></div>';
    h += '<div class="tool-well-scroll">';
    if (cm.scriptError) {
      h += '<div class="tool-well-section"><pre class="tool-well-pre wrap tool-well-error">' + escapeHtml(cm.scriptError) + '</pre></div>';
    }
    if (cm.output) {
      h += '<div class="tool-well-section"><pre class="tool-well-pre wrap">' + escapeHtml(cm.output) + '</pre></div>';
    }
    if (cm.consoleOutput) {
      h += '<div class="tool-well-section">';
      if (cm.output || cm.scriptError) {
        h += '<span class="tool-well-section-label">' + escapeHtml(str('console', 'Console')) + '</span>';
      }
      h += '<pre class="tool-well-pre wrap">' + escapeHtml(cm.consoleOutput) + '</pre></div>';
    }
    h += '</div>';
    if (cm.isTruncated || cm.fullOutputPath) {
      h += '<div class="tool-well-foot">';
      if (cm.isTruncated) h += '<span>' + escapeHtml(str('truncatedOutput', 'Output truncated')) + '</span>';
      if (cm.fullOutputPath) {
        h += '<button type="button" class="tool-well-path" data-action="open-file" data-path="' + escapeAttr(cm.fullOutputPath) + '">' +
          escapeHtml(cm.fullOutputPath) + '</button>';
      }
      h += '</div>';
    }
    h += '</div>';
    return h;
  }

  function renderNestedCallDetailInnerHtml(step, call) {
    if (!call.diffPreview && !call.outputPreview) return '';
    const title = call.filePath || (call.diffPreview ? str('diffLabel', 'Diff') : str('output', 'Output'));
    let h = '<div class="step-rail"><div class="tool-well">';
    h += '<div class="tool-well-bar">';
    h += '<span class="tool-well-title">' + escapeHtml(title) + '</span>';
    h += '<div class="tool-well-actions">';
    if (call.filePath) {
      h += '<button type="button" class="tool-well-link" data-action="open-file" data-path="' + escapeAttr(call.filePath) + '"' +
        (call.startLine ? ' data-line="' + escapeAttr(String(call.startLine)) + '"' : '') + '>' +
        escapeHtml(str('openFileHelp', 'Open file')) + '</button>';
    }
    h += '<button type="button" class="code-copy-btn" data-action="copy-nested-detail" data-step-id="' + escapeAttr(step.id) + '" data-nested-id="' + escapeAttr(call.id) + '">' +
      iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span></button>';
    h += '</div></div>';
    if (call.diffPreview) {
      h += '<div class="tool-well-scroll"><pre class="tool-well-pre"><code>' + highlightCode(call.diffPreview, 'diff') + '</code></pre></div>';
    } else if (call.outputPreview) {
      h += '<div class="tool-well-scroll"><pre class="tool-well-pre wrap">' + escapeHtml(call.outputPreview) + '</pre></div>';
    }
    h += '</div></div>';
    return h;
  }

  function renderCodemodeNestedListInnerHtml(step, stagger) {
    const calls = step.nestedCalls || [];
    if (!calls.length && !(step.nestedOmitted > 0)) return '';

    const showAll = state.expandedCodemodeCalls.has(step.id);
    let visibleIndices = [];
    if (calls.length > CM_VISIBLE_CALL_LIMIT && !showAll) {
      const picked = new Set();
      for (let i = 0; i < Math.min(6, calls.length); i++) picked.add(i);
      for (let i = 0; i < calls.length; i++) {
        if (calls[i].status === 'error' || calls[i].status === 'running') picked.add(i);
      }
      visibleIndices = Array.from(picked).sort((a, b) => a - b);
    } else {
      for (let i = 0; i < calls.length; i++) visibleIndices.push(i);
    }
    const hiddenCount = calls.length - visibleIndices.length;

    let h = '<div class="nested-list' + (stagger ? ' pie-stagger' : '') + '">';
    for (let pos = 0; pos < visibleIndices.length; pos++) {
      const call = calls[visibleIndices[pos]];
      const isErr = call.status === 'error';
      const isRunning = call.status === 'running';
      const hasInlineDetail = !!(call.diffPreview || call.outputPreview);
      const detailKey = step.id + '::' + call.id;
      const detailOpen = hasInlineDetail && state.expandedNestedDetails.has(detailKey);

      const openFilePath = (!hasInlineDetail && call.filePath) ? call.filePath : null;
      const action = hasInlineDetail
        ? 'toggle-nested-detail'
        : (openFilePath ? 'open-file' : '');

      h += '<div class="nested-item" data-nested-item="' + escapeAttr(call.id) + '"' + staggerAttr(stagger, pos) + '>';
      h += '<button type="button" class="nested-btn' + (isErr ? ' is-error' : '') + (!action ? ' is-static' : '') + '"' +
        (action ? ' data-action="' + action + '"' : '') +
        ' data-item-id="' + escapeAttr(call.parentItemId) + '" data-step-id="' + escapeAttr(step.id) + '" data-nested-id="' + escapeAttr(call.id) + '"' +
        (openFilePath ? ' data-path="' + escapeAttr(openFilePath) + '"' : '') +
        (openFilePath && call.startLine ? ' data-line="' + escapeAttr(String(call.startLine)) + '"' : '') +
        (hasInlineDetail ? ' aria-expanded="' + (detailOpen ? 'true' : 'false') + '"' : '') + '>';
      h += call.fileIcon
        ? fileIconHtml(call.fileIcon)
        : toolGlyphHtml(call.icon, isErr ? 'error' : (isRunning ? 'active' : ''));
      h += '<span class="step-label">' + escapeHtml(call.label) + '</span>';
      if (call.target) {
        h += '<span class="step-target">' +
          (call.isCommand ? '<span class="step-cmd-dollar">$</span>' : '') +
          escapeHtml(call.target) + '</span>';
      }
      if (call.directoryHint) {
        h += '<span class="step-dir">' + escapeHtml(call.directoryHint) + '</span>';
      }
      if (call.metaBadge) {
        h += '<span class="step-meta">' + escapeHtml(call.metaBadge) + '</span>';
      }
      h += '<span class="group-spacer"></span>';
      h += renderDiffStatHtml(call.additions, call.deletions, call.opensToolDiff ? { itemId: call.parentItemId, nestedId: call.id } : null);
      if (call.costText) h += '<span class="step-cost">' + escapeHtml(call.costText) + '</span>';
      if (call.durationText) h += '<span class="step-dur">' + escapeHtml(call.durationText) + '</span>';
      h += renderStepStatusIcon(isErr ? 'failure' : call.status);
      if (hasInlineDetail) {
        h += '<span class="group-chevron' + (detailOpen ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      }
      h += '</button>';

      if (call.error) {
        h += '<div class="nested-error">' + escapeHtml(call.error) + '</div>';
      }
      if (hasInlineDetail) {
        h += '<div class="pie-collapse' + (detailOpen ? ' open' : '') + '" data-collapse-kind="nested-detail" data-nested-key="' + escapeAttr(detailKey) + '"><div class="pie-collapse-inner">';
        if (detailOpen) h += renderNestedCallDetailInnerHtml(step, call);
        h += '</div></div>';
      }
      h += '</div>';
    }
    h += '</div>';

    if (hiddenCount > 0) {
      const moreLabel = str('showAllCallsFormat', 'Show all %d calls').replace('%d', String(calls.length));
      h += '<button type="button" class="cm-more-btn" data-action="toggle-cm-all-calls" data-step-id="' + escapeAttr(step.id) + '">' +
        iconHtml('chevron-right', 'ico-xs') + '<span>' + escapeHtml(moreLabel) + '</span></button>';
    } else if (calls.length > CM_VISIBLE_CALL_LIMIT && showAll) {
      h += '<button type="button" class="cm-more-btn" data-action="toggle-cm-all-calls" data-step-id="' + escapeAttr(step.id) + '">' +
        '<span>' + escapeHtml(str('showFewer', 'Show fewer')) + '</span></button>';
    }

    if (step.nestedOmitted > 0) {
      h += '<div class="nested-omitted">' + escapeHtml(str('moreCallsFormat', '… %d more calls').replace('%d', String(step.nestedOmitted))) + '</div>';
    }
    return h;
  }

  function renderCodemodeBodyInnerHtml(step, stagger, isDirect) {
    const cm = step.codemode;
    const hasScript = !!(cm && cm.code);
    const hasNested = !!((step.nestedCalls && step.nestedCalls.length) || step.nestedOmitted > 0);
    const hasOutput = codemodeHasOutput(cm);
    const hasImages = !!(step.images && step.images.length);
    if (!hasScript && !hasNested && !hasOutput && !hasImages) return '';

    const scriptOpen = isCodemodeScriptOpen(step);
    const outputOpen = isCodemodeOutputOpen(step);

    let h = '<div class="step-rail' + (isDirect ? ' is-direct' : '') + '">';
    if (hasNested) {
      h += '<div class="cm-nested-wrap">' + renderCodemodeNestedListInnerHtml(step, stagger) + '</div>';
    }
    if (hasScript) {
      h += '<div class="cm-sub">';
      h += '<button type="button" class="cm-sub-btn" data-action="toggle-cm-script" data-step-id="' + escapeAttr(step.id) + '" aria-expanded="' + (scriptOpen ? 'true' : 'false') + '">';
      h += '<span class="group-chevron' + (scriptOpen ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      h += '<span class="cm-sub-label">' + escapeHtml(str('script', 'Script')) + '</span>';
      if (cm.codeLinesLabel) h += '<span class="cm-sub-meta">· ' + escapeHtml(cm.codeLinesLabel) + '</span>';
      h += '</button>';
      h += '<div class="pie-collapse' + (scriptOpen ? ' open' : '') + '" data-cm-drawer="script"><div class="pie-collapse-inner">';
      if (scriptOpen) h += renderCodemodeScriptInnerHtml(step);
      h += '</div></div>';
      h += '</div>';
    }
    if (hasOutput) {
      const outErr = !!cm.scriptError;
      const outLabel = outErr && !cm.output && !cm.consoleOutput
        ? str('scriptError', 'Script error')
        : str('output', 'Output');
      h += '<div class="cm-sub">';
      h += '<button type="button" class="cm-sub-btn' + (outErr ? ' is-error' : '') + '" data-action="toggle-cm-output" data-step-id="' + escapeAttr(step.id) + '" aria-expanded="' + (outputOpen ? 'true' : 'false') + '">';
      h += '<span class="group-chevron' + (outputOpen ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      h += '<span class="cm-sub-label">' + escapeHtml(outLabel) + '</span>';
      if (cm.outputLinesLabel) h += '<span class="cm-sub-meta">· ' + escapeHtml(cm.outputLinesLabel) + '</span>';
      if (cm.outputPreview) {
        h += '<span class="cm-sub-preview"' + (outputOpen ? ' style="display:none"' : '') + '>' + escapeHtml(cm.outputPreview) + '</span>';
      }
      h += '</button>';
      h += '<div class="pie-collapse' + (outputOpen ? ' open' : '') + '" data-cm-drawer="output"><div class="pie-collapse-inner">';
      if (outputOpen) h += renderCodemodeOutputInnerHtml(step);
      h += '</div></div>';
      h += '</div>';
    }
    if (hasImages) {
      h += renderImagesHtml(step.images);
    }
    h += '</div>';
    return h;
  }

  function renderActivityStepHtml(step, stagger, index) {
    const sAttr = staggerAttr(stagger, index || 0);
    if (step.kind === 'commentary') {
      if (!step.thinkingBlocks || !step.thinkingBlocks.length) return '';
      let h = '<div class="step-commentary" data-step-row="' + escapeAttr(step.id) + '" data-step-kind="commentary"' + sAttr + '>';
      for (const b of step.thinkingBlocks) {
        h += '<div class="md-block' + (b.isStreaming ? ' is-streaming' : '') + '">' + renderMarkdown(b.markdown) + '</div>';
      }
      h += '</div>';
      return h;
    }
    if (step.kind === 'subGroup') {
      const isDirectSubagent = !!step.subagentId;
      const hasBody = !isDirectSubagent && (!!step.detailDeferred || !!(step.subSteps && step.subSteps.length));
      const open = hasBody && !step.detailDeferred && (state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : false);
      const action = isDirectSubagent ? 'open-subagent' : (hasBody ? 'toggle-step' : '');
      let h = '<div class="step-row sub-group-row" data-step-row="' + escapeAttr(step.id) + '"' + sAttr + '>';
      h += '<button type="button" class="sub-group-btn"' +
        (action ? ' data-action="' + action + '"' : '') +
        ' data-step-id="' + escapeAttr(step.id) + '" data-item-id="' + escapeAttr(step.id) + '"' +
        (isDirectSubagent ? ' data-subagent-id="' + escapeAttr(step.subagentId) + '"' : '') +
        (hasBody ? ' aria-expanded="' + (open ? 'true' : 'false') + '"' : '') + '>';
      h += '<span class="sub-group-icon">' + toolSvgHtml(step.icon || 'wrench-01') + '</span>';
      h += '<span class="sub-group-label">' + escapeHtml(step.label) + '</span>';
      if (hasBody) {
        h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      }
      h += '</button>';
      if (hasBody) {
        h += '<div class="pie-collapse' + (open ? ' open' : '') + '" data-collapse-kind="step-body"><div class="pie-collapse-inner">';
        if (open) h += renderSubGroupBodyInnerHtml(step, false);
        h += '</div></div>';
      }
      h += '</div>';
      return h;
    }
    if (step.kind === 'thinking') {
      const open = state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : isStepOpenByDefault(step);
      const hasBlocks = !!(step.thinkingBlocks && step.thinkingBlocks.length);
      let h = '<div class="step-row" data-step-row="' + escapeAttr(step.id) + '" data-step-kind="thinking"' + sAttr + '>';
      h += '<button type="button" class="step-btn" data-action="toggle-step" data-step-id="' + escapeAttr(step.id) + '" aria-expanded="' + (open ? 'true' : 'false') + '">';
      h += toolGlyphHtml('bulb', step.isStreaming ? 'active' : '');
      h += '<span class="step-label">' + escapeHtml(step.label) + '</span>';
      if (step.summary) {
        h += '<span class="step-summary"' + (open ? ' style="display:none"' : '') + '>' + escapeHtml(step.summary) + '</span>';
      }
      h += '<span class="group-spacer"></span>';
      h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      h += '</button>';
      h += '<div class="pie-collapse' + (open && hasBlocks ? ' open' : '') + '" data-collapse-kind="step-body"><div class="pie-collapse-inner">';
      if (open && hasBlocks) {
        h += renderThinkingBodyInnerHtml(step);
      }
      h += '</div></div>';
      h += '</div>';
      return h;
    }

    if (step.kind === 'codemode') {
      const hasBody = stepHasInlineBody(step);
      const open = hasBody && (state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : isStepOpenByDefault(step));
      const isErr = step.status === 'failure' || !!(step.codemode && step.codemode.scriptError);
      const isRunning = step.status === 'running' || !!(step.codemode && step.codemode.runningCalls > 0);
      const titleText = isRunning ? str('runningScript', 'Running script') : step.label;

      let h = '<div class="step-row" data-step-row="' + escapeAttr(step.id) + '"' + sAttr + '>';
      h += '<button type="button" class="step-btn' + (isErr ? ' is-error' : '') + (!hasBody ? ' is-static' : '') + '"' +
        (hasBody ? ' data-action="toggle-step" data-step-id="' + escapeAttr(step.id) + '" aria-expanded="' + (open ? 'true' : 'false') + '"' : '') + '>';
      h += toolGlyphHtml(step.icon || 'code', isErr ? 'error' : (isRunning ? 'active' : ''));
      h += '<span class="step-label' + (isRunning ? ' shimmer-text' : '') + '">' + escapeHtml(titleText) + '</span>';
      if (step.summary) h += '<span class="step-summary">' + escapeHtml(step.summary) + '</span>';
      h += '<span class="group-spacer"></span>';
      h += renderDiffStatHtml(step.additions, step.deletions, resolveStepDiffAction(step));
      if (step.durationText) h += '<span class="step-dur">' + escapeHtml(step.durationText) + '</span>';
      h += renderStepStatusIcon(step.status);
      if (hasBody) {
        h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      }
      h += '</button>';
      if (hasBody) {
        h += '<div class="pie-collapse' + (open ? ' open' : '') + '" data-collapse-kind="step-body"><div class="pie-collapse-inner">';
        if (open) h += renderCodemodeBodyInnerHtml(step, false);
        h += '</div></div>';
      }
      h += '</div>';
      return h;
    }

    // Standalone tool step: subagent opens its session tab; every other tool folds/unfolds details inline.
    const isSubagent = !!step.subagentId;
    const hasBody = !isSubagent && stepHasInlineBody(step);
    const open = hasBody && (state.expandedSteps.has(step.id) ? state.expandedSteps.get(step.id) : isStepOpenByDefault(step));
    const isErr = step.status === 'failure';
    const action = isSubagent ? 'open-subagent' : (hasBody ? 'toggle-step' : '');

    let h = '<div class="step-row" data-step-row="' + escapeAttr(step.id) + '"' + sAttr + '>';
    h += '<button type="button" class="step-btn' + (isErr ? ' is-error' : '') + (!action ? ' is-static' : '') + '"' +
      (action ? ' data-action="' + action + '"' : '') +
      ' data-step-id="' + escapeAttr(step.id) + '" data-item-id="' + escapeAttr(step.id) + '"' +
      (isSubagent ? ' data-subagent-id="' + escapeAttr(step.subagentId) + '"' : '') +
      (hasBody ? ' aria-expanded="' + (open ? 'true' : 'false') + '"' : '') + '>';
    h += step.fileIcon
      ? fileIconHtml(step.fileIcon)
      : toolGlyphHtml(step.icon, isErr ? 'error' : (step.status === 'running' ? 'active' : ''));
    h += '<span class="step-label">' + escapeHtml(step.label) + '</span>';
    if (step.summary) {
      if (step.fileIcon || step.isCommand) {
        h += '<span class="step-target">' +
          (step.isCommand ? '<span class="step-cmd-dollar">$</span>' : '') +
          escapeHtml(step.summary) + '</span>';
      } else {
        h += '<span class="step-summary">' + escapeHtml(step.summary) + '</span>';
      }
    }
    if (step.directoryHint) h += '<span class="step-dir">' + escapeHtml(step.directoryHint) + '</span>';
    if (step.metaBadge) h += '<span class="step-meta">' + escapeHtml(step.metaBadge) + '</span>';
    h += '<span class="group-spacer"></span>';
    h += renderDiffStatHtml(step.additions, step.deletions, step.opensToolDiff ? { itemId: step.id, nestedId: null } : null);
    if (step.durationText) h += '<span class="step-dur">' + escapeHtml(step.durationText) + '</span>';
    h += renderStepStatusIcon(step.status);
    if (hasBody) {
      h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
    }
    h += '</button>';
    if (hasBody) {
      h += '<div class="pie-collapse' + (open ? ' open' : '') + '" data-collapse-kind="step-body"><div class="pie-collapse-inner">';
      if (open) h += renderToolBodyInnerHtml(step, false);
      h += '</div></div>';
    }
    h += '</div>';
    return h;
  }

  function renderStepStatusIcon(status) {
    if (status === 'failure') return '<span style="display:inline-flex;align-items:center;justify-content:center;flex-shrink:0;color:var(--error-fg)">' + iconHtml('cancel-circle', 'ico-sm') + '</span>';
    if (status === 'cancelled') return '<span style="display:inline-flex;align-items:center;justify-content:center;flex-shrink:0;color:var(--warn-fg)">' + iconHtml('slash', 'ico-sm') + '</span>';
    if (status === 'running') return '<span class="spinner"></span>';
    return '';
  }

  function renderNotice(wrapper, n) {
    wrapper.dataset.messageId = n.itemId;
    wrapper.dataset.role = 'system';

    if (n.noticeKind === 'retry') {
      wrapper.innerHTML = '<div class="retry-row"><span style="display:inline-flex;align-items:center;justify-content:center;flex-shrink:0;color:var(--warn-fg)">' + iconHtml('refresh') + '</span><span>' + escapeHtml(n.text) + '</span></div>';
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
      const hasBlocks = !!(n.blocks && n.blocks.length);
      let h = '<div class="notice-card is-compaction"><button type="button" class="group-header" data-action="toggle-notice" data-item-id="' + escapeAttr(n.itemId) + '" aria-expanded="' + (open ? 'true' : 'false') + '">' +
        iconHtml('shrink', 'ico-sm') +
        '<span class="group-title">' + escapeHtml(n.title || str('contextCompacted', 'Context compacted')) + '</span>' +
        '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span></button>';
      h += '<div class="pie-collapse' + (open && hasBlocks ? ' open' : '') + '" data-collapse-kind="notice-body"><div class="pie-collapse-inner">';
      if (open && hasBlocks) {
        h += '<div class="assistant-prose notice-compaction-body">' + n.blocks.map(b => '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>').join('') + '</div>';
      }
      h += '</div></div>';
      h += '</div>';
      wrapper.innerHTML = h;
      return;
    }
    if (n.noticeKind === 'backgroundTask' && n.backgroundTask) {
      const bg = n.backgroundTask;
      const open = state.expandedNotices.has(n.itemId);
      const isFailure = bg.status === 'failed' || bg.status === 'timed_out';
      const isWarn = bg.status === 'interrupted';
      const iconName = bg.kind === 'codemode' ? 'code' : 'terminal';
      const statusCls = isFailure ? 'error' : (isWarn ? 'warn' : 'ok');
      const hasDetails = !!(bg.command || bg.outputPath || bg.previewTail || (bg.remainingRunning && bg.remainingRunning.length));
      let h = '<div class="group-wrap bg-task-notice"><button type="button" class="group-header" data-action="toggle-notice" data-item-id="' + escapeAttr(n.itemId) + '" aria-expanded="' + (open ? 'true' : 'false') + '">';
      h += toolBadgeHtml(iconName, isFailure ? 'error' : '');
      h += '<span class="group-title">' + escapeHtml(bg.taskId) + '</span>';
      h += '<span class="bg-task-status ' + statusCls + '">· ' + escapeHtml(bg.statusLabel) + '</span>';
      if (bg.commandPreview) {
        h += '<span class="group-subtitle code">' + escapeHtml(bg.commandPreview) + '</span>';
      }
      if (bg.elapsedText) {
        h += '<span class="group-dur">' + escapeHtml(bg.elapsedText) + '</span>';
      }
      if (hasDetails) {
        h += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      }
      h += '</button>';
      if (hasDetails) {
        h += '<div class="pie-collapse' + (open ? ' open' : '') + '" data-collapse-kind="notice-body"><div class="pie-collapse-inner">';
        if (open) {
          h += renderBackgroundTaskBodyHtml(bg);
        }
        h += '</div></div>';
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

  function renderBackgroundTaskBodyHtml(bg) {
    let h = '<div class="bg-task-body">';
    if (bg.command) {
      h += '<div class="bg-task-meta-row"><span class="bg-task-meta-label">' + escapeHtml(bg.subjectLabel || str('script', 'Command')) + '</span><span class="bg-task-meta-val">' + escapeHtml(bg.command) + '</span></div>';
    }
    if (bg.outputPath) {
      h += '<div class="bg-task-meta-row"><span class="bg-task-meta-label">' + escapeHtml(str('logFile', 'Log file')) + '</span><span class="bg-task-meta-val">' + escapeHtml(bg.outputPath) + '</span></div>';
    }
    if (bg.remainingRunning && bg.remainingRunning.length) {
      h += '<div class="bg-task-meta-row"><span class="bg-task-meta-label">' + escapeHtml(str('stillRunning', 'Still running')) + '</span><span class="bg-task-meta-val">' + escapeHtml(bg.remainingRunning.join(', ')) + '</span></div>';
    }
    if (bg.previewTail) {
      h += '<pre class="bg-task-tail">' + escapeHtml(bg.previewTail) + '</pre>';
    }
    h += '</div>';
    return h;
  }

  function renderFilesListInnerHtml(f, stagger) {
    if (!f.modifiedFiles || !f.modifiedFiles.length) return '';
    let html = '<div class="files-list' + (stagger ? ' pie-stagger' : '') + '">';
    for (let i = 0; i < f.modifiedFiles.length; i++) {
      const file = f.modifiedFiles[i];
      html += '<button type="button" class="file-row-btn" data-action="open-change" data-path="' + escapeAttr(file.path) + '"' + staggerAttr(stagger, i) + '>';
      html += fileIconHtml(file.fileIcon);
      html += '<span class="file-path">' + escapeHtml(file.path) + '</span>';
      html += renderDiffStatHtml(file.additions, file.deletions);
      html += '</button>';
    }
    html += '</div>';
    return html;
  }

  function renderTurnFooter(wrapper, f) {
    wrapper.dataset.messageId = f.hoverId;
    wrapper.dataset.role = 'assistant';

    let html = '<div class="turn-footer-cluster">';

    if (f.modifiedFiles && f.modifiedFiles.length) {
      const open = state.expandedFiles.has(f.turnId);
      html += '<div class="files-card">';
      html += '<div class="files-head" data-action="toggle-files" data-turn-id="' + escapeAttr(f.turnId) + '">';
      html += '<button type="button" class="files-toggle" data-action="toggle-files" data-turn-id="' + escapeAttr(f.turnId) + '" aria-expanded="' + (open ? 'true' : 'false') + '">';
      html += '<span>' + escapeHtml(f.modifiedFilesLabel || '') + '</span>';
      html += renderDiffStatHtml(f.totalAdditions, f.totalDeletions);
      html += '<span class="group-chevron' + (open ? ' open' : '') + '">' + iconHtml('chevron-right', 'ico-xs') + '</span>';
      html += '</button><span class="group-spacer"></span>';
      html += '<button type="button" class="files-review-btn" data-action="open-turn-review" data-turn-id="' + escapeAttr(f.turnId) + '">' +
        iconHtml('review', 'ico-sm') + '<span>' + escapeHtml(str('review', 'Review')) + '</span></button>';
      html += '</div>';
      html += '<div class="pie-collapse' + (open ? ' open' : '') + '" data-collapse-kind="files-list"><div class="pie-collapse-inner">';
      if (open) {
        html += renderFilesListInnerHtml(f, false);
      }
      html += '</div></div>';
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
    // O(1) check against tracked live timer rows instead of full-DOM querySelector!
    const hasTimers = state.timerRows.size > 0;
    if (hasTimers && !state.timerInterval) {
      state.timerInterval = setInterval(() => {
        if (state.timerRows.size === 0) {
          clearInterval(state.timerInterval);
          state.timerInterval = 0;
          return;
        }
        const now = Date.now();
        let activeCount = 0;
        for (const rowEl of state.timerRows) {
          if (!rowEl.isConnected) {
            state.timerRows.delete(rowEl);
            continue;
          }
          const timerEl = rowEl.querySelector('.live-timer');
          if (!timerEl) {
            state.timerRows.delete(rowEl);
            continue;
          }
          activeCount++;
          const ms = Number(timerEl.dataset.startMs || 0);
          if (ms > 0) timerEl.textContent = formatCompactDuration((now - ms) / 1000);
        }
        if (activeCount === 0) {
          clearInterval(state.timerInterval);
          state.timerInterval = 0;
        }
      }, 1000);
    } else if (!hasTimers && state.timerInterval) {
      clearInterval(state.timerInterval);
      state.timerInterval = 0;
    }
  }

  // MARK: - Native Root-Document Scroll & Pin-to-Bottom Engine (Tiled CA Layer)

  const UNPIN_DISTANCE = 28;
  const REPIN_DISTANCE = 10;

  function maxScrollY() {
    return Math.max(0, docEl.scrollHeight - window.innerHeight);
  }

  function distanceFromBottom() {
    const maxY = maxScrollY();
    if (maxY <= 0) return 0;
    const clampedY = Math.max(0, Math.min(maxY, window.scrollY));
    return maxY - clampedY;
  }

  function nextReportedPinned() {
    if (state.isPinned) return true;
    const maxY = maxScrollY();
    if (maxY <= UNPIN_DISTANCE) return true;
    const dist = distanceFromBottom();
    if (state.lastReportedPinned) {
      return dist <= UNPIN_DISTANCE;
    }
    return dist <= REPIN_DISTANCE;
  }

  function reportPinnedIfChanged() {
    const reported = nextReportedPinned();
    if (reported !== state.lastReportedPinned) {
      state.lastReportedPinned = reported;
      post('pinnedChanged', { isPinned: reported });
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

  // Instant upward-wheel unpinning so auto-scroll NEVER fights user scrolling,
  // while ignoring rubber-band/overscroll gestures when the transcript fits in the viewport.
  window.addEventListener('wheel', (e) => {
    if (state.isProgrammaticScroll) {
      state.isProgrammaticScroll = false;
      if (state.programmaticScrollTimer) {
        clearTimeout(state.programmaticScrollTimer);
        state.programmaticScrollTimer = 0;
      }
    }
    if (e.deltaY < -1 && state.isPinned && maxScrollY() > UNPIN_DISTANCE && window.scrollY > 0) {
      state.isPinned = false;
      reportPinnedIfChanged();
    }
  }, { passive: true });

  window.addEventListener('resize', () => {
    if (state.resizeRaf) return;
    state.resizeRaf = requestAnimationFrame(() => {
      state.resizeRaf = 0;
      if (state.isPinned) {
        scheduleFollowBottom();
      } else if (maxScrollY() <= UNPIN_DISTANCE || distanceFromBottom() <= REPIN_DISTANCE) {
        state.isPinned = true;
      }
      reportPinnedIfChanged();
      scheduleDomWindowing();
    });
  }, { passive: true });

  // MARK: - Height-Measured DOM Windowing & Tail-First Progressive Hydration
  const WINDOWING_THRESHOLD = 260;
  const WINDOWING_KEEP_TAIL = 14;
  const INITIAL_TAIL_RENDER_COUNT = 22;
  let windowingRaf = 0;

  function estimateRowHeight(row) {
    if (!row) return 48;
    switch (row.kind) {
      case 'userPrompt': {
        const text = (row.userPrompt && (row.userPrompt.previewText || row.userPrompt.text)) || '';
        const ctxExtra = (row.userPrompt && row.userPrompt.contexts ? row.userPrompt.contexts.length : 0) * 30;
        return Math.max(54, Math.min(260, 44 + Math.ceil(text.length / 56) * 22 + ctxExtra));
      }
      case 'activityGroup':
        if (row.activityGroup && row.activityGroup.headerStyle === 'turnSummary' && !row.activityGroup.defaultExpanded) {
          return 28;
        }
        return (row.activityGroup && row.activityGroup.defaultExpanded) ? 140 : 38;
      case 'assistantProse': {
        const blocks = (row.assistantProse && row.assistantProse.blocks) || [];
        let chars = 0;
        for (let i = 0; i < blocks.length; i++) {
          chars += (blocks[i].markdown || '').length;
        }
        return Math.max(48, Math.min(960, 26 + Math.ceil(chars / 68) * 24));
      }
      case 'turnFooter':
        return (row.turnFooter && row.turnFooter.modifiedFiles && row.turnFooter.modifiedFiles.length) ? 84 : 34;
      case 'notice':
        return 56;
      default:
        return 44;
    }
  }

  function createVirtualizedShellEl(row) {
    const el = document.createElement('div');
    el.className = 'pie-row';
    el.dataset.rowId = row.id;
    el.dataset.rowKind = row.kind;
    el.dataset.scrollTargets = (row.scrollTargets || []).join(' ');
    el.style.marginBottom = (row.bottomGap != null ? row.bottomGap : state.theme.rowSpacing) + 'px';
    el.style.minHeight = estimateRowHeight(row) + 'px';
    el.dataset.virtualized = '1';
    el.dataset.estimated = '1';
    return el;
  }

  function cancelDeferredHydration() {
    if (state.hydrateTimer) {
      cancelAnimationFrame(state.hydrateTimer);
      state.hydrateTimer = 0;
    }
    state.hydrateCursor = -1;
  }

  function scheduleDeferredHydration() {
    cancelDeferredHydration();
    if (!state.hasEstimatedRows) return;
    const count = state.rowEls.length;
    if (count === 0) {
      state.hasEstimatedRows = false;
      return;
    }
    // For sessions at or below WINDOWING_THRESHOLD, progressively hydrate all
    // earlier shells in <=4ms idle slices from bottom-up so scrolling up later
    // hits 100% real layout heights. Above threshold, hydrate one buffer band
    // above the tail and leave far-away rows virtualized.
    const floorIndex = count > WINDOWING_THRESHOLD
      ? Math.max(0, count - INITIAL_TAIL_RENDER_COUNT - 20)
      : 0;
    state.hydrateCursor = Math.min(count - 1, Math.max(-1, count - INITIAL_TAIL_RENDER_COUNT - 1));

    const step = () => {
      state.hydrateTimer = 0;
      if (state.hydrateCursor < floorIndex) {
        if (floorIndex === 0) state.hasEstimatedRows = false;
        return;
      }
      const startMs = performance.now();
      const distFromBottom = docEl.scrollHeight - window.scrollY;
      let hydratedAny = false;
      while (state.hydrateCursor >= floorIndex) {
        const idx = state.hydrateCursor--;
        const el = state.rowEls[idx];
        if (el && el.dataset.estimated === '1') {
          unvirtualizeRowAt(idx);
          hydratedAny = true;
          if (performance.now() - startMs >= 4.0) break;
        }
      }
      if (hydratedAny) {
        if (state.isPinned) {
          window.scrollTo(0, maxScrollY());
        } else {
          window.scrollTo(0, Math.max(0, docEl.scrollHeight - distFromBottom));
        }
      }
      if (state.hydrateCursor >= floorIndex) {
        state.hydrateTimer = requestAnimationFrame(step);
      } else if (floorIndex === 0) {
        state.hasEstimatedRows = false;
      }
    };
    state.hydrateTimer = requestAnimationFrame(step);
  }

  function unvirtualizeRowAt(i) {
    const el = state.rowEls[i];
    if (!el || el.dataset.virtualized !== '1') return;
    delete el.dataset.virtualized;
    delete el.dataset.estimated;
    el.style.minHeight = '';
    el._renderedSig = '';
    const row = state.rows[i];
    if (row) renderRowInto(el, row);
  }

  function updateDomWindowing() {
    const count = state.rowEls.length;
    const allowVirtualizeOffscreen = count > WINDOWING_THRESHOLD;
    if (!allowVirtualizeOffscreen && !state.hasEstimatedRows) {
      // Fast O(1) exit when all rows are hydrated and below threshold.
      return;
    }

    const innerH = window.innerHeight || 800;
    const overscan = Math.max(innerH * 2.5, 1800);
    const keepTop = -overscan;
    const keepBottom = innerH + overscan;
    const tailProtectStart = Math.max(0, count - WINDOWING_KEEP_TAIL);
    const editingId = state.editingUser ? state.editingUser.itemId : null;

    // Two-phase batch: measure all row rects before applying DOM writes so
    // scroll-driven windowing never causes interleaved layout thrashing.
    const toUnvirtualize = [];
    const toVirtualize = [];
    let unvirtualizingEstimatedAboveViewport = false;
    let remainingEstimated = false;

    for (let i = 0; i < count; i++) {
      const el = state.rowEls[i];
      const row = state.rows[i];
      if (!el || !row) continue;

      const mustKeep = i >= tailProtectStart
        || state.timerRows.has(el)
        || (editingId && row.kind === 'userPrompt' && row.userPrompt?.itemId === editingId);

      const rect = el.getBoundingClientRect();
      const inWindow = mustKeep || (rect.bottom >= keepTop && rect.top <= keepBottom);

      if (inWindow) {
        if (el.dataset.virtualized === '1') {
          if (el.dataset.estimated === '1' && rect.top < 0) {
            unvirtualizingEstimatedAboveViewport = true;
          }
          toUnvirtualize.push(i);
        }
      } else {
        if (el.dataset.estimated === '1') {
          remainingEstimated = true;
        }
        if (allowVirtualizeOffscreen && el.dataset.virtualized !== '1') {
          const h = rect.height || el.offsetHeight;
          if (h > 0) {
            toVirtualize.push([el, h]);
          }
        }
      }
    }

    const distFromBottom = unvirtualizingEstimatedAboveViewport
      ? (docEl.scrollHeight - window.scrollY)
      : 0;

    for (let i = 0; i < toUnvirtualize.length; i++) {
      unvirtualizeRowAt(toUnvirtualize[i]);
    }
    for (let i = 0; i < toVirtualize.length; i++) {
      const [el, h] = toVirtualize[i];
      disposeVisualSlotsIn(el);
      el.style.minHeight = h + 'px';
      el.dataset.virtualized = '1';
      delete el.dataset.estimated;
      el.innerHTML = '';
      el._renderedSig = '';
      el._proseContainer = null;
    }

    if (unvirtualizingEstimatedAboveViewport) {
      if (state.isPinned) {
        window.scrollTo(0, maxScrollY());
      } else {
        window.scrollTo(0, Math.max(0, docEl.scrollHeight - distFromBottom));
      }
    }

    if (!remainingEstimated && state.hasEstimatedRows) {
      state.hasEstimatedRows = false;
    }
  }

  function scheduleDomWindowing() {
    if ((state.rowEls.length <= WINDOWING_THRESHOLD && !state.hasEstimatedRows) || windowingRaf) return;
    windowingRaf = requestAnimationFrame(() => {
      windowingRaf = 0;
      updateDomWindowing();
    });
  }

  window.addEventListener('scroll', () => {
    if (state.activeSelection) hideSelectionBar();
    if (state.scrollRaf) return;
    state.scrollRaf = requestAnimationFrame(() => {
      state.scrollRaf = 0;
      const scrollHeight = docEl.scrollHeight;
      const innerH = window.innerHeight;
      const sy = window.scrollY;
      const maxY = Math.max(0, scrollHeight - innerH);
      const dist = maxY <= 0 ? 0 : (maxY - Math.max(0, Math.min(maxY, sy)));
      if (state.isProgrammaticScroll) {
        if (dist <= REPIN_DISTANCE) {
          state.isProgrammaticScroll = false;
          if (state.programmaticScrollTimer) {
            clearTimeout(state.programmaticScrollTimer);
            state.programmaticScrollTimer = 0;
          }
        }
      } else if (maxY <= UNPIN_DISTANCE || dist <= REPIN_DISTANCE) {
        state.isPinned = true;
      } else if (state.isPinned && dist > UNPIN_DISTANCE) {
        state.isPinned = false;
      }
      reportPinnedIfChanged();
      if (state.hasEarlierTranscript && sy < 320 && scrollHeight > innerH + 20) {
        post('requestEarlierHistory');
      }
      updateDomWindowing();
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

    if (action === 'copy-visual-code') {
      const slotId = actionEl.dataset.slotId;
      const code = (slotId && state.visualCodeStore.get(slotId)) || actionEl.closest('.visual-card')?.querySelector('.visual-code-pane pre code')?.textContent || '';
      post('copyText', { text: code });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'visual-mode') {
      const slotId = actionEl.dataset.slotId;
      const mode = actionEl.dataset.mode;
      const cardEl = actionEl.closest('.visual-card');
      if (!slotId || !cardEl || (mode !== 'preview' && mode !== 'code')) return;
      state.visualModeOverrides.set(slotId, mode);
      const seg = {
        slotId,
        lang: cardEl.dataset.visualLang || 'html',
        code: state.visualCodeStore.get(slotId) || '',
        hash: cardEl.dataset.visualHash || '',
        defaultMode: mode,
        isClosed: true
      };
      updateVisualCardElement(cardEl, seg, false);
      return;
    }

    if (action === 'visual-reload') {
      const slotId = actionEl.dataset.slotId;
      const cardEl = actionEl.closest('.visual-card');
      if (!slotId || !cardEl) return;
      state.visualModeOverrides.set(slotId, 'preview');
      const seg = {
        slotId,
        lang: cardEl.dataset.visualLang || 'html',
        code: state.visualCodeStore.get(slotId) || '',
        hash: cardEl.dataset.visualHash || '',
        defaultMode: 'preview',
        isClosed: true
      };
      updateVisualCardElement(cardEl, seg, false);
      mountVisualIframeIntoCard(cardEl, seg, true);
      return;
    }

    if (action === 'visual-expand') {
      const slotId = actionEl.dataset.slotId;
      const cardEl = actionEl.closest('.visual-card');
      if (!slotId || !cardEl) return;
      if (state.visualExpanded.has(slotId)) {
        state.visualExpanded.delete(slotId);
      } else {
        state.visualExpanded.add(slotId);
      }
      syncVisualCardLabels(cardEl, slotId, cardEl.dataset.visualLang || 'html');
      const slot = state.visualSlots.get(slotId);
      if (slot) applyVisualIframeHeight(slot);
      return;
    }

    if (action === 'visual-open-inspector') {
      const slotId = actionEl.dataset.slotId;
      const cardEl = actionEl.closest('.visual-card');
      if (!slotId || !cardEl) return;
      const code = state.visualCodeStore.get(slotId) || cardEl.querySelector('.visual-code-pane pre code')?.textContent || '';
      if (!code) return;
      post('openVisualPreview', {
        slotId,
        language: cardEl.dataset.visualLang || 'html',
        code
      });
      return;
    }

    if (action === 'visual-save') {
      const slotId = actionEl.dataset.slotId;
      const cardEl = actionEl.closest('.visual-card');
      if (!slotId || !cardEl) return;
      const code = state.visualCodeStore.get(slotId) || cardEl.querySelector('.visual-code-pane pre code')?.textContent || '';
      if (!code) return;
      post('saveVisualPreview', {
        slotId,
        language: cardEl.dataset.visualLang || 'html',
        code
      });
      return;
    }

    if (action === 'toggle-group') {
      const gid = actionEl.dataset.groupId;
      const found = findRowBy(r => r.kind === 'activityGroup' && r.activityGroup?.groupId === gid);
      if (!found) return;
      const g = found.row.activityGroup;
      const cur = state.expandedGroups.has(gid) ? state.expandedGroups.get(gid) : g.defaultExpanded;
      const next = !cur;

      const stepsCollapse = found.el.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="group-steps"]');
      const previewCollapse = found.el.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="live-preview"]');
      const headerEl = found.el.querySelector(':scope > .group-wrap > .group-header');
      const chevronEl = headerEl ? headerEl.querySelector('.group-chevron') : null;

      // Lazy on-demand hydration: rotate chevron immediately for instant feedback
      // and fetch lightweight step skeleton from Swift (or wait for in-flight hover prefetch).
      if (next && g.stepsDeferred) {
        if (chevronEl) chevronEl.classList.add('open');
        if (headerEl) headerEl.setAttribute('aria-expanded', 'true');
        state.pendingExpandGroups.add(gid);
        if (!state.pendingHydrateGroups.has(gid)) {
          state.pendingHydrateGroups.add(gid);
          post('hydrateGroup', { groupId: gid, rowId: found.row.id });
        }
        return;
      }

      state.expandedGroups.set(gid, next);
      found.el.dataset.expanded = next ? '1' : '0';

      if (stepsCollapse) {
        animateCollapseToggle(
          stepsCollapse,
          chevronEl,
          next,
          (stagger) => renderGroupStepsInnerHtml(g, stagger),
          {
            ariaToggleEl: headerEl,
            fastReveal: !!(g.steps && g.steps.length > 10),
            onRendered: (inner) => seedGroupStepsContainer(inner, g)
          }
        );
        if (previewCollapse) {
          const showPreview = !next && g.liveThinkingPreviewBlocks && g.liveThinkingPreviewBlocks.length > 0;
          if (showPreview || previewCollapse.classList.contains('open')) {
            animateCollapseToggle(
              previewCollapse,
              null,
              showPreview,
              () => renderLivePreviewInnerHtml(g),
              { onRendered: (inner) => seedLivePreviewContainer(inner, g) }
            );
          }
        }
      } else {
        renderActivityGroup(found.el, g);
      }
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
      return;
    }

    if (action === 'toggle-step') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const rid = rowEl?.dataset.rowId;
      const found = findRowBy(r => r.id === rid);
      if (!found || !found.row.activityGroup) return;
      const g = found.row.activityGroup;
      const step = findStepInGroup(g, sid);
      if (!step) return;
      const defaultOpen = isStepOpenByDefault(step);
      const cur = state.expandedSteps.has(sid) ? state.expandedSteps.get(sid) : defaultOpen;
      const next = !cur;

      const stepRowEl = actionEl.closest('.step-row');
      const bodyCollapse = stepRowEl ? stepRowEl.querySelector(':scope > .pie-collapse[data-collapse-kind="step-body"]') : null;
      const stepBtn = stepRowEl ? stepRowEl.querySelector(':scope > .step-btn, :scope > .sub-group-btn') : null;
      const chevronEl = stepBtn ? stepBtn.querySelector('.group-chevron') : null;

      // Stage 2 lazy step hydration: fetch only this single step / subGroup detail.
      if (next && step.detailDeferred) {
        if (chevronEl) chevronEl.classList.add('open');
        if (stepBtn) stepBtn.setAttribute('aria-expanded', 'true');
        const stepKey = g.groupId + '::' + sid;
        state.pendingExpandSteps.add(stepKey);
        if (!state.pendingHydrateSteps.has(stepKey)) {
          state.pendingHydrateSteps.add(stepKey);
          post('hydrateStep', { groupId: g.groupId, rowId: found.row.id, stepId: sid });
        }
        return;
      }

      state.expandedSteps.set(sid, next);

      if (bodyCollapse) {
        if (step.kind === 'thinking' && stepBtn) {
          const summaryEl = stepBtn.querySelector('.step-summary');
          if (summaryEl) {
            summaryEl.style.display = next ? 'none' : '';
            if (!next && !state.theme.reduceMotion) {
              summaryEl.classList.remove('pie-fade-in');
              void summaryEl.offsetWidth;
              summaryEl.classList.add('pie-fade-in');
            }
          }
        }
        animateCollapseToggle(
          bodyCollapse,
          chevronEl,
          next,
          (stagger) => renderStepBodyHtml(step, stagger),
          {
            ariaToggleEl: stepBtn,
            fastReveal: !!(step.kind === 'subGroup' && step.subSteps && step.subSteps.length > 10),
            onRendered: (inner) => seedStepBodyContainer(inner, step)
          }
        );
      } else {
        renderActivityGroup(found.el, g);
      }
      return;
    }

    if (action === 'toggle-cm-script') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      if (!step || !step.codemode?.code) return;

      const next = !isCodemodeScriptOpen(step);
      state.expandedCodemodeScript.set(sid, next);
      const subEl = actionEl.closest('.cm-sub');
      const chevronEl = actionEl.querySelector('.group-chevron');
      const drawer = subEl?.querySelector(':scope > .pie-collapse[data-cm-drawer="script"]');
      if (drawer) {
        animateCollapseToggle(drawer, chevronEl, next, () => renderCodemodeScriptInnerHtml(step), { ariaToggleEl: actionEl });
      } else {
        renderActivityGroup(found.el, found.row.activityGroup);
      }
      return;
    }

    if (action === 'toggle-cm-output') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      if (!step || !codemodeHasOutput(step.codemode)) return;

      const next = !isCodemodeOutputOpen(step);
      state.expandedCodemodeOutput.set(sid, next);
      const subEl = actionEl.closest('.cm-sub');
      const chevronEl = actionEl.querySelector('.group-chevron');
      const previewEl = actionEl.querySelector('.cm-sub-preview');
      if (previewEl) previewEl.style.display = next ? 'none' : '';
      const drawer = subEl?.querySelector(':scope > .pie-collapse[data-cm-drawer="output"]');
      if (drawer) {
        animateCollapseToggle(drawer, chevronEl, next, () => renderCodemodeOutputInnerHtml(step), { ariaToggleEl: actionEl });
      } else {
        renderActivityGroup(found.el, found.row.activityGroup);
      }
      return;
    }

    if (action === 'copy-tool-detail') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      const d = step?.toolDetail;
      if (!d) return;
      const parts = [];
      if (d.command) parts.push('$ ' + d.command);
      if (d.code) parts.push(d.code);
      if (d.output) parts.push(d.output);
      if (!parts.length && d.details) parts.push(d.details);
      if (!parts.length && d.arguments) parts.push(d.arguments);
      post('copyText', { text: parts.join('\n') });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'copy-cm-script') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      if (!step?.codemode?.code) return;
      post('copyText', { text: step.codemode.code });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'copy-cm-output') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      const cm = step?.codemode;
      if (!cm) return;
      const parts = [cm.scriptError, cm.output, cm.consoleOutput].filter(Boolean);
      post('copyText', { text: parts.join('\n\n') });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'toggle-cm-all-calls') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      if (!step) return;
      const next = !state.expandedCodemodeCalls.has(sid);
      if (next) state.expandedCodemodeCalls.add(sid);
      else state.expandedCodemodeCalls.delete(sid);
      const wrap = actionEl.closest('.cm-nested-wrap');
      if (wrap) {
        wrap.innerHTML = renderCodemodeNestedListInnerHtml(step, next && !state.theme.reduceMotion);
      } else {
        renderActivityGroup(found.el, found.row.activityGroup);
      }
      return;
    }

    if (action === 'toggle-nested-detail') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const nid = actionEl.dataset.nestedId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      const call = step?.nestedCalls?.find(c => c.id === nid);
      if (!step || !call) return;
      const key = sid + '::' + nid;
      const next = !state.expandedNestedDetails.has(key);
      if (next) state.expandedNestedDetails.add(key);
      else state.expandedNestedDetails.delete(key);

      const itemEl = actionEl.closest('.nested-item');
      const btn = itemEl?.querySelector(':scope > .nested-btn');
      const chevronEl = btn?.querySelector('.group-chevron');
      const collapse = itemEl?.querySelector(':scope > .pie-collapse[data-collapse-kind="nested-detail"]');
      if (collapse) {
        animateCollapseToggle(collapse, chevronEl, next, () => renderNestedCallDetailInnerHtml(step, call), { ariaToggleEl: btn });
      } else {
        renderActivityGroup(found.el, found.row.activityGroup);
      }
      return;
    }

    if (action === 'copy-nested-detail') {
      e.stopPropagation();
      const sid = actionEl.dataset.stepId;
      const nid = actionEl.dataset.nestedId;
      const rowEl = actionEl.closest('.pie-row');
      const found = findRowBy(r => r.id === rowEl?.dataset.rowId);
      const step = findStepInGroup(found?.row.activityGroup, sid);
      const call = step?.nestedCalls?.find(c => c.id === nid);
      const text = call?.diffPreview || call?.outputPreview || '';
      if (!text) return;
      post('copyText', { text });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'open-file') {
      e.stopPropagation();
      const path = actionEl.dataset.path;
      const lineRaw = actionEl.dataset.line;
      const line = lineRaw ? Number(lineRaw) : null;
      if (path) post('openFile', { path, line: Number.isFinite(line) && line > 0 ? line : null });
      return;
    }

    if (action === 'open-tool-diff') {
      e.stopPropagation();
      post('openToolDiff', { itemId: actionEl.dataset.itemId, nestedCallId: actionEl.dataset.nestedId || null });
      return;
    }

    if (action === 'open-step-review') {
      e.stopPropagation();
      triggerStepReviewAction(actionEl);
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
      const next = !state.expandedFiles.has(tid);
      if (next) state.expandedFiles.add(tid);
      else state.expandedFiles.delete(tid);

      const filesCollapse = found.el.querySelector('.files-card > .pie-collapse[data-collapse-kind="files-list"]');
      const toggleBtn = found.el.querySelector('.files-card .files-toggle');
      const chevronEl = toggleBtn ? toggleBtn.querySelector('.group-chevron') : null;
      if (filesCollapse) {
        animateCollapseToggle(
          filesCollapse,
          chevronEl,
          next,
          (stagger) => renderFilesListInnerHtml(found.row.turnFooter, stagger),
          { ariaToggleEl: toggleBtn }
        );
      } else {
        renderTurnFooter(found.el, found.row.turnFooter);
      }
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

    if (action === 'toggle-user-context') {
      const id = actionEl.dataset.itemId;
      const ctxId = actionEl.dataset.ctxId;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (!found || !ctxId) return;
      const ctx = (found.row.userPrompt.contexts || []).find(c => c.id === ctxId);
      if (!ctx) return;
      const ctxKey = id + '::' + ctxId;
      const next = !state.expandedUserContexts.has(ctxKey);
      if (next) state.expandedUserContexts.add(ctxKey);
      else state.expandedUserContexts.delete(ctxKey);

      const toggleSpan = actionEl.querySelector('.user-ctx-toggle');
      if (toggleSpan) {
        toggleSpan.textContent = next ? str('hideContext', 'Show less') : str('showContext', 'Show');
      }
      const itemEl = actionEl.closest('.user-ctx-item');
      const collapseEl = itemEl ? itemEl.querySelector(':scope > .pie-collapse[data-collapse-kind="user-context"]') : null;
      if (collapseEl) {
        animateCollapseToggle(
          collapseEl,
          null,
          next,
          () => renderUserContextDetailHtml(ctx),
          { ariaToggleEl: actionEl }
        );
      } else {
        renderUserPrompt(found.el, found.row.userPrompt);
      }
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
      const p = found.row.userPrompt;
      post('copyText', { text: p.text || p.rawText || '' });
      flashCopyButton(actionEl);
      return;
    }

    if (action === 'restore-checkpoint') {
      const checkpointId = actionEl.dataset.checkpointId;
      if (checkpointId) post('restoreCheckpoint', { checkpointId });
      return;
    }

    if (action === 'resend-user') {
      const entryId = actionEl.dataset.entryId;
      if (entryId) post('resendUserMessage', { entryId });
      return;
    }

    if (action === 'switch-user-branch') {
      const leafId = actionEl.dataset.leafId;
      if (leafId) post('switchUserBranch', { leafId });
      return;
    }

    if (action === 'edit-user') {
      const id = actionEl.dataset.itemId;
      const entryId = actionEl.dataset.entryId;
      const found = findRowBy(r => r.kind === 'userPrompt' && r.userPrompt?.itemId === id);
      if (!found) return;
      const p = found.row.userPrompt;
      const hasBody = !!(p.text && p.text.trim());
      state.editingUser = {
        itemId: id,
        entryId,
        text: hasBody ? p.text : (p.rawText || ''),
        rawContextPrefix: hasBody ? (p.rawContextPrefix || null) : null,
        sending: false,
        error: null
      };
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
      const next = !state.expandedNotices.has(id);
      if (next) state.expandedNotices.add(id);
      else state.expandedNotices.delete(id);

      const noticeCollapse = found.el.querySelector('.pie-collapse[data-collapse-kind="notice-body"]');
      const chevronEl = actionEl.querySelector('.group-chevron');
      const n = found.row.notice;
      if (noticeCollapse && n.noticeKind === 'compaction') {
        animateCollapseToggle(
          noticeCollapse,
          chevronEl,
          next,
          () => (n.blocks && n.blocks.length)
            ? '<div class="assistant-prose notice-compaction-body">' + n.blocks.map(b => '<div class="md-block">' + renderMarkdown(b.markdown) + '</div>').join('') + '</div>'
            : '',
          { ariaToggleEl: actionEl }
        );
      } else if (noticeCollapse && n.noticeKind === 'backgroundTask' && n.backgroundTask) {
        animateCollapseToggle(
          noticeCollapse,
          chevronEl,
          next,
          () => renderBackgroundTaskBodyHtml(n.backgroundTask),
          { ariaToggleEl: actionEl }
        );
      } else {
        renderNotice(found.el, n);
      }
    }
  });

  rowsHost.addEventListener('input', (e) => {
    const ta = e.target.closest('[data-edit-ta]');
    if (ta && state.editingUser) state.editingUser.text = ta.value;
  });

  // Speculative hover pre-hydration (45ms debounce): warm up deferred groups and
  // deferred steps before the pointer clicks down so first-time expand feels instant.
  rowsHost.addEventListener('mouseover', (e) => {
    const trigger = e.target.closest('[data-action="toggle-group"], [data-action="toggle-step"]');
    if (!trigger || trigger.contains(e.relatedTarget)) return;
    if (state.hoverPrefetchTimer) {
      clearTimeout(state.hoverPrefetchTimer);
      state.hoverPrefetchTimer = 0;
    }
    const action = trigger.dataset.action;
    if (action === 'toggle-group') {
      const gid = trigger.dataset.groupId;
      if (!gid || state.pendingHydrateGroups.has(gid)) return;
      const found = findRowBy(r => r.kind === 'activityGroup' && r.activityGroup?.groupId === gid);
      if (!found || !found.row.activityGroup?.stepsDeferred) return;
      const rid = found.row.id;
      state.hoverPrefetchTimer = setTimeout(() => {
        state.hoverPrefetchTimer = 0;
        const cur = findRowBy(r => r.kind === 'activityGroup' && r.activityGroup?.groupId === gid);
        if (!cur || !cur.row.activityGroup?.stepsDeferred || state.pendingHydrateGroups.has(gid)) return;
        state.pendingHydrateGroups.add(gid);
        post('prefetchGroup', { groupId: gid, rowId: rid });
      }, 45);
      return;
    }
    if (action === 'toggle-step') {
      const sid = trigger.dataset.stepId;
      const rowEl = trigger.closest('.pie-row');
      const rid = rowEl?.dataset.rowId;
      if (!sid || !rid) return;
      const found = findRowBy(r => r.id === rid);
      const g = found?.row.activityGroup;
      if (!g) return;
      const step = findStepInGroup(g, sid);
      if (!step || !step.detailDeferred) return;
      const gid = g.groupId;
      const stepKey = gid + '::' + sid;
      if (state.pendingHydrateSteps.has(stepKey)) return;
      state.hoverPrefetchTimer = setTimeout(() => {
        state.hoverPrefetchTimer = 0;
        const cur = findRowBy(r => r.id === rid);
        const curStep = findStepInGroup(cur?.row.activityGroup, sid);
        if (!curStep || !curStep.detailDeferred || state.pendingHydrateSteps.has(stepKey)) return;
        state.pendingHydrateSteps.add(stepKey);
        post('prefetchStep', { groupId: gid, rowId: rid, stepId: sid });
      }, 45);
    }
  });

  rowsHost.addEventListener('mouseout', (e) => {
    if (!state.hoverPrefetchTimer) return;
    const trigger = e.target.closest('[data-action="toggle-group"], [data-action="toggle-step"]');
    if (trigger && !trigger.contains(e.relatedTarget)) {
      clearTimeout(state.hoverPrefetchTimer);
      state.hoverPrefetchTimer = 0;
    }
  });

  function triggerStepReviewAction(el) {
    const sid = el.dataset.stepId;
    const gid = el.dataset.groupId;
    const rowEl = el.closest('.pie-row');
    const found = findRowBy(r =>
      (gid && r.kind === 'activityGroup' && r.activityGroup?.groupId === gid)
      || (rowEl && r.id === rowEl.dataset.rowId)
    );
    const g = found?.row.activityGroup;
    if (!g) return;
    if (sid) {
      const step = findStepInGroup(g, sid);
      const paths = collectStepDiffPaths(step);
      if (paths.length > 0) {
        post('openTurnReview', { paths, prompt: step?.summary || step?.label || null });
      }
      return;
    }
    const paths = collectGroupDiffPaths(g);
    if (paths.length > 0) {
      post('openTurnReview', { paths, prompt: g.title || null });
    }
  }

  rowsHost.addEventListener('keydown', (e) => {
    const diffBtn = e.target.closest('.diff-stat-btn[data-action="open-tool-diff"], .diff-stat-btn[data-action="open-step-review"]');
    if (diffBtn && (e.key === 'Enter' || e.key === ' ')) {
      e.preventDefault();
      e.stopPropagation();
      if (diffBtn.dataset.action === 'open-step-review') {
        triggerStepReviewAction(diffBtn);
      } else {
        post('openToolDiff', { itemId: diffBtn.dataset.itemId, nestedCallId: diffBtn.dataset.nestedId || null });
      }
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
    const outgoingText = ed.rawContextPrefix ? (ed.rawContextPrefix + '\n\n' + ed.text) : ed.text;
    post('forkEditMessage', { entryId: ed.entryId, text: outgoingText, requestId: reqId });
  }

  lightbox.addEventListener('click', () => lightbox.classList.remove('visible'));
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && lightbox.classList.contains('visible')) {
      lightbox.classList.remove('visible');
    }
  });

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
      const prevTheme = state.theme;
      const prevIsDark = !!(prevTheme && prevTheme.isDark);
      const nextIsDark = !!theme.isDark;
      const stringsChanged = JSON.stringify(prevTheme && prevTheme.strings) !== JSON.stringify(theme && theme.strings);
      const modeChanged = !prevTheme || prevTheme.isSidecar !== theme.isSidecar || prevTheme.isReadOnly !== theme.isReadOnly;
      state.theme = theme;
      const root = document.documentElement;
      root.classList.toggle('dark', nextIsDark);
      root.classList.toggle('reduce-motion', !!theme.reduceMotion);
      if (theme.locale) {
        root.lang = theme.locale;
      }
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
      if (theme.colors) {
        const c = theme.colors;
        root.style.setProperty('--bg', c.bg);
        root.style.setProperty('--fg', c.fg);
        root.style.setProperty('--fg-2', c.fg2);
        root.style.setProperty('--fg-3', c.fg3);
        root.style.setProperty('--surface', c.surface);
        root.style.setProperty('--elevated', c.elevated);
        root.style.setProperty('--bubble', c.bubble);
        root.style.setProperty('--border', c.border);
        root.style.setProperty('--border-subtle', c.borderSubtle);
        root.style.setProperty('--hover-bg', c.hoverBg);
        root.style.setProperty('--code-bg', c.codeBg);
        root.style.setProperty('--code-header-bg', c.codeHeaderBg);
        root.style.setProperty('--inline-code-bg', c.inlineCodeBg);
        root.style.setProperty('--accent', c.accent);
        root.style.setProperty('--accent-fg', c.accentFg);
        root.style.setProperty('--accent-soft', c.accentSoft);
        root.style.setProperty('--selection-bg', c.selectionBg);
        root.style.setProperty('--md-heading', c.mdHeading);
        root.style.setProperty('--md-link', c.mdLink);
        root.style.setProperty('--md-link-soft', c.mdLinkSoft);
        root.style.setProperty('--md-code-fg', c.mdCodeFg);
        root.style.setProperty('--md-quote', c.mdQuote);
        root.style.setProperty('--md-quote-border', c.mdQuoteBorder);
        root.style.setProperty('--md-hr', c.mdHr);
        root.style.setProperty('--md-list-bullet', c.mdListBullet);
        root.style.setProperty('--ctx-pill-bg', c.ctxPillBg);
        root.style.setProperty('--ctx-pill-hover', c.ctxPillHover);
        root.style.setProperty('--ctx-quote-fg', c.ctxQuoteFg);
        root.style.setProperty('--ctx-detail-bg', c.ctxDetailBg);
        root.style.setProperty('--added', c.added);
        root.style.setProperty('--added-bg', c.addedBg);
        root.style.setProperty('--removed', c.removed);
        root.style.setProperty('--removed-bg', c.removedBg);
        root.style.setProperty('--tooltip-bg', c.tooltipBg);
        root.style.setProperty('--tooltip-fg', c.tooltipFg);
        root.style.setProperty('--tooltip-border', c.tooltipBorder);
        root.style.setProperty('--shimmer-hi', c.shimmerHi);
        root.style.setProperty('--shimmer-lo', c.shimmerLo);
      }
      if (theme.syntax) {
        root.style.setProperty('--syn-kw', theme.syntax.kw);
        root.style.setProperty('--syn-str', theme.syntax.str);
        root.style.setProperty('--syn-num', theme.syntax.num);
        root.style.setProperty('--syn-com', theme.syntax.com);
        root.style.setProperty('--syn-type', theme.syntax.type);
        root.style.setProperty('--syn-fn', theme.syntax.fn);
        root.style.setProperty('--syn-prop', theme.syntax.prop);
      }
      if (!prevTheme || prevIsDark !== nextIsDark) {
        const iconMode = nextIsDark ? 'dark' : 'light';
        for (const img of rowsHost.querySelectorAll('img[data-file-icon-stem]')) {
          const stem = img.dataset.fileIconStem;
          if (stem) {
            img.src = 'pie-asset://file-icon/' + iconMode + '/' + encodeURIComponent(stem);
          }
        }
      }
      if ((stringsChanged || modeChanged) && state.rows.length > 0) {
        for (let i = 0; i < state.rowEls.length; i++) {
          const el = state.rowEls[i];
          const row = state.rows[i];
          if (!el || !row || el.dataset.virtualized === '1') continue;
          el._renderedSig = '';
          delete el.dataset.messageId;
          renderRowInto(el, row);
        }
        syncTimerLoop();
      }
      if (stringsChanged) {
        for (const cardEl of rowsHost.querySelectorAll('.visual-card[data-visual-slot-id]')) {
          syncVisualCardLabels(cardEl, cardEl.dataset.visualSlotId, cardEl.dataset.visualLang || 'html');
        }
      }
      syncVisualThemes();
      if (state.isPinned) scheduleFollowBottom();
    },

    setBottomInset(px) {
      state.theme.bottomInset = px;
      document.documentElement.style.setProperty('--bottom-inset', px + 'px');
      if (state.isPinned) {
        scheduleFollowBottom();
      } else if (maxScrollY() <= UNPIN_DISTANCE || distanceFromBottom() <= REPIN_DISTANCE) {
        state.isPinned = true;
      }
      reportPinnedIfChanged();
    },

    applyPatch(patch) {
      if (!patch) return;

      if (patch.resetExpansion) {
        state.expandedGroups.clear();
        state.expandedSteps.clear();
        state.expandedCodemodeScript.clear();
        state.expandedCodemodeOutput.clear();
        state.expandedCodemodeCalls.clear();
        state.expandedNestedDetails.clear();
        state.expandedFiles.clear();
        state.expandedUsers.clear();
        state.expandedUserContexts.clear();
        state.expandedNotices.clear();
        state.editingUser = null;
        state.pendingEditCallbacks.clear();
        state.pendingHydrateGroups.clear();
        state.pendingExpandGroups.clear();
        state.pendingHydrateSteps.clear();
        state.pendingExpandSteps.clear();
        if (state.hoverPrefetchTimer) {
          clearTimeout(state.hoverPrefetchTimer);
          state.hoverPrefetchTimer = 0;
        }
        state.visualModeOverrides.clear();
        state.visualExpanded.clear();
      }

      if (typeof patch.hasEarlierTranscript === 'boolean') {
        state.hasEarlierTranscript = patch.hasEarlierTranscript;
      }

      if (patch.op === 'full') {
        cancelDeferredHydration();
        disposeAllVisualSlots();
        state.timerRows.clear();
        const nextRows = patch.rows || [];
        const pinToBottom = patch.pinToBottom !== false;
        const useTailFirst = pinToBottom && nextRows.length > INITIAL_TAIL_RENDER_COUNT;
        const eagerStart = useTailFirst ? (nextRows.length - INITIAL_TAIL_RENDER_COUNT) : 0;

        const frag = document.createDocumentFragment();
        const nextEls = [];
        for (let i = 0; i < nextRows.length; i++) {
          const row = nextRows[i];
          const el = i < eagerStart ? createVirtualizedShellEl(row) : createRowEl(row);
          nextEls.push(el);
          frag.appendChild(el);
        }
        rowsHost.textContent = '';
        rowsHost.appendChild(frag);
        state.rows = nextRows;
        state.rowEls = nextEls;
        state.hasEstimatedRows = useTailFirst;
        syncTimerLoop();

        if (pinToBottom) {
          state.isPinned = true;
          reportPinnedIfChanged();
          requestAnimationFrame(() => {
            if (state.isPinned) {
              window.scrollTo(0, maxScrollY());
            }
            if (!useTailFirst) {
              updateDomWindowing();
            }
            post('settled');
            if (useTailFirst) {
              scheduleDeferredHydration();
            }
          });
        } else {
          scheduleDomWindowing();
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
          disposeVisualSlotsIn(dead);
          state.timerRows.delete(dead);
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
        scheduleDomWindowing();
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
          for (const el of removedEls) {
            disposeVisualSlotsIn(el);
            state.timerRows.delete(el);
            el.remove();
          }
          state.rows.splice(prefix, removeMid);

          if (insertMid.length > 0) {
            const refNode = state.rowEls[prefix] || null;
            const frag = document.createDocumentFragment();
            const createdEls = [];
            for (const row of insertMid) {
              const el = createRowEl(row);
              if (row.kind === 'activityGroup' && !state.theme.reduceMotion) {
                el.classList.add('pie-row-enter');
              }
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
            const targetEl = state.rowEls[u.index];
            if (targetEl.dataset.virtualized === '1') {
              delete targetEl.dataset.virtualized;
              delete targetEl.dataset.estimated;
              targetEl.style.minHeight = '';
              targetEl._renderedSig = '';
            }
            renderRowInto(targetEl, u.row);
          }
        }

        syncTimerLoop();
        scheduleDomWindowing();

        if (patch.pinToBottom === true) {
          state.isPinned = true;
          reportPinnedIfChanged();
        }
        if (state.isPinned) {
          scheduleFollowBottom();
        } else {
          if (maxScrollY() <= UNPIN_DISTANCE || distanceFromBottom() <= REPIN_DISTANCE) {
            state.isPinned = true;
          }
          reportPinnedIfChanged();
        }
      }
    },

    jumpToLatest(animated) {
      state.isPinned = true;
      reportPinnedIfChanged();
      const useSmooth = !!(animated && !state.theme.reduceMotion);
      if (useSmooth) {
        state.isProgrammaticScroll = true;
        if (state.programmaticScrollTimer) clearTimeout(state.programmaticScrollTimer);
        state.programmaticScrollTimer = setTimeout(() => {
          state.isProgrammaticScroll = false;
          state.programmaticScrollTimer = 0;
        }, 700);
      }
      window.scrollTo({ top: maxScrollY(), behavior: useSmooth ? 'smooth' : 'auto' });
    },

    scrollToMessage(targetId) {
      if (!targetId) return;
      let matchIdx = -1;
      for (let i = 0; i < state.rowEls.length; i++) {
        const el = state.rowEls[i];
        if (el.dataset.rowId === targetId || (el.dataset.scrollTargets || '').split(' ').includes(targetId)) {
          matchIdx = i;
          break;
        }
      }
      if (matchIdx < 0) return;
      unvirtualizeRowAt(matchIdx);
      const matchEl = state.rowEls[matchIdx];
      state.isPinned = false;
      reportPinnedIfChanged();
      matchEl.scrollIntoView({ behavior: state.theme.reduceMotion ? 'auto' : 'smooth', block: 'center' });
      matchEl.classList.remove('flash-highlight');
      void matchEl.offsetWidth;
      matchEl.classList.add('flash-highlight');
    },

    hydrateGroup(rowId, hydratedGroup, autoExpand) {
      if (!hydratedGroup) return;
      const gid = hydratedGroup.groupId;
      const shouldExpand = autoExpand !== false || state.pendingExpandGroups.has(gid);
      state.pendingHydrateGroups.delete(gid);
      state.pendingExpandGroups.delete(gid);
      const found = findRowBy(r =>
        (rowId && r.id === rowId) || (r.kind === 'activityGroup' && r.activityGroup?.groupId === gid)
      );
      if (!found || found.row.kind !== 'activityGroup') return;
      found.row.activityGroup = hydratedGroup;
      if (!shouldExpand) return;

      if (found.el.dataset.virtualized === '1') {
        unvirtualizeRowAt(found.index);
      }
      state.expandedGroups.set(gid, true);
      found.el.dataset.expanded = '1';

      const stepsCollapse = found.el.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="group-steps"]');
      const previewCollapse = found.el.querySelector(':scope > .group-wrap > .pie-collapse[data-collapse-kind="live-preview"]');
      const headerEl = found.el.querySelector(':scope > .group-wrap > .group-header');
      const chevronEl = headerEl ? headerEl.querySelector('.group-chevron') : null;

      if (stepsCollapse) {
        animateCollapseToggle(
          stepsCollapse,
          chevronEl,
          true,
          (stagger) => renderGroupStepsInnerHtml(hydratedGroup, stagger),
          {
            ariaToggleEl: headerEl,
            fastReveal: !!(hydratedGroup.steps && hydratedGroup.steps.length > 10),
            onRendered: (inner) => seedGroupStepsContainer(inner, hydratedGroup)
          }
        );
        if (previewCollapse && previewCollapse.classList.contains('open')) {
          animateCollapseToggle(previewCollapse, null, false, () => '');
        }
      } else {
        renderActivityGroup(found.el, hydratedGroup);
      }
      syncTimerLoop();
    },

    hydrateStep(rowId, groupId, hydratedStep, autoExpand) {
      if (!hydratedStep || !groupId) return;
      const sid = hydratedStep.id;
      const stepKey = groupId + '::' + sid;
      const shouldExpand = autoExpand !== false || state.pendingExpandSteps.has(stepKey);
      state.pendingHydrateSteps.delete(stepKey);
      state.pendingExpandSteps.delete(stepKey);

      const found = findRowBy(r =>
        (rowId && r.id === rowId) || (r.kind === 'activityGroup' && r.activityGroup?.groupId === groupId)
      );
      if (!found || found.row.kind !== 'activityGroup' || !found.row.activityGroup) return;
      if (!replaceStepInGroup(found.row.activityGroup, hydratedStep)) return;
      if (!shouldExpand) return;

      state.expandedSteps.set(sid, true);
      const stepRowEl = Array.from(found.el.querySelectorAll('.step-row'))
        .find(el => el.dataset.stepRow === sid);
      const bodyCollapse = stepRowEl ? stepRowEl.querySelector(':scope > .pie-collapse[data-collapse-kind="step-body"]') : null;
      const stepBtn = stepRowEl ? stepRowEl.querySelector(':scope > .step-btn, :scope > .sub-group-btn') : null;
      const chevronEl = stepBtn ? stepBtn.querySelector('.group-chevron') : null;

      if (bodyCollapse) {
        if (hydratedStep.kind === 'thinking' && stepBtn) {
          const summaryEl = stepBtn.querySelector('.step-summary');
          if (summaryEl) summaryEl.style.display = 'none';
        }
        animateCollapseToggle(
          bodyCollapse,
          chevronEl,
          true,
          (stagger) => renderStepBodyHtml(hydratedStep, stagger),
          {
            ariaToggleEl: stepBtn,
            fastReveal: !!(hydratedStep.kind === 'subGroup' && hydratedStep.subSteps && hydratedStep.subSteps.length > 10),
            onRendered: (inner) => seedStepBodyContainer(inner, hydratedStep)
          }
        );
      } else {
        renderActivityGroup(found.el, found.row.activityGroup);
      }
    },

    resolveEdit(requestId, ok, errorMessage) {
      const cb = state.pendingEditCallbacks.get(requestId);
      if (cb) {
        state.pendingEditCallbacks.delete(requestId);
        cb(!!ok, errorMessage || null);
      }
    },

    findText(query) {
      const q = (query || '').trim();
      clearFindHighlights();
      state.findQuery = q;
      if (!q) {
        post('findResults', { total: 0, currentIndex: 0 });
        return;
      }

      const needle = q.toLowerCase();
      // Unvirtualize any virtualized row whose payload text mentions the query so
      // long transcripts with DOM windowing still find every off-screen match.
      for (let i = 0; i < state.rows.length; i++) {
        const el = state.rowEls[i];
        if (!el || el.dataset.virtualized !== '1') continue;
        const row = state.rows[i];
        let hay = '';
        try {
          hay = JSON.stringify(row).toLowerCase();
        } catch (_) {
          hay = '';
        }
        if (hay.includes(needle)) {
          unvirtualizeRowAt(i);
        }
      }

      const hits = collectAndHighlightFindHits(needle);
      state.findHits = hits;
      state.findIndex = hits.length > 0 ? 0 : -1;
      if (hits.length > 0) {
        focusFindHit(0);
      }
      post('findResults', {
        total: hits.length,
        currentIndex: hits.length > 0 ? 1 : 0
      });
    },

    findNext(delta) {
      const hits = state.findHits || [];
      if (!hits.length) {
        post('findResults', { total: 0, currentIndex: 0 });
        return;
      }
      const step = delta < 0 ? -1 : 1;
      const next = (state.findIndex + step + hits.length) % hits.length;
      state.findIndex = next;
      focusFindHit(next);
      post('findResults', {
        total: hits.length,
        currentIndex: next + 1
      });
    },

    clearFind() {
      clearFindHighlights();
      state.findQuery = '';
      post('findResults', { total: 0, currentIndex: 0 });
    }
  };

  function clearFindHighlights() {
    const existing = rowsEl ? rowsEl.querySelectorAll('mark.pie-find-hit') : [];
    const parents = new Set();
    for (let i = 0; i < existing.length; i++) {
      const mark = existing[i];
      const parent = mark.parentNode;
      if (!parent) continue;
      parents.add(parent);
      parent.replaceChild(document.createTextNode(mark.textContent || ''), mark);
    }
    parents.forEach((p) => {
      try { p.normalize(); } catch (_) {}
    });
    state.findHits = [];
    state.findIndex = -1;
  }

  function collectAndHighlightFindHits(needle) {
    if (!rowsEl || !needle) return [];
    const textNodes = [];
    const walker = document.createTreeWalker(
      rowsEl,
      NodeFilter.SHOW_TEXT,
      {
        acceptNode(node) {
          if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
          const parent = node.parentElement;
          if (!parent) return NodeFilter.FILTER_REJECT;
          const tag = parent.tagName;
          if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT' || tag === 'TEXTAREA') {
            return NodeFilter.FILTER_REJECT;
          }
          if (parent.closest('.visual-host, .row-actions, .turn-actions, button, svg')) {
            return NodeFilter.FILTER_REJECT;
          }
          return NodeFilter.FILTER_ACCEPT;
        }
      }
    );
    let current;
    while ((current = walker.nextNode())) {
      if (current.nodeValue.toLowerCase().includes(needle)) {
        textNodes.push(current);
      }
    }

    const marks = [];
    const maxHits = 500;
    for (let n = 0; n < textNodes.length && marks.length < maxHits; n++) {
      const node = textNodes[n];
      const text = node.nodeValue || '';
      const lower = text.toLowerCase();
      let pos = 0;
      let idx = lower.indexOf(needle, pos);
      if (idx < 0) continue;

      const frag = document.createDocumentFragment();
      while (idx >= 0 && marks.length < maxHits) {
        if (idx > pos) {
          frag.appendChild(document.createTextNode(text.slice(pos, idx)));
        }
        const mark = document.createElement('mark');
        mark.className = 'pie-find-hit';
        mark.textContent = text.slice(idx, idx + needle.length);
        frag.appendChild(mark);
        marks.push(mark);
        pos = idx + needle.length;
        idx = lower.indexOf(needle, pos);
      }
      if (pos < text.length) {
        frag.appendChild(document.createTextNode(text.slice(pos)));
      }
      if (node.parentNode) {
        node.parentNode.replaceChild(frag, node);
      }
    }
    return marks;
  }

  function focusFindHit(index) {
    const hits = state.findHits || [];
    for (let i = 0; i < hits.length; i++) {
      hits[i].classList.toggle('pie-find-current', i === index);
    }
    const target = hits[index];
    if (!target || !target.isConnected) return;

    // Auto-expand any closed `<details>` ancestor so the match is visible.
    let ancestor = target.parentElement;
    while (ancestor && ancestor !== rowsEl) {
      if (ancestor.tagName === 'DETAILS' && !ancestor.open) {
        ancestor.open = true;
      }
      ancestor = ancestor.parentElement;
    }

    state.isPinned = false;
    reportPinnedIfChanged();
    target.scrollIntoView({
      behavior: state.theme.reduceMotion ? 'auto' : 'smooth',
      block: 'center'
    });
  }

  post('ready');
})();
</script>
</body>
</html>
"""#
}
